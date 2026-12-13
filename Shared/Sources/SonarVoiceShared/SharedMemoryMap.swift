import Darwin
import SonarVoiceShmC

/// POSIX shared-memory region used by **unit tests** (same uid, mode 0600).
///
/// Production app↔driver IPC is not POSIX shm. `coreaudiod` (`_coreaudiod`) and
/// the app (console user) are different uids, so a 0600 object cannot be shared
/// and a 0666 object is world-readable/writable. The driver instead allocates
/// an anonymous mapping and vends a memory entry over the HAL Mach service
/// `VirtualMicContract.machServiceName`. See `MachRingClient` and Driver/README.md.
public enum SharedMemoryMapError: Error {
    case shmOpenFailed(Int32)
    case truncateFailed(Int32)
    case mmapFailed(Int32)
    case headerInitFailed
}

public final class SharedMemoryMap: @unchecked Sendable {
    public let name: String
    public let byteCount: Int
    public let pointer: UnsafeMutableRawPointer
    private let fd: Int32
    private let ownsUnlink: Bool

    public var header: UnsafeMutablePointer<SVShmHeader> {
        pointer.assumingMemoryBound(to: SVShmHeader.self)
    }

    public var ring: SPSCFloatRing { SPSCFloatRing(region: pointer) }

    /// - Parameter create: create the object if missing. Tests pass true.
    /// - Parameter unlinkOnDeinit: tests only. Production never unlinks.
    public init(name: String = VirtualMicContract.shmName,
                create: Bool = true,
                unlinkOnDeinit: Bool = false) throws {
        self.name = name
        self.ownsUnlink = unlinkOnDeinit
        byteCount = Int(sv_shm_byte_size())

        var flags: Int32 = O_RDWR
        if create { flags |= O_CREAT }
        // 0600: same-uid tests only. Never 0666.
        let opened = name.withCString { sv_shm_open($0, flags, 0o600) }
        guard opened >= 0 else { throw SharedMemoryMapError.shmOpenFailed(errno) }
        fd = opened

        if create {
            if ftruncate(fd, off_t(byteCount)) != 0 {
                let err = errno
                close(fd)
                throw SharedMemoryMapError.truncateFailed(err)
            }
        }

        let mapped = mmap(nil, byteCount, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0)
        if mapped == MAP_FAILED || mapped == nil {
            let err = errno
            close(fd)
            throw SharedMemoryMapError.mmapFailed(err)
        }
        pointer = mapped!

        let initResult = SPSCFloatRing.initializeHeader(header)
        if initResult < 0 {
            munmap(pointer, byteCount)
            close(fd)
            throw SharedMemoryMapError.headerInitFailed
        }
    }

    deinit {
        munmap(pointer, byteCount)
        close(fd)
        if ownsUnlink {
            name.withCString { _ = sv_shm_unlink($0) }
        }
    }
}
