#include "AVPackageWorker.h"
#include <errno.h>
#include <fcntl.h>
#include <grp.h>
#include <poll.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

// sandbox-exec applies Seatbelt before env supplies dyld's sealed-library search path.
// Only the pipe survives exec. The loaded modules have the same profile as the query.
int av_run_index_tool(const char *query, const char *profile, const char *libraries,
                      const char *arguments, uid_t uid, gid_t gid, char *output, int capacity) {
    if (!uid || !gid || capacity <= 0 || capacity > IRNBRU_MAX_INDEX_OUTPUT_BYTES) return -1;
    char *names = strdup(arguments);
    if (!names) return -1;
    char *args[137] = {"sandbox-exec", "-p", (char *)profile, "/usr/bin/env",
                       (char *)libraries, (char *)query};
    size_t count = 6;
    char *cursor = names;
    while (cursor && count < 134) args[count++] = strsep(&cursor, "\n");
    int channel[2];
    if (cursor || pipe(channel) != 0) { free(names); return -1; }
    int maxfd = getdtablesize();
    pid_t pid = fork();
    if (!pid) {
        char *const environment[] = {"LANG=C", "HOME=/var/empty", NULL};
        struct rlimit cpu = {8, 8}, core = {0, 0}, file = {8388608, 8388608};
        if (geteuid() == 0 && (setgroups(0, NULL) || setgid(gid) || setuid(uid))) _exit(126);
        if (getuid() != uid || geteuid() != uid || getgid() != gid || getegid() != gid) _exit(120);
        if (setsid() < 0 || chdir("/")) _exit(121);
        if (setrlimit(RLIMIT_CPU, &cpu)) _exit(122);
        if (setrlimit(RLIMIT_CORE, &core)) _exit(123);
        if (setrlimit(RLIMIT_FSIZE, &file)) _exit(124);
        int null = open("/dev/null", O_RDWR);
        if (null < 0 || dup2(null, 0) < 0 || dup2(channel[1], 1) < 0 || dup2(null, 2) < 0) _exit(126);
        for (int fd = 3; fd < maxfd; ++fd) close(fd);
        execve("/usr/bin/sandbox-exec", args, environment);
        _exit(127);
    }
    free(names);
    close(channel[1]);
    if (pid < 0) { close(channel[0]); return -1; }
    int size = 0, status = 0, result = -1;
    uint64_t deadline = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + 15000000000ULL;
    struct pollfd pipefd = {channel[0], POLLIN, 0};
    while (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) < deadline && size < capacity) {
        int ready = poll(&pipefd, 1, 100);
        if (ready < 0 && errno != EINTR) break;
        if (ready <= 0) continue;
        ssize_t bytes = read(channel[0], output + size, capacity - size);
        if (bytes < 0 && errno != EINTR) break;
        if (bytes > 0) size += (int)bytes;
        if (!bytes) {
            pid_t exited = waitpid(pid, &status, WNOHANG);
            if (exited == pid) {
                if (WIFEXITED(status)) result = WEXITSTATUS(status) == 0 ? size : -100 - WEXITSTATUS(status);
                else if (WIFSIGNALED(status)) result = -400 - WTERMSIG(status);
                pid = 0;
                break;
            }
            if (exited < 0 && errno != EINTR) break;
            usleep(10000);
        }
    }
    if (pid > 0) {
        kill(pid, SIGKILL);
        while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
    }
    close(channel[0]);
    return result;
}
