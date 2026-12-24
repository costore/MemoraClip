// SPDX-License-Identifier: Apache-2.0
#include "certificates/identity.h"

#include <algorithm>
#include <ctime>
#include <openssl/core_names.h>
#include <openssl/err.h>
#include <openssl/pem.h>
#include <openssl/x509v3.h>

namespace clip::certificates {
namespace {
template <auto Free, class T> auto own(T *value) {
    require(value != nullptr);
    return std::unique_ptr<T, decltype(Free)>(value, Free);
}

auto input(Bytes bytes) {
    require(!bytes.empty() && bytes.size() <= 128 * 1024);
    return own<BIO_free>(BIO_new_mem_buf(bytes.data(), static_cast<int>(bytes.size())));
}

std::string digest(Bytes content) {
    unsigned char sha[32];
    require(EVP_Digest(content.data(), content.size(), sha, nullptr, EVP_sha256(), nullptr) == 1);
    return {reinterpret_cast<char *>(sha), sizeof(sha)};
}

std::string integer(const BIGNUM *number) {
    unsigned char data[32];
    require(BN_bn2binpad(number, data, sizeof(data)) == 32);
    return {reinterpret_cast<char *>(data), sizeof(data)};
}

auto subject(const std::string &host) {
    return own<X509_EXTENSION_free>(X509V3_EXT_conf_nid(nullptr, nullptr, NID_subject_alt_name,
                                                        ("critical,DNS:" + host).c_str()));
}

int64_t epoch(const ASN1_TIME *time) {
    std::tm value{};
    require(ASN1_TIME_to_tm(time, &value) == 1);
    return timegm(&value);
}

Chain context() {
    auto *ctx = SSL_CTX_new(TLS_server_method());
    require(ctx);
    return Chain(ctx, SSL_CTX_free);
}
} // namespace

int64_t Identity::renewAt() const {
    const auto lifetime = expires - starts;
    return expires - lifetime / (lifetime < 10 * 86400 ? 2 : 3);
}

Key loadKey(Bytes pem) {
    auto stream = input(pem);
    auto noPassword = [](char *, int, int, void *) { return 0; };
    return own<EVP_PKEY_free>(PEM_read_bio_PrivateKey(stream.get(), nullptr, noPassword, nullptr));
}

Key newKey() {
    return own<EVP_PKEY_free>(EVP_PKEY_Q_keygen(nullptr, nullptr, "EC", "prime256v1"));
}

std::string exportKey(EVP_PKEY *key) {
    auto stream = own<BIO_free>(BIO_new(BIO_s_mem()));
    require(PEM_write_bio_PrivateKey(stream.get(), key, nullptr, nullptr, 0, nullptr, nullptr) ==
            1);
    char *data = nullptr;
    auto length = BIO_get_mem_data(stream.get(), &data);
    require(length > 0);
    return {data, static_cast<size_t>(length)};
}

std::string url64(Bytes input) {
    auto result = base64(input);
    while (!result.empty() && result.back() == '=')
        result.pop_back();
    std::replace(result.begin(), result.end(), '+', '-');
    std::replace(result.begin(), result.end(), '/', '_');
    return result;
}

Json accountJwk(EVP_PKEY *key) {
    char group[80];
    require(EVP_PKEY_is_a(key, "EC") &&
            EVP_PKEY_get_group_name(key, group, sizeof(group), nullptr) == 1 &&
            OBJ_txt2nid(group) == NID_X9_62_prime256v1);
    auto coordinate = [&](const char *field) {
        BIGNUM *value = nullptr;
        require(EVP_PKEY_get_bn_param(key, field, &value) == 1);
        return url64(integer(own<BN_free>(value).get()));
    };
    return {{"crv", "P-256"},
            {"kty", "EC"},
            {"x", coordinate(OSSL_PKEY_PARAM_EC_PUB_X)},
            {"y", coordinate(OSSL_PKEY_PARAM_EC_PUB_Y)}};
}

std::string thumbprint(const Json &jwk) {
    // RFC 7638. The JWK above contains only the required members. Json orders
    // object members lexicographically and dump() omits whitespace.
    return url64(digest(jwk.dump()));
}

std::string sign(EVP_PKEY *key, Bytes input) {
    auto md = own<EVP_MD_CTX_free>(EVP_MD_CTX_new());
    unsigned char der[128];
    size_t n = sizeof(der);
    require(EVP_DigestSignInit(md.get(), nullptr, EVP_sha256(), nullptr, key) == 1 &&
            EVP_DigestSign(md.get(), der, &n, reinterpret_cast<const unsigned char *>(input.data()),
                           input.size()) == 1);
    // JOSE uses two fixed-width big-endian integers, not the OpenSSL DER envelope.
    const unsigned char *p = der;
    auto sig = own<ECDSA_SIG_free>(d2i_ECDSA_SIG(nullptr, &p, n));
    return url64(integer(ECDSA_SIG_get0_r(sig.get())) + integer(ECDSA_SIG_get0_s(sig.get())));
}

std::string request(EVP_PKEY *key, const std::string &host) {
    auto csr = own<X509_REQ_free>(X509_REQ_new());
    auto san = subject(host);
    auto release = [](STACK_OF(X509_EXTENSION) *s) { sk_X509_EXTENSION_free(s); };
    std::unique_ptr<STACK_OF(X509_EXTENSION), decltype(release)> exts(sk_X509_EXTENSION_new_null(),
                                                                      release);
    require(exts && sk_X509_EXTENSION_push(exts.get(), san.get()) &&
            X509_REQ_set_version(csr.get(), 0) && X509_REQ_set_pubkey(csr.get(), key) &&
            X509_REQ_add_extensions(csr.get(), exts.get()) &&
            X509_REQ_sign(csr.get(), key, EVP_sha256()) > 0);
    int n = i2d_X509_REQ(csr.get(), nullptr);
    require(n > 0);
    std::string data(n, '\0');
    auto *p = reinterpret_cast<unsigned char *>(data.data());
    require(i2d_X509_REQ(csr.get(), &p) == n);
    return url64(data);
}

Chain proof(const std::string &host, Bytes authorization) {
    auto key = newKey();
    auto leaf = own<X509_free>(X509_new());
    auto *cert = leaf.get();
    auto san = subject(host);
    // RFC 8737: exactly one dNSName and an inner DER OCTET STRING containing
    // SHA-256(keyAuthorization). The disposable private key stays in memory.
    auto oid = own<ASN1_OBJECT_free>(OBJ_txt2obj("1.3.6.1.5.5.7.1.31", 1));
    auto octets = own<ASN1_OCTET_STRING_free>(ASN1_OCTET_STRING_new());
    const auto data = "\x04\x20" + digest(authorization);
    require(ASN1_OCTET_STRING_set(
        octets.get(), reinterpret_cast<const unsigned char *>(data.data()), data.size()));
    auto ext =
        own<X509_EXTENSION_free>(X509_EXTENSION_create_by_OBJ(nullptr, oid.get(), 1, octets.get()));
    auto *name = X509_get_subject_name(cert);
    require(X509_set_version(cert, 2) && ASN1_INTEGER_set(X509_get_serialNumber(cert), 1) &&
            X509_NAME_add_entry_by_txt(name, "CN", MBSTRING_ASC,
                                       reinterpret_cast<const unsigned char *>("ACME"), -1, -1,
                                       0) &&
            X509_set_issuer_name(cert, name) && X509_gmtime_adj(X509_getm_notBefore(cert), -300) &&
            X509_gmtime_adj(X509_getm_notAfter(cert), 900) && X509_set_pubkey(cert, key.get()) &&
            X509_add_ext(cert, san.get(), -1) && X509_add_ext(cert, ext.get(), -1) &&
            X509_sign(cert, key.get(), EVP_sha256()) > 0);
    auto result = context();
    require(SSL_CTX_use_cert_and_key(result.get(), cert, key.get(), nullptr, 1) == 1);
    return result;
}

Identity validate(const std::string &host, const std::string &roots, Bytes pem, EVP_PKEY *key,
                  bool allowExpired) {
    // Parse only a PEM certificate chain. No unrelated data from the CA may be
    // written alongside our private key, even on a successful HTTPS response.
    const auto ctx = context();
    int count = 0;
    while (true) {
        const auto begin = pem.find_first_not_of(" \t\r\n");
        if (begin == Bytes::npos)
            break;
        pem.remove_prefix(begin);
        constexpr Bytes end = "-----END CERTIFICATE-----";
        auto pos = pem.find(end);
        require(pem.starts_with("-----BEGIN CERTIFICATE-----") && pos != Bytes::npos &&
                ++count <= 8);
        auto stream = input(pem.substr(0, pos + end.size()));
        auto cert = own<X509_free>(PEM_read_bio_X509(stream.get(), nullptr, nullptr, nullptr));
        if (count == 1)
            require(SSL_CTX_use_certificate(ctx.get(), cert.get()) == 1);
        else
            require(SSL_CTX_add1_chain_cert(ctx.get(), cert.get()) == 1);
        pem.remove_prefix(pos + end.size());
    }
    auto *leaf = SSL_CTX_get0_certificate(ctx.get());
    require(leaf && SSL_CTX_use_PrivateKey(ctx.get(), key) == 1 &&
            SSL_CTX_check_private_key(ctx.get()) == 1 &&
            X509_check_host(leaf, host.c_str(), host.size(),
                            X509_CHECK_FLAG_NO_WILDCARDS | X509_CHECK_FLAG_NEVER_CHECK_SUBJECT,
                            nullptr) == 1);
    auto names = own<GENERAL_NAMES_free>(static_cast<GENERAL_NAMES *>(
        X509_get_ext_d2i(leaf, NID_subject_alt_name, nullptr, nullptr)));
    require(sk_GENERAL_NAME_num(names.get()) == 1 && X509_check_ca(leaf) == 0);
    const auto starts = epoch(X509_get0_notBefore(leaf));
    const auto expires = epoch(X509_get0_notAfter(leaf));
    require(starts <= unixTime() && expires > starts);
    auto store = own<X509_STORE_free>(X509_STORE_new());
    auto check = own<X509_STORE_CTX_free>(X509_STORE_CTX_new());
    STACK_OF(X509) *chain = nullptr;
    SSL_CTX_get0_chain_certs(ctx.get(), &chain);
    require(X509_STORE_load_file(store.get(), roots.c_str()) == 1 &&
            X509_STORE_CTX_init(check.get(), store.get(), leaf, chain) == 1 &&
            X509_STORE_CTX_set_purpose(check.get(), X509_PURPOSE_SSL_SERVER) == 1);
    // An offline host may boot after expiry. Verify the saved identity as of
    // its lifetime so it can answer ACME and immediately request a replacement.
    if (allowExpired && expires <= unixTime())
        X509_STORE_CTX_set_time(check.get(), 0, expires - 1);
    require(X509_verify_cert(check.get()) == 1);
    return {ctx, starts, expires};
}

int install(SSL *ssl, const Chain &chain) {
    if (!chain)
        return 0;
    STACK_OF(X509) *issuers = nullptr;
    SSL_CTX_get0_chain_certs(chain.get(), &issuers);
    return SSL_use_cert_and_key(ssl, SSL_CTX_get0_certificate(chain.get()),
                                SSL_CTX_get0_privatekey(chain.get()), issuers, 1) == 1;
}
} // namespace clip::certificates
