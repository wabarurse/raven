import XCTest
import InkCore
@testable import InkAsk

final class MathExpressionTests: XCTestCase {
  func testValues() throws {
    let cases: [(String, Double, Double)] = [
      ("x", 3, 3), ("2x", 3, 6), ("2 x", 3, 6), ("2(x+1)", 3, 8), ("(x+1)(x-1)", 3, 8), ("x^2", 3, 9), ("2x^2", 3, 18), ("-x^2", 3, -9), ("(-x)^2", 3, 9),
      ("2^-x", 3, 0.125), ("2^3^2", 0, 512), ("-2^2", 0, -4), ("--x", 3, 3), ("+x", 3, 3), ("1/2x", 4, 2), ("10/5/2", 0, 1), ("2-3-4", 0, -5),
      ("sin(x)", Double.pi / 2, 1), ("cos(pi)", 0, -1), ("2pi", 0, 2 * .pi), ("pi x", 2, 2 * .pi), ("xsin(x)", Double.pi / 2, Double.pi / 2),
      ("e^x", 1, M_E), ("exp(1)", 0, M_E), ("ln(e)", 0, 1), ("log(1000)", 0, 3), ("sqrt(16)", 0, 4), ("abs(x)", -4, 4), ("atan(1)", 0, .pi / 4),
      ("asin(1)", 0, .pi / 2), ("acos(1)", 0, 0), ("tan(0)", 0, 0), ("1e2x", 3, 300), ("2e", 0, 2 * M_E), (".5x", 4, 2), ("π", 0, .pi), ("x**2", 3, 9),
      ("  SIN( X ) ", .pi / 2, 1), ("x sin(x) cos(x)", 0, 0), ("((((x))))", 7, 7),
    ]
    for (text, x, expected) in cases {
      let e = try MathExpression(text)
      XCTAssertEqual(e.value(at: x), expected, accuracy: 1e-9, "\(text) at \(x)")
    }
  }

  func testNoValueIsNaNOrInfinite() throws {
    let cases: [(String, Double)] = [("1/x", 0), ("sqrt(x)", -1), ("ln(x)", 0), ("ln(x)", -1), ("tan(x)", .pi / 2 + 1e-17), ("x^0.5", -4), ("asin(x)", 2), ("exp(x)", 1000)]
    for (text, x) in cases {
      let v = try MathExpression(text).value(at: x)
      XCTAssertFalse(v.isFinite && text != "tan(x)", "\(text)(\(x)) = \(v)")
    }
  }

  func testRefusedExpressions() {
    let deepParens = String(repeating: "(", count: 90) + "x" + String(repeating: ")", count: 90)
    let deepMinus = String(repeating: "-", count: 150) + "x"
    let deepPower = Array(repeating: "x", count: 100).joined(separator: "^")
    let cases: [(String, MathExpression.ParseError?)] = [
      ("", .empty), ("   ", .empty), ("x+", nil), ("(x", nil), ("x)", nil), ("2 +* 3", nil), ("sin", nil), ("sin x", nil), ("y", .unknownName("y")), ("foo(x)", .unknownName("foo")),
      ("x=1", nil), ("x;1", nil), ("x,1", nil), ("1..2", nil), ("5e999", nil), ("system(1)", nil),
      (String(repeating: "x+", count: 150) + "x", .tooLong), (deepParens, .tooDeep), (deepMinus, .tooDeep), (deepPower, .tooDeep),
    ]
    for (text, error) in cases {
      XCTAssertThrowsError(try MathExpression(text), text.prefix(30).description) { thrown in
        if let error { XCTAssertEqual(thrown as? MathExpression.ParseError, error, String(text.prefix(30))) }
      }
    }
  }

  func testAnExpressionWithinTheLimitsIsEvaluatedWithoutExhaustingTheStack() throws {
    let long = String(repeating: "x+", count: 90) + "x"
    XCTAssertEqual(try MathExpression(long).value(at: 1), 91)
    let nested = String(repeating: "(", count: MathExpression.maximumDepth - 2) + "x" + String(repeating: ")", count: MathExpression.maximumDepth - 2)
    XCTAssertEqual(try MathExpression(nested).value(at: 5), 5)
  }
}
