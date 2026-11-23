import Foundation

// CGEvent pixel scrolling takes whole pixels. Preserve fractional input between
// frames so a slow gesture is not discarded when every sample is below one pixel.
struct ScrollAccumulator {
  private var x = 0.0
  private var y = 0.0
  mutating func consume(dx: Double, dy: Double) -> (x: Int32, y: Int32) {
    guard dx.isFinite, dy.isFinite else { return (0, 0) }
    x += min(2000, max(-2000, dx))
    y += min(2000, max(-2000, dy))
    let wholeX = x.rounded(.towardZero)
    let wholeY = y.rounded(.towardZero)
    x -= wholeX
    y -= wholeY
    return (Int32(wholeX), Int32(wholeY))
  }
}
