import Darwin
import SonarVoiceShmC

/// POSIX shared-memory region used as the app↔driver IPC.
///
/// Why POSIX shm (not a file, not a Mach message on the IO path):
/// - HAL plug-ins run inside sandboxed `coreaudiod`. They must not open files,
///   talk to the client HAL, or present UI.
/// - `shm_open` / `mmap` is POSIX IPC, not file I/O, and is the mechanism
///   user-space virtual devices use to share a ring with an app.
/// - Mach services listed in `AudioServerPlugIn_MachServices` are allowed, but
///   they still need a mapped memory object to move audio without blocking.
///   Mapping one POSIX region is the whole protocol: magic/version, control
///   fields, and the SPSC ring. No Mach round-trip on the IO path.
///
/// The driver creates the region (mode 0666) at `Initialize` so the mapping
/// exists even when the app is not running (IO then reads as silence). The app
/// opens the same name; if it races ahead of the driver it may also create it.
public enum SharedMemoryMapError: Error {
    case shmOpenFailed(Int32)
    case truncateFailed(Int32)
    case mmapFailed(Int32)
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

    /// - Parameter create: create the object if missing (driver and app both pass true).
    /// - Parameter unlinkOnDeinit: tests only. Production never unlinks — the
    ///   name is a well-known rendezvous, and unlinking from the app would race
    ///   the driver.
    public init(name: String = VirtualMicContract.shmName,
                create: Bool = true,
                unlinkOnDeinit: Bool = false) throws {
        self.name = name
        self.ownsUnlink = unlinkOnDeinit
        byteCount = Int(sv_shm_byte_size())

        var flags: Int32 = O_RDWR
        if create { flags |= O_CREAT }
        let opened = name.withCString { sv_shm_open($0, flags, 0o666) }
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

        if create {
            let magic = header.pointee.magic
            if magic != SV_SHM_MAGIC {
                SPSCFloatRing.initializeHeader(header)
            }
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
