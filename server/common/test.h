// SPDX-License-Identifier: Apache-2.0
#pragma once
#include "control/store.h"
#include <filesystem>
#include <fstream>
#include <iostream>

#define CHECK(condition)                                                                                \
    do {                                                                                                \
        if (!(condition))                                                                               \
            throw std::runtime_error(std::string(__FILE__) + ":" + std::to_string(__LINE__) +           \
                                     " " #condition);                                                   \
    } while (false)

namespace clip {
struct Fixture {
    std::string dir =
        (std::filesystem::temp_directory_path() / ("clip-test-" + hex(randomBytes(12)))).string();
    std::string device = "feed112233445566";
    std::string token = hex(randomBytes(32));
    std::string owner = token;
    Settings config;
    Fixture() {
        std::filesystem::create_directory(dir);
        config.root = dir;
        config.master = randomBytes(32);
        config.server = "192.0.2.9";
        config.port = 4443;
    }
    ~Fixture() { std::filesystem::remove_all(dir); }
    Json call(Store &store, std::string cmd, Json args = Json::object()) {
        args.update(Json{{"v", 1}, {"cmd", cmd}});
        if (cmd != "target" && !cmd.starts_with("firmware_") && !cmd.starts_with("mcp_") && !args.contains("device"))
            args["device"] = device;
        return store.command(args.dump(), token);
    }
    Json issue(Store &store, std::string rotate = "") {
        Json args{{"permission", "clip.upload"}, {"server", config.server}, {"port", config.port}};
        if (!rotate.empty())
            args["rotate_scope"] = rotate;
        return call(store, "grant", args).at("data");
    }
};
} // namespace clip
