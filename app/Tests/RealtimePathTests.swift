import XCTest

/// Deterministic buffers for the real-time sample path.
///
/// These assert the external behaviour ADR-0008 promises: a ramp that never
/// jumps, clipping instead of wrapping, mute as silence, and Channels that are
/// independent of one another. They are also the regression tests for the pure
/// function the IOProc calls.
final class RealtimePathTests: XCTestCase {
    private func makeBuffers(
        input: [Float],
        outputCount: Int
    ) -> (input: UnsafeMutablePointer<Float>, output: UnsafeMutablePointer<Float>) {
        let inputBuffer = UnsafeMutablePointer<Float>.allocate(capacity: input.count)
        inputBuffer.initialize(from: input, count: input.count)
        let outputBuffer = UnsafeMutablePointer<Float>.allocate(capacity: outputCount)
        outputBuffer.initialize(repeating: 0, count: outputCount)
        return (inputBuffer, outputBuffer)
    }

    private func output(of buffer: UnsafeMutablePointer<Float>, count: Int) -> [Float] {
        Array(UnsafeBufferPointer(start: buffer, count: count))
    }

    // At unity the app's samples pass through untouched, so the mixer is
    // transparent at 100%.
    func testUnityGainPassesSamplesUnchanged() {
        let input: [Float] = [0.25, -0.5, 1.0]
        let (source, destination) = makeBuffers(input: input, outputCount: input.count)
        defer {
            source.deallocate()
            destination.deallocate()
        }
        var smoother = GainSmoother(sampleRate: 48_000, initial: 1)

        let peak = RealtimeDSP.render(
            input: source,
            inputChannels: 1,
            output: destination,
            outputChannels: 1,
            frameCount: input.count,
            smoother: &smoother,
            target: 1
        )

        XCTAssertEqual(output(of: destination, count: input.count), input)
        XCTAssertEqual(peak, 1, accuracy: 1e-6)
    }

    // Full-scale input must saturate. Wrapping would turn a loud app into noise.
    func testFullScaleInputClipsInsteadOfWrapping() {
        let input: [Float] = [2.0, -2.0, 1.5, -1.5]
        let (source, destination) = makeBuffers(input: input, outputCount: input.count)
        defer {
            source.deallocate()
            destination.deallocate()
        }
        var smoother = GainSmoother(sampleRate: 48_000, initial: 1)

        let peak = RealtimeDSP.render(
            input: source,
            inputChannels: 1,
            output: destination,
            outputChannels: 1,
            frameCount: input.count,
            smoother: &smoother,
            target: 1
        )

        XCTAssertEqual(output(of: destination, count: input.count), [1, -1, 1, -1])
        XCTAssertEqual(peak, 2, accuracy: 1e-6)
    }

    // Mute is gain zero, so the Channel is silent while its meter still sees
    // the App's own output.
    func testMuteProducesSilenceButMeterSeesTheApp() {
        let input: [Float] = [0.75, -0.75]
        let (source, destination) = makeBuffers(input: input, outputCount: input.count)
        defer {
            source.deallocate()
            destination.deallocate()
        }
        var smoother = GainSmoother(sampleRate: 48_000, initial: 0)

        let peak = RealtimeDSP.render(
            input: source,
            inputChannels: 1,
            output: destination,
            outputChannels: 1,
            frameCount: input.count,
            smoother: &smoother,
            target: 0
        )

        XCTAssertEqual(output(of: destination, count: input.count), [0, 0])
        XCTAssertEqual(peak, 0.75, accuracy: 1e-6)
    }

    // A slider move ramps over the sample window, never stepping the gain.
    func testGainRampIsContinuousAndSettles() {
        let frames = 480
        let input = [Float](repeating: 0.5, count: frames)
        let (source, destination) = makeBuffers(input: input, outputCount: frames)
        defer {
            source.deallocate()
            destination.deallocate()
        }
        var smoother = GainSmoother(sampleRate: 48_000, initial: 0)
        let expectedStep = Float(1.0 / 480.0)

        _ = RealtimeDSP.render(
            input: source,
            inputChannels: 1,
            output: destination,
            outputChannels: 1,
            frameCount: frames,
            smoother: &smoother,
            target: 1
        )

        let rendered = output(of: destination, count: frames)
        var previous = rendered[0]
        for gain in rendered.dropFirst() {
            XCTAssertGreaterThanOrEqual(gain, previous)
            XCTAssertLessThanOrEqual(gain - previous, expectedStep + 1e-6)
            previous = gain
        }
        XCTAssertEqual(rendered.last!, 0.5, accuracy: 1e-6)
        XCTAssertEqual(smoother.current, 1, accuracy: 1e-6)
    }

    // The meter is pre-gain: turning a Channel down must not hide that the App
    // is still playing.
    func testMeterReportsInputPeakBeforeGain() {
        let input: [Float] = [0.8, -0.4]
        let (source, destination) = makeBuffers(input: input, outputCount: input.count)
        defer {
            source.deallocate()
            destination.deallocate()
        }
        var smoother = GainSmoother(sampleRate: 48_000, initial: 0.5)

        let peak = RealtimeDSP.render(
            input: source,
            inputChannels: 1,
            output: destination,
            outputChannels: 2,
            frameCount: input.count,
            smoother: &smoother,
            target: 0.5
        )

        XCTAssertEqual(peak, 0.8, accuracy: 1e-6)
        XCTAssertEqual(output(of: destination, count: 4), [0.4, 0.4, -0.2, -0.2])
    }

    // Mono tap into a stereo output fans out to both channels.
    func testMonoInputFansOutToEveryOutputChannel() {
        let input: [Float] = [0.5, -0.5]
        let (source, destination) = makeBuffers(input: input, outputCount: 4)
        defer {
            source.deallocate()
            destination.deallocate()
        }
        var smoother = GainSmoother(sampleRate: 48_000, initial: 1)

        let peak = RealtimeDSP.render(
            input: source,
            inputChannels: 1,
            output: destination,
            outputChannels: 2,
            frameCount: input.count,
            smoother: &smoother,
            target: 1
        )

        XCTAssertEqual(output(of: destination, count: 4), [0.5, 0.5, -0.5, -0.5])
        XCTAssertEqual(peak, 0.5, accuracy: 1e-6)
    }

    // A stereo tap into a mono output averages instead of dropping a channel.
    func testMultiChannelInputDownmixesToMono() {
        let input: [Float] = [0.5, 0.5, 1.0, -1.0]
        let (source, destination) = makeBuffers(input: input, outputCount: 2)
        defer {
            source.deallocate()
            destination.deallocate()
        }
        var smoother = GainSmoother(sampleRate: 48_000, initial: 1)

        let peak = RealtimeDSP.render(
            input: source,
            inputChannels: 2,
            output: destination,
            outputChannels: 1,
            frameCount: 2,
            smoother: &smoother,
            target: 1
        )

        XCTAssertEqual(output(of: destination, count: 2), [0.5, 0])
        XCTAssertEqual(peak, 1, accuracy: 1e-6)
    }

    // Each Channel has its own buffers and smoother, so two independent calls
    // do not leak gain into one another (ADR-0002).
    func testChannelsDoNotAffectEachOther() {
        let input = [Float](repeating: 0.5, count: 4)
        let (sourceA, destinationA) = makeBuffers(input: input, outputCount: 4)
        let (sourceB, destinationB) = makeBuffers(input: input, outputCount: 4)
        defer {
            sourceA.deallocate()
            destinationA.deallocate()
            sourceB.deallocate()
            destinationB.deallocate()
        }
        var smootherA = GainSmoother(sampleRate: 48_000, initial: 0.5)
        var smootherB = GainSmoother(sampleRate: 48_000, initial: 0.25)

        _ = RealtimeDSP.render(
            input: sourceA,
            inputChannels: 1,
            output: destinationA,
            outputChannels: 1,
            frameCount: 4,
            smoother: &smootherA,
            target: 0.5
        )
        _ = RealtimeDSP.render(
            input: sourceB,
            inputChannels: 1,
            output: destinationB,
            outputChannels: 1,
            frameCount: 4,
            smoother: &smootherB,
            target: 0.25
        )

        XCTAssertEqual(output(of: destinationA, count: 4), [0.25, 0.25, 0.25, 0.25])
        XCTAssertEqual(output(of: destinationB, count: 4), [0.125, 0.125, 0.125, 0.125])
    }

    // The smoother is passed in and out, so a later buffer continues the ramp
    // rather than restarting it on every IOProc call.
    func testRampContinuesAcrossBuffers() {
        let input = [Float](repeating: 0.5, count: 2)
        let (source, destination) = makeBuffers(input: input, outputCount: 4)
        defer {
            source.deallocate()
            destination.deallocate()
        }
        var smoother = GainSmoother(sampleRate: 48_000, initial: 0)
        let step = Float(1.0 / 480.0)

        _ = RealtimeDSP.render(
            input: source,
            inputChannels: 1,
            output: destination,
            outputChannels: 1,
            frameCount: 2,
            smoother: &smoother,
            target: 1
        )
        let firstBuffer = output(of: destination, count: 2)

        _ = RealtimeDSP.render(
            input: source,
            inputChannels: 1,
            output: destination,
            outputChannels: 1,
            frameCount: 2,
            smoother: &smoother,
            target: 1
        )
        let secondBuffer = output(of: destination, count: 2)

        XCTAssertEqual(firstBuffer[0], 0.5 * step, accuracy: 1e-6)
        XCTAssertEqual(firstBuffer[1], 0.5 * 2 * step, accuracy: 1e-6)
        XCTAssertEqual(secondBuffer[0], 0.5 * 3 * step, accuracy: 1e-6)
        XCTAssertEqual(secondBuffer[1], 0.5 * 4 * step, accuracy: 1e-6)
    }

    // Silence in, silence out, and the meter reads zero.
    func testSilenceStaysSilent() {
        let input = [Float](repeating: 0, count: 4)
        let (source, destination) = makeBuffers(input: input, outputCount: 4)
        defer {
            source.deallocate()
            destination.deallocate()
        }
        var smoother = GainSmoother(sampleRate: 48_000, initial: 1)

        let peak = RealtimeDSP.render(
            input: source,
            inputChannels: 1,
            output: destination,
            outputChannels: 1,
            frameCount: 4,
            smoother: &smoother,
            target: 1
        )

        XCTAssertEqual(output(of: destination, count: 4), [0, 0, 0, 0])
        XCTAssertEqual(peak, 0)
    }
}
