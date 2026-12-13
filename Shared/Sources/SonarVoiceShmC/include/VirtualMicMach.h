#pragma once

#include "VirtualMicShm.h"

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// HAL-registered Mach service (`AudioServerPlugIn_MachServices`).
#define SV_MACH_SERVICE "com.sonarvoice.VirtualMic.ipc"

#define SV_MACH_GET_RING 1
#define SV_MACH_GET_RING_REPLY 101

/// Driver: anonymous mapping + a memory-entry send right to vend to the app.
int sv_ring_region_allocate(void **out_ptr, uint64_t *out_size, unsigned int *out_memory_entry);

/// Map an existing memory entry (client, or a second view in tests).
int sv_memory_entry_map(unsigned int memory_entry, uint64_t size, void **out_ptr);

void sv_ring_region_deallocate(void *ptr, uint64_t size);
void sv_mach_port_release(unsigned int port);

int sv_mach_server_check_in(const char *name, unsigned int *out_port);
/// Receive one request and reply with a COPY_SEND of `memory_entry`.
int sv_mach_server_handle_one(unsigned int service_port, unsigned int memory_entry, uint64_t byte_count);

/// App: look up the HAL Mach service, receive the memory entry, map it.
int sv_mach_client_map(const char *name, void **out_ptr, uint64_t *out_size, unsigned int *out_memory_entry);

#ifdef __cplusplus
}
#endif
