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
/// `inout_writer_session` holds the exclusive writer's session send right
/// (MACH_PORT_NULL if none). A second live writer is rejected.
int sv_mach_server_handle_one(unsigned int service_port,
                              unsigned int memory_entry,
                              uint64_t byte_count,
                              unsigned int *inout_writer_session);

/// App: look up the HAL Mach service, receive the memory entry, map it.
/// `out_session_recv` is a receive right the client must hold until disconnect.
int sv_mach_client_map(const char *name,
                       void **out_ptr,
                       uint64_t *out_size,
                       unsigned int *out_memory_entry,
                       unsigned int *out_session_recv);

/// Same wire protocol as `sv_mach_client_map`, targeting an existing send right
/// (borrowed; caller retains ownership). Used by `sv_mach_client_map` and unit tests.
int sv_mach_client_map_port(unsigned int service_port,
                            void **out_ptr,
                            uint64_t *out_size,
                            unsigned int *out_memory_entry,
                            unsigned int *out_session_recv);

/// Exclusive-writer lease. Returns KERN_SUCCESS and takes `client_send`,
/// SV_KERN_WRITER_BUSY if a live writer already holds the slot, or a kern error.
#define SV_KERN_WRITER_BUSY ((int)0x53564259)

int sv_writer_lease_try_acquire(unsigned int *lease_port, unsigned int client_send);
int sv_port_is_live_send(unsigned int port);

/// Create a receive port with a send right, plus a COPY_SEND for the lease.
int sv_session_port_pair(unsigned int *out_recv, unsigned int *out_send_copy);
void sv_session_port_destroy(unsigned int recv);

/// Team-ID gate used by the Mach server. 1 = allow, 0 = deny.
/// `self_info_ok` is 0 if SecCodeCopySigningInformation(self) failed.
/// Unsigned/ad-hoc local-dev is the only path that may omit a Team ID.
int sv_team_id_policy(int self_info_ok, int self_adhoc, const char *self_team, const char *guest_team);

/// Reads the code-signing ad-hoc flag and Team ID of `path` (or, when `path` is
/// NULL, of the Mach-O image containing this function via `dladdr`, so a HAL
/// plug-in inspects its own `.driver` bundle rather than Apple's host helper).
/// Returns 1 on success, 0 on failure (fail closed).
int sv_image_signing_info(const char *path, int *out_adhoc, char *out_team, size_t out_team_len);

#ifdef __cplusplus
}
#endif
