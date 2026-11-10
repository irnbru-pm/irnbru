#include "AVPackageWorker.h"
#include <unistd.h>
#include <grp.h>
#include <sys/resource.h>
#include <fcntl.h>
#include <stdlib.h>

pid_t av_spawn_package_worker(const char *executable, const char *job, const char *formula,
                             uid_t uid, gid_t gid, int log_fd, int lock_fd) {
    if (geteuid() != 0 || uid == 0 || gid == 0) return -1;
    // Construct all data before fork; the child uses only async-signal-safe operations.
    char *const args[] = {(char *)executable, "--isolated", (char *)job, (char *)formula, NULL};
    char *const env[] = {"PATH=/Library/Developer/CommandLineTools/usr/bin:/usr/bin:/bin:/usr/sbin:/sbin", "HOME=/var/empty", "LANG=C", NULL};
    int maximum_fd = getdtablesize();
    pid_t child = fork();
    if (child != 0) return child;
    struct rlimit file = {256ULL * 1024 * 1024, 256ULL * 1024 * 1024};
    struct rlimit data = {1024ULL * 1024 * 1024, 1024ULL * 1024 * 1024};
    struct rlimit children = {32, 32};
    struct rlimit cpu = {300, 300}, descriptors = {256, 256}, core = {0, 0};
    if (setsid() < 0 || setgroups(0, NULL) != 0 || setgid(gid) != 0 || setuid(uid) != 0 ||
        getuid() != uid || geteuid() != uid || getgid() != gid || getegid() != gid ||
        setrlimit(RLIMIT_FSIZE, &file) || setrlimit(RLIMIT_CPU, &cpu) ||
        setrlimit(RLIMIT_NPROC, &children) || setrlimit(RLIMIT_DATA, &data) || setrlimit(RLIMIT_NOFILE, &descriptors) || setrlimit(RLIMIT_CORE, &core) || chdir(job)) _exit(126);
    int input = open("/dev/null", O_RDONLY);
    if (input < 0 || dup2(input, 0) < 0 || dup2(log_fd, 1) < 0 || dup2(log_fd, 2) < 0) _exit(126);
    if (dup2(lock_fd, 3) < 0) _exit(126);
    for (int fd = 4; fd < maximum_fd; fd++) close(fd);
    execve(executable, args, env);
    _exit(127);
}
