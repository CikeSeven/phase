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
