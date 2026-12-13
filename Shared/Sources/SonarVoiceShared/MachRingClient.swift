import Darwin
import SonarVoiceShmC

public enum MachRingClientError: Error, Equatable {
    case lookupOrMapFailed(Int32)
    case writerBusy
    case headerInvalid
}

/// App-side mapping of the anonymous ring vended by the HAL plug-in.
///
/// Looks up `AudioServerPlugIn_MachServices` name `VirtualMicContract.machServiceName`,
/// receives a memory-entry send right, and `mach_vm_map`s it. No POSIX shm.
public final class MachRingClient: @unchecked Sendable {
    public let pointer: UnsafeMutableRawPointer
    public let byteCount: Int
    private let memoryEntry: UInt32
    private let sessionRecv: UInt32

    public var header: UnsafeMutablePointer<SVShmHeader> {
        pointer.assumingMemoryBound(to: SVShmHeader.self)
    }

    public var ring: SPSCFloatRing { SPSCFloatRing(region: pointer) }

    public init(pointer: UnsafeMutableRawPointer, byteCount: Int, memoryEntry: UInt32, sessionRecv: UInt32 = 0) {
        self.pointer = pointer
        self.byteCount = byteCount
        self.memoryEntry = memoryEntry
        self.sessionRecv = sessionRecv
    }

    public static func connect(serviceName: String = VirtualMicContract.machServiceName) throws -> MachRingClient {
        var ptr: UnsafeMutableRawPointer?
        var size: UInt64 = 0
        var entry: UInt32 = 0
        var session: UInt32 = 0
        let kr = serviceName.withCString { cName in
            sv_mach_client_map(cName, &ptr, &size, &entry, &session)
        }
        if kr == SV_KERN_WRITER_BUSY {
            throw MachRingClientError.writerBusy
        }
        guard kr == KERN_SUCCESS, let ptr, size > 0 else {
            throw MachRingClientError.lookupOrMapFailed(kr)
        }
        let header = ptr.assumingMemoryBound(to: SVShmHeader.self)
        if header.pointee.magic != SV_SHM_MAGIC || header.pointee.version != SV_SHM_VERSION {
            sv_ring_region_deallocate(ptr, size)
            sv_mach_port_release(entry)
            sv_session_port_destroy(session)
            throw MachRingClientError.headerInvalid
        }
        return MachRingClient(pointer: ptr, byteCount: Int(size), memoryEntry: entry, sessionRecv: session)
    }

    deinit {
        sv_ring_region_deallocate(pointer, UInt64(byteCount))
        sv_mach_port_release(memoryEntry)
        sv_session_port_destroy(sessionRecv)
    }
}

/// In-process anonymous ring + memory-entry (driver-shaped, used by tests).
public final class AnonymousRingRegion: @unchecked Sendable {
    public let pointer: UnsafeMutableRawPointer
    public let byteCount: Int
    public let memoryEntry: UInt32

    public var header: UnsafeMutablePointer<SVShmHeader> {
        pointer.assumingMemoryBound(to: SVShmHeader.self)
    }

    public var ring: SPSCFloatRing { SPSCFloatRing(region: pointer) }

    public init() throws {
        var ptr: UnsafeMutableRawPointer?
        var size: UInt64 = 0
        var entry: UInt32 = 0
        let kr = sv_ring_region_allocate(&ptr, &size, &entry)
        guard kr == KERN_SUCCESS, let ptr else {
            throw MachRingClientError.lookupOrMapFailed(kr)
        }
        pointer = ptr
        byteCount = Int(size)
        memoryEntry = entry
        if SPSCFloatRing.initializeHeader(header) < 0 {
            sv_ring_region_deallocate(ptr, size)
            sv_mach_port_release(entry)
            throw MachRingClientError.headerInvalid
        }
    }

    public func mapSecondView() throws -> UnsafeMutableRawPointer {
        var ptr: UnsafeMutableRawPointer?
        let kr = sv_memory_entry_map(memoryEntry, UInt64(byteCount), &ptr)
        guard kr == KERN_SUCCESS, let ptr else {
            throw MachRingClientError.lookupOrMapFailed(kr)
        }
        return ptr
    }

    deinit {
        sv_ring_region_deallocate(pointer, UInt64(byteCount))
        sv_mach_port_release(memoryEntry)
    }
}
