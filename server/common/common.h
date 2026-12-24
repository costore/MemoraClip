// SPDX-License-Identifier: Apache-2.0
#pragma once

#include <cstdint>
#include <stdexcept>
#include <string>
#include <string_view>
#include <nlohmann/json.hpp>

namespace clip {
using Json = nlohmann::json;
using Bytes = std::string_view;

struct RenewalConfig {
    std::string account, state;
    // Only the loopback test executable overrides these values.
    std::string directory = "https://acme-v02.api.letsencrypt.org/directory";
    std::string roots = "/etc/ssl/certs/ca-certificates.crt";
};

struct Settings {
    std::string server, root, master, firmware;
    std::string tlsHost = "0.0.0.0", udpHost = "0.0.0.0", cert, tlsKey;
    std::string mcpOrigin, mcpCert, mcpKey;
    RenewalConfig renewal;
    uint16_t port = 443, tlsPort = 8443;
    static constexpr int MaxGrantSeconds = 365 * 86400;
    int64_t ttl = MaxGrantSeconds;
    int maxDevices = 100;
    static Settings environment();
};

struct RequestError : std::runtime_error {
    using std::runtime_error::runtime_error;
};
void require(bool condition, const char *reason = "invalid_request");
int64_t unixTime();
int64_t unixMillis();
bool isHex(Bytes text, size_t count);
bool sessionId(Bytes text);
std::string readPrivate(const std::string &path, size_t limit, bool restricted);
Json parseJson(Bytes text);
std::string randomBytes(size_t count);
std::string hex(Bytes input);
std::string base64(Bytes input);
std::string unbase64(Bytes input);
std::string sha256(Bytes input);
// AES-256-GCM envelope for stored DTLS keys.
std::string seal(Bytes master, Bytes key, Bytes aad);
std::string unseal(Bytes master, Bytes encoded, Bytes aad);
} // namespace clip
