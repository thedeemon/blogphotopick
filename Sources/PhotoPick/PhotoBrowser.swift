import Adwaita
import Foundation
import Glibc

@MainActor
final class PhotoBrowser {
    let window: ApplicationWindow
    private let list = ThumbnailList()
    private let scroll = ScrolledWindow()
    private let preview = Picture()
    private lazy var marks = PreviewMarks(preview: preview)
    private let message = Label("")
    private var folder = URL(fileURLWithPath: "/home/dee/Photos/Bedford", isDirectory: true)
    private var files: [String] = []
    private var requests = PhotoRequests<PhotoLoader.Photo>()
    private var settle: MainContext.Task?
    private var closeTiming: (start: UInt64, previous: UInt64)?

    init(application: Application) {
        window = ApplicationWindow(application: application, title: "PhotoPick", width: 1300, height: 720)
        scroll.child = list.view
        scroll.setSizeRequest(width: 174)
        scroll.hexpand = false
        scroll.setPolicy(horizontal: GTK_POLICY_NEVER, vertical: GTK_POLICY_AUTOMATIC)
        preview.contentFit = GTK_CONTENT_FIT_CONTAIN
        // Overlay children do not set the window's natural size to the photo's dimensions.
        let canvas = Overlay().hexpand().vexpand()
        canvas.child = Box(orientation: .vertical)
        canvas.addOverlay(preview)
        canvas.addOverlay(marks.area)
        let keys = EventControllerKey()
        gtk_event_controller_set_propagation_phase(keys.opaquePointer, GTK_PHASE_CAPTURE)
        keys.onKeyPressed { [weak self] key, _, _ in
            guard key == GDK_KEY_Escape else { return false }
            self?.marks.clear()
            return true
        }
        window.addController(keys)
        message.wrap = true
        message.setMargins(16)
        canvas.addOverlay(message)
        let body = Box(orientation: .horizontal)
        body.append(scroll)
        body.append(Separator(orientation: .vertical))
        body.append(canvas)
        let layout = ToolbarView(content: body, topBar: HeaderBar())
        layout.addTopBar(makeToolbar())
        window.setContent(layout)

        window.onCloseRequest { [weak self] in
            if let self {
                let now = DispatchTime.now().uptimeNanoseconds
                closeTiming = (now, now)
                print("closeWindow (\(files.count) photos): close request received")
            }
            return false // Continue GTK's normal close handling.
        }
        list.view.onUnmap { [weak self] in self?.recordCloseStage("thumbnail list unmap") }
        window.onUnmap { [weak self] in self?.recordCloseStage("window unmap") }
        window.onUnrealize { [weak self] in self?.recordCloseStage("window unrealize") }

        let adjustment = scroll.verticalAdjustment
        adjustment.onValueChanged { [weak self] in self?.viewportChanged() }
        adjustment.onChanged { [weak self] in self?.viewportChanged() }
        list.view.onMap { [weak self] in self?.viewportChanged() }
        list.selection.onSelectionChanged { [weak self] in
            guard let self else { return }
            let index = list.selection.selected
            guard files.indices.contains(index) else { return }
            select(index)
        }
        openFolder(folder)
    }

    func recordCloseStage(_ stage: String) {
        guard let timing = closeTiming else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        closeTiming = (timing.start, now)
        let interval = Double(now - timing.previous) / 1_000_000
        let total = Double(now - timing.start) / 1_000_000
        print("closeWindow " + stage + String(format: ": +%.2f ms (%.2f ms total)", interval, total))
    }

    private func makeToolbar() -> Widget {
        let row = Box(orientation: .horizontal, spacing: 6)
        row.setMargins(6)

        let browse = Button(label: "Browse")
        browse.onClicked { [weak self] in
            guard let self else { return }
            let dialog = FileDialog()
            dialog.title = "Choose an input folder"
            dialog.selectFolder(parent: window) { [weak self] result in
                if case .success(let path?) = result {
                    self?.openFolder(URL(fileURLWithPath: path))
                }
            }
        }
        row.append(browse)

        let controls = Box(orientation: .horizontal, spacing: 6)
        controls.sensitive = false
        row.append(controls)

        func field(_ text: String, columns: Int32) -> Entry {
            let entry = Entry()
            entry.text = text
            gtk_editable_set_width_chars(entry.opaquePointer, columns)
            return entry
        }

        controls.append(Label("Out:"))
        let path = field("/tmp/pic01.jpg", columns: 22)
        path.tooltipText = "Output file"
        controls.append(path)
        controls.append(Button(label: "Save"))
        controls.append(Button(label: "Zoom"))
        controls.append(Label("rotate:"))
        for title in ["L", "R", "Horizon", "Crop", "AutoLevel", "Undo", "Undo All"] {
            controls.append(Button(label: title))
        }
        controls.append(Label("max size:"))
        controls.append(field("1920", columns: 4))
        controls.append(Label("×"))
        controls.append(field("1200", columns: 4))
        controls.append(Button(label: "?"))

        let toolbar = ScrolledWindow(child: row)
        toolbar.setPolicy(horizontal: GTK_POLICY_AUTOMATIC, vertical: GTK_POLICY_NEVER)
        return toolbar
    }

    private func openFolder(_ folder: URL) {
        let start = DispatchTime.now().uptimeNanoseconds
        var stageStart = start
        var timings: [String] = []
        func milliseconds(_ nanoseconds: UInt64) -> String {
            String(format: "%.2f ms", Double(nanoseconds) / 1_000_000)
        }
        func record(_ stage: String) {
            let now = DispatchTime.now().uptimeNanoseconds
            timings.append("  " + stage + ": " + milliseconds(now - stageStart))
            stageStart = now
        }
        defer {
            let total = DispatchTime.now().uptimeNanoseconds - start
            print((["openFolder " + folder.path] + timings + ["  total: " + milliseconds(total)])
                .joined(separator: "\n"))
        }

        let previousCount = files.count
        settle?.cancel()
        files.removeAll()
        list.replaceFiles([])
        self.folder = folder
        preview.setPaintable(nil)
        marks.imageChanged()
        message.visible = true
        window.title = "PhotoPick — " + folder.lastPathComponent
        record("clear previous folder (\(previousCount) photos)")
        let extensions: Set<String> = ["jpg", "jpeg", "png", "webp", "tif", "tiff", "bmp", "gif"]
        do {
            let directory = folder.path
            let entries = try FileManager.default.contentsOfDirectory(atPath: directory)
            record("enumerate directory (\(entries.count) entries)")
            files = entries.filter { name in
                guard !name.hasPrefix("."), let dot = name.lastIndex(of: "."),
                      extensions.contains(name[name.index(after: dot)...].lowercased()) else { return false }
                var info = stat()
                return lstat(directory + "/" + name, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
            }
            record("filter image files (\(files.count) photos)")
            files.sort()
            record("sort filenames")
        } catch {
            record("enumerate directory (failed)")
            requests.openFolder(count: 0)
            message.text = "Could not open " + folder.path + "\n" + error.localizedDescription
            record("show folder error")
            return
        }

        requests.openFolder(count: files.count)
        record("reset photo requests")
        list.replaceFiles(files)
        record("install virtual thumbnail list model")
        scroll.verticalAdjustment.value = 0
        if files.isEmpty {
            message.text = "No photos in " + folder.lastPathComponent
        } else {
            list.selection.selected = 0
            viewportChanged()
        }
        record(files.isEmpty ? "show empty folder" : "select first photo and schedule loads")
    }

    private func select(_ index: Int) {
        requests.select(index)
        preview.alternativeText = files[index]
        showSelection(index)
        dispatchJobs()
    }

    private func showSelection(_ index: Int) {
        let cached = requests.selectedPreview
        let fileTitle = "PhotoPick — " + files[index]
        window.title = fileTitle + (cached?.image?.timestamp.map { " (" + $0 + ")" } ?? "")
        preview.setPaintable(cached?.image?.texture)
        marks.imageChanged()
        message.visible = cached?.image == nil
        if message.visible {
            let prefix = cached == nil ? "Loading " : "Could not read "
            message.text = prefix + files[index]
        }
    }

    private func dispatchJobs() {
        while let job = requests.nextJob() {
            let url = folder.appendingPathComponent(files[job.index], isDirectory: false)
            PhotoLoader.load(url, maxSide: job.kind == .preview ? 4000 : 256) { [weak self] photo in
                guard let self else { return }
                switch requests.finish(job, image: photo) {
                case .selectedPreview:
                    showSelection(job.index)
                case .thumbnail(let evicted):
                    if let evicted { list.setThumbnail(nil, at: evicted) }
                    if evicted != job.index { list.setThumbnail(photo?.texture, at: job.index) }
                case .none:
                    break
                }
                dispatchJobs()
            }
        }
    }

    private func viewportChanged() {
        settle?.cancel()
        requests.setViewport(0..<0)
        settle = MainContext.task(after: .milliseconds(150)) { [weak self] in
            self?.loadViewport()
        }
    }

    private func loadViewport() {
        requests.setViewport(list.visibleRows())
        dispatchJobs()
    }
}
