// SPDX-License-Identifier: Apache-2.0
// Only the loopback test executable can override the ACME directory and roots.
#include "control/store.h"
#include "network/network.h"
#include <csignal>
#include <cstdio>
#include <sys/stat.h>

namespace {
volatile std::sig_atomic_t done = 0;
void finish(int) {
    done = 1;
}
} // namespace

int main(int argc, char **argv) {
    if (argc != 3 || !clip::Bytes(argv[1]).starts_with("https://127.0.0.1:"))
        return 2;
    umask(0077);
    std::signal(SIGPIPE, SIG_IGN);
    std::signal(SIGTERM, finish);
    try {
        auto settings = clip::Settings::environment();
        settings.renewal.directory = argv[1];
        settings.renewal.roots = argv[2];
        clip::Store store(settings);
        clip::serve(store, done);
        return 0;
    } catch (...) {
        std::fputs("renewal fixture could not start\n", stderr);
        return 1;
    }
}
