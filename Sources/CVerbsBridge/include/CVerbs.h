#pragma once
#include <infiniband/verbs.h>
#include <stdint.h>
typedef struct Bus Bus;
// Host may be empty on the listening side. All buffers stay alive through close.
Bus *bus_open(int master, int reverse, const char *host, const char *local,
              uint16_t port, uint64_t bytes, uint32_t rounds, uint32_t timeout_ms, int slab);
typedef int (*bus_copy_fn)(void *owner, int wait, unsigned matrix, unsigned slot,
                           size_t offset, size_t length, int sending);
void bus_bind_copy(Bus *, void *, bus_copy_fn);
int bus_register(Bus *, unsigned pool, void *address, size_t capacity);
int bus_transfer(Bus *, unsigned pool, size_t offset, uint32_t phase, int sending,
                 double *elapsed_ms);
int bus_timings(Bus *, double *gpu_us, double *return_ms, double *dispatch_ms);
int bus_close(Bus *);
#define BUS_CHUNK 4194304u

#define BUS_RECORD_WORDS 16
int bus_record(Bus *, uint32_t *words, int sending);
int bus_slice(Bus *, unsigned pool, size_t offset, size_t length, uint32_t phase, int sending,
              double *elapsed_ms);
int bus_slot(Bus *, unsigned slot, size_t length, uint32_t phase, int sending, double *elapsed_ms);

// Opt-in monotonic timing of the last transfer in each direction. Caller
// copies immediately, while the channel owner retains the connection.
struct BusInterval { uint64_t start_ns, end_ns; };
int bus_enable_trace(Bus *);
const struct BusInterval *bus_intervals(Bus *, int sending, uint32_t *count);
