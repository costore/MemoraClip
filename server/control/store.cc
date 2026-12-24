// SPDX-License-Identifier: Apache-2.0
#include "control/store.h"
#include "ingest/protocol.h"

#include <algorithm>
#include <arpa/inet.h>
#include <array>
#include <cstring>
#include <openssl/evp.h>
#include <cstdio>
#include <openssl/crypto.h>
#include <vector>

namespace clip {
namespace {
std::string str(const Json &obj, const char *field) { return obj.at(field).get<std::string>(); }
void only(const Json &cmd, std::initializer_list<Bytes> extra) {
    for (const auto &[k, v] : cmd.items()) {
        require(!v.is_null() && (k == "v" || k == "cmd" || k == "device" ||
                                 std::find(extra.begin(), extra.end(), k) != extra.end()));
    }
}
uint64_t number(const Json &cmd, const char *field, uint64_t fallback, uint64_t max) {
    if (!cmd.contains(field))
        return fallback;
    const auto &v = cmd.at(field);
    require(v.is_number_unsigned() && v.get<uint64_t>() <= max);
    return v.get<uint64_t>();
}
// Only immutable grant fields are authenticated with the sealed key.
std::string associatedData(const Json &g) {
    nlohmann::ordered_json envelope;
    for (auto name :
         {"device", "server", "port", "permission", "scope_id", "handle", "issued", "expires", "Issuer"})
        envelope[name] = g.at(name);
    return envelope.dump();
}
// Only the service's configured, certificate-checked DNS name is eligible
// for a route change without a new confirmation on the recorder.
std::string routeHost(const std::string &authority) {
    auto host = authority.substr(0, authority.find(':'));
    return host.find_first_not_of("0123456789.") == std::string::npos ? "" : host;
}
// New domain deployments have no IP setting. Persist the four-byte grant
// identifier once, independently of certificates, DNS answers and hostnames.
Settings instanceSettings(Database &db, Settings cfg) {
    if (!cfg.server.empty())
        return cfg;
    require(!cfg.mcpOrigin.empty());
    db.transaction([&] {
        auto record = db.get("instance-v1", "identity");
        if (record.is_null()) {
            // A missing setting on an existing installation must never replace
            // the identifier already authenticated by installed grants.
            db.all(Grants, [](Bytes, const Json &) { throw RequestError("missing service identifier"); });
            do {
                cfg.server = "id:" + hex(randomBytes(4));
            } while (cfg.server == "id:00000000");
            db.put("instance-v1", "identity", {{"server", cfg.server}});
        } else {
            cfg.server = str(record, "server");
            require(cfg.server.starts_with("id:") && isHex(Bytes(cfg.server).substr(3), 8) &&
                    cfg.server != "id:00000000");
        }
    });
    return cfg;
}
std::string routeProof(const std::string &nonce, const std::string &host, std::string key) {
    auto message = "clip-route/1 " + nonce + " " + host;
    unsigned char tag[32];
    size_t length = 0;
    auto *mac = EVP_Q_mac(nullptr, "HMAC", nullptr, "SHA256", nullptr, key.data(), key.size(),
                          reinterpret_cast<const unsigned char *>(message.data()), message.size(),
                          tag, sizeof(tag), &length);
    OPENSSL_cleanse(key.data(), key.size());
    require(mac && length == sizeof(tag), "storage_error");
    return hex(Bytes(reinterpret_cast<const char *>(tag), length));
}
// Encode exactly the 88 bytes the app will relay over the paired BLE link.
// The previous grant key never leaves the server during renewal.
std::string renewalProof(const Json &g, Bytes key, Bytes previous) {
    static constexpr char domain[] = "clip-renew/1 ";
    std::array<unsigned char, sizeof(domain) - 1 + 88> message{};
    std::memcpy(message.data(), domain, sizeof(domain) - 1);
    auto *raw = message.data() + sizeof(domain) - 1;
    raw[0] = 1;
    const auto service = str(g, "server");
    if (service.starts_with("id:")) {
        size_t size = 0;
        require(isHex(Bytes(service).substr(3), 8) &&
                OPENSSL_hexstr2buf_ex(raw + 2, 4, &size, service.c_str() + 3, 0) == 1 && size == 4);
    } else {
        require(inet_pton(AF_INET, service.c_str(), raw + 2) == 1);
    }
    auto port = htons(g.at("port").get<uint16_t>());
    auto issued = htonl(g.at("issued").get<uint32_t>());
    auto expires = htonl(g.at("expires").get<uint32_t>());
    std::memcpy(raw + 6, &port, 2);
    std::memcpy(raw + 8, &issued, 4);
    std::memcpy(raw + 12, &expires, 4);
    auto ids = str(g, "device") + str(g, "scope_id") + str(g, "handle");
    size_t len = 0;
    require(OPENSSL_hexstr2buf_ex(raw + 16, 40, &len, ids.c_str(), 0) == 1 &&
            len == 40 && key.size() == 32 && previous.size() == 32);
    std::memcpy(raw + 56, key.data(), 32);
    unsigned char tag[32];
    auto *mac = EVP_Q_mac(nullptr, "HMAC", nullptr, "SHA256", nullptr, previous.data(),
                          previous.size(), message.data(), message.size(), tag, sizeof(tag), &len);
    OPENSSL_cleanse(message.data(), message.size());
    require(mac && len == sizeof(tag), "storage_error");
    return hex(Bytes(reinterpret_cast<const char *>(tag), sizeof(tag)));
}

Json error(const char *code) { return {{"v", 1}, {"ok", false}, {"error", code}}; }
} // namespace

std::string basePath(const Json &g) {
    const auto device = str(g, "device"), scope = str(g, "scope_id");
    require(isHex(device, 16) && isHex(scope, 32), "denied");
    return "recordings/" + device + "/" + scope + "/";
}
std::string filename(uint16_t i) {
    if (!i)
        return "session.json";
    if (i == Marks)
        return "marks.bin";
    require(i <= MaxAudio);
    char buf[16];
    std::snprintf(buf, sizeof(buf), "%04u.opus", static_cast<unsigned>(i));
    return buf;
}

Store::Store(Settings cfg)
    : db(cfg.root), config(instanceSettings(db, std::move(cfg))), playback(config.root),
      previews(config.root), oauth(*this) {
    if (config.master.size() != 32 || config.maxDevices < 1)
        throw std::runtime_error("invalid settings");
    if (config.server.starts_with("id:"))
        require(!routeHost(oauth.authority).empty());
    verify();
}

void Store::verify() const {
    db.check();
    db.all(Grants, [&](Bytes handle, const Json &g) {
        const auto key = str(g, "handle");
        auto link = db.get(Devices, str(g, "device"));
        require(isHex(handle, 32) && handle == key && isHex(str(g, "Issuer"), 64) && !basePath(g).empty() &&
                g.at("server") == config.server && g.at("port") == config.port &&
                g.at("permission") == "clip.upload" && db.phoneCount(str(g, "device")) > 0 &&
                (link.at("Active") == key || link.at("Pending") == key));
        auto secret = unseal(config.master, str(g, "Sealed"), associatedData(g));
        OPENSSL_cleanse(secret.data(), secret.size());
    });
    db.all(Devices, [&](Bytes idx, const Json &item) {
        require(isHex(idx, 16) && db.phoneCount(idx) >= 1 && db.phoneCount(idx) <= Database::MaxPhones &&
                (item.at("Active") != "" || item.at("Pending") != "" ||
                 item.value("ReservedUntil", int64_t{0}) > 0));
        for (auto name : {"Active", "Pending"}) {
            const auto key = str(item, name);
            if (key.empty())
                continue;
            auto g = db.get(Grants, key);
            require(idx == str(g, "device") &&
                    (g.at("PendingUntil") == 0) == (Bytes(name) == "Active"));
        }
    });
}

bool Store::valid(const Json &g) const {
    const auto now = unixTime();
    return !g.is_null() && g.at("server") == config.server && g.at("port") == config.port &&
           g.at("permission") == "clip.upload" && now >= g.at("issued").get<int64_t>() &&
           now < g.at("expires").get<int64_t>() &&
           (g.at("PendingUntil") == 0 || now < g.at("PendingUntil").get<int64_t>());
}

std::string Store::psk(const std::string &handle) const {
    if (!isHex(handle, 32))
        return {};
    const auto g = db.get(Grants, handle);
    if (!valid(g) || g.at("handle") != handle)
        return {};
    return unseal(config.master, str(g, "Sealed"), associatedData(g));
}

bool Store::abandoned(const Json &entry) const {
    if (entry.at("Active") != "")
        return false; // A confirmed device stays paired until the last phone leaves.
    if (entry.at("Pending") == "")
        return entry.at("ReservedUntil").get<int64_t>() <= unixTime();
    const auto pending = db.get(Grants, str(entry, "Pending"));
    return pending.at("PendingUntil").get<int64_t>() <= unixTime();
}

Json Store::registration(const std::string &phone, const std::string &device) const {
    auto entry = db.get(Devices, device);
    if (entry.is_null() || abandoned(entry))
        return nullptr;
    require(db.linked(device, phone), "unauthorized");
    return entry;
}

std::vector<std::string> Store::linkedDevices(const std::string &phone) const {
    auto devices = db.devicesForPhone(phone);
    std::erase_if(devices, [&](const auto &id) { return registration(phone, id).is_null(); });
    return devices;
}

std::string Store::recordingScope(const std::string &phone, const std::string &device,
                                  bool *liveAllowed) const {
    if (liveAllowed)
        *liveAllowed = false;
    const auto entry = registration(phone, device);
    if (entry.is_null() || entry.at("Active") == "")
        return {};
    const auto active = str(entry, "Active");
    const auto grant = db.get(Grants, active);
    if (!valid(grant) || grant.at("device") != device || grant.at("handle") != active ||
        grant.at("PendingUntil") != 0)
        return {};
    if (liveAllowed)
        *liveAllowed = grant.value("AllowLive", true);
    return str(grant, "scope_id");
}

// Called inside the same BEGIN IMMEDIATE transaction as the first grant.
// Reclaim unfinished initial setups only. Never evict an activated device.
void Store::reserveSlot() {
    std::vector<std::pair<std::string, std::string>> expired;
    size_t used = 0;
    db.all(Devices, [&](Bytes device, const Json &entry) {
        if (abandoned(entry))
            expired.emplace_back(device, str(entry, "Pending"));
        else
            ++used;
    });
    require(used < size_t(config.maxDevices), "device_limit");
    for (const auto &[device, pending] : expired) {
        if (!pending.empty())
            db.erase(Grants, pending);
        db.erase(Devices, device);
        db.unlinkAll(device);
        linking_.erase(device);
    }
}

Json Store::issue(const std::string &phone, const std::string &device, const Json &cmd) {
    only(cmd, {"permission", "server", "port", "rotate_scope"});
    const auto ttl = config.ttl;
    require(cmd.at("permission") == "clip.upload" && cmd.at("server") == config.server &&
            number(cmd, "port", 0, 65535) == config.port);
    auto scope = cmd.value("rotate_scope", std::string{});
    const bool rotating = !scope.empty();
    require(scope.empty() || isHex(scope, 32));
    const auto handle = hex(randomBytes(16));
    auto key = randomBytes(32);
    const auto now = unixTime();
    Json result;
    db.transaction([&] {
        auto d = registration(phone, device);
        if (d.is_null()) {
            require(scope.empty(), "scope_changed");
            reserveSlot();
            db.link(device, phone);
            d = {{"Active", ""}, {"Pending", ""}};
        } else if (scope.empty() && !d.contains("ReservedUntil")) {
            // Retrying setup must not partition the recorder's existing library.
            auto previous = str(d, d.at("Active") != "" ? "Active" : "Pending");
            scope = str(db.get(Grants, previous), "scope_id");
        }
        if (!scope.empty()) {
            bool found = false;
            for (auto which : {"Active", "Pending"}) {
                auto g = db.get(Grants, str(d, which));
                if (!g.is_null() && g.at("device") == device &&
                    g.at("scope_id") == scope)
                    found = true;
            }
            require(found, "scope_changed");
        }
        Json previous;
        if (rotating)
            previous = db.get(Grants, str(d, d.at("Active") != "" ? "Active" : "Pending"));
        const auto old = str(d, "Pending");
        if (!old.empty())
            db.erase(Grants, old);
        result = {{"device", device},
                  {"server", config.server},
                  {"port", config.port},
                  {"permission", "clip.upload"},
                  {"scope_id", scope.empty() ? hex(randomBytes(16)) : scope},
                  {"handle", handle},
                  {"issued", now},
                  {"expires", now + ttl}};
        auto g = result;
        g["Issuer"] = phone;
        if (!previous.is_null() && previous.at("Issuer") == phone && previous.at("scope_id") == scope) {
            auto oldKey = unseal(config.master, str(previous, "Sealed"), associatedData(previous));
            result["renewal"] = renewalProof(g, key, oldKey);
            OPENSSL_cleanse(oldKey.data(), oldKey.size());
        }
        g["PendingUntil"] = now + std::min<int64_t>(3600, ttl);
        g["LastVerified"] = 0;
        g["Sealed"] = seal(config.master, key, associatedData(g));
        db.put(Grants, handle, g);
        d.erase("ReservedUntil");
        d["Pending"] = handle;
        db.put(Devices, device, d);
    });
    result["key"] = hex(key);
    OPENSSL_cleanse(key.data(), key.size());
    return result;
}

void Store::invalidate(const std::string &handle) {
    if (auto it = active_.find(handle); it != active_.end()) {
        it->second->invalidate();
        active_.erase(it);
    }
}
void Store::detach(const std::string &handle, Receiver *receiver) {
    if (auto it = active_.find(handle); it != active_.end() && it->second == receiver)
        active_.erase(it);
}

Json Store::activate(const std::string &handle, Bytes device, Bytes scope, Receiver *receiver) {
    std::string old;
    Json g;
    db.transaction([&] {
        g = db.get(Grants, handle);
        require(valid(g) && str(g, "device") == device && str(g, "scope_id") == scope);
        auto d = db.get(Devices, device);
        require(db.phoneCount(device) > 0);
        if (d.at("Pending") == handle) {
            old = str(d, "Active");
            if (!old.empty()) {
                // Capture the most recent explicit choice, even when the old
                // grant changed after this pending replacement was issued.
                const auto previous = db.get(Grants, old);
                if (previous.at("scope_id") == scope && previous.contains("AllowLive"))
                    g["AllowLive"] = previous.at("AllowLive");
                db.erase(Grants, old);
            }
            d["Active"] = handle;
            d["Pending"] = "";
            db.put(Devices, device, d);
        } else
            require(d.at("Active") == handle);
        g["PendingUntil"] = 0;
        g["LastVerified"] = unixTime();
        db.put(Grants, handle, g);
    });
    if (auto it = linking_.find(device); it != linking_.end() && it->second.handle == handle &&
        it->second.expires > unixTime())
        it->second.confirmed = true;
    // Serialize handover with checkpointing of the previous writer.
    invalidate(old);
    invalidate(handle);
    active_[handle] = receiver;
    return g;
}

Json Store::status(const Json &d) const {
    Json out{{"active", false}, {"pending", false}, {"live_supported", false}, {"last_verified", 0}};
    if (d.is_null())
        return out;
    for (auto name : {"Active", "Pending"}) {
        auto handle = str(d, name);
        if (handle.empty())
            continue;
        const auto g = db.get(Grants, handle);
        if (!out.contains("scope_id")) {
            for (auto field :
                 {"device", "server", "port", "scope_id", "permission", "issued", "expires"})
                out[field] = g.at(field);
        }
        if (Bytes(name) == "Active") {
            out["active"] = out["live_supported"] = valid(g);
            out["last_verified"] = g.at("LastVerified");
        } else {
            out["pending"] = valid(g);
            out["pending_scope_id"] = g.at("scope_id");
            out["activate_by"] = g.at("PendingUntil");
        }
    }
    return out;
}

Json Store::recordingPage(const std::string &base, const std::string &end, int limit, bool includeLive,
                          bool includeUploads, RecordingRows selection) const {
    require(limit > 0 && limit <= 100);
    auto out = Json::array();
    db.scanRecordings(
        base, base + end, includeLive, includeUploads, selection, [&](Bytes path, Json row, bool preview) {
            if (preview) {
                if (row.contains("pcm_bytes") && includeLive)
                    row = selectPreview(db.get(LiveSessions, path), row);
                if (row.is_null() || row.contains("retired_at_ms") ||
                    (!includeUploads && row.at("frames") == 0))
                    return true;
                row = previewEntry(row);
                // New clients can open the player before the first complete packet.
                // Never keep an abandoned empty connection in the library.
                if (row.at("audio_bytes") == 0 &&
                    (!includeUploads ||
                     (!row.value("uploading", false) && !row.at("streaming").get<bool>()) ||
                     unixMillis() - row.at("updated_at_ms").get<int64_t>() > 120000))
                    return true;
            }
            const auto &sid = row.at("session").get_ref<const std::string &>();
            require(sessionId(sid) && path == base + sid, "storage_error");
            if (selection == RecordingRows::PreviewsOnly && static_cast<int>(out.size()) == limit) {
                // Keep the most recently updated transfers, even when the
                // recorder is backfilling older sessions. Preserve ID order.
                auto oldest = std::min_element(out.begin(), out.end(), [](const Json &a, const Json &b) {
                    return a.at("updated_at_ms") < b.at("updated_at_ms");
                });
                if (oldest->at("updated_at_ms") >= row.at("updated_at_ms"))
                    return true;
                out.erase(oldest);
            }
            out.push_back(std::move(row));
            return selection == RecordingRows::PreviewsOnly || static_cast<int>(out.size()) < limit;
        });
    return out;
}

Json Store::history(const Json &g, const Json &cmd) const {
    Json out = Json::array();
    auto base = basePath(g);
    if (cmd.at("cmd") == "list") {
        only(cmd, {"before", "limit", "include_live", "include_uploads", "grouped"});
        require(!cmd.contains("include_live") || cmd.at("include_live").is_boolean());
        require(!cmd.contains("include_uploads") || cmd.at("include_uploads").is_boolean());
        require(!cmd.contains("grouped") || cmd.at("grouped").is_boolean());
        const auto before = cmd.value("before", std::string{});
        const auto limit = number(cmd, "limit", 20, 100);
        require(limit && (before.empty() || sessionId(before)));
        const bool live = cmd.value("include_live", false) && g.value("AllowLive", true) && valid(g);
        const bool uploads = cmd.value("include_uploads", false) && valid(g);
        const auto end = before.empty() ? ":" : before;
        if (cmd.value("grouped", false)) {
            // Backfill can be older than an entire page of saved audio. Keep
            // its visibility and the saved cursor independent of one another.
            auto previews = before.empty() && (live || uploads)
                                ? recordingPage(base, ":", limit, live, uploads, RecordingRows::PreviewsOnly)
                                : Json::array();
            return {{"previews", std::move(previews)},
                    {"recordings", recordingPage(base, end, limit, false)}};
        }
        return recordingPage(base, end, limit, live, uploads);
    } else {
        only(cmd, {"session", "start"});
        const auto sid = str(cmd, "session");
        require(sessionId(sid));
        auto start = number(cmd, "start", 0, MaxAudio + 1);
        const auto path = base + sid;
        const auto rec = db.get(Sessions, path);
        require(!rec.is_null());
        const auto count = rec.at("files").get<uint32_t>();
        require(count >= 1 && count <= MaxAudio);
        for (auto i = start; i <= count + 1 && out.size() < 64; ++i) {
            if (i > count && !rec.at("marks").get<bool>())
                break;
            auto name = filename(i > count ? Marks : i);
            auto f = db.get(Files, path + "/" + name);
            require(f.at("committed") == true, "storage_error");
            out.push_back({{"file", name}, {"bytes", f.at("bytes")}, {"sha256", f.at("sha256")}});
        }
    }
    return out;
}

// A second phone must be paired to read the current random recording scope.
// The app confirms the on-screen code and requests AT+UP=T. Only a new
// authenticated HELLO for that grant can complete the short-lived link.
Json Store::linkPhone(const std::string &phone, const std::string &device, const Json &cmd) {
    const auto d = db.get(Devices, device);
    require(!d.is_null() && !abandoned(d), "unauthorized");
    auto linked = [&] {
        return Json{{"linked", true}, {"phone_count", db.phoneCount(device)}};
    };
    if (cmd.at("cmd") == "link_begin") {
        only(cmd, {"scope_id"});
        const auto scope = str(cmd, "scope_id");
        require(isHex(scope, 32));
        const auto handle = str(d, "Active");
        const auto grant = db.get(Grants, handle);
        require(!handle.empty() && valid(grant) && grant.at("scope_id") == scope, "unauthorized");
        if (db.linked(device, phone))
            return linked();
        require(db.phoneCount(device) < Database::MaxPhones, "phone_limit");
        auto current = linking_.find(device);
        require(current == linking_.end() || current->second.expires <= unixTime() ||
                current->second.phone == phone, "busy");
        LinkRequest req{phone, hex(randomBytes(16)), handle, unixTime() + 90};
        linking_[device] = req;
        return {{"linked", false}, {"ticket", req.ticket}};
    }
    only(cmd, {"ticket"});
    const auto it = linking_.find(device);
    require(it != linking_.end() && it->second.phone == phone &&
            it->second.ticket == str(cmd, "ticket") && it->second.expires > unixTime() &&
            d.at("Active") == it->second.handle && valid(db.get(Grants, it->second.handle)),
            "unauthorized");
    require(it->second.confirmed, "verification_pending");
    db.transaction([&] { db.link(device, phone); });
    linking_.erase(it);
    return linked();
}

Json Store::execute(const Json &cmd, const std::string &phone) {
    require(cmd.is_object() && cmd.at("v").is_number_unsigned() && cmd.at("v") == 1);
    const auto op = str(cmd, "cmd");
    require(isHex(phone, 64), "unauthorized");
    require(!cmd.contains("auth"));
    if (op.starts_with("mcp_"))
        return oauth.phone(cmd, phone, unixTime());
    // Factory firmware predates AT+UP? and cannot register a recorder yet.
    // The authenticated phone can fetch only the currently published image.
    if (op == "firmware_info" || op == "firmware_read")
        return firmware_.serve(config.firmware, cmd);
    if (op == "target") {
        require(cmd.size() == 2);
        return {{"account_id", phone},
                {"server", config.server},
                {"port", config.port},
                {"trust", "dtls12-psk-aes128ccm"},
                {"permission", "clip.upload"}};
    }
    const auto device = str(cmd, "device");
    require(isHex(device, 16));
    if (op == "link_begin" || op == "link_finish")
        return linkPhone(phone, device, cmd);
    if (op == "register") {
        // Reserving an offline recorder must never rotate or reveal its upload key.
        only(cmd, {});
        db.transaction([&] {
            if (!registration(phone, device).is_null())
                return;
            reserveSlot();
            db.link(device, phone);
            db.put(Devices, device, {{"Active", ""}, {"Pending", ""},
                                     {"ReservedUntil", unixTime() + 3600}});
        });
        return {{"registered", true}, {"device", device}};
    }
    if (op == "grant")
        return issue(phone, device, cmd);
    auto d = registration(phone, device);
    if (op == "grant_status") {
        only(cmd, {});
        auto info = status(d);
        if (!d.is_null() && d.contains("ReservedUntil")) {
            info["device"] = device;
            info["reserved_until"] = d.at("ReservedUntil");
        }
        info["linked_phones"] = d.is_null() ? Json::array() : db.linkedPhones(device, phone);
        info["phone_count"] = info.at("linked_phones").size();
        info["phone_limit"] = Database::MaxPhones;
        if (!d.is_null() && !d.contains("ReservedUntil")) {
            auto current = str(d, d.at("Active") != "" ? "Active" : "Pending");
            info["renewable"] = db.get(Grants, current).at("Issuer") == phone;
            if (info.at("renewable") && info.at("active")) {
                auto host = routeHost(oauth.authority);
                if (!host.empty())
                    info["route_host"] = host;
            }
        }
        return info;
    }
    if (op == "revoke") {
        only(cmd, {});
        bool released = false;
        if (!d.is_null()) {
            const auto prior = db.get(Grants, str(d, "Active"));
            db.transaction([&] {
                db.unlink(device, phone);
                released = db.phoneCount(device) == 0;
                if (released) {
                    for (auto name : {"Active", "Pending"})
                        if (d.at(name) != "")
                            db.erase(Grants, str(d, name));
                    db.erase(Devices, device);
                }
            });
            linking_.erase(device);
            if (released) {
                invalidate(str(d, "Active"));
                if (!prior.is_null())
                    LiveRecording::purge(*this, basePath(prior));
            }
        }
        return {{"revoked", true}, {"released", released}};
    }
    require(!d.is_null() && d.at("Active") != "", "denied");
    auto handle = str(d, "Active");
    auto g = db.get(Grants, handle);
    require(!g.is_null() && g.at("device") == device &&
                g.at("handle") == handle && g.at("PendingUntil") == 0,
            "denied");
    if (op == "grant_route") {
        only(cmd, {"scope_id", "nonce", "host"});
        const auto host = routeHost(oauth.authority), nonce = str(cmd, "nonce");
        require(isHex(nonce, 32));
        require(!host.empty() && cmd.at("host") == host && valid(g) &&
                    g.at("Issuer") == phone && cmd.at("scope_id") == g.at("scope_id"),
                "denied");
        // No new handle or PSK. The phone only relays the proof to the
        // current BLE connection, even when a recording is still pending.
        return {{"device", device}, {"scope_id", g.at("scope_id")}, {"host", host},
                {"proof", routeProof(nonce, host, unseal(config.master, str(g, "Sealed"),
                                                       associatedData(g)))}};
    }
    if (op == "list" || op == "receipts")
        return history(g, cmd);
    require(valid(g), "denied");
    if (op == "audio_info" || op == "audio_read") {
        auto sid = str(cmd, "session");
        require(sessionId(sid));
        require(cmd.at("scope_id") == g.at("scope_id"), "scope_changed");
        if (op == "audio_info")
            only(cmd, {"session", "scope_id"});
        else
            only(cmd, {"session", "scope_id", "offset", "length", "snapshot_bytes", "snapshot_id"});
        return playback.serve(db, basePath(g) + sid, cmd, g.value("AllowLive", true));
    }
    auto it = active_.find(handle);
    if (op == "live_set") {
        only(cmd, {"scope_id", "allowed"});
        require(cmd.at("allowed").is_boolean() && isHex(str(cmd, "scope_id"), 32));
        require(cmd.at("scope_id") == g.at("scope_id"), "scope_changed");
        const bool allow = cmd.at("allowed");
        g["AllowLive"] = allow;
        db.put(Grants, handle, g);
        if (it != active_.end())
            it->second->allowLive(allow);
        if (!allow)
            LiveRecording::purge(*this, basePath(g), true);
        return {{"allowed", allow}};
    }
    require(op == "live_status");
    only(cmd, {});
    Json st = it == active_.end() ? Live{}.status() : it->second->liveStatus();
    st["allowed"] = g.value("AllowLive", true);
    st["scope_id"] = g.at("scope_id");
    return st;
}

Json Store::command(Bytes request, const std::string &phone) {
    try {
        require(!request.empty() && request.size() <= 16384);
        return {{"v", 1}, {"ok", true}, {"data", execute(parseJson(request), phone)}};
    } catch (const RequestError &e) {
        return error(e.what());
    } catch (const Json::exception &) {
        return error("invalid_request");
    } catch (const std::exception &) {
        return error("storage_error");
    }
}
} // namespace clip
