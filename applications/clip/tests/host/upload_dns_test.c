/* SPDX-License-Identifier: Apache-2.0 */
#include "upload_route.h"
#include <arpa/inet.h>
#include <assert.h>
#include <errno.h>
#include <netdb.h>
#include <stdio.h>
#include <string.h>

static int lookups, released;
static const char *expected = "clip.costore.cc";
static bool fail, stopped, interrupt;
static struct sockaddr_in first, last;
static struct addrinfo answers[2];

static int udp_lookup(const char *name, const char *service, const struct addrinfo *hints,
		      struct addrinfo **out)
{
	assert(!strcmp(name, expected) && !service);
	assert(hints->ai_family == AF_INET && hints->ai_socktype == SOCK_DGRAM);
	assert(hints->ai_protocol == IPPROTO_UDP);
	lookups++;
	if (fail) {
		return EAI_AGAIN;
	}
	answers[0] = (struct addrinfo){.ai_family = AF_INET, .ai_addrlen = sizeof(first),
		.ai_addr = (struct sockaddr *)&first, .ai_next = &answers[1]};
	answers[1] = (struct addrinfo){.ai_family = AF_INET, .ai_addrlen = sizeof(last),
		.ai_addr = (struct sockaddr *)&last};
	*out = answers;
	stopped = interrupt;
	return 0;
}

static void udp_freeaddrinfo(struct addrinfo *result)
{
	assert(result == answers);
	released++;
}

static bool cancelled(void) { return stopped; }
#define udp_pton inet_pton
#define udp_addrinfo addrinfo
#include "upload_dns.inc"

int main(void)
{
	struct sockaddr_in dst = {0};
	const char *host = "clip.costore.cc";

	first.sin_addr.s_addr = inet_addr("192.168.1.1");
	last.sin_addr.s_addr = inet_addr("192.0.2.10");
	assert(!prepare_peer(&dst, host, 443, false, cancelled));
	assert(dst.sin_addr.s_addr == last.sin_addr.s_addr && dst.sin_port == htons(443));
	last.sin_addr.s_addr = inet_addr("192.0.2.11");
	assert(!prepare_peer(&dst, host, 443, false, cancelled));
	assert(dst.sin_addr.s_addr == last.sin_addr.s_addr && lookups == 2 && released == 2);
	fail = true;
	assert(prepare_peer(&dst, host, 443, false, cancelled) == -EADDRNOTAVAIL);
	assert(!dst.sin_addr.s_addr);
	fail = false;
	last.sin_addr.s_addr = inet_addr("127.0.0.1");
	assert(prepare_peer(&dst, host, 443, false, cancelled) == -EADDRNOTAVAIL);
	assert(!dst.sin_addr.s_addr && lookups == 4 && released == 3);
	assert(!prepare_peer(&dst, host, 443, true, cancelled));
	assert(!dst.sin_addr.s_addr && lookups == 4);
	assert(prepare_peer(&dst, "bad..test", 443, false, cancelled) == -EINVAL);
	assert(!prepare_peer(&dst, "192.0.2.30", 7443, false, cancelled));
	assert(dst.sin_addr.s_addr == inet_addr("192.0.2.30") && lookups == 4);
	last.sin_addr.s_addr = inet_addr("192.0.2.12");
	expected = "new.example.test";
	assert(!prepare_peer(&dst, expected, 8443, false, cancelled));
	assert(dst.sin_addr.s_addr == last.sin_addr.s_addr && dst.sin_port == htons(8443));
	assert(!prepare_peer(&dst, expected, 8443, true, cancelled));
	assert(!dst.sin_addr.s_addr && lookups == 5);
	fail = true;
	assert(prepare_peer(&dst, expected, 8443, false, cancelled) == -EADDRNOTAVAIL);
	assert(!dst.sin_addr.s_addr);
	fail = false;
	expected = "second.example.test";
	last.sin_addr.s_addr = inet_addr("192.0.2.13");
	assert(!prepare_peer(&dst, expected, 443, false, cancelled));
	assert(dst.sin_addr.s_addr == last.sin_addr.s_addr && lookups == 7);
	interrupt = true;
	assert(prepare_peer(&dst, expected, 443, false, cancelled) == -ECANCELED);
	assert(prepare_peer(&dst, expected, 443, false, cancelled) == -ECANCELED);
	assert(lookups == 8 && released == 6);
	puts("DNS: fresh Wi-Fi route, portal rejection, no stale IP, phone delegation, cancellation PASS");
}
