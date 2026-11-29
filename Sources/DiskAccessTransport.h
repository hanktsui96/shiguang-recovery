#ifndef SHIGUANG_DISK_ACCESS_TRANSPORT_H
#define SHIGUANG_DISK_ACCESS_TRANSPORT_H

#include <stdint.h>
#include <Security/Authorization.h>

OSStatus sg_authorize_disk_read(AuthorizationRef grant, const char *path, const char *prompt);
int sg_disk_socket_pair(int sockets[2]);
int sg_send_disk_packet(int socket, uint8_t byte, int descriptor);
int sg_receive_disk_packet(int socket, uint8_t *byte, int *descriptor);
int sg_matches_raw_disk(int descriptor, const char *path, uint64_t bytes, uint32_t block_size);

#endif
