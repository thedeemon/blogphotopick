// Mutated on the GTK thread. Workers receive one immutable job at a time.
struct PhotoRequests<Image> {
    enum Kind: Hashable { case preview, thumbnail }

    struct Job: Hashable {
        let folder: Int
        let index: Int
        var revision = 0
        let kind: Kind
    }

    struct Preview {
        let image: Image? // A completed but unreadable file also occupies its slot.
    }

    enum Update {
        case none
        case selectedPreview
        case thumbnail(evicted: Int?)
    }

    private var folder = 0
    private var fileCount = 0
    private var previewOrder: [Int] = []
    private var revisions: [Int: Int] = [:]
    private var previews: [Int: Preview] = [:]
    var selectedPreview: Preview? { previewOrder.first.flatMap { previews[$0] } }

    // The bitmap itself lives in the thumbnail list's cache until eviction.
    private var thumbnailUse: [Int: Int] = [:]
    private var clock = 0
    private var active: [Job: Int] = [:]
    private var visible = 0..<0
    private var visibleToQueue = 0..<0
    private var lookahead = 0..<0
    private(set) var pendingThumbnails: [Int] = []

    mutating func openFolder(count: Int) {
        folder += 1
        fileCount = count
        previewOrder.removeAll()
        revisions.removeAll()
        previews.removeAll()
        thumbnailUse.removeAll()
        setViewport(0..<0)
        // Old reads still occupy worker slots until they return.
    }

    mutating func select(_ index: Int) {
        previewOrder = [index, index + 1, index - 1].filter { (0..<fileCount).contains($0) }
        previews = previews.filter { previewOrder.contains($0.key) }
    }

    mutating func invalidatePreview(_ index: Int) {
        revisions[index, default: 0] += 1
        previews.removeValue(forKey: index)
    }

    mutating func invalidateOutputSize() {
        for index in previewOrder { invalidatePreview(index) }
        // An older read for a former neighbor could become relevant again.
        for job in active.keys where job.folder == folder && job.kind == .preview && !previewOrder.contains(job.index) {
            invalidatePreview(job.index)
        }
    }

    mutating func setViewport(_ rows: Range<Int>) {
        visible = rows
        visibleToQueue = rows
        pendingThumbnails.removeAll(keepingCapacity: true)
        lookahead = rows.isEmpty ? 0..<0 : rows.upperBound..<min(rows.upperBound + 3, fileCount)
        for index in rows {
            clock += 1
            if thumbnailUse[index] != nil { thumbnailUse[index] = clock }
            let job = Job(folder: folder, index: index, kind: .thumbnail)
            if active[job] != nil { active[job] = clock }
        }
        refillVisibleQueue()
    }

    private mutating func refillVisibleQueue() {
        while pendingThumbnails.count < 20, let index = visibleToQueue.popFirst() {
            let job = Job(folder: folder, index: index, kind: .thumbnail)
            if thumbnailUse[index] == nil && active[job] == nil {
                pendingThumbnails.append(index)
            }
        }
    }

    mutating func nextJob() -> Job? {
        guard active.count < 4 else { return nil }
        for index in previewOrder where previews[index] == nil {
            let job = Job(folder: folder, index: index, revision: revisions[index, default: 0], kind: .preview)
            if active[job] == nil { return start(job) }
        }
        if !pendingThumbnails.isEmpty {
            let index = pendingThumbnails.removeFirst()
            refillVisibleQueue()
            return start(Job(folder: folder, index: index, kind: .thumbnail))
        }
        // Start speculative reads only after the visible rows have finished.
        if active.keys.contains(where: { $0.folder == folder && $0.kind == .thumbnail && visible.contains($0.index) }) {
            return nil
        }
        while let index = lookahead.popFirst() {
            let job = Job(folder: folder, index: index, kind: .thumbnail)
            if thumbnailUse[index] == nil && active[job] == nil { return start(job) }
        }
        return nil
    }

    private mutating func start(_ job: Job) -> Job {
        clock += 1
        active[job] = clock
        return job
    }

    mutating func finish(_ job: Job, image: Image?) -> Update {
        guard let lastUse = active.removeValue(forKey: job), job.folder == folder else { return .none }
        switch job.kind {
        case .preview:
            guard previewOrder.contains(job.index), job.revision == revisions[job.index, default: 0] else { return .none }
            previews[job.index] = Preview(image: image)
            return job.index == previewOrder.first ? .selectedPreview : .none
        case .thumbnail:
            thumbnailUse[job.index] = lastUse
            var evicted: Int?
            if thumbnailUse.count > 100 {
                evicted = thumbnailUse.min { $0.value < $1.value }?.key
                if let evicted { thumbnailUse.removeValue(forKey: evicted) }
            }
            return .thumbnail(evicted: evicted)
        }
    }
}
