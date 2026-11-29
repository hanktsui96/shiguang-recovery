#include "DiskAccessTransport.h"
#include <sys/disk.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <Security/AuthorizationTags.h>
#include <fcntl.h>
#include <string.h>
#include <unistd.h>

OSStatus sg_authorize_disk_read(AuthorizationRef grant, const char *path, const char *prompt) {
    char name[PATH_MAX + sizeof("sys.openfile.readonly.")];
    int n = snprintf(name, sizeof(name), "sys.openfile.readonly.%s", path);
    if (n < 0 || (size_t)n >= sizeof(name)) return errAuthorizationInvalidPointer;
    AuthorizationItem right = { name, 0, NULL, 0 };
    AuthorizationItem label = { kAuthorizationEnvironmentPrompt, strlen(prompt), (void *)prompt, 0 };
    AuthorizationRights rights = { 1, &right };
    AuthorizationEnvironment environment = { 1, &label };
    return AuthorizationCopyRights(grant, &rights, &environment,
        kAuthorizationFlagExtendRights | kAuthorizationFlagInteractionAllowed, NULL);
}

int sg_disk_socket_pair(int sockets[2]) {
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, sockets) < 0) return -1;
    int on = 1;
    for (int i = 0; i < 2; i++) {
        if (fcntl(sockets[i], F_SETFD, FD_CLOEXEC) < 0 ||
            setsockopt(sockets[i], SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof(on)) < 0) {
            int code = errno;
            close(sockets[0]); close(sockets[1]);
            errno = code;
            return -1;
        }
    }
    return 0;
}

int sg_send_disk_packet(int socket, uint8_t byte, int descriptor) {
    struct iovec data = { &byte, 1 };
    struct msghdr message = { .msg_iov = &data, .msg_iovlen = 1 };
    union { struct cmsghdr alignment; char bytes[CMSG_SPACE(sizeof(int))]; } control = {0};
    if (descriptor >= 0) {
        message.msg_control = control.bytes;
        message.msg_controllen = sizeof(control.bytes);
        struct cmsghdr *header = CMSG_FIRSTHDR(&message);
        header->cmsg_level = SOL_SOCKET;
        header->cmsg_type = SCM_RIGHTS;
        header->cmsg_len = CMSG_LEN(sizeof(int));
        memcpy(CMSG_DATA(header), &descriptor, sizeof(int));
    }
    ssize_t result;
    do { result = sendmsg(socket, &message, 0); } while (result < 0 && errno == EINTR);
    return result == 1 ? 0 : -1;
}

// Also receives the standard SCM_RIGHTS message sent by Apple's authopen.
// Accept one descriptor at most, closing any extras even on a truncated message.
int sg_receive_disk_packet(int socket, uint8_t *byte, int *descriptor) {
    *descriptor = -1;
    struct iovec data = { byte, 1 };
    union { struct cmsghdr alignment; char bytes[CMSG_SPACE(8 * sizeof(int))]; } control = {0};
    struct msghdr message = { .msg_iov = &data, .msg_iovlen = 1,
                              .msg_control = control.bytes, .msg_controllen = sizeof(control.bytes) };
    ssize_t result;
    do { result = recvmsg(socket, &message, 0); } while (result < 0 && errno == EINTR);
    if (result < 0) return -1;
    int invalid = (message.msg_flags & (MSG_CTRUNC | MSG_TRUNC)) != 0;
    for (struct cmsghdr *h = CMSG_FIRSTHDR(&message); h; h = CMSG_NXTHDR(&message, h)) {
        if (h->cmsg_level != SOL_SOCKET || h->cmsg_type != SCM_RIGHTS || h->cmsg_len < CMSG_LEN(0)) continue;
        size_t length = h->cmsg_len - CMSG_LEN(0);
        for (size_t off = 0; off + sizeof(int) <= length; off += sizeof(int)) {
            int fd;
            memcpy(&fd, (const char *)CMSG_DATA(h) + off, sizeof(fd));
            if (*descriptor != -1) { close(fd); invalid = 1; }
            else { *descriptor = fd; }
        }
    }
    if (*descriptor >= 0 && fcntl(*descriptor, F_SETFD, FD_CLOEXEC) < 0) invalid = 1;
    if (invalid || (result == 0 && *descriptor < 0)) {
        if (*descriptor >= 0) close(*descriptor);
        *descriptor = -1;
        errno = invalid ? EPROTO : ECONNRESET;
        return -1;
    }
    return 0;
}

int sg_matches_raw_disk(int fd, const char *path, uint64_t bytes, uint32_t block_size) {
    struct stat held, live;
    int flags = fcntl(fd, F_GETFL);
    uint64_t blocks = 0;
    uint32_t size = 0;
    return flags >= 0 && (flags & O_ACCMODE) == O_RDONLY &&
        fstat(fd, &held) == 0 && lstat(path, &live) == 0 &&
        S_ISCHR(held.st_mode) && S_ISCHR(live.st_mode) && held.st_rdev == live.st_rdev &&
        ioctl(fd, DKIOCGETBLOCKSIZE, &size) == 0 && size > 0 && size == block_size &&
        ioctl(fd, DKIOCGETBLOCKCOUNT, &blocks) == 0 && bytes > 0 &&
        bytes % size == 0 && blocks == bytes / size;
}
