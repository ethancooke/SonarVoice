#include "VirtualMicShm.h"

#include <stdatomic.h>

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
