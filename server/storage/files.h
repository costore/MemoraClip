// SPDX-License-Identifier: Apache-2.0
#pragma once
#include "common/common.h"

namespace clip {
// Paths are derived solely from validated Clip identifiers. Walk them from
// the storage root using openat so symlinks cannot redirect reads or writes.
class File {
  public:
    explicit File(int fd = -1) : fd_(fd) {}
    ~File();
    File(const File &) = delete;
    File &operator=(const File &) = delete;
    File(File &&other) noexcept;
    File &operator=(File &&other) noexcept;
    void sync() const;
    void close();
    size_t size() const;
    void resize(size_t bytes) const;
    void read(char *dst, size_t length, size_t offset) const;
    std::string read(size_t length, size_t offset = 0) const;
    void write(Bytes data, size_t offset) const;
    bool matches(size_t length, Bytes digest) const;
    int fd() const { return fd_; }

  private:
    int fd_;
};

class Directory {
  public:
    Directory(const std::string &root, Bytes relative, bool create);
    File open(const std::string &leaf, bool write = false, bool exclusive = false) const;
    bool exists(const std::string &leaf) const;
    void publish(const std::string &temp, const std::string &final) const;
    void remove(const std::string &leaf) const;
    void sync() const { fd_.sync(); }

  private:
    File fd_;
};
} // namespace clip
