import Foundation

@main struct ScrollMomentumChecks {
  static func main() {
    var model = ScrollMomentum()
    model.reset(at: 0)
    for n in 1...12 { model.record(dx: 8, dy: -14, at: Double(n) * 0.016) }
    guard var glide = model.glide(at: 0.2) else { fatalError("A fresh flick must coast") }

    var lastDistance = Double.infinity
    var count = 0
    while let delta = glide.step(elapsed: 0.016) {
      let distance = hypot(delta.x, delta.y)
      precondition(delta.x > 0 && delta.y < 0 && distance < lastDistance)
      lastDistance = distance
      count += 1
      precondition(count <= 35, "Glide did not stop")
    }
    precondition(count > 4)
    precondition(model.glide(at: 0.3) == nil, "A pause before release must stop momentum")
    model.reset(at: 1)
    model.record(dx: 0.5, dy: 0.5, at: 1.016)
    precondition(model.glide(at: 1.02) == nil, "A slow scroll must not coast")
    print("PASS: two-axis scroll momentum decays and stops, with no glide after a pause or slow scroll")
  }
}
