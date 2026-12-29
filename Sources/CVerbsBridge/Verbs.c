#include "CVerbs.h"
#include "Control.h"
#include <arpa/inet.h>
#include <infiniband/verbs.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include <unistd.h>

#include <sys/socket.h>
#include <sys/time.h>
#include <libkern/OSByteOrder.h>

enum { POOLS=4, CACHE=16 };
// One header WR followed by one data WR. The controller only supports
// one SGE per WR. Keeping metadata separate preserves the Metal layout.
struct Header {
    uint32_t kind, phase, high, low, chunk_index, bytes, direction, reserved;
};
_Static_assert(sizeof(struct Header)==32, "wire header");
struct Region {
    unsigned char *base;
    size_t capacity;
    struct ibv_mr *mr[CACHE];
};

struct Bus {
    int fd;
    struct ibv_context *ctx;
    struct ibv_pd *pd;
    struct ibv_cq *cq;
    struct ibv_qp *qp;
    size_t bytes, capacity;
    uint64_t timeout_ns, max_mr;
    unsigned window, cache, group;
    uint32_t rounds;
    int master;
    struct in_addr local,remote;
    char bound[INET_ADDRSTRLEN];
    uint64_t epoch;
    unsigned registrations, qp_creates, pd_creates, cq_creates, header_regs;
    int slab;
    void *owner;
    bus_copy_fn copy;
    uint64_t batches, data_tx, data_rx;
    uint32_t control_tx, control_rx;
    struct Header *headers;
    struct ibv_mr *header_mr;
    struct Region pool[POOLS];
    struct BusInterval *intervals;
    uint32_t traced[2], trace_limit;
};

// On teardown failure the Swift owner quarantines the regions instead of
// recycling pages which may still be reachable by the controller.
static int release_device(Bus *b) {
    if (b->qp && ibv_destroy_qp(b->qp)) return EBUSY;
    b->qp=NULL;
    if (b->header_mr && ibv_dereg_mr(b->header_mr)) return EBUSY;
    b->header_mr=NULL;
    free(b->headers);
    b->headers=NULL;
    for (int p=0;p<POOLS;++p)
        for (int i=0;i<CACHE;++i) {
            if (b->pool[p].mr[i] && ibv_dereg_mr(b->pool[p].mr[i])) return EBUSY;
            b->pool[p].mr[i]=NULL;
        }
    if (b->cq && ibv_destroy_cq(b->cq)) return EBUSY;
    if (b->pd && ibv_dealloc_pd(b->pd)) return EBUSY;
    if (b->ctx && ibv_close_device(b->ctx)) return EBUSY;
    b->cq=NULL;
    b->pd=NULL;
    b->ctx=NULL;
    return 0;
}

int bus_close(Bus *b) {
    if (!b) return 0;
    if (b->fd>=0) close(b->fd);
    if (b->epoch) printf("transport=%s qpCreates=%u pdCreates=%u cqCreates=%u payloadMRs=%u headerMRs=%u batches=%llu completedEpochs=%llu bind=%s\n",
        b->slab ? "slab":"direct",b->qp_creates,b->pd_creates,b->cq_creates,
        b->registrations,b->header_regs,b->batches,b->epoch-1,b->bound);
    if (b->control_tx || b->control_rx)
        printf("wire txBytes=%llu rxBytes=%llu txRecords=%u rxRecords=%u recordSize=%zu bind=%s\n",
               b->data_tx,b->data_rx,b->control_tx,b->control_rx,sizeof(struct Header)+BUS_RECORD_WORDS*4,b->bound);
    free(b->intervals);
    if (release_device(b)) return EBUSY;
    free(b);
    return 0;
}

static union ibv_gid mapped(struct in_addr ip) {
    union ibv_gid g = {0};
    g.raw[10] = g.raw[11] = 255;
    memcpy(g.raw+12, &ip, 4);
    return g;
}

static int discover(Bus *b, union ibv_gid gid, uint16_t *lid) {
    int n, index = -1;
    struct ibv_device **list = ibv_get_device_list(&n);
    if (!list) return -1;
    for (int i=0; i<n; ++i) {
        if (strncmp(ibv_get_device_name(list[i]),"rdma_en",7)) continue;
        struct ibv_context *c = ibv_open_device(list[i]);
        if (!c) continue;
        struct ibv_port_attr p = {0};
        if (!ibv_query_port(c, 1, &p) && p.state == IBV_PORT_ACTIVE) {
            for (int j=0; j<p.gid_tbl_len && j<=UINT8_MAX; j++) {
                union ibv_gid g;
                if (!ibv_query_gid(c, 1, j, &g) && !memcmp(&g,&gid,16)) {
                    fprintf(stderr,"device=%s gidIndex=%d bind=%s\n", ibv_get_device_name(list[i]),j,b->bound);
                    *lid = p.lid;
                    b->ctx = c;
                    index = j;
                    break;
                }
            }
        }
        if (index >= 0) break;
        ibv_close_device(c);
    }
    ibv_free_device_list(list);
    return index;
}

struct Hello {
    uint32_t magic, role, hi, lo, rounds, chunk, slots, qpn, psn, lid, cache, group;
    unsigned char gid[16];
};
#define REQUIRE(x) do { if (!(x)) { fprintf(stderr,"RDMA failed: %s (errno=%d)\n", #x,errno); goto fail; } } while(0)

static int setup_device(Bus *b) {
    uint64_t bytes=b->bytes;
    uint32_t rounds=b->rounds;
    int master=b->master;
    struct in_addr local=b->local,remote=b->remote;
    uint16_t lid=0;
    union ibv_gid src=mapped(local), dst=mapped(remote);
    int idx=discover(b,src,&lid);
    REQUIRE(idx>=0);
    struct ibv_device_attr dev={0};
    REQUIRE(!ibv_query_device(b->ctx,&dev));
    int depth=dev.max_qp_wr<4095 ? dev.max_qp_wr : 4095;
    REQUIRE(depth>0 && dev.max_cqe>=depth+1 && dev.max_sge>=1 && dev.max_mr>=POOLS*3+1);
    b->registrations=0;

    b->max_mr=dev.max_mr_size;
    REQUIRE(b->max_mr>=BUS_CHUNK);
    b->group=b->max_mr>=3*BUS_CHUNK+getpagesize() ? 3 : 1;
    b->cache=(dev.max_mr-1)/POOLS<CACHE ? (dev.max_mr-1)/POOLS : CACHE;
    REQUIRE((b->pd=ibv_alloc_pd(b->ctx)));
    b->pd_creates++;
    void *page=NULL;
    REQUIRE(!posix_memalign(&page,getpagesize(),getpagesize()));
    b->headers=page;
    memset(page,0,getpagesize());
    REQUIRE((b->header_mr=ibv_reg_mr(b->pd,page,getpagesize(),IBV_ACCESS_LOCAL_WRITE)));
    b->header_regs++;
    REQUIRE((b->cq = ibv_create_cq(b->ctx,depth+1,NULL,NULL,0)));
    b->cq_creates++;
    struct ibv_qp_init_attr init = {.send_cq=b->cq, .recv_cq=b->cq, .qp_type=IBV_QPT_UC,
        .cap={.max_send_wr=depth,.max_recv_wr=depth,.max_send_sge=1,.max_recv_sge=1}};
    REQUIRE((b->qp = ibv_create_qp(b->pd,&init)));
    b->qp_creates++;
    struct ibv_qp_attr cap = {0};
    REQUIRE(!ibv_query_qp(b->qp,&cap,IBV_QP_CAP,&init));
    unsigned max_frames=init.cap.max_send_wr<init.cap.max_recv_wr ?
                        init.cap.max_send_wr : init.cap.max_recv_wr;
    if (max_frames>4095) max_frames=4095;
    unsigned slots=max_frames/(BUS_CHUNK/4096+1);
    REQUIRE(slots>=2);
    if (slots>3) slots=3;
    struct ibv_qp_attr a = {.qp_state=IBV_QPS_INIT,.port_num=1};
    REQUIRE(!ibv_modify_qp(b->qp,&a,IBV_QP_STATE|IBV_QP_PKEY_INDEX|IBV_QP_PORT|IBV_QP_ACCESS_FLAGS));

    uint32_t psn=arc4random() & 0xffffff;
    struct Hello me={htonl(0x46570501+b->slab),htonl(master),htonl(bytes>>32),htonl((uint32_t)bytes),
        htonl(rounds),htonl(BUS_CHUNK),htonl(slots),htonl(b->qp->qp_num),htonl(psn),htonl(lid),htonl(b->cache),htonl(b->group),{0}},other;
    memcpy(me.gid,src.raw,16);
    REQUIRE(!exchange(b->fd,&me,&other,sizeof(me)));
    REQUIRE(me.magic==other.magic && me.hi==other.hi && me.lo==other.lo &&
            me.chunk==other.chunk && me.rounds==other.rounds && ntohl(other.role)==!master &&
            !memcmp(other.gid,dst.raw,16) && ntohl(other.slots)>=2);
    REQUIRE(ntohl(other.cache)>=3 && (ntohl(other.group)==1 || ntohl(other.group)==3));
    if (ntohl(other.cache)<b->cache) b->cache=ntohl(other.cache);
    if (ntohl(other.group)<b->group) b->group=ntohl(other.group);
    b->window=ntohl(other.slots)<slots ? ntohl(other.slots) : slots;
    struct ibv_qp_attr rtr={.qp_state=IBV_QPS_RTR,.path_mtu=IBV_MTU_4096,
        .rq_psn=ntohl(other.psn),.dest_qp_num=ntohl(other.qpn),
        .ah_attr={.dlid=ntohl(other.lid),.port_num=1,.is_global=1,
            .grh={.hop_limit=1,.dgid=dst,.sgid_index=idx}}};
    REQUIRE(!ibv_modify_qp(b->qp,&rtr,IBV_QP_STATE|IBV_QP_AV|IBV_QP_PATH_MTU|IBV_QP_DEST_QPN|IBV_QP_RQ_PSN));
    struct ibv_qp_attr rts={.qp_state=IBV_QPS_RTS,.sq_psn=psn};
    REQUIRE(!ibv_modify_qp(b->qp,&rts,IBV_QP_STATE|IBV_QP_SQ_PSN));
    fprintf(stderr,"UC window=%u SQ=%u RQ=%u maxMR=%llu cachePerPool=%u chunksPerMR=%u\n",
            b->window,init.cap.max_send_wr,init.cap.max_recv_wr,b->max_mr,b->cache,b->group);
    return 0;
fail:
    return EIO;
}

Bus *bus_open(int master, int reverse, const char *host, const char *ip, uint16_t port,
              uint64_t bytes, uint32_t rounds, uint32_t timeout_ms, int slab) {
    Bus *b=calloc(1,sizeof(*b));
    if (!b) return NULL;
    b->slab=slab;
    b->fd=-1;
    b->capacity=b->bytes=bytes;
    b->timeout_ns=1000000ull*timeout_ms;
    REQUIRE(bytes && bytes <= (uint64_t)BUS_CHUNK*UINT32_MAX && timeout_ms && rounds);
    struct in_addr local,remote;
    b->fd=control_socket(master!=reverse,host,ip,port,&local,&remote);
    REQUIRE(b->fd>=0 && local.s_addr!=remote.s_addr);
    struct timeval tv={.tv_sec=timeout_ms/1000,.tv_usec=(timeout_ms%1000)*1000};
    REQUIRE(!setsockopt(b->fd,SOL_SOCKET,SO_RCVTIMEO,&tv,sizeof(tv)));
    REQUIRE(!setsockopt(b->fd,SOL_SOCKET,SO_SNDTIMEO,&tv,sizeof(tv)));
    b->rounds=rounds;
    b->master=master;
    b->local=local;
    REQUIRE(inet_ntop(AF_INET,&local,b->bound,sizeof(b->bound)));
    b->remote=remote;
    REQUIRE(!setup_device(b));
    REQUIRE(!slab || b->max_mr>=3*BUS_CHUNK);
    REQUIRE(slab || bytes<=(uint64_t)b->cache*b->group*BUS_CHUNK);
    b->epoch=1;
    fprintf(stderr,"registrationWindowBytes=%llu headerBytes=%zu\n",
            (uint64_t)b->cache*b->group*BUS_CHUNK,sizeof(struct Header));
    return b;
fail:
    bus_close(b);
    return NULL;
}

static unsigned length_at(const Bus *b, uint32_t index) {
    size_t left=b->bytes-(size_t)index*BUS_CHUNK;
    return left<BUS_CHUNK ? (unsigned)left : BUS_CHUNK;
}

void bus_bind_copy(Bus *b, void *owner, bus_copy_fn copy) {
    b->owner=owner;
    b->copy=copy;
}

// Connection setup is the only registration site. Each direct MR covers
// consecutive chunks. Each staging allocation maps to one separate MR.
int bus_register(Bus *b, unsigned p, void *ptr, size_t capacity) {
    // A direct channel may alternate full snapshots and smaller Halo regions.
    size_t need=b->slab ? 3*BUS_CHUNK : (capacity<b->bytes ? capacity:b->bytes);
    if (p>=POOLS || b->pool[p].base || !ptr || !need || (uintptr_t)ptr%getpagesize() ||
        capacity%getpagesize() || capacity<need) return EINVAL;
    struct Region *pool=&b->pool[p];
    pool->base=ptr;
    pool->capacity=capacity;
    size_t stride=b->slab ? need : (size_t)b->group*BUS_CHUNK;
    for (unsigned i=0; i*stride<need; ++i) {
        size_t start=i*stride, n=capacity-start<stride ? capacity-start : stride;
        if (i>=b->cache || n>b->max_mr) return EINVAL;
        pool->mr[i]=ibv_reg_mr(b->pd,pool->base+start,n,IBV_ACCESS_LOCAL_WRITE);
        if (!pool->mr[i]) return errno ? errno : ENOMEM;
        b->registrations++;
    }
    return 0;
}

static int post(Bus *b, struct ibv_sge *sge, int tx, uint64_t id) {
    if (tx) {
        struct ibv_send_wr *bad, wr={.wr_id=id,.sg_list=sge,.num_sge=1,
            .opcode=IBV_WR_SEND,.send_flags=IBV_SEND_SIGNALED};
        return ibv_post_send(b->qp,&wr,&bad);
    }
    struct ibv_recv_wr *bad, wr={.wr_id=id,.sg_list=sge,.num_sge=1};
    return ibv_post_recv(b->qp,&wr,&bad);
}

static uint64_t now_ns(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }
int bus_enable_trace(Bus *b) {
    if (b->intervals) return EALREADY;
    // A batch carries at least one chunk. Allocate outside the hot path.
    b->trace_limit=(uint32_t)((b->capacity+BUS_CHUNK-1)/BUS_CHUNK);
    b->intervals=calloc((size_t)b->trace_limit*2,sizeof(struct BusInterval));
    return b->intervals ? 0 : ENOMEM;
}

const struct BusInterval *bus_intervals(Bus *b, int tx, uint32_t *count) {
    if (!count || !b->intervals || (unsigned)tx>1) return NULL;
    *count=b->traced[tx];
    return b->intervals+(size_t)tx*b->trace_limit;
}

static int complete(Bus *b, int tx, uint64_t id, unsigned length) {
    uint64_t start=now_ns(), check=start;
    for (unsigned spin=0;;spin++) {
        struct ibv_wc w={0};
        int n=ibv_poll_cq(b->cq,1,&w);
        if (n<0) return EIO;
        if (!n) {
            if (spin%1024) continue;
            uint64_t now=now_ns();
            if (now-check>=1000000) {
                check=now;
                unsigned char byte;
                ssize_t r=recv(b->fd,&byte,1,MSG_DONTWAIT|MSG_PEEK);
                if (!r || (r<0 && errno!=EAGAIN && errno!=EINTR)) return ECONNRESET;
            }
            if (now-start>=b->timeout_ns) {
                fprintf(stderr,"CQ timeout tx=%d phase=%u chunk=%u bytes=%u\n",
                        tx,(uint32_t)(id>>33),(uint32_t)(id>>1),length);
                return ETIMEDOUT;
            }
            continue;
        }
        if (w.status!=IBV_WC_SUCCESS || w.wr_id!=id ||
            w.opcode!=(tx ? IBV_WC_SEND : IBV_WC_RECV) || (!tx && w.byte_len!=length)) {
            fprintf(stderr,"bad completion status=%d id=%llu opcode=%d length=%u\n",
                    w.status,w.wr_id,w.opcode,w.byte_len);
            return EPROTO;
        }
        return 0;
    }
}

enum { DATA=0x44415441, DRAIN=0x41434b31, READY=0x52445931, BEGIN=0x42454731 };
static struct Header header(uint32_t kind, uint32_t phase, uint64_t epoch,
                            uint32_t chunk, uint32_t bytes, int tx) {
    return (struct Header){htonl(kind),htonl(phase),htonl(epoch>>32),htonl((uint32_t)epoch),
                           htonl(chunk),htonl(bytes),htonl(tx),0};
}

static int verify_header(const struct Header *got, struct Header expected) {
    if (!memcmp(got,&expected,sizeof(expected))) return 0;
    fprintf(stderr,"stale or malformed frame kind=%08x phase=%u epoch=%llu expected_epoch=%llu chunk=%u expected_chunk=%u\n",
            ntohl(got->kind),ntohl(got->phase),((uint64_t)ntohl(got->high)<<32)|ntohl(got->low),
            ((uint64_t)ntohl(expected.high)<<32)|ntohl(expected.low),
            ntohl(got->chunk_index),ntohl(expected.chunk_index));
    return EPROTO;
}

// Both parties send these records only after satisfying the named condition.
// On DRAIN, the receiver has checked every header and all payload WCs.
static int confirm(Bus *b, uint32_t kind, uint32_t phase, uint32_t first, uint32_t count, int tx) {
    const char *test=getenv("OFFLOAD_TEST_STALE_DRAIN");
    int stale=kind==DRAIN && !tx && !first && !phase && test && !strcmp(test,"1");
    struct Header me=header(kind,phase,b->epoch-stale,first,count,tx),peer;
    int e=exchange(b->fd,&me,&peer,sizeof(me));
    if (e) return e;
    return verify_header(&peer,header(kind,phase,b->epoch,first,count,!tx));
}

struct Credit { struct Header tag; uint32_t lengths[3]; };
static int batch(Bus *b, struct Region *pool, size_t offset, uint32_t phase,
                 uint32_t first, unsigned n, int tx, int stale) {
    struct ibv_sge data[3];
    uint64_t start=0;
    struct Credit credit={header(READY,phase,b->epoch,first,n,0),{0}}, incoming;
    int e;
    for (unsigned j=0;j<n;j++) {
        uint32_t index=first+j;
        size_t pos=offset+(size_t)(b->slab ? j : index)*BUS_CHUNK;
        unsigned k=b->slab ? 0 : index/b->group;
        if (k>=b->cache || !pool->mr[k]) return EINVAL;
        struct ibv_mr *mr=pool->mr[k];
        size_t n=length_at(b,index);
        uintptr_t ptr=(uintptr_t)(pool->base+pos);
        if (ptr<(uintptr_t)mr->addr || ptr+n>(uintptr_t)mr->addr+mr->length) return EINVAL;
        data[j]=(struct ibv_sge){.addr=ptr,.length=(uint32_t)n,.lkey=mr->lkey};
        credit.lengths[j]=htonl(data[j].length);
    }
    if (tx) {
        if ((e=read_all(b->fd,&incoming,sizeof(incoming)))) return e;
        if (verify_header(&incoming.tag,credit.tag) ||
            memcmp(incoming.lengths,credit.lengths,sizeof(credit.lengths))) return EPROTO;
    }
    for (unsigned j=0;j<n;j++) {
        uint64_t tag=((uint64_t)phase<<33)|((uint64_t)(first+j)<<1);
        struct ibv_sge h={.addr=(uintptr_t)&b->headers[j],.length=sizeof(struct Header),
                          .lkey=b->header_mr->lkey};
        if (tx) b->headers[j]=header(DATA,phase,b->epoch-(stale && j==0),first+j,data[j].length,1);
        else memset(&b->headers[j],0,sizeof(struct Header));
        if ((e=post(b,&h,tx,tag))) return e;
        // Sender already has peer credit. Receiver has pre-posted every
        // receive before granting credit. Neither interval includes DRAIN.
        if (b->intervals && tx && !j) start=now_ns();
        if ((e=post(b,&data[j],tx,tag|1))) return e;
    }
    if (b->intervals && !tx) start=now_ns();
    if (!tx && (e=write_all(b->fd,&credit,sizeof(credit)))) return e;
    for (unsigned j=0;j<n;j++) {
        uint64_t tag=((uint64_t)phase<<33)|((uint64_t)(first+j)<<1);
        if ((e=complete(b,tx,tag,sizeof(struct Header)))) return e;
        if (!tx && verify_header(&b->headers[j],
                header(DATA,phase,b->epoch,first+j,data[j].length,1))) return EPROTO;
        if ((e=complete(b,tx,tag|1,data[j].length))) return e;
        if (tx) b->data_tx+=data[j].length;
        else b->data_rx+=data[j].length;
    }
    if (b->intervals) {
        if (b->traced[tx]>=b->trace_limit) return EOVERFLOW;
        size_t idx=(size_t)tx*b->trace_limit+b->traced[tx]++;
        b->intervals[idx]=(struct BusInterval){start,now_ns()};
    }
    return 0;
}

// A contiguous logical matrix may be much larger than the two registered
// slabs. GPU work completes before a slab changes owner. No hot-path MR or
// QP management. Every ACK includes the completed epoch and exact span.
static int transfer(Bus *b, unsigned p, size_t offset, uint32_t phase, int tx, double *ms, int mapped) {
    const int stage=b->slab && !mapped;
    if (p>=POOLS || phase>INT32_MAX || (unsigned)tx>1) return EINVAL;
    b->traced[tx]=0;
    if (stage) {
        if (!b->copy || !b->pool[0].base || !b->pool[1].base) return EINVAL;
    } else if (!b->pool[p].base || offset!=0 || b->bytes>b->pool[p].capacity) return EINVAL;
    uint32_t count=(uint32_t)((b->bytes+BUS_CHUNK-1)/BUS_CHUNK);
    uint64_t start=now_ns(),drained=0,ack_time=0,gpu_tail=0;
    unsigned span=b->cache*b->group;
    int e;
    const char *fixture=getenv("OFFLOAD_TEST_STALE_EPOCH");
    int inject=fixture && !strcmp(fixture,"1") && tx && phase==0;
    if ((e=confirm(b,BEGIN,phase,0,count,tx))) return e;
    unsigned slot=0;
    if (stage && tx) {
        size_t limit=(size_t)b->window*BUS_CHUNK;
        if ((e=b->copy(b->owner,0,p,0,offset,b->bytes<limit?b->bytes:limit,1))) return e;
    }
    for (uint32_t first=0;first<count;) {
        unsigned width=count-first<span ? count-first : span;
        if (first) {
            if ((e=confirm(b,READY,phase,first,width,tx))) return e;
            uint64_t ready=now_ns();
            printf("switch tx=%d phase=%u epoch=%llu first=%u start_ns=%llu ready_ns=%llu ack_ms=%.3f gpu_tail_ms=%.3f ready_ms=%.3f total_ms=%.3f keys=%u\n",
                tx,phase,b->epoch,first,drained,ready,ack_time/1e6,gpu_tail/1e6,
                (ready-drained-ack_time-gpu_tail)/1e6,(ready-drained)/1e6,b->registrations);
        }
        for (unsigned j=0;j<width;) {
            unsigned n=width-j<b->window ? width-j : b->window;
            uint32_t i=first+j;
            size_t pos=(size_t)i*BUS_CHUNK;
            size_t size=(size_t)(n-1)*BUS_CHUNK+length_at(b,i+n-1);
            if (stage) {
                if ((e=b->copy(b->owner,1,p,slot,0,0,tx))) return e;
                // Fill the alternate slab concurrently with the upcoming SEND.
                // A window boundary may trim a batch. Never cross it in one WR.
                if (tx && i+n<count) {
                    unsigned next=i+n;
                    unsigned available=span-next%span;
                    unsigned num=count-next<b->window ? count-next : b->window;
                    if (num>available) num=available;
                    size_t bytes=(size_t)(num-1)*BUS_CHUNK+length_at(b,next+num-1);
                    if ((e=b->copy(b->owner,0,p,slot^1,offset+pos+size,bytes,1))) return e;
                }
            }
            struct Region *pool=&b->pool[stage ? slot : p];
            if ((e=batch(b,pool,0,phase,i,n,tx,inject && !j && (first || count<=span)))) return e;
            if (stage && !tx && (e=b->copy(b->owner,0,p,slot,offset+pos,size,0))) return e;
            b->batches++;
            slot^=1;
            j+=n;
        }
        drained=now_ns();
        if (stage && !tx) {
            for (unsigned k=0;k<2;k++)
                if ((e=b->copy(b->owner,1,p,k,0,0,0))) return e;
        }
        uint64_t ack_start=now_ns();
        gpu_tail=ack_start-drained;
        if ((e=confirm(b,DRAIN,phase,first,width,tx))) return e;
        ack_time=now_ns()-ack_start;
        if (b->epoch==UINT64_MAX) return EOVERFLOW;
        b->epoch++;
        first+=width;
    }
    *ms=(now_ns()-start)/1e6;
    return 0;
}

int bus_transfer(Bus *b, unsigned p, size_t offset, uint32_t phase, int tx, double *ms) {
    int error=transfer(b,p,offset,phase,tx,ms,0);
    if (error) shutdown(b->fd,SHUT_RDWR);
    return error<0 ? -error : error;
}

// The one owner serializes sized transfers. The negotiated capacity and all
// registrations stay fixed. Credit checks the exact byte length of every WR.
int bus_slice(Bus *b, unsigned p, size_t offset, size_t n, uint32_t phase, int tx, double *ms) {
    if (!n || n>b->capacity || offset>b->capacity-n || (!b->slab && offset)) return EINVAL;
    b->bytes=n;
    int result=bus_transfer(b,p,offset,phase,tx,ms);
    b->bytes=b->capacity;
    return result;
}

// For a single small chunk the application leases an existing registered
// slab itself. Ownership is returned only after the usual credits, WCs and ACKs.
int bus_slot(Bus *b, unsigned slot, size_t n, uint32_t phase, int tx, double *ms) {
    if (!b->slab || slot>1 || !n || n>BUS_CHUNK || n>b->capacity) return EINVAL;
    b->bytes=n;
    int error=transfer(b,slot,0,phase,tx,ms,1);
    b->bytes=b->capacity;
    if (error) shutdown(b->fd,SHUT_RDWR);
    return error<0 ? -error : error;
}

// Only control metadata travels here. No matrix bytes, addresses or remote keys.
// A per-direction serial plus the current drained epoch also detects out-of-order control.
struct Record { struct Header tag; uint32_t words[BUS_RECORD_WORDS]; };
_Static_assert(sizeof(struct Record)==96, "record length");
int bus_record(Bus *b, uint32_t *words, int tx) {
    uint32_t *serial=tx ? &b->control_tx : &b->control_rx;
    if (*serial==UINT32_MAX) return EOVERFLOW;
    struct Record r;
    struct Header wanted=header(0x43545231,*serial,b->epoch,0,sizeof(r.words),tx==b->master);
    int e;
    if (tx) {
        r.tag=wanted;
        for (int i=0;i<BUS_RECORD_WORDS;i++) r.words[i]=htonl(words[i]);
        e=write_all(b->fd,&r,sizeof(r));
    } else {
        e=read_all(b->fd,&r,sizeof(r));
        if (!e) e=verify_header(&r.tag,wanted);
        if (!e) for (int i=0;i<BUS_RECORD_WORDS;i++) words[i]=ntohl(r.words[i]);
    }
    if (e) shutdown(b->fd,SHUT_RDWR);
    else (*serial)++;
    return e;
}

// Apple Silicon peers, IEEE 754 doubles serialized in network byte order.
int bus_timings(Bus *b, double *gpu, double *down, double *dispatch) {
    double metrics[]={*gpu,*down,*dispatch};
    uint64_t out[3],in[3];
    memcpy(out,metrics,sizeof(out));
    for (int i=0;i<3;i++) out[i]=OSSwapHostToBigInt64(out[i]);
    int e=exchange(b->fd,out,in,sizeof(out));
    if (e) return e;
    for (int i=0;i<3;i++) in[i]=OSSwapBigToHostInt64(in[i]);
    memcpy(metrics,in,sizeof(metrics));
    *gpu=metrics[0]; *down=metrics[1]; *dispatch=metrics[2];
    return 0;
}
