// SPDX-License-Identifier: Apache-2.0
#include "common/test.h"
#include "mcp/recordings.h"

using namespace clip;

namespace {
void checkMarks(const Json &row, const Json &expected) {
    CHECK(row.at("marks") == expected);
    CHECK(row.at("mark_count") == expected.size());
}

void historicalMarks() {
    Fixture f;
    f.config.mcpOrigin = "https://clip.example.com";
    const std::string sid = "20261222193000";
    std::string session;
    {
        Store original(f.config);
        auto grant = f.issue(original);
        auto active = original.activate(grant.at("handle"), f.device,
                                        grant.at("scope_id").get<std::string>(), nullptr);
        original.detach(grant.at("handle"), nullptr);
        session = basePath(active) + sid;
        // An old session has no bookmark offsets or duration in SQLite.
        original.db.put(Sessions, session, {{"session", sid}, {"committed_at", unixTime()},
                                            {"files", 1}, {"audio_bytes", 1200}, {"marks", true}});
    }
    const auto dir = std::filesystem::path(f.dir) / session;
    std::filesystem::create_directories(dir);
    const auto file = dir / "marks.bin";
    const std::string example("BMRK\3\0\0\2\0\0\x73\x05\0\0\xa0\x0a\0\0", 18);
    std::ofstream(file, std::ios::binary) << example;
    Store s(f.config);
    auto row = [&]() {
        return mcp::tool(s, f.owner, "list_recordings", Json::object()).at("recordings").at(0);
    };
    checkMarks(row(), Json::array({512, 1395, 2720}));
    CHECK(f.call(s, "list").at("data").at(0).at("marks") == true);

    // Zero, repeated marks and the full unsigned offset range survive in file order.
    std::ofstream(file, std::ios::binary)
        << std::string("BMRK\4\0\0\0\0\0\7\0\0\0\7\0\0\0\xff\xff\xff\xff", 22);
    checkMarks(row(), Json::array({0, 7, 7, UINT32_MAX}));
    for (const auto &invalid : {std::string{}, std::string("BMRK\0\0", 6), example.substr(0, 5),
                                "XXXX" + example.substr(4), example.substr(0, example.size() - 1),
                                example + "x", std::string(6 + 4 * 65536, 'x')}) {
        std::ofstream(file, std::ios::binary) << invalid;
        checkMarks(row(), Json::array());
    }
    std::filesystem::remove(file);
    std::ofstream(dir / "marks.bin.part", std::ios::binary) << example;
    checkMarks(row(), Json::array());
    std::filesystem::create_symlink(dir / "marks.bin.part", file);
    checkMarks(row(), Json::array());
}
} // namespace

int main() {
    historicalMarks();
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
        const auto dir = std::filesystem::path(f.dir) / basePath(active) / sid;
        std::filesystem::create_directories(dir);
        if (id != devices[1]) {
            const char seconds = id == devices[0] ? 7 : 42;
            std::ofstream(dir / "marks.bin", std::ios::binary)
                << std::string("BMRK\1\0", 6) << seconds << std::string(3, '\0');
        }
        s.db.put(Sessions, basePath(active) + sid,
                 {{"session", sid}, {"committed_at", unixTime()}, {"files", 3}, {"audio_bytes", 1200}});
    }
    const auto list = [&](const std::string &phone, const Json &args) {
        return mcp::tool(s, phone, "list_recordings", args);
    };
    auto all = list(owner, Json::object());
    CHECK(all.at("recordings").size() == 2);
    for (const auto &row : all.at("recordings"))
        checkMarks(row, row.at("recorder_suffix") == "0001" ? Json::array({7}) : Json::array());
    checkMarks(list(other, Json::object()).at("recordings").at(0), Json::array({42}));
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
    CHECK(list(owner, {{"recorder_id", recorder}}).at("recordings") == Json::array({record}));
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
