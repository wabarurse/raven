import Foundation

public enum DrawFailure: String, Error, Equatable {
  case unsupported
  case outside
  case invalid
}

/// What the draft made of one op: drawn (with the box of its ink on the page), or refused. The client skips a refused op without a word; the tests and the
/// drawing's own bookkeeping read it.
public struct DrawResult: Equatable {
  public var id: String
  public var ok: Bool
  public var bounds: WireRect?
  public var error: String?

  public static func drawn(id: String, bounds: WireRect) -> DrawResult { DrawResult(id: id, ok: true, bounds: bounds, error: nil) }
  public static func failed(id: String, _ failure: DrawFailure) -> DrawResult { DrawResult(id: id, ok: false, bounds: nil, error: failure.rawValue) }
}
