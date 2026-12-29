#pragma once
#include <netinet/in.h>
int control_socket(int listener, const char *host, const char *bind_ip,
                   uint16_t port, struct in_addr *local, struct in_addr *peer);
int exchange(int fd, const void *out, void *in, size_t len);
int write_all(int fd, const void *data, size_t len);
int read_all(int fd, void *data, size_t len);
