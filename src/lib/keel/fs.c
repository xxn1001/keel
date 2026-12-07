#define _GNU_SOURCE
#include "fs.h"
#include "proc.h"

#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <linux/fs.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/sysmacros.h>
#include <time.h>
#include <unistd.h>

void keel_sleep_ms(unsigned ms)
{
    struct timespec ts;

    ts.tv_sec = ms / 1000;
    ts.tv_nsec = (long)(ms % 1000) * 1000000L;
    while (nanosleep(&ts, &ts) < 0 && errno == EINTR)
        ;
}

int keel_path_exists(const char *path)
{
    return access(path, F_OK) == 0;
}

unsigned long long keel_path_size(const char *path)
{
    struct stat st;

    if (stat(path, &st) < 0)
        return 0;
    return (unsigned long long)st.st_size;
}

static int same_device(const char *path, dev_t dev)
{
    char resolved[PATH_MAX];
    char link[PATH_MAX + 64];
    char path_sys[PATH_MAX];
    char dev_sys[PATH_MAX];
    const char *use;
    const char *base;
    size_t len;

    use = realpath(path, resolved) != NULL ? resolved : path;
    base = strrchr(use, '/');
    base = base == NULL ? use : base + 1;
    snprintf(link, sizeof(link), "/sys/class/block/%s", base);
    if (realpath(link, path_sys) == NULL)
        return 0;
    snprintf(link, sizeof(link), "/sys/dev/block/%u:%u", major(dev), minor(dev));
    if (realpath(link, dev_sys) == NULL)
        return 0;
    len = strlen(path_sys);
    return strcmp(path_sys, dev_sys) == 0 ||
           (strncmp(path_sys, dev_sys, len) == 0 && dev_sys[len] == '/');
}

int keel_path_is_mounted(const char *path)
{
    struct stat st;
    struct stat source_st;
    FILE *fp;
    char line[4096];
    char resolved[PATH_MAX];
    char mount_point[PATH_MAX];
    char source[PATH_MAX];
    const char *use;
    const char *mountinfo;
    int mounted = 0;

    if (stat(path, &st) < 0)
        return 0;
    use = realpath(path, resolved) != NULL ? resolved : path;
    mountinfo = getenv("KEEL_MOUNTINFO");
    if (mountinfo == NULL || *mountinfo == '\0')
        mountinfo = "/proc/self/mountinfo";
    fp = fopen(mountinfo, "r");
    if (fp == NULL)
        return 1;
    while (fgets(line, sizeof(line), fp) != NULL) {
        unsigned maj, min;
        char *sep;

        /*
         * The mount point is field 5. Compare it for every file type so a
         * regular-file test LV can be marked mounted.
         */
        if (sscanf(line, "%*d %*d %u:%u %*s %4095s", &maj, &min,
                   mount_point) == 3 &&
            strcmp(mount_point, use) == 0) {
            mounted = 1;
            break;
        }
        if (!S_ISBLK(st.st_mode))
            continue;

        if (sscanf(line, "%*d %*d %u:%u", &maj, &min) == 2 &&
            same_device(path, makedev(maj, min))) {
            mounted = 1;
            break;
        }

        /*
         * btrfs reports an anonymous major:minor in mountinfo, so the
         * device-number check above cannot see it. The superblock source
         * still names the backing block device.
         */
        sep = strstr(line, " - ");
        if (sep == NULL)
            continue;
        if (sscanf(sep + 3, "%*s %4095s", source) != 1 ||
            source[0] != '/')
            continue;
        if (stat(source, &source_st) < 0 || !S_ISBLK(source_st.st_mode))
            continue;
        if (same_device(path, source_st.st_rdev)) {
            mounted = 1;
            break;
        }
    }
    fclose(fp);
    return mounted;
}

int keel_path_is_partition(const char *path)
{
    char resolved[PATH_MAX];
    char link[PATH_MAX + 64];
    const char *use;
    const char *base;

    use = realpath(path, resolved) != NULL ? resolved : path;
    base = strrchr(use, '/');
    base = base == NULL ? use : base + 1;
    snprintf(link, sizeof(link), "/sys/class/block/%s/partition", base);
    return access(link, F_OK) == 0;
}

int keel_path_device_size(const char *path, unsigned long long *size)
{
    struct stat st;

    if (stat(path, &st) < 0)
        return -1;
    if (S_ISREG(st.st_mode)) {
        *size = (unsigned long long)st.st_size;
        return 0;
    }
    if (S_ISBLK(st.st_mode)) {
        int fd = open(path, O_RDONLY);

        if (fd < 0)
            return -1;
        if (ioctl(fd, BLKGETSIZE64, size) < 0) {
            close(fd);
            return -1;
        }
        close(fd);
        return 0;
    }
    return -1;
}

int keel_path_sector_size(const char *path, unsigned *size)
{
    struct stat st;
    int fd;
    int value;

    if (stat(path, &st) < 0)
        return -1;
    if (S_ISREG(st.st_mode)) {
        *size = 512;
        return 0;
    }
    if (!S_ISBLK(st.st_mode))
        return -1;
    fd = open(path, O_RDONLY);
    if (fd < 0)
        return -1;
    if (ioctl(fd, BLKSSZGET, &value) < 0) {
        close(fd);
        return -1;
    }
    close(fd);
    *size = (unsigned)value;
    return 0;
}

int keel_path_belongs_to(const char *path, const char *disk)
{
    struct stat st;

    if (stat(path, &st) < 0 || !S_ISBLK(st.st_mode))
        return 0;
    return same_device(disk, st.st_rdev);
}

int keel_path_has_partition_table(const char *path)
{
    unsigned char buf[4096];
    ssize_t n;
    int fd = open(path, O_RDONLY);

    if (fd < 0)
        return -1;
    n = pread(fd, buf, sizeof(buf), 0);
    if (n < 0) {
        int saved = errno;

        close(fd);
        errno = saved;
        return -1;
    }
    close(fd);
    if (n < 512)
        return 0;
    if (buf[510] == 0x55 && buf[511] == 0xaa)
        return 1;
    if (n >= 520 && memcmp(buf + 512, "EFI PART", 8) == 0)
        return 1;
    return 0;
}

int keel_wait_for_path(const char *path, unsigned timeout)
{
    time_t deadline = time(NULL) + (time_t)timeout;

    while (!keel_path_exists(path)) {
        if (time(NULL) >= deadline)
            return 0;
        keel_sleep_ms(250);
    }
    return 1;
}

int keel_mkdir_p(const char *path, mode_t mode)
{
    char *copy = strdup(path);
    char *p;
    int rc = 0;

    if (copy == NULL)
        return -1;
    for (p = copy + 1; *p != '\0'; p++) {
        if (*p != '/')
            continue;
        *p = '\0';
        if (mkdir(copy, mode) < 0 && errno != EEXIST) {
            rc = -1;
            break;
        }
        *p = '/';
    }
    if (rc == 0 && mkdir(copy, mode) < 0 && errno != EEXIST)
        rc = -1;
    free(copy);
    return rc;
}

static int write_all(int fd, const char *buf, size_t len)
{
    size_t done = 0;

    while (done < len) {
        ssize_t n = write(fd, buf + done, len - done);

        if (n < 0) {
            if (errno == EINTR)
                continue;
            return -1;
        }
        done += (size_t)n;
    }
    return 0;
}

int keel_write_image(const char *source, const char *target,
                     unsigned long long *written)
{
    unsigned long long source_size = keel_path_size(source);
    unsigned long long target_size = 0;
    unsigned long long total = 0;
    char *buf;
    int in;
    int out;
    int rc = 0;
    const size_t chunk = 1024U * 1024U;

    in = open(source, O_RDONLY);
    if (in < 0) {
        keel_err("cannot open %s: %s", source, strerror(errno));
        return -1;
    }
    out = open(target, O_WRONLY | O_SYNC);
    if (out < 0) {
        keel_err("cannot open %s: %s", target, strerror(errno));
        close(in);
        return -1;
    }
    if (keel_path_device_size(target, &target_size) < 0) {
        keel_err("cannot size %s: %s", target, strerror(errno));
        close(in);
        close(out);
        return -1;
    }
    if (source_size == 0) {
        keel_err("%s is empty", source);
        close(in);
        close(out);
        return -1;
    }
    if (source_size > target_size) {
        keel_err("%s does not fit in %s", source, target);
        close(in);
        close(out);
        return -1;
    }
    buf = malloc(chunk);
    if (buf == NULL) {
        keel_err("out of memory");
        close(in);
        close(out);
        return -1;
    }
    for (;;) {
        ssize_t n = read(in, buf, chunk);

        if (n < 0) {
            if (errno == EINTR)
                continue;
            keel_err("read %s: %s", source, strerror(errno));
            rc = -1;
            break;
        }
        if (n == 0)
            break;
        total += (unsigned long long)n;
        if (write_all(out, buf, (size_t)n) < 0) {
            keel_err("write %s: %s", target, strerror(errno));
            rc = -1;
            break;
        }
    }
    free(buf);
    if (rc == 0 && total != source_size) {
        keel_err("%s changed size while reading (%llu != %llu)", source,
                 total, source_size);
        rc = -1;
    }
    if (rc == 0 && fsync(out) < 0) {
        keel_err("fsync %s: %s", target, strerror(errno));
        rc = -1;
    }
    if (close(out) < 0 && rc == 0) {
        keel_err("close %s: %s", target, strerror(errno));
        rc = -1;
    }
    close(in);
    if (rc == 0) {
        keel_log("write: %s -> %s (%llu bytes)", source, target, source_size);
        if (written != NULL)
            *written += source_size;
    }
    return rc;
}
