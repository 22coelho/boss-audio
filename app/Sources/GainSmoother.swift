import Foundation

/// A linear gain ramp that runs sample by sample in the real-time callback.
///
/// Slider drags and channel start change the target; the smoother walks the
/// applied gain toward it over a few milliseconds so the switch does not click.
/// `advance(toward:)` allocates nothing, takes no locks and never calls out, so
/// it is safe to use on the audio thread.
struct GainSmoother {
    private(set) var current: Float
    private let step: Float

    init(sampleRate: Double, rampSeconds: Double = 0.010, initial: Float = 0) {
        let frames = max(1, sampleRate * rampSeconds)
        step = Float(1 / frames)
        current = initial
    }

    /// Advances one sample toward `target` and returns the gain to apply.
    mutating func advance(toward target: Float) -> Float {
        if current < target {
            current = min(target, current + step)
        } else if current > target {
            current = max(target, current - step)
        }
        return current
    }

    mutating func set(_ value: Float) {
        current = value
    }
}
