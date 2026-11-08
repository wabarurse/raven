import UIKit
import XCTest
@testable import ravenh

/// The image tool's recent photos over a fake library: prefetch without a
/// prompt, ask on the tool's first open, limited / denied access, newest
/// three only, reload on library change, the data a tap inserts.
@MainActor
final class RecentPhotosTests: XCTestCase {
  final class FakeSource: PhotoLibrarySource {
    var onChange: (() -> Void)?
    var access: PhotoAccess
    var grantOnRequest: PhotoAccess
    var library: [String]
    private(set) var requests = 0
    private(set) var thumbnailLoads: [String] = []
    private(set) var managed = 0

    init(access: PhotoAccess, grantOnRequest: PhotoAccess = .authorized, library: [String] = ["p5", "p4", "p3", "p2", "p1"]) {
      self.access = access
      self.grantOnRequest = grantOnRequest
      self.library = library
    }

    func requestAccess() async -> PhotoAccess {
      requests += 1
      access = grantOnRequest
      return access
    }

    func recentIdentifiers(limit: Int) -> [String] { access.canRead ? Array(library.prefix(limit)) : [] }

    func thumbnail(for id: String, side: CGFloat) async -> UIImage? {
      thumbnailLoads.append(id)
      return UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in }
    }

    func imageData(for id: String) async -> Data? { Data(id.utf8) }

    func manageLimitedSelection() { managed += 1 }
  }

  private func settle(_ provider: RecentPhotosProvider) async {
    for _ in 0..<50 where provider.loading { try? await Task.sleep(nanoseconds: 10_000_000) }
  }

  func testPrefetchLoadsTheNewestThreeWithoutPrompting() async {
    let source = FakeSource(access: .authorized)
    let provider = RecentPhotosProvider(source: source)
    provider.prefetch()
    await settle(provider)
    XCTAssertEqual(provider.recents.map(\.id), ["p5", "p4", "p3"])
    XCTAssertEqual(source.requests, 0)
    XCTAssertEqual(provider.recents.first?.thumbnail.size.width, RecentPhotosProvider.thumbnailSide)

    // Opening the tool afterwards reuses them: no second decode.
    await provider.prepareForPicker()
    XCTAssertEqual(source.thumbnailLoads.count, 3)
    XCTAssertEqual(provider.recents.count, 3)
  }

  func testPrefetchNeverPromptsTheToolAsksOnFirstOpen() async {
    let source = FakeSource(access: .notDetermined)
    let provider = RecentPhotosProvider(source: source)
    provider.prefetch()
    await settle(provider)
    XCTAssertEqual(source.requests, 0, "opening a notebook must not pop the permission alert")
    XCTAssertTrue(provider.recents.isEmpty)

    await provider.prepareForPicker()
    XCTAssertEqual(source.requests, 1)
    XCTAssertEqual(provider.access, .authorized)
    XCTAssertEqual(provider.recents.map(\.id), ["p5", "p4", "p3"])
  }

  func testDeniedLeavesOnlyTheGallery() async {
    let source = FakeSource(access: .notDetermined, grantOnRequest: .denied)
    let provider = RecentPhotosProvider(source: source)
    await provider.prepareForPicker()
    XCTAssertEqual(provider.access, .denied)
    XCTAssertTrue(provider.recents.isEmpty)
    XCTAssertTrue(source.thumbnailLoads.isEmpty)
    // Already denied: never asks again.
    await provider.prepareForPicker()
    XCTAssertEqual(source.requests, 1)
  }

  func testLimitedShowsTheSelectionAndCanManageIt() async {
    let source = FakeSource(access: .limited, library: ["picked"])
    let provider = RecentPhotosProvider(source: source)
    await provider.prepareForPicker()
    XCTAssertEqual(provider.access, .limited)
    XCTAssertEqual(provider.recents.map(\.id), ["picked"])
    provider.manageLimitedSelection()
    XCTAssertEqual(source.managed, 1)

    // The user adds photos to the selection → the library change reloads the strip.
    source.library = ["new", "picked"]
    source.onChange?()
    await settle(provider)
    XCTAssertEqual(provider.recents.map(\.id), ["new", "picked"])
  }

  func testANewPhotoInTheLibraryRefreshesTheStrip() async {
    let source = FakeSource(access: .authorized)
    let provider = RecentPhotosProvider(source: source)
    provider.prefetch()
    await settle(provider)
    source.library.insert("p6", at: 0)
    source.onChange?()
    await settle(provider)
    XCTAssertEqual(provider.recents.map(\.id), ["p6", "p5", "p4"])
  }

  func testAccessRevokedClearsTheStrip() async {
    let source = FakeSource(access: .authorized)
    let provider = RecentPhotosProvider(source: source)
    provider.prefetch()
    await settle(provider)
    source.access = .denied
    await provider.prepareForPicker()
    XCTAssertTrue(provider.recents.isEmpty)
    XCTAssertEqual(provider.access, .denied)
  }

  func testTappingARecentPhotoYieldsItsImageData() async throws {
    let source = FakeSource(access: .authorized)
    let provider = RecentPhotosProvider(source: source)
    await provider.prepareForPicker()
    let first = try XCTUnwrap(provider.recents.first)
    let data = await provider.imageData(for: first)
    XCTAssertEqual(data.map { String(decoding: $0, as: UTF8.self) }, "p5")
  }

  func testInfoPlistExplainsPhotoAccess() throws {
    let usage = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "NSPhotoLibraryUsageDescription") as? String)
    XCTAssertFalse(usage.isEmpty)
  }
}
