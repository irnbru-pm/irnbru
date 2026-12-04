#include "CProcessInfo.h"
#include <spawn.h>
#include <signal.h>
#include <pthread.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
int av_spawn_script(const char *interpreter, char *const argv[], char *const envp[], int script_fd, pid_t *pid) {
    posix_spawnattr_t attr;
    posix_spawn_file_actions_t actions;
    int error = posix_spawnattr_init(&attr);
    if (error) return error;
    error = posix_spawn_file_actions_init(&actions);
    if (error) { posix_spawnattr_destroy(&attr); return error; }
    short flags = POSIX_SPAWN_START_SUSPENDED | POSIX_SPAWN_CLOEXEC_DEFAULT;
    if (script_fd < 0) {
        // Runtime supervisors such as uv must receive SIGCHLD to reap their interpreter.
        sigset_t mask;
        error = pthread_sigmask(SIG_SETMASK, NULL, &mask);
        if (!error) {
            sigdelset(&mask, SIGCHLD);
            error = posix_spawnattr_setsigmask(&attr, &mask);
            flags |= POSIX_SPAWN_SETSIGMASK;
        }
    }
    if (!error) error = posix_spawnattr_setflags(&attr, flags);
    if (!error && script_fd >= 0) {
        // A same-descriptor dup2 leaves close-on-exec set.
        if (script_fd == 3) error = posix_spawn_file_actions_addinherit_np(&actions, 3);
        else error = posix_spawn_file_actions_adddup2(&actions, script_fd, 3);
    }
    for (int fd = 0; fd < 3 && !error; ++fd) {
        if (fcntl(fd, F_GETFD) != -1) error = posix_spawn_file_actions_addinherit_np(&actions, fd);
    }
    if (!error) error = posix_spawn(pid, interpreter, &actions, &attr, argv, envp);
    posix_spawn_file_actions_destroy(&actions);
    posix_spawnattr_destroy(&attr);
    return error;
}
