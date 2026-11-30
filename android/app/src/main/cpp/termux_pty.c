// Vendored from termux-app (GPL-3.0):
//   terminal-emulator/src/main/jni/termux.c
//   https://github.com/termux/termux-app
// Only change: the JNI class is renamed com.termux.terminal.JNI ->
// com.orailnoor.privatelm.GuestPty (see GuestPty.kt).
// Build (NDK 28, aarch64, 16 KB pages) — scripts/build-termux.sh does this:
//   aarch64-linux-android33-clang -shared -fPIC -O2 -D_GNU_SOURCE \
//     -Wl,-z,max-page-size=16384 -o libtermux.so termux_pty.c
//
// Bionic exposes POSIX_SPAWN_SETSID (used below) only under __USE_GNU,
// which _GNU_SOURCE enables. Without it the source does not compile.
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <jni.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/wait.h>
#include <termios.h>
#include <unistd.h>

#define TERMUX_UNUSED(x) x __attribute__((__unused__))
#ifdef __APPLE__
# define LACKS_PTSNAME_R
#endif

static int throw_runtime_exception(JNIEnv* env, char const* message)
{
    jclass exClass = (*env)->FindClass(env, "java/lang/RuntimeException");
    (*env)->ThrowNew(env, exClass, message);
    return -1;
}

static int create_subprocess(JNIEnv* env,
        char const* cmd,
        char const* TERMUX_UNUSED(cwd),
        char* const argv[],
        char** envp,
        int* pProcessId,
        jint rows,
        jint columns,
        jint cell_width,
        jint cell_height)
{
    int ptm = open("/dev/ptmx", O_RDWR | O_CLOEXEC);
    if (ptm < 0) return throw_runtime_exception(env, "Cannot open /dev/ptmx");

#ifdef LACKS_PTSNAME_R
    char* devname;
#else
    char devname[64];
#endif
    if (grantpt(ptm) || unlockpt(ptm) ||
#ifdef LACKS_PTSNAME_R
            (devname = ptsname(ptm)) == NULL
#else
            ptsname_r(ptm, devname, sizeof(devname))
#endif
       ) {
        return throw_runtime_exception(env, "Cannot grantpt()/unlockpt()/ptsname_r() on /dev/ptmx");
    }

    // Enable UTF-8 mode and disable flow control to prevent Ctrl+S from locking up the display.
    struct termios tios;
    tcgetattr(ptm, &tios);
    tios.c_iflag |= IUTF8;
    tios.c_iflag &= ~(IXON | IXOFF);
    tcsetattr(ptm, TCSANOW, &tios);

    /** Set initial winsize. */
    struct winsize sz = { .ws_row = (unsigned short) rows, .ws_col = (unsigned short) columns, .ws_xpixel = (unsigned short) (columns * cell_width), .ws_ypixel = (unsigned short) (rows * cell_height)};
    ioctl(ptm, TIOCSWINSZ, &sz);

    // Spawn with posix_spawn, NOT fork(). fork() from the Flutter/Dart
    // process is unreliable (proven on-device 2026-11-29: the guest
    // session dies silently right after proot's bind setup, and a
    // ProcessBuilder fork can hang forever in builder.start(); the
    // same proot/guest/argv/env works fine from a plain C process).
    // posix_spawn is the spawn path Android documents for
    // multithreaded apps: it creates the child without running the
    // parent's atfork handlers in a forked copy.
    // The child gets: a new session (setsid), all signals unblocked,
    // the pts slave as stdin/stdout/stderr, and exactly envp as its
    // environment. The old chdir(cwd) is dropped — cwd is a guest
    // path (/home/agent) that does not exist on the host, so it
    // always failed and only printed a confusing perror line.
    // The ptm was opened O_CLOEXEC, so posix_spawn closes it in the
    // child automatically (the old code closed it by hand).
    posix_spawnattr_t attr;
    posix_spawn_file_actions_t actions;
    if (posix_spawnattr_init(&attr) != 0 ||
        posix_spawn_file_actions_init(&actions) != 0) {
        return throw_runtime_exception(env, "posix_spawn init failed");
    }
    sigset_t empty_mask;
    sigemptyset(&empty_mask);
    posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETSID | POSIX_SPAWN_SETSIGMASK);
    posix_spawnattr_setsigmask(&attr, &empty_mask);
    // Open the pts slave as fd 10 in the child, then wire it to
    // 0/1/2 and close the spare. (addopen dup2's over fd 10 if the
    // parent happened to have it open; the child is about to exec,
    // so losing one inherited fd is harmless.)
    if (posix_spawn_file_actions_addopen(&actions, 10, devname, O_RDWR, 0) != 0 ||
        posix_spawn_file_actions_adddup2(&actions, 10, 0) != 0 ||
        posix_spawn_file_actions_adddup2(&actions, 10, 1) != 0 ||
        posix_spawn_file_actions_adddup2(&actions, 10, 2) != 0 ||
        posix_spawn_file_actions_addclose(&actions, 10) != 0) {
        posix_spawnattr_destroy(&attr);
        posix_spawn_file_actions_destroy(&actions);
        return throw_runtime_exception(env, "posix_spawn file actions failed");
    }
    pid_t pid = 0;
    int spawn_err = posix_spawn(&pid, cmd, &actions, &attr, argv, envp);
    posix_spawnattr_destroy(&attr);
    posix_spawn_file_actions_destroy(&actions);
    if (spawn_err != 0) {
        char* error_message;
        if (asprintf(&error_message, "posix_spawn(\"%s\"): %s", cmd, strerror(spawn_err)) == -1)
            error_message = "posix_spawn()";
        return throw_runtime_exception(env, error_message);
    }
    *pProcessId = (int) pid;
    return ptm;
}

JNIEXPORT jint JNICALL Java_com_orailnoor_privatelm_GuestPty_createSubprocess(
        JNIEnv* env,
        jclass TERMUX_UNUSED(clazz),
        jstring cmd,
        jstring cwd,
        jobjectArray args,
        jobjectArray envVars,
        jintArray processIdArray,
        jint rows,
        jint columns,
        jint cell_width,
        jint cell_height)
{
    jsize size = args ? (*env)->GetArrayLength(env, args) : 0;
    char** argv = NULL;
    if (size > 0) {
        argv = (char**) malloc((size + 1) * sizeof(char*));
        if (!argv) return throw_runtime_exception(env, "Couldn't allocate argv array");
        for (int i = 0; i < size; ++i) {
            jstring arg_java_string = (jstring) (*env)->GetObjectArrayElement(env, args, i);
            char const* arg_utf8 = (*env)->GetStringUTFChars(env, arg_java_string, NULL);
            if (!arg_utf8) return throw_runtime_exception(env, "GetStringUTFChars() failed for argv");
            argv[i] = strdup(arg_utf8);
            (*env)->ReleaseStringUTFChars(env, arg_java_string, arg_utf8);
        }
        argv[size] = NULL;
    }

    size = envVars ? (*env)->GetArrayLength(env, envVars) : 0;
    char** envp = NULL;
    if (size > 0) {
        envp = (char**) malloc((size + 1) * sizeof(char *));
        if (!envp) return throw_runtime_exception(env, "malloc() for envp array failed");
        for (int i = 0; i < size; ++i) {
            jstring env_java_string = (jstring) (*env)->GetObjectArrayElement(env, envVars, i);
            char const* env_utf8 = (*env)->GetStringUTFChars(env, env_java_string, 0);
            if (!env_utf8) return throw_runtime_exception(env, "GetStringUTFChars() failed for env");
            envp[i] = strdup(env_utf8);
            (*env)->ReleaseStringUTFChars(env, env_java_string, env_utf8);
        }
        envp[size] = NULL;
    }

    int procId = 0;
    char const* cmd_cwd = (*env)->GetStringUTFChars(env, cwd, NULL);
    char const* cmd_utf8 = (*env)->GetStringUTFChars(env, cmd, NULL);
    int ptm = create_subprocess(env, cmd_utf8, cmd_cwd, argv, envp, &procId, rows, columns, cell_width, cell_height);
    (*env)->ReleaseStringUTFChars(env, cwd, cmd_cwd);
    (*env)->ReleaseStringUTFChars(env, cmd, cmd_utf8);

    if (argv) {
        for (char** tmp = argv; *tmp; ++tmp) free(*tmp);
        free(argv);
    }
    if (envp) {
        for (char** tmp = envp; *tmp; ++tmp) free(*tmp);
        free(envp);
    }

    int* pProcId = (int*) (*env)->GetPrimitiveArrayCritical(env, processIdArray, NULL);
    if (!pProcId) return throw_runtime_exception(env, "JNI call GetPrimitiveArrayCritical(processIdArray, &isCopy) failed");

    *pProcId = procId;
    (*env)->ReleasePrimitiveArrayCritical(env, processIdArray, pProcId, 0);

    return ptm;
}

JNIEXPORT void JNICALL Java_com_orailnoor_privatelm_GuestPty_setPtyWindowSize(JNIEnv* TERMUX_UNUSED(env), jclass TERMUX_UNUSED(clazz), jint fd, jint rows, jint cols, jint cell_width, jint cell_height)
{
    struct winsize sz = { .ws_row = (unsigned short) rows, .ws_col = (unsigned short) cols, .ws_xpixel = (unsigned short) (cols * cell_width), .ws_ypixel = (unsigned short) (rows * cell_height) };
    ioctl(fd, TIOCSWINSZ, &sz);
}

JNIEXPORT void JNICALL Java_com_orailnoor_privatelm_GuestPty_setPtyUTF8Mode(JNIEnv* TERMUX_UNUSED(env), jclass TERMUX_UNUSED(clazz), jint fd)
{
    struct termios tios;
    tcgetattr(fd, &tios);
    if ((tios.c_iflag & IUTF8) == 0) {
        tios.c_iflag |= IUTF8;
        tcsetattr(fd, TCSANOW, &tios);
    }
}

JNIEXPORT jint JNICALL Java_com_orailnoor_privatelm_GuestPty_waitFor(JNIEnv* TERMUX_UNUSED(env), jclass TERMUX_UNUSED(clazz), jint pid)
{
    int status;
    waitpid(pid, &status, 0);
    if (WIFEXITED(status)) {
        return WEXITSTATUS(status);
    } else if (WIFSIGNALED(status)) {
        return -WTERMSIG(status);
    } else {
        // Should never happen - waitpid(2) says "One of the first three macros will evaluate to a non-zero (true) value".
        return 0;
    }
}

JNIEXPORT void JNICALL Java_com_orailnoor_privatelm_GuestPty_close(JNIEnv* TERMUX_UNUSED(env), jclass TERMUX_UNUSED(clazz), jint fileDescriptor)
{
    close(fileDescriptor);
}

// ── GuestSpawn: posix_spawn for the agent's pipe session ────────────
// Same reason as createSubprocess above: fork() from the Flutter/Dart
// process is unreliable (silent 255 death, builder.start() hang), so
// the agent session is spawned with posix_spawn too. The two pipes
// give the Kotlin side a stdin (write) and a merged stdout+stderr
// (read), exactly like ProcessBuilder with redirectErrorStream(true).

static char** guestspawn_strings(JNIEnv* env, jobjectArray array, jsize* out_len)
{
    jsize size = array ? (*env)->GetArrayLength(env, array) : 0;
    char** out = (char**) malloc((size + 1) * sizeof(char*));
    if (!out) return NULL;
    for (int i = 0; i < size; ++i) {
        jstring s = (jstring) (*env)->GetObjectArrayElement(env, array, i);
        char const* utf8 = (*env)->GetStringUTFChars(env, s, NULL);
        if (!utf8) {
            for (int j = 0; j < i; ++j) free(out[j]);
            free(out);
            return NULL;
        }
        out[i] = strdup(utf8);
        (*env)->ReleaseStringUTFChars(env, s, utf8);
    }
    out[size] = NULL;
    if (out_len) *out_len = size;
    return out;
}

static void guestspawn_free_strings(char** strings)
{
    if (!strings) return;
    for (char** tmp = strings; *tmp; ++tmp) free(*tmp);
    free(strings);
}

static void guestspawn_set_outfds(JNIEnv* env, jintArray outFds, int a, int b)
{
    jint* p = (jint*) (*env)->GetPrimitiveArrayCritical(env, outFds, NULL);
    if (!p) return;
    p[0] = a;
    p[1] = b;
    (*env)->ReleasePrimitiveArrayCritical(env, outFds, p, 0);
}

// Spawns argv with env, wiring a stdin pipe (parent writes) and a
// stdout pipe (parent reads, stderr merged into it). Returns the pid,
// or -1 on failure; outFds gets [stdinWriteFd, stdoutReadFd] on
// success, [-1, -1] on failure. The returned fds are owned by the
// caller (adopt them into ParcelFileDescriptors, close exactly once).
JNIEXPORT jint JNICALL Java_com_orailnoor_privatelm_GuestSpawn_spawnPipes(
        JNIEnv* env,
        jclass TERMUX_UNUSED(clazz),
        jobjectArray args,
        jobjectArray envVars,
        jintArray outFds)
{
    char** argv = guestspawn_strings(env, args, NULL);
    char** envp = guestspawn_strings(env, envVars, NULL);
    if (!argv || !envp) {
        guestspawn_free_strings(argv);
        guestspawn_free_strings(envp);
        guestspawn_set_outfds(env, outFds, -1, -1);
        return -1;
    }
    if (!argv[0]) {
        guestspawn_free_strings(argv);
        guestspawn_free_strings(envp);
        guestspawn_set_outfds(env, outFds, -1, -1);
        return -1;
    }
    int stdinPipe[2] = { -1, -1 };
    int stdoutPipe[2] = { -1, -1 };
    pid_t pid = 0;
    int spawn_err = -1;
    if (pipe(stdinPipe) == 0 && pipe(stdoutPipe) == 0) {
        // Close-on-exec on the parent ends so they never leak into a
        // later spawned child; the child ends are wired by file actions.
        fcntl(stdinPipe[1], F_SETFD, FD_CLOEXEC);
        fcntl(stdoutPipe[0], F_SETFD, FD_CLOEXEC);
        posix_spawnattr_t attr;
        posix_spawn_file_actions_t actions;
        if (posix_spawnattr_init(&attr) == 0 &&
            posix_spawn_file_actions_init(&actions) == 0) {
            sigset_t empty_mask;
            sigemptyset(&empty_mask);
            posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETSIGMASK);
            posix_spawnattr_setsigmask(&attr, &empty_mask);
            int ok = 0;
            ok |= posix_spawn_file_actions_adddup2(&actions, stdinPipe[0], 0);
            ok |= posix_spawn_file_actions_adddup2(&actions, stdoutPipe[1], 1);
            ok |= posix_spawn_file_actions_adddup2(&actions, stdoutPipe[1], 2);
            ok |= posix_spawn_file_actions_addclose(&actions, stdinPipe[0]);
            ok |= posix_spawn_file_actions_addclose(&actions, stdinPipe[1]);
            ok |= posix_spawn_file_actions_addclose(&actions, stdoutPipe[0]);
            ok |= posix_spawn_file_actions_addclose(&actions, stdoutPipe[1]);
            spawn_err = ok ? -1 : posix_spawn(&pid, argv[0], &actions, &attr, argv, envp);
            posix_spawnattr_destroy(&attr);
            posix_spawn_file_actions_destroy(&actions);
        }
    }
    guestspawn_free_strings(argv);
    guestspawn_free_strings(envp);
    if (spawn_err != 0 || pid <= 0) {
        if (stdinPipe[0] >= 0) close(stdinPipe[0]);
        if (stdinPipe[1] >= 0) close(stdinPipe[1]);
        if (stdoutPipe[0] >= 0) close(stdoutPipe[0]);
        if (stdoutPipe[1] >= 0) close(stdoutPipe[1]);
        guestspawn_set_outfds(env, outFds, -1, -1);
        return -1;
    }
    // Parent keeps only the ends it uses; closing the child ends
    // here is what makes EOF work when the child exits.
    close(stdinPipe[0]);
    close(stdoutPipe[1]);
    guestspawn_set_outfds(env, outFds, stdinPipe[1], stdoutPipe[0]);
    return (jint) pid;
}

// Non-blocking waitpid: -2 while the child is still running, -1 on
// error (e.g. already reaped), otherwise the exit code, or
// -signal when the child was killed by a signal.
JNIEXPORT jint JNICALL Java_com_orailnoor_privatelm_GuestSpawn_waitPid(
        JNIEnv* TERMUX_UNUSED(env),
        jclass TERMUX_UNUSED(clazz),
        jint pid)
{
    int status = 0;
    pid_t r = waitpid((pid_t) pid, &status, WNOHANG);
    if (r == 0) return -2;
    if (r < 0) return -1;
    if (WIFEXITED(status)) return WEXITSTATUS(status);
    if (WIFSIGNALED(status)) return -WTERMSIG(status);
    return 0;
}

JNIEXPORT jint JNICALL Java_com_orailnoor_privatelm_GuestSpawn_killPid(
        JNIEnv* TERMUX_UNUSED(env),
        jclass TERMUX_UNUSED(clazz),
        jint pid,
        jint sig)
{
    return kill((pid_t) pid, (int) sig) == 0 ? 0 : -1;
}
