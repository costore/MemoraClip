// SPDX-License-Identifier: Apache-2.0
#pragma once

#include "common/common.h"
#include <memory>
#include <openssl/ssl.h>

namespace clip::certificates {
using Key = std::unique_ptr<EVP_PKEY, decltype(&EVP_PKEY_free)>;
using Chain = std::shared_ptr<SSL_CTX>;

struct Identity {
    Chain chain;
    int64_t starts, expires;
    int64_t renewAt() const;
};

Key loadKey(Bytes pem);
Key newKey();
std::string exportKey(EVP_PKEY *key);
std::string url64(Bytes input);
Json accountJwk(EVP_PKEY *key);
std::string thumbprint(const Json &jwk);
std::string sign(EVP_PKEY *key, Bytes input);
std::string request(EVP_PKEY *key, const std::string &host);
Chain proof(const std::string &host, Bytes authorization);
Identity validate(const std::string &host, const std::string &roots, Bytes chain, EVP_PKEY *key,
                  bool allowExpired = false);
int install(SSL *ssl, const Chain &chain);
} // namespace clip::certificates
