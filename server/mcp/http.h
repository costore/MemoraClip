// SPDX-License-Identifier: Apache-2.0
#pragma once
#include "mcp/oauth.h"
#include "mcp/recordings.h"

#include <http_parser.h>
#include <optional>

namespace clip::mcp {
struct Stream {
    std::string bearer;
    Audio audio;
    uint64_t offset, end;
};
struct Response {
    int status;
    std::string body, type;
    Params headers;
    std::optional<Stream> stream;
    explicit Response(int code, std::string bytes = {}, std::string mime = "application/json")
        : status(code), body(std::move(bytes)), type(std::move(mime)) {}
    std::string wire() const;
};

// A request owns its parser. No pipelining, upgrades or shared cookie jar.
class Request {
  public:
    Request();
    Request(const Request &) = delete;
    Request &operator=(const Request &) = delete;
    bool feed(Bytes input);
    const std::string &header(Bytes name) const;
    Response dispatch(Store &store) const;
    void diagnose(const Store &store, const Response &response) const noexcept;
    std::string method, target, body;

  private:
    http_parser parser_{};
    Params headers_;
    std::string key_, value_;
    bool inValue_ = false, complete_ = false;
    size_t received_ = 0;
    int commitHeader();
};

Response oauthRequest(Store &store, const Request &req);
Response mcpRequest(Store &store, const Request &req);
Params decodeForm(Bytes raw);
std::string encode(Bytes value);
} // namespace clip::mcp
