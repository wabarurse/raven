import XCTest
@testable import ravenNotes

/// `Knowledge` (links, rename, search, excerpts) against shared/notesEngine's
/// knowledge.ts, through the terminal app's golden files: hand-written cases
/// plus thousands of generated strings (tui/golden/expected/knowledge.json,
/// scripts/tui-golden/knowledge.ts), and the rename run over node:sqlite
/// (rename.json). Offsets are UTF-16 code units on both sides.
final class KnowledgeGoldenTests: XCTestCase {
  private static var cached: [String: Any]?
  private func golden() throws -> [String: Any] {
    if let cached = Self.cached { return cached }
    let loaded = try XCTUnwrap(try Golden.tui("expected/knowledge.json") as? [String: Any])
    Self.cached = loaded
    return loaded
  }

  private func json(_ metadata: NoteMetadata) -> [String: Any] {
    [
      "headings": metadata.headings.map { ["title": $0.title, "level": $0.level, "from": $0.from, "to": $0.to] as [String: Any] },
      "blocks": metadata.blocks.map { ["id": $0.id, "from": $0.from, "to": $0.to] as [String: Any] },
      "tags": metadata.tags,
      "aliases": metadata.aliases,
      "references": metadata.references.map(json),
    ]
  }

  private func json(_ ref: NoteReference) -> [String: Any] {
    ["from": ref.from, "to": ref.to, "target": ref.target, "alias": ref.alias ?? NSNull(), "embed": ref.embed]
  }

  /// Fails the test with the first few differing cases, not thousands of lines.
  private func check(_ label: String, _ cases: [[String: Any]], _ run: ([String: Any]) -> (expected: Any, actual: Any)) {
    var failures: [String] = []
    for (index, input) in cases.enumerated() {
      let (expected, actual) = run(input)
      if let diff = JSONDiff.first(expected, actual) { failures.append("#\(index) \(JSONDiff.describe(input).prefix(160)) → \(diff)") }
    }
    XCTAssertTrue(failures.isEmpty, "\(label): \(failures.count) of \(cases.count) differ. \(failures.prefix(3).joined(separator: " ‖ "))")
    XCTAssertFalse(cases.isEmpty, "\(label): no cases")
  }

  func testMaskAndParseMatchTheEngine() throws {
    let golden = try golden()
    for key in ["parse", "generatedParse"] {
      let cases = try XCTUnwrap(golden[key] as? [[String: Any]])
      check("\(key) mask", cases) { input in
        (input["mask"] as Any, Knowledge.proseMask(input["content"] as? String ?? ""))
      }
      check("\(key) metadata", cases) { input in
        (input["metadata"] as Any, json(Knowledge.parseNote(input["content"] as? String ?? "")))
      }
    }
  }

  func testStripAndExcerptMatchTheEngine() throws {
    let golden = try golden()
    check("strip", try XCTUnwrap(golden["strip"] as? [[String: Any]])) { input in
      (input["text"] as Any, Knowledge.stripMarkdown(input["markdown"] as? String ?? ""))
    }
    check("excerpt", try XCTUnwrap(golden["excerpt"] as? [[String: Any]])) { input in
      let content = input["content"] as? String ?? "", offset = input["offset"] as? Int ?? 0
      let actual = (input["length"] as? Int).map { Knowledge.excerpt(content, offset, length: $0) } ?? Knowledge.excerpt(content, offset)
      return (input["excerpt"] as Any, actual)
    }
  }

  func testVaultsResolveRenameAndSearchLikeTheEngine() throws {
    let vaults = try XCTUnwrap(try golden()["vaults"] as? [[String: Any]])
    XCTAssertGreaterThan(vaults.count, 60)
    func index(_ vault: [String: Any]) -> NoteIndex {
      Knowledge.buildIndex((vault["notes"] as? [[String: Any]] ?? []).map {
        NoteDocument(id: $0["id"] as? String ?? "", title: $0["title"] as? String ?? "", content: $0["content"] as? String ?? "")
      })
    }
    check("references", vaults) { vault in
      let built = index(vault)
      let actual = built.references.map { ref -> [String: Any] in
        var row = json(ref.reference)
        row["sourceId"] = ref.sourceId
        row["targetId"] = ref.targetId ?? NSNull()
        row["destination"] = ref.destination ?? NSNull()
        row["ambiguous"] = ref.ambiguous
        return row
      }
      return (vault["references"] as Any, actual)
    }
    check("resolve", vaults) { vault in
      let built = index(vault)
      let actual = (vault["resolve"] as? [[String: Any]] ?? []).map { ask -> [String: Any] in
        let sourceId = ask["sourceId"] as? String ?? "", target = ask["target"] as? String ?? ""
        let found = Knowledge.resolveTarget(built, sourceId: sourceId, target: target)
        return ["sourceId": sourceId, "target": target, "noteId": found.note?.id ?? NSNull(), "destination": found.destination ?? NSNull(), "ambiguous": found.ambiguous, "section": found.section]
      }
      return (vault["resolve"] as Any, actual)
    }
    check("rename", vaults) { vault in
      let built = index(vault)
      let actual = (vault["rename"] as? [[String: Any]] ?? []).map { ask -> [String: Any] in
        let targetId = ask["targetId"] as? String ?? "", title = ask["title"] as? String ?? ""
        return ["targetId": targetId, "title": title, "updates": Knowledge.renameReferences(built, targetId: targetId, title: title).map { ["id": $0.id, "content": $0.content] }]
      }
      return (vault["rename"] as Any, actual)
    }
    check("search", vaults) { vault in
      let built = index(vault)
      let actual = (vault["search"] as? [[String: Any]] ?? []).map { ask -> [String: Any] in
        let query = ask["query"] as? String ?? ""
        return ["query": query, "results": Knowledge.search(built, query).map { ["id": $0.note.id, "offset": $0.offset, "excerpt": $0.excerpt, "score": $0.score] as [String: Any] }]
      }
      return (vault["search"] as Any, actual)
    }
  }

  /// `localeCompare` in the generator's locale: the order titles sort in and search results tie-break on.
  func testTitlesCompareLikeLocaleCompare() throws {
    let lists = try XCTUnwrap(try golden()["compare"] as? [[String]])
    XCTAssertFalse(lists.isEmpty)
    for sorted in lists {
      let again = sorted.shuffled().sorted { Collation.compare($0, $1) == .orderedAscending }
      // Strings that compare equal may come back in either order: compare by collation, not identity.
      for (expected, actual) in zip(sorted, again) where Collation.compare(expected, actual) != .orderedSame {
        XCTFail("order differs from localeCompare: expected \(sorted.prefix(40)), got \(again.prefix(40))")
        break
      }
    }
  }

  /// repo.ts `updateNote` with a title: which rows change, to what text, with which stamps.
  func testRenamingANoteRewritesItsLinksLikeTheEngine() throws {
    let cases = try XCTUnwrap((try Golden.tui("expected/rename.json") as? [String: Any])?["cases"] as? [[String: Any]])
    XCTAssertGreaterThanOrEqual(cases.count, 10)
    for input in cases {
      let name = input["name"] as? String ?? ""
      let clockMs = try XCTUnwrap(input["clock"] as? Double)
      let stack = try TestStack(now: { Date(timeIntervalSince1970: clockMs / 1000) })
      for (at, row) in (input["notes"] as? [[String: Any]] ?? []).enumerated() {
        let made = Timestamps.iso(ms: Int64(clockMs) - 86_400_000 + Int64(at) * 1000)
        try stack.db.run("INSERT INTO notes (id, title, content, is_pinned, is_deleted, created_at, updated_at, dirty) VALUES (?, ?, ?, 0, ?, ?, ?, 0)",
                         [row["id"], row["title"], row["content"], row["deleted"] as? Bool == true ? 1 : 0, made, made])
      }
      var steps: [[String: Any]] = []
      for step in input["input"] as? [[String: Any]] ?? [] {
        let returned = try stack.repo.updateNote(step["id"] as? String ?? "", NoteWrite(title: step["title"] as? String, content: step["content"] as? String))
        steps.append([
          "returned": returned.map { ["id": $0.id, "title": $0.title, "content": $0.content, "updatedAt": $0.updatedAt] } ?? NSNull(),
          "rows": try stack.dump("SELECT id, title, content, is_deleted, updated_at, dirty FROM notes ORDER BY id"),
        ])
      }
      XCTAssertJSONEqual(input["steps"] as Any, steps, "\"\(name)\":")
    }
  }
}
