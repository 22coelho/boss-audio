import Foundation

/// The sample path the IOProc runs, kept pure and allocation-free.
///
/// The callback is the only real-time code in the app. Everything it needs is
/// passed in: preallocated buffers, channel counts and a per-Channel smoother.
/// `render` never allocates, takes a lock, logs, formats a string or calls
/// AppKit/Core Audio, so it is safe to call from an audio thread. Keeping the
/// arithmetic here (rather than inline in the IOProc) lets the unit suite drive
/// it with deterministic buffers.
///
/// `smoother` advances once per frame and lives in the Channel's shared state;
/// the caller copies it in and out so the audio path never mutates a class
/// property through an exclusive-access check.
enum RealtimeDSP {
    /// Copies one tap buffer to one output buffer, applying a ramping gain and
    /// clipping at full scale, and returns the peak of the input it consumed.
    ///
    /// The peak is measured **before** gain so the Level Meter still shows an
    /// App that is turned down or muted. Channel layouts are matched the way
    /// the aggregate needs: identical layouts copy, mono fans out, multi-channel
    /// downmixes, and otherwise the shared channels are copied. Any output
    /// channels beyond the copied set are left as the caller pre-zeroed them.
    @inline(__always)
    static func render(
        input: UnsafePointer<Float>,
        inputChannels: Int,
        output: UnsafeMutablePointer<Float>,
        outputChannels: Int,
        frameCount: Int,
        smoother: inout GainSmoother,
        target: Float
    ) -> Float {
        guard frameCount > 0, inputChannels > 0, outputChannels > 0 else { return 0 }
        var peak: Float = 0

        if inputChannels == outputChannels {
            for frame in 0..<frameCount {
                let gain = smoother.advance(toward: target)
                let source = frame * inputChannels
                let destination = frame * outputChannels
                for channel in 0..<inputChannels {
                    let sample = input[source + channel]
                    peak = max(peak, abs(sample))
                    output[destination + channel] = clip(sample * gain)
                }
            }
        } else if inputChannels == 1 {
            for frame in 0..<frameCount {
                let gain = smoother.advance(toward: target)
                let sample = input[frame]
                peak = max(peak, abs(sample))
                let value = clip(sample * gain)
                for channel in 0..<outputChannels {
                    output[frame * outputChannels + channel] = value
                }
            }
        } else if outputChannels == 1 {
            for frame in 0..<frameCount {
                let gain = smoother.advance(toward: target)
                var sum: Float = 0
                for channel in 0..<inputChannels {
                    let sample = input[frame * inputChannels + channel]
                    peak = max(peak, abs(sample))
                    sum += sample
                }
                output[frame] = clip(sum / Float(inputChannels) * gain)
            }
        } else {
            let channels = min(inputChannels, outputChannels)
            for frame in 0..<frameCount {
                let gain = smoother.advance(toward: target)
                for channel in 0..<channels {
                    let sample = input[frame * inputChannels + channel]
                    peak = max(peak, abs(sample))
                    output[frame * outputChannels + channel] = clip(sample * gain)
                }
            }
        }

        return peak
    }

    /// Full-scale clipping: no boost exists, so a sample above unity can only
    /// come from the App; it must saturate rather than wrap around.
    @inline(__always)
    static func clip(_ value: Float) -> Float {
        min(1, max(-1, value))
    }
}
