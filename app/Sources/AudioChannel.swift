import CoreAudio
import Foundation
import Synchronization

/// One app's live Channel: a muting Tap, a private Aggregate Device and an
/// IOProc that replays the tap with this channel's Volume applied (ADR-0002).
///
/// The IOProc is the only real-time code. It reads an atomic gain target,
/// ramps toward it with `GainSmoother`, clips at full scale and writes silence
/// when the tap has no input. It never allocates, locks, logs or calls AppKit.
/// It also publishes a read-and-reset input peak for the row's Level Meter, and
/// in Debug an output peak for the level log.
final class AudioChannel: ChannelHandle {
    let app: AudibleApp
    let tapID: AudioObjectID
    let aggregateID: AudioObjectID

    private let state: ChannelState
    private let context: UnsafeMutableRawPointer
    private var ioProcID: AudioDeviceIOProcID?
    private var started = false
    private var destroyed = false

    #if DEBUG
    private var meterTimer: Timer?
    #endif

    init?(app: AudibleApp, outputUID: String, gain: Float) {
        self.app = app

        let description = CATapDescription(
            processes: app.processObjectIDs,
            deviceUID: outputUID,
            stream: 0
        )
        description.uuid = UUID()
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped
        description.name = "Boss Audio \(app.name)"

        var newTapID = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(description, &newTapID)
        guard tapStatus == noErr, newTapID != kAudioObjectUnknown else {
            Log.error("channel: tap creation failed for \(self.app.name) status=\(tapStatus)")
            return nil
        }
        guard tapDeliversFloat32(newTapID) else {
            Log.error("channel: tap is not Float32 for \(self.app.name)")
            AudioHardwareDestroyProcessTap(newTapID)
            return nil
        }
        tapID = newTapID

        let uid = tapUID(newTapID) ?? description.uuid.uuidString
        guard let newAggregate = createPrivateAggregate(
            outputUID: outputUID,
            tapDeviceUID: uid,
            name: "Boss Audio \(app.name)"
        ) else {
            Log.error("channel: aggregate creation failed for \(self.app.name) output=\(outputUID)")
            AudioHardwareDestroyProcessTap(newTapID)
            return nil
        }
        aggregateID = newAggregate

        let sampleRate = readASBD(newTapID, kAudioTapPropertyFormat)?.mSampleRate ?? 48_000
        let newState = ChannelState(sampleRate: sampleRate, gain: gain)
        state = newState
        context = Unmanaged.passRetained(newState).toOpaque()

        var newIOProcID: AudioDeviceIOProcID?
        let procStatus = AudioDeviceCreateIOProcID(
            newAggregate,
            audioChannelIOProc,
            context,
            &newIOProcID
        )
        guard procStatus == noErr, let newIOProcID else {
            Log.error("channel: IOProc creation failed for \(self.app.name) status=\(procStatus)")
            AudioHardwareDestroyAggregateDevice(newAggregate)
            AudioHardwareDestroyProcessTap(newTapID)
            Unmanaged<ChannelState>.fromOpaque(context).release()
            return nil
        }
        ioProcID = newIOProcID
    }

    deinit {
        destroy()
    }

    @discardableResult
    func start() -> Bool {
        guard !destroyed, let ioProcID, !started else { return started }
        let status = AudioDeviceStart(aggregateID, ioProcID)
        started = status == noErr
        if started {
            Log.notice(
                "channel started: \(self.app.name) tap=\(self.tapID) aggregate=\(self.aggregateID) rate=\(self.state.sampleRate)"
            )
            #if DEBUG
            startMeter()
            #endif
        } else {
            Log.error("channel: start failed for \(self.app.name) status=\(status)")
        }
        return started
    }

    func setGain(_ gain: Float) {
        state.setTarget(min(1, max(0, gain)))
    }

    func takeMeterPeak() -> Float {
        state.takeMeterPeak()
    }

    func close() {
        destroy()
    }

    #if DEBUG
    /// Publishes the last second of input, output and gain on the main thread.
    /// The IOProc only updates atomics, so this is the only formatting site.
    private func startMeter() {
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            self?.logLevel()
        }
        RunLoop.main.add(timer, forMode: .common)
        meterTimer = timer
    }

    private func logLevel() {
        let input = state.takeInputPeak()
        let output = state.takeOutputPeak()
        let callbacks = state.takeCallbackCount()
        Log.info(
            String(
                format: "level %@ in=%.3f out=%.3f gain=%.2f callbacks=%llu",
                self.app.name,
                input,
                output,
                self.state.target,
                callbacks
            )
        )
    }
    #endif

    private func destroy() {
        guard !destroyed else { return }
        destroyed = true

        #if DEBUG
        meterTimer?.invalidate()
        meterTimer = nil
        #endif

        // Load-bearing order (ADR-0005): stop the reader, destroy it, destroy
        // its Aggregate Device, then destroy the Tap. Destroying the Tap last is
        // what lifts `.mutedWhenTapped`; a Tap must never outlive the IOProc that
        // applies its gain.
        if let ioProcID {
            if started {
                AudioDeviceStop(aggregateID, ioProcID)
            }
            AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
            self.ioProcID = nil
        }
        AudioHardwareDestroyAggregateDevice(aggregateID)
        AudioHardwareDestroyProcessTap(tapID)
        Unmanaged<ChannelState>.fromOpaque(context).release()
        started = false
        Log.notice("channel closed: \(self.app.name)")
    }
}

/// Shared between the main thread (gain target, meter reads) and the IOProc.
private final class ChannelState {
    private let targetBits = Atomic<UInt32>(Float(1).bitPattern)

    let sampleRate: Double

    /// Only the audio thread touches the smoother.
    var smoother: GainSmoother

    /// Peak of the App's own output since the UI last read it, measured before
    /// Volume, mute and Master. Always live: the row meter uses this, and
    /// reading resets it so silence falls back to zero.
    private let meterPeak = PeakMeter()

    func noteMeter(_ value: Float) {
        meterPeak.note(value)
    }

    func takeMeterPeak() -> Float {
        meterPeak.take()
    }

    #if DEBUG
    private let inputPeak = PeakMeter()
    private let outputPeak = PeakMeter()
    private let callbackBits = Atomic<UInt64>(0)

    func note(input: Float, output: Float) {
        inputPeak.note(input)
        outputPeak.note(output)
        _ = callbackBits.wrappingAdd(1, ordering: .relaxed)
    }

    func takeInputPeak() -> Float {
        inputPeak.take()
    }

    func takeOutputPeak() -> Float {
        outputPeak.take()
    }

    func takeCallbackCount() -> UInt64 {
        callbackBits.exchange(0, ordering: .relaxed)
    }
    #endif

    init(sampleRate: Double, gain: Float) {
        self.sampleRate = sampleRate
        smoother = GainSmoother(sampleRate: sampleRate, initial: 0)
        setTarget(gain)
    }

    var target: Float {
        Float(bitPattern: targetBits.load(ordering: .relaxed))
    }

    func setTarget(_ value: Float) {
        targetBits.store(min(1, max(0, value)).bitPattern, ordering: .relaxed)
    }
}

/// A peak value shared between the IOProc and the main thread.
///
/// The writer only compares and exchanges a 32-bit word; the reader takes and
/// resets it. Allocation-free and lock-free, so it is safe on the audio thread.
private final class PeakMeter {
    private let bits = Atomic<UInt32>(0)

    func note(_ value: Float) {
        guard value > 0 else { return }
        var current = bits.load(ordering: .relaxed)
        while true {
            if value <= Float(bitPattern: current) { return }
            let (exchanged, original) = bits.compareExchange(
                expected: current,
                desired: value.bitPattern,
                ordering: .relaxed
            )
            if exchanged { return }
            current = original
        }
    }

    func take() -> Float {
        Float(bitPattern: bits.exchange(0, ordering: .relaxed))
    }
}

private func audioChannelIOProc(
    _ device: AudioObjectID,
    _ now: UnsafePointer<AudioTimeStamp>,
    _ inputData: UnsafePointer<AudioBufferList>,
    _ inputTime: UnsafePointer<AudioTimeStamp>,
    _ outputData: UnsafeMutablePointer<AudioBufferList>,
    _ outputTime: UnsafePointer<AudioTimeStamp>,
    _ clientData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let clientData else { return noErr }
    let state = Unmanaged<ChannelState>.fromOpaque(clientData).takeUnretainedValue()
    let target = state.target

    let outputs = UnsafeMutableAudioBufferListPointer(outputData)
    for output in outputs {
        if let data = output.mData {
            memset(data, 0, Int(output.mDataByteSize))
        }
    }

    let inputs = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
    guard !inputs.isEmpty else { return noErr }

    for (index, output) in outputs.enumerated() {
        guard let outData = output.mData else { continue }
        let outChannels = max(1, Int(output.mNumberChannels))
        let outFrames = Int(output.mDataByteSize) / (MemoryLayout<Float>.size * outChannels)
        guard outFrames > 0 else { continue }
        let outPointer = outData.assumingMemoryBound(to: Float.self)

        let input = inputs[min(index, inputs.count - 1)]
        guard let inData = input.mData else { continue }
        let inChannels = max(1, Int(input.mNumberChannels))
        let inFrames = Int(input.mDataByteSize) / (MemoryLayout<Float>.size * inChannels)
        let usable = min(outFrames, inFrames)
        guard usable > 0 else { continue }
        let inPointer = inData.assumingMemoryBound(to: Float.self)

        if inChannels == outChannels {
            for frame in 0..<usable {
                let gain = state.smoother.advance(toward: target)
                let source = frame * inChannels
                let destination = frame * outChannels
                for channel in 0..<inChannels {
                    outPointer[destination + channel] = clip(inPointer[source + channel] * gain)
                }
            }
        } else if inChannels == 1 {
            for frame in 0..<usable {
                let gain = state.smoother.advance(toward: target)
                let value = clip(inPointer[frame] * gain)
                for channel in 0..<outChannels {
                    outPointer[frame * outChannels + channel] = value
                }
            }
        } else if outChannels == 1 {
            for frame in 0..<usable {
                let gain = state.smoother.advance(toward: target)
                var sum: Float = 0
                for channel in 0..<inChannels {
                    sum += inPointer[frame * inChannels + channel]
                }
                outPointer[frame] = clip(sum / Float(inChannels) * gain)
            }
        } else {
            let channels = min(inChannels, outChannels)
            for frame in 0..<usable {
                let gain = state.smoother.advance(toward: target)
                for channel in 0..<channels {
                    outPointer[frame * outChannels + channel] = clip(
                        inPointer[frame * inChannels + channel] * gain
                    )
                }
            }
        }
    }

    var inputPeak: Float = 0
    for input in inputs {
        guard let data = input.mData else { continue }
        let count = Int(input.mDataByteSize) / MemoryLayout<Float>.size
        guard count > 0 else { continue }
        let values = data.assumingMemoryBound(to: Float.self)
        for index in 0..<count {
            inputPeak = max(inputPeak, abs(values[index]))
        }
    }
    // The row meter follows the App's own output, before Volume, mute or
    // Master, so turning a Channel down never hides that it is playing.
    state.noteMeter(inputPeak)

    #if DEBUG
    var outputPeak: Float = 0
    for output in outputs {
        guard let data = output.mData else { continue }
        let count = Int(output.mDataByteSize) / MemoryLayout<Float>.size
        guard count > 0 else { continue }
        let values = data.assumingMemoryBound(to: Float.self)
        for index in 0..<count {
            outputPeak = max(outputPeak, abs(values[index]))
        }
    }

    state.note(input: inputPeak, output: outputPeak)
    #endif

    return noErr
}

private func clip(_ value: Float) -> Float {
    min(1, max(-1, value))
}
