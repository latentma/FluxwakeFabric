#include "Control.h"
#include <arpa/inet.h>
#include <errno.h>
#include <infiniband/verbs.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <stdio.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>

// Listen only on active Thunderbolt IPv4 GIDs, never on INADDR_ANY.
static int listen_active(struct in_addr bind_ip, struct in_addr expected, uint16_t port) {
    int n = 0, count = 0, accepted = -1;
    struct pollfd fds[32];
    struct ibv_device **list = ibv_get_device_list(&n);
    if (!list) return -1;
    for (int i=0; i<n; ++i) {
        if (strncmp(ibv_get_device_name(list[i]),"rdma_en",7)) continue;
        struct ibv_context *ctx = ibv_open_device(list[i]);
        if (!ctx) continue;
        struct ibv_port_attr p = {0};
        if (!ibv_query_port(ctx,1,&p) && p.state==IBV_PORT_ACTIVE) {
            for (int j=0; j<p.gid_tbl_len && j<=255 && count<32; ++j) {
                union ibv_gid gid;
                if (ibv_query_gid(ctx,1,j,&gid) ||
                    memcmp(gid.raw,"\0\0\0\0\0\0\0\0\0\0\xff\xff",12)) continue;
                struct sockaddr_in addr = {.sin_family=AF_INET,.sin_len=sizeof(addr),.sin_port=htons(port)};
                memcpy(&addr.sin_addr,gid.raw+12,4);
                if (!addr.sin_addr.s_addr || (bind_ip.s_addr && bind_ip.s_addr!=addr.sin_addr.s_addr)) continue;
                int fd = socket(AF_INET,SOCK_STREAM,0), one=1;
                if (fd<0) continue;
                if (setsockopt(fd,SOL_SOCKET,SO_REUSEADDR,&one,sizeof(one)) ||
                    bind(fd,(struct sockaddr *)&addr,sizeof(addr)) || listen(fd,1)) {
                    close(fd);
                    continue;
                }
                fprintf(stderr,"listening %s:%u\n",inet_ntoa(addr.sin_addr),port);
                fds[count++] = (struct pollfd){.fd=fd,.events=POLLIN};
            }
        }
        ibv_close_device(ctx);
    }
    ibv_free_device_list(list);
    if (!count) { errno=EADDRNOTAVAIL; return -1; }
    int r = poll(fds,count,60000);
    if (!r) errno=ETIMEDOUT;
    for (int i=0; i<count; ++i) {
        if (r>0 && accepted<0 && (fds[i].revents & POLLIN)) {
            struct sockaddr_in src;
            socklen_t len=sizeof(src);
            accepted=accept(fds[i].fd,(struct sockaddr *)&src,&len);
            if (accepted>=0 && expected.s_addr && src.sin_addr.s_addr!=expected.s_addr) {
                close(accepted);
                accepted=-1;
                errno=EACCES;
            }
        }
        close(fds[i].fd);
    }
    return accepted;
}

static int dial(struct in_addr local, struct in_addr peer, uint16_t port) {
    for (int i=0; i<300; ++i) {
        int fd=socket(AF_INET,SOCK_STREAM,0);
        if (fd<0) return -1;
        struct sockaddr_in addr={.sin_family=AF_INET,.sin_len=sizeof(addr),.sin_addr=local};
        if ((local.s_addr && bind(fd,(struct sockaddr *)&addr,sizeof(addr))) ||
            setsockopt(fd,IPPROTO_TCP,TCP_CONNECTIONTIMEOUT,&(int){3},sizeof(int))) {
            close(fd);
            return -1;
        }
        addr.sin_addr=peer;
        addr.sin_port=htons(port);
        if (!connect(fd,(struct sockaddr *)&addr,sizeof(addr))) return fd;
        int e=errno;
        close(fd);
        if (e!=ECONNREFUSED) { errno=e; return -1; }
        usleep(100000);
    }
    errno=ETIMEDOUT;
    return -1;
}

int control_socket(int listener, const char *host, const char *bind_ip, uint16_t port,
                   struct in_addr *local, struct in_addr *peer) {
    struct in_addr a={0}, b={0};
    if ((*bind_ip && inet_pton(AF_INET,bind_ip,&a)!=1) ||
        (*host && inet_pton(AF_INET,host,&b)!=1) || (!listener && !b.s_addr)) {
        errno=EINVAL;
        return -1;
    }
    int fd=listener ? listen_active(a,b,port) : dial(a,b,port);
    if (fd<0) return -1;
    struct sockaddr_in src,dst;
    socklen_t len=sizeof(src);
    int one=1;
    if (getsockname(fd,(struct sockaddr *)&src,&len) ||
        getpeername(fd,(struct sockaddr *)&dst,&len) ||
        setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&one,sizeof(one)) ||
        setsockopt(fd,IPPROTO_TCP,TCP_NODELAY,&one,sizeof(one))) {
        close(fd);
        return -1;
    }
    *local=src.sin_addr;
    *peer=dst.sin_addr;
    return fd;
}

int write_all(int fd, const void *data, size_t len) {
    const char *p=data;
    while (len) {
        ssize_t n=send(fd,p,len,0);
        if (n<0 && errno==EINTR) continue;
        if (n<=0) return n<0 ? errno : EPIPE;
        p+=n; len-=n;
    }
    return 0;
}
int read_all(int fd, void *data, size_t len) {
    char *p=data;
    while (len) {
        ssize_t n=recv(fd,p,len,0);
        if (n<0 && errno==EINTR) continue;
        if (n<=0) return n<0 ? errno : ECONNRESET;
        p+=n; len-=n;
    }
    return 0;
}
int exchange(int fd, const void *out, void *in, size_t len) {
    int error=write_all(fd,out,len);
    return error ? error : read_all(fd,in,len);
}
