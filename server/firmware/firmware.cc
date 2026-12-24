// SPDX-License-Identifier: Apache-2.0
#include "firmware/firmware.h"

#include <regex>

namespace clip {
// A local publisher verifies the MCUboot signature and atomically switches
// current.json. Never open a client-supplied path or mix two releases.
void Firmware::refresh(const std::string &dir) {
    require(!dir.empty(), "firmware_unavailable");
    try {
        Json info = parseJson(readPrivate(dir + "/current.json", 4096, true));
        if (info == metadata_ && !image_.empty())
            return;
        static const std::regex version(R"([0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,5})");
        std::string digest = info.at("sha256");
        require(info.size() == 6 && info.at("board") == "clip/nrf5340/cpuapp" &&
                std::regex_match(info.at("version").get<std::string>(), version) &&
                (info.at("channel") == "test" || info.at("channel") == "stable") &&
                info.at("hardware_verified").is_boolean() && isHex(digest, 64) &&
                info.at("bytes").is_number_unsigned());
        auto bin = readPrivate(dir + "/" + digest + ".bin", 950272, true);
        require(bin.size() > 848 && info.at("bytes") == bin.size() && sha256(bin) == digest);
        metadata_ = std::move(info);
        image_ = std::move(bin);
    } catch (const std::exception &) {
        throw RequestError("firmware_unavailable");
    }
}

Json Firmware::serve(const std::string &dir, const Json &request) {
    const bool read = request.at("cmd") == "firmware_read";
    require(request.size() == (read ? 4 : 2));
    refresh(dir);
    if (!read)
        return metadata_;
    require(isHex(request.at("sha256").get<std::string>(), 64) &&
            request.at("offset").is_number_unsigned());
    require(request.at("sha256") == metadata_.at("sha256"), "firmware_changed");
    uint64_t offset = request.at("offset");
    require(offset < image_.size());
    return {{"offset", offset}, {"base64", base64(Bytes(image_).substr(offset, 49152))}};
}
} // namespace clip
