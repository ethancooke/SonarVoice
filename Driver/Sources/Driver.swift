// SonarVoice HAL plug-in — user-space AudioServerPlugIn (CFPlugIn).
//
// Pattern: Swift `@convention(c)` vtable, same approach as timschmolka/hush.
// IO path: C primitives, atomics, memcpy/memset. No allocation, no file I/O,
// no HAL client APIs, no UI, no os_unfair_lock.

import CoreAudio
import CoreAudio.AudioServerPlugIn
import CoreFoundation
import Darwin
import Dispatch
import SonarVoiceShared
import os

// MARK: - Object graph

private enum Obj {
    static let plugIn: AudioObjectID = AudioObjectID(kAudioObjectPlugInObject)
    static let box: AudioObjectID = 2
    static let device: AudioObjectID = 3
    static let stream: AudioObjectID = 4
}

private let kZeroTimeStampPeriod: UInt32 = 4096
private let kIOOpReadInput: UInt32 = AudioServerPlugInIOOperation.readInput.rawValue

private let gTypeUUID = CFUUIDCreateFromString(kCFAllocatorDefault, "443ABAB8-E7B3-491A-B985-BEB9187030DB" as CFString)!
private let gDriverIfaceUUID = CFUUIDCreateFromString(kCFAllocatorDefault, "EEA5773D-CC43-49F1-8E00-8F96E7D23B17" as CFString)!
private let gIUnknownUUID = CFUUIDCreateFromString(kCFAllocatorDefault, "00000000-0000-0000-C000-000000000046" as CFString)!

private let gLog = Logger(subsystem: VirtualMicContract.bundleIdentifier, category: "driver")

// MARK: - Global state (HAL plug-ins are singletons)

private let gCOMLock: UnsafeMutablePointer<os_unfair_lock> = {
    let p = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
    p.initialize(to: os_unfair_lock())
    return p
}()

@inline(__always) private func lockCOM() { os_unfair_lock_lock(gCOMLock) }
@inline(__always) private func unlockCOM() { os_unfair_lock_unlock(gCOMLock) }

private func allocU32(_ value: UInt32) -> UnsafeMutablePointer<UInt32> {
    let p = UnsafeMutablePointer<UInt32>.allocate(capacity: 1)
    p.initialize(to: value)
    return p
}

private func allocU64(_ value: UInt64) -> UnsafeMutablePointer<UInt64> {
    let p = UnsafeMutablePointer<UInt64>.allocate(capacity: 1)
    p.initialize(to: value)
    return p
}

private var gRefCount: UInt32 = 0
nonisolated(unsafe) private var gHost: AudioServerPlugInHostRef?
nonisolated(unsafe) private var gRegion: UnsafeMutableRawPointer?
nonisolated(unsafe) private var gRegionSize: UInt64 = 0
nonisolated(unsafe) private var gMemoryEntry: mach_port_t = 0
nonisolated(unsafe) private var gWriterSession: mach_port_t = 0
nonisolated(unsafe) private var gRing: SPSCFloatRing?
nonisolated(unsafe) private var gMachReceiveSource: DispatchSourceMachReceive?

private let gIOCount = allocU64(0)
private let gHostTicksBits = allocU64(0)
private let gNumberTimeStamps = allocU64(0)
private let gAnchorHostTime = allocU64(0)
private let gClockSeed = allocU64(1)
private let gSampleRateHz = allocU32(VirtualMicContract.defaultSampleRateHz)
private let gChannelCount = allocU32(VirtualMicChannelMode.stereoDup.channelCount)
private let gPendingChange = allocU64(0)
private let gWatchStop = allocU32(0)

// MARK: - Format

@inline(__always)
private func asbd(rate: Float64, channels: UInt32) -> AudioStreamBasicDescription {
    let bytes = channels * 4
    return AudioStreamBasicDescription(
        mSampleRate: rate,
        mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagsNativeEndian | kAudioFormatFlagIsPacked,
        mBytesPerPacket: bytes,
        mFramesPerPacket: 1,
        mBytesPerFrame: bytes,
        mChannelsPerFrame: channels,
        mBitsPerChannel: 32,
        mReserved: 0
    )
}

@inline(__always)
private func currentASBD() -> AudioStreamBasicDescription {
    asbd(rate: Float64(sv_atomic_load_u32(gSampleRateHz)),
         channels: sv_atomic_load_u32(gChannelCount))
}

@inline(__always)
private func packChange(rate: UInt32, channels: UInt32) -> UInt64 {
    UInt64(rate) | (UInt64(channels) << 32)
}

@inline(__always)
private func unpackChange(_ action: UInt64) -> (UInt32, UInt32) {
    (UInt32(action & 0xFFFF_FFFF), UInt32(action >> 32))
}

private func isSupported(rate: UInt32, channels: UInt32) -> Bool {
    (rate == 44_100 || rate == 48_000) && (channels == 1 || channels == 2)
}

// MARK: - Property encoding

private enum PropertyValue {
    case uint32(UInt32)
    case objectID(AudioObjectID)
    case float64(Float64)
    case string(String)
    case pair(UInt32, UInt32)
    case asbd(AudioStreamBasicDescription)
    case objectIDs([AudioObjectID])
    case valueRanges([AudioValueRange])
    case rangedFormats([AudioStreamRangedDescription])
    case channelLayout(AudioChannelLayout)
    case empty

    var byteSize: UInt32 {
        switch self {
        case .uint32, .objectID: return UInt32(MemoryLayout<UInt32>.size)
        case .float64: return UInt32(MemoryLayout<Float64>.size)
        case .string: return UInt32(MemoryLayout<UnsafeRawPointer>.size)
        case .pair: return UInt32(2 * MemoryLayout<UInt32>.size)
        case .asbd: return UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        case .objectIDs(let v): return UInt32(v.count * MemoryLayout<AudioObjectID>.size)
        case .valueRanges(let v): return UInt32(v.count * MemoryLayout<AudioValueRange>.size)
        case .rangedFormats(let v): return UInt32(v.count * MemoryLayout<AudioStreamRangedDescription>.size)
        case .channelLayout: return UInt32(MemoryLayout<AudioChannelLayout>.size)
        case .empty: return 0
        }
    }

    func write(to dst: UnsafeMutableRawPointer, maxBytes: UInt32) -> UInt32 {
        let size = byteSize
        guard maxBytes >= size, size > 0 else { return 0 }
        switch self {
        case let .uint32(v): dst.storeBytes(of: v, as: UInt32.self)
        case let .objectID(v): dst.storeBytes(of: v, as: AudioObjectID.self)
        case let .float64(v): dst.storeBytes(of: v, as: Float64.self)
        case let .string(s):
            dst.storeBytes(of: Unmanaged.passRetained(s as CFString).toOpaque(), as: UnsafeMutableRawPointer.self)
        case let .pair(a, b):
            dst.storeBytes(of: a, toByteOffset: 0, as: UInt32.self)
            dst.storeBytes(of: b, toByteOffset: MemoryLayout<UInt32>.size, as: UInt32.self)
        case let .asbd(v): dst.storeBytes(of: v, as: AudioStreamBasicDescription.self)
        case let .objectIDs(v):
            v.withUnsafeBytes { raw in
                dst.copyMemory(from: raw.baseAddress!, byteCount: Int(size))
            }
        case let .valueRanges(v):
            v.withUnsafeBytes { raw in
                dst.copyMemory(from: raw.baseAddress!, byteCount: Int(size))
            }
        case let .rangedFormats(v):
            v.withUnsafeBytes { raw in
                dst.copyMemory(from: raw.baseAddress!, byteCount: Int(size))
            }
        case let .channelLayout(v): dst.storeBytes(of: v, as: AudioChannelLayout.self)
        case .empty: break
        }
        return size
    }
}

private func availableRates() -> [AudioValueRange] {
    VirtualMicContract.supportedSampleRates.map {
        AudioValueRange(mMinimum: Float64($0), mMaximum: Float64($0))
    }
}

private func availableFormats() -> [AudioStreamRangedDescription] {
    var out: [AudioStreamRangedDescription] = []
    for rate in VirtualMicContract.supportedSampleRates {
        for channels: UInt32 in [2, 1] {
            let format = asbd(rate: Float64(rate), channels: channels)
            out.append(AudioStreamRangedDescription(
                mFormat: format,
                mSampleRateRange: AudioValueRange(mMinimum: Float64(rate), mMaximum: Float64(rate))
            ))
        }
    }
    return out
}

private func layoutForChannels(_ channels: UInt32) -> AudioChannelLayout {
    var layout = AudioChannelLayout()
    layout.mChannelLayoutTag = channels == 1
        ? kAudioChannelLayoutTag_Mono
        : kAudioChannelLayoutTag_Stereo
    return layout
}

// MARK: - Vtable

private let gInterface: UnsafeMutablePointer<AudioServerPlugInDriverInterface> = {
    let p = UnsafeMutablePointer<AudioServerPlugInDriverInterface>.allocate(capacity: 1)
    p.initialize(to: makeInterface())
    return p
}()

private let gDriverRef: AudioServerPlugInDriverRef = {
    let pp = UnsafeMutablePointer<UnsafeMutablePointer<AudioServerPlugInDriverInterface>?>.allocate(capacity: 1)
    pp.initialize(to: gInterface)
    return pp
}()

private func makeInterface() -> AudioServerPlugInDriverInterface {
    AudioServerPlugInDriverInterface(
        _reserved: nil,
        QueryInterface: { driver, uuid, outInterface in queryInterface(driver, uuid, outInterface) },
        AddRef: { _ in
            lockCOM()
            if gRefCount < UInt32.max { gRefCount += 1 }
            let r = gRefCount
            unlockCOM()
            return r
        },
        Release: { _ in
            lockCOM()
            if gRefCount > 0 { gRefCount -= 1 }
            let r = gRefCount
            unlockCOM()
            return r
        },
        Initialize: { _, host in
            gHost = host
            openRingAndMachService()
            startWatchThread()
            gLog.info("SonarVoice Mic initialized (Mach \(VirtualMicContract.machServiceName, privacy: .public))")
            return noErr
        },
        CreateDevice: { _, _, _, _ in kAudioHardwareUnsupportedOperationError },
        DestroyDevice: { _, _ in kAudioHardwareUnsupportedOperationError },
        AddDeviceClient: { _, _, _ in noErr },
        RemoveDeviceClient: { _, _, _ in noErr },
        PerformDeviceConfigurationChange: { _, device, action, _ in performChange(device, action) },
        AbortDeviceConfigurationChange: { _, _, _, _ in
            sv_atomic_store_u64(gPendingChange, 0)
            return noErr
        },
        HasProperty: { (_, obj, _, addr) in DarwinBoolean(hasProperty(obj, addr)) },
        IsPropertySettable: { (_, obj, _, addr, outSettable) in isSettable(obj, addr, outSettable) },
        GetPropertyDataSize: { (_, obj, _, addr, _, qual, outSize) in
            getSize(obj, addr, qual, outSize)
        },
        GetPropertyData: { (_, obj, _, addr, _, qual, inSize, outSize, outData) in
            getData(obj, addr, qual, inSize, outSize, outData)
        },
        SetPropertyData: { (_, obj, _, addr, _, _, inSize, inData) in
            setData(obj, addr, inSize, inData)
        },
        StartIO: { (_, device, _) in startIO(device) },
        StopIO: { (_, device, _) in stopIO(device) },
        GetZeroTimeStamp: { (_, device, _, outSampleTime, outHostTime, outSeed) in
            zeroTimeStamp(device, outSampleTime, outHostTime, outSeed)
        },
        WillDoIOOperation: { (_, _, _, opID, outWillDo, outWillDoInPlace) in
            let will = (opID == kIOOpReadInput)
            outWillDo.pointee = DarwinBoolean(will)
            outWillDoInPlace.pointee = DarwinBoolean(true)
            return noErr
        },
        BeginIOOperation: { _, _, _, _, _, _ in noErr },
        DoIOOperation: { (_, _, _, _, opID, frameSize, _, ioMainBuffer, _) in
            doIO(opID: opID, frames: frameSize, buffer: ioMainBuffer)
        },
        EndIOOperation: { _, _, _, _, _, _ in noErr }
    )
}

@_cdecl("SonarVoiceDriverCreate")
public func SonarVoiceDriverCreate(_ allocator: CFAllocator?, _ requestedTypeUUID: CFUUID?) -> UnsafeMutableRawPointer? {
    guard let requested = requestedTypeUUID, CFEqual(requested, gTypeUUID) else { return nil }
    return UnsafeMutableRawPointer(gDriverRef)
}

private func queryInterface(_ driver: UnsafeMutableRawPointer?,
                            _ uuid: CFUUIDBytes,
                            _ outInterface: UnsafeMutablePointer<LPVOID?>?) -> HRESULT {
    guard driver == UnsafeMutableRawPointer(gDriverRef), let outInterface else {
        return HRESULT(kAudioHardwareBadObjectError)
    }
    let requested = CFUUIDCreateFromUUIDBytes(kCFAllocatorDefault, uuid)
    if CFEqual(requested, gDriverIfaceUUID) || CFEqual(requested, gIUnknownUUID) {
        lockCOM(); if gRefCount < UInt32.max { gRefCount += 1 }; unlockCOM()
        outInterface.pointee = UnsafeMutableRawPointer(gDriverRef)
        return HRESULT(0)
    }
    return HRESULT(bitPattern: 0x8000_0004)
}

// MARK: - Anonymous ring + Mach service

private func openRingAndMachService() {
    var ptr: UnsafeMutableRawPointer?
    var size: UInt64 = 0
    var entry: UInt32 = 0
    let kr = sv_ring_region_allocate(&ptr, &size, &entry)
    guard kr == KERN_SUCCESS, let ptr else {
        gLog.error("mach_vm_allocate ring failed: \(kr)")
        gRegion = nil
        return
    }
    gRegion = ptr
    gRegionSize = size
    gMemoryEntry = entry
    _ = SPSCFloatRing.initializeHeader(ptr.assumingMemoryBound(to: SVShmHeader.self))
    gRing = SPSCFloatRing(region: ptr)
    gLog.info("anonymous ring \(size) bytes")

    var service: UInt32 = 0
    let check = VirtualMicContract.machServiceName.withCString { sv_mach_server_check_in($0, &service) }
    guard check == KERN_SUCCESS else {
        gLog.error("bootstrap_check_in(\(VirtualMicContract.machServiceName, privacy: .public)) failed: \(check)")
        return
    }
    let source = DispatchSource.makeMachReceiveSource(port: service, queue: DispatchQueue.global(qos: .utility))
    source.setEventHandler {
        _ = withUnsafeMutablePointer(to: &gWriterSession) { lease in
            sv_mach_server_handle_one(service, gMemoryEntry, gRegionSize, lease)
        }
    }
    source.resume()
    gMachReceiveSource = source
}

private func startWatchThread() {
    DispatchQueue.global(qos: .utility).async {
        watchLoop()
    }
}

private func watchLoop() {
    while sv_atomic_load_u32(gWatchStop) == 0 {
        usleep(20_000)
        guard let region = gRegion else { continue }
        let header = region.assumingMemoryBound(to: SVShmHeader.self)
        if header.pointee.magic != SV_SHM_MAGIC || header.pointee.version != SV_SHM_VERSION {
            continue
        }
        let beat = sv_atomic_load_u64(&header.pointee.heartbeatHostTime)
        if beat == 0 { continue }
        let age = HostTime.ticksToNanoseconds(HostTime.now() &- beat)
        if age >= SV_HEARTBEAT_STALE_NS { continue }

        let rate = sv_atomic_load_u32(&header.pointee.sampleRateHz)
        let mode = sv_atomic_load_u32(&header.pointee.channelMode)
        let channels: UInt32 = (mode == SV_CHANNEL_MONO) ? 1 : 2
        guard isSupported(rate: rate, channels: channels) else { continue }

        let curRate = sv_atomic_load_u32(gSampleRateHz)
        let curCh = sv_atomic_load_u32(gChannelCount)
        let pending = sv_atomic_load_u64(gPendingChange)
        if rate == curRate && channels == curCh { continue }
        if pending != 0 { continue }
        requestChange(rate: rate, channels: channels)
    }
}

private func requestChange(rate: UInt32, channels: UInt32) {
    guard let host = gHost else { return }
    let action = packChange(rate: rate, channels: channels)
    sv_atomic_store_u64(gPendingChange, action)
    let status = host.pointee.RequestDeviceConfigurationChange(host, Obj.device, action, nil)
    if status != noErr {
        sv_atomic_store_u64(gPendingChange, 0)
        gLog.error("RequestDeviceConfigurationChange failed: \(status)")
    }
}

private func performChange(_ device: AudioObjectID, _ action: UInt64) -> OSStatus {
    guard device == Obj.device else { return kAudioHardwareBadObjectError }
    let (rate, channels) = unpackChange(action)
    guard isSupported(rate: rate, channels: channels) else { return kAudioHardwareIllegalOperationError }
    sv_atomic_store_u32(gSampleRateHz, rate)
    sv_atomic_store_u32(gChannelCount, channels)
    sv_atomic_store_u64(gPendingChange, 0)
    _ = sv_atomic_fetch_add_u64(gClockSeed, 1)
    recomputeHostTicks()
    return noErr
}

private func recomputeHostTicks() {
    let rate = max(sv_atomic_load_u32(gSampleRateHz), 1)
    let ticks = HostTime.hostClockFrequencyHz() / Float64(rate)
    sv_atomic_store_u64(gHostTicksBits, ticks.bitPattern)
}

// MARK: - Properties

private func hasProperty(_ obj: AudioObjectID, _ addr: UnsafePointer<AudioObjectPropertyAddress>?) -> Bool {
    guard let a = addr?.pointee else { return false }
    return value(for: obj, a.mSelector, scope: a.mScope, qualifier: nil) != nil
}

private func isSettable(_ obj: AudioObjectID,
                        _ addr: UnsafePointer<AudioObjectPropertyAddress>?,
                        _ outSettable: UnsafeMutablePointer<DarwinBoolean>?) -> OSStatus {
    guard let sel = addr?.pointee.mSelector else { return kAudioHardwareBadObjectError }
    switch sel {
    case kAudioDevicePropertyNominalSampleRate,
         kAudioStreamPropertyVirtualFormat,
         kAudioStreamPropertyPhysicalFormat,
         kAudioStreamPropertyIsActive:
        outSettable?.pointee = true
    default:
        outSettable?.pointee = false
    }
    return noErr
}

private func value(for object: AudioObjectID,
                   _ selector: AudioObjectPropertySelector,
                   scope: AudioObjectPropertyScope,
                   qualifier: UnsafeRawPointer?) -> PropertyValue? {
    switch object {
    case Obj.plugIn:
        switch selector {
        case kAudioObjectPropertyBaseClass: return .uint32(UInt32(kAudioObjectClassID))
        case kAudioObjectPropertyClass: return .uint32(UInt32(kAudioPlugInClassID))
        case kAudioObjectPropertyOwner: return .objectID(AudioObjectID(kAudioObjectUnknown))
        case kAudioObjectPropertyManufacturer: return .string(VirtualMicContract.manufacturer)
        case kAudioObjectPropertyOwnedObjects: return .objectIDs([Obj.box, Obj.device])
        case kAudioPlugInPropertyDeviceList: return .objectID(Obj.device)
        case kAudioPlugInPropertyBoxList: return .objectID(Obj.box)
        case kAudioPlugInPropertyTranslateUIDToDevice:
            let uid = qualifier?.load(as: CFString.self)
            let match = uid.map { CFEqual($0, VirtualMicContract.deviceUID as CFString) } ?? false
            return .objectID(match ? Obj.device : AudioObjectID(kAudioObjectUnknown))
        case kAudioPlugInPropertyResourceBundle: return .string("")
        default: return nil
        }

    case Obj.box:
        switch selector {
        case kAudioObjectPropertyBaseClass: return .uint32(UInt32(kAudioObjectClassID))
        case kAudioObjectPropertyClass: return .uint32(UInt32(kAudioBoxClassID))
        case kAudioObjectPropertyOwner: return .objectID(Obj.plugIn)
        case kAudioObjectPropertyName: return .string(VirtualMicContract.deviceName)
        case kAudioObjectPropertyManufacturer: return .string(VirtualMicContract.manufacturer)
        case kAudioObjectPropertyOwnedObjects: return .objectID(Obj.device)
        case kAudioBoxPropertyBoxUID: return .string(VirtualMicContract.deviceUID + ".box")
        case kAudioBoxPropertyTransportType: return .uint32(UInt32(kAudioDeviceTransportTypeVirtual))
        case kAudioBoxPropertyHasAudio: return .uint32(1)
        case kAudioBoxPropertyHasVideo, kAudioBoxPropertyHasMIDI, kAudioBoxPropertyIsProtected:
            return .uint32(0)
        case kAudioBoxPropertyAcquired: return .uint32(1)
        case kAudioBoxPropertyAcquisitionFailed: return .uint32(0)
        case kAudioBoxPropertyDeviceList: return .objectID(Obj.device)
        default: return nil
        }

    case Obj.device:
        switch selector {
        case kAudioObjectPropertyBaseClass: return .uint32(UInt32(kAudioObjectClassID))
        case kAudioObjectPropertyClass: return .uint32(UInt32(kAudioDeviceClassID))
        case kAudioObjectPropertyOwner: return .objectID(Obj.box)
        case kAudioObjectPropertyName: return .string(VirtualMicContract.deviceName)
        case kAudioObjectPropertyManufacturer: return .string(VirtualMicContract.manufacturer)
        case kAudioObjectPropertyOwnedObjects, kAudioDevicePropertyStreams:
            return scope == kAudioObjectPropertyScopeOutput ? .empty : .objectID(Obj.stream)
        case kAudioDevicePropertyDeviceUID: return .string(VirtualMicContract.deviceUID)
        case kAudioDevicePropertyModelUID: return .string(VirtualMicContract.modelUID)
        case kAudioDevicePropertyTransportType: return .uint32(UInt32(kAudioDeviceTransportTypeVirtual))
        case kAudioDevicePropertyRelatedDevices: return .objectID(Obj.device)
        case kAudioDevicePropertyClockDomain: return .uint32(0)
        case kAudioDevicePropertyDeviceIsAlive: return .uint32(1)
        case kAudioDevicePropertyDeviceIsRunning:
            return .uint32(sv_atomic_load_u64(gIOCount) > 0 ? 1 : 0)
        case kAudioDevicePropertyDeviceCanBeDefaultDevice:
            return .uint32(scope == kAudioObjectPropertyScopeOutput ? 0 : 1)
        case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
            return .uint32(0)
        case kAudioDevicePropertyLatency, kAudioDevicePropertySafetyOffset, kAudioDevicePropertyIsHidden:
            return .uint32(0)
        case kAudioObjectPropertyControlList: return .empty
        case kAudioDevicePropertyNominalSampleRate:
            return .float64(Float64(sv_atomic_load_u32(gSampleRateHz)))
        case kAudioDevicePropertyAvailableNominalSampleRates:
            return .valueRanges(availableRates())
        case kAudioDevicePropertyPreferredChannelsForStereo:
            let ch = sv_atomic_load_u32(gChannelCount)
            return ch == 1 ? .pair(1, 1) : .pair(1, 2)
        case kAudioDevicePropertyPreferredChannelLayout:
            return .channelLayout(layoutForChannels(sv_atomic_load_u32(gChannelCount)))
        case kAudioDevicePropertyZeroTimeStampPeriod: return .uint32(kZeroTimeStampPeriod)
        default: return nil
        }

    case Obj.stream:
        switch selector {
        case kAudioObjectPropertyBaseClass: return .uint32(UInt32(kAudioObjectClassID))
        case kAudioObjectPropertyClass: return .uint32(UInt32(kAudioStreamClassID))
        case kAudioObjectPropertyOwner: return .objectID(Obj.device)
        case kAudioObjectPropertyName: return .string(VirtualMicContract.deviceName)
        case kAudioObjectPropertyOwnedObjects: return .empty
        case kAudioStreamPropertyIsActive: return .uint32(1)
        case kAudioStreamPropertyDirection: return .uint32(1)
        case kAudioStreamPropertyTerminalType: return .uint32(UInt32(kAudioStreamTerminalTypeMicrophone))
        case kAudioStreamPropertyStartingChannel: return .uint32(1)
        case kAudioStreamPropertyLatency: return .uint32(0)
        case kAudioStreamPropertyVirtualFormat, kAudioStreamPropertyPhysicalFormat:
            return .asbd(currentASBD())
        case kAudioStreamPropertyAvailableVirtualFormats, kAudioStreamPropertyAvailablePhysicalFormats:
            return .rangedFormats(availableFormats())
        default: return nil
        }

    default:
        return nil
    }
}

private func getSize(_ obj: AudioObjectID,
                     _ addr: UnsafePointer<AudioObjectPropertyAddress>?,
                     _ qual: UnsafeRawPointer?,
                     _ outSize: UnsafeMutablePointer<UInt32>?) -> OSStatus {
    guard let a = addr?.pointee else { return kAudioHardwareBadObjectError }
    guard let v = value(for: obj, a.mSelector, scope: a.mScope, qualifier: qual) else {
        return kAudioHardwareUnknownPropertyError
    }
    outSize?.pointee = v.byteSize
    return noErr
}

private func getData(_ obj: AudioObjectID,
                     _ addr: UnsafePointer<AudioObjectPropertyAddress>?,
                     _ qual: UnsafeRawPointer?,
                     _ inSize: UInt32,
                     _ outSize: UnsafeMutablePointer<UInt32>?,
                     _ outData: UnsafeMutableRawPointer?) -> OSStatus {
    guard let a = addr?.pointee else { return kAudioHardwareBadObjectError }
    guard let v = value(for: obj, a.mSelector, scope: a.mScope, qualifier: qual) else {
        return kAudioHardwareUnknownPropertyError
    }
    if let outData {
        outSize?.pointee = v.write(to: outData, maxBytes: inSize)
    } else {
        outSize?.pointee = v.byteSize
    }
    return noErr
}

private func setData(_ obj: AudioObjectID,
                     _ addr: UnsafePointer<AudioObjectPropertyAddress>?,
                     _ inSize: UInt32,
                     _ inData: UnsafeRawPointer?) -> OSStatus {
    guard let sel = addr?.pointee.mSelector else { return kAudioHardwareBadObjectError }
    switch sel {
    case kAudioDevicePropertyNominalSampleRate:
        guard inSize >= MemoryLayout<Float64>.size, let inData else {
            return kAudioHardwareBadPropertySizeError
        }
        let rate = UInt32(inData.load(as: Float64.self).rounded())
        let channels = sv_atomic_load_u32(gChannelCount)
        guard isSupported(rate: rate, channels: channels) else { return kAudioHardwareIllegalOperationError }
        requestChange(rate: rate, channels: channels)
        return noErr
    case kAudioStreamPropertyVirtualFormat, kAudioStreamPropertyPhysicalFormat:
        guard inSize >= MemoryLayout<AudioStreamBasicDescription>.size, let inData else {
            return kAudioHardwareBadPropertySizeError
        }
        let format = inData.load(as: AudioStreamBasicDescription.self)
        let rate = UInt32(format.mSampleRate.rounded())
        let channels = format.mChannelsPerFrame
        guard format.mFormatID == kAudioFormatLinearPCM,
              isSupported(rate: rate, channels: channels) else {
            return kAudioHardwareIllegalOperationError
        }
        requestChange(rate: rate, channels: channels)
        return noErr
    case kAudioStreamPropertyIsActive:
        return noErr
    default:
        return kAudioHardwareUnknownPropertyError
    }
}

// MARK: - IO

private func startIO(_ device: AudioObjectID) -> OSStatus {
    guard device == Obj.device else { return kAudioHardwareBadObjectError }
    let previous = sv_atomic_fetch_add_u64(gIOCount, 1)
    if previous == 0 {
        recomputeHostTicks()
        sv_atomic_store_u64(gNumberTimeStamps, 0)
        sv_atomic_store_u64(gAnchorHostTime, mach_absolute_time())
    }
    return noErr
}

private func stopIO(_ device: AudioObjectID) -> OSStatus {
    guard device == Obj.device else { return kAudioHardwareBadObjectError }
    while true {
        let current = sv_atomic_load_u64(gIOCount)
        if current == 0 { break }
        if sv_atomic_cas_u64(gIOCount, current, current &- 1) != 0 { break }
    }
    return noErr
}

private func zeroTimeStamp(_ device: AudioObjectID,
                           _ outSampleTime: UnsafeMutablePointer<Float64>?,
                           _ outHostTime: UnsafeMutablePointer<UInt64>?,
                           _ outSeed: UnsafeMutablePointer<UInt64>?) -> OSStatus {
    guard device == Obj.device else { return kAudioHardwareBadObjectError }
    var ticksPerFrame = Float64(bitPattern: sv_atomic_load_u64(gHostTicksBits))
    if ticksPerFrame == 0 {
        recomputeHostTicks()
        ticksPerFrame = Float64(bitPattern: sv_atomic_load_u64(gHostTicksBits))
    }
    let hostTicksPerRingBuffer = ticksPerFrame * Float64(kZeroTimeStampPeriod)
    let currentHostTime = mach_absolute_time()
    let anchor = sv_atomic_load_u64(gAnchorHostTime)
    var stamps = sv_atomic_load_u64(gNumberTimeStamps)
    while true {
        let nextHostTime = anchor &+ UInt64(Float64(stamps &+ 1) * hostTicksPerRingBuffer)
        if currentHostTime < nextHostTime { break }
        if sv_atomic_cas_u64(gNumberTimeStamps, stamps, stamps &+ 1) != 0 {
            stamps &+= 1
        } else {
            stamps = sv_atomic_load_u64(gNumberTimeStamps)
        }
    }
    outSampleTime?.pointee = Float64(stamps &* UInt64(kZeroTimeStampPeriod))
    outHostTime?.pointee = anchor &+ UInt64(Float64(stamps) * hostTicksPerRingBuffer)
    outSeed?.pointee = sv_atomic_load_u64(gClockSeed)
    return noErr
}

private func doIO(opID: UInt32, frames: UInt32, buffer: UnsafeMutableRawPointer?) -> OSStatus {
    guard opID == kIOOpReadInput, let buffer else { return noErr }
    let channels = Int(sv_atomic_load_u32(gChannelCount))
    let rate = sv_atomic_load_u32(gSampleRateHz)
    let dst = buffer.assumingMemoryBound(to: Float32.self)
    let frameCount = Int(frames)

    guard let region = gRegion else {
        memset(buffer, 0, frameCount * channels * MemoryLayout<Float32>.size)
        return noErr
    }
    let header = region.assumingMemoryBound(to: SVShmHeader.self)
    if header.pointee.magic != SV_SHM_MAGIC || header.pointee.version != SV_SHM_VERSION {
        memset(buffer, 0, frameCount * channels * MemoryLayout<Float32>.size)
        return noErr
    }
    let beat = sv_atomic_load_u64(&header.pointee.heartbeatHostTime)
    if beat == 0 || HostTime.ticksToNanoseconds(HostTime.now() &- beat) >= SV_HEARTBEAT_STALE_NS {
        memset(buffer, 0, frameCount * channels * MemoryLayout<Float32>.size)
        return noErr
    }
    let publishedRate = sv_atomic_load_u32(&header.pointee.sampleRateHz)
    if publishedRate != 0 && publishedRate != rate {
        memset(buffer, 0, frameCount * channels * MemoryLayout<Float32>.size)
        return noErr
    }
    guard let ring = gRing else {
        memset(buffer, 0, frameCount * channels * MemoryLayout<Float32>.size)
        return noErr
    }
    ring.readInterleaved(into: dst, frames: frameCount, channels: channels)
    return noErr
}
