import Foundation

/// The notebook load gate's arithmetic: every page's drawing, background and
/// media must be decoded and laid out before the notebook is presented, so no
/// page pops or reflows after it appears. Built from each page's
/// `HnotePageView.loadState` ("loading" / "ready" / "failed").
struct NotebookLoadProgress: Equatable {
  var total: Int
  var ready: Int
  var failed: Int

  init(states: [String]) {
    total = states.count
    ready = states.filter { $0 == "ready" }.count
    failed = states.filter { $0 == "failed" }.count
  }

  var loading: Int { total - ready - failed }
  /// 0…1 for the progress bar; a failed page counts as settled (nothing more is coming).
  var fraction: Double { total == 0 ? 0 : Double(ready + failed) / Double(total) }

  /// "ready" once every page is; "failed" when nothing is still loading but a
  /// page could not be read; "loading" otherwise (and with no pages yet).
  var state: String {
    if total == 0 || loading > 0 { return "loading" }
    return failed > 0 ? "failed" : "ready"
  }
}
