// SPDX-License-Identifier: Apache-2.0
#include "common/test.h"
#include "ingest/protocol.h"

using namespace clip;

int main() {
    {
        Fixture f;
        Store s(f.config);
        const auto grant = f.issue(s);
        Receiver recorder(s, grant.at("handle"));
        s.activate(grant.at("handle"), f.device, grant.at("scope_id").get<std::string>(), &recorder);
        const auto base = basePath(grant);
        const std::string old = "20261222090000";
        const Json list{{"grouped", true}, {"include_live", true}, {"include_uploads", true}};
        for (int i = 0; i < 25; ++i) {
            const auto id = std::to_string(20261223090100LL + i);
            s.db.put(Sessions, base + id, {{"session", id}, {"audio_bytes", 80}});
        }
        s.db.put(Uploads, base + old,
                 {{"session", old},
                  {"channels", 1},
                  {"pcm_bytes", 640},
                  {"audio_bytes", 68},
                  {"updated_at_ms", unixMillis()}});
        auto first = f.call(s, "list", list);
        CHECK(first.at("ok"));
        CHECK(first.at("data").at("recordings").size() == 20);
        const auto previews = first.at("data").at("previews");
        CHECK(previews.size() == 1 && previews.at(0).at("session") == old);
        auto next = list;
        next["before"] = first.at("data").at("recordings").back().at("session");
        auto older = f.call(s, "list", next).at("data");
        CHECK(older.at("previews").empty() && older.at("recordings").size() == 5);
        // A more recently recorded but stalled transfer must not conceal
        // active backfill, even with just one preview slot.
        auto waiting = s.db.get(Uploads, base + old);
        const std::string paused = "20261222094000";
        waiting["session"] = paused;
        waiting["updated_at_ms"] = unixMillis() - 61000;
        s.db.put(Uploads, base + paused, waiting);
        auto small = list;
        small["limit"] = 1;
        CHECK(f.call(s, "list", small).at("data").at("previews").at(0).at("session") == old);
        s.db.erase(Uploads, base + paused);
        s.db.put(Sessions, base + old, {{"session", old}, {"audio_bytes", 68}});
        CHECK(f.call(s, "list", list).at("data").at("previews").empty());
        CHECK(f.call(s, "list", next).at("data").at("recordings").size() == 6);
        CHECK(f.call(s, "revoke").at("ok"));
    }
    Fixture f;
    const auto a = "recordings/" + f.device + "/" + std::string(32, 'a') + "/";
    const auto b = "recordings/" + f.device + "/" + std::string(32, 'b') + "/";
    const std::string sid = "20261223090001", newer = "20261223090002";
    const Json row{{"session", sid}, {"audio_bytes", 80}};
    {
        Store s(f.config);
        s.db.put(Sessions, a + sid, row);
        s.db.put(Sessions, b + sid, {{"session", sid}, {"audio_bytes", 160}});
        CHECK(s.recordingPage(a, ":", 20, false).at(0) == row);
        CHECK(s.recordingPage(b, ":", 20, true).at(0).at("audio_bytes") == 160);
        CHECK(s.recordingPage(a, sid, 10, true).empty());
        CHECK(s.recordingPage(a, sid + ":", 1, true).at(0) == row);
        Json live{{"session", newer},
                  {"frames", 10},
                  {"through", 12},
                  {"ended", false},
                  {"updated_at_ms", unixMillis()}};
        s.db.put(LiveSessions, a + newer, live);
        CHECK(s.recordingPage(a, ":", 1, true).at(0).at("streaming") == true);
        CHECK(s.recordingPage(a, ":", 1, false).at(0) == row);
        live["frames"] = 12;
        live["updated_at_ms"] = unixMillis() - 4000;
        s.db.put(LiveSessions, a + newer, live);
        const auto latest = s.recordingPage(a, ":", 20, true).at(0);
        CHECK(latest.at("streaming") == false && latest.at("duration_ms") == 240);
        CHECK(latest.at("missing_frames") == 0);
        Json pending{{"session", newer},
                     {"pcm_bytes", 0},
                     {"channels", 2},
                     {"audio_bytes", 0},
                     {"updated_at_ms", unixMillis()}};
        s.db.put(Uploads, a + newer, pending);
        // Do not replace a playable live stream with an empty or shorter upload.
        const auto together = s.recordingPage(a, ":", 20, true, true);
        CHECK(together.size() == 2 && together[0]["uploading"] && together[0]["duration_ms"] == 240);
        CHECK(s.recordingPage(a, ":", 20, false, true).at(0).at("duration_ms") == 0);
        CHECK(s.recordingPage(a, ":", 20, false, false) == Json::array({row}));
        pending.update(Json{{"pcm_bytes", 16 * 1280}, {"audio_bytes", 1774}});
        s.db.put(Uploads, a + newer, pending);
        CHECK(s.recordingPage(a, ":", 1, true, true).at(0).at("duration_ms") == 320);
        CHECK(s.recordingPage(a, ":", 1, false, true).at(0).at("audio_bytes") == 1774);
        CHECK(s.recordingPage(a, newer, 1, true, true) == Json::array({row}));
        CHECK(s.recordingPage(b, ":", 20, true, true).size() == 1);
        pending["updated_at_ms"] = unixMillis() - 61000;
        s.db.put(Uploads, a + newer, pending);
        auto paused = s.recordingPage(a, ":", 1, false, true).at(0);
        CHECK(paused.at("waiting") && paused.at("duration_ms") == 320);
        const Json committed{{"session", newer}, {"audio_bytes", 984}};
        s.db.put(Sessions, a + newer, committed);
        CHECK(s.recordingPage(a, ":", 20, true, true) == Json::array({committed, row}));
        CHECK(s.recordingPage(a, ":", 20, true) == Json::array({committed, row}));
        CHECK(s.recordingPage(a, newer, 20, true) == Json::array({row}));
        s.db.erase(LiveSessions, a + newer);
        s.db.erase(Uploads, a + newer);
        s.db.erase(Sessions, a + newer);
        CHECK(s.recordingPage(a, ":", 20, true) == Json::array({row}));
        try {
            s.db.transaction([&] {
                s.db.erase(Sessions, a + sid);
                CHECK(s.recordingPage(a, ":", 20, true).empty());
                throw 1;
            });
        } catch (int) {
        }
        CHECK(s.recordingPage(a, ":", 20, true).at(0) == row);
    }
    {
        Store s(f.config);
        Database external(f.config.root);
        CHECK(s.recordingPage(a, ":", 20, false) == Json::array({row}));
        const Json updated{{"session", sid}, {"audio_bytes", 80}, {"duration_ms", 1750}};
        external.put(Sessions, a + sid, updated);
        CHECK(s.recordingPage(a, ":", 20, false) == Json::array({updated}));
        CHECK(s.recordingPage(a, ":", 20, true) == Json::array({updated}));
        // Empty and retired previews must not consume pagination slots.
        for (int i = 0; i < 30; ++i) {
            const auto id = std::to_string(20261223090100LL + i);
            Json hidden{{"session", id}, {"frames", i % 2}};
            if (i % 2)
                hidden["retired_at_ms"] = unixMillis();
            external.put(LiveSessions, a + id, hidden);
        }
        external.put(LiveSessions, a + newer,
                     {{"session", newer},
                      {"frames", 10},
                      {"through", 10},
                      {"ended", true},
                      {"updated_at_ms", unixMillis()}});
        const auto page = s.recordingPage(a, ":", 2, true);
        CHECK(page.size() == 2 && page[0]["live"] && page[1] == updated);
        CHECK(s.recordingPage(a, newer, 1, true) == Json::array({updated}));
        CHECK(s.recordingPage(a, ":", 1, false) == Json::array({updated}));
        external.erase(Sessions, a + sid);
        CHECK(s.recordingPage(a, ":", 20, false).empty());
        CHECK(s.recordingPage(a, ":", 20, true).size() == 1);
        CHECK(s.recordingPage(b, ":", 20, false).at(0).at("audio_bytes") == 160);
    }
}
