#if canImport(UIKit)
import Foundation
import InkCore
import InkAsk

/// Launch flags, read from the process's arguments (`-RAVENINK_UI_TEST 1`), so UI tests and a
/// reviewer can start the app in a known state.
///
///   -RAVENINK_UI_TEST 1      publish the readout label (camera, pages, frame statistics, content)
///   -RAVENINK_HUD 1          start with the debug HUD visible
///   -RAVENINK_PAGES n        a notebook of n pages (default 5)
///   -RAVENINK_START bottom   open at the end of the notebook (default: top)
///   -RAVENINK_OPEN title     open the library notebook of this title at launch (with -RAVENINK_LIBRARY 1)
///   -RAVENINK_CAMERA "x,y,zoom"  open with the camera's centre at notebook point (x, y) and this zoom (screen points per page unit)
///   -RAVENINK_IMPORT_GOODNOTES paths  import these .goodnotes files (separated by "|") into the library at launch (what the library's import button does after the picker)
///   -RAVENINK_IMPORT_DELAY s  a pause of s seconds before each file of an import (a UI test watches and cancels the progress)
///   -RAVENINK_PAGE n         open with page n (1-based) at the top of the screen (the Goodnotes import's screenshots)
///   -RAVENINK_STROKES n      fill every page with n generated handwriting strokes
///   -RAVENINK_CALIBRATION 1  page 1 is blank paper with the calibration pattern (handwriting goes below it)
///   -RAVENINK_SEED n         seed of the generated strokes (default 1; page i uses seed + i)
///   -RAVENINK_SAVE name      after the content is made, save the notebook to Documents/name
///   -RAVENINK_LOAD name      open Documents/name instead of generating content
///   -RAVENINK_NOTEBOOK name  open (and autosave to) the notebook directory Documents/name.inkbook; without it the
///                            app uses Documents/notebook.inkbook, except that a test run (-RAVENINK_UI_TEST) or a
///                            generated-content run keeps nothing on disk
///   -RAVENINK_FRESH 1        delete that notebook and the test settings before opening
///   -RAVENINK_PENCIL_ONLY 0  start with "draw with Pencil only" off (a finger draws; two fingers move)
///   -RAVENINK_ERASER "k=v,..." the eraser in hand: size (page units, the diameter), mode (precise or stroke), autoDeselect (true or false)
///   -RAVENINK_TOOL eraser    start with this tool in hand (pen is the default)
///   -RAVENINK_TEST_IMAGE WxH the toolbar's image button inserts a generated W x H picture (four coloured quadrants; a different
///                            one each time) instead of opening the photo picker, which a UI test cannot drive; "1" is 1200x800
///   -RAVENINK_TEST_PDF n     the toolbar's pdf button imports a generated PDF of n pages (Letter, A4 landscape, Letter turned a quarter, a cropped page,
///                            repeating) instead of opening the document picker, which a UI test cannot drive; "encrypted" is a PDF that needs a
///                            password (refused), "broken" bytes that are no PDF; each press imports again
///   -RAVENINK_LIBRARY 1      a UI-test run that starts in the notebook LIBRARY (a throwaway one in the temporary directory, empty; -RAVENINK_FRESH 1 empties it)
///                            instead of straight in one scratch notebook, so the library, the tabs and the settings can be driven
///   -RAVEN_TEST_API_URL url  the one server a test run may talk to (also read from the environment); without it a test run has no server
///   -RAVENINK_FAKE_PHOTOS m  the image tool's photo strip comes from a generated library instead of the user's: 1 (access granted),
///                            limited, denied, or ask (never asked: granted when the tool first opens)
///   -RAVENINK_UNION_FETCH 0  make the ink shaders without framebuffer fetch (every segment composites on its own: what the simulator
///                            runs) on a device that has it, to tell on the glass whether a drawing difference is the exact union's
///   -RAVENINK_FAKE_SCANS m   the scan button's scanner is a generated one (UI tests): 1 (two generated pages a scan), unsupported (like a device with no camera: no
///                            button) or denied (like a camera the person refused: the notice)
///   -RAVENINK_FAKE_HNOTES 1  the settings' "Import from ravenh" reads three generated notebooks (real PencilKit drawings, made on the device) instead of the server
///   -RAVENINK_FAKE_ORCA url  ask talks to this server (scripts/fake-orca.ts on 127.0.0.1) and to no other: an address whose host is not this machine is ignored
///   -RAVENINK_BACKDROP spec  page 1 gets this picture at a place: "/path/to/picture.png|x|y|width" (page units; a UI test's stand-in for a page with a drawing on it)
///   -RAVENINK_ASK_SCALE s      new ask cards are shown at this scale (default `AskCardMetrics.defaultScale`), to compare sizes
///   -RAVENINK_ASK_AREA x,y,w,h  open the question bar at launch on this area of page 1 (page units), as if it had been lassoed (the lasso and its menu are tested on their own)
///   -RAVENINK_PEN "k=v,..."  the pen in hand: thickness (page units), sensitivity and sharpness (0...1), color (RRGGBB)
///   -RAVENINK_TEMPLATE grid  every page starts from this template string (ravenh's: blank, grid,
///                            lined, dark, grid-dark, lined-dark); default: the last one picked,
///                            else grid-dark. A UI-test run never saves its picks.
public struct InkLaunchOptions: Equatable {
  public var uiTest = false
  public var hud = false
  public var pageCount = 5
  public var startAtBottom = false
  public var startPage: Int?
  public var openTitle: String?
  public var importGoodnotes: String?
  public var importDelay: TimeInterval = 0
  public var startCamera: [Double]?
  public var strokesPerPage = 0
  public var calibration = false
  public var seed: UInt64 = 1
  public var saveName: String?
  public var loadName: String?
  public var notebookName: String?
  public var fresh = false
  public var pencilOnly: Bool?
  public var penSettings: [String: String] = [:]
  public var eraserSettings: [String: String] = [:]
  public var tool: String?
  /// The size of the picture the image button inserts instead of opening the picker (a test run), if any.
  public var testImage: String?
  /// `-RAVENINK_FAKE_PHOTOS`: the generated photo library's mode (see above), nil for the real one.
  public var fakePhotos: String?
  /// `-RAVENINK_UNION_FETCH 0`: false makes the ink shaders without framebuffer fetch; nil lets the GPU decide.
  public var unionFetch: Bool?
  public var template: String?
  /// What the toolbar's pdf button imports instead of opening the picker (a test run): a page count, "encrypted" or "broken".
  public var testPDF: String?
  /// A test run that starts in the library (see above).
  public var libraryTest = false
  /// The generated scanner a test run uses (see above), if any.
  public var fakeScans: String?
  /// `-RAVENINK_FAKE_HNOTES`: the importer reads generated notebooks (UI tests).
  public var fakeHnotes = false
  /// `-RAVENINK_SEED_FOLDERS`: a test run's library starts with generated folders and notebooks (UI tests, screenshots).
  public var seedFolders = false
  /// `-RAVENINK_FAKE_ORCA`: the loopback address of the fake orca (UI tests, manual runs); nil: ask uses the address from Settings.
  public var fakeOrca: String?
  /// `-RAVENINK_BACKDROP`: a picture put on page 1 at launch (path, x, y, width).
  public var backdrop: Backdrop?
  /// `-RAVENINK_ASK_SCALE`: the scale new ask cards are shown at.
  public var askScale: Double?
  /// `-RAVENINK_ASK_AREA`: x, y, width, height on page 1.
  public var askArea: [Double]?

  public struct Backdrop: Equatable {
    public var path: String
    public var x: Double
    public var y: Double
    public var width: Double
  }

  public init() {}

  /// Where the notebook is kept: nowhere (a test or a generated-content run), the default notebook, or a named one.
  public enum Persistence: Equatable {
    case none
    case standard
    case named(String)
  }

  public var persistence: Persistence {
    if let notebookName { return .named(notebookName) }
    if uiTest || strokesPerPage > 0 || calibration || loadName != nil || saveName != nil { return .none }
    return .standard
  }

  public static var current: InkLaunchOptions { InkLaunchOptions(defaults: .standard) }

  public init(defaults: UserDefaults) {
    uiTest = defaults.bool(forKey: "RAVENINK_UI_TEST")
    hud = defaults.bool(forKey: "RAVENINK_HUD")
    let pages = defaults.integer(forKey: "RAVENINK_PAGES")
    if pages > 0 { pageCount = min(pages, 5000) }
    startAtBottom = defaults.string(forKey: "RAVENINK_START") == "bottom"
    startCamera = defaults.string(forKey: "RAVENINK_CAMERA").map { $0.split(separator: ",").compactMap { Double($0) } }.flatMap { $0.count == 3 ? $0 : nil }
    importDelay = defaults.double(forKey: "RAVENINK_IMPORT_DELAY")
    importGoodnotes = defaults.string(forKey: "RAVENINK_IMPORT_GOODNOTES")
    openTitle = defaults.string(forKey: "RAVENINK_OPEN")
    startPage = defaults.object(forKey: "RAVENINK_PAGE") != nil ? defaults.integer(forKey: "RAVENINK_PAGE") : nil
    strokesPerPage = min(max(defaults.integer(forKey: "RAVENINK_STROKES"), 0), 50_000)
    calibration = defaults.bool(forKey: "RAVENINK_CALIBRATION")
    let seed = defaults.integer(forKey: "RAVENINK_SEED")
    if seed > 0 { self.seed = UInt64(seed) }
    saveName = defaults.string(forKey: "RAVENINK_SAVE")
    loadName = defaults.string(forKey: "RAVENINK_LOAD")
    notebookName = defaults.string(forKey: "RAVENINK_NOTEBOOK")
    fresh = defaults.bool(forKey: "RAVENINK_FRESH")
    if defaults.object(forKey: "RAVENINK_PENCIL_ONLY") != nil { pencilOnly = defaults.bool(forKey: "RAVENINK_PENCIL_ONLY") }
    func settings(_ key: String) -> [String: String] {
      var out: [String: String] = [:]
      for part in (defaults.string(forKey: key) ?? "").split(separator: ",") {
        let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
        if kv.count == 2 { out[kv[0]] = kv[1] }
      }
      return out
    }
    penSettings = settings("RAVENINK_PEN")
    eraserSettings = settings("RAVENINK_ERASER")
    tool = defaults.string(forKey: "RAVENINK_TOOL")
    testImage = defaults.string(forKey: "RAVENINK_TEST_IMAGE")
    fakePhotos = defaults.string(forKey: "RAVENINK_FAKE_PHOTOS")
    if defaults.object(forKey: "RAVENINK_UNION_FETCH") != nil, !defaults.bool(forKey: "RAVENINK_UNION_FETCH") { unionFetch = false }
    template = defaults.string(forKey: "RAVENINK_TEMPLATE")
    testPDF = defaults.string(forKey: "RAVENINK_TEST_PDF")
    libraryTest = defaults.bool(forKey: "RAVENINK_LIBRARY")
    fakeScans = defaults.string(forKey: "RAVENINK_FAKE_SCANS")
    fakeHnotes = defaults.bool(forKey: "RAVENINK_FAKE_HNOTES")
    seedFolders = defaults.bool(forKey: "RAVENINK_SEED_FOLDERS")
    fakeOrca = defaults.string(forKey: "RAVENINK_FAKE_ORCA")
    askScale = defaults.string(forKey: "RAVENINK_ASK_SCALE").flatMap(Double.init).flatMap { AskCardMetrics.scales.contains($0) ? $0 : nil }
    askArea = defaults.string(forKey: "RAVENINK_ASK_AREA").map { $0.split(separator: ",").compactMap { Double($0) } }.flatMap { $0.count == 4 ? $0 : nil }
    if let spec = defaults.string(forKey: "RAVENINK_BACKDROP") {
      let parts = spec.split(separator: "|").map(String.init)
      if parts.count == 4, let x = Double(parts[1]), let y = Double(parts[2]), let w = Double(parts[3]) { backdrop = Backdrop(path: parts[0], x: x, y: y, width: w) }
    }
  }

  /// The bytes the pdf button imports in a test run, if one is asked for: a generated sample of `testPDF` pages, an encrypted PDF, or junk.
  public enum TestPDF: Equatable {
    case pages(Int)
    case encrypted
    case broken
  }

  public var testPDFKind: TestPDF? {
    guard let testPDF, !testPDF.isEmpty, testPDF != "0" else { return nil }
    switch testPDF.lowercased() {
    case "encrypted": return .encrypted
    case "broken": return .broken
    default: return .pages(min(max(Int(testPDF) ?? 3, 1), 500))
    }
  }

  /// The generated picture's size: `WxH`, or 1200 x 800 for any other value that is set.
  public var testImageSize: (width: Int, height: Int)? {
    guard let testImage, !testImage.isEmpty, testImage != "0" else { return nil }
    let parts = testImage.lowercased().split(separator: "x").compactMap { Int($0) }
    guard parts.count == 2, parts[0] > 0, parts[1] > 0 else { return (1200, 800) }
    return (min(parts[0], 8192), min(parts[1], 8192))
  }

  /// The template a NEW notebook's pages start from (a loaded notebook brings its own).
  public func initialTemplate(preferences: TemplatePreferences = TemplatePreferences()) -> PageTemplate {
    template.map(PageTemplate.init(string:)) ?? preferences.template
  }

  /// The notebook these options ask for: `pageCount` pages of the initial template, the first
  /// blank for the calibration.
  public func makeDocument(preferences: TemplatePreferences = TemplatePreferences()) -> Document {
    let start = initialTemplate(preferences: preferences)
    let document = Document(pageCount: pageCount, template: start)
    if calibration {
      var pages = document.pages
      pages[0] = Page(id: pages[0].id, size: pages[0].size, background: .template(.blankDark))
      let calibrated = Document(pages: pages)
      calibrated.newPageTemplate = start
      return calibrated
    }
    return document
  }
}
#endif
