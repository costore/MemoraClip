// SPDX-License-Identifier: Apache-2.0
#pragma once

#include "certificates/identity.h"

#include <atomic>
#include <condition_variable>
#include <mutex>
#include <thread>

namespace clip::certificates {
class Renewal {
  public:
    Renewal(const Settings &, std::string host);
    ~Renewal();
    void start();
    int serve(SSL *ssl) const;
    int prove(SSL *ssl, const char *name) const;

  private:
    const RenewalConfig config_;
    const std::string host_;
    Identity active_;
    Chain proof_;
    std::atomic_bool stopping_{false};
    std::mutex mutex_;
    std::condition_variable cv_;
    std::thread worker_;

    bool wait(int64_t seconds);
    void run();
};
} // namespace clip::certificates
