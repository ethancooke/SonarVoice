import Foundation
import CoreAudio
import os.log

/// A user-selectable physical input device.
public struct AudioInputDevice: Identifiable, Hashable, Sendable {
    public let id: AudioDeviceID
    public let uid: String
    public let name: String
    public let inputChannelCount: Int
}

/// Retains a Core Audio system-object property listener and unregisters it on deinit.
public final class AudioSystemListenerToken {
    private let selector: AudioObjectPropertySelector
    private let queue: DispatchQueue
    private let block: AudioObjectPropertyListenerBlock
    private let registered: Bool

    fileprivate init(selector: AudioObjectPropertySelector,
                     queue: DispatchQueue,
                     block: @escaping AudioObjectPropertyListenerBlock,
                     registered: Bool) {
        self.selector = selector
        self.queue = queue
        self.block = block
        self.registered = registered
    }

    deinit {
        guard registered else { return }
        let selector = self.selector
        let queue = self.queue
        let block = self.block
        let removalQueue = (queue === DispatchQueue.main)
            ? DispatchQueue.global(qos: .utility)
            : queue
        removalQueue.async {
            var addr = AudioDeviceUtils.address(selector)
            _ = AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &addr, queue, block)
        }
    }
}

/// Thin, synchronous wrappers around AudioObject property queries.
/// All functions are safe to call from any non-realtime thread.
public enum AudioDeviceUtils {

    private static let logger = Logger(subsystem: "com.sonarvoice.audio", category: "DeviceManagement")

    /// Name of the HAL virtual mic (driver agent).
    public static let virtualMicName = "SonarVoice Mic"
    /// HAL device UID of the virtual mic. Excluded from the picker and from
    /// default-device auto-selection so we never capture our own processed output.
    public static let virtualMicUID = "com.sonarvoice.VirtualMic"

    public static func isVirtualMicUID(_ uid: String) -> Bool {
        uid == virtualMicUID
    }

    /// Rates the HAL virtual mic advertises (`VirtualMicContract.supportedSampleRates`).
    public static let virtualMicSampleRates: [UInt32] = [48_000, 44_100]

    public static func isVirtualMicCompatibleSampleRate(_ rate: Double) -> Bool {
        guard rate.isFinite else { return false }
        let hz = UInt32(rate.rounded())
        return hz == 44_100 || hz == 48_000
    }

    /// Keep 44.1 if the device is already there; otherwise ask for 48 kHz.
    public static func virtualMicCompatibleSampleRate(current: Double) -> Double {
        guard current.isFinite, UInt32(current.rounded()) == 44_100 else { return 48_000 }
        return 44_100
    }

    /// Prefers `systemDefaultUID` when it is a physical device in `devices`;
    /// otherwise the first physical device. Virtual-mic UIDs are never returned.
    public static func preferredPhysicalInput(
        devices: [AudioInputDevice],
        systemDefaultUID: String?
    ) -> AudioInputDevice? {
        if let uid = systemDefaultUID, !isVirtualMicUID(uid),
           let match = devices.first(where: { $0.uid == uid }) {
            return match
        }
        return devices.first { !isVirtualMicUID($0.uid) }
    }

    static func address(_ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    // MARK: - Default / enumeration

    public static func defaultInputDeviceID() -> AudioDeviceID? {
        var addr = address(kAudioHardwarePropertyDefaultInputDevice)
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &deviceID)
        guard status == noErr, deviceID != kAudioObjectUnknown else {
            logger.error("Failed to get default input device (OSStatus: \(status))")
            return allInputDevices().first?.id
        }
        if let uid = deviceUID(deviceID), isVirtualMicUID(uid) {
            logger.warning("System default input is SonarVoice Mic; using another physical input")
            return allInputDevices().first?.id
        }
        return deviceID
    }

    /// Devices with at least one input channel, excluding the virtual SonarVoice Mic.
    public static func allInputDevices() -> [AudioInputDevice] {
        var addr = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        var status = AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size)
        guard status == noErr, size > 0 else { return [] }

        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: kAudioObjectUnknown, count: count)
        status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &deviceIDs)
        guard status == noErr else { return [] }

        return deviceIDs.compactMap { id in
            let channels = inputChannelCount(id)
            guard channels > 0,
                  let uid = deviceUID(id),
                  let name = deviceName(id),
                  !isVirtualMicUID(uid) else { return nil }
            return AudioInputDevice(id: id, uid: uid, name: name, inputChannelCount: channels)
        }
    }

    public static func deviceID(forUID uid: String) -> AudioDeviceID? {
        allInputDevices().first(where: { $0.uid == uid })?.id
    }

    /// Invokes `handler` (on `queue`, default main) whenever the set of hardware
    /// audio devices changes. Retain the returned token to keep the listener alive;
    /// releasing it unregisters the listener.
    @discardableResult
    public static func addDeviceListChangeListener(queue: DispatchQueue = .main,
                                                   _ handler: @escaping () -> Void) -> AudioSystemListenerToken {
        addSystemListener(kAudioHardwarePropertyDevices, queue: queue, handler, failure: "device-list")
    }

    /// Invokes `handler` (on `queue`, default main) when the system default input
    /// changes. Retain the returned token to keep the listener alive;
    /// releasing it unregisters the listener.
    @discardableResult
    public static func addDefaultInputChangeListener(queue: DispatchQueue = .main,
                                                     _ handler: @escaping () -> Void) -> AudioSystemListenerToken {
        addSystemListener(kAudioHardwarePropertyDefaultInputDevice, queue: queue, handler, failure: "default-input")
    }

    private static func addSystemListener(_ selector: AudioObjectPropertySelector,
                                          queue: DispatchQueue,
                                          _ handler: @escaping () -> Void,
                                          failure: String) -> AudioSystemListenerToken {
        var addr = address(selector)
        let block: AudioObjectPropertyListenerBlock = { _, _ in handler() }
        let status = AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, queue, block)
        if status != noErr {
            logger.error("Failed to observe \(failure, privacy: .public) changes (OSStatus: \(status))")
        }
        return AudioSystemListenerToken(selector: selector, queue: queue, block: block, registered: status == noErr)
    }

    // MARK: - Per-device properties

    public static func deviceUID(_ deviceID: AudioDeviceID) -> String? {
        copyStringProperty(deviceID, selector: kAudioDevicePropertyDeviceUID)
    }

    public static func deviceName(_ deviceID: AudioDeviceID) -> String? {
        copyStringProperty(deviceID, selector: kAudioObjectPropertyName)
    }

    /// Healthy range of hardware IO buffer frame sizes (at 44.1 / 48 kHz: ~1.3–23 ms).
    /// When a device is already within this range we keep its existing buffer size
    /// instead of mutating a device-wide property shared with other audio clients.
    public static let acceptableBufferFrameRange: ClosedRange<UInt32> = 64...1024

    public static func shouldKeepBufferFrameSize(_ currentFrames: UInt32?) -> Bool {
        guard let currentFrames else { return false }
        return acceptableBufferFrameRange.contains(currentFrames)
    }

    public static func bufferFrameSize(_ deviceID: AudioDeviceID) -> UInt32? {
        var addr = address(kAudioDevicePropertyBufferFrameSize)
        var frames: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &frames)
        guard status == noErr, frames > 0 else { return nil }
        return frames
    }

    public static func nominalSampleRate(_ deviceID: AudioDeviceID) -> Double? {
        var addr = address(kAudioDevicePropertyNominalSampleRate)
        var rate: Double = 0
        var size = UInt32(MemoryLayout<Double>.size)
        let status = AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &rate)
        guard status == noErr, rate.isFinite, rate > 0 else { return nil }
        return rate
    }

    /// Asks the device for `rate`, then returns whatever nominal rate the HAL actually has.
    @discardableResult
    public static func requestNominalSampleRate(_ rate: Double, on deviceID: AudioDeviceID) -> Double? {
        guard rate.isFinite, rate > 0 else { return nominalSampleRate(deviceID) }
        var addr = address(kAudioDevicePropertyNominalSampleRate)
        var value = rate
        let status = AudioObjectSetPropertyData(
            deviceID, &addr, 0, nil, UInt32(MemoryLayout<Double>.size), &value)
        if status != noErr {
            logger.warning("Could not set nominal sample rate to \(rate) (OSStatus: \(status))")
        }
        return nominalSampleRate(deviceID)
    }

    public static func inputChannelCount(_ deviceID: AudioDeviceID) -> Int {
        channelCount(deviceID, scope: kAudioObjectPropertyScopeInput)
    }

    public static func outputChannelCount(_ deviceID: AudioDeviceID) -> Int {
        channelCount(deviceID, scope: kAudioObjectPropertyScopeOutput)
    }

    private static func channelCount(_ deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
        var addr = address(kAudioDevicePropertyStreamConfiguration, scope: scope)
        var size: UInt32 = 0
        var status = AudioObjectGetPropertyDataSize(deviceID, &addr, 0, nil, &size)
        guard status == noErr, size > 0 else { return 0 }

        let ablMemory = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { ablMemory.deallocate() }
        status = AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, ablMemory)
        guard status == noErr else { return 0 }

        let abl = UnsafeMutableAudioBufferListPointer(ablMemory.assumingMemoryBound(to: AudioBufferList.self))
        return abl.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    public static func isAlive(_ deviceID: AudioDeviceID) -> Bool {
        var addr = address(kAudioDevicePropertyDeviceIsAlive)
        var alive: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &alive)
        return status == noErr && alive != 0
    }

    public static func inputStreamIDs(_ deviceID: AudioDeviceID) -> [AudioStreamID] {
        var addr = address(kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeInput)
        var size: UInt32 = 0
        var status = AudioObjectGetPropertyDataSize(deviceID, &addr, 0, nil, &size)
        guard status == noErr, size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<AudioStreamID>.size
        var ids = [AudioStreamID](repeating: 0, count: count)
        status = AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &ids)
        guard status == noErr else { return [] }
        return ids
    }

    /// Current input-scope mix format, or the first input stream's virtual format.
    public static func inputStreamFormat(_ deviceID: AudioDeviceID) -> AudioStreamBasicDescription? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamFormat,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain)
        if let format = getASBD(deviceID, &addr) {
            return format
        }
        guard let streamID = inputStreamIDs(deviceID).first else { return nil }
        var streamAddr = AudioObjectPropertyAddress(
            mSelector: kAudioStreamPropertyVirtualFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        return getASBD(streamID, &streamAddr)
    }

    /// Requests 32-bit float PCM on the input scope, keeping rate/channel layout.
    /// Returns the format the HAL will actually deliver, or nil if it is not Float32.
    @discardableResult
    public static func requestInputFloat32(_ deviceID: AudioDeviceID, sampleRate: Double) -> AudioStreamBasicDescription? {
        guard var current = inputStreamFormat(deviceID) else { return nil }
        if isFloat32PCM(current) { return current }

        var desired = current
        let nonInterleaved = (current.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        desired.mFormatID = kAudioFormatLinearPCM
        desired.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked
        if nonInterleaved {
            desired.mFormatFlags |= kAudioFormatFlagIsNonInterleaved
        }
        desired.mBitsPerChannel = 32
        desired.mFramesPerPacket = 1
        if desired.mChannelsPerFrame == 0 {
            desired.mChannelsPerFrame = UInt32(max(inputChannelCount(deviceID), 1))
        }
        if desired.mSampleRate <= 0 {
            desired.mSampleRate = sampleRate
        }
        if nonInterleaved {
            desired.mBytesPerFrame = 4
            desired.mBytesPerPacket = 4
        } else {
            desired.mBytesPerFrame = 4 * desired.mChannelsPerFrame
            desired.mBytesPerPacket = desired.mBytesPerFrame
        }

        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamFormat,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        _ = AudioObjectSetPropertyData(deviceID, &addr, 0, nil, size, &desired)

        if let updated = inputStreamFormat(deviceID), isFloat32PCM(updated) {
            return updated
        }

        // Device-level set refused: try each input stream's virtual format.
        for streamID in inputStreamIDs(deviceID) {
            var streamAddr = AudioObjectPropertyAddress(
                mSelector: kAudioStreamPropertyVirtualFormat,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain)
            size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            var streamFormat = desired
            _ = AudioObjectSetPropertyData(streamID, &streamAddr, 0, nil, size, &streamFormat)
        }
        current = inputStreamFormat(deviceID) ?? current
        return isFloat32PCM(current) ? current : nil
    }

    public static func isFloat32PCM(_ format: AudioStreamBasicDescription) -> Bool {
        format.mFormatID == kAudioFormatLinearPCM
            && (format.mFormatFlags & kAudioFormatFlagIsFloat) != 0
            && format.mBitsPerChannel == 32
    }

    /// Restricts `procID` to input-scope streams so combo devices do not deliver
    /// (or expect) output buffers in the same IOProc. Non-fatal if the HAL refuses.
    public static func restrictIOProcToInputStreams(
        deviceID: AudioDeviceID,
        procID: AudioDeviceIOProcID
    ) {
        let streamCount = inputStreamIDs(deviceID).count
        guard streamCount > 0 else { return }

        let extra = MemoryLayout<UInt32>.stride * max(streamCount - 1, 0)
        let byteCount = MemoryLayout<AudioHardwareIOProcStreamUsage>.size + extra
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: byteCount,
            alignment: MemoryLayout<AudioHardwareIOProcStreamUsage>.alignment)
        defer { raw.deallocate() }
        raw.initializeMemory(as: UInt8.self, repeating: 0, count: byteCount)

        let usage = raw.assumingMemoryBound(to: AudioHardwareIOProcStreamUsage.self)
        usage.pointee.mIOProc = unsafeBitCast(procID, to: UnsafeMutableRawPointer.self)
        usage.pointee.mNumberStreams = UInt32(streamCount)
        if let onOffset = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn) {
            let onPtr = raw.advanced(by: onOffset).assumingMemoryBound(to: UInt32.self)
            for index in 0..<streamCount {
                onPtr[index] = 1
            }
        }

        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyIOProcStreamUsage,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain)
        let status = AudioObjectSetPropertyData(
            deviceID, &addr, 0, nil, UInt32(byteCount), raw)
        if status != noErr {
            logger.warning(
                "Could not set IOProc stream usage (OSStatus: \(status)) — combo-device output streams may still be present")
        }
    }

    private static func getASBD(_ objectID: AudioObjectID, _ addr: inout AudioObjectPropertyAddress) -> AudioStreamBasicDescription? {
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let status = AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, &format)
        guard status == noErr, format.mFormatID != 0 else { return nil }
        return format
    }

    // MARK: - Private

    private static func copyStringProperty(_ objectID: AudioObjectID, selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector)
        var unmanaged: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &unmanaged) { ptr -> OSStatus in
            AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, ptr)
        }
        guard status == noErr, let cfString = unmanaged?.takeRetainedValue() else { return nil }
        return cfString as String
    }
}
