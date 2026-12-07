#define _GNU_SOURCE
#include "merge.h"
#include <keel/fs.h>
#include <keel/proc.h>

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#define MERGE_TMP_SUFFIX ".keel-tmp"
#define MERGE_BUF 32768

/*
 * Three-way /etc merge. A is the old baseline, B the new baseline and C
 * the live tree. The only deletion of a live node happens in the B-absent
 * branch, after tree_equal(A, C). All path walks use lstat and never follow
 * a symlink; file opens use O_NOFOLLOW.
 */

struct merge {
    const char *old;
    const char *new;
    const char *live;
    const char *conflicts;
    const char *log;
    int dry_run;
    struct keel_merge_stats *stats;
    FILE *log_fp;
    int log_failed;
};

struct names {
    char **v;
    size_t n;
    size_t cap;
};

static int join_path(char *out, size_t size, const char *base,
                     const char *rel)
{
    int n;

    if (rel == NULL || rel[0] == '\0')
        n = snprintf(out, size, "%s", base);
    else
        n = snprintf(out, size, "%s/%s", base, rel);
    if (n < 0 || (size_t)n >= size)
        return -1;
    return 0;
}

static int merge_path_error(const char *what, const char *path)
{
    int err = errno;

    keel_err("etc-merge: %s %s: %s", what, path, strerror(err));
    errno = err;
    return -1;
}

static void merge_log(struct merge *m, const char *action,
                      const char *path)
{
    char stamp[32];
    struct tm tm;
    time_t now;

    if (m->dry_run) {
        printf("plan: %s %s\n", action, path);
        fflush(stdout);
        return;
    }
    if (m->log_fp == NULL) {
        if (m->log_failed)
            return;
        m->log_fp = fopen(m->log, "a");
        if (m->log_fp == NULL) {
            keel_err("etc-merge: cannot open merge log %s: %s", m->log,
                     strerror(errno));
            m->log_failed = 1;
            return;
        }
    }
    now = time(NULL);
    if (gmtime_r(&now, &tm) == NULL ||
        strftime(stamp, sizeof(stamp), "%Y-%m-%dT%H:%M:%SZ", &tm) == 0) {
        keel_err("etc-merge: cannot format the log timestamp");
        m->log_failed = 1;
        return;
    }
    if (fprintf(m->log_fp, "%s %s %s\n", stamp, action, path) < 0) {
        keel_err("etc-merge: cannot write merge log %s: %s", m->log,
                 strerror(errno));
        m->log_failed = 1;
    }
}

static void merge_close(struct merge *m)
{
    if (m->log_fp != NULL) {
        if (fclose(m->log_fp) != 0)
            keel_err("etc-merge: cannot close merge log %s: %s", m->log,
                     strerror(errno));
        m->log_fp = NULL;
    }
}

static void merge_count(struct merge *m, const char *action)
{
    if (m->stats == NULL)
        return;
    if (strcmp(action, "keep") == 0)
        m->stats->keep++;
    else if (strcmp(action, "update") == 0)
        m->stats->update++;
    else if (strcmp(action, "conflict") == 0)
        m->stats->conflict++;
    else if (strcmp(action, "delete") == 0)
        m->stats->delete++;
    else if (strcmp(action, "skip") == 0)
        m->stats->skip++;
}

static void merge_decide(struct merge *m, const char *action,
                         const char *path)
{
    merge_count(m, action);
    merge_log(m, action, path);
}

static int names_add(struct names *list, const char *name)
{
    char **v;
    char *copy;

    if (list->n == list->cap) {
        size_t cap = list->cap == 0 ? 16 : list->cap * 2;

        v = realloc(list->v, cap * sizeof(*v));
        if (v == NULL)
            goto nomem;
        list->v = v;
        list->cap = cap;
    }
    copy = strdup(name);
    if (copy == NULL)
        goto nomem;
    list->v[list->n++] = copy;
    return 0;
nomem:
    keel_err("etc-merge: out of memory");
    return -1;
}

static void names_free(struct names *list)
{
    size_t i;

    for (i = 0; i < list->n; i++)
        free(list->v[i]);
    free(list->v);
    memset(list, 0, sizeof(*list));
}

static int names_collect(struct names *list, const char *dir)
{
    DIR *d;
    struct dirent *entry;
    size_t before = list->n;
    const char *what = NULL;
    int err = 0;

    d = opendir(dir);
    if (d == NULL)
        return merge_path_error("cannot open", dir);
    errno = 0;
    while ((entry = readdir(d)) != NULL) {
        if (strcmp(entry->d_name, ".") == 0 ||
            strcmp(entry->d_name, "..") == 0)
            continue;
        if (names_add(list, entry->d_name) < 0)
            goto fail;
    }
    if (errno != 0) {
        err = errno;
        what = "cannot read";
        goto fail;
    }
    if (closedir(d) < 0) {
        err = errno;
        what = "cannot close";
        d = NULL;
        goto fail;
    }
    return 0;
fail:
    if (d != NULL)
        closedir(d);
    while (list->n > before)
        free(list->v[--list->n]);
    if (what == NULL)
        return -1;
    errno = err;
    return merge_path_error(what, dir);
}

static int compare_names(const void *a, const void *b)
{
    const char *const *pa = a;
    const char *const *pb = b;

    return strcmp(*pa, *pb);
}

static void names_sort_unique(struct names *list)
{
    size_t i;
    size_t out = 0;

    if (list->n == 0)
        return;
    qsort(list->v, list->n, sizeof(list->v[0]), compare_names);
    for (i = 1; i < list->n; i++) {
        if (strcmp(list->v[out], list->v[i]) == 0) {
            free(list->v[i]);
        } else {
            out++;
            list->v[out] = list->v[i];
        }
    }
    list->n = out + 1;
}

static int lstat_optional(const char *path, struct stat *st)
{
    if (lstat(path, st) == 0)
        return 1;
    if (errno == ENOENT || errno == ENOTDIR)
        return 0;
    return merge_path_error("cannot stat", path);
}

static ssize_t read_full(int fd, char *buf, size_t size)
{
    size_t off = 0;

    while (off < size) {
        ssize_t n = read(fd, buf + off, size - off);

        if (n < 0) {
            if (errno == EINTR)
                continue;
            return -1;
        }
        if (n == 0)
            break;
        off += (size_t)n;
    }
    return (ssize_t)off;
}

static int write_full(int fd, const char *buf, size_t size)
{
    size_t off = 0;

    while (off < size) {
        ssize_t n = write(fd, buf + off, size - off);

        if (n < 0) {
            if (errno == EINTR)
                continue;
            return -1;
        }
        if (n == 0) {
            errno = EIO;
            return -1;
        }
        off += (size_t)n;
    }
    return 0;
}

static int same_type(const struct stat *a, const struct stat *b)
{
    return (a->st_mode & S_IFMT) == (b->st_mode & S_IFMT);
}

static int supported_node(const struct stat *st)
{
    return S_ISREG(st->st_mode) || S_ISDIR(st->st_mode) ||
           S_ISLNK(st->st_mode);
}

static int same_file_content(const char *a, const char *b,
                             const struct stat *sa,
                             const struct stat *sb)
{
    char ba[MERGE_BUF];
    char bb[MERGE_BUF];
    int fa = -1;
    int fb = -1;
    int rc = -1;

    if (sa->st_size != sb->st_size)
        return 0;
    fa = open(a, O_RDONLY | O_NOFOLLOW);
    if (fa < 0)
        return merge_path_error("cannot open", a);
    fb = open(b, O_RDONLY | O_NOFOLLOW);
    if (fb < 0) {
        close(fa);
        return merge_path_error("cannot open", b);
    }
    for (;;) {
        ssize_t na = read_full(fa, ba, sizeof(ba));
        ssize_t nb;

        if (na < 0) {
            merge_path_error("cannot read", a);
            goto out;
        }
        if (na == 0) {
            rc = 1;
            break;
        }
        nb = read_full(fb, bb, sizeof(bb));
        if (nb < 0) {
            merge_path_error("cannot read", b);
            goto out;
        }
        if (nb != na || memcmp(ba, bb, (size_t)na) != 0) {
            rc = 0;
            break;
        }
    }
out:
    close(fa);
    close(fb);
    return rc;
}

static int same_link_target(const char *a, const char *b)
{
    char ta[PATH_MAX];
    char tb[PATH_MAX];
    ssize_t na;
    ssize_t nb;

    na = readlink(a, ta, sizeof(ta));
    if (na < 0)
        return merge_path_error("cannot readlink", a);
    nb = readlink(b, tb, sizeof(tb));
    if (nb < 0)
        return merge_path_error("cannot readlink", b);
    if (na == (ssize_t)sizeof(ta) || nb == (ssize_t)sizeof(tb)) {
        keel_err("etc-merge: symlink target is too long: %s", a);
        return -1;
    }
    if (na != nb || memcmp(ta, tb, (size_t)na) != 0)
        return 0;
    return 1;
}

static int tree_equal(const char *a, const char *b);

static int dirs_equal(const char *a, const char *b)
{
    struct names na = { 0 };
    struct names nb = { 0 };
    size_t i = 0;
    size_t j = 0;
    int rc = 1;

    if (names_collect(&na, a) < 0) {
        rc = -1;
        goto out;
    }
    if (names_collect(&nb, b) < 0) {
        rc = -1;
        goto out;
    }
    names_sort_unique(&na);
    names_sort_unique(&nb);
    while (i < na.n && j < nb.n) {
        char pa[PATH_MAX];
        char pb[PATH_MAX];

        if (strcmp(na.v[i], nb.v[j]) != 0) {
            rc = 0;
            goto out;
        }
        if (join_path(pa, sizeof(pa), a, na.v[i]) < 0 ||
            join_path(pb, sizeof(pb), b, nb.v[j]) < 0) {
            keel_err("etc-merge: path is too long: %s/%s", a, na.v[i]);
            rc = -1;
            goto out;
        }
        rc = tree_equal(pa, pb);
        if (rc <= 0)
            goto out;
        i++;
        j++;
    }
    if (i != na.n || j != nb.n)
        rc = 0;
out:
    names_free(&na);
    names_free(&nb);
    return rc;
}

static int same_node(const char *a, const struct stat *sa,
                     const char *b, const struct stat *sb)
{
    if (!same_type(sa, sb))
        return 0;
    if (S_ISREG(sa->st_mode))
        return same_file_content(a, b, sa, sb);
    if (S_ISLNK(sa->st_mode))
        return same_link_target(a, b);
    if (S_ISDIR(sa->st_mode))
        return dirs_equal(a, b);
    return 0;
}

static int tree_equal(const char *a, const char *b)
{
    struct stat sa;
    struct stat sb;
    int ha;
    int hb;

    ha = lstat_optional(a, &sa);
    if (ha < 0)
        return -1;
    hb = lstat_optional(b, &sb);
    if (hb < 0)
        return -1;
    if (!ha || !hb)
        return 0;
    return same_node(a, &sa, b, &sb);
}

/* The only function that unlinks or rmdirs. The live tree is passed here
 * only from the B-absent branch after tree_equal(A, C); the other calls
 * discard our own temporary files and stale conflict copies. */
static int remove_node(const char *path)
{
    struct stat st;
    struct names names = { 0 };
    size_t i;

    if (lstat(path, &st) < 0) {
        if (errno == ENOENT || errno == ENOTDIR)
            return 0;
        return merge_path_error("cannot stat", path);
    }
    if (!S_ISDIR(st.st_mode)) {
        if (unlink(path) < 0)
            return merge_path_error("cannot unlink", path);
        return 0;
    }
    if (names_collect(&names, path) < 0) {
        names_free(&names);
        return -1;
    }
    names_sort_unique(&names);
    for (i = 0; i < names.n; i++) {
        char child[PATH_MAX];

        if (join_path(child, sizeof(child), path, names.v[i]) < 0) {
            keel_err("etc-merge: path is too long: %s/%s", path,
                     names.v[i]);
            names_free(&names);
            return -1;
        }
        if (remove_node(child) < 0) {
            names_free(&names);
            return -1;
        }
    }
    names_free(&names);
    if (rmdir(path) < 0)
        return merge_path_error("cannot rmdir", path);
    return 0;
}

static int copy_node(const char *src, const char *dst,
                     const struct stat *st);

static int copy_file(const char *src, const char *dst,
                     const struct stat *st)
{
    char tmp[PATH_MAX];
    char buf[MERGE_BUF];
    int in = -1;
    int out = -1;
    int rc = -1;
    int len;

    len = snprintf(tmp, sizeof(tmp), "%s" MERGE_TMP_SUFFIX ".%ld", dst,
                   (long)getpid());
    if (len < 0 || (size_t)len >= sizeof(tmp)) {
        keel_err("etc-merge: path is too long: %s", dst);
        return -1;
    }
    in = open(src, O_RDONLY | O_NOFOLLOW);
    if (in < 0)
        return merge_path_error("cannot open", src);
    if (remove_node(tmp) < 0)
        goto out;
    out = open(tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0600);
    if (out < 0) {
        merge_path_error("cannot create", tmp);
        goto out;
    }
    for (;;) {
        ssize_t n = read_full(in, buf, sizeof(buf));

        if (n < 0) {
            merge_path_error("cannot read", src);
            goto out;
        }
        if (n == 0)
            break;
        if (write_full(out, buf, (size_t)n) < 0) {
            merge_path_error("cannot write", tmp);
            goto out;
        }
    }
    if (fchmod(out, st->st_mode & 07777) < 0) {
        merge_path_error("cannot chmod", tmp);
        goto out;
    }
    if (fsync(out) < 0) {
        merge_path_error("cannot fsync", tmp);
        goto out;
    }
    if (close(out) < 0) {
        out = -1;
        merge_path_error("cannot close", tmp);
        goto out;
    }
    out = -1;
    if (rename(tmp, dst) < 0) {
        merge_path_error("cannot rename", tmp);
        goto out;
    }
    rc = 0;
out:
    if (in >= 0)
        close(in);
    if (out >= 0)
        close(out);
    if (rc < 0)
        remove_node(tmp);
    return rc;
}

static int copy_symlink(const char *src, const char *dst)
{
    char target[PATH_MAX];
    char tmp[PATH_MAX];
    ssize_t n;
    int len;

    n = readlink(src, target, sizeof(target));
    if (n < 0)
        return merge_path_error("cannot readlink", src);
    if (n == (ssize_t)sizeof(target)) {
        keel_err("etc-merge: symlink target is too long: %s", src);
        return -1;
    }
    target[n] = '\0';
    len = snprintf(tmp, sizeof(tmp), "%s" MERGE_TMP_SUFFIX ".%ld", dst,
                   (long)getpid());
    if (len < 0 || (size_t)len >= sizeof(tmp)) {
        keel_err("etc-merge: path is too long: %s", dst);
        return -1;
    }
    if (remove_node(tmp) < 0)
        return -1;
    if (symlink(target, tmp) < 0)
        return merge_path_error("cannot create symlink", tmp);
    if (rename(tmp, dst) < 0) {
        merge_path_error("cannot rename", tmp);
        remove_node(tmp);
        return -1;
    }
    return 0;
}

static int copy_dir(const char *src, const char *dst,
                    const struct stat *st)
{
    struct stat current;
    struct names names = { 0 };
    size_t i;
    int rc = -1;

    if (mkdir(dst, st->st_mode & 07777) < 0) {
        if (errno != EEXIST)
            return merge_path_error("cannot create directory", dst);
        if (lstat(dst, &current) < 0)
            return merge_path_error("cannot stat", dst);
        if (!S_ISDIR(current.st_mode)) {
            keel_err("etc-merge: not a directory: %s", dst);
            return -1;
        }
    }
    if (chmod(dst, st->st_mode & 07777) < 0)
        return merge_path_error("cannot chmod", dst);
    if (names_collect(&names, src) < 0)
        goto out;
    names_sort_unique(&names);
    for (i = 0; i < names.n; i++) {
        char child_src[PATH_MAX];
        char child_dst[PATH_MAX];
        struct stat child;
        int present;

        if (join_path(child_src, sizeof(child_src), src, names.v[i]) < 0 ||
            join_path(child_dst, sizeof(child_dst), dst, names.v[i]) < 0) {
            keel_err("etc-merge: path is too long: %s/%s", src,
                     names.v[i]);
            goto out;
        }
        present = lstat_optional(child_src, &child);
        if (present <= 0) {
            if (present == 0)
                keel_err("etc-merge: vanished while copying: %s",
                         child_src);
            goto out;
        }
        if (copy_node(child_src, child_dst, &child) < 0)
            goto out;
    }
    rc = 0;
out:
    names_free(&names);
    return rc;
}

static int copy_node(const char *src, const char *dst,
                     const struct stat *st)
{
    if (S_ISREG(st->st_mode))
        return copy_file(src, dst, st);
    if (S_ISLNK(st->st_mode))
        return copy_symlink(src, dst);
    if (S_ISDIR(st->st_mode))
        return copy_dir(src, dst, st);
    keel_err("etc-merge: unsupported file type: %s", src);
    return -1;
}

static int copy_conflict(struct merge *m, const char *rel,
                         const char *src, const struct stat *st)
{
    char dst[PATH_MAX];
    char parent[PATH_MAX];
    char *slash;
    struct stat current;

    if (join_path(dst, sizeof(dst), m->conflicts, rel) < 0) {
        keel_err("etc-merge: conflict path is too long: %s", rel);
        return -1;
    }
    snprintf(parent, sizeof(parent), "%s", dst);
    slash = strrchr(parent, '/');
    if (slash == parent)
        slash[1] = '\0';
    else if (slash != NULL)
        *slash = '\0';
    if (slash != NULL && keel_mkdir_p(parent, 0755) < 0) {
        keel_err("etc-merge: cannot create %s: %s", parent,
                 strerror(errno));
        return -1;
    }
    if (lstat(dst, &current) == 0) {
        if (remove_node(dst) < 0)
            return -1;
    } else if (errno != ENOENT && errno != ENOTDIR) {
        return merge_path_error("cannot stat", dst);
    }
    return copy_node(src, dst, st);
}

static void merge_conflict(struct merge *m, const char *rel,
                           const char *src, const struct stat *st)
{
    char dst[PATH_MAX];
    int same;

    if (m->dry_run) {
        merge_decide(m, "conflict", rel);
        return;
    }
    if (join_path(dst, sizeof(dst), m->conflicts, rel) == 0) {
        same = tree_equal(src, dst);
        if (same < 0) {
            keel_err("etc-merge: cannot compare the saved conflict: %s",
                     rel);
        } else if (same > 0) {
            /* The first run already saved this exact conflict. */
            merge_decide(m, "keep", rel);
            return;
        }
    }
    if (copy_conflict(m, rel, src, st) < 0)
        keel_err("etc-merge: cannot save conflict %s", rel);
    merge_decide(m, "conflict", rel);
}

static int merge_dir(struct merge *m, const char *rel, int a_is_dir);

static int merge_node(struct merge *m, const char *rel)
{
    char pa[PATH_MAX];
    char pb[PATH_MAX];
    char pc[PATH_MAX];
    struct stat sa;
    struct stat sb;
    struct stat sc;
    int ha;
    int hb;
    int hc;

    if (join_path(pa, sizeof(pa), m->old, rel) < 0 ||
        join_path(pb, sizeof(pb), m->new, rel) < 0 ||
        join_path(pc, sizeof(pc), m->live, rel) < 0) {
        keel_err("etc-merge: path is too long: %s", rel);
        return -1;
    }
    ha = lstat_optional(pa, &sa);
    if (ha < 0)
        return -1;
    hb = lstat_optional(pb, &sb);
    if (hb < 0)
        return -1;
    hc = lstat_optional(pc, &sc);
    if (hc < 0)
        return -1;

    if (!hb) {
        int eq;

        if (!hc)
            return 0;
        if (!ha)
            return 0;
        eq = tree_equal(pa, pc);
        if (eq < 0)
            return -1;
        if (!eq) {
            merge_decide(m, "keep", rel);
            return 0;
        }
        if (!m->dry_run && remove_node(pc) < 0)
            return -1;
        merge_decide(m, "delete", rel);
        return 0;
    }

    if (!hc) {
        if (!ha) {
            if (!supported_node(&sb)) {
                merge_decide(m, "keep", rel);
                return 0;
            }
            if (!m->dry_run && copy_node(pb, pc, &sb) < 0)
                return -1;
            merge_decide(m, "update", rel);
            return 0;
        }
        {
            int same = same_node(pa, &sa, pb, &sb);

            if (same < 0)
                return -1;
            if (same) {
                merge_decide(m, "keep", rel);
                return 0;
            }
        }
        merge_conflict(m, rel, pb, &sb);
        return 0;
    }

    if (!same_type(&sb, &sc)) {
        merge_conflict(m, rel, pb, &sb);
        return 0;
    }

    /* An A->B type change is always both changed, even if C==B. */
    if (ha && !same_type(&sa, &sb)) {
        merge_conflict(m, rel, pb, &sb);
        return 0;
    }

    if (S_ISDIR(sb.st_mode)) {
        int a_is_dir = ha && S_ISDIR(sa.st_mode);

        return merge_dir(m, rel, a_is_dir);
    }

    if (!supported_node(&sb)) {
        merge_decide(m, "keep", rel);
        return 0;
    }

    if (ha && same_type(&sa, &sb)) {
        int ab = same_node(pa, &sa, pb, &sb);

        if (ab < 0)
            return -1;
        if (ab) {
            int ca = same_node(pa, &sa, pc, &sc);

            if (ca < 0)
                return -1;
            if (!ca)
                merge_decide(m, "keep", rel);
            return 0;
        }
    }
    {
        int ca = 0;
        int cb;

        if (ha && same_type(&sa, &sc)) {
            ca = same_node(pa, &sa, pc, &sc);
            if (ca < 0)
                return -1;
        }
        if (ca) {
            if (!m->dry_run && copy_node(pb, pc, &sb) < 0)
                return -1;
            merge_decide(m, "update", rel);
            return 0;
        }
        cb = same_node(pb, &sb, pc, &sc);
        if (cb < 0)
            return -1;
        if (cb)
            return 0;
    }
    merge_conflict(m, rel, pb, &sb);
    return 0;
}

static int merge_dir(struct merge *m, const char *rel, int a_is_dir)
{
    char pa[PATH_MAX];
    char pb[PATH_MAX];
    char pc[PATH_MAX];
    struct names names = { 0 };
    size_t i;
    int rc = -1;

    if (join_path(pa, sizeof(pa), m->old, rel) < 0 ||
        join_path(pb, sizeof(pb), m->new, rel) < 0 ||
        join_path(pc, sizeof(pc), m->live, rel) < 0) {
        keel_err("etc-merge: path is too long: %s", rel);
        return -1;
    }
    if (a_is_dir && names_collect(&names, pa) < 0)
        goto out;
    if (names_collect(&names, pb) < 0)
        goto out;
    if (names_collect(&names, pc) < 0)
        goto out;
    names_sort_unique(&names);
    for (i = 0; i < names.n; i++) {
        char child[PATH_MAX];
        int n;

        if (rel[0] == '\0')
            n = snprintf(child, sizeof(child), "%s", names.v[i]);
        else
            n = snprintf(child, sizeof(child), "%s/%s", rel,
                         names.v[i]);
        if (n < 0 || (size_t)n >= sizeof(child)) {
            keel_err("etc-merge: path is too long: %s/%s", rel,
                     names.v[i]);
            goto out;
        }
        if (merge_node(m, child) < 0)
            goto out;
    }
    rc = 0;
out:
    names_free(&names);
    return rc;
}

int keel_etc_merge(const char *old_root, const char *new_root,
                   const char *live_root, const char *conflicts_dir,
                   const char *log_path, int dry_run,
                   struct keel_merge_stats *stats)
{
    struct merge m;
    struct stat st;
    int rc;

    if (old_root == NULL || new_root == NULL || live_root == NULL ||
        conflicts_dir == NULL || log_path == NULL) {
        keel_err("etc-merge: missing path argument");
        return -1;
    }
    memset(&m, 0, sizeof(m));
    m.old = old_root;
    m.new = new_root;
    m.live = live_root;
    m.conflicts = conflicts_dir;
    m.log = log_path;
    m.dry_run = dry_run;
    m.stats = stats;
    if (stats != NULL)
        memset(stats, 0, sizeof(*stats));

    /* ADR-0017 rule 7: the old-root check comes before new/live checks. */
    if (lstat(m.old, &st) < 0 || !S_ISDIR(st.st_mode) ||
        access(m.old, R_OK | X_OK) < 0) {
        merge_decide(&m, "skip", m.old);
        merge_close(&m);
        return 0;
    }
    if (lstat(m.new, &st) < 0 || !S_ISDIR(st.st_mode)) {
        keel_err("etc-merge: new baseline is not a directory: %s",
                 m.new);
        return -1;
    }
    if (lstat(m.live, &st) < 0 || !S_ISDIR(st.st_mode)) {
        keel_err("etc-merge: live tree is not a directory: %s", m.live);
        return -1;
    }
    rc = merge_node(&m, "");
    merge_close(&m);
    return rc;
}

void keel_merge_skip(const char *log_path, const char *old_root)
{
    struct merge m;

    if (log_path == NULL || old_root == NULL)
        return;
    memset(&m, 0, sizeof(m));
    m.log = log_path;
    merge_log(&m, "skip", old_root);
    merge_close(&m);
}
