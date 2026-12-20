import Foundation
import InkCore

/// How a Goodnotes page becomes a ravenink page.
public struct ConversionOptions: Equatable {
  /// Goodnotes pages are drawn in their own units (the owner's: 1122 x 1452 for a Letter-shaped page); ravenink's page unit is a PDF point (Letter = 612 x 792) and its
  /// pen is sized for that. `.pointUnits` scales every page, with all of its ink, by one factor so the page is as wide as the paper it is drawn on (a PDF's own
  /// width, else Letter's) and a pen stroke keeps the proportion it had to the page. `.keepUnits` leaves every number as stored.
  public enum Scaling: Equatable {
    case pointUnits
    case keepUnits
  }

  public var scaling = Scaling.pointUnits
  /// The width a page without PDF paper gets under `.pointUnits`.
  public var plainPageWidth = PageSize.standard.x
  /// Pages the document keeps in its trash: left out unless this is set.
  public var includeRemovedPages = false

  public init() {}
}
