// SPDX-License-Identifier: Apache-2.0
#include "storage/marks.h"
#include "storage/files.h"

namespace clip {
namespace {
constexpr size_t Header = 6, Entry = 4;
uint32_t le16(Bytes bytes) {
    return uint8_t(bytes[0]) | (uint32_t(uint8_t(bytes[1])) << 8);
}
} // namespace

bool validMarks(Bytes data) {
    return data.size() >= Header && data.starts_with("BMRK") &&
           data.size() == Header + Entry * le16(data.substr(4));
}

std::vector<uint32_t> readMarks(const std::string &root, Bytes session) {
    std::string data;
    try {
        Directory dir(root, session, false);
        if (!dir.exists("marks.bin"))
            return {};
        auto file = dir.open("marks.bin");
        const auto n = file.size();
        if (n < Header || n > Header + Entry * MaxMarks)
            return {};
        data = file.read(n);
    } catch (const std::runtime_error &) {
        // A missing directory or an unreadable optional file must not hide the recording.
        return {};
    }
    if (!validMarks(data))
        return {};
    std::vector<uint32_t> seconds;
    auto entries = Bytes(data).substr(Header);
    seconds.reserve(entries.size() / Entry);
    while (!entries.empty()) {
        seconds.push_back(le16(entries) | (le16(entries.substr(2)) << 16));
        entries.remove_prefix(Entry);
    }
    return seconds;
}
} // namespace clip
