import Adwaita
import Foundation

@MainActor
final class PhotoBrowser {
    let window: ApplicationWindow
    private let list = ListBox()
    private let scroll = ScrolledWindow()
    private let preview = Picture()
    private let message = Label("")
    private var files: [URL] = []
    private var pictures: [Picture] = []
    private var wanted = 0..<0
    private var loaded: Set<Int> = []
    private var settle: MainContext.Task?
    private var thumbnailBusy = false
    private var previewBusy = false
    private var selected: URL?
    private var folderGeneration = 0

    init(application: Application) {
        window = ApplicationWindow(application: application, title: "PhotoPick", width: 1100, height: 720)
        let header = HeaderBar()
        let open = Button(label: "Open Folder…")
        header.packStart(open)
        open.onClicked { [weak self] in
            guard let self else { return }
            let dialog = FileDialog()
            dialog.title = "Choose a photo folder"
            dialog.selectFolder(parent: window) { [weak self] result in
                if case .success(let path?) = result {
                    self?.openFolder(URL(fileURLWithPath: path))
                }
            }
        }

        list.selectionMode = GTK_SELECTION_BROWSE
        scroll.child = list
        scroll.setSizeRequest(width: 174)
        scroll.hexpand = false
        scroll.setPolicy(horizontal: GTK_POLICY_NEVER, vertical: GTK_POLICY_AUTOMATIC)
        preview.contentFit = GTK_CONTENT_FIT_CONTAIN
        // Overlay children do not set the window's natural size to the photo's dimensions.
        let canvas = Overlay().hexpand().vexpand()
        canvas.child = Box(orientation: .vertical)
        canvas.addOverlay(preview)
        message.wrap = true
        message.setMargins(16)
        canvas.addOverlay(message)
        let body = Box(orientation: .horizontal)
        body.append(scroll)
        body.append(Separator(orientation: .vertical))
        body.append(canvas)
        window.setContent(ToolbarView(content: body, topBar: header))

        let adjustment = scroll.verticalAdjustment
        adjustment.onValueChanged { [weak self] in self?.viewportChanged() }
        adjustment.onChanged { [weak self] in self?.viewportChanged() }
        list.onMap { [weak self] in self?.viewportChanged() }
        list.onRowSelected { [weak self] row in
            guard let self, let index = row?.index, files.indices.contains(index) else { return }
            select(files[index])
        }
        openFolder(URL(fileURLWithPath: "/home/dee/Photos/Bedford"))
    }

    private func openFolder(_ folder: URL) {
        folderGeneration += 1
        selected = nil
        files.removeAll()
        list.removeAll()
        pictures.removeAll()
        loaded.removeAll()
        wanted = 0..<0
        preview.setPaintable(nil)
        message.visible = true
        window.title = "PhotoPick — " + folder.lastPathComponent
        let extensions = ["jpg", "jpeg", "png", "webp", "tif", "tiff", "bmp", "gif"]
        do {
            let entries = try FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
            files = entries.filter {
                extensions.contains($0.pathExtension.lowercased())
                    && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        } catch {
            message.text = "Could not open " + folder.path + "\n" + error.localizedDescription
            return
        }

        for file in files {
            let picture = Picture()
            picture.contentFit = GTK_CONTENT_FIT_CONTAIN
            let frame = Overlay()
            frame.child = Box(orientation: .vertical)
            frame.setSizeRequest(height: 94)
            frame.addOverlay(picture)
            let caption = Label(file.lastPathComponent)
            caption.ellipsize = PANGO_ELLIPSIZE_MIDDLE
            caption.maxWidthChars = 18
            let row = Box(orientation: .vertical, spacing: 2)
            row.tooltipText = file.lastPathComponent
            row.append(frame)
            row.append(caption)
            pictures.append(picture)
            list.append(row)
        }
        scroll.verticalAdjustment.value = 0
        if files.isEmpty {
            message.text = "No photos in " + folder.lastPathComponent
        } else {
            list.selectRow(at: 0)
            viewportChanged()
        }
    }

    private func select(_ file: URL) {
        selected = file
        preview.setPaintable(nil)
        preview.alternativeText = file.lastPathComponent
        message.text = "Loading " + file.lastPathComponent + "…"
        message.visible = true
        loadSelection()
    }

    private func loadSelection() {
        guard !previewBusy, let file = selected else { return }
        previewBusy = true
        let generation = folderGeneration
        PhotoLoader.load(file, maxSide: 2560) { [weak self] texture in
            guard let self else { return }
            previewBusy = false
            guard selected == file, folderGeneration == generation else {
                loadSelection()
                return
            }
            preview.setPaintable(texture)
            message.visible = texture == nil
            if texture == nil { message.text = "Could not read " + file.lastPathComponent }
        }
    }

    private func viewportChanged() {
        settle?.cancel()
        wanted = 0..<0
        settle = MainContext.task(after: .milliseconds(150)) { [weak self] in
            self?.loadViewport()
        }
    }

    private func loadViewport() {
        let adjustment = scroll.verticalAdjustment
        guard !files.isEmpty, adjustment.pageSize > 0, let lastRow = list.rowAt(files.count - 1) else { return }
        let bottom = lastRow.allocation.y + lastRow.allocation.height
        let firstY = max(0, Int(floor(adjustment.value)))
        let lastY = min(bottom, Int(ceil(adjustment.value + adjustment.pageSize))) - 1
        guard firstY <= lastY,
              let first = gtk_list_box_get_row_at_y(list.opaquePointer, Int32(firstY)),
              let last = gtk_list_box_get_row_at_y(list.opaquePointer, Int32(lastY)) else { return }
        let start = Int(gtk_list_box_row_get_index(first))
        let end = Int(gtk_list_box_row_get_index(last)) + 1
        wanted = start..<min(files.count, end + 3)
        for index in loaded where !wanted.contains(index) {
            pictures[index].setPaintable(nil)
            loaded.remove(index)
        }
        loadNextThumbnail()
    }

    private func loadNextThumbnail() {
        // One outstanding read. Each completion consults the latest viewport
        // before starting another, so scrolling cannot build a stale job queue.
        guard !thumbnailBusy, let index = wanted.first(where: { !loaded.contains($0) }) else { return }
        thumbnailBusy = true
        let generation = folderGeneration
        PhotoLoader.load(files[index], maxSide: 256) { [weak self] texture in
            guard let self else { return }
            thumbnailBusy = false
            if generation == folderGeneration, wanted.contains(index) {
                pictures[index].setPaintable(texture)
                loaded.insert(index)
            }
            loadNextThumbnail()
        }
    }
}
