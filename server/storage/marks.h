// SPDX-License-Identifier: Apache-2.0
#pragma once
#include "common/common.h"
#include <vector>

namespace clip {
inline constexpr size_t MaxMarks = UINT16_MAX;
bool validMarks(Bytes data);
// Read the optional published file for an authorized, validated session path.
std::vector<uint32_t> readMarks(const std::string &root, Bytes session);
} // namespace clip
