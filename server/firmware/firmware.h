// SPDX-License-Identifier: Apache-2.0
#pragma once
#include "common/common.h"

namespace clip {
class Firmware {
  public:
    Json serve(const std::string &directory, const Json &request);

  private:
    Json metadata_;
    std::string image_;
    void refresh(const std::string &directory);
};
} // namespace clip
