import Testing
@testable import PhotoPick

private typealias Requests = PhotoRequests<Int>

private func takeJob(_ requests: inout Requests) throws -> Requests.Job {
    let job = requests.nextJob()
    return try #require(job)
}

@Test func viewportQueueIsBoundedAndSkipsStaleRequests() throws {
    var requests = Requests()
    requests.openFolder(count: 160)
    requests.setViewport(0..<30)
    #expect(requests.pendingThumbnails == Array(0..<20))
    let first = try (0..<4).map { _ in try takeJob(&requests) }
    #expect(requests.nextJob() == nil)
    requests.setViewport(3..<5)
    #expect(requests.pendingThumbnails == [4]) // Row 3 is already running.
    _ = requests.finish(first[0], image: 0)
    let visible = try takeJob(&requests)
    #expect(visible.index == 4)
    _ = requests.finish(visible, image: 4)
    #expect(requests.nextJob() == nil) // Row 3 still precedes speculative reads.
    for job in first.dropFirst() { _ = requests.finish(job, image: job.index) }
    let ahead = try (0..<3).map { _ in try takeJob(&requests) }
    #expect(ahead.map(\.index) == [5, 6, 7])
    #expect(requests.nextJob() == nil)
}

@Test func hundredThumbnailsRetainRecentlyRevisitedRows() throws {
    var requests = Requests()
    requests.openFolder(count: 101)
    requests.setViewport(0..<97)
    for index in 0..<100 {
        let job = try takeJob(&requests)
        #expect(job.index == index)
        guard case .thumbnail(nil) = requests.finish(job, image: index) else {
            Issue.record("Evicted before capacity")
            return
        }
    }
    requests.setViewport(0..<1) // Refresh the oldest entry.
    #expect(requests.nextJob() == nil)
    requests.setViewport(100..<101)
    let last = try takeJob(&requests)
    guard case .thumbnail(let evicted) = requests.finish(last, image: 100) else {
        Issue.record("Expected a thumbnail update")
        return
    }
    #expect(evicted == 1)
    requests.setViewport(0..<2)
    #expect(requests.nextJob()?.index == 1)
}

@Test func selectionReusesReadyAndInFlightNeighbors() throws {
    var requests = Requests()
    requests.openFolder(count: 10)
    requests.setViewport(6..<8)
    requests.select(2)
    let jobs = try (0..<3).map { _ in try takeJob(&requests) }
    #expect(jobs.map(\.index) == [2, 3, 1])
    #expect(jobs.allSatisfy { $0.kind == .preview })
    _ = requests.finish(jobs[0], image: 2)
    _ = requests.finish(jobs[1], image: 3)
    requests.select(3)
    #expect(requests.selectedPreview?.image == 3)
    let four = try takeJob(&requests)
    #expect(four.index == 4 && four.kind == .preview)
    requests.select(4) // Promote the in-flight neighbor without issuing a second decode.
    #expect(requests.selectedPreview == nil)
    let five = try takeJob(&requests)
    #expect(five.index == 5)
    #expect(requests.nextJob()?.kind == .thumbnail)
    _ = requests.finish(jobs[2], image: 1)
    #expect(requests.selectedPreview == nil)
    _ = requests.finish(four, image: 4)
    #expect(requests.selectedPreview?.image == 4)
    requests.select(3)
    #expect(requests.selectedPreview?.image == 3)
    #expect(requests.nextJob()?.index == 2) // Left the three-preview window and was evicted.
}

@Test func oldFolderCompletionsReleaseSlotsWithoutPublishing() throws {
    var requests = Requests()
    requests.openFolder(count: 5)
    requests.select(0)
    requests.setViewport(0..<3)
    let old = try (0..<4).map { _ in try takeJob(&requests) }
    requests.openFolder(count: 1)
    requests.select(0)
    #expect(requests.nextJob() == nil)
    for job in old {
        guard case .none = requests.finish(job, image: 99) else {
            Issue.record("Published a result for the old folder")
            return
        }
    }
    #expect(requests.selectedPreview == nil)
    let new = try takeJob(&requests)
    #expect(new.index == 0 && new.kind == .preview)
    #expect(requests.nextJob() == nil)
}
