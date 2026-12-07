#define _GNU_SOURCE
#include <keel/fs.h>
#include <keel/proc.h>
#include "merge.h"

#include <errno.h>
#include <fcntl.h>
#include <getopt.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <unistd.h>

#define DEFAULT_ESP "/mnt/esp"
#define DEFAULT_STATE_DIR "/mnt/data/lib/keel"
#define DEFAULT_EFIVARS "/sys/firmware/efi/efivars"
#define DEFAULT_SYSTEM_DIR "/dev/system"
#define UKI_TRIES 10

#define MERGE_OLD_MNT "/mnt/old"
#define MERGE_NEW_MNT "/mnt/new"
#define MERGE_LIVE_MNT "/mnt/etc"
#define MERGE_OLD_ETC MERGE_OLD_MNT "/usr/etc"

static const char *const payload_files[] = {
    "rootfs.erofs",
    "keel-a.efi",
    "keel-b.efi",
    "manifest.txt",
};

struct ctx {
    const char *payload;
    const char *esp;
    const char *state_dir;
    char active;
    char target;
    int dry_run;
    int no_switch;
    unsigned timeout;
    char boot_ok_path[PATH_MAX];
    char root_path[PATH_MAX];
    char active_root[PATH_MAX];
    char payload_rootfs[PATH_MAX];
    char payload_uki[PATH_MAX];
    char uki_path[PATH_MAX];
    unsigned long long rootfs_size;
    unsigned long long uki_size;
};

static void usage(FILE *out)
{
    fprintf(out,
            "usage: %s stage --payload <dir> [--active a|b] "
            "[--state-dir <dir>]\n"
            "       [--esp <dir>] [--dry-run] [--no-switch] "
            "[--timeout <sec>]\n"
            "       %s etc-merge --old <dir> --new <dir> --live <dir>\n"
            "       [--conflicts <dir>] [--log <file>] [--state-dir <dir>]\n"
            "       [--dry-run]\n"
            "\n"
            "  stage:\n"
            "  --payload directory with rootfs.erofs, keel-a.efi, "
            "keel-b.efi, manifest.txt\n"
            "  --active  slot the system booted from: a or b "
            "(default: boot-ok)\n"
            "  --state-dir directory with boot-ok (default " DEFAULT_STATE_DIR
            ")\n"
            "  --esp     ESP mount point (default " DEFAULT_ESP ")\n"
            "  --dry-run print the plan and exit without writing\n"
            "  --no-switch write root and UKI without bootctl set-oneshot\n"
            "  --timeout seconds to wait for bootctl (default 60)\n"
            "\n"
            "  etc-merge:\n"
            "  --old     old baseline directory (missing or unreadable: "
            "skip)\n"
            "  --new     new baseline directory\n"
            "  --live    live configuration directory\n"
            "  --conflicts conflict directory (default <state-dir>/"
            "etc-conflicts)\n"
            "  --log     merge log (default <state-dir>/merge.log)\n"
            "  --state-dir directory for the log and conflicts (default "
            DEFAULT_STATE_DIR ")\n"
            "  --dry-run print the merge plan without writing\n",
            keel_progname(), keel_progname());
}

static void build_paths(struct ctx *ctx)
{
    const char *system_dir = getenv("KEEL_SYSTEM_DIR");

    if (system_dir == NULL || *system_dir == '\0')
        system_dir = DEFAULT_SYSTEM_DIR;
    snprintf(ctx->root_path, sizeof(ctx->root_path), "%s/root_%c",
             system_dir, ctx->target);
    snprintf(ctx->active_root, sizeof(ctx->active_root), "%s/root_%c",
             system_dir, ctx->active);
    snprintf(ctx->payload_rootfs, sizeof(ctx->payload_rootfs),
             "%s/rootfs.erofs", ctx->payload);
    snprintf(ctx->payload_uki, sizeof(ctx->payload_uki), "%s/keel-%c.efi",
             ctx->payload, ctx->target);
    snprintf(ctx->uki_path, sizeof(ctx->uki_path),
             "%s/EFI/Linux/keel-%c+%d.efi", ctx->esp, ctx->target,
             UKI_TRIES);
}

static int parse_timeout(const char *text, unsigned *timeout)
{
    const char *p;
    char *end;
    unsigned long value;

    if (*text == '\0')
        return -1;
    for (p = text; *p != '\0'; p++) {
        if (*p < '0' || *p > '9')
            return -1;
    }
    errno = 0;
    value = strtoul(text, &end, 10);
    if (errno != 0 || *end != '\0' || value < 1 || value > 86400)
        return -1;
    *timeout = (unsigned)value;
    return 0;
}

static int active_from_boot_ok(struct ctx *ctx)
{
    char line[PATH_MAX];
    char *token;
    char *save = NULL;
    char slot = '\0';
    FILE *fp;

    snprintf(ctx->boot_ok_path, sizeof(ctx->boot_ok_path), "%s/boot-ok",
             ctx->state_dir);
    fp = fopen(ctx->boot_ok_path, "r");
    if (fp == NULL)
        goto fail;
    if (fgets(line, sizeof(line), fp) == NULL) {
        fclose(fp);
        goto fail;
    }
    fclose(fp);
    for (token = strtok_r(line, " \t\r\n", &save); token != NULL;
         token = strtok_r(NULL, " \t\r\n", &save)) {
        char value;

        if (strcmp(token, "slot=a") == 0)
            value = 'a';
        else if (strcmp(token, "slot=b") == 0)
            value = 'b';
        else
            continue;
        if (slot != '\0')
            goto fail;
        slot = value;
    }
    if (slot == '\0')
        goto fail;
    ctx->active = slot;
    return 0;
fail:
    keel_err("cannot determine the active slot: give --active or make %s "
             "readable", ctx->boot_ok_path);
    return -1;
}

static int resolve_active(struct ctx *ctx)
{
    return ctx->active != '\0' ? 0 : active_from_boot_ok(ctx);
}

static int check_magic(const char *path, off_t offset,
                       const unsigned char *magic, size_t len)
{
    unsigned char buf[8];
    int fd;
    ssize_t n;

    if (len > sizeof(buf))
        return -1;
    fd = open(path, O_RDONLY);
    if (fd < 0)
        return -1;
    n = pread(fd, buf, len, offset);
    close(fd);
    if (n != (ssize_t)len)
        return -1;
    return memcmp(buf, magic, len) == 0 ? 0 : -1;
}

static int validate_payload(struct ctx *ctx)
{
    static const unsigned char erofs_magic[] = { 0xe2, 0xe1, 0xf5, 0xe0 };
    static const unsigned char pe_magic[] = { 'M', 'Z' };
    size_t i;

    for (i = 0; i < sizeof(payload_files) / sizeof(payload_files[0]); i++) {
        char path[PATH_MAX];
        struct stat st;

        snprintf(path, sizeof(path), "%s/%s", ctx->payload,
                 payload_files[i]);
        if (stat(path, &st) < 0 || !S_ISREG(st.st_mode)) {
            keel_err("payload is missing %s: %s", payload_files[i],
                     ctx->payload);
            return 2;
        }
    }
    if (check_magic(ctx->payload_rootfs, 1024, erofs_magic,
                    sizeof(erofs_magic)) < 0) {
        keel_err("not a usable image: %s", ctx->payload_rootfs);
        return 2;
    }
    for (i = 0; i < 2; i++) {
        char path[PATH_MAX];

        snprintf(path, sizeof(path), "%s/keel-%c.efi", ctx->payload,
                 i == 0 ? 'a' : 'b');
        if (check_magic(path, 0, pe_magic, sizeof(pe_magic)) < 0) {
            keel_err("not a usable image: %s", path);
            return 2;
        }
    }
    return 0;
}

static int same_storage(const char *a, const char *b)
{
    struct stat sa;
    struct stat sb;

    if (stat(a, &sa) < 0 || stat(b, &sb) < 0)
        return 0;
    if (S_ISBLK(sa.st_mode) || S_ISBLK(sb.st_mode))
        return S_ISBLK(sa.st_mode) && S_ISBLK(sb.st_mode) &&
               sa.st_rdev == sb.st_rdev;
    return sa.st_dev == sb.st_dev && sa.st_ino == sb.st_ino;
}

static int validate_target(struct ctx *ctx)
{
    unsigned long long lv_size;

    if (same_storage(ctx->active_root, ctx->root_path)) {
        keel_err("target LV aliases the active slot: %s", ctx->root_path);
        return 3;
    }
    if (access(ctx->root_path, F_OK) < 0) {
        keel_err("target LV is missing: %s", ctx->root_path);
        return 3;
    }
    if (access(ctx->root_path, W_OK) < 0) {
        keel_err("target LV is not writable: %s", ctx->root_path);
        return 3;
    }
    if (keel_path_is_mounted(ctx->root_path)) {
        keel_err("target LV is mounted: %s", ctx->root_path);
        return 3;
    }
    if (keel_path_device_size(ctx->root_path, &lv_size) < 0) {
        keel_err("cannot read target LV size: %s", ctx->root_path);
        return 3;
    }
    if (ctx->rootfs_size > lv_size) {
        keel_err("rootfs.erofs does not fit in %s", ctx->root_path);
        return 2;
    }
    return 0;
}

static int validate_esp(struct ctx *ctx)
{
    struct stat st;
    struct statvfs vfs;
    unsigned long long free_bytes;

    if (stat(ctx->esp, &st) < 0 || !S_ISDIR(st.st_mode)) {
        keel_err("ESP directory is missing: %s", ctx->esp);
        return 3;
    }
    if (access(ctx->esp, W_OK) < 0) {
        keel_err("ESP is not writable: %s", ctx->esp);
        return 3;
    }
    if (statvfs(ctx->esp, &vfs) < 0) {
        keel_err("cannot read ESP free space: %s", ctx->esp);
        return 3;
    }
    free_bytes = (unsigned long long)vfs.f_bavail * vfs.f_frsize;
    if (free_bytes < ctx->uki_size) {
        keel_err("ESP has %llu bytes, need %llu: %s", free_bytes,
                 ctx->uki_size, ctx->esp);
        return 2;
    }
    return 0;
}

static int sync_dir(const char *path)
{
    int fd = open(path, O_RDONLY | O_DIRECTORY);
    int rc;

    if (fd < 0) {
        keel_err("cannot open %s: %s", path, strerror(errno));
        return -1;
    }
    rc = fsync(fd);
    if (rc < 0)
        keel_err("fsync %s: %s", path, strerror(errno));
    close(fd);
    return rc < 0 ? -1 : 0;
}

static int write_uki(struct ctx *ctx)
{
    char dir[PATH_MAX];
    char efi_dir[PATH_MAX];
    char tmp[PATH_MAX];
    int fd;

    snprintf(dir, sizeof(dir), "%s/EFI/Linux", ctx->esp);
    if (keel_mkdir_p(dir, 0755) < 0) {
        keel_err("cannot create %s: %s", dir, strerror(errno));
        return -1;
    }
    if (snprintf(tmp, sizeof(tmp), "%s.tmp", ctx->uki_path) >=
        (int)sizeof(tmp)) {
        keel_err("path is too long: %s", ctx->uki_path);
        return -1;
    }
    fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd < 0) {
        keel_err("cannot create %s: %s", tmp, strerror(errno));
        return -1;
    }
    if (ftruncate(fd, (off_t)ctx->uki_size) < 0) {
        keel_err("cannot size %s: %s", tmp, strerror(errno));
        close(fd);
        unlink(tmp);
        return -1;
    }
    if (close(fd) < 0) {
        keel_err("close %s: %s", tmp, strerror(errno));
        unlink(tmp);
        return -1;
    }
    if (keel_write_image(ctx->payload_uki, tmp, NULL) != 0) {
        unlink(tmp);
        return -1;
    }
    if (rename(tmp, ctx->uki_path) < 0) {
        keel_err("cannot rename %s to %s: %s", tmp, ctx->uki_path,
                 strerror(errno));
        unlink(tmp);
        return -1;
    }
    snprintf(efi_dir, sizeof(efi_dir), "%s/EFI", ctx->esp);
    if (sync_dir(dir) < 0 || sync_dir(efi_dir) < 0 ||
        sync_dir(ctx->esp) < 0)
        return -1;
    keel_log("write: %s -> %s (%llu bytes)", ctx->payload_uki,
             ctx->uki_path, ctx->uki_size);
    return 0;
}

static int switch_oneshot(struct ctx *ctx)
{
    const char *efivars = getenv("KEEL_EFIVARS");
    char esp_option[PATH_MAX + 16];
    char entry[64];
    char *argv[] = { "bootctl", esp_option, "set-oneshot", entry, NULL };
    int rc;

    if (snprintf(esp_option, sizeof(esp_option), "--esp-path=%s", ctx->esp) >=
        (int)sizeof(esp_option)) {
        keel_err("ESP path is too long: %s", ctx->esp);
        return -1;
    }
    snprintf(entry, sizeof(entry), "keel-%c+%d.efi", ctx->target, UKI_TRIES);
    if (ctx->dry_run) {
        keel_print_argv("plan", argv);
        return 0;
    }
    if (efivars == NULL || *efivars == '\0')
        efivars = DEFAULT_EFIVARS;
    if (!keel_path_is_mounted(efivars)) {
        keel_err("efivarfs is not mounted: %s", efivars);
        return -1;
    }
    keel_print_argv("exec", argv);
    rc = keel_run_timeout(argv, ctx->timeout);
    if (rc != 0) {
        keel_err("bootctl set-oneshot failed with status %d", rc);
        return -1;
    }
    keel_log("switch: oneshot keel-%c+%d.efi", ctx->target, UKI_TRIES);
    return 0;
}

struct mount_point {
    int active;
    char target[PATH_MAX];
};

static int path_join(char *out, size_t size, const char *base,
                     const char *name)
{
    int n;

    n = snprintf(out, size, "%s/%s", base, name);
    if (n < 0 || (size_t)n >= size)
        return -1;
    return 0;
}

static int etc_merge_main(int argc, char **argv)
{
    static const struct option options[] = {
        { "old", required_argument, NULL, 'o' },
        { "new", required_argument, NULL, 'w' },
        { "live", required_argument, NULL, 'l' },
        { "conflicts", required_argument, NULL, 'c' },
        { "log", required_argument, NULL, 'g' },
        { "state-dir", required_argument, NULL, 's' },
        { "dry-run", no_argument, NULL, 'n' },
        { "help", no_argument, NULL, 'h' },
        { NULL, 0, NULL, 0 },
    };
    const char *state_dir = DEFAULT_STATE_DIR;
    const char *old_dir = NULL;
    const char *new_dir = NULL;
    const char *live_dir = NULL;
    const char *conflicts = NULL;
    const char *log_path = NULL;
    char conflicts_buf[PATH_MAX];
    char log_buf[PATH_MAX];
    int dry_run = 0;
    int opt;

    opterr = 0;
    while ((opt = getopt_long(argc, argv, "", options, NULL)) != -1) {
        switch (opt) {
        case 'o':
            old_dir = optarg;
            break;
        case 'w':
            new_dir = optarg;
            break;
        case 'l':
            live_dir = optarg;
            break;
        case 'c':
            conflicts = optarg;
            break;
        case 'g':
            log_path = optarg;
            break;
        case 's':
            state_dir = optarg;
            break;
        case 'n':
            dry_run = 1;
            break;
        case 'h':
            usage(stdout);
            return 0;
        default:
            usage(stderr);
            return 2;
        }
    }
    if (optind != argc || old_dir == NULL || new_dir == NULL ||
        live_dir == NULL) {
        usage(stderr);
        return 2;
    }
    if (conflicts == NULL) {
        if (path_join(conflicts_buf, sizeof(conflicts_buf), state_dir,
                      "etc-conflicts") < 0) {
            keel_err("etc-merge: conflicts path is too long");
            return 2;
        }
        conflicts = conflicts_buf;
    }
    if (log_path == NULL) {
        if (path_join(log_buf, sizeof(log_buf), state_dir,
                      "merge.log") < 0) {
            keel_err("etc-merge: log path is too long");
            return 2;
        }
        log_path = log_buf;
    }
    if (keel_etc_merge(old_dir, new_dir, live_dir, conflicts, log_path,
                       dry_run, NULL) != 0)
        return 1;
    return 0;
}


static int mount_node(const char *source, const char *target,
                      const char *type, const char *options,
                      struct mount_point *mp, unsigned timeout)
{
    char *argv[] = { "mount", "-t", (char *)type, "-o", (char *)options,
                     (char *)source, (char *)target, NULL };
    int rc;

    keel_print_argv("exec", argv);
    rc = keel_run_timeout(argv, timeout);
    if (rc != 0) {
        keel_err("etc-merge: mount %s failed with status %d", target, rc);
        return -1;
    }
    snprintf(mp->target, sizeof(mp->target), "%s", target);
    mp->active = 1;
    return 0;
}

static int umount_node(struct mount_point *mp, unsigned timeout)
{
    char *argv[] = { "umount", mp->target, NULL };
    int rc;

    if (!mp->active)
        return 0;
    keel_print_argv("exec", argv);
    rc = keel_run_timeout(argv, timeout);
    if (rc != 0) {
        keel_err("etc-merge: umount %s failed with status %d",
                 mp->target, rc);
        return -1;
    }
    mp->active = 0;
    return 0;
}

static int merge_etc(struct ctx *ctx)
{
    const char *system_dir = getenv("KEEL_SYSTEM_DIR");
    const char *old_etc = MERGE_OLD_ETC;
    const char *new_etc = MERGE_NEW_MNT "/usr/etc";
    char system_etc[PATH_MAX];
    char log_path[PATH_MAX];
    char conflicts_path[PATH_MAX];
    struct mount_point mounts[3];
    int nmounts = 0;
    int rc = 0;

    if (system_dir == NULL || *system_dir == '\0')
        system_dir = DEFAULT_SYSTEM_DIR;
    if (path_join(system_etc, sizeof(system_etc), system_dir, "etc") < 0 ||
        path_join(log_path, sizeof(log_path), ctx->state_dir,
                  "merge.log") < 0 ||
        path_join(conflicts_path, sizeof(conflicts_path), ctx->state_dir,
                  "etc-conflicts") < 0) {
        keel_err("etc-merge: state or system path is too long");
        return -1;
    }
    memset(mounts, 0, sizeof(mounts));
    if (ctx->dry_run) {
        printf("plan: etc-merge %s -> %s -> %s\n", old_etc, new_etc,
               MERGE_LIVE_MNT);
        return 0;
    }
    if (keel_mkdir_p(MERGE_OLD_MNT, 0755) < 0 ||
        keel_mkdir_p(MERGE_NEW_MNT, 0755) < 0 ||
        keel_mkdir_p(MERGE_LIVE_MNT, 0755) < 0) {
        keel_merge_skip(log_path, old_etc);
        keel_log("etc-merge: skip, cannot create the mount points");
        return 0;
    }
    if (mount_node(ctx->active_root, MERGE_OLD_MNT, "erofs", "ro",
                   &mounts[nmounts], ctx->timeout) < 0) {
        keel_merge_skip(log_path, old_etc);
        keel_log("etc-merge: skip, cannot mount the old root");
        return 0;
    }
    nmounts++;
    if (mount_node(ctx->root_path, MERGE_NEW_MNT, "erofs", "ro",
                   &mounts[nmounts], ctx->timeout) < 0) {
        rc = -1;
        goto out;
    }
    nmounts++;
    if (mount_node(system_etc, MERGE_LIVE_MNT, "ext4", "rw,noatime",
                   &mounts[nmounts], ctx->timeout) < 0) {
        rc = -1;
        goto out;
    }
    nmounts++;
    if (keel_etc_merge(old_etc, new_etc, MERGE_LIVE_MNT, conflicts_path,
                       log_path, 0, NULL) < 0)
        rc = -1;
out:
    while (nmounts > 0) {
        nmounts--;
        if (umount_node(&mounts[nmounts], ctx->timeout) < 0)
            rc = -1;
    }
    return rc;
}

int main(int argc, char **argv)
{
    static const struct option options[] = {
        { "payload", required_argument, NULL, 'p' },
        { "active", required_argument, NULL, 'a' },
        { "state-dir", required_argument, NULL, 's' },
        { "esp", required_argument, NULL, 'e' },
        { "dry-run", no_argument, NULL, 'n' },
        { "no-switch", no_argument, NULL, 'N' },
        { "timeout", required_argument, NULL, 't' },
        { "help", no_argument, NULL, 'h' },
        { NULL, 0, NULL, 0 },
    };
    struct ctx ctx;
    int opt;
    int rc;

    keel_set_progname("keel-update");
    memset(&ctx, 0, sizeof(ctx));
    ctx.esp = DEFAULT_ESP;
    ctx.timeout = 60;
    if (argc < 2) {
        usage(stderr);
        return 2;
    }
    if (strcmp(argv[1], "--help") == 0 || strcmp(argv[1], "-h") == 0) {
        usage(stdout);
        return 0;
    }
    if (strcmp(argv[1], "etc-merge") == 0)
        return etc_merge_main(argc - 1, argv + 1);
    if (strcmp(argv[1], "stage") != 0) {
        usage(stderr);
        return 2;
    }
    argc--;
    argv++;
    opterr = 0;
    while ((opt = getopt_long(argc, argv, "", options, NULL)) != -1) {
        switch (opt) {
        case 'p':
            ctx.payload = optarg;
            break;
        case 'a':
            if (strcmp(optarg, "a") == 0)
                ctx.active = 'a';
            else if (strcmp(optarg, "b") == 0)
                ctx.active = 'b';
            else {
                keel_err("invalid --active: %s", optarg);
                return 2;
            }
            break;
        case 'e':
            ctx.esp = optarg;
            break;
        case 's':
            ctx.state_dir = optarg;
            break;
        case 'n':
            ctx.dry_run = 1;
            break;
        case 'N':
            ctx.no_switch = 1;
            break;
        case 't':
            if (parse_timeout(optarg, &ctx.timeout) < 0) {
                keel_err("invalid timeout: %s", optarg);
                return 2;
            }
            break;
        case 'h':
            usage(stdout);
            return 0;
        default:
            usage(stderr);
            return 2;
        }
    }
    if (optind != argc || ctx.payload == NULL) {
        usage(stderr);
        return 2;
    }
    if (ctx.state_dir == NULL)
        ctx.state_dir = DEFAULT_STATE_DIR;
    if (resolve_active(&ctx) != 0)
        return 2;
    ctx.target = ctx.active == 'a' ? 'b' : 'a';
    build_paths(&ctx);

    rc = validate_payload(&ctx);
    if (rc != 0)
        return rc;
    ctx.rootfs_size = keel_path_size(ctx.payload_rootfs);
    ctx.uki_size = keel_path_size(ctx.payload_uki);
    rc = validate_target(&ctx);
    if (rc != 0)
        return rc;
    rc = validate_esp(&ctx);
    if (rc != 0)
        return rc;

    if (ctx.dry_run) {
        keel_log("plan: active=%c target=%c", ctx.active, ctx.target);
        if (merge_etc(&ctx) != 0)
            return 1;
        keel_log("plan: root=%s bytes=%llu", ctx.root_path,
                 ctx.rootfs_size);
        keel_log("plan: uki=%s bytes=%llu", ctx.uki_path, ctx.uki_size);
        if (!ctx.no_switch && switch_oneshot(&ctx) != 0)
            return 1;
        return 0;
    }

    if (keel_write_image(ctx.payload_rootfs, ctx.root_path, NULL) != 0)
        return 1;
    if (merge_etc(&ctx) != 0)
        return 1;
    if (write_uki(&ctx) != 0)
        return 1;
    if (!ctx.no_switch && switch_oneshot(&ctx) != 0)
        return 1;
    keel_log("stage: complete target=%c", ctx.target);
    return 0;
}
