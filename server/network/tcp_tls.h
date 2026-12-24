// SPDX-License-Identifier: Apache-2.0
#pragma once

#include "common/common.h"
#include "certificates/renewal.h"

#include <memory>
#include <openssl/ssl.h>

namespace clip {
// One TCP listener. The ClientHello chooses the protocol and isolates ACME
// validation before any application data is accepted.
class TcpTls {
  public:
    static constexpr Bytes Control = "clip-control/1";
    static constexpr Bytes Web = "http/1.1";
    static constexpr Bytes Validation = "acme-tls/1";

    TcpTls(const Settings &config, Bytes authority);
    TcpTls(const TcpTls &) = delete;
    TcpTls &operator=(const TcpTls &) = delete;
    SSL_CTX *get() const { return phone_.get(); }
    void startRenewal();
    static Bytes selected(SSL *ssl);

  private:
    using Context = std::unique_ptr<SSL_CTX, decltype(&SSL_CTX_free)>;
    Context phone_{nullptr, SSL_CTX_free}, web_{nullptr, SSL_CTX_free}, proof_{nullptr, SSL_CTX_free};
    std::string ip_, reverse_, proofFile_;
    std::unique_ptr<certificates::Renewal> renewal_;

    Context context();
    static int clientHello(SSL *, int *, void *);
    static int negotiate(SSL *, const unsigned char **, unsigned char *, const unsigned char *,
                         unsigned, void *);
    static int proofCertificate(SSL *, void *);
    static int serviceCertificate(SSL *, void *);
};
} // namespace clip
