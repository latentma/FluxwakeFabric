// C ABI smoke test. All rejected calls fail before network/verbs setup.
#include "FabricJACCL.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

int main(int argc, char **argv) {
    assert(argc == 2 && strcmp(ff_jaccl_revision(), argv[1]) == 0);
    assert(!ff_jaccl_open(2, "rdma_en0", "192.0.2.1", 9000));
    assert(strstr(ff_jaccl_error(), "rank"));
    assert(!ff_jaccl_open(0, "rdma_en0", "192.0.2.1", 65536));
    assert(strstr(ff_jaccl_error(), "port"));
    assert(!ff_jaccl_open(1, NULL, "192.0.2.1", 9000));
    assert(strstr(ff_jaccl_error(), "IPv4"));
    assert(!ff_jaccl_open(1, "rdma_en1", "0.0.0.0", 9000));
    assert(strstr(ff_jaccl_error(), "IPv4"));
    assert(!ff_jaccl_open(0, "rdma_en1", NULL, 9000));
    assert(strstr(ff_jaccl_error(), "IPv4"));
    char c = 0;
    assert(ff_jaccl_send(NULL, &c, 1) == -1);
    assert(ff_jaccl_recv(NULL, &c, 1) == -1);
    assert(ff_jaccl_error()[0]);
    ff_jaccl_close(NULL);
    puts("JACCL adapter loaded, C ABI negative tests passed (no network)");
    return 0;
}
