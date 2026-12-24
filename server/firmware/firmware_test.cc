// SPDX-License-Identifier: Apache-2.0
#include "common/test.h"
using namespace clip;

int main() {
    Fixture f;
    {
        f.config.firmware = f.dir + "/firmware";
        std::filesystem::create_directory(f.config.firmware);
        Store s(f.config);
        // A factory Clip cannot report its upload ID before the first update.
        // A verified phone must be able to fetch just the published image.
        const auto phone = f.token;
        f.token.clear();
        CHECK(f.call(s, "firmware_info").at("error") == "unauthorized");
        CHECK(f.call(s, "firmware_read").at("error") == "unauthorized");
        f.token = phone;
        CHECK(f.call(s, "firmware_info").at("error") == "firmware_unavailable");
        const auto image = randomBytes(52000);
        const auto hash = sha256(image);
        Json info{{"version", "1.4.0"}, {"board", "clip/nrf5340/cpuapp"},
                  {"sha256", hash},     {"bytes", image.size()},
                  {"channel", "test"},  {"hardware_verified", false}};
        std::ofstream(f.config.firmware + "/current.json") << info;
        std::ofstream(f.config.firmware + "/" + hash + ".bin", std::ios::binary) << image;
        using P = std::filesystem::perms;
        std::filesystem::permissions(f.config.firmware + "/current.json",
                                     P::owner_read | P::owner_write);
        auto path = f.config.firmware + "/" + hash + ".bin";
        std::filesystem::permissions(path, P::owner_read | P::owner_write | P::group_write);
        CHECK(f.call(s, "firmware_info").at("error") == "firmware_unavailable");
        std::filesystem::permissions(path, P::owner_read | P::owner_write);
        CHECK(f.call(s, "firmware_info").at("data") == info);
        auto first = f.call(s, "firmware_read", {{"sha256", hash}, {"offset", 0}}).at("data");
        auto last = f.call(s, "firmware_read", {{"sha256", hash}, {"offset", 49152}}).at("data");
        CHECK(unbase64(first.at("base64").get<std::string>()) +
                  unbase64(last.at("base64").get<std::string>()) ==
              image);
        CHECK(s.linkedDevices(phone).empty());
        CHECK(s.db.phoneCount(f.device) == 0);
        CHECK(f.call(s, "list").at("error") == "denied");
        CHECK(f.call(s, "audio_read").at("error") == "denied");
        CHECK(f.call(s, "firmware_info", {{"device", f.device}}).at("error") ==
              "invalid_request");
        CHECK(f.call(s, "firmware_read", {{"sha256", "../secret"}, {"offset", 0}}).at("error") ==
              "invalid_request");
        CHECK(f.call(s, "firmware_read", {{"sha256", hash}, {"offset", image.size()}}).at("error") ==
              "invalid_request");
        CHECK(
            f.call(s, "firmware_read", {{"sha256", std::string(64, 'c')}, {"offset", 0}}).at("error") ==
            "firmware_changed");
        f.issue(s);
        CHECK(f.call(s, "firmware_info").at("data") == info);
        std::ofstream(f.config.firmware + "/current.json") << "{}";
        CHECK(f.call(s, "firmware_info").at("error") == "firmware_unavailable");
    }
}
