#include "VirtualMicMach.h"

#pragma clang diagnostic ignored "-Wdeprecated-declarations"

#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <servers/bootstrap.h>
#include <stdbool.h>
#include <string.h>

#include <Security/Security.h>

#define SV_MACH_CLIENT_TIMEOUT_MS 2000

typedef struct {
    mach_msg_header_t header;
    mach_msg_audit_trailer_t trailer;
} sv_mach_request_t;

typedef struct {
    mach_msg_header_t header;
    mach_msg_body_t body;
    mach_msg_port_descriptor_t memory_object;
    uint64_t byte_count;
} sv_mach_reply_t;

typedef struct {
    mach_msg_header_t header;
    int32_t status;
} sv_mach_error_reply_t;

static bool sv_sender_allowed(audit_token_t token) {
    CFDataRef auditData = CFDataCreate(kCFAllocatorDefault, (const UInt8 *)&token, (CFIndex)sizeof(token));
    if (auditData == NULL) {
        return false;
    }
    const void *keys[] = { kSecGuestAttributeAudit };
    const void *values[] = { auditData };
    CFDictionaryRef attrs = CFDictionaryCreate(
        kCFAllocatorDefault, keys, values, 1,
        &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFRelease(auditData);
    if (attrs == NULL) {
        return false;
    }

    SecCodeRef guest = NULL;
    OSStatus gst = SecCodeCopyGuestWithAttributes(NULL, attrs, kSecCSDefaultFlags, &guest);
    CFRelease(attrs);
    if (gst != errSecSuccess || guest == NULL) {
        return false;
    }

    SecCodeRef self = NULL;
    OSStatus sst = SecCodeCopySelf(kSecCSDefaultFlags, &self);
    if (sst != errSecSuccess || self == NULL) {
        CFRelease(guest);
        return false;
    }

    CFDictionaryRef selfInfo = NULL;
    CFDictionaryRef guestInfo = NULL;
    SecCodeCopySigningInformation(self, kSecCSSigningInformation, &selfInfo);
    SecCodeCopySigningInformation(guest, kSecCSSigningInformation, &guestInfo);
    CFRelease(self);
    CFRelease(guest);

    CFStringRef selfTeam = NULL;
    CFStringRef guestTeam = NULL;
    if (selfInfo != NULL) {
        selfTeam = (CFStringRef)CFDictionaryGetValue(selfInfo, kSecCodeInfoTeamIdentifier);
    }
    if (guestInfo != NULL) {
        guestTeam = (CFStringRef)CFDictionaryGetValue(guestInfo, kSecCodeInfoTeamIdentifier);
    }

    bool ok = false;
    if (selfTeam != NULL && guestTeam != NULL) {
        ok = CFEqual(selfTeam, guestTeam);
    } else if (selfTeam == NULL) {
        // Driver is unsigned / ad-hoc (CI, `codesign -`). Team ID matching
        // cannot work; the Mach lookup is still not a world-writable POSIX
        // object. Developer ID builds require a matching Team ID.
        ok = true;
    }

    if (selfInfo != NULL) {
        CFRelease(selfInfo);
    }
    if (guestInfo != NULL) {
        CFRelease(guestInfo);
    }
    return ok;
}

int sv_ring_region_allocate(void **out_ptr, uint64_t *out_size, unsigned int *out_memory_entry) {
    if (out_ptr == NULL || out_size == NULL || out_memory_entry == NULL) {
        return KERN_INVALID_ARGUMENT;
    }
    const mach_vm_size_t size = (mach_vm_size_t)sv_shm_byte_size();
    mach_vm_address_t addr = 0;
    kern_return_t kr = mach_vm_allocate(mach_task_self(), &addr, size, VM_FLAGS_ANYWHERE);
    if (kr != KERN_SUCCESS) {
        return kr;
    }
    memset((void *)(uintptr_t)addr, 0, (size_t)size);

    memory_object_size_t mo_size = size;
    mach_port_t entry = MACH_PORT_NULL;
    kr = mach_make_memory_entry_64(
        mach_task_self(),
        &mo_size,
        addr,
        VM_PROT_READ | VM_PROT_WRITE,
        &entry,
        MACH_PORT_NULL);
    if (kr != KERN_SUCCESS) {
        mach_vm_deallocate(mach_task_self(), addr, size);
        return kr;
    }

    *out_ptr = (void *)(uintptr_t)addr;
    *out_size = (uint64_t)size;
    *out_memory_entry = entry;
    return KERN_SUCCESS;
}

int sv_memory_entry_map(unsigned int memory_entry, uint64_t size, void **out_ptr) {
    if (out_ptr == NULL || memory_entry == MACH_PORT_NULL || size == 0) {
        return KERN_INVALID_ARGUMENT;
    }
    mach_vm_address_t mapped = 0;
    kern_return_t kr = mach_vm_map(
        mach_task_self(),
        &mapped,
        (mach_vm_size_t)size,
        0,
        VM_FLAGS_ANYWHERE,
        memory_entry,
        0,
        FALSE,
        VM_PROT_READ | VM_PROT_WRITE,
        VM_PROT_READ | VM_PROT_WRITE,
        VM_INHERIT_NONE);
    if (kr != KERN_SUCCESS) {
        return kr;
    }
    *out_ptr = (void *)(uintptr_t)mapped;
    return KERN_SUCCESS;
}

void sv_ring_region_deallocate(void *ptr, uint64_t size) {
    if (ptr == NULL || size == 0) {
        return;
    }
    mach_vm_deallocate(mach_task_self(), (mach_vm_address_t)(uintptr_t)ptr, (mach_vm_size_t)size);
}

void sv_mach_port_release(unsigned int port) {
    if (port != MACH_PORT_NULL) {
        mach_port_deallocate(mach_task_self(), port);
    }
}

int sv_mach_server_check_in(const char *name, unsigned int *out_port) {
    if (name == NULL || out_port == NULL) {
        return BOOTSTRAP_INVALID_ARGUMENT;
    }
    mach_port_t port = MACH_PORT_NULL;
    kern_return_t kr = bootstrap_check_in(bootstrap_port, name, &port);
    if (kr != KERN_SUCCESS) {
        return kr;
    }
    *out_port = port;
    return KERN_SUCCESS;
}

static void sv_send_error(mach_port_t reply_port, mach_msg_bits_t remote_bits, int32_t status) {
    sv_mach_error_reply_t reply;
    memset(&reply, 0, sizeof(reply));
    reply.header.msgh_bits = MACH_MSGH_BITS(MACH_MSGH_BITS_REMOTE(remote_bits), 0);
    reply.header.msgh_size = (mach_msg_size_t)sizeof(reply);
    reply.header.msgh_remote_port = reply_port;
    reply.header.msgh_local_port = MACH_PORT_NULL;
    reply.header.msgh_id = -1;
    reply.status = status;
    mach_msg(&reply.header, MACH_SEND_MSG | MACH_SEND_TIMEOUT, reply.header.msgh_size, 0,
             MACH_PORT_NULL, 100, MACH_PORT_NULL);
}

int sv_mach_server_handle_one(unsigned int service_port, unsigned int memory_entry, uint64_t byte_count) {
    sv_mach_request_t request;
    memset(&request, 0, sizeof(request));
    kern_return_t kr = mach_msg(
        &request.header,
        MACH_RCV_MSG | MACH_RCV_TRAILER_TYPE(MACH_MSG_TRAILER_FORMAT_0) |
            MACH_RCV_TRAILER_ELEMENTS(MACH_RCV_TRAILER_AUDIT),
        0,
        (mach_msg_size_t)sizeof(request),
        service_port,
        MACH_MSG_TIMEOUT_NONE,
        MACH_PORT_NULL);
    if (kr != KERN_SUCCESS) {
        return kr;
    }

    mach_port_t reply_port = request.header.msgh_remote_port;
    if (request.header.msgh_id != SV_MACH_GET_RING) {
        sv_send_error(reply_port, request.header.msgh_bits, KERN_INVALID_ARGUMENT);
        return KERN_INVALID_ARGUMENT;
    }
    if (!sv_sender_allowed(request.trailer.msgh_audit)) {
        sv_send_error(reply_port, request.header.msgh_bits, KERN_NO_ACCESS);
        return KERN_NO_ACCESS;
    }

    sv_mach_reply_t reply;
    memset(&reply, 0, sizeof(reply));
    reply.header.msgh_bits = MACH_MSGH_BITS(MACH_MSGH_BITS_REMOTE(request.header.msgh_bits), 0) | MACH_MSGH_BITS_COMPLEX;
    reply.header.msgh_size = (mach_msg_size_t)sizeof(reply);
    reply.header.msgh_remote_port = reply_port;
    reply.header.msgh_local_port = MACH_PORT_NULL;
    reply.header.msgh_id = SV_MACH_GET_RING_REPLY;
    reply.body.msgh_descriptor_count = 1;
    reply.memory_object.name = memory_entry;
    reply.memory_object.disposition = MACH_MSG_TYPE_COPY_SEND;
    reply.memory_object.type = MACH_MSG_PORT_DESCRIPTOR;
    reply.byte_count = byte_count;
    return mach_msg(&reply.header, MACH_SEND_MSG | MACH_SEND_TIMEOUT, reply.header.msgh_size, 0,
                    MACH_PORT_NULL, 100, MACH_PORT_NULL);
}

int sv_mach_client_map(const char *name, void **out_ptr, uint64_t *out_size, unsigned int *out_memory_entry) {
    if (name == NULL || out_ptr == NULL || out_size == NULL || out_memory_entry == NULL) {
        return KERN_INVALID_ARGUMENT;
    }

    mach_port_t service = MACH_PORT_NULL;
    kern_return_t kr = bootstrap_look_up(bootstrap_port, name, &service);
    if (kr != KERN_SUCCESS) {
        return kr;
    }

    mach_port_t reply_port = MACH_PORT_NULL;
    kr = mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &reply_port);
    if (kr != KERN_SUCCESS) {
        mach_port_deallocate(mach_task_self(), service);
        return kr;
    }

    mach_msg_header_t request;
    memset(&request, 0, sizeof(request));
    request.msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, MACH_MSG_TYPE_MAKE_SEND_ONCE);
    request.msgh_size = (mach_msg_size_t)sizeof(request);
    request.msgh_remote_port = service;
    request.msgh_local_port = reply_port;
    request.msgh_id = SV_MACH_GET_RING;
    kr = mach_msg(&request, MACH_SEND_MSG, request.msgh_size, 0, MACH_PORT_NULL,
                  MACH_MSG_TIMEOUT_NONE, MACH_PORT_NULL);
    if (kr != KERN_SUCCESS) {
        mach_port_destroy(mach_task_self(), reply_port);
        mach_port_deallocate(mach_task_self(), service);
        return kr;
    }

    sv_mach_reply_t reply;
    memset(&reply, 0, sizeof(reply));
    kr = mach_msg(
        &reply.header,
        MACH_RCV_MSG | MACH_RCV_TIMEOUT,
        0,
        (mach_msg_size_t)sizeof(reply),
        reply_port,
        SV_MACH_CLIENT_TIMEOUT_MS,
        MACH_PORT_NULL);
    mach_port_destroy(mach_task_self(), reply_port);
    mach_port_deallocate(mach_task_self(), service);
    if (kr != KERN_SUCCESS) {
        return kr;
    }
    if (reply.header.msgh_id != SV_MACH_GET_RING_REPLY || (reply.header.msgh_bits & MACH_MSGH_BITS_COMPLEX) == 0) {
        return KERN_FAILURE;
    }

    unsigned int entry = reply.memory_object.name;
    uint64_t size = reply.byte_count;
    if (entry == MACH_PORT_NULL || size == 0) {
        return KERN_FAILURE;
    }

    void *mapped = NULL;
    kr = sv_memory_entry_map(entry, size, &mapped);
    if (kr != KERN_SUCCESS) {
        mach_port_deallocate(mach_task_self(), entry);
        return kr;
    }
    *out_ptr = mapped;
    *out_size = size;
    *out_memory_entry = entry;
    return KERN_SUCCESS;
}
