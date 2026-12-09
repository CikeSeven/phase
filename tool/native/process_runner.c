#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <grp.h>
#include <limits.h>
#include <sched.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/mount.h>
#include <sys/prctl.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

/* Supervisor stays outside the child's session and reaps the full descendant tree. */
static volatile sig_atomic_t stopped;
static void stop_handler(int value) { (void)value; stopped = 1; }

static long millis(void) {
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    return now.tv_sec * 1000 + now.tv_nsec / 1000000;
}

static void kill_children(int sig) {
    char path[128];
    snprintf(path, sizeof(path), "/proc/self/task/%d/children", getpid());
    FILE *file = fopen(path, "r");
    if (!file) return;
    int pid;
    while (fscanf(file, "%d", &pid) == 1) kill(pid, sig);
    fclose(file);
}

static void fix_owner_recursive(
    const char *path,
    dev_t root_dev,
    uid_t uid,
    gid_t gid,
    int depth
) {
    if (depth > 64) return;
    struct stat st;
    if (lstat(path, &st) != 0) return;
    if (st.st_dev != root_dev) return;
    if (st.st_uid == 0 || st.st_gid == 0) {
        if (lchown(path, uid, gid) != 0) {
            /* Best-effort: continue repairing remaining entries. */
        }
    }
    if (!S_ISDIR(st.st_mode)) return;
    DIR *dir = opendir(path);
    if (!dir) return;
    struct dirent *entry;
    char child[PATH_MAX];
    while ((entry = readdir(dir)) != NULL) {
        if (strcmp(entry->d_name, ".") == 0 || strcmp(entry->d_name, "..") == 0) {
            continue;
        }
        int n = snprintf(child, sizeof(child), "%s/%s", path, entry->d_name);
        if (n > 0 && (size_t)n < sizeof(child)) {
            fix_owner_recursive(child, root_dev, uid, gid, depth + 1);
        }
    }
    closedir(dir);
}

static void fix_owner_tree(const char *path, uid_t uid, gid_t gid) {
    struct stat st;
    if (lstat(path, &st) != 0) return;
    fix_owner_recursive(path, st.st_dev, uid, gid, 0);
}

static int mkdir_p_owned(
    const char *base_prefix,
    const char *full_path,
    int has_app_uid,
    uid_t app_uid,
    gid_t app_gid
) {
    char buf[PATH_MAX];
    size_t len = strlen(full_path);
    if (len == 0 || len >= sizeof(buf)) return -1;
    memcpy(buf, full_path, len + 1);

    size_t start = strlen(base_prefix);
    if (start > len) start = 0;

    for (size_t i = start; i <= len; i++) {
        if (buf[i] == '/' || buf[i] == '\0') {
            if (i == 0) continue;
            char saved = buf[i];
            buf[i] = '\0';
            struct stat st;
            if (lstat(buf, &st) == 0) {
                if (!S_ISDIR(st.st_mode)) {
                    buf[i] = saved;
                    return -1;
                }
            } else {
                if (mkdir(buf, 0755) == 0) {
                    if (has_app_uid) {
                        if (lchown(buf, app_uid, app_gid) != 0) {
                            /* Best-effort mountpoint ownership. */
                        }
                    }
                } else if (errno == EEXIST) {
                    if (lstat(buf, &st) != 0 || !S_ISDIR(st.st_mode)) {
                        buf[i] = saved;
                        return -1;
                    }
                } else {
                    buf[i] = saved;
                    return -1;
                }
            }
            buf[i] = saved;
        }
    }
    return 0;
}

static int bind_mount_dir(const char *src, const char *dst, int recursive) {
    unsigned long flags = MS_BIND | (recursive ? MS_REC : 0UL);
    if (mount(src, dst, NULL, flags, NULL) == 0) return 0;
    if (recursive && mount(src, dst, NULL, MS_BIND, NULL) == 0) return 0;
    return -1;
}

#define MAX_CHROOT_ARGS 256
#define MAX_CHROOT_ENV 128
#define MAX_CHROOT_MOUNTS 64
#define MAX_SPEC_BYTES (4 * 1024 * 1024)
#define MAX_ETC_GROUP_BYTES (1024 * 1024)
#define MAX_CHROOT_GROUPS 4096

struct chroot_mount {
    const char *host;
    const char *guest;
};

struct chroot_spec {
    char *raw;
    const char *rootfs;
    const char *cwd;
    const char *executable;
    const char *fix_owner_dir;
    char *argv[MAX_CHROOT_ARGS + 2];
    int argc;
    char *envp[MAX_CHROOT_ENV + 1];
    int envc;
    struct chroot_mount mounts[MAX_CHROOT_MOUNTS];
    int mountc;
    int has_app_uid;
    uid_t app_uid;
    gid_t app_gid;
};

static int load_chroot_spec(const char *path, struct chroot_spec *spec) {
    memset(spec, 0, sizeof(*spec));
    int fd = open(path, O_RDONLY);
    if (fd < 0) {
        fprintf(stderr, "phase-chroot: failed to open spec: %s\n", strerror(errno));
        return -1;
    }
    struct stat st;
    if (fstat(fd, &st) != 0 || st.st_size <= 0 || st.st_size > MAX_SPEC_BYTES) {
        close(fd);
        fprintf(stderr, "phase-chroot: invalid spec size\n");
        return -1;
    }
    size_t size = (size_t)st.st_size;
    char *buf = malloc(size + 1);
    if (!buf) {
        close(fd);
        return -1;
    }
    size_t offset = 0;
    while (offset < size) {
        ssize_t n = read(fd, buf + offset, size - offset);
        if (n < 0) {
            if (errno == EINTR) continue;
            free(buf);
            close(fd);
            return -1;
        }
        if (n == 0) break;
        offset += (size_t)n;
    }
    close(fd);
    buf[offset] = '\0';
    spec->raw = buf;
    spec->argc = 1; /* Reserve argv[0] for executable. */

    const char *pending_host = NULL;
    size_t pos = 0;
    while (pos < offset) {
        char *rec = buf + pos;
        size_t rlen = strlen(rec);
        pos += rlen + 1;
        if (rlen == 0) continue;
        char tag = rec[0];
        char *val = rec + 1;
        switch (tag) {
            case 'R':
                spec->rootfs = val;
                break;
            case 'W':
                spec->cwd = val;
                break;
            case 'X':
                spec->executable = val;
                spec->argv[0] = val;
                break;
            case 'A':
                if (spec->argc >= MAX_CHROOT_ARGS + 1) {
                    fprintf(stderr, "phase-chroot: too many argv entries\n");
                    free(spec->raw);
                    spec->raw = NULL;
                    return -1;
                }
                spec->argv[spec->argc++] = val;
                break;
            case 'E':
                if (spec->envc >= MAX_CHROOT_ENV) {
                    fprintf(stderr, "phase-chroot: too many env entries\n");
                    free(spec->raw);
                    spec->raw = NULL;
                    return -1;
                }
                spec->envp[spec->envc++] = val;
                break;
            case 'M':
                pending_host = val;
                break;
            case 'G':
                if (pending_host != NULL) {
                    if (spec->mountc >= MAX_CHROOT_MOUNTS) {
                        fprintf(stderr, "phase-chroot: too many mount entries\n");
                        free(spec->raw);
                        spec->raw = NULL;
                        return -1;
                    }
                    spec->mounts[spec->mountc].host = pending_host;
                    spec->mounts[spec->mountc].guest = val;
                    spec->mountc++;
                }
                pending_host = NULL;
                break;
            case 'U':
                spec->app_uid = (uid_t)strtoul(val, NULL, 10);
                spec->has_app_uid = 1;
                break;
            case 'I':
                spec->app_gid = (gid_t)strtoul(val, NULL, 10);
                break;
            case 'F':
                spec->fix_owner_dir = val;
                break;
            default:
                break;
        }
    }
    spec->argv[spec->argc] = NULL;
    spec->envp[spec->envc] = NULL;

    if (!spec->rootfs || !spec->cwd || !spec->executable ||
        spec->rootfs[0] != '/' || spec->cwd[0] != '/' || spec->executable[0] != '/') {
        fprintf(stderr, "phase-chroot: incomplete spec\n");
        free(spec->raw);
        spec->raw = NULL;
        return -1;
    }
    return 0;
}

static int is_path_within(const char *path, const char *prefix) {
    size_t plen = strlen(prefix);
    if (strncmp(path, prefix, plen) != 0) return 0;
    return path[plen] == '\0' || path[plen] == '/';
}

static char *read_fd_regular_etc_file(int fd, size_t *out_len) {
    *out_len = 0;
    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size < 0 ||
        (size_t)st.st_size > MAX_ETC_GROUP_BYTES) {
        return NULL;
    }
    if (lseek(fd, 0, SEEK_SET) < 0) return NULL;
    size_t size = (size_t)st.st_size;
    char *buf = malloc(size + 1);
    if (!buf) return NULL;
    size_t offset = 0;
    while (offset < size) {
        ssize_t n = read(fd, buf + offset, size - offset);
        if (n < 0) {
            if (errno == EINTR) continue;
            free(buf);
            return NULL;
        }
        if (n == 0) break;
        offset += (size_t)n;
    }
    buf[offset] = '\0';
    *out_len = offset;
    return buf;
}

static char *read_regular_etc_file(const char *path, size_t *out_len) {
    *out_len = 0;
    int fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return NULL;
    char *buf = read_fd_regular_etc_file(fd, out_len);
    close(fd);
    return buf;
}

static int etc_group_has_gid(const char *content, gid_t target) {
    const char *p = content;
    while (*p != '\0') {
        const char *line_end = strchr(p, '\n');
        size_t line_len = line_end ? (size_t)(line_end - p) : strlen(p);
        if (line_len > 0 && p[0] != '#') {
            const char *c1 = memchr(p, ':', line_len);
            if (c1) {
                size_t rem1 = line_len - (size_t)(c1 - p) - 1;
                const char *c2 = memchr(c1 + 1, ':', rem1);
                if (c2) {
                    const char *gid_start = c2 + 1;
                    if (gid_start < p + line_len && *gid_start >= '0' && *gid_start <= '9') {
                        char *end = NULL;
                        errno = 0;
                        unsigned long parsed = strtoul(gid_start, &end, 10);
                        if (errno == 0 && end != gid_start && end <= p + line_len &&
                            (*end == ':' || *end == '\0' || *end == '\r' || *end == '\n') &&
                            parsed == (unsigned long)target) {
                            return 1;
                        }
                    }
                }
            }
        }
        if (!line_end) break;
        p = line_end + 1;
    }
    return 0;
}

static int etc_file_has_name(const char *content, const char *name) {
    if (!content) return 0;
    size_t name_len = strlen(name);
    const char *p = content;
    while (*p != '\0') {
        const char *line_end = strchr(p, '\n');
        size_t line_len = line_end ? (size_t)(line_end - p) : strlen(p);
        if (line_len > 0 && p[0] != '#') {
            const char *colon = memchr(p, ':', line_len);
            if (colon && (size_t)(colon - p) == name_len && memcmp(p, name, name_len) == 0) {
                return 1;
            }
        }
        if (!line_end) break;
        p = line_end + 1;
    }
    return 0;
}

static const char *known_android_group_name(gid_t gid) {
    switch (gid) {
        case 1000: return "aid_system";
        case 1077: return "aid_external_storage";
        case 2000: return "aid_shell";
        case 3003: return "aid_inet";
        case 3004: return "aid_net_raw";
        case 9997: return "aid_everybody";
        default: return NULL;
    }
}

static int name_in_pending(const char *name, char names[][48], size_t count) {
    for (size_t i = 0; i < count; i++) {
        if (strcmp(names[i], name) == 0) return 1;
    }
    return 0;
}

static int choose_chroot_group_name(
    gid_t gid,
    const char *group_buf,
    const char *gshadow_buf,
    char pending_names[][48],
    size_t pending_count,
    char out[48]
) {
    const char *known = known_android_group_name(gid);
    if (known &&
        !etc_file_has_name(group_buf, known) &&
        !etc_file_has_name(gshadow_buf, known) &&
        !name_in_pending(known, pending_names, pending_count)) {
        snprintf(out, 48, "%s", known);
        return 0;
    }
    snprintf(out, 48, "aid_%lu", (unsigned long)gid);
    if (!etc_file_has_name(group_buf, out) &&
        !etc_file_has_name(gshadow_buf, out) &&
        !name_in_pending(out, pending_names, pending_count)) {
        return 0;
    }
    snprintf(out, 48, "aid_gid_%lu", (unsigned long)gid);
    if (!etc_file_has_name(group_buf, out) &&
        !etc_file_has_name(gshadow_buf, out) &&
        !name_in_pending(out, pending_names, pending_count)) {
        return 0;
    }
    for (unsigned int suffix = 2; suffix < 1000; suffix++) {
        snprintf(out, 48, "aid_gid_%lu_%u", (unsigned long)gid, suffix);
        if (!etc_file_has_name(group_buf, out) &&
            !etc_file_has_name(gshadow_buf, out) &&
            !name_in_pending(out, pending_names, pending_count)) {
            return 0;
        }
    }
    return -1;
}

static int write_all_fd(int fd, const char *data, size_t len) {
    size_t written = 0;
    while (written < len) {
        ssize_t n = write(fd, data + written, len - written);
        if (n < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        if (n == 0) return -1;
        written += (size_t)n;
    }
    return 0;
}

static int append_regular_etc_file(const char *path, const char *data, size_t len) {
    if (len == 0) return 0;
    int fd = open(path, O_WRONLY | O_APPEND | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return -1;
    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode)) {
        close(fd);
        return -1;
    }
    int rc = write_all_fd(fd, data, len);
    close(fd);
    return rc;
}

static size_t collect_missing_gids(
    const gid_t *gids,
    int actual,
    const char *group_buf,
    gid_t *missing
) {
    size_t missing_count = 0;
    for (int i = 0; i < actual; i++) {
        gid_t gid = gids[i];
        if (gid == 0) continue;
        int duplicate = 0;
        for (size_t j = 0; j < missing_count; j++) {
            if (missing[j] == gid) {
                duplicate = 1;
                break;
            }
        }
        if (duplicate) continue;
        if (!etc_group_has_gid(group_buf, gid)) {
            missing[missing_count++] = gid;
        }
    }
    return missing_count;
}

/*
 * Fallback for Root chroot when `/etc/group` is owned by uid 0 (for example after
 * `apt install` runs `groupadd`), preventing the unprivileged app process from syncing
 * Android supplementary GIDs beforehand.
 */
static void ensure_chroot_etc_groups(void) {
    int ngroups = getgroups(0, NULL);
    if (ngroups <= 0 || ngroups > MAX_CHROOT_GROUPS) return;

    gid_t *gids = calloc((size_t)ngroups, sizeof(gid_t));
    if (!gids) return;
    int actual = getgroups(ngroups, gids);
    if (actual <= 0) {
        free(gids);
        return;
    }

    size_t probe_len = 0;
    char *probe_buf = read_regular_etc_file("/etc/group", &probe_len);
    if (!probe_buf) {
        free(gids);
        return;
    }

    gid_t *missing = calloc((size_t)actual, sizeof(gid_t));
    if (!missing) {
        free(probe_buf);
        free(gids);
        return;
    }
    /* Fast lock-free exit when all supplementary GIDs are already present. */
    size_t missing_count = collect_missing_gids(gids, actual, probe_buf, missing);
    free(probe_buf);
    if (missing_count == 0) {
        free(missing);
        free(gids);
        return;
    }

    int group_fd = open("/etc/group", O_RDWR | O_APPEND | O_NOFOLLOW | O_CLOEXEC);
    if (group_fd < 0) {
        free(missing);
        free(gids);
        return;
    }
    int locked = (flock(group_fd, LOCK_EX) == 0);

    size_t group_len = 0;
    char *group_buf = read_fd_regular_etc_file(group_fd, &group_len);
    if (!group_buf) {
        if (locked) (void)flock(group_fd, LOCK_UN);
        close(group_fd);
        free(missing);
        free(gids);
        return;
    }

    missing_count = collect_missing_gids(gids, actual, group_buf, missing);
    free(gids);
    if (missing_count == 0) {
        free(group_buf);
        if (locked) (void)flock(group_fd, LOCK_UN);
        close(group_fd);
        free(missing);
        return;
    }

    size_t gshadow_len = 0;
    char *gshadow_buf = read_regular_etc_file("/etc/gshadow", &gshadow_len);

    char (*names)[48] = calloc(missing_count, sizeof(*names));
    size_t group_cap = missing_count * 72 + 2;
    size_t gshadow_cap = missing_count * 64 + 2;
    char *group_append = malloc(group_cap);
    char *gshadow_append = gshadow_buf ? malloc(gshadow_cap) : NULL;
    if (!names || !group_append || (gshadow_buf && !gshadow_append)) {
        free(names);
        free(group_append);
        free(gshadow_append);
        free(gshadow_buf);
        free(missing);
        free(group_buf);
        if (locked) (void)flock(group_fd, LOCK_UN);
        close(group_fd);
        return;
    }

    size_t group_pos = 0;
    size_t gshadow_pos = 0;
    if (group_len > 0 && group_buf[group_len - 1] != '\n') {
        group_append[group_pos++] = '\n';
    }
    if (gshadow_buf && gshadow_len > 0 && gshadow_buf[gshadow_len - 1] != '\n') {
        gshadow_append[gshadow_pos++] = '\n';
    }

    size_t accepted = 0;
    size_t gshadow_added = 0;
    for (size_t i = 0; i < missing_count; i++) {
        if (choose_chroot_group_name(
                missing[i], group_buf, gshadow_buf, names, accepted, names[accepted]
            ) != 0) {
            continue;
        }
        int gw = snprintf(
            group_append + group_pos,
            group_cap - group_pos,
            "%s:x:%lu:\n",
            names[accepted],
            (unsigned long)missing[i]
        );
        if (gw <= 0 || (size_t)gw >= group_cap - group_pos) break;
        group_pos += (size_t)gw;

        if (gshadow_append && !etc_file_has_name(gshadow_buf, names[accepted])) {
            int sw = snprintf(
                gshadow_append + gshadow_pos,
                gshadow_cap - gshadow_pos,
                "%s:!::\n",
                names[accepted]
            );
            if (sw > 0 && (size_t)sw < gshadow_cap - gshadow_pos) {
                gshadow_pos += (size_t)sw;
                gshadow_added++;
            }
        }
        accepted++;
    }

    if (accepted > 0 && write_all_fd(group_fd, group_append, group_pos) == 0) {
        if (gshadow_append && gshadow_added > 0) {
            (void)append_regular_etc_file("/etc/gshadow", gshadow_append, gshadow_pos);
        }
    }

    free(names);
    free(group_append);
    free(gshadow_append);
    free(gshadow_buf);
    free(missing);
    free(group_buf);
    if (locked) (void)flock(group_fd, LOCK_UN);
    close(group_fd);
}

static void exec_root_chroot(const struct chroot_spec *spec) {
    if (unshare(CLONE_NEWNS) != 0) {
        fprintf(stderr, "phase-chroot: unshare(CLONE_NEWNS) failed: %s\n", strerror(errno));
        _exit(125);
    }
    if (mount(NULL, "/", NULL, MS_REC | MS_PRIVATE, NULL) != 0) {
        fprintf(stderr, "phase-chroot: mount(/, MS_PRIVATE) failed: %s\n", strerror(errno));
        _exit(125);
    }

    char dst[PATH_MAX];
    int n;

    /* Mount /dev */
    n = snprintf(dst, sizeof(dst), "%s/dev", spec->rootfs);
    if (n > 0 && (size_t)n < sizeof(dst)) {
        mkdir_p_owned(spec->rootfs, dst, spec->has_app_uid, spec->app_uid, spec->app_gid);
        if (mount("/dev", dst, NULL, MS_BIND | MS_REC, NULL) != 0) {
            if (mount("/dev", dst, NULL, MS_BIND, NULL) != 0) {
                fprintf(stderr, "phase-chroot: bind /dev failed: %s\n", strerror(errno));
                _exit(125);
            }
            char pts[PATH_MAX];
            int pn = snprintf(pts, sizeof(pts), "%s/dev/pts", spec->rootfs);
            if (pn > 0 && (size_t)pn < sizeof(pts)) {
                (void)mount("/dev/pts", pts, NULL, MS_BIND, NULL);
            }
        }
    }

    /* Mount /proc */
    n = snprintf(dst, sizeof(dst), "%s/proc", spec->rootfs);
    if (n > 0 && (size_t)n < sizeof(dst)) {
        mkdir_p_owned(spec->rootfs, dst, spec->has_app_uid, spec->app_uid, spec->app_gid);
        if (mount("proc", dst, "proc", 0, NULL) != 0) {
            if (mount("/proc", dst, NULL, MS_BIND, NULL) != 0) {
                fprintf(stderr, "phase-chroot: mount /proc failed: %s\n", strerror(errno));
                _exit(125);
            }
        }
    }

    /* Best-effort /sys */
    n = snprintf(dst, sizeof(dst), "%s/sys", spec->rootfs);
    if (n > 0 && (size_t)n < sizeof(dst)) {
        struct stat st;
        if (lstat(dst, &st) == 0 && S_ISDIR(st.st_mode)) {
            (void)mount("/sys", dst, NULL, MS_BIND, NULL);
        }
    }

    /* Bind-mount storage & exchange directories */
    for (int i = 0; i < spec->mountc; i++) {
        const char *host = spec->mounts[i].host;
        const char *guest = spec->mounts[i].guest;
        if (!host || !guest || host[0] != '/' || guest[0] != '/') continue;
        struct stat hst;
        if (stat(host, &hst) != 0 || !S_ISDIR(hst.st_mode)) continue;

        n = snprintf(dst, sizeof(dst), "%s%s", spec->rootfs, guest);
        if (n <= 0 || (size_t)n >= sizeof(dst)) continue;
        struct stat dst_st;
        if (lstat(dst, &dst_st) == 0 && S_ISLNK(dst_st.st_mode)) {
            /* Existing symlink inside rootfs (e.g. /sdcard -> /storage/emulated/0): keep it. */
            continue;
        }
        if (mkdir_p_owned(spec->rootfs, dst, spec->has_app_uid, spec->app_uid, spec->app_gid) != 0) {
            if (is_path_within(spec->cwd, guest)) {
                fprintf(stderr, "phase-chroot: failed to prepare mountpoint %s\n", guest);
                _exit(125);
            }
            continue;
        }
        if (bind_mount_dir(host, dst, 1) != 0) {
            if (is_path_within(spec->cwd, guest)) {
                fprintf(stderr, "phase-chroot: failed to mount %s: %s\n", host, strerror(errno));
                _exit(125);
            }
        }
    }

    if (chdir(spec->rootfs) != 0 || chroot(spec->rootfs) != 0) {
        fprintf(stderr, "phase-chroot: chroot(%s) failed: %s\n", spec->rootfs, strerror(errno));
        _exit(125);
    }
    if (chdir(spec->cwd) != 0) {
        fprintf(stderr, "phase-chroot: chdir(%s) failed: %s\n", spec->cwd, strerror(errno));
        _exit(125);
    }

    /* Ensure Android AID_INET (3003) & AID_NET_RAW (3004) supplementary groups for sockets. */
    const gid_t net_groups[2] = {3003, 3004};
    if (setgroups(2, net_groups) != 0) {
        /* Best-effort; UID 0 kernels without paranoid network do not require it. */
    }
    ensure_chroot_etc_groups();

    execve(spec->executable, spec->argv, spec->envp);
    fprintf(stderr, "phase-chroot: execve(%s) failed: %s\n", spec->executable, strerror(errno));
    _exit(127);
}

static int supervise(
    const char *result_path,
    void (*run_child)(void *ctx),
    void *ctx,
    int fix_result_owner,
    uid_t app_uid,
    gid_t app_gid,
    const char *fix_owner_dir
) {
    signal(SIGTERM, stop_handler);
    signal(SIGINT, stop_handler);
    signal(SIGPIPE, SIG_IGN);
    prctl(PR_SET_CHILD_SUBREAPER, 1, 0, 0, 0);
    pid_t parent = getppid();
    if (prctl(PR_SET_PDEATHSIG, SIGTERM) || getppid() != parent) return 125;

    uint32_t words[] = {0x50484153u, (uint32_t)getpid()};
    if (write(STDOUT_FILENO, words, sizeof(words)) != sizeof(words)) return 125;

    int ready[2];
    if (pipe(ready)) return 125;
    pid_t supervisor = getpid();
    pid_t child = fork();
    if (child < 0) return 125;
    if (child == 0) {
        close(ready[0]);
        signal(SIGTERM, SIG_DFL);
        signal(SIGINT, SIG_DFL);
        if (setsid() < 0) _exit(125);
        prctl(PR_SET_PDEATHSIG, SIGKILL);
        if (getppid() != supervisor) _exit(125);
        char ok = 1;
        if (write(ready[1], &ok, 1) != 1) _exit(125);
        close(ready[1]);
        run_child(ctx);
        _exit(127);
    }
    close(ready[1]);
    char ok;
    if (read(ready[0], &ok, 1) != 1) {
        kill(child, SIGKILL);
        waitpid(child, NULL, 0);
        return 125;
    }
    close(ready[0]);

    int main_status = 0;
    int main_done = 0;
    long deadline = 0;
    for (;;) {
        int status;
        pid_t pid = waitpid(-1, &status, WNOHANG);
        if (pid > 0) {
            if (pid == child) { main_status = status; main_done = 1; }
            continue;
        }
        if (pid < 0 && errno == ECHILD) break;
        if ((stopped || main_done) && !deadline) {
            kill(-child, SIGTERM);
            kill_children(SIGTERM);
            deadline = millis() + 800;
        }
        if (deadline && millis() >= deadline) {
            kill(-child, SIGKILL);
            kill_children(SIGKILL);
        }
        struct timespec pause = {0, 10000000};
        nanosleep(&pause, NULL);
    }

    if (fix_owner_dir && fix_result_owner) {
        fix_owner_tree(fix_owner_dir, app_uid, app_gid);
    }

    int exit_code = WIFEXITED(main_status) ? WEXITSTATUS(main_status) : 128 + WTERMSIG(main_status);
    FILE *result = fopen(result_path, "w");
    if (result) {
        fprintf(result, "%d %d\n",
                WIFEXITED(main_status) ? WEXITSTATUS(main_status) : -1,
                WIFSIGNALED(main_status) ? WTERMSIG(main_status) : 0);
        fclose(result);
        if (fix_result_owner) {
            (void)chmod(result_path, 0644);
            (void)chown(result_path, app_uid, app_gid);
        }
    }
    return exit_code;
}

static void run_direct_child(void *ctx) {
    char **child_argv = (char **)ctx;
    execv(child_argv[0], child_argv);
    _exit(127);
}

static void run_chroot_child(void *ctx) {
    const struct chroot_spec *spec = (const struct chroot_spec *)ctx;
    exec_root_chroot(spec);
}

static volatile pid_t pty_child_pid;
static void pty_forward_handler(int sig) {
    pid_t target = pty_child_pid;
    if (target > 0) {
        kill(target, sig);
    }
}

static int run_root_chroot_pty(const struct chroot_spec *spec) {
    if (!spec->fix_owner_dir || !spec->has_app_uid) {
        /* Direct exec preserves the inherited PTY session and controlling terminal. */
        exec_root_chroot(spec);
        return 127;
    }

    sigset_t block_mask, old_mask;
    sigemptyset(&block_mask);
    sigaddset(&block_mask, SIGTERM);
    sigaddset(&block_mask, SIGHUP);
    sigprocmask(SIG_BLOCK, &block_mask, &old_mask);

    pid_t child = fork();
    if (child < 0) {
        sigprocmask(SIG_SETMASK, &old_mask, NULL);
        fprintf(stderr, "phase-chroot: fork failed: %s\n", strerror(errno));
        return 125;
    }
    if (child == 0) {
        /* Restore inherited signal mask before exec; keep controlling PTY. */
        sigprocmask(SIG_SETMASK, &old_mask, NULL);
        exec_root_chroot(spec);
        _exit(127);
    }

    pty_child_pid = child;
    signal(SIGINT, SIG_IGN);
    signal(SIGQUIT, SIG_IGN);
    signal(SIGTSTP, SIG_IGN);
    signal(SIGTTIN, SIG_IGN);
    signal(SIGTTOU, SIG_IGN);
    signal(SIGTERM, pty_forward_handler);
    signal(SIGHUP, pty_forward_handler);
    sigprocmask(SIG_SETMASK, &old_mask, NULL);

    int status = 0;
    pid_t waited;
    do {
        waited = waitpid(child, &status, 0);
    } while (waited < 0 && errno == EINTR);
    pty_child_pid = 0;

    fix_owner_tree(spec->fix_owner_dir, spec->app_uid, spec->app_gid);
    if (waited < 0) return 125;
    if (WIFEXITED(status)) return WEXITSTATUS(status);
    if (WIFSIGNALED(status)) return 128 + WTERMSIG(status);
    return 1;
}

int main(int argc, char **argv) {
    if (argc == 5 && strcmp(argv[1], "--fix-owner") == 0) {
        if (geteuid() != 0) return 126;
        uid_t uid = (uid_t)strtoul(argv[3], NULL, 10);
        gid_t gid = (gid_t)strtoul(argv[4], NULL, 10);
        fix_owner_tree(argv[2], uid, gid);
        return 0;
    }

    if (argc == 3 && strcmp(argv[1], "--root-chroot-pty") == 0) {
        if (geteuid() != 0) {
            fprintf(stderr, "phase-chroot: root privileges required\n");
            return 126;
        }
        struct chroot_spec spec;
        if (load_chroot_spec(argv[2], &spec) != 0) return 125;
        int code = run_root_chroot_pty(&spec);
        free(spec.raw);
        return code;
    }

    if (argc == 4 && strcmp(argv[1], "--root-chroot") == 0) {
        if (geteuid() != 0) {
            fprintf(stderr, "phase-chroot: root privileges required\n");
            return 126;
        }
        struct chroot_spec spec;
        if (load_chroot_spec(argv[3], &spec) != 0) return 125;
        int code = supervise(
            argv[2],
            run_chroot_child,
            &spec,
            spec.has_app_uid,
            spec.app_uid,
            spec.app_gid,
            spec.fix_owner_dir
        );
        free(spec.raw);
        return code;
    }

    if (argc < 3) return 125;
    return supervise(argv[1], run_direct_child, argv + 2, 0, 0, 0, NULL);
}
