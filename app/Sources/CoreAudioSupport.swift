import CoreAudio
import Darwin
import Foundation

let systemAudioObject = AudioObjectID(kAudioObjectSystemObject)

func audioPropertyAddress(
    _ selector: AudioObjectPropertySelector,
    scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
    element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
}

func readUInt32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
    var propertyAddress = audioPropertyAddress(selector)
    var value: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    let status = AudioObjectGetPropertyData(object, &propertyAddress, 0, nil, &size, &value)
    return status == noErr ? value : nil
}

func readString(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
    var propertyAddress = audioPropertyAddress(selector)
    var value: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    let status = AudioObjectGetPropertyData(object, &propertyAddress, 0, nil, &size, &value)
    guard status == noErr, let value else { return nil }
    return value.takeRetainedValue() as String
}

func readObjectID(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> AudioObjectID? {
    var propertyAddress = audioPropertyAddress(selector)
    var value = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    let status = AudioObjectGetPropertyData(object, &propertyAddress, 0, nil, &size, &value)
    return status == noErr ? value : nil
}

func readPID(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> pid_t? {
    var propertyAddress = audioPropertyAddress(selector)
    var value: pid_t = 0
    var size = UInt32(MemoryLayout<pid_t>.size)
    let status = AudioObjectGetPropertyData(object, &propertyAddress, 0, nil, &size, &value)
    return status == noErr ? value : nil
}

func readObjectIDList(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
    var propertyAddress = audioPropertyAddress(selector)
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

/// `responsibility_get_pid_responsible_for_pid` is a private libsystem lookup
/// that reveals which App owns a helper Audio Process. When it is unavailable,
/// discovery falls back to one row per process.
private let responsiblePIDFunction: (@convention(c) (pid_t) -> pid_t)? = {
    guard let handle = dlopen(nil, RTLD_NOW) else { return nil }
    guard let symbol = dlsym(handle, "responsibility_get_pid_responsible_for_pid") else { return nil }
    return unsafeBitCast(symbol, to: (@convention(c) (pid_t) -> pid_t).self)
}()

func responsiblePID(for pid: pid_t) -> pid_t {
    responsiblePIDFunction?(pid) ?? pid
}

/// Whether the private responsibility lookup was resolved. Discovery falls
/// back to one row per process when this is false.
var responsiblePIDLookupAvailable: Bool {
    responsiblePIDFunction != nil
}

func readASBD(
    _ object: AudioObjectID,
    _ selector: AudioObjectPropertySelector
) -> AudioStreamBasicDescription? {
    var propertyAddress = audioPropertyAddress(selector)
    var value = AudioStreamBasicDescription()
    var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
    let status = AudioObjectGetPropertyData(object, &propertyAddress, 0, nil, &size, &value)
    return status == noErr ? value : nil
}

func processObject(for pid: pid_t) -> AudioObjectID? {
    var propertyAddress = audioPropertyAddress(kAudioHardwarePropertyTranslatePIDToProcessObject)
    var pidValue = pid
    var objectID = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    let status = withUnsafePointer(to: &pidValue) { pointer in
        AudioObjectGetPropertyData(
            systemAudioObject,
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
    readObjectID(systemAudioObject, kAudioHardwarePropertyDefaultOutputDevice)
}

func deviceUID(_ device: AudioObjectID) -> String? {
    readString(device, kAudioDevicePropertyDeviceUID)
}

func tapUID(_ tap: AudioObjectID) -> String? {
    readString(tap, kAudioTapPropertyUID)
}

/// The probe only understands native float buffers. If the tap reports another
/// format, confirming from a reinterpreted buffer would be unsafe.
func tapDeliversFloat32(_ tap: AudioObjectID) -> Bool {
    guard let format = readASBD(tap, kAudioTapPropertyFormat) else { return false }
    return (format.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        && format.mBitsPerChannel == 32
        && format.mChannelsPerFrame > 0
}

func createPrivateAggregate(outputUID: String, tapDeviceUID: String, name: String) -> AudioObjectID? {
    let description: [String: Any] = [
        kAudioAggregateDeviceNameKey: name,
        kAudioAggregateDeviceUIDKey: UUID().uuidString,
        kAudioAggregateDeviceMainSubDeviceKey: outputUID,
        kAudioAggregateDeviceIsPrivateKey: true,
        kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
        kAudioAggregateDeviceTapListKey: [[
            kAudioSubTapUIDKey: tapDeviceUID,
            kAudioSubTapDriftCompensationKey: true
        ]]
    ]
    var aggregateID = AudioObjectID(kAudioObjectUnknown)
    let status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregateID)
    guard status == noErr, aggregateID != kAudioObjectUnknown else { return nil }
    return aggregateID
}
