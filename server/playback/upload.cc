// SPDX-License-Identifier: Apache-2.0
#include "playback/upload.h"
#include "control/store.h"
#include "playback/decoder.h"
#include "storage/files.h"

#include <algorithm>
#include <tuple>

namespace clip {
namespace {
constexpr size_t Header = 44;
// Limit a turn of the worker even for highly compressed silence.
constexpr size_t ReadSize = 32 * 1024, PcmBatch = 128 * 1024;
} // namespace

class UploadDecoder {
  public:
    UploadDecoder(std::string path, std::string token)
        : path(std::move(path)), token_(std::move(token)) {}
    const std::string path;

    // Return true if another bounded turn is needed to reach the target.
    bool advance(Database &db, const std::string &root, uint16_t index, uint32_t end) {
        const auto row = db.get(Uploads, path);
        if (part_ > index || !active(db, row))
            return false;
        Directory dir(root, path, false);
        if (!decoder_) {
            auto file = db.get(Files, path + "/" + filename(0));
            if (file.is_null() || !file.at("committed").get<bool>())
                return false;
            auto manifest = dir.open(filename(0));
            const auto n = manifest.size();
            require(n > 0 && n <= 4096 && n == file.at("bytes"));
            auto bytes = manifest.read(n);
            require(file.at("sha256") == sha256(bytes));
            auto json = parseJson(bytes);
            require(json.at("id") == path.substr(path.rfind('/') + 1) &&
                    json.at("recording") == false &&
                    (json.at("channels") == 1 || json.at("channels") == 2) &&
                    json.at("files").is_number_unsigned() && json.at("files") > 0 &&
                    json.at("files") <= 9999);
            channels_ = json.at("channels").get<int>();
            parts_ = json.at("files").get<uint16_t>();
            decoder_ = std::make_unique<RecordingDecoder>(channels_);
        }
        require(index <= parts_);
        const auto name = filename(part_);
        auto meta = db.get(Files, path + "/" + name);
        if (meta.is_null())
            return false;
        const bool complete = meta.at("committed");
        if (part_ < index && !complete)
            return false;
        const auto total = meta.at("bytes").get<uint32_t>();
        // A .part file is preallocated. Its length says nothing about holes.
        const auto limit = complete ? total : end;
        require(limit <= total && total <= (64U << 20));
        if (offset_ == total && complete && part_ < index) {
            ++part_;
            offset_ = 0;
            return true;
        }
        if (offset_ >= limit)
            return false;
        // COMMIT can rename the file between the manifest read and open.
        auto open = [&]() {
            if (!complete) {
                try {
                    return dir.open(name + ".part");
                } catch (const std::exception &) {
                }
            }
            return dir.open(name);
        };
        auto src = open();
        require(src.size() == total);
        auto data = src.read(std::min<size_t>(ReadSize, limit - offset_), offset_);
        Bytes packets(data);
        std::string pcm;
        while (!packets.empty() && pcm.size() < PcmBatch) {
            if (!decoder_->decode(packets, pcm))
                break;
        }
        const auto consumed = data.size() - packets.size();
        if (!consumed)
            return false;
        const bool more = pcm.size() >= PcmBatch || offset_ + data.size() < limit;
        offset_ += consumed;
        sourceBytes_ += consumed;
        pcmBytes_ += pcm.size();
        require(pcmBytes_ + Header <= UINT32_MAX);
        if (row.at("pcm_bytes").get<uint64_t>() < pcmBytes_)
            publish(db, dir, pcm);
        return more || (part_ < index && offset_ == total);
    }

  private:
    std::string token_;
    std::unique_ptr<RecordingDecoder> decoder_;
    int channels_ = 0;
    uint16_t part_ = 1, parts_ = 0;
    size_t offset_ = 0, sourceBytes_ = 0, pcmBytes_ = 0;

    bool active(const Database &db, const Json &row) const {
        return !row.is_null() && !row.contains("retired_at_ms") && row.at("snapshot_id") == token_ &&
               db.get(Sessions, path).is_null();
    }

    void publish(Database &db, const Directory &dir, Bytes pcm) {
        // Reconnects replay the prefix to restore Opus state. Never rewrite
        // samples that an open player can still read under this snapshot ID.
        db.transaction([&] {
            auto row = db.get(Uploads, path);
            if (!active(db, row))
                return;
            const auto prior = row.at("pcm_bytes").get<size_t>();
            if (prior >= pcmBytes_)
                return;
            require(pcmBytes_ - prior <= pcm.size());
            auto out = dir.open("upload.wav", true);
            require(!prior || out.size() >= Header + prior);
            out.write(pcm.substr(pcm.size() - (pcmBytes_ - prior)), Header + prior);
            out.write(waveHeader(pcmBytes_, channels_), 0);
            row.update({{"pcm_bytes", pcmBytes_},
                        {"audio_bytes", sourceBytes_},
                        {"channels", channels_},
                        {"updated_at_ms", unixMillis()}});
            db.put(Uploads, path, row);
        });
    }
};

UploadPreviews::UploadPreviews(const std::string &root)
    : root_(root), worker_([this](std::stop_token stop) { run(stop); }) {}

UploadPreviews::~UploadPreviews() {
    {
        std::lock_guard lock(mutex_);
        worker_.request_stop();
    }
    wake_.notify_all();
}

std::shared_ptr<UploadDecoder> UploadPreviews::begin(Database &db, const std::string &path,
                                                     bool reset) {
    std::string token;
    db.transaction([&] {
        if (!db.get(Sessions, path).is_null())
            return;
        Directory dir(root_, path, false);
        auto row = db.get(Uploads, path);
        if (reset || row.is_null() ||
            (row.at("pcm_bytes") != 0 &&
             (!dir.exists("upload.wav") ||
              dir.open("upload.wav").size() < Header + row.at("pcm_bytes").get<uint64_t>()))) {
            dir.remove("upload.wav");
            row = {{"session", path.substr(path.rfind('/') + 1)},
                   {"snapshot_id", hex(randomBytes(12))},
                   {"pcm_bytes", 0},
                   {"audio_bytes", 0},
                   {"channels", 1}};
        }
        token = row.at("snapshot_id");
        row["updated_at_ms"] = unixMillis();
        db.put(Uploads, path, row);
    });
    if (token.empty())
        return {};
    return std::make_shared<UploadDecoder>(path, token);
}

void UploadPreviews::extend(const std::shared_ptr<UploadDecoder> &decoder, uint16_t index,
                            uint32_t end) {
    std::lock_guard lock(mutex_);
    for (auto &job : queue_) {
        if (job.decoder->path != decoder->path)
            continue;
        if (job.decoder != decoder || std::tie(job.index, job.end) < std::tie(index, end))
            job = {decoder, index, end};
        return;
    }
    if (queue_.size() < 128) {
        queue_.push_back({decoder, index, end});
        wake_.notify_one();
    }
}

void UploadPreviews::run(std::stop_token stop) {
    std::unique_ptr<Database> db;
    while (!stop.stop_requested()) {
        Work job;
        {
            std::unique_lock lock(mutex_);
            wake_.wait(lock, [&] { return stop.stop_requested() || !queue_.empty(); });
            if (stop.stop_requested())
                return;
            job = std::move(queue_.front());
            queue_.pop_front();
        }
        try {
            if (!db)
                db = std::make_unique<Database>(root_);
            if (job.decoder->advance(*db, root_, job.index, job.end)) {
                // Yield to other recorders. A newer request for this session
                // already contains all the remaining contiguous data.
                std::lock_guard lock(mutex_);
                if (std::none_of(queue_.begin(), queue_.end(), [&](const auto &next) {
                        return next.decoder->path == job.decoder->path;
                    }))
                    queue_.push_back(std::move(job));
            }
        } catch (const std::exception &) {
            // Previews are provisional. Never affect the file or session ACK.
        }
    }
}
} // namespace clip
