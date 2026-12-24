// SPDX-License-Identifier: Apache-2.0
#pragma once
#include "storage/database.h"

#include <condition_variable>
#include <deque>
#include <mutex>
#include <set>
#include <thread>

namespace clip {
std::string waveHeader(uint32_t pcm, int channels);
// A worker receives immutable, committed manifests. It never uses the event
// loop's SQLite connection and never participates in the durable upload ACK.
class Playback {
  public:
    explicit Playback(const std::string &root);
    ~Playback();
    void prepare(const Database &db, const std::string &session);
    Json serve(Database &db, const std::string &session, const Json &request,
               bool liveAllowed = false);

  private:
    struct Task {
        std::string session;
        std::vector<Json> files;
    };
    std::string root_;
    std::mutex mutex_;
    std::condition_variable wake_;
    std::deque<Task> todo_;
    std::set<std::string> pending_, failed_;
    std::jthread worker_;
    void run(std::stop_token stop);
    void convert(const Task &task, std::stop_token stop);
    void trim();
    std::string path(const std::string &session) const;
};
} // namespace clip
