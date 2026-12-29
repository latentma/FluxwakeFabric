#pragma once

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

// Two ranks, one wire, one owner thread. Rank zero listens on coordinatorIPv4.
// localDevice is the local Thunderbolt interface's IPv4 or an rdma_enN name.
void *ff_jaccl_open(int rank, const char *localDevice, const char *coordinatorIPv4, int port);
int ff_jaccl_send(void *handle, const void *data, size_t length);
int ff_jaccl_recv(void *handle, void *data, size_t length);
void ff_jaccl_close(void *handle);

// Borrowed storage. Copy the error on this thread before the next operation.
const char *ff_jaccl_error(void);
const char *ff_jaccl_revision(void);

#ifdef __cplusplus
}
#endif
