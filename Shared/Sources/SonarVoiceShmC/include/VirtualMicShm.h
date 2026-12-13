#pragma once

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// POSIX shm name used **only by in-process tests**. Production IPC is the
/// HAL Mach service `SV_MACH_SERVICE` (see VirtualMicMach.h).
#define SV_SHM_NAME "/com.sonarvoice.mic"

/// ASCII 'SVMC'
#define SV_SHM_MAGIC 0x53564D43u
/// Transient CAS sentinel while the winner fills the rest of the header.
#define SV_SHM_MAGIC_BUSY 0x53564D01u
#define SV_SHM_VERSION 1u

/// Power-of-two mono frame slots (~341 ms at 48 kHz).
#define SV_RING_CAPACITY_FRAMES 16384u

#define SV_HEADER_SIZE 4096u

/// 0 = stereo-dup (L = R from the mono ring), 1 = true 1-channel stream.
#define SV_CHANNEL_STEREO_DUP 0u
#define SV_CHANNEL_MONO 1u

/// Writer heartbeat older than this is treated as "app not running".
#define SV_HEARTBEAT_STALE_NS 100000000ull /* 100 ms */

typedef struct SVShmHeader {
    uint32_t magic;
    uint32_t version;
    uint32_t channelMode;
    uint32_t sampleRateHz;
    uint32_t ringCapacityFrames;
    uint32_t reserved0;
    uint64_t heartbeatHostTime;
    uint64_t writerSequence;
    uint64_t writeIndex;
    uint64_t readIndex;
    uint64_t overrunCount;
    uint64_t underrunCount;
    uint8_t pad[4096 - 72];
} SVShmHeader;

_Static_assert(sizeof(SVShmHeader) == 4096, "SVShmHeader must fill one page");
_Static_assert(offsetof(SVShmHeader, heartbeatHostTime) == 24, "heartbeat offset");
_Static_assert(offsetof(SVShmHeader, writeIndex) == 40, "writeIndex offset");
_Static_assert(offsetof(SVShmHeader, readIndex) == 48, "readIndex offset");

static inline size_t sv_shm_byte_size(void) {
    return (size_t)SV_HEADER_SIZE + (size_t)SV_RING_CAPACITY_FRAMES * sizeof(float);
}

static inline float *sv_ring_base(void *region) {
    return (float *)((uint8_t *)region + SV_HEADER_SIZE);
}

static inline const float *sv_ring_base_const(const void *region) {
    return (const float *)((const uint8_t *)region + SV_HEADER_SIZE);
}

uint32_t sv_atomic_load_u32(const uint32_t *p);
void sv_atomic_store_u32(uint32_t *p, uint32_t v);
int sv_atomic_cas_u32(uint32_t *p, uint32_t expected, uint32_t desired);
uint64_t sv_atomic_load_u64(const uint64_t *p);
void sv_atomic_store_u64(uint64_t *p, uint64_t v);
uint64_t sv_atomic_fetch_add_u64(uint64_t *p, uint64_t delta);
int sv_atomic_cas_u64(uint64_t *p, uint64_t expected, uint64_t desired);

/// Winner of the CAS on `magic` fills the header and stores `SV_SHM_MAGIC` last
/// (release). Losers wait until magic is `SV_SHM_MAGIC`. Returns 1 if this
/// caller initialized, 0 if already valid, -1 on timeout / foreign magic.
int sv_header_initialize_once(SVShmHeader *header, uint32_t sample_rate_hz, uint32_t channel_mode);

/// Non-variadic wrappers: Swift cannot call Darwin's `shm_open(const char *, int, ...)`.
int sv_shm_open(const char *name, int oflag, unsigned int mode);
int sv_shm_unlink(const char *name);

#ifdef __cplusplus
}
#endif
