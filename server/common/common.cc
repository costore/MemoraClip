// SPDX-License-Identifier: Apache-2.0
#include "common/common.h"

#include <algorithm>
#include <arpa/inet.h>
#include <charconv>
#include <chrono>
#include <fcntl.h>
#include <memory>
#include <openssl/evp.h>
#include <openssl/rand.h>
#include <set>
#include <sys/stat.h>
#include <unistd.h>

namespace clip {
namespace {
using namespace std::chrono;
std::string setting(const char *name, std::string fallback = {}) {
    const char *v = std::getenv(name);
    if (v && *v)
        return v;
    if (fallback.empty())
        throw std::runtime_error(std::string("missing ") + name);
    return fallback;
}
int positive(Bytes s, int max) {
    int result = 0;
    const auto [p, ec] = std::from_chars(s.data(), s.data() + s.size(), result);
    if (ec != std::errc() || p != s.end() || result < 1 || result > max)
        throw std::runtime_error("invalid numeric setting");
    return result;
}
void address(const std::string &s, bool target) {
    in_addr addr{};
    if (inet_pton(AF_INET, s.c_str(), &addr) != 1 ||
        (target && (ntohl(addr.s_addr) >> 24 == 127 || ntohl(addr.s_addr) >> 24 == 0)) ||
        ntohl(addr.s_addr) >> 24 >= 224)
        throw std::runtime_error("invalid IPv4 setting");
}
const unsigned char *bytes(Bytes b) { return reinterpret_cast<const unsigned char *>(b.data()); }
unsigned char *output(std::string &s) { return reinterpret_cast<unsigned char *>(s.data()); }
void crypto(bool ok) {
    if (!ok)
        throw std::runtime_error("cryptographic operation failed");
}
} // namespace

Settings Settings::environment() {
    Settings config;
    if (const auto *identifier = std::getenv("CLIP_SERVER_IPV4"); identifier && *identifier) {
        config.server = identifier;
        address(config.server, true);
    }
    config.port = positive(setting("CLIP_UDP_PORT"), 65535);
    config.udpHost = setting("CLIP_UDP_BIND", "0.0.0.0");
    auto tls = setting("CLIP_TLS_LISTEN");
    auto split = tls.find(':');
    if (split == std::string::npos)
        throw std::runtime_error("invalid CLIP_TLS_LISTEN");
    config.tlsPort = positive(tls.substr(split + 1), 65535);
    if (split != 0)
        config.tlsHost = tls.substr(0, split);
    address(config.tlsHost, false);
    address(config.udpHost, false);
    config.maxDevices = positive(setting("CLIP_MAX_DEVICES", "100"), INT32_MAX);
    auto ttl = setting("CLIP_GRANT_TTL", std::to_string(config.ttl) + "s");
    int unit = ttl.back() == 'h' ? 3600 : ttl.back() == 'm' ? 60 : ttl.back() == 's' ? 1 : 0;
    ttl.pop_back();
    config.ttl = int64_t(positive(ttl, MaxGrantSeconds)) * unit;
    if (config.ttl < 60 || config.ttl > MaxGrantSeconds)
        throw std::runtime_error("invalid CLIP_GRANT_TTL");
    config.root = setting("CLIP_DATA_DIR");
    if (auto *dir = std::getenv("CLIP_FIRMWARE_DIR"))
        config.firmware = dir;
    if (auto *origin = std::getenv("CLIP_MCP_ORIGIN"); origin && *origin) {
        config.mcpOrigin = origin;
        config.mcpCert = setting("CLIP_MCP_CERT_FILE");
        config.mcpKey = setting("CLIP_MCP_KEY_FILE");
    }
    require(!config.server.empty() || !config.mcpOrigin.empty());
    config.cert = setting("CLIP_CERT_FILE", config.mcpCert);
    config.tlsKey = setting("CLIP_TLS_KEY_FILE", config.mcpKey);
    if (std::getenv("CLIP_ACME_ACCOUNT_FILE") || std::getenv("CLIP_ACME_DIR")) {
        require(!config.mcpOrigin.empty());
        config.renewal.account = setting("CLIP_ACME_ACCOUNT_FILE");
        config.renewal.state = setting("CLIP_ACME_DIR");
    }
    config.master = readPrivate(setting("CLIP_MASTER_FILE"), 32, false);
    if (config.master.size() != 32)
        throw std::runtime_error("invalid storage key");
    return config;
}

void require(bool ok, const char *reason) {
    if (!ok)
        throw RequestError(reason);
}

int64_t unixMillis() {
    return duration_cast<milliseconds>(system_clock::now().time_since_epoch()).count();
}
int64_t unixTime() { return unixMillis() / 1000; }

bool isHex(Bytes text, size_t n) {
    return text.size() == n && text.find_first_not_of("0123456789abcdef") == Bytes::npos;
}
bool sessionId(Bytes text) {
    return text.size() == 14 && text.find_first_not_of("0123456789") == Bytes::npos;
}

std::string readPrivate(const std::string &path, size_t limit, bool restricted) {
    const int fd = open(path.c_str(), O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW);
    struct stat st{};
    if (fd < 0 || fstat(fd, &st) || !S_ISREG(st.st_mode) || (restricted && (st.st_mode & 0022)) ||
        st.st_size < 1 || static_cast<uint64_t>(st.st_size) > limit) {
        if (fd >= 0)
            close(fd);
        throw std::runtime_error("invalid private file");
    }
    std::string data(st.st_size, '\0');
    ssize_t n = read(fd, data.data(), data.size());
    close(fd);
    if (n != st.st_size)
        throw std::runtime_error("incomplete private file");
    return data;
}

// Never accept a second spelling of a field through duplicate JSON keys.
// Bound nesting before the parser constructs a deep object tree.
Json parseJson(Bytes text) {
    std::vector<std::set<std::string>> fields;
    return Json::parse(text, [&](int depth, Json::parse_event_t event, Json &item) {
        require(depth < 24);
        if (event == Json::parse_event_t::object_start)
            fields.emplace_back();
        if (event == Json::parse_event_t::key)
            require(fields.back().insert(item.get<std::string>()).second);
        if (event == Json::parse_event_t::object_end)
            fields.pop_back();
        return true;
    });
}
std::string randomBytes(size_t count) {
    std::string s(count, '\0');
    crypto(RAND_bytes(output(s), static_cast<int>(count)) == 1);
    return s;
}
std::string hex(Bytes input) {
    constexpr char digits[] = "0123456789abcdef";
    std::string text;
    text.reserve(input.size() * 2);
    for (unsigned char c : input) {
        text += digits[c >> 4];
        text += digits[c & 15];
    }
    return text;
}
std::string base64(Bytes input) {
    std::string s(4 * ((input.size() + 2) / 3) + 1, '\0');
    int n = EVP_EncodeBlock(output(s), bytes(input), static_cast<int>(input.size()));
    crypto(n >= 0);
    s.resize(n);
    return s;
}
std::string unbase64(Bytes input) {
    crypto(!input.empty() && input.size() % 4 == 0 && input.size() <= (1U << 20));
    std::string s(input.size() / 4 * 3, '\0');
    int n = EVP_DecodeBlock(output(s), bytes(input), static_cast<int>(input.size()));
    crypto(n >= 3);
    s.resize(n - (input.back() == '=') - (input[input.size() - 2] == '='));
    crypto(base64(s) == input);
    return s;
}
std::string sha256(Bytes input) {
    std::string digest(32, '\0');
    crypto(EVP_Digest(input.data(), input.size(), output(digest), nullptr, EVP_sha256(), nullptr) == 1);
    return hex(digest);
}

std::string seal(Bytes master, Bytes key, Bytes aad) {
    crypto(master.size() == 32 && key.size() == 32);
    std::unique_ptr<EVP_CIPHER_CTX, decltype(&EVP_CIPHER_CTX_free)> ctx(EVP_CIPHER_CTX_new(),
                                                                        EVP_CIPHER_CTX_free);
    std::string buf = randomBytes(12);
    buf.resize(12 + 32 + 16);
    auto *data = output(buf);
    int n = 0;
    crypto(ctx && EVP_EncryptInit_ex(ctx.get(), EVP_aes_256_gcm(), nullptr, bytes(master), data) == 1 &&
           EVP_EncryptUpdate(ctx.get(), nullptr, &n, bytes(aad), aad.size()) == 1 &&
           EVP_EncryptUpdate(ctx.get(), data + 12, &n, bytes(key), 32) == 1 && n == 32 &&
           EVP_EncryptFinal_ex(ctx.get(), data + 44, &n) == 1 && n == 0 &&
           EVP_CIPHER_CTX_ctrl(ctx.get(), EVP_CTRL_GCM_GET_TAG, 16, data + 44) == 1);
    return base64(buf);
}

std::string unseal(Bytes master, Bytes encoded, Bytes aad) {
    auto buf = unbase64(encoded);
    crypto(master.size() == 32 && buf.size() == 60);
    std::unique_ptr<EVP_CIPHER_CTX, decltype(&EVP_CIPHER_CTX_free)> ctx(EVP_CIPHER_CTX_new(),
                                                                        EVP_CIPHER_CTX_free);
    std::string key(32, '\0');
    int n = 0;
    crypto(ctx &&
           EVP_DecryptInit_ex(ctx.get(), EVP_aes_256_gcm(), nullptr, bytes(master), bytes(buf)) == 1 &&
           EVP_DecryptUpdate(ctx.get(), nullptr, &n, bytes(aad), aad.size()) == 1 &&
           EVP_DecryptUpdate(ctx.get(), output(key), &n, bytes(buf) + 12, 32) == 1 && n == 32 &&
           EVP_CIPHER_CTX_ctrl(ctx.get(), EVP_CTRL_GCM_SET_TAG, 16, output(buf) + 44) == 1 &&
           EVP_DecryptFinal_ex(ctx.get(), output(key) + 32, &n) == 1 && n == 0);
    return key;
}
} // namespace clip
