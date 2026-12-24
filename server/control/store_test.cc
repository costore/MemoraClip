// SPDX-License-Identifier: Apache-2.0
#include "common/test.h"
using namespace clip;

static void firstUse() {
    Fixture f;
    f.config.maxDevices = 1;
    const std::string other = "feed112233445577";
    const auto phone = f.token;
    const Json request{{"permission", "clip.upload"}, {"server", f.config.server}, {"port", 4443}};
    std::string scope, handle;
    const auto count = [](Store &s) {
        int devices = 0;
        s.db.all(Devices, [&](Bytes, const Json &) { ++devices; });
        return devices;
    };
    {
        Store s(f.config);
        CHECK(f.call(s, "target")["data"]["account_id"] == f.owner);
        auto empty = f.call(s, "grant_status").at("data");
        CHECK(!empty.contains("scope_id") && !empty.at("active") && !empty.at("pending"));
        CHECK(f.call(s, "list").at("error") == "denied");
        auto invalid = request;
        invalid["max_ttl_seconds"] = 2592000;
        CHECK(f.call(s, "grant", invalid).at("error") == "invalid_request");
        CHECK(!f.call(s, "grant", {{"permission", "bad"}}).at("ok"));
        CHECK(count(s) == 0 && s.db.phoneCount(f.device) == 0);
        auto grant = f.issue(s);
        scope = grant["scope_id"];
        handle = grant["handle"];
        CHECK(count(s) == 1);
        const auto phones = f.call(s, "grant_status").at("data").at("linked_phones");
        CHECK(phones.size() == 1 && phones.at(0).size() == 2);
        CHECK(phones.at(0).at("current") == true && phones.at(0).at("linked_at") > 0);
        CHECK(grant["expires"].get<int64_t>() - grant["issued"].get<int64_t>() == 365 * 86400);
    }
    {
        Store s(f.config);
        f.token = hex(randomBytes(32));
        CHECK(f.call(s, "target").at("data").at("account_id") != f.owner);
        for (auto op : {"grant_status", "list", "revoke", "grant"})
            CHECK(f.call(s, op, request).at("error") == "unauthorized");
        auto otherRequest = request;
        otherRequest["device"] = other;
        CHECK(f.call(s, "grant", otherRequest).at("error") == "device_limit");
        CHECK(count(s) == 1);
        f.token = phone;
        CHECK(f.call(s, "grant_status")["data"]["pending_scope_id"] == scope);
        auto renewed = f.issue(s, scope);
        CHECK(renewed["scope_id"] == scope && s.psk(handle).empty());
        CHECK(count(s) == 1);

        // Abandoned first setup: another phone can use the slot after one hour.
        handle = renewed["handle"];
        auto pending = s.db.get(Grants, handle);
        pending["PendingUntil"] = unixTime() - 1;
        s.db.put(Grants, handle, pending);
        f.token = hex(randomBytes(32));
        CHECK(!f.call(s, "grant_status")["data"].contains("scope_id"));
        CHECK(f.call(s, "grant", otherRequest).at("ok") == true);
        CHECK(count(s) == 1 && s.db.get(Grants, handle).is_null());
        CHECK(s.db.phoneCount(f.device) == 0 && s.db.phoneCount(other) == 1);
        CHECK(f.call(s, "revoke", {{"device", other}}).at("ok") == true);
        CHECK(count(s) == 0 && s.db.phoneCount(f.device) == 0);
        CHECK(f.issue(s)["scope_id"] != scope);
        f.token = phone;
        CHECK(f.call(s, "revoke").at("error") == "unauthorized");
    }
}

static void switchService() {
    Fixture f;
    f.config.maxDevices = 1;
    const auto phone = f.token;
    const std::string other = "feed112233445577";
    {
        Store s(f.config);
        CHECK(f.call(s, "register", {{"scope_id", "not-needed"}})["error"] == "invalid_request");
        for (int i = 0; i < 2; ++i) {
            auto reply = f.call(s, "register").at("data");
            CHECK(reply.at("device") == f.device && reply.at("registered") == true);
            CHECK(!reply.contains("key") && !reply.contains("scope_id"));
        }
        CHECK(s.db.phoneCount(f.device) == 1);
        CHECK(f.call(s, "register", {{"device", other}})["error"] == "device_limit");
        CHECK(!f.call(s, "grant_status").at("data").contains("scope_id"));
        CHECK(f.call(s, "list")["error"] == "denied");
    }
    {
        Store s(f.config);
        f.token = hex(randomBytes(32));
        CHECK(f.call(s, "register")["error"] == "unauthorized");
        f.token = phone;
        const auto grant = f.issue(s);
        CHECK(f.call(s, "register").at("data").at("registered") == true);
        CHECK(hex(s.psk(grant["handle"])) == grant.at("key").get<std::string>());
        CHECK(f.call(s, "grant_status")["data"]["pending_scope_id"] == grant.at("scope_id"));
        CHECK(f.call(s, "revoke")["data"]["released"] == true);
        CHECK(f.call(s, "register").at("ok") == true);
        auto reserved = s.db.get(Devices, f.device);
        reserved["ReservedUntil"] = unixTime() - 1;
        s.db.put(Devices, f.device, reserved);
        CHECK(f.call(s, "register", {{"device", other}})["ok"] == true);
        CHECK(s.db.phoneCount(f.device) == 0 && s.db.phoneCount(other) == 1);
    }
}

static void changeDomain() {
    Fixture f;
    const std::string host = "next.example.test";
    f.config.mcpOrigin = "https://" + host + ":7443";
    Store s(f.config);
    const auto grant = f.issue(s);
    const std::string scope = grant.at("scope_id"), handle = grant.at("handle");
    Json args{{"scope_id", scope}, {"nonce", hex(randomBytes(16))}, {"host", host}};
    CHECK(!f.call(s, "grant_route", args).at("ok"));
    s.activate(handle, f.device, scope, nullptr);
    s.detach(handle, nullptr);
    const auto status = f.call(s, "grant_status").at("data");
    CHECK(status.at("route_host") == host && status.at("renewable"));
    const auto proof = f.call(s, "grant_route", args).at("data");
    CHECK(proof.at("host") == host && proof.at("device") == f.device && proof.at("scope_id") == scope);
    CHECK(isHex(proof.at("proof").get<std::string>(), 64));
    CHECK(!proof.contains("key") && !proof.contains("handle"));
    args["nonce"] = hex(randomBytes(16));
    CHECK(f.call(s, "grant_route", args)["data"]["proof"] != proof.at("proof"));
    const Json changes{{"nonce", "123"}, {"host", "other.test"}, {"scope_id", hex(randomBytes(16))}};
    for (const auto &[key, value] : changes.items()) {
        auto invalid = args;
        invalid[key] = value;
        CHECK(!f.call(s, "grant_route", invalid).at("ok"));
    }
    CHECK(hex(s.psk(handle)) == grant.at("key").get<std::string>());
    CHECK(f.call(s, "grant_status").at("data") == status);
    f.token = hex(randomBytes(32));
    CHECK(!f.call(s, "grant_route", args).at("ok"));
    s.db.link(f.device, f.token);
    CHECK(!f.call(s, "grant_route", args).at("ok"));
    CHECK(!f.call(s, "grant_status")["data"].contains("route_host"));
}

int main() {
    changeDomain();
    switchService();
    firstUse();
    Fixture f;
    f.config.maxDevices = 1;
    const std::string other = "feed112233445577";
    std::string key, handle, scope;
    {
        Store s(f.config);
        CHECK(f.call(s, "target").at("data").at("account_id") == f.owner);
        CHECK(!f.call(s, "grant_status", {{"device", other}}).at("data").at("active"));
        CHECK(f.call(s, "list").at("error") == "denied");
        CHECK(f.call(s, "grant", {{"permission", "bad"}, {"server", f.config.server}, {"port", 4443}})
                  .at("error") == "invalid_request");
        auto g = f.issue(s);
        key = g["key"];
        handle = g["handle"];
        scope = g["scope_id"];
        CHECK(key.size() == 64 && handle.size() == 32 && scope.size() == 32);
        CHECK(hex(s.psk(handle)) == key);
        CHECK(s.psk(std::string(32, 'a')).empty());
        CHECK(f.call(s, "grant_status").dump().find(key) == std::string::npos);
        CHECK(f.call(s, "grant_status").dump().find(handle) == std::string::npos);
        CHECK(f.call(s, "grant",
                     {{"permission", "clip.upload"},
                      {"server", f.config.server},
                      {"port", 4443},
                      {"rotate_scope", std::string(32, 'c')}})
                  .at("error") == "scope_changed");
    }
    {
        Store s(f.config);
        CHECK(hex(s.psk(handle)) == key);
        CHECK(f.call(s, "grant",
                     {{"device", other},
                      {"permission", "clip.upload"},
                      {"server", f.config.server},
                      {"port", 4443}})
                  .at("error") == "device_limit");
        auto renewed = f.issue(s, scope);
        CHECK(renewed["key"] != key && renewed["scope_id"] == scope && s.psk(handle).empty());
        CHECK(f.call(s, "revoke")["ok"] == true);
        CHECK(s.psk(renewed["handle"]).empty());
        CHECK(f.call(s, "grant",
                     {{"device", other},
                      {"permission", "clip.upload"},
                      {"server", f.config.server},
                      {"port", 4443}})
                  .at("ok") == true);
        f.token = "malformed";
        CHECK(f.call(s, "target").at("error") == "unauthorized");
    }
    f.config.master = randomBytes(32);
    bool rejected = false;
    try {
        Store wrong(f.config);
    } catch (const std::exception &) {
        rejected = true;
    }
    CHECK(rejected);
}
