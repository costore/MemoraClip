// SPDX-License-Identifier: Apache-2.0
#include "common/test.h"
#include "mcp/recordings.h"

using namespace clip;

int main() {
    Fixture f;
    f.config.mcpOrigin = "https://clip.example.com";
    Store s(f.config);
    const auto owner = f.owner;
    const auto other = hex(randomBytes(32));
    const auto sid = "20261212120000";
    std::vector<std::string> devices{"feed000000000001", "feed000000000002", "feed000000000003"};
    for (const auto &id : devices) {
        f.device = id;
        f.token = id == devices.back() ? other : owner;
        auto grant = f.issue(s);
        auto active =
            s.activate(grant.at("handle"), id, grant.at("scope_id").get<std::string>(), nullptr);
        s.detach(grant.at("handle"), nullptr);
        s.db.put(Sessions, basePath(active) + sid,
                 {{"session", sid}, {"committed_at", unixTime()}, {"files", 3}, {"audio_bytes", 1200}});
    }
    const auto list = [&](const std::string &phone, const Json &args) {
        return mcp::tool(s, phone, "list_recordings", args);
    };
    auto all = list(owner, Json::object());
    CHECK(all.at("recordings").size() == 2);
    CHECK(all.dump().find(owner) == std::string::npos);
    CHECK(all.dump().find(devices[0]) == std::string::npos);
    const auto first = list(owner, {{"limit", 1u}});
    auto cursor = first.at("next_cursor");
    CHECK(first.at("recordings").size() == 1 && cursor.is_string());
    auto second = list(owner, {{"limit", 1u}, {"cursor", cursor}});
    CHECK(second.at("recordings").at(0) == all.at("recordings").at(1));
    CHECK(second.at("next_cursor").is_null());
    CHECK(list(other, Json::object()).at("recordings").size() == 1);
    auto record = first.at("recordings").at(0);
    auto recorder = record.at("recorder_id");
    CHECK(list(owner, {{"recorder_id", recorder}}).at("recordings").size() == 1);
    auto denied = [&](const std::string &phone, const Json &args) {
        try {
            mcp::tool(s, phone, "download_audio", args);
        } catch (const RequestError &) {
            return true;
        }
        return false;
    };
    CHECK(denied(other, {{"recording_id", record.at("id")}}));
    CHECK(denied(owner, {{"recording_id", "../etc/passwd"}}));
    CHECK(denied(owner, {{"recording_id", record.at("id")}, {"phone", other}}));
    s.db.link(devices.back(), owner);
    CHECK(list(owner, Json::object()).at("recordings").size() == 3);
    for (const auto &id : devices)
        s.db.unlink(id, owner);
    CHECK(list(owner, Json::object()).at("recordings").empty());
    CHECK(denied(owner, {{"recording_id", record.at("id")}}));
    CHECK(list(other, Json::object()).at("recordings").size() == 1);
}
