#include "FabricJACCL.h"

#include <arpa/inet.h>
#include <ifaddrs.h>
#include <net/if.h>

#include <cstdio>
#include <limits>
#include <memory>
#include <stdexcept>
#include <string>
#include <string_view>
#include <vector>

#include <jaccl/jaccl.h>

namespace {
thread_local char last_error[1024];

struct Session {
    std::shared_ptr<jaccl::Group> group;
    int peer;
    bool failed = false;
};

template<class Body>
int attempt(Body body) noexcept {
    last_error[0] = '\0';
    try {
        body();
        return 0;
    } catch (const std::exception& err) {
        std::snprintf(last_error, sizeof(last_error), "%s", err.what());
    } catch (...) {
        std::snprintf(last_error, sizeof(last_error), "Unknown JACCL exception");
    }
    return -1;
}

bool valid_device(std::string_view name) {
    return name.starts_with("rdma_en") && name.size() > 7 &&
           name.find_first_not_of("0123456789", 7) == std::string_view::npos;
}

in_addr ipv4(const char *s) {
    in_addr addr{};
    if (!s || inet_pton(AF_INET, s, &addr) != 1 || addr.s_addr == INADDR_ANY) {
        throw std::invalid_argument("Expected an explicit IPv4 address");
    }
    return addr;
}

std::string device_for(const char *local) {
    if (local && valid_device(local)) return local;
    const auto ip = ipv4(local);
    ifaddrs *raw = nullptr;
    if (getifaddrs(&raw) != 0) throw std::runtime_error("getifaddrs failed");
    std::unique_ptr<ifaddrs, decltype(&freeifaddrs)> list(raw, freeifaddrs);
    for (auto *p = raw; p; p = p->ifa_next) {
        if (!p->ifa_addr || p->ifa_addr->sa_family != AF_INET ||
            !(p->ifa_flags & IFF_UP) || !p->ifa_name) continue;
        const auto *addr = reinterpret_cast<const sockaddr_in *>(p->ifa_addr);
        if (addr->sin_addr.s_addr != ip.s_addr) continue;
        std::string name = std::string("rdma_") + p->ifa_name;
        if (valid_device(name)) return name;
    }
    throw std::invalid_argument("No active enN interface for local IPv4. Select the direct Thunderbolt link.");
}

template<class Op>
int exchange(void *handle, const void *data, size_t n, Op op) noexcept {
    auto *session = static_cast<Session *>(handle);
    const int result = attempt([&] {
        if (!session || !data || n == 0 || n > static_cast<size_t>(PTRDIFF_MAX)) {
            throw std::invalid_argument("Invalid JACCL session, buffer or length");
        }
        if (session->failed) throw std::runtime_error("JACCL session retired");
        op(*session);
    });
    if (result != 0 && session) session->failed = true;
    return result;
}
} // namespace

extern "C" {
void *ff_jaccl_open(int rank, const char *local, const char *coordinator, int port) {
    Session *session = nullptr;
    attempt([&] {
        if ((rank != 0 && rank != 1) || port <= 0 || port > 65535) {
            throw std::invalid_argument("Expected rank 0 or 1 and a TCP port in 1...65535");
        }
        ipv4(coordinator);
        const auto device = device_for(local);
        if (!jaccl::is_available()) throw std::runtime_error("JACCL could not load librdma");
        // This revision resolves only the current rank's row. It uses the other
        // row to infer the wire count. Device names are local to each Mac.
        jaccl::Config cfg;
        cfg.set_rank(rank)
           .set_coordinator(std::string(coordinator) + ":" + std::to_string(port))
           .set_devices({{{}, {device}}, {{device}, {}}})
           .prefer_ring(false);
        auto group = jaccl::init(cfg, true);
        if (!group || group->rank() != rank || group->size() != 2) {
            throw std::runtime_error("Failed to establish two-rank JACCL mesh");
        }
        session = new Session{std::move(group), 1 - rank};
    });
    return session;
}

int ff_jaccl_send(void *handle, const void *data, size_t length) {
    return exchange(handle, data, length, [&](Session& s) {
        s.group->send(data, length, s.peer);
    });
}

int ff_jaccl_recv(void *handle, void *data, size_t length) {
    return exchange(handle, data, length, [&](Session& s) {
        s.group->recv(data, length, s.peer);
    });
}

void ff_jaccl_close(void *handle) {
    delete static_cast<Session *>(handle);
}

const char *ff_jaccl_error(void) { return last_error; }
const char *ff_jaccl_revision(void) { return FF_JACCL_REVISION; }
}
