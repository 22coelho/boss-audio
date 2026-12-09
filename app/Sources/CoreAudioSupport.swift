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
