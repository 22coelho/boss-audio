import CoreAudio
import Darwin
import Foundation
import Synchronization

/// A single read-only tap used to prove permission.
///
/// This object is the only tap the onboarding path can create. It is explicitly
/// `.unmuted`: the app's direct output is never silenced before confirmation.
final class PermissionProbe {
    let tapID: AudioObjectID
    let aggregateID: AudioObjectID

    private let peak: ProbePeak
    private let context: UnsafeMutableRawPointer
    private var ioProcID: AudioDeviceIOProcID?
    private var started = false
    private var destroyed = false

    private init(
        tapID: AudioObjectID,
        aggregateID: AudioObjectID,
        peak: ProbePeak,
        context: UnsafeMutableRawPointer,
        ioProcID: AudioDeviceIOProcID
    ) {
        self.tapID = tapID
        self.aggregateID = aggregateID
        self.peak = peak
        self.context = context
        self.ioProcID = ioProcID
    }

    static func make(outputUID: String, excludingProcessObject: AudioObjectID) -> PermissionProbe? {
        let description = CATapDescription(
            excludingProcesses: [excludingProcessObject],
            deviceUID: outputUID,
            stream: 0
        )
        description.uuid = UUID()
        description.isPrivate = true
        description.muteBehavior = .unmuted
        description.name = "Boss Audio Permission Check"

        var tapID = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(description, &tapID)
        guard tapStatus == noErr, tapID != kAudioObjectUnknown else { return nil }

        guard tapDeliversFloat32(tapID) else {
            AudioHardwareDestroyProcessTap(tapID)
            return nil
        }

        let uid = tapUID(tapID) ?? description.uuid.uuidString
        guard let aggregateID = createPrivateAggregate(
            outputUID: outputUID,
            tapDeviceUID: uid,
            name: "Boss Audio Permission Check"
        ) else {
            AudioHardwareDestroyProcessTap(tapID)
            return nil
        }

        let peak = ProbePeak()
        let context = Unmanaged.passRetained(peak).toOpaque()

        var ioProcID: AudioDeviceIOProcID?
        let procStatus = AudioDeviceCreateIOProcID(
            aggregateID,
            permissionProbeIOProc,
            context,
            &ioProcID
        )
        guard procStatus == noErr, let ioProcID else {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            AudioHardwareDestroyProcessTap(tapID)
            Unmanaged<ProbePeak>.fromOpaque(context).release()
            return nil
        }

        return PermissionProbe(
            tapID: tapID,
            aggregateID: aggregateID,
            peak: peak,
            context: context,
            ioProcID: ioProcID
        )
    }

    @discardableResult
    func start() -> Bool {
        guard !destroyed, let ioProcID, !started else { return started }
        let status = AudioDeviceStart(aggregateID, ioProcID)
        started = status == noErr
        return started
    }

    func takePeak() -> Float {
        peak.take()
    }

    func destroy() {
        guard !destroyed else { return }
        destroyed = true

        if let ioProcID {
            if started {
                AudioDeviceStop(aggregateID, ioProcID)
            }
            AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
            self.ioProcID = nil
        }
        AudioHardwareDestroyAggregateDevice(aggregateID)
        AudioHardwareDestroyProcessTap(tapID)
        Unmanaged<ProbePeak>.fromOpaque(context).release()
        started = false
    }

    deinit {
        destroy()
    }
}

/// Keeps the real-time callback allocation-free: it only compares and exchanges
/// a 32-bit word. The main-actor side polls it on a timer.
private final class ProbePeak {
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

private func permissionProbeIOProc(
    _ device: AudioObjectID,
    _ now: UnsafePointer<AudioTimeStamp>,
    _ inputData: UnsafePointer<AudioBufferList>,
    _ inputTime: UnsafePointer<AudioTimeStamp>,
    _ outputData: UnsafeMutablePointer<AudioBufferList>,
    _ outputTime: UnsafePointer<AudioTimeStamp>,
    _ clientData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let clientData else { return noErr }
    let peak = Unmanaged<ProbePeak>.fromOpaque(clientData).takeUnretainedValue()

    var highest: Float = 0
    let inputs = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
    for input in inputs {
        guard let data = input.mData else { continue }
        let samples = Int(input.mDataByteSize) / MemoryLayout<Float>.size
        guard samples > 0 else { continue }
        let values = data.assumingMemoryBound(to: Float.self)
        for index in 0..<samples {
            highest = max(highest, abs(values[index]))
        }
    }
    peak.note(highest)

    // The aggregate's output is private and never becomes the default device.
    // Writing silence keeps this probe read-only.
    let outputs = UnsafeMutableAudioBufferListPointer(outputData)
    for output in outputs {
        if let data = output.mData {
            memset(data, 0, Int(output.mDataByteSize))
        }
    }

    return noErr
}
