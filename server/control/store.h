// SPDX-License-Identifier: Apache-2.0
#pragma once
#include "storage/database.h"
#include "mcp/oauth.h"
#include "playback/audio.h"
#include "playback/upload.h"
#include "firmware/firmware.h"
#include <map>

namespace clip {
class Receiver;
class Store {
  public:
    explicit Store(Settings config);
    Json command(Bytes request, const std::string &phone);
    std::string psk(const std::string &handle) const;
    // Only a verified DTLS HELLO can activate a pending grant.
    Json activate(const std::string &handle, Bytes device, Bytes scope, Receiver *receiver);
    void detach(const std::string &handle, Receiver *receiver);
    void verify() const;
    Database db;
    const Settings config;
    Playback playback;
    UploadPreviews previews;
    mcp::OAuth oauth;
    std::vector<std::string> linkedDevices(const std::string &phone) const;
    std::string recordingScope(const std::string &phone, const std::string &device,
                               bool *liveAllowed = nullptr) const;
    Json recordingPage(const std::string &base, const std::string &end, int limit, bool includeLive,
                       bool includeUploads = false, RecordingRows rows = RecordingRows::All) const;

  private:
    Firmware firmware_;
    struct LinkRequest {
        std::string phone, ticket, handle;
        int64_t expires;
        bool confirmed = false;
    };
    std::map<std::string, LinkRequest, std::less<>> linking_;
    Json linkPhone(const std::string &phone, const std::string &device, const Json &cmd);
    std::map<std::string, Receiver *> active_;
    void invalidate(const std::string &handle);
    bool abandoned(const Json &entry) const;
    Json registration(const std::string &phone, const std::string &device) const;
    void reserveSlot();
    bool valid(const Json &grant) const;
    Json execute(const Json &cmd, const std::string &phone);
    Json issue(const std::string &phone, const std::string &device, const Json &cmd);
    Json status(const Json &entry) const;
    Json history(const Json &grant, const Json &cmd) const;
};
std::string basePath(const Json &grant);
std::string filename(uint16_t index);
} // namespace clip
