#include "VirtualMicMach.h"

#pragma clang diagnostic ignored "-Wdeprecated-declarations"

#include <dlfcn.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <servers/bootstrap.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>

#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>

#define SV_MACH_CLIENT_TIMEOUT_MS 2000

typedef struct {
    mach_msg_header_t header;
    mach_msg_body_t body;
    mach_msg_port_descriptor_t session;
} sv_mach_client_request_t;

typedef struct {
    mach_msg_header_t header;
    mach_msg_body_t body;
    mach_msg_port_descriptor_t session;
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

typedef union {
    mach_msg_header_t header;
    struct {
        sv_mach_reply_t msg;
        mach_msg_trailer_t trailer;
    } ok;
    struct {
        sv_mach_error_reply_t msg;
        mach_msg_trailer_t trailer;
    } err;
} sv_mach_client_reply_t;

int sv_team_id_policy(int self_info_ok, int self_adhoc, const char *self_team, const char *guest_team) {
    if (!self_info_ok) {
        return 0;
    }
    if (self_adhoc) {
        return 1;
    }
    if (self_team == NULL || self_team[0] == '\0' || guest_team == NULL || guest_team[0] == '\0') {
        return 0;
    }
    return strcmp(self_team, guest_team) == 0 ? 1 : 0;
}

int sv_port_is_live_send(unsigned int port) {
    if (port == MACH_PORT_NULL) {
        return 0;
    }
    mach_port_type_t type = 0;
    if (mach_port_type(mach_task_self(), port, &type) != KERN_SUCCESS) {
        return 0;
    }
    if ((type & MACH_PORT_TYPE_DEAD_NAME) != 0) {
        return 0;
    }
    return ((type & MACH_PORT_TYPE_SEND) != 0 || (type & MACH_PORT_TYPE_SEND_ONCE) != 0) ? 1 : 0;
}

int sv_writer_lease_try_acquire(unsigned int *lease_port, unsigned int client_send) {
    if (lease_port == NULL || client_send == MACH_PORT_NULL) {
        return KERN_INVALID_ARGUMENT;
    }
    if (sv_port_is_live_send(*lease_port)) {
        return SV_KERN_WRITER_BUSY;
    }
    if (*lease_port != MACH_PORT_NULL) {
        mach_port_deallocate(mach_task_self(), *lease_port);
        *lease_port = MACH_PORT_NULL;
    }
    *lease_port = client_send;
    return KERN_SUCCESS;
}

int sv_session_port_pair(unsigned int *out_recv, unsigned int *out_send_copy) {
    if (out_recv == NULL || out_send_copy == NULL) {
        return KERN_INVALID_ARGUMENT;
    }
    mach_port_t recv = MACH_PORT_NULL;
    kern_return_t kr = mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &recv);
    if (kr != KERN_SUCCESS) {
        return kr;
    }
    kr = mach_port_insert_right(mach_task_self(), recv, recv, MACH_MSG_TYPE_MAKE_SEND);
    if (kr != KERN_SUCCESS) {
        mach_port_destroy(mach_task_self(), recv);
        return kr;
    }
    mach_port_t send = MACH_PORT_NULL;
    mach_msg_type_name_t acquired = 0;
    kr = mach_port_extract_right(mach_task_self(), recv, MACH_MSG_TYPE_COPY_SEND, &send, &acquired);
    if (kr != KERN_SUCCESS) {
        mach_port_destroy(mach_task_self(), recv);
        return kr;
    }
    *out_recv = recv;
    *out_send_copy = send;
    return KERN_SUCCESS;
}

void sv_session_port_destroy(unsigned int recv) {
    if (recv != MACH_PORT_NULL) {
        mach_port_destroy(mach_task_self(), recv);
    }
}

static void sv_cfstring_copy(CFStringRef string, char *buf, size_t buf_len) {
    if (buf == NULL || buf_len == 0) {
        return;
    }
    buf[0] = '\0';
    if (string == NULL) {
        return;
    }
    if (!CFStringGetCString(string, buf, (CFIndex)buf_len, kCFStringEncodingUTF8)) {
        buf[0] = '\0';
    }
}

static bool sv_is_valid_team_id(const char *team) {
    if (team == NULL || team[0] == '\0') {
        return false;
    }
    size_t len = 0;
    for (; team[len] != '\0'; len++) {
        unsigned char c = (unsigned char)team[len];
        bool ok = (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9');
        if (!ok || len >= 32) {
            return false;
        }
    }
    return len > 0;
}

static bool sv_verify_guest_apple_team(SecCodeRef guest, const char *team) {
    if (guest == NULL || !sv_is_valid_team_id(team)) {
        return false;
    }
    char reqBuf[128] = {0};
    int written = snprintf(
        reqBuf, sizeof(reqBuf),
        "anchor apple generic and certificate leaf[subject.OU] = \"%s\"", team);
    if (written <= 0 || (size_t)written >= sizeof(reqBuf)) {
        return false;
    }
    CFStringRef reqStr = CFStringCreateWithCString(kCFAllocatorDefault, reqBuf, kCFStringEncodingUTF8);
    if (reqStr == NULL) {
        return false;
    }
    SecRequirementRef req = NULL;
    OSStatus rst = SecRequirementCreateWithString(reqStr, kSecCSDefaultFlags, &req);
    CFRelease(reqStr);
    if (rst != errSecSuccess || req == NULL) {
        return false;
    }
    OSStatus vst = SecCodeCheckValidity(guest, kSecCSDefaultFlags, req);
    CFRelease(req);
    return vst == errSecSuccess;
}

int sv_image_signing_info(const char *path, int *out_adhoc, char *out_team, size_t out_team_len) {
    if (out_adhoc != NULL) {
        *out_adhoc = 0;
    }
    if (out_team != NULL && out_team_len > 0) {
        out_team[0] = '\0';
    }

    const char *image_path = path;
    Dl_info dli;
    if (image_path == NULL) {
        memset(&dli, 0, sizeof(dli));
        if (dladdr((const void *)&sv_image_signing_info, &dli) == 0 ||
            dli.dli_fname == NULL || dli.dli_fname[0] == '\0') {
            return 0;
        }
        image_path = dli.dli_fname;
    }

    CFURLRef url = CFURLCreateFromFileSystemRepresentation(
        kCFAllocatorDefault, (const UInt8 *)image_path, (CFIndex)strlen(image_path), false);
    if (url == NULL) {
        return 0;
    }

    SecStaticCodeRef staticCode = NULL;
    OSStatus cst = SecStaticCodeCreateWithPath(url, kSecCSDefaultFlags, &staticCode);
    CFRelease(url);
    if (cst != errSecSuccess || staticCode == NULL) {
        return 0;
    }

    CFDictionaryRef info = NULL;
    OSStatus ist = SecCodeCopySigningInformation(staticCode, kSecCSSigningInformation, &info);
    if (ist != errSecSuccess || info == NULL) {
        CFRelease(staticCode);
        return 0;
    }

    int64_t flags = 0;
    CFTypeRef flagsVal = CFDictionaryGetValue(info, kSecCodeInfoFlags);
    if (flagsVal != NULL && CFGetTypeID(flagsVal) == CFNumberGetTypeID()) {
        CFNumberGetValue((CFNumberRef)flagsVal, kCFNumberSInt64Type, &flags);
    }
    const int adhoc = (((uint64_t)flags & (uint64_t)kSecCodeSignatureAdhoc) != 0) ? 1 : 0;

    // For non-adhoc (Developer ID) builds, verify the static code signature
    // before trusting its Team ID metadata.
    if (!adhoc && SecStaticCodeCheckValidity(staticCode, kSecCSDefaultFlags, NULL) != errSecSuccess) {
        CFRelease(info);
        CFRelease(staticCode);
        return 0;
    }
    CFRelease(staticCode);

    if (out_adhoc != NULL) {
        *out_adhoc = adhoc;
    }
    if (out_team != NULL && out_team_len > 0) {
        sv_cfstring_copy((CFStringRef)CFDictionaryGetValue(info, kSecCodeInfoTeamIdentifier), out_team, out_team_len);
    }
    CFRelease(info);
    return 1;
}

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

    int adhoc = 0;
    char selfTeam[64] = {0};
    // Inspect the driver bundle's own Mach-O image via dladdr rather than
    // SecCodeCopySelf(): inside Core Audio's out-of-process driver host,
    // SecCodeCopySelf() inspects Apple's helper binary (non-adhoc, no Team ID),
    // which would deny every client.
    if (!sv_image_signing_info(NULL, &adhoc, selfTeam, sizeof(selfTeam))) {
        CFRelease(guest);
        return false;
    }

    if (adhoc) {
        CFRelease(guest);
        return sv_team_id_policy(1, 1, NULL, NULL) != 0;
    }

    // For signed releases, cryptographically verify the guest against the Apple
    // Developer ID anchor and our own Team ID rather than trusting unvalidated
    // CodeDirectory metadata.
    if (!sv_verify_guest_apple_team(guest, selfTeam)) {
        CFRelease(guest);
        return false;
    }

    CFDictionaryRef guestInfo = NULL;
    SecCodeCopySigningInformation(guest, kSecCSSigningInformation, &guestInfo);
    CFRelease(guest);

    char guestTeam[64] = {0};
    if (guestInfo != NULL) {
        sv_cfstring_copy((CFStringRef)CFDictionaryGetValue(guestInfo, kSecCodeInfoTeamIdentifier), guestTeam, sizeof(guestTeam));
        CFRelease(guestInfo);
    }

    const char *selfPtr = (selfTeam[0] == '\0') ? NULL : selfTeam;
    const char *guestPtr = (guestTeam[0] == '\0') ? NULL : guestTeam;
    return sv_team_id_policy(1, 0, selfPtr, guestPtr) != 0;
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
        return KERN_INVALID_ARGUMENT;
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
    kern_return_t kr = mach_msg(&reply.header, MACH_SEND_MSG | MACH_SEND_TIMEOUT, reply.header.msgh_size, 0,
                                MACH_PORT_NULL, 100, MACH_PORT_NULL);
    if (kr != KERN_SUCCESS) {
        mach_msg_destroy(&reply.header);
    }
}

int sv_mach_server_handle_one(unsigned int service_port,
                              unsigned int memory_entry,
                              uint64_t byte_count,
                              unsigned int *inout_writer_session) {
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
    mach_port_t session = MACH_PORT_NULL;
    if ((request.header.msgh_bits & MACH_MSGH_BITS_COMPLEX) != 0 &&
        request.body.msgh_descriptor_count >= 1 &&
        request.session.type == MACH_MSG_PORT_DESCRIPTOR &&
        request.session.disposition == MACH_MSG_TYPE_PORT_SEND) {
        session = request.session.name;
    }
    if (request.header.msgh_id != SV_MACH_GET_RING) {
        if (session != MACH_PORT_NULL) {
            mach_port_deallocate(mach_task_self(), session);
        }
        sv_send_error(reply_port, request.header.msgh_bits, KERN_INVALID_ARGUMENT);
        return KERN_INVALID_ARGUMENT;
    }
    if (!sv_sender_allowed(request.trailer.msgh_audit)) {
        if (session != MACH_PORT_NULL) {
            mach_port_deallocate(mach_task_self(), session);
        }
        sv_send_error(reply_port, request.header.msgh_bits, KERN_NO_ACCESS);
        return KERN_NO_ACCESS;
    }
    if (inout_writer_session == NULL || session == MACH_PORT_NULL) {
        if (session != MACH_PORT_NULL) {
            mach_port_deallocate(mach_task_self(), session);
        }
        sv_send_error(reply_port, request.header.msgh_bits, KERN_INVALID_ARGUMENT);
        return KERN_INVALID_ARGUMENT;
    }
    int lease = sv_writer_lease_try_acquire(inout_writer_session, session);
    if (lease != KERN_SUCCESS) {
        mach_port_deallocate(mach_task_self(), session);
        sv_send_error(reply_port, request.header.msgh_bits, lease);
        return lease;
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
    kern_return_t send_kr = mach_msg(&reply.header, MACH_SEND_MSG | MACH_SEND_TIMEOUT, reply.header.msgh_size, 0,
                                     MACH_PORT_NULL, 100, MACH_PORT_NULL);
    if (send_kr != KERN_SUCCESS) {
        mach_msg_destroy(&reply.header);
    }
    return send_kr;
}

int sv_mach_client_map_port(unsigned int service_port,
                            void **out_ptr,
                            uint64_t *out_size,
                            unsigned int *out_memory_entry,
                            unsigned int *out_session_recv) {
    if (service_port == MACH_PORT_NULL || out_ptr == NULL || out_size == NULL ||
        out_memory_entry == NULL || out_session_recv == NULL) {
        return KERN_INVALID_ARGUMENT;
    }

    mach_port_t session_recv = MACH_PORT_NULL;
    mach_port_t session_send = MACH_PORT_NULL;
    kern_return_t kr = sv_session_port_pair(&session_recv, &session_send);
    if (kr != KERN_SUCCESS) {
        return kr;
    }

    mach_port_t reply_port = MACH_PORT_NULL;
    kr = mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &reply_port);
    if (kr != KERN_SUCCESS) {
        sv_session_port_destroy(session_recv);
        mach_port_deallocate(mach_task_self(), session_send);
        return kr;
    }

    sv_mach_client_request_t request;
    memset(&request, 0, sizeof(request));
    request.header.msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, MACH_MSG_TYPE_MAKE_SEND_ONCE) |
                               MACH_MSGH_BITS_COMPLEX;
    request.header.msgh_size = (mach_msg_size_t)sizeof(request);
    request.header.msgh_remote_port = service_port;
    request.header.msgh_local_port = reply_port;
    request.header.msgh_id = SV_MACH_GET_RING;
    request.body.msgh_descriptor_count = 1;
    request.session.name = session_send;
    request.session.disposition = MACH_MSG_TYPE_MOVE_SEND;
    request.session.type = MACH_MSG_PORT_DESCRIPTOR;
    kr = mach_msg(&request.header, MACH_SEND_MSG, request.header.msgh_size, 0, MACH_PORT_NULL,
                  MACH_MSG_TIMEOUT_NONE, MACH_PORT_NULL);
    if (kr != KERN_SUCCESS) {
        mach_port_destroy(mach_task_self(), reply_port);
        sv_session_port_destroy(session_recv);
        mach_port_deallocate(mach_task_self(), session_send);
        return kr;
    }

    sv_mach_client_reply_t reply;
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
    if (kr != KERN_SUCCESS) {
        sv_session_port_destroy(session_recv);
        return kr;
    }
    if (reply.header.msgh_id != SV_MACH_GET_RING_REPLY || (reply.header.msgh_bits & MACH_MSGH_BITS_COMPLEX) == 0) {
        int32_t status = KERN_FAILURE;
        if (reply.header.msgh_id == -1 && reply.header.msgh_size >= sizeof(sv_mach_error_reply_t)) {
            status = reply.err.msg.status != 0 ? reply.err.msg.status : KERN_FAILURE;
        }
        reply.header.msgh_local_port = MACH_PORT_NULL;
        mach_msg_destroy(&reply.header);
        sv_session_port_destroy(session_recv);
        return status;
    }
    if (reply.header.msgh_size < sizeof(sv_mach_reply_t) ||
        reply.ok.msg.body.msgh_descriptor_count != 1 ||
        reply.ok.msg.memory_object.type != MACH_MSG_PORT_DESCRIPTOR) {
        reply.header.msgh_local_port = MACH_PORT_NULL;
        mach_msg_destroy(&reply.header);
        sv_session_port_destroy(session_recv);
        return KERN_FAILURE;
    }

    unsigned int entry = reply.ok.msg.memory_object.name;
    uint64_t size = reply.ok.msg.byte_count;
    if (entry == MACH_PORT_NULL || size == 0) {
        if (entry != MACH_PORT_NULL) {
            mach_port_deallocate(mach_task_self(), entry);
        }
        sv_session_port_destroy(session_recv);
        return KERN_FAILURE;
    }

    void *mapped = NULL;
    kr = sv_memory_entry_map(entry, size, &mapped);
    if (kr != KERN_SUCCESS) {
        mach_port_deallocate(mach_task_self(), entry);
        sv_session_port_destroy(session_recv);
        return kr;
    }
    *out_ptr = mapped;
    *out_size = size;
    *out_memory_entry = entry;
    *out_session_recv = session_recv;
    return KERN_SUCCESS;
}

int sv_mach_client_map(const char *name,
                       void **out_ptr,
                       uint64_t *out_size,
                       unsigned int *out_memory_entry,
                       unsigned int *out_session_recv) {
    if (name == NULL || out_ptr == NULL || out_size == NULL || out_memory_entry == NULL ||
        out_session_recv == NULL) {
        return KERN_INVALID_ARGUMENT;
    }

    mach_port_t service = MACH_PORT_NULL;
    kern_return_t kr = bootstrap_look_up(bootstrap_port, name, &service);
    if (kr != KERN_SUCCESS) {
        return kr;
    }
    int status = sv_mach_client_map_port(service, out_ptr, out_size, out_memory_entry, out_session_recv);
    mach_port_deallocate(mach_task_self(), service);
    return status;
}
