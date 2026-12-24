/* Thin POSIX adapter. Only paths *inside* the private test directory. */
#pragma once
#include <assert.h>
#include <dirent.h>
#include <sys/stat.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define FS_O_CREATE O_CREAT
#define FS_O_READ O_RDONLY
#define FS_O_WRITE O_WRONLY
#define FS_O_TRUNC O_TRUNC

struct fs_file_t { int fd; };
extern const char *fault;

static inline const char *local_path(const char *path)
{
	assert(!strncmp(path, "/lfs/", 5));
	assert(path[5] && path[5] != '/' && !strstr(path, ".."));
	return path + 5;
}

static inline void fs_file_t_init(struct fs_file_t *file)
{
	file->fd = -1;
}

static inline int fs_open(struct fs_file_t *file, const char *path, int flags)
{
	if (!strcmp(fault, "blocked-marker") && strstr(path, "/00/00/07/clip.tag")) {
		return -EIO;
	}
	file->fd = open(local_path(path), flags, 0600);
	return file->fd < 0 ? -errno : 0;
}

static inline ssize_t fs_read(struct fs_file_t *file, void *buf, size_t size)
{
	return !strcmp(fault, "read_error") ? -EIO : read(file->fd, buf, size);
}

static inline ssize_t fs_write(struct fs_file_t *file, const void *buf, size_t size)
{
	return write(file->fd, buf, size - (!strcmp(fault, "short") && size > 0));
}

static inline int fs_sync(struct fs_file_t *file)
{
	return !strcmp(fault, "sync") ? -EIO : fsync(file->fd);
}

static inline int fs_close(struct fs_file_t *file)
{
	return close(file->fd);
}

static inline int fs_unlink(const char *path)
{
	if (!strcmp(fault, "unlink_error") && strstr(path, "/0002.opus")) {
		return -EIO;
	}
	int rc = unlink(local_path(path));

	if (!rc && !strcmp(fault, "unlink_powercut") && strstr(path, "/0002.opus")) {
		_exit(73);
	}
	return rc ? -errno : 0;
}

static inline int fs_rename(const char *from, const char *to)
{
	if (!strcmp(fault, "powercut")) {
		_exit(73);
	}
	return !strcmp(fault, "rename") ? -EIO : rename(local_path(from), local_path(to));
}

#define FS_SEEK_SET SEEK_SET
#define FS_DIR_ENTRY_FILE 1
#define FS_DIR_ENTRY_DIR 2
struct fs_dirent { int type; char name[256]; size_t size; };
struct fs_dir_t { DIR *handle; };
static inline void fs_dir_t_init(struct fs_dir_t *d) { d->handle = NULL; }

static inline int fs_mkdir(const char *dir)
{
	return mkdir(local_path(dir), 0700) == 0 ? 0 : -errno;
}

static inline int fs_opendir(struct fs_dir_t *d, const char *dir)
{
	d->handle = opendir(local_path(dir));
	return d->handle ? 0 : -errno;
}

static inline int fs_readdir(struct fs_dir_t *d, struct fs_dirent *e)
{
	if (!strcmp(fault, "readdir_error")) {
		return -EIO;
	}
	errno = 0;
	struct dirent *de = readdir(d->handle);

	if (!de) {
		e->name[0] = 0;
		return -errno;
	}
	struct stat st;

	if (fstatat(dirfd(d->handle), de->d_name, &st, AT_SYMLINK_NOFOLLOW)) {
		return -errno;
	}
	e->type = S_ISREG(st.st_mode) ? FS_DIR_ENTRY_FILE :
		  S_ISDIR(st.st_mode) ? FS_DIR_ENTRY_DIR : 0;
	e->size = st.st_size;
	assert(strlen(de->d_name) < sizeof(e->name));
	strcpy(e->name, de->d_name);
	return 0;
}

static inline int fs_closedir(struct fs_dir_t *d) { return closedir(d->handle); }

static inline int fs_stat(const char *path, struct fs_dirent *e)
{
	struct stat st;

	if (!strcmp(fault, "stat_error")) {
		return -EIO;
	}
	if (lstat(local_path(path), &st)) {
		return -errno;
	}
	e->type = S_ISREG(st.st_mode) ? FS_DIR_ENTRY_FILE : 0;
	e->size = st.st_size;
	return 0;
}

static inline int fs_seek(struct fs_file_t *file, off_t off, int whence)
{
	return lseek(file->fd, off, whence) < 0 ? -errno : 0;
}
