// SPDX-License-Identifier: Apache-2.0
#include "network/phone.h"

#include <memory>
#include <openssl/err.h>
#include <openssl/evp.h>
#include <openssl/x509.h>
#include <utility>

namespace clip {
Json PhoneSession::authenticate(Bytes frame, X509 *certificate) {
    try {
        const auto cmd = parseJson(frame);
        require(id_.empty() && cmd.is_object() && cmd.at("v").is_number_unsigned() && cmd.at("v") == 1);
        if (cmd.at("cmd") == "challenge") {
            require(cmd.size() == 2);
            challenge_ = hex(randomBytes(32));
            expires_ = unixTime() + 30;
            return {{"v", 1}, {"ok", true}, {"data", {{"nonce", challenge_}}}};
        }
        const auto nonce = std::exchange(challenge_, {});
        require(!nonce.empty() && expires_ > unixTime() && cmd.at("cmd") == "authenticate" &&
                cmd.size() == 4 && certificate);
        const auto key = unbase64(cmd.at("public_key").get<std::string>());
        const auto signature = unbase64(cmd.at("signature").get<std::string>());
        require(key.size() == 32 && signature.size() == 64);

        unsigned char digest[EVP_MAX_MD_SIZE];
        unsigned len = 0;
        require(X509_digest(certificate, EVP_sha256(), digest, &len) == 1 && len == 32);
        const auto message = "clip-control/1 phone " + nonce + " " +
                             hex(Bytes(reinterpret_cast<const char *>(digest), len));
        const auto raw = [](const std::string &s) {
            return reinterpret_cast<const unsigned char *>(s.data());
        };
        std::unique_ptr<EVP_PKEY, decltype(&EVP_PKEY_free)> pub(
            EVP_PKEY_new_raw_public_key(EVP_PKEY_ED25519, nullptr, raw(key), key.size()), EVP_PKEY_free);
        std::unique_ptr<EVP_MD_CTX, decltype(&EVP_MD_CTX_free)> ctx(EVP_MD_CTX_new(), EVP_MD_CTX_free);
        require(pub && ctx && EVP_DigestVerifyInit(ctx.get(), nullptr, nullptr, nullptr, pub.get()) == 1 &&
                EVP_DigestVerify(ctx.get(), raw(signature), signature.size(), raw(message),
                                 message.size()) == 1);
        id_ = hex(key);
        return {{"v", 1}, {"ok", true}, {"data", {{"phone_id", id_}}}};
    } catch (const std::exception &) {
        challenge_.clear();
        ERR_clear_error();
        return {{"v", 1}, {"ok", false}, {"error", "unauthorized"}};
    }
}
} // namespace clip
