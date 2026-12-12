import XCTest
@testable import InkCore

/// The image tool's newest photos over a fake library: prefetched without asking, the prompt only at the tool's first open, denied and
/// limited access, a change of the library, and a stale load never overwriting a newer one.
final class RecentPhotosTests: XCTestCase {
  final class FakeSource: PhotoLibrarySource {
    var access: PhotoAccess
    var onChange: (() -> Void)?
    var library: [String]
    var grants: PhotoAccess = .authorized
    private(set) var asks = 0
    private(set) var thumbnailRequests = 0
    /// Completions held until the test releases them (to interleave two loads).
    var held: [(String, (Data?) -> Void)] = []
    var holdThumbnails = false
    var limitedSheets = 0

    init(access: PhotoAccess, library: [String] = (0..<8).map { "photo-\($0)" }) {
      self.access = access
      self.library = library
    }

    func requestAccess(_ done: @escaping (PhotoAccess) -> Void) {
      asks += 1
      access = grants
      done(grants)
    }

    /// Listings held until the test releases them (the real library answers later, off the main thread).
    var heldListings: [() -> Void] = []
    var holdListings = false

    func recentIdentifiers(limit: Int, _ done: @escaping ([String]) -> Void) {
      let answer = { [unowned self] in done(self.access.canRead ? Array(self.library.prefix(limit)) : []) }
      if holdListings { heldListings.append(answer) } else { answer() }
    }

    func thumbnail(for id: String, side: Double, _ done: @escaping (Data?) -> Void) {
      thumbnailRequests += 1
      if holdThumbnails { held.append((id, done)) } else { done(Data(id.utf8)) }
    }

    func imageData(for id: String, _ done: @escaping (Data?) -> Void) { done(Data("full-\(id)".utf8)) }
    func manageLimitedSelection() { limitedSheets += 1 }
  }

  func testPrefetchFillsTheFiveNewestWithoutEverAsking() {
    let source = FakeSource(access: .authorized)
    let provider = RecentPhotosProvider(source: source)
    provider.prefetch()
    XCTAssertEqual(provider.recents.map { $0.id }, ["photo-0", "photo-1", "photo-2", "photo-3", "photo-4"], "five, newest first")
    XCTAssertEqual(provider.recents[2].thumbnail, Data("photo-2".utf8))
    XCTAssertFalse(provider.loading)
    XCTAssertEqual(source.asks, 0)
  }

  func testNeverAskedMeansNoPromptAtPrefetchAndOneAtTheFirstOpen() {
    let source = FakeSource(access: .notDetermined)
    let provider = RecentPhotosProvider(source: source)
    provider.prefetch()
    XCTAssertEqual(source.asks, 0, "opening a notebook never prompts")
    XCTAssertTrue(provider.recents.isEmpty)
    provider.prepareForPicker()
    XCTAssertEqual(source.asks, 1, "the image tool's first open asks")
    XCTAssertEqual(provider.access, .authorized)
    XCTAssertEqual(provider.recents.count, 5)
    provider.prepareForPicker()
    XCTAssertEqual(source.asks, 1, "and only once")
  }

  func testAPrefetchedStripIsNotLoadedAgainWhenTheToolOpens() {
    let source = FakeSource(access: .authorized)
    let provider = RecentPhotosProvider(source: source)
    provider.prefetch()
    let requests = source.thumbnailRequests
    provider.prepareForPicker()
    XCTAssertEqual(source.thumbnailRequests, requests, "already there: nothing is fetched again")
    XCTAssertEqual(provider.loads, 1)
  }

  func testDeniedLeavesTheGalleryOnly() {
    let source = FakeSource(access: .notDetermined)
    source.grants = .denied
    let provider = RecentPhotosProvider(source: source)
    provider.prepareForPicker()
    XCTAssertEqual(provider.access, .denied)
    XCTAssertTrue(provider.recents.isEmpty)
    XCTAssertFalse(provider.access.canRead)
    let already = RecentPhotosProvider(source: FakeSource(access: .denied))
    already.prefetch()
    already.prepareForPicker()
    XCTAssertTrue(already.recents.isEmpty)
  }

  func testLimitedAccessShowsTheSelectionAndCanOpenTheSystemSheet() {
    let source = FakeSource(access: .limited, library: ["a", "b"])
    let provider = RecentPhotosProvider(source: source)
    provider.prefetch()
    XCTAssertEqual(provider.recents.map { $0.id }, ["a", "b"], "fewer than five: what there is")
    provider.manageLimitedSelection()
    XCTAssertEqual(source.limitedSheets, 1)
  }

  func testAChangeOfTheLibraryReloadsTheStrip() {
    let source = FakeSource(access: .authorized)
    let provider = RecentPhotosProvider(source: source)
    var changes = 0
    provider.onChange = { changes += 1 }
    provider.prefetch()
    source.library.insert("fresh", at: 0)
    source.onChange?()
    XCTAssertEqual(provider.recents.first?.id, "fresh")
    XCTAssertEqual(provider.recents.count, 5)
    XCTAssertGreaterThan(changes, 0)
  }

  func testAStaleLoadNeverOverwritesANewerOne() {
    let source = FakeSource(access: .authorized)
    source.holdThumbnails = true
    let provider = RecentPhotosProvider(source: source)
    provider.prefetch()
    let first = source.held
    source.held = []
    source.library.insert("fresh", at: 0)
    source.onChange?()
    let second = source.held
    XCTAssertTrue(provider.loading)
    for (id, done) in second { done(Data(id.utf8)) }
    XCTAssertEqual(provider.recents.first?.id, "fresh")
    for (id, done) in first { done(Data(id.utf8)) }
    XCTAssertEqual(provider.recents.first?.id, "fresh", "the first load finished late and was ignored")
    XCTAssertFalse(provider.loading)
  }

  /// The listing answers later (PhotoKit off the main thread): until then the strip says it is loading (spinners, not "no photos"), and an
  /// older listing that answers after a newer one is ignored.
  func testTheListingIsAsynchronousLoadingMeanwhileAndALateOldAnswerIsIgnored() {
    let source = FakeSource(access: .authorized)
    source.holdListings = true
    let provider = RecentPhotosProvider(source: source)
    provider.prefetch()
    XCTAssertTrue(provider.loading, "the strip shows it is on its way")
    XCTAssertTrue(provider.recents.isEmpty)
    let old = source.heldListings
    source.heldListings = []
    source.library.insert("fresh", at: 0)
    source.onChange?()
    for answer in source.heldListings { answer() }
    XCTAssertEqual(provider.recents.first?.id, "fresh")
    XCTAssertFalse(provider.loading)
    let loads = provider.loads
    for answer in old { answer() }
    XCTAssertEqual(provider.loads, loads, "the stale listing made no load")
    XCTAssertEqual(provider.recents.first?.id, "fresh")
    XCTAssertFalse(provider.loading)
  }

  func testATapOnAThumbnailGetsTheFullPicture() {
    let source = FakeSource(access: .authorized)
    let provider = RecentPhotosProvider(source: source)
    provider.prefetch()
    var got: Data?
    provider.imageData(for: provider.recents[1]) { got = $0 }
    XCTAssertEqual(got, Data("full-photo-1".utf8))
  }
}
