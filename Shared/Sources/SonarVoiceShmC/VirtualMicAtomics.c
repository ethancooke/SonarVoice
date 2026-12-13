#include "VirtualMicShm.h"

#include <fcntl.h>
#include <sched.h>
#include <stdatomic.h>
#include <sys/mman.h>
#include <sys/stat.h>

uint32_t sv_atomic_load_u32(const uint32_t *p) {
    return atomic_load_explicit((_Atomic uint32_t *)p, memory_order_acquire);
}

void sv_atomic_store_u32(uint32_t *p, uint32_t v) {
    atomic_store_explicit((_Atomic uint32_t *)p, v, memory_order_release);
}

uint64_t sv_atomic_load_u64(const uint64_t *p) {
    return atomic_load_explicit((_Atomic uint64_t *)p, memory_order_acquire);
}

void sv_atomic_store_u64(uint64_t *p, uint64_t v) {
    atomic_store_explicit((_Atomic uint64_t *)p, v, memory_order_release);
}

uint64_t sv_atomic_fetch_add_u64(uint64_t *p, uint64_t delta) {
    return atomic_fetch_add_explicit((_Atomic uint64_t *)p, delta, memory_order_relaxed);
}

int sv_atomic_cas_u32(uint32_t *p, uint32_t expected, uint32_t desired) {
    uint32_t e = expected;
    return atomic_compare_exchange_strong_explicit(
        (_Atomic uint32_t *)p, &e, desired, memory_order_acq_rel, memory_order_acquire);
}

int sv_atomic_cas_u64(uint64_t *p, uint64_t expected, uint64_t desired) {
    uint64_t e = expected;
    return atomic_compare_exchange_strong_explicit(
        (_Atomic uint64_t *)p, &e, desired, memory_order_acq_rel, memory_order_acquire);
}

int sv_header_initialize_once(SVShmHeader *header, uint32_t sample_rate_hz, uint32_t channel_mode) {
    if (header == NULL) {
        return -1;
    }
    uint32_t expected = 0;
    if (atomic_compare_exchange_strong_explicit(
            (_Atomic uint32_t *)&header->magic, &expected, SV_SHM_MAGIC_BUSY,
            memory_order_acq_rel, memory_order_acquire)) {
        header->version = SV_SHM_VERSION;
        header->ringCapacityFrames = SV_RING_CAPACITY_FRAMES;
        header->reserved0 = 0;
        atomic_store_explicit((_Atomic uint32_t *)&header->channelMode, channel_mode, memory_order_relaxed);
        atomic_store_explicit((_Atomic uint32_t *)&header->sampleRateHz, sample_rate_hz, memory_order_relaxed);
        atomic_store_explicit((_Atomic uint64_t *)&header->heartbeatHostTime, 0, memory_order_relaxed);
        atomic_store_explicit((_Atomic uint64_t *)&header->writerSequence, 0, memory_order_relaxed);
        atomic_store_explicit((_Atomic uint64_t *)&header->writeIndex, 0, memory_order_relaxed);
        atomic_store_explicit((_Atomic uint64_t *)&header->readIndex, 0, memory_order_relaxed);
        atomic_store_explicit((_Atomic uint64_t *)&header->overrunCount, 0, memory_order_relaxed);
        atomic_store_explicit((_Atomic uint64_t *)&header->underrunCount, 0, memory_order_relaxed);
        atomic_store_explicit((_Atomic uint32_t *)&header->magic, SV_SHM_MAGIC, memory_order_release);
        return 1;
    }
    if (expected == SV_SHM_MAGIC) {
        return 0;
    }
    for (int i = 0; i < 100000; i++) {
        uint32_t magic = atomic_load_explicit((_Atomic uint32_t *)&header->magic, memory_order_acquire);
        if (magic == SV_SHM_MAGIC) {
            return 0;
        }
        if (magic != SV_SHM_MAGIC_BUSY && magic != 0) {
            return -1;
        }
        sched_yield();
    }
    return -1;
}

int sv_shm_open(const char *name, int oflag, unsigned int mode) {
    return shm_open(name, oflag, (mode_t)mode);
}

int sv_shm_unlink(const char *name) {
    return shm_unlink(name);
}
