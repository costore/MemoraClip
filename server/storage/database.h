// SPDX-License-Identifier: Apache-2.0
#pragma once
#include "common/common.h"

#include <functional>
#include <sqlite3.h>

namespace clip {
inline constexpr Bytes Devices = "device-v2", Grants = "grant-v2", Files = "file-v1",
                       Sessions = "session-v1", LiveSessions = "live-v1", Uploads = "upload-v1";
enum class RecordingRows { All, PreviewsOnly };
class Database {
  public:
    explicit Database(const std::string &root);
    ~Database();
    Database(const Database &) = delete;
    Database &operator=(const Database &) = delete;
    Json get(Bytes bucket, Bytes key) const;
    void put(Bytes bucket, Bytes key, const Json &data);
    void erase(Bytes bucket, Bytes key);
    static constexpr int MaxPhones = 5;
    int phoneCount(Bytes device) const;
    std::vector<std::string> devicesForPhone(Bytes phone) const;
    Json linkedPhones(Bytes device, Bytes phone) const;
    bool linked(Bytes device, Bytes phone) const;
    void link(Bytes device, Bytes phone);
    void unlink(Bytes device, Bytes phone);
    void unlinkAll(Bytes device);
    void transaction(const std::function<void()> &work);
    using Row = std::function<void(Bytes, const Json &)>;
    void scan(Bytes bucket, Bytes first, Bytes end, const Row &row, int descendingLimit = 0) const;
    void all(Bytes bucket, const Row &row) const { scan(bucket, "", "\x7f", row); }
    void check() const;
    // Visit newest first. Return false after the last visible row on this page.
    void scanRecordings(Bytes first, Bytes end, bool includeLive, bool includeUploads, RecordingRows rows,
                        const std::function<bool(Bytes, Json, bool)> &visit) const;

  private:
    sqlite3 *db_ = nullptr;
    void exec(const char *sql) const;
};
} // namespace clip
