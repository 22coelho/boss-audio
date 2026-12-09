import Foundation

enum SpikeDSP {
    static func applyGain(
        _ input: UnsafePointer<Float>,
        _ output: UnsafeMutablePointer<Float>,
        frameCount: Int,
        gain: Float
    ) {
        for frame in 0..<frameCount {
            output[frame] = min(1, max(-1, input[frame] * gain))
        }
    }
}
