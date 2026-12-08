#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <jni.h>
#include <limits.h>
#include <signal.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <termios.h>
#include <unistd.h>

/*
 * Native POSIX PTY subprocess bridge for interactive terminals.
 *
 * Inputs: executable path, host cwd, argv, envp, initial rows/cols via JNI.
 * Outputs: master PTY fd + child session-leader pid, window resize (TIOCSWINSZ),
 *          waitpid status decoding, and process-group signalling.
 */

struct phase_dirent64 {
    uint64_t d_ino;
    int64_t d_off;
    unsigned short d_reclen;
    unsigned char d_type;
    char d_name[];
};

static int parse_non_negative_fd(const char *name) {
    if (!name || name[0] == '\0') return -1;
    int value = 0;
    for (size_t i = 0; name[i] != '\0'; i++) {
        if (name[i] < '0' || name[i] > '9') return -1;
        if (value > (INT_MAX - 9) / 10) return -1;
        value = value * 10 + (name[i] - '0');
    }
    return value;
}

static void close_inherited_fds(int keep_fd) {
    int dir_fd = open("/proc/self/fd", O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (dir_fd >= 0) {
        char buf[4096];
        for (;;) {
            long nread = syscall(SYS_getdents64, dir_fd, buf, sizeof(buf));
            if (nread <= 0) break;
            long pos = 0;
            while (pos < nread) {
                struct phase_dirent64 *d = (struct phase_dirent64 *)(buf + pos);
                if (d->d_reclen == 0) break;
                int fd = parse_non_negative_fd(d->d_name);
                if (fd > STDERR_FILENO && fd != dir_fd && fd != keep_fd) {
                    close(fd);
                }
                pos += d->d_reclen;
            }
        }
        close(dir_fd);
        return;
    }
    for (int fd = 3; fd < 1024; fd++) {
        if (fd != keep_fd) close(fd);
    }
}

static void free_string_array(char **arr, jsize count) {
    if (!arr) return;
    for (jsize i = 0; i < count; i++) {
        free(arr[i]);
    }
    free(arr);
}

static char **copy_java_string_array(JNIEnv *env, jobjectArray jarr, jsize *out_count) {
    *out_count = 0;
    if (!jarr) {
        char **empty = calloc(1, sizeof(char *));
        return empty;
    }
    jsize len = (*env)->GetArrayLength(env, jarr);
    if (len < 0) return NULL;
    char **result = calloc((size_t)len + 1, sizeof(char *));
    if (!result) return NULL;
    for (jsize i = 0; i < len; i++) {
        jstring item = (jstring)(*env)->GetObjectArrayElement(env, jarr, i);
        if (!item) {
            result[i] = strdup("");
        } else {
            const char *utf = (*env)->GetStringUTFChars(env, item, NULL);
            if (!utf) {
                (*env)->DeleteLocalRef(env, item);
                free_string_array(result, i);
                return NULL;
            }
            result[i] = strdup(utf);
            (*env)->ReleaseStringUTFChars(env, item, utf);
            (*env)->DeleteLocalRef(env, item);
        }
        if (!result[i]) {
            free_string_array(result, i);
            return NULL;
        }
    }
    result[len] = NULL;
    *out_count = len;
    return result;
}

static char *copy_java_string(JNIEnv *env, jstring jstr) {
    if (!jstr) return NULL;
    const char *utf = (*env)->GetStringUTFChars(env, jstr, NULL);
    if (!utf) return NULL;
    char *copy = strdup(utf);
    (*env)->ReleaseStringUTFChars(env, jstr, utf);
    return copy;
}

static jintArray make_result_pair(JNIEnv *env, jint first, jint second) {
    jintArray out = (*env)->NewIntArray(env, 2);
    if (!out) return NULL;
    jint values[2] = {first, second};
    (*env)->SetIntArrayRegion(env, out, 0, 2, values);
    return out;
}

static void write_errno_and_exit(int err_fd, int err_code, int exit_status) {
    (void)write(err_fd, &err_code, sizeof(err_code));
    close(err_fd);
    _exit(exit_status);
}

JNIEXPORT jintArray JNICALL
Java_app_xiangyue_phase_workspace_PtyNative_nativeCreateSubprocess(
    JNIEnv *env,
    jclass clazz,
    jstring j_cmd,
    jstring j_cwd,
    jobjectArray j_args,
    jobjectArray j_env,
    jint rows,
    jint cols
) {
    (void)clazz;
    char *cmd = copy_java_string(env, j_cmd);
    if ((*env)->ExceptionCheck(env)) {
        free(cmd);
        return NULL;
    }
    if (!cmd || cmd[0] == '\0') {
        free(cmd);
        return make_result_pair(env, -1, EINVAL);
    }
    char *cwd = copy_java_string(env, j_cwd);
    if ((*env)->ExceptionCheck(env)) {
        free(cmd);
        free(cwd);
        return NULL;
    }
    jsize argc = 0;
    jsize envc = 0;
    char **argv = copy_java_string_array(env, j_args, &argc);
    if ((*env)->ExceptionCheck(env)) {
        free(cmd);
        free(cwd);
        free_string_array(argv, argc);
        return NULL;
    }
    char **envp = copy_java_string_array(env, j_env, &envc);
    if ((*env)->ExceptionCheck(env)) {
        free(cmd);
        free(cwd);
        free_string_array(argv, argc);
        free_string_array(envp, envc);
        return NULL;
    }
    if (!argv || !envp || argc <= 0) {
        free(cmd);
        free(cwd);
        free_string_array(argv, argc);
        free_string_array(envp, envc);
        return make_result_pair(env, -1, ENOMEM);
    }

    int ptm = open("/dev/ptmx", O_RDWR | O_CLOEXEC);
    if (ptm < 0) {
        int err = errno;
        free(cmd);
        free(cwd);
        free_string_array(argv, argc);
        free_string_array(envp, envc);
        return make_result_pair(env, -1, err);
    }

    char devname[128];
    if (grantpt(ptm) != 0 || unlockpt(ptm) != 0 ||
        ptsname_r(ptm, devname, sizeof(devname)) != 0) {
        int err = errno;
        close(ptm);
        free(cmd);
        free(cwd);
        free_string_array(argv, argc);
        free_string_array(envp, envc);
        return make_result_pair(env, -1, err);
    }

    struct termios tios;
    if (tcgetattr(ptm, &tios) == 0) {
        tios.c_iflag |= IUTF8;
        (void)tcsetattr(ptm, TCSANOW, &tios);
    }

    struct winsize ws;
    memset(&ws, 0, sizeof(ws));
    ws.ws_row = (unsigned short)(rows > 0 && rows <= 500 ? rows : 24);
    ws.ws_col = (unsigned short)(cols > 0 && cols <= 500 ? cols : 80);
    (void)ioctl(ptm, TIOCSWINSZ, &ws);

    int exec_err_pipe[2];
    if (pipe2(exec_err_pipe, O_CLOEXEC) != 0) {
        int err = errno;
        close(ptm);
        free(cmd);
        free(cwd);
        free_string_array(argv, argc);
        free_string_array(envp, envc);
        return make_result_pair(env, -1, err);
    }

    pid_t pid = fork();
    if (pid < 0) {
        int err = errno;
        close(exec_err_pipe[0]);
        close(exec_err_pipe[1]);
        close(ptm);
        free(cmd);
        free(cwd);
        free_string_array(argv, argc);
        free_string_array(envp, envc);
        return make_result_pair(env, -1, err);
    }

    if (pid == 0) {
        /* Child process: async-signal-safe operations only. */
        sigset_t empty_mask;
        sigemptyset(&empty_mask);
        sigprocmask(SIG_SETMASK, &empty_mask, NULL);
        signal(SIGPIPE, SIG_DFL);
        signal(SIGINT, SIG_DFL);
        signal(SIGQUIT, SIG_DFL);
        signal(SIGTERM, SIG_DFL);
        signal(SIGHUP, SIG_DFL);
        signal(SIGCHLD, SIG_DFL);
        signal(SIGTSTP, SIG_DFL);
        signal(SIGTTIN, SIG_DFL);
        signal(SIGTTOU, SIG_DFL);

        close(ptm);
        close(exec_err_pipe[0]);

        if (setsid() < 0) {
            write_errno_and_exit(exec_err_pipe[1], errno, 126);
        }

        int pts = open(devname, O_RDWR);
        if (pts < 0) {
            write_errno_and_exit(exec_err_pipe[1], errno, 126);
        }
        (void)ioctl(pts, TIOCSCTTY, 0);

        if (dup2(pts, STDIN_FILENO) < 0 ||
            dup2(pts, STDOUT_FILENO) < 0 ||
            dup2(pts, STDERR_FILENO) < 0) {
            write_errno_and_exit(exec_err_pipe[1], errno, 126);
        }
        if (pts > STDERR_FILENO) {
            close(pts);
        }

        close_inherited_fds(exec_err_pipe[1]);

        if (cwd && cwd[0] != '\0') {
            if (chdir(cwd) != 0) {
                write_errno_and_exit(exec_err_pipe[1], errno, 126);
            }
        }

        execve(cmd, argv, envp);
        write_errno_and_exit(exec_err_pipe[1], errno, 127);
    }

    /* Parent process. */
    close(exec_err_pipe[1]);
    free(cmd);
    free(cwd);
    free_string_array(argv, argc);
    free_string_array(envp, envc);

    int child_errno = 0;
    ssize_t n;
    do {
        n = read(exec_err_pipe[0], &child_errno, sizeof(child_errno));
    } while (n < 0 && errno == EINTR);
    close(exec_err_pipe[0]);

    if (n > 0) {
        close(ptm);
        while (waitpid(pid, NULL, 0) < 0 && errno == EINTR) {}
        return make_result_pair(env, -1, child_errno != 0 ? child_errno : EIO);
    }

    return make_result_pair(env, (jint)ptm, (jint)pid);
}

JNIEXPORT jint JNICALL
Java_app_xiangyue_phase_workspace_PtyNative_nativeSetWindowSize(
    JNIEnv *env,
    jclass clazz,
    jint fd,
    jint rows,
    jint cols
) {
    (void)env;
    (void)clazz;
    if (fd < 0 || rows <= 0 || cols <= 0 || rows > 500 || cols > 500) {
        return -EINVAL;
    }
    struct winsize ws;
    memset(&ws, 0, sizeof(ws));
    ws.ws_row = (unsigned short)rows;
    ws.ws_col = (unsigned short)cols;
    if (ioctl(fd, TIOCSWINSZ, &ws) != 0) {
        return -errno;
    }
    return 0;
}

JNIEXPORT jint JNICALL
Java_app_xiangyue_phase_workspace_PtyNative_nativeWaitFor(
    JNIEnv *env,
    jclass clazz,
    jint pid
) {
    (void)env;
    (void)clazz;
    if (pid <= 0) return INT32_MIN;
    int status = 0;
    pid_t result;
    do {
        result = waitpid((pid_t)pid, &status, 0);
    } while (result < 0 && errno == EINTR);
    if (result < 0) return INT32_MIN;
    if (WIFEXITED(status)) return WEXITSTATUS(status);
    if (WIFSIGNALED(status)) return -WTERMSIG(status);
    return INT32_MIN;
}

JNIEXPORT jint JNICALL
Java_app_xiangyue_phase_workspace_PtyNative_nativeKillProcessGroup(
    JNIEnv *env,
    jclass clazz,
    jint pid,
    jint sig
) {
    (void)env;
    (void)clazz;
    if (pid <= 0 || sig <= 0) return -EINVAL;
    if (kill(-(pid_t)pid, sig) == 0) return 0;
    int err = errno;
    if (err == ESRCH && kill((pid_t)pid, sig) == 0) return 0;
    return -err;
}

JNIEXPORT void JNICALL
Java_app_xiangyue_phase_workspace_PtyNative_nativeCloseFd(
    JNIEnv *env,
    jclass clazz,
    jint fd
) {
    (void)env;
    (void)clazz;
    if (fd >= 0) {
        close(fd);
    }
}
