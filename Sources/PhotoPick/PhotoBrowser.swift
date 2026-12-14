import Adwaita
import Foundation
import Glibc

@MainActor
final class PhotoBrowser {
    let window: ApplicationWindow
    private let application: Application
    private var helpWindow: ApplicationWindow?
    private lazy var list = ThumbnailList { [weak self] name in
        guard let self else { return false }
        return savedFiles[folder.appendingPathComponent(name, isDirectory: false)] != nil
    }
    private let scroll = ScrolledWindow()
    private let preview = Picture()
    private var displayedIndex: Int?
    private lazy var marks = PreviewMarks(preview: preview)
    private let message = Label("")
    private var folder: URL
    private var files: [String] = []
    private var requests = PhotoRequests<PhotoLoader.Photo>()
    private var selectedSource: PhotoLoader.DecodedImage?
    private var loadingSources: [PhotoRequests<PhotoLoader.Photo>.Job: PhotoLoader.DecodedImage] = [:]
    private var transformations: [URL: Transformations] = [:]
    private var outputSize: OutputSize
    private let widthField = Entry()
    private let heightField = Entry()
    private let outputField = Entry()
    private let outputFocus = EventControllerFocus()
    private let saveButton = Button(label: "Save")
    private var saving = false
    private var savedFiles: [URL: String] = [:]
    private let sizeFocus = EventControllerFocus()
    private var settle: MainContext.Task?

    init(application: Application) {
        let settings = BrowserSettings.load()
        folder = URL(fileURLWithPath: settings.inputFolder, isDirectory: true)
        outputSize = settings.outputSize
        self.application = application
        window = ApplicationWindow(application: application, title: "PhotoPick", width: 1300, height: 720)
        scroll.child = list.view
        scroll.setSizeRequest(width: 174)
        scroll.hexpand = false
        scroll.setPolicy(horizontal: GTK_POLICY_NEVER, vertical: GTK_POLICY_AUTOMATIC)
        preview.contentFit = GTK_CONTENT_FIT_SCALE_DOWN
        // Overlay children do not set the window's natural size to the photo's dimensions.
        let canvas = Overlay().hexpand().vexpand()
        canvas.child = Box(orientation: .vertical)
        canvas.addOverlay(preview)
        canvas.addOverlay(marks.area)
        let keys = EventControllerKey()
        gtk_event_controller_set_propagation_phase(keys.opaquePointer, GTK_PHASE_CAPTURE)
        keys.onKeyPressed { [weak self] key, _, modifiers in
            guard let self, window.visibleDialog == nil else { return false }
            if key == GDK_KEY_Escape {
                marks.clear()
                return true
            }
            guard !sizeFocus.containsFocus, !outputFocus.containsFocus,
                  modifiers.rawValue & (GDK_CONTROL_MASK.rawValue | GDK_ALT_MASK.rawValue | GDK_SUPER_MASK.rawValue) == 0
            else { return false }
            switch Int32(key) {
            case GDK_KEY_g: saveSelection()
            case GDK_KEY_l: apply(.turn(1))
            case GDK_KEY_r: apply(.turn(3))
            case GDK_KEY_h: alignHorizon()
            case GDK_KEY_c: cropSelection()
            case GDK_KEY_a: apply(.autoLevel)
            case GDK_KEY_plus, GDK_KEY_KP_Add: apply(.gamma(0.0625))
            case GDK_KEY_minus, GDK_KEY_KP_Subtract: apply(.gamma(-0.0625))
            default: return false
            }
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
        layout.addTopBar(makeToolbar(outputPath: settings.outputPath))
        window.setContent(layout)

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

    private var enteredSize: OutputSize? {
        guard let width = Int32(widthField.text), width > 0,
              let height = Int32(heightField.text), height > 0 else { return nil }
        return OutputSize(width: width, height: height)
    }

    func saveSettings() {
        BrowserSettings(inputFolder: folder.path, outputPath: outputField.text,
                        outputSize: enteredSize ?? outputSize).save()
    }

    private func makeToolbar(outputPath: String) -> Widget {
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
        row.append(controls)

        func configure(_ entry: Entry, text: String, columns: Int32) {
            entry.text = text
            gtk_editable_set_width_chars(entry.opaquePointer, columns)
        }

        func button(_ title: String, action: (@MainActor (PhotoBrowser) -> Void)? = nil) {
            let button = Button(label: title)
            if let action {
                button.onClicked { [weak self] in
                    if let self { action(self) }
                }
            } else {
                button.sensitive = false
            }
            controls.append(button)
        }

        controls.append(Label("Out:"))
        configure(outputField, text: outputPath, columns: 32)
        outputField.tooltipText = "Output file"
        outputField.addController(outputFocus)
        controls.append(outputField)
        saveButton.sensitive = false
        saveButton.onClicked { [weak self] in self?.saveSelection() }
        controls.append(saveButton)
        controls.append(Label("rotate:"))
        button("L") { $0.apply(.turn(1)) }
        button("R") { $0.apply(.turn(3)) }
        button("Horizon") { $0.alignHorizon() }
        button("Crop") { $0.cropSelection() }
        button("AutoLevel") { $0.apply(.autoLevel) }
        button("Undo") { $0.apply(.undo) }
        button("Undo All") { $0.apply(.undoAll) }
        controls.append(Label("max size:"))
        let dimensions = Box(orientation: .horizontal, spacing: 6)
        configure(widthField, text: String(outputSize.width), columns: 6)
        configure(heightField, text: String(outputSize.height), columns: 6)
        gtk_editable_set_max_width_chars(widthField.opaquePointer, 6)
        gtk_editable_set_max_width_chars(heightField.opaquePointer, 6)
        dimensions.append(widthField)
        dimensions.append(Label("×"))
        dimensions.append(heightField)
        dimensions.addController(sizeFocus)
        let commit: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            if let size = enteredSize, size != outputSize {
                outputSize = size
                requests.invalidateOutputSize()
                if files.indices.contains(list.selection.selected) { showSelection(list.selection.selected) }
                dispatchJobs()
            }
            widthField.text = String(outputSize.width)
            heightField.text = String(outputSize.height)
        }
        widthField.onActivate(commit)
        heightField.onActivate(commit)
        sizeFocus.onLeave(commit)
        controls.append(dimensions)
        let help = Button(label: "?")
        help.onClicked { [weak self] in self?.showHelp() }
        controls.append(help)

        let toolbar = ScrolledWindow(child: row)
        toolbar.setPolicy(horizontal: GTK_POLICY_AUTOMATIC, vertical: GTK_POLICY_NEVER)
        return toolbar
    }

    private func openFolder(_ folder: URL) {
        settle?.cancel()
        selectedSource = nil
        loadingSources.removeAll()
        files.removeAll()
        list.replaceFiles([])
        self.folder = folder
        displayedIndex = nil
        saveButton.sensitive = false
        preview.setPaintable(nil)
        marks.imageChanged()
        message.visible = true
        window.title = "PhotoPick — " + folder.lastPathComponent
        let extensions: Set<String> = ["jpg", "jpeg", "png", "webp", "tif", "tiff", "bmp", "gif"]
        do {
            let directory = folder.path
            let entries = try FileManager.default.contentsOfDirectory(atPath: directory)
            files = entries.filter { name in
                guard !name.hasPrefix("."), let dot = name.lastIndex(of: "."),
                      extensions.contains(name[name.index(after: dot)...].lowercased()) else { return false }
                var info = stat()
                return lstat(directory + "/" + name, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
            }
            files.sort()
        } catch {
            requests.openFolder(count: 0)
            message.text = "Could not open " + folder.path + "\n" + error.localizedDescription
            return
        }

        requests.openFolder(count: files.count)
        list.replaceFiles(files)
        scroll.verticalAdjustment.value = 0
        if files.isEmpty {
            message.text = "No photos in " + folder.lastPathComponent
        } else {
            list.selection.selected = 0
            viewportChanged()
        }
    }

    private func saveSelection() {
        let index = list.selection.selected
        guard !saving, files.indices.contains(index), let photo = requests.selectedPreview?.image else { return }
        let source = folder.appendingPathComponent(files[index], isDirectory: false)
        let path = outputField.text
        guard !path.isEmpty, !path.hasSuffix("/") else {
            showSaveError("Enter an output filename.")
            return
        }

        saving = true
        saveButton.sensitive = false
        outputField.sensitive = false
        func checkDestination() {
            let destination = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            var directory: ObjCBool = false
            if FileManager.default.fileExists(atPath: destination.path, isDirectory: &directory) {
                if directory.boolValue {
                    finishSaving()
                    showSaveError("The output path is a directory. Enter a filename.")
                    return
                }
                confirm("Overwrite file?", body: destination.path, action: "Overwrite") { overwrite in
                    if overwrite {
                        self.write(photo, source: source, destination: destination, path: path, overwrite: true)
                    } else {
                        var next = JPEGExport.nextPath(path)
                        while FileManager.default.fileExists(atPath: (next as NSString).expandingTildeInPath) {
                            next = JPEGExport.nextPath(next)
                        }
                        self.outputField.text = next
                        self.finishSaving()
                    }
                }
            } else {
                write(photo, source: source, destination: destination, path: path, overwrite: false)
            }
        }
        if let previous = savedFiles[source] {
            confirm("Save this photo again?", body: "Previously saved to " + previous, action: "Save Again") { proceed in
                if proceed { checkDestination() } else { self.finishSaving() }
            }
        } else {
            checkDestination()
        }
    }

    private func showHelp() {
        if let helpWindow {
            helpWindow.present()
            return
        }
        let text: String
        if let url = Bundle.module.url(forResource: "help", withExtension: "txt"),
           let contents = try? String(contentsOf: url, encoding: .utf8) {
            text = contents
        } else {
            text = "Could not load the help text."
        }

        let helpWindow = ApplicationWindow(application: application, title: "PhotoPick Help", width: 760, height: 900)
        helpWindow.modal = true
        helpWindow.transientFor = window

        let textView = TextView()
        textView.text = text
        textView.editable = false
        textView.cursorVisible = false
        textView.wrapMode = .wordChar
        textView.justification = .left
        textView.setMargins(16)

        let textScroll = ScrolledWindow(child: textView)
        textScroll.setPolicy(horizontal: GTK_POLICY_NEVER, vertical: GTK_POLICY_AUTOMATIC)
        textScroll.hexpand = true
        textScroll.vexpand = true

        let ok = Button(label: "Ok")
        ok.onClicked { [weak self] in self?.helpWindow?.close() }
        let buttons = Box(orientation: .horizontal)
        buttons.halign = .end
        buttons.setMargins(12)
        buttons.append(ok)

        let content = Box(orientation: .vertical)
        content.append(textScroll)
        content.append(buttons)
        helpWindow.setContent(content)
        helpWindow.onCloseRequest { [weak self] in
            self?.helpWindow = nil
            return false
        }
        self.helpWindow = helpWindow
        helpWindow.present()
    }

    private func confirm(_ heading: String, body: String, action: String,
                         response: @escaping @MainActor (Bool) -> Void) {
        let dialog = AlertDialog(heading: heading, body: body)
        dialog.addResponse("cancel", label: "Cancel")
        dialog.addResponse("accept", label: action)
        dialog.closeResponse = "cancel"
        dialog.defaultResponse = "cancel"
        dialog.onResponse { response($0 == "accept") }
        dialog.present(window)
    }

    private func write(_ photo: PhotoLoader.Photo, source: URL, destination: URL, path: String, overwrite: Bool) {
        let image = JPEGExport.Image(texture: photo.texture)
        let app = Application.current
        app?.hold()
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try image.write(to: destination, overwrite: overwrite) }
            MainContext.idle {
                defer { app?.release() }
                self.finishSaving()
                switch result {
                case .success:
                    self.savedFiles[source] = path
                    self.list.refreshSavedFrames()
                    self.outputField.text = JPEGExport.nextPath(path)
                case .failure(let error):
                    self.showSaveError("Could not save " + path + "\n" + String(describing: error))
                }
            }
        }
    }

    private func finishSaving() {
        saving = false
        outputField.sensitive = true
        saveButton.sensitive = requests.selectedPreview?.image != nil
    }

    private func showSaveError(_ text: String) {
        let dialog = AlertDialog(heading: "Save failed", body: text)
        dialog.addResponse("close", label: "Close")
        dialog.present(window)
    }

    private func alignHorizon() {
        if marks.area.sensitive, let angle = marks.horizonAngle { apply(.horizon(angle)) }
    }

    private func cropSelection() {
        if marks.area.sensitive, let bounds = marks.cropSelection { apply(.crop(bounds)) }
    }

    private func apply(_ edit: Edit) {
        let index = list.selection.selected
        guard files.indices.contains(index) else { return }
        let url = folder.appendingPathComponent(files[index], isDirectory: false)
        guard transformations[url, default: Transformations()].apply(edit) else { return }
        switch edit {
        case .turn, .horizon, .crop: marks.clear()
        default: break
        }
        requests.invalidatePreview(index)
        showSelection(index)
        dispatchJobs()
    }

    private func select(_ index: Int) {
        requests.select(index)
        let url = folder.appendingPathComponent(files[index], isDirectory: false)
        if selectedSource?.url != url {
            let loading = loadingSources.values.first { $0.url == url }
            let source = loading ?? PhotoLoader.DecodedImage(url)
            selectedSource = source
            // A prefetched texture can already be visible without its original pixels.
            if loading != nil || requests.selectedPreview?.image != nil {
                DispatchQueue.global(qos: .userInitiated).async { [weak source] in
                    _ = source?.pixels()
                }
            }
        }
        showSelection(index)
        dispatchJobs()
    }

    private func showSelection(_ index: Int) {
        let cached = requests.selectedPreview
        let fileTitle = "PhotoPick — " + files[index]
        saveButton.sensitive = !saving && cached?.image != nil
        marks.area.sensitive = cached?.image != nil
        if let photo = cached?.image {
            preview.setPaintable(photo.texture)
            preview.alternativeText = files[index]
            displayedIndex = index
            window.title = fileTitle + (photo.timestamp.map { " (" + $0 + ")" } ?? "")
            message.visible = false
        } else {
            if displayedIndex != index {
                window.title = fileTitle
                if cached != nil {
                    preview.setPaintable(nil)
                    preview.alternativeText = nil
                    displayedIndex = nil
                }
            }
            message.visible = cached != nil
            if message.visible {
                message.text = "Could not read " + files[index]
            }
        }
        marks.imageChanged()
    }

    private func dispatchJobs() {
        while let job = requests.nextJob() {
            let url = folder.appendingPathComponent(files[job.index], isDirectory: false)
            let settings = job.kind == .preview
                ? RenderSettings(state: transformations[url]?.current ?? State(), size: outputSize) : nil
            let source: PhotoLoader.DecodedImage
            if job.kind == .preview, let selectedSource, selectedSource.url == url {
                source = selectedSource
            } else {
                source = PhotoLoader.DecodedImage(url)
            }
            if job.kind == .preview { loadingSources[job] = source }
            PhotoLoader.load(source, settings: settings) { [weak self] photo in
                guard let self else { return }
                loadingSources.removeValue(forKey: job)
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
