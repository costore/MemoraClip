// SPDX-License-Identifier: Apache-2.0
#pragma once

#include <csignal>

namespace clip {
class Store;
void serve(Store &store, const volatile std::sig_atomic_t &stopping);
} // namespace clip
