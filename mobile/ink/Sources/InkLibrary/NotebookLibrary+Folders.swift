import Foundation

/// Folders. The library keeps the flat list (`index.folders`) and builds the tree locally, the way the server hands it out: a folder knows its parent,
/// nothing knows its children. A folder whose parent is not (or no longer) in the library counts as being at the top, and so does a notebook whose
/// folder is gone, so a half-synced library never hides anything.
extension NotebookLibrary {
  public static let maxFolderDepth = 32
  public static let maxFolderNameLength = 200

  // MARK: Reading

  /// Every folder that is not deleted.
  public var folders: [FolderRecord] { locked { index.folders.filter { !$0.isDeleted } } }

  /// Every folder record, deletions waiting for the server included (the sync's view).
  public var allFolders: [FolderRecord] { locked { index.folders } }

  public func folder(_ id: UUID) -> FolderRecord? { locked { index.folders.first { $0.id == id } } }

  /// The live folder with this id (nil for none or a deleted one).
  public func folderOf(_ id: UUID) -> FolderRecord? { locked { liveFolder(id) } }

  /// Something is waiting for the server: a notebook or a folder.
  public var hasUnsynced: Bool { locked { index.notebooks.contains { $0.sync.dirty } || index.folders.contains { $0.sync.dirty } } }

  /// The folder a notebook is shown in: its own when that is a live folder, else the top.
  public func folderID(of record: NotebookRecord) -> UUID? { locked { record.folderID.flatMap { liveFolder($0)?.id } } }

  /// The folder a folder is shown in: its parent when that is a live folder, else the top.
  public func parentID(of folder: FolderRecord) -> UUID? { locked { parent(of: folder) } }

  /// The folders from the top down to `id`, `id` last (empty for the top).
  public func path(to id: UUID?) -> [FolderRecord] {
    locked {
      var path: [FolderRecord] = []
      var at = id.flatMap { liveFolder($0) }
      while let folder = at, path.count < Self.maxFolderDepth {
        path.insert(folder, at: 0)
        at = folder.parentID.flatMap { liveFolder($0) }
      }
      return path
    }
  }

  /// "math117 / Problem Sets": where a folder is, for a search result.
  public func pathText(to id: UUID?) -> String { path(to: id).map { $0.name }.joined(separator: " / ") }

  /// The notebooks inside `folder` and everything below it (how many a folder tile says it holds).
  public func notebookCounts() -> [UUID: Int] {
    locked {
      var direct: [UUID: Int] = [:]
      for record in index.notebooks where !record.isDeleted {
        if let id = record.folderID.flatMap({ liveFolder($0)?.id }) { direct[id, default: 0] += 1 }
      }
      var total = direct
      for folder in index.folders where !folder.isDeleted {
        let own = direct[folder.id] ?? 0
        guard own > 0 else { continue }
        var at = folder.parentID.flatMap { liveFolder($0) }
        var steps = 0
        while let up = at, steps < Self.maxFolderDepth {
          total[up.id, default: 0] += own
          at = up.parentID.flatMap { liveFolder($0) }
          steps += 1
        }
      }
      return total
    }
  }

  /// The ids of `id` and every live folder below it.
  public func subtree(of id: UUID) -> Set<UUID> {
    locked {
      var seen: Set<UUID> = [id]
      var frontier = [id]
      while let next = frontier.popLast() {
        for child in index.folders where !child.isDeleted && child.parentID == next && !seen.contains(child.id) {
          seen.insert(child.id)
          frontier.append(child.id)
        }
      }
      return seen
    }
  }

  // MARK: Changing

  /// A new folder named `name` inside `parent` (nil: the top). A sibling with that name (any case) refuses it.
  @discardableResult
  public func createFolder(name: String, in parent: UUID? = nil, id: UUID = UUID()) throws -> FolderRecord {
    try locked {
      let name = try Self.cleanFolderName(name)
      let parent = parent.flatMap { liveFolder($0)?.id }
      try ensureNameFree(name, under: parent, except: nil)
      try ensureDepth(of: parent, below: 0)
      let folder = FolderRecord(id: id, parentID: parent, name: name, now: now())
      index.folders.append(folder)
      save()
      notifyChanged()
      return folder
    }
  }

  public func renameFolder(_ id: UUID, to name: String) throws {
    try locked {
      guard let folder = liveFolder(id) else { throw Failure.missingFolder(id) }
      let name = try Self.cleanFolderName(name)
      if name == folder.name { return }
      try ensureNameFree(name, under: parent(of: folder), except: id)
      editFolder(id) { $0.name = name }
    }
  }

  /// Moves a folder (nil: to the top). Into itself or one of its own folders is refused, and so is a tree deeper than 32 levels or a name that is taken there.
  public func moveFolder(_ id: UUID, to parent: UUID?) throws {
    try locked {
      guard let folder = liveFolder(id) else { throw Failure.missingFolder(id) }
      let target = parent.flatMap { liveFolder($0)?.id }
      if let target, subtree(of: id).contains(target) { throw Failure.folderCycle }
      if target == self.parent(of: folder) { return }
      try ensureNameFree(folder.name, under: target, except: id)
      try ensureDepth(of: target, below: height(of: id))
      editFolder(id) { $0.parentID = target }
    }
  }

  /// Moves a notebook into a folder (nil: to the top). A notebook edit, so it travels like one.
  public func moveNotebook(_ id: UUID, to folder: UUID?) throws {
    try locked {
      guard record(id) != nil else { throw Failure.missing(id) }
      let target = folder.flatMap { liveFolder($0)?.id }
      if folder != nil, target == nil { throw Failure.missingFolder(folder!) }
      if let current = record(id), folderID(of: current) == target { return }
      edit(id) { $0.folderID = target }
    }
  }

  /// Deletes a folder. By default what is in it goes up to its parent (the server does the same, in one step); with `contents` the notebooks and folders
  /// inside are deleted too, at any depth.
  public func deleteFolder(_ id: UUID, contents: Bool = false) {
    locked {
      guard let folder = liveFolder(id) else { return }
      let parent = self.parent(of: folder)
      if contents {
        let ids = subtree(of: id)
        for record in index.notebooks where !record.isDeleted && record.folderID.map({ ids.contains($0) }) == true { delete(record.id) }
        for inner in index.folders where ids.contains(inner.id) && inner.id != id { removeOrTombstone(inner.id, contents: false) }
      } else {
        for child in index.folders where !child.isDeleted && child.parentID == id {
          let name = freeName(child.name, under: parent, except: child.id)
          // What the server does in the same step: no edit of the child's own, so nothing extra is sent.
          updateFolder(child.id) { $0.parentID = parent; $0.name = name }
        }
        for record in index.notebooks where !record.isDeleted && record.folderID == id {
          update(record.id) { $0.folderID = parent }
        }
      }
      removeOrTombstone(id, contents: contents)
    }
  }

  // MARK: The sync's calls

  /// Changes a folder without making it a local change (what the server says, bookkeeping).
  public func updateFolder(_ id: UUID, _ change: (inout FolderRecord) -> Void) {
    locked {
      guard let at = index.folders.firstIndex(where: { $0.id == id }) else { return }
      change(&index.folders[at])
      save()
    }
    notifyChanged()
  }

  public func insertFolder(_ folder: FolderRecord) {
    locked {
      index.folders.removeAll { $0.id == folder.id }
      index.folders.append(folder)
      save()
    }
    notifyChanged()
  }

  /// Forgets a folder entirely (the server confirmed its deletion, or deleted it). Whatever still points at it here goes to its nearest live parent, as the
  /// server does with a deleted folder's contents: a notebook moved into it offline on this device then reaches the server in that parent, not at the top.
  /// Not a local edit: a notebook that was already waiting to sync sends its new place, the others get theirs from the server's own move.
  public func purgeFolder(_ id: UUID) {
    locked {
      var parent = index.folders.first { $0.id == id }?.parentID
      for _ in 0..<Self.maxFolderDepth {
        guard let above = parent, liveFolder(above) == nil else { break }
        parent = index.folders.first { $0.id == above }?.parentID
      }
      if let above = parent, liveFolder(above) == nil { parent = nil }
      for at in index.notebooks.indices where index.notebooks[at].folderID == id { index.notebooks[at].folderID = parent }
      for at in index.folders.indices where index.folders[at].parentID == id { index.folders[at].parentID = parent }
      index.folders.removeAll { $0.id == id }
      save()
    }
    notifyChanged()
  }

  // MARK: What a screen shows

  /// The notebooks and folders of `folder` (nil: the top), or, with a `search`, every notebook and folder of the library whose title or name matches, whatever its
  /// folder. Section and sort as the library's own (`records(in:search:sort:)`); the bookmarked section is flat, folders left out.
  public func listing(in folder: UUID?, section: LibrarySection = .all, search: String = "", sort: LibrarySort = .modified) -> LibraryListing {
    locked {
      let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
      let searching = !query.isEmpty
      var notebooks = records(in: section, search: search, sort: sort)
      var folders: [FolderRecord] = []
      if searching {
        folders = self.folders.filter { $0.name.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
      } else if section == .all {
        notebooks = notebooks.filter { folderID(of: $0) == folder }
        folders = self.folders.filter { parentID(of: $0) == folder }
      }
      if section != .all { folders = [] }
      folders.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
      return LibraryListing(folders: folders, notebooks: notebooks)
    }
  }

  // MARK: Internals

  /// Callers hold the lock.
  func liveFolder(_ id: UUID) -> FolderRecord? { index.folders.first { $0.id == id && !$0.isDeleted } }

  /// A folder's live parent; nil (the top) also for a folder caught in a loop. The server never stores one, but between a pull and the push that follows,
  /// this device can briefly hold another device's move next to its own opposite one (X under Y from the server, Y under X here): the push resolves it, and
  /// until then both folders show at the top instead of vanishing with everything in them.
  private func parent(of folder: FolderRecord) -> UUID? {
    guard let parent = folder.parentID.flatMap({ liveFolder($0)?.id }) else { return nil }
    var at: UUID? = parent
    for _ in 0..<Self.maxFolderDepth {
      guard let current = at else { return parent }
      if current == folder.id { return nil }
      at = liveFolder(current)?.parentID
    }
    return parent
  }

  static func cleanFolderName(_ raw: String) throws -> String {
    let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if name.isEmpty { throw Failure.emptyFolderName }
    if name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) { throw Failure.emptyFolderName }
    // The server counts Unicode scalars (Go runes), not characters: "é" typed as e + accent is one character and two scalars. Whole characters
    // are dropped from the end until it fits, so a name the server would refuse (and the sync re-send forever) never leaves this device.
    var cut = name.prefix(maxFolderNameLength)
    while cut.unicodeScalars.count > maxFolderNameLength { cut = cut.dropLast() }
    return String(cut).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func nameTaken(_ name: String, under parent: UUID?, except: UUID?) -> Bool {
    index.folders.contains { !$0.isDeleted && $0.id != except && self.parent(of: $0) == parent && $0.name.caseInsensitiveCompare(name) == .orderedSame }
  }

  private func ensureNameFree(_ name: String, under parent: UUID?, except: UUID?) throws {
    if nameTaken(name, under: parent, except: except) { throw Failure.folderNameTaken(name) }
  }

  /// `name`, or `name 2`, `name 3` …: the first one no sibling under `parent` has.
  private func freeName(_ name: String, under parent: UUID?, except: UUID?) -> String {
    var candidate = name
    var n = 2
    while nameTaken(candidate, under: parent, except: except) {
      candidate = "\(String(name.prefix(Self.maxFolderNameLength - 4))) \(n)"
      n += 1
    }
    return candidate
  }

  private func depth(of id: UUID?) -> Int { id == nil ? 0 : path(to: id).count }

  /// The levels of folders below `id`.
  private func height(of id: UUID) -> Int {
    var best = 0
    var level = [id]
    while !level.isEmpty, best <= Self.maxFolderDepth {
      let next = index.folders.filter { !$0.isDeleted && level.contains($0.parentID ?? UUID()) }.map { $0.id }
      if next.isEmpty { break }
      best += 1
      level = next
    }
    return best
  }

  private func ensureDepth(of parent: UUID?, below height: Int) throws {
    if depth(of: parent) + 1 + height > Self.maxFolderDepth { throw Failure.folderTooDeep }
  }

  /// A folder edit: a local change for the sync.
  private func editFolder(_ id: UUID, _ change: (inout FolderRecord) -> Void) {
    updateFolder(id) { folder in
      change(&folder)
      folder.editedAt = self.now()
      folder.sync.dirty = true
    }
  }

  private func removeOrTombstone(_ id: UUID, contents: Bool) {
    guard let folder = folder(id) else { return }
    if folder.sync.serverRevision == 0 {
      purgeFolder(id)
    } else {
      editFolder(id) { $0.deletedAt = self.now(); $0.deletesContents = contents }
    }
  }
}
