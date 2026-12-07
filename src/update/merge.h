#ifndef KEEL_MERGE_H
#define KEEL_MERGE_H

/*
 * Update-only three-way merge for the live /etc tree. This module is not
 * for the installer: only keel-update may read the old/new baselines and
 * write the live configuration.
 */

struct keel_merge_stats {
    unsigned long keep;
    unsigned long update;
    unsigned long conflict;
    unsigned long delete;
    unsigned long skip;
};

int keel_etc_merge(const char *old_root, const char *new_root,
                   const char *live_root, const char *conflicts_dir,
                   const char *log_path, int dry_run,
                   struct keel_merge_stats *stats);

/* Append one "skip" line for a stage path whose inputs are unavailable. */
void keel_merge_skip(const char *log_path, const char *old_root);

#endif
