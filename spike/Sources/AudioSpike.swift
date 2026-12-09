import AppKit
import CoreAudio
import Darwin
import Foundation
import Synchronization

struct AudioApp {
    let name: String
    let bundleID: String
    let pid: pid_t
    let processPIDs: [pid_t]
    let processObjectIDs: [AudioObjectID]
    let isAudible: Bool
}

struct AudioDiscovery {
    let apps: [AudioApp]
    let logLines: [String]
}

private let systemObject = AudioObjectID(kAudioObjectSystemObject)

private func address(
    _ selector: AudioObjectPropertySelector,
    scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
    element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
}

func readUInt32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
    var propertyAddress = address(selector)
    var value: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    let status = AudioObjectGetPropertyData(object, &propertyAddress, 0, nil, &size, &value)
    return status == noErr ? value : nil
}

func readPID(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> pid_t? {
    var propertyAddress = address(selector)
    var value: pid_t = 0
    var size = UInt32(MemoryLayout<pid_t>.size)
    let status = AudioObjectGetPropertyData(object, &propertyAddress, 0, nil, &size, &value)
    return status == noErr ? value : nil
}

func readString(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
    var propertyAddress = address(selector)
    var value: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    let status = AudioObjectGetPropertyData(object, &propertyAddress, 0, nil, &size, &value)
    guard status == noErr, let value else { return nil }
    return value.takeRetainedValue() as String
}

func readObjectID(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> AudioObjectID? {
    var propertyAddress = address(selector)
    var value = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    let status = AudioObjectGetPropertyData(object, &propertyAddress, 0, nil, &size, &value)
    return status == noErr ? value : nil
}

func readObjectIDList(
    _ object: AudioObjectID,
    _ selector: AudioObjectPropertySelector,
    scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
) -> [AudioObjectID] {
    var propertyAddress = address(selector, scope: scope)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(object, &propertyAddress, 0, nil, &size) == noErr else {
        return []
    }
    let count = Int(size) / MemoryLayout<AudioObjectID>.size
    guard count > 0 else { return [] }
    var ids = [AudioObjectID](repeating: kAudioObjectUnknown, count: count)
    var dataSize = size
    let status = ids.withUnsafeMutableBytes { buffer in
        AudioObjectGetPropertyData(object, &propertyAddress, 0, nil, &dataSize, buffer.baseAddress!)
    }
    return status == noErr ? ids : []
}

func readASBD(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> AudioStreamBasicDescription? {
    var propertyAddress = address(selector)
    var value = AudioStreamBasicDescription()
    var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
    let status = AudioObjectGetPropertyData(object, &propertyAddress, 0, nil, &size, &value)
    return status == noErr ? value : nil
}

private let responsibleFunction: (@convention(c) (pid_t) -> pid_t)? = {
    guard let handle = dlopen(nil, RTLD_NOW) else { return nil }
    guard let symbol = dlsym(handle, "responsibility_get_pid_responsible_for_pid") else { return nil }
    return unsafeBitCast(symbol, to: (@convention(c) (pid_t) -> pid_t).self)
}()

func responsiblePID(for pid: pid_t) -> pid_t {
    responsibleFunction?(pid) ?? pid
}

func processObject(for pid: pid_t) -> AudioObjectID? {
    var propertyAddress = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
    var pidValue = pid
    var objectID = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    let status = withUnsafePointer(to: &pidValue) { pointer in
        AudioObjectGetPropertyData(
            systemObject,
            &propertyAddress,
            UInt32(MemoryLayout<pid_t>.size),
            pointer,
            &size,
            &objectID
        )
    }
    return status == noErr && objectID != kAudioObjectUnknown ? objectID : nil
}

func defaultOutputDevice() -> AudioObjectID? {
    readObjectID(systemObject, kAudioHardwarePropertyDefaultOutputDevice)
}

func deviceUID(_ device: AudioObjectID) -> String? {
    readString(device, kAudioDevicePropertyDeviceUID)
}

func deviceName(_ device: AudioObjectID) -> String? {
    readString(device, kAudioObjectPropertyName)
}

private struct ProcessGroup {
    var name: String
    var bundleID: String
    var pid: pid_t
    var objects: [AudioObjectID]
    var pids: [pid_t]
    var audible: Bool
}

func discoverApps() -> AudioDiscovery {
    let objects = readObjectIDList(systemObject, kAudioHardwarePropertyProcessObjectList)
    let ownPID = getpid()
    let ownBundle = Bundle.main.bundleIdentifier ?? ""
    var groups: [pid_t: ProcessGroup] = [:]
    var lines: [String] = [
        "transport: responsibility symbol \(responsibleFunction == nil ? "UNAVAILABLE (per-process fallback)" : "available")"
    ]
    var skipped: [String] = []

    for object in objects {
        guard let pid = readPID(object, kAudioProcessPropertyPID) else { continue }
        if pid == ownPID { continue }
        let probeBundle = readString(object, kAudioProcessPropertyBundleID) ?? ""
        let audible = (readUInt32(object, kAudioProcessPropertyIsRunningOutput) ?? 0) != 0
        let responsible = responsiblePID(for: pid)

        guard let running = NSRunningApplication(processIdentifier: responsible),
              let bundle = running.bundleIdentifier,
              !bundle.isEmpty,
              bundle != ownBundle
        else {
            if audible {
                skipped.append("pid \(pid) object \(object) bundle '\(probeBundle)' (no running app)")
            }
            continue
        }

        var group = groups[responsible] ?? ProcessGroup(
            name: running.localizedName ?? bundle,
            bundleID: bundle,
            pid: responsible,
            objects: [],
            pids: [],
            audible: false
        )
        group.objects.append(object)
        group.pids.append(pid)
        group.audible = group.audible || audible
        groups[responsible] = group
    }

    let apps = groups.values
        .map { group in
            AudioApp(
                name: group.name,
                bundleID: group.bundleID,
                pid: group.pid,
                processPIDs: group.pids,
                processObjectIDs: group.objects,
                isAudible: group.audible
            )
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

    for app in apps {
        lines.append(
            "APP \"\(app.name)\" bundle=\(app.bundleID) pid=\(app.pid) audible=\(app.isAudible) processes=\(app.processObjectIDs.count) pids=\(app.processPIDs.map(String.init).joined(separator: ",")) \(app.processObjectsDescription)"
        )
    }
    for line in skipped.prefix(20) {
        lines.append("SKIP \(line)")
    }
    return AudioDiscovery(apps: apps, logLines: lines)
}

extension AudioApp {
    var processObjectsDescription: String {
        let processObjects = processObjectIDs.map(String.init).joined(separator: ",")
        return "objects=[\(processObjects)]"
    }
}

final class ChannelState {
    private let gainBits = Atomic<UInt32>(Float(1).bitPattern)
    private let inputPeakBits = Atomic<UInt32>(0)
    private let outputPeakBits = Atomic<UInt32>(0)
    private let callCount = Atomic<Int>(0)
    private let gapCount = Atomic<Int>(0)
    private let lastGap = Atomic<Int>(0)
    private let expectedSampleBits = Atomic<UInt64>(Double.nan.bitPattern)
    private let audioSeen = Atomic<UInt32>(0)
    private let layoutSeen = Atomic<UInt32>(0)
    private let layoutInputBuffers = Atomic<Int>(0)
    private let layoutOutputBuffers = Atomic<Int>(0)
    private let layoutInputChannels = Atomic<Int>(0)
    private let layoutOutputChannels = Atomic<Int>(0)
    private let layoutInputFrames = Atomic<Int>(0)
    private let layoutOutputFrames = Atomic<Int>(0)

    func noteLayout(
        inputBuffers: Int,
        outputBuffers: Int,
        inputChannels: Int,
        outputChannels: Int,
        inputFrames: Int,
        outputFrames: Int
    ) {
        guard layoutSeen.load(ordering: .relaxed) == 0 else { return }
        layoutSeen.store(1, ordering: .relaxed)
        layoutInputBuffers.store(inputBuffers, ordering: .relaxed)
        layoutOutputBuffers.store(outputBuffers, ordering: .relaxed)
        layoutInputChannels.store(inputChannels, ordering: .relaxed)
        layoutOutputChannels.store(outputChannels, ordering: .relaxed)
        layoutInputFrames.store(inputFrames, ordering: .relaxed)
        layoutOutputFrames.store(outputFrames, ordering: .relaxed)
    }

    func takeLayoutDescription() -> String? {
        guard layoutSeen.exchange(2, ordering: .relaxed) == 1 else { return nil }
        return "inBuffers=\(layoutInputBuffers.load(ordering: .relaxed)) inCh=\(layoutInputChannels.load(ordering: .relaxed)) inFrames=\(layoutInputFrames.load(ordering: .relaxed)) outBuffers=\(layoutOutputBuffers.load(ordering: .relaxed)) outCh=\(layoutOutputChannels.load(ordering: .relaxed)) outFrames=\(layoutOutputFrames.load(ordering: .relaxed))"
    }

    func setGain(_ value: Float) {
        gainBits.store(value.bitPattern, ordering: .relaxed)
    }

    var gain: Float {
        Float(bitPattern: gainBits.load(ordering: .relaxed))
    }

    func takeInputPeak() -> Float {
        Float(bitPattern: inputPeakBits.exchange(0, ordering: .relaxed))
    }

    func takeOutputPeak() -> Float {
        Float(bitPattern: outputPeakBits.exchange(0, ordering: .relaxed))
    }

    func gaps() -> Int {
        gapCount.load(ordering: .relaxed)
    }

    func calls() -> Int {
        callCount.load(ordering: .relaxed)
    }

    func lastGapFrames() -> Int {
        lastGap.load(ordering: .relaxed)
    }

    func sawAudio() -> Bool {
        audioSeen.load(ordering: .relaxed) != 0
    }

    func noteInputPeak(_ value: Float) {
        if value > 0 {
            audioSeen.store(1, ordering: .relaxed)
        }
        Self.storePeak(inputPeakBits, value)
    }

    func noteOutputPeak(_ value: Float) {
        Self.storePeak(outputPeakBits, value)
    }

    func noteCall() {
        callCount.wrappingAdd(1, ordering: .relaxed)
    }

    func noteGap(_ frames: Int) {
        gapCount.wrappingAdd(1, ordering: .relaxed)
        lastGap.store(frames, ordering: .relaxed)
    }

    func expectedSampleTime() -> Double? {
        let value = Double(bitPattern: expectedSampleBits.load(ordering: .relaxed))
        return value.isNaN ? nil : value
    }

    func setExpectedSampleTime(_ value: Double) {
        expectedSampleBits.store(value.bitPattern, ordering: .relaxed)
    }

    private static func storePeak(_ target: borrowing Atomic<UInt32>, _ value: Float) {
        guard value > 0 else { return }
        var current = target.load(ordering: .relaxed)
        while true {
            if value <= Float(bitPattern: current) { return }
            let (exchanged, original) = target.compareExchange(
                expected: current,
                desired: value.bitPattern,
                ordering: .relaxed
            )
            if exchanged { return }
            current = original
        }
    }
}

func channelIOProc(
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
    state.noteCall()

    let outputs = UnsafeMutableAudioBufferListPointer(outputData)
    let outFrames: Int
    if let first = outputs.first {
        let channels = max(1, Int(first.mNumberChannels))
        outFrames = Int(first.mDataByteSize) / (MemoryLayout<Float>.size * channels)
    } else {
        outFrames = 0
    }

    if outFrames > 0, outputTime.pointee.mFlags.contains(.sampleTimeValid) {
        let sampleTime = outputTime.pointee.mSampleTime
        if let expected = state.expectedSampleTime() {
            let delta = sampleTime - expected
            if abs(delta) > 1 {
                state.noteGap(Int(delta))
            }
        }
        state.setExpectedSampleTime(sampleTime + Double(outFrames))
    }

    let inputs = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
    var inputPeak: Float = 0
    for input in inputs {
        guard let data = input.mData else { continue }
        let channels = max(1, Int(input.mNumberChannels))
        let frames = Int(input.mDataByteSize) / (MemoryLayout<Float>.size * channels)
        let pointer = data.assumingMemoryBound(to: Float.self)
        let count = frames * channels
        for index in 0..<count {
            inputPeak = max(inputPeak, abs(pointer[index]))
        }
    }
    state.noteInputPeak(inputPeak)

    if let firstInput = inputs.first {
        let inChannels = max(1, Int(firstInput.mNumberChannels))
        state.noteLayout(
            inputBuffers: inputs.count,
            outputBuffers: outputs.count,
            inputChannels: inChannels,
            outputChannels: outputs.first.map { max(1, Int($0.mNumberChannels)) } ?? 0,
            inputFrames: Int(firstInput.mDataByteSize) / (MemoryLayout<Float>.size * inChannels),
            outputFrames: outFrames
        )
    }

    for output in outputs {
        if let data = output.mData {
            memset(data, 0, Int(output.mDataByteSize))
        }
    }

    guard !inputs.isEmpty else { return noErr }
    let gain = state.gain
    var outputPeak: Float = 0

    for (index, output) in outputs.enumerated() {
        guard let outData = output.mData else { continue }
        let outChannels = max(1, Int(output.mNumberChannels))
        let frames = Int(output.mDataByteSize) / (MemoryLayout<Float>.size * outChannels)
        guard frames > 0 else { continue }
        let outPointer = outData.assumingMemoryBound(to: Float.self)

        let input = inputs[min(index, inputs.count - 1)]
        guard let inData = input.mData else { continue }
        let inChannels = max(1, Int(input.mNumberChannels))
        let inFrames = Int(input.mDataByteSize) / (MemoryLayout<Float>.size * inChannels)
        let usable = min(frames, inFrames)
        guard usable > 0 else { continue }
        let inPointer = inData.assumingMemoryBound(to: Float.self)

        if inChannels == outChannels {
            SpikeDSP.applyGain(inPointer, outPointer, frameCount: usable * inChannels, gain: gain)
        } else if inChannels == 1 {
            for frame in 0..<usable {
                let value = min(1, max(-1, inPointer[frame] * gain))
                for channel in 0..<outChannels {
                    outPointer[frame * outChannels + channel] = value
                }
            }
        } else if outChannels == 1 {
            for frame in 0..<usable {
                var sum: Float = 0
                for channel in 0..<inChannels {
                    sum += inPointer[frame * inChannels + channel]
                }
                outPointer[frame] = min(1, max(-1, sum / Float(inChannels) * gain))
            }
        } else {
            let channels = min(inChannels, outChannels)
            for frame in 0..<usable {
                for channel in 0..<channels {
                    let value = inPointer[frame * inChannels + channel] * gain
                    outPointer[frame * outChannels + channel] = min(1, max(-1, value))
                }
            }
        }

        let samples = usable * outChannels
        for index in 0..<samples {
            outputPeak = max(outputPeak, abs(outPointer[index]))
        }
    }

    state.noteOutputPeak(outputPeak)
    return noErr
}

final class AudioChannel {
    let app: AudioApp?
    let isProbe: Bool
    let tapID: AudioObjectID
    let tapUID: String
    let aggregateID: AudioObjectID
    let state: ChannelState
    let formatDescription: String

    private let context: UnsafeMutableRawPointer
    private var ioProcID: AudioDeviceIOProcID?
    private var started = false
    private var destroyed = false

    private init?(
        app: AudioApp?,
        isProbe: Bool,
        description: CATapDescription,
        outputUID: String,
        gain: Float
    ) {
        self.app = app
        self.isProbe = isProbe
        description.uuid = UUID()
        description.isPrivate = true
        description.muteBehavior = isProbe ? .unmuted : .mutedWhenTapped
        description.name = "Boss Audio Spike \(isProbe ? "Probe" : "Channel")"

        var newTapID = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(description, &newTapID)
        guard tapStatus == noErr, newTapID != kAudioObjectUnknown else {
            SpikeLog.shared.log("TAP FAILED status=\(tapStatus)")
            return nil
        }
        tapID = newTapID
        tapUID = AudioSpike.tapUID(newTapID) ?? description.uuid.uuidString
        formatDescription = AudioSpike.describeTapFormat(newTapID)

        guard let newAggregate = AudioSpike.createAggregate(
            outputUID: outputUID,
            tapUID: tapUID,
            name: "Boss Audio Spike \(UUID().uuidString.prefix(8))"
        ) else {
            AudioHardwareDestroyProcessTap(newTapID)
            SpikeLog.shared.log("AGGREGATE FAILED tap=\(newTapID)")
            return nil
        }
        aggregateID = newAggregate

        let newState = ChannelState()
        newState.setGain(gain)
        state = newState
        context = Unmanaged.passRetained(newState).toOpaque()

        var newIOProcID: AudioDeviceIOProcID?
        let procStatus = AudioDeviceCreateIOProcID(
            newAggregate,
            channelIOProc,
            context,
            &newIOProcID
        )
        guard procStatus == noErr, let newIOProcID else {
            AudioHardwareDestroyAggregateDevice(newAggregate)
            AudioHardwareDestroyProcessTap(newTapID)
            Unmanaged<ChannelState>.fromOpaque(context).release()
            SpikeLog.shared.log("IOPROC FAILED status=\(procStatus) aggregate=\(newAggregate)")
            return nil
        }
        ioProcID = newIOProcID
    }

    convenience init?(app: AudioApp, outputUID: String, gain: Float) {
        let description = CATapDescription(processes: app.processObjectIDs, deviceUID: outputUID, stream: 0)
        self.init(app: app, isProbe: false, description: description, outputUID: outputUID, gain: gain)
    }

    convenience init?(probeExcluding ownProcessID: AudioObjectID?, outputUID: String) {
        let excluded = ownProcessID.map { [$0] } ?? []
        let description = CATapDescription(excludingProcesses: excluded, deviceUID: outputUID, stream: 0)
        self.init(app: nil, isProbe: true, description: description, outputUID: outputUID, gain: 0)
    }

    func setGain(_ value: Float) {
        state.setGain(value)
    }

    @discardableResult
    func start() -> OSStatus {
        guard !destroyed else { return kAudioHardwareUnspecifiedError }
        guard let ioProcID, !started else {
            return started ? noErr : kAudioHardwareUnspecifiedError
        }
        let status = AudioDeviceStart(aggregateID, ioProcID)
        started = status == noErr
        return status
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
        Unmanaged<ChannelState>.fromOpaque(context).release()
        started = false
    }

    deinit {
        destroy()
    }
}

enum AudioSpike {
    static func tapUID(_ tap: AudioObjectID) -> String? {
        readString(tap, kAudioTapPropertyUID)
    }

    static func describeTapFormat(_ tap: AudioObjectID) -> String {
        guard let format = readASBD(tap, kAudioTapPropertyFormat) else { return "unknown" }
        return String(
            format: "%.0fHz ch=%u float=%@ bytesPerFrame=%u",
            format.mSampleRate,
            format.mChannelsPerFrame,
            (format.mFormatFlags & kAudioFormatFlagIsFloat) != 0 ? "yes" : "no",
            format.mBytesPerFrame
        )
    }

    static func createAggregate(outputUID: String, tapUID: String, name: String) -> AudioObjectID? {
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: name,
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: tapUID,
                kAudioSubTapDriftCompensationKey: true
            ]]
        ]
        var aggregateID = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregateID)
        guard status == noErr, aggregateID != kAudioObjectUnknown else {
            SpikeLog.shared.log("AudioHardwareCreateAggregateDevice status=\(status)")
            return nil
        }
        return aggregateID
    }
}
