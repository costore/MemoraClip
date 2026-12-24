// SPDX-License-Identifier: Apache-2.0
#pragma once
#include "common/common.h"
#include <openssl/types.h>

namespace clip {
// One installation signs a single, certificate-bound challenge per TLS
// connection. The private seed is never sent to any configured service.
class PhoneSession {
  public:
    const std::string &id() const { return id_; }
    Json authenticate(Bytes frame, X509 *certificate);

  private:
    std::string challenge_, id_;
    int64_t expires_ = 0;
};
} // namespace clip
