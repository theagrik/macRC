import Foundation

struct ScrollMomentum {
  private var sampledAt: TimeInterval?
  private var velocity = SIMD2<Double>.zero

  mutating func reset(at time: TimeInterval) {
    sampledAt = time
    velocity = .zero
  }

  mutating func record(dx: Double, dy: Double, at time: TimeInterval) {
    guard let previous = sampledAt, time > previous else { return }
    let elapsed = time - previous
    sampledAt = time
    guard elapsed <= 0.12 else { velocity = .zero; return }
    let raw = SIMD2(dx, dy) / max(elapsed, 0.004)
    let speed = hypot(raw.x, raw.y)
    let bounded = raw * (speed > 2400 ? 2400 / speed : 1)
    let weight = 1 - exp(-elapsed / 0.035)
    velocity += (bounded - velocity) * weight
  }

  func glide(at time: TimeInterval) -> Glide? {
    guard let sampledAt, (0...0.09).contains(time - sampledAt),
      hypot(velocity.x, velocity.y) >= 120
    else { return nil }
    return Glide(velocity: velocity)
  }

  struct Glide {
    fileprivate var velocity: SIMD2<Double>
    private var remaining = 0.55

    mutating func step(elapsed: TimeInterval) -> SIMD2<Double>? {
      guard remaining > 0, hypot(velocity.x, velocity.y) >= 25 else { return nil }
      let period = min(elapsed, remaining)
      remaining -= period
      let decay = exp(-period / 0.14)
      let delta = velocity * (0.14 * (1 - decay))
      velocity *= decay
      return delta
    }
  }
}
