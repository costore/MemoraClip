// SPDX-License-Identifier: Apache-2.0
#pragma once
#include "common/common.h"

#include <map>

namespace clip {
class Store;
namespace mcp {
using Params = std::map<std::string, std::string, std::less<>>;
inline constexpr Bytes Scope = "recordings.read";
inline constexpr Bytes Client = "clip-chatgpt";
inline constexpr Bytes Redirect = "https://chatgpt.com/connector_platform_oauth_redirect";

struct Pairing {
    std::string browser, ticket, code;
};
struct RedirectResult {
    bool ready = false, denied = false;
    std::string state, code, ticket, display, redirect;
};

// Runs entirely on the libhv event loop. Browser cookies and QR tickets are
// independent capabilities. Neither one alone can grant access to recordings.
class OAuth {
  public:
    explicit OAuth(Store &store);
    Pairing begin(const Params &params, int64_t now);
    RedirectResult poll(const std::string &browser, int64_t now);
    Json phone(const Json &cmd, const std::string &phone, int64_t now);
    Json exchange(const Params &params, int64_t now);
    std::string bearer(const std::string &token, int64_t now) const;
    void revoke(const std::string &token);
    const std::string origin, resource, authority;
    bool acceptsHost(Bytes value) const;

  private:
    Store &store_;
    const std::string pluginRedirect_;
    struct Pending {
        std::string ticket, display, state, challenge, phone, redirect;
        int64_t expires;
        enum Decision { Waiting, Allow, Deny } decision = Waiting;
    };
    struct Grant {
        std::string phone, challenge, redirect;
        int64_t expires;
    };
    std::map<std::string, Pending> pending_;
    std::map<std::string, Grant> grants_;
    void purge(int64_t now);
    void disconnect(const std::string &phone);
    Json issue(const std::string &id, Json grant, int64_t now);
};
} // namespace mcp
} // namespace clip
