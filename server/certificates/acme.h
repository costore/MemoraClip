// SPDX-License-Identifier: Apache-2.0
#pragma once

#include "certificates/identity.h"

#include <atomic>
#include <functional>

namespace clip::certificates {
// Callbacks keep I/O on the renewal thread, separate from the libhv event loop.
struct Issuer {
    const RenewalConfig &config;
    const std::string &host;
    const std::atomic_bool &stopping;
    std::function<void(Chain)> challenge;
    std::function<void(int)> wait;
    int64_t retryAfter = 0;
    const char *stage = "directory";

    std::string issue(EVP_PKEY *account, EVP_PKEY *leaf);
};
} // namespace clip::certificates
