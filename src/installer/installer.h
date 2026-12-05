#ifndef KEEL_INSTALLER_H
#define KEEL_INSTALLER_H

#include <keel/mount.h>

struct ctx {
    const char *disk;
    const char *source;
    int dry_run;
    int force;
    unsigned timeout;
    unsigned long long disk_size;
    unsigned long long bytes_written;
    unsigned long long esp_mb;
    unsigned long long recovery_mb;
    unsigned long long system_mb;
    unsigned long long root_mb;
    unsigned long long etc_mb;
    unsigned long long data_min_mb;
    struct keel_mount mounts[6];
};

struct step {
    const char *name;
    int (*run)(struct ctx *ctx);
};

#endif
