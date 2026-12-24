// SPDX-License-Identifier: Apache-2.0
#pragma once
#include "common/common.h"

namespace clip {
class Store;
namespace mcp {
inline constexpr uint64_t Chunk = 48 * 1024;
struct Audio {
    std::string device, scope, id;
    Json info;
};
Json tools();
Json tool(Store &store, const std::string &phone, Bytes name, const Json &args);
Json readResource(Store &store, const std::string &phone, const std::string &uri);
Audio audio(Store &store, const std::string &phone, const std::string &id,
            const Json &snapshot = Json::object());
std::string read(Store &store, const std::string &phone, const Audio &audio, uint64_t offset,
                 uint64_t size);
} // namespace mcp
} // namespace clip
