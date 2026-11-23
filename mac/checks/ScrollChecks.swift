import Foundation

@main enum ScrollChecks {
  static func main() {
    var scroll = ScrollAccumulator()
    for _ in 0..<3 {
      let d = scroll.consume(dx: 0.25, dy: -0.25)
      precondition(d.x == 0 && d.y == 0)
    }
    let pixel = scroll.consume(dx: 0.25, dy: -0.25)
    precondition(pixel.x == 1 && pixel.y == -1, "Slow scrolling must accumulate to a pixel")
    _ = scroll.consume(dx: 0.5, dy: -0.5)
    _ = scroll.consume(dx: -0.5, dy: 0.5)
    let canceled = scroll.consume(dx: 0, dy: 0)
    precondition(canceled.x == 0 && canceled.y == 0, "Opposite motion should cancel")
    let invalid = scroll.consume(dx: .nan, dy: .infinity)
    precondition(invalid.x == 0 && invalid.y == 0)
    let bounded = scroll.consume(dx: 1e6, dy: -1e6)
    precondition(bounded.x == 2000 && bounded.y == -2000)
    print("PASS: fractional two-axis scroll accumulation, cancellation and bounded finite input (no CGEvents)")
  }
}
