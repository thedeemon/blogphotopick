import Adwaita

@MainActor
final class ThumbnailList {
    let selection = SingleSelection(model: StringList())
    let view: ListView

    @MainActor private final class Row {
        let box = Box(orientation: .vertical, spacing: 2)
        let picture = Picture()
        let savedFrame = DrawingArea()
        let caption = Label("")
        var index: Int?

        init() {
            picture.contentFit = GTK_CONTENT_FIT_CONTAIN
            let frame = Overlay()
            frame.child = Box(orientation: .vertical)
            frame.setSizeRequest(height: 94)
            frame.addOverlay(picture)
            gtk_widget_set_can_target(savedFrame.widgetPointer, 0)
            savedFrame.setDrawFunc { cr, width, height in
                cr.setSourceRGB(0, 1, 0)
                cr.setLineWidth(2)
                cr.rectangle(x: 1, y: 1, width: Double(width) - 2, height: Double(height) - 2)
                cr.stroke()
            }
            frame.addOverlay(savedFrame)
            caption.ellipsize = PANGO_ELLIPSIZE_MIDDLE
            caption.maxWidthChars = 18
            box.append(frame)
            box.append(caption)
        }
    }

    private var rows: [OpaquePointer: Row] = [:]
    private var thumbnails: [Int: Texture] = [:]
    private var names = StringList()

    private let isSaved: (String) -> Bool

    init(isSaved: @escaping (String) -> Bool) {
        self.isSaved = isSaved
        let factory = SignalListItemFactory()
        view = ListView(model: selection, factory: factory)
        selection.autoselect = false
        factory.onSetup { [weak self] item in
            let row = Row()
            self?.rows[item.opaquePointer] = row
            item.child = row.box
        }
        factory.onBind { [weak self] item in
            guard let self, let row = rows[item.opaquePointer] else { return }
            let index = item.position
            row.index = index
            let name = names.getString(index) ?? ""
            row.caption.text = name
            row.savedFrame.visible = isSaved(name)
            row.box.tooltipText = name
            row.picture.setPaintable(thumbnails[index])
        }
        factory.onUnbind { [weak self] item in
            guard let row = self?.rows[item.opaquePointer] else { return }
            row.index = nil
            row.picture.setPaintable(nil)
        }
        factory.onTeardown { [weak self] item in
            self?.rows.removeValue(forKey: item.opaquePointer)
        }
    }

    func replaceFiles(_ filenames: [String]) {
        thumbnails.removeAll()
        // Populate the model before attaching it, so the view receives one change.
        names = StringList(filenames)
        gtk_single_selection_set_model(selection.opaquePointer, names.listModelPointer)
    }

    func setThumbnail(_ texture: Texture?, at index: Int) {
        thumbnails[index] = texture
        for row in rows.values where row.index == index {
            row.picture.setPaintable(texture)
        }
    }

    func refreshSavedFrames() {
        for row in rows.values where row.index != nil {
            row.savedFrame.visible = isSaved(row.caption.text)
        }
    }

    func visibleRows() -> Range<Int> {
        // GTK also binds spare rows outside the viewport. Only request images
        // for rows whose allocated rectangle intersects the list's visible area.
        let height = Float(gtk_widget_get_height(view.widgetPointer))
        var first = Int.max
        var last = -1
        for row in rows.values {
            guard let index = row.index, let parent = gtk_widget_get_parent(row.box.widgetPointer),
                  gtk_widget_get_mapped(parent) != 0 else { continue }
            var bounds = graphene_rect_t()
            guard gtk_widget_compute_bounds(parent, view.widgetPointer, &bounds) != 0,
                  bounds.size.height > 0, bounds.origin.y < height,
                  bounds.origin.y + bounds.size.height > 0 else { continue }
            first = min(first, index)
            last = max(last, index)
        }
        return first <= last ? first..<(last + 1) : 0..<0
    }
}
