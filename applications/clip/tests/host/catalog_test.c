/* SPDX-License-Identifier: Apache-2.0 */
#include <stdarg.h>
#include "storage.h"
#define STORAGE_BASE_PATH "/lfs/SD/REC"

const char *fault = "";
static bool sd_mounted = true;
static int countdown = -1;

static bool transfer_catalog_cancelled(void)
{
	return countdown >= 0 && countdown-- == 0;
}

static bool session_is_live(const char *sid)
{
	(void)sid;
	return false;
}

static void settle_interrupted_session(const char *sid, const struct storage_session_info *s)
{
	(void)sid;
	(void)s;
	assert(!"catalog reads must never rewrite metadata");
}

#include "catalog.inc"

int main(int argc, char **argv)
{
	char ids[5][16];
	struct storage_session_info info;

	assert(argc == 5);
	assert(storage_session_page("", ids, 5) == 5);
	assert(!strcmp(ids[0], argv[1]) && !strcmp(ids[4], argv[2]));
	for (int i = 1; i < 5; i++) {
		assert(strcmp(ids[i-1], ids[i]) > 0);
	}
	assert(storage_session_page(argv[2], ids, 5) == 5 && !strcmp(ids[3], argv[3]));
	assert(storage_session_page(argv[4], ids, 5) == 0);
	assert(storage_session_page("../", ids, 5) < 0);
	assert(storage_session_page("", ids, STORAGE_SESSION_PAGE_MAX + 1) < 0);
	assert(storage_inspect_session(argv[1], &info) == 0);
	assert(info.duration_sec == 25 && info.file_count == 1 && info.total_bytes == 4);
	assert(!info.upload_ready);
	countdown = 37;
	assert(storage_session_page("", ids, 5) == -EBUSY);
	countdown = 0;
	assert(storage_inspect_session(argv[1], &info) == -EBUSY);
	fault = "readdir_error";
	assert(storage_session_page("", ids, 5) == -EIO);
	assert(storage_inspect_session(argv[1], &info) == -EIO);
	fault = "stat_error";
	assert(storage_session_page("", ids, 5) == -EIO);
	fault = "read_error";
	assert(storage_inspect_session(argv[1], &info) == -EIO);
	return 0;
}
