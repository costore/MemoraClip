// SPDX-License-Identifier: Apache-2.0
#include "control/store.h"
#include "network/network.h"
#include "network/tcp_tls.h"

#include <csignal>
#include <cstdio>
#include <sys/stat.h>

namespace {
volatile std::sig_atomic_t stopping = 0;
void stop(int) { stopping = 1; }
} // namespace

int main(int argc, char **argv) {
    if (argc > 2 || (argc == 2 && clip::Bytes(argv[1]) != "--verify")) {
        std::fputs("usage: server [--verify]\n", stderr);
        return 2;
    }
    umask(0077);
    std::signal(SIGPIPE, SIG_IGN);
    std::signal(SIGINT, stop);
    std::signal(SIGTERM, stop);
    try {
        clip::Store store(clip::Settings::environment());
        if (argc == 2) {
            if (!store.config.renewal.state.empty()) {
                clip::TcpTls identity(store.config, store.oauth.authority);
                std::puts("Certificate chain and existing renewal account verified");
            }
            std::puts("Database and upload grants verified");
            return 0;
        }
        clip::serve(store, stopping);
        return 0;
    } catch (const std::exception &) {
        // Never copy a JSON exception (possibly containing credentials) to logs.
        std::fputs("server: check configuration, storage, keys and listening ports\n", stderr);
        return 1;
    }
}
