import Foundation

/// One folder of the library. Folders hold notebooks (`NotebookRecord.folderID`) and other folders (`parentID`); they have no content of their own.
/// A value, like a notebook record: the library hands copies out and takes changes back through its methods.
public struct FolderRecord: Codable, Equatable, Identifiable {
  public var id: UUID
  /// The folder it is in (nil: the top of the library).
  public var parentID: UUID?
  public var name: String
  public var createdAt: Date
  /// The device's edit clock (last-writer-wins across devices, like a notebook's).
  public var editedAt: Date
  /// Set while a deletion waits for the server to be told; the folder is already gone from the screen's point of view.
  public var deletedAt: Date?
  /// The pending deletion also deletes what is inside (the server does it in one step).
  public var deletesContents = false
  /// The server's revision of this folder that this device last saw (0: never synced), and whether there are local changes to send.
  public var sync = SyncMark()

  public init(id: UUID = UUID(), parentID: UUID?, name: String, now: Date) {
    self.id = id
    self.parentID = parentID
    self.name = name
    createdAt = now
    editedAt = now
  }

  public var isDeleted: Bool { deletedAt != nil }
}

/// What a library screen shows for one level: the folders and the notebooks of one folder (or of the top), or the matches of a search across all of them.
public struct LibraryListing: Equatable {
  public var folders: [FolderRecord]
  public var notebooks: [NotebookRecord]
  public var isEmpty: Bool { folders.isEmpty && notebooks.isEmpty }
}
