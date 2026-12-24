// SPDX-License-Identifier: Apache-2.0
#include "storage/files.h"

#include <algorithm>
#include <array>
#include <cerrno>
#include <fcntl.h>
#include <memory>
#include <openssl/evp.h>
#include <sys/stat.h>
#include <unistd.h>
#include <utility>

namespace clip {
namespace {
void check(bool ok) {
    if (!ok)
        throw std::runtime_error("recording file operation failed");
}
void component(Bytes name) {
    check(!name.empty() && name != "." && name != ".." && name.find('/') == Bytes::npos &&
          name.find('\0') == Bytes::npos);
}
} // namespace

File::~File() {
    if (fd_ >= 0)
        ::close(fd_);
}
File::File(File &&other) noexcept : fd_(std::exchange(other.fd_, -1)) {}
File &File::operator=(File &&other) noexcept {
    if (this != &other) {
        if (fd_ >= 0)
            ::close(fd_);
        fd_ = std::exchange(other.fd_, -1);
    }
    return *this;
}
void File::sync() const { check(fsync(fd_) == 0); }
void File::close() {
    if (fd_ >= 0)
        check(::close(std::exchange(fd_, -1)) == 0);
}
size_t File::size() const {
    struct stat st{};
    check(fstat(fd_, &st) == 0 && S_ISREG(st.st_mode) && st.st_size >= 0 && st.st_nlink == 1);
    return static_cast<size_t>(st.st_size);
}
void File::resize(size_t length) const { check(ftruncate(fd_, length) == 0); }
void File::read(char *dst, size_t length, size_t offset) const {
    while (length) {
        auto n = pread(fd_, dst, length, offset);
        if (n < 0 && errno == EINTR)
            continue;
        check(n > 0);
        dst += n;
        length -= n;
        offset += n;
    }
}
std::string File::read(size_t length, size_t offset) const {
    std::string data(length, '\0');
    read(data.data(), length, offset);
    return data;
}
void File::write(Bytes data, size_t offset) const {
    while (!data.empty()) {
        auto n = pwrite(fd_, data.data(), data.size(), offset);
        if (n < 0 && errno == EINTR)
            continue;
        check(n > 0);
        data.remove_prefix(n);
        offset += n;
    }
}
bool File::matches(size_t length, Bytes digest) const {
    if (size() != length)
        return false;
    std::unique_ptr<EVP_MD_CTX, decltype(&EVP_MD_CTX_free)> ctx(EVP_MD_CTX_new(), EVP_MD_CTX_free);
    check(ctx && EVP_DigestInit_ex(ctx.get(), EVP_sha256(), nullptr) == 1);
    std::array<char, 64 * 1024> buf;
    for (size_t offset = 0; offset < length; offset += buf.size()) {
        auto n = std::min(buf.size(), length - offset);
        read(buf.data(), n, offset);
        check(EVP_DigestUpdate(ctx.get(), buf.data(), n) == 1);
    }
    unsigned char sum[32];
    check(EVP_DigestFinal_ex(ctx.get(), sum, nullptr) == 1);
    return hex(Bytes(reinterpret_cast<char *>(sum), sizeof(sum))) == digest;
}

Directory::Directory(const std::string &root, Bytes relative, bool create) {
    constexpr int flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC;
    fd_ = File(::open(root.c_str(), flags));
    check(fd_.fd() >= 0);
    while (!relative.empty()) {
        auto pos = relative.find('/');
        std::string name(relative.substr(0, pos));
        component(name);
        if (create) {
            if (mkdirat(fd_.fd(), name.c_str(), 0700) == 0)
                fd_.sync();
            else
                check(errno == EEXIST);
        }
        File next(openat(fd_.fd(), name.c_str(), flags));
        check(next.fd() >= 0);
        fd_ = std::move(next);
        if (pos == Bytes::npos)
            break;
        relative.remove_prefix(pos + 1);
    }
}
bool Directory::exists(const std::string &leaf) const {
    component(leaf);
    struct stat st{};
    if (fstatat(fd_.fd(), leaf.c_str(), &st, AT_SYMLINK_NOFOLLOW) == 0) {
        check(S_ISREG(st.st_mode) && st.st_nlink == 1);
        return true;
    }
    check(errno == ENOENT);
    return false;
}
File Directory::open(const std::string &leaf, bool write, bool exclusive) const {
    component(leaf);
    const int flags = (write ? O_CREAT | O_RDWR : O_RDONLY) | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK |
                      (exclusive ? O_EXCL : 0);
    File file(openat(fd_.fd(), leaf.c_str(), flags, 0600));
    file.size(); // Reject non-regular files and hard links before any I/O.
    return file;
}
void Directory::publish(const std::string &temp, const std::string &final) const {
    component(temp);
    component(final);
    check(renameat(fd_.fd(), temp.c_str(), fd_.fd(), final.c_str()) == 0);
    sync();
}
void Directory::remove(const std::string &leaf) const {
    component(leaf);
    check(unlinkat(fd_.fd(), leaf.c_str(), 0) == 0 || errno == ENOENT);
}
} // namespace clip
