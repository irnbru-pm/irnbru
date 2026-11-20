#include "AVPackageWorker.h"
#include <unistd.h>
#include <grp.h>
#include <sys/resource.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <libproc.h>
static void launch_failure(int fd, const char *operation, size_t length) {
    int error = errno;
    char digits[16]; size_t count = 0;
    do { digits[count++] = '0' + error % 10; error /= 10; } while (error && count < sizeof(digits));
    (void)write(fd, operation, length);
    (void)write(fd, ": errno ", 8);
    while (count) (void)write(fd, &digits[--count], 1);
    (void)write(fd, "\n", 1);
    _exit(126);
}
#define REQUIRE(test, label) do { if (!(test)) launch_failure(log_fd, label, sizeof(label) - 1); } while (0)

pid_t av_spawn_package_worker(const char *executable, const char *job, const char *formula,
                             uid_t uid, gid_t gid, int log_fd, int lock_fd, int approval_fd) {
    if (geteuid() != 0 || uid == 0 || gid == 0) return -1;
    // Construct all data before fork; the child uses only async-signal-safe operations.
    char names[8193];
    if (strlcpy(names, formula, sizeof(names)) >= sizeof(names)) return -1;
    size_t name_count = 1;
    for (const char *p = names; *p; ++p) if (*p == '\n') ++name_count;
    char **args = calloc(3 + name_count + 1, sizeof(*args));
    if (!args) return -1;
    args[0] = (char *)executable;
    args[1] = "--isolated";
    args[2] = (char *)job;
    char *remaining = names;
    size_t count = 3;
    while (remaining) {
        args[count++] = strsep(&remaining, "\n");
    }
    char *const env[] = {"PATH=/Library/Developer/CommandLineTools/usr/bin:/usr/bin:/bin:/usr/sbin:/sbin", "HOME=/var/empty", "LANG=C", NULL};
    int maximum_fd = getdtablesize();
    pid_t child = fork();
    if (child != 0) {
        free(args);
        return child;
    }
    struct rlimit file = {IRNBRU_MAX_BOTTLE_FILE_BYTES, IRNBRU_MAX_BOTTLE_FILE_BYTES};
    struct rlimit children = {32, 32};
    struct rlimit cpu = {300, 300}, descriptors = {256, 256}, core = {0, 0};
    REQUIRE(setsid() >= 0, "create worker session");
    REQUIRE(setgroups(0, NULL) == 0, "clear worker groups");
    REQUIRE(setgid(gid) == 0 && setuid(uid) == 0, "drop worker identity");
    REQUIRE(getuid() == uid && geteuid() == uid && getgid() == gid && getegid() == gid, "verify worker identity");
    REQUIRE(setrlimit(RLIMIT_FSIZE, &file) == 0, "limit worker file size");
    REQUIRE(setrlimit(RLIMIT_CPU, &cpu) == 0, "limit worker CPU");
    REQUIRE(setrlimit(RLIMIT_NPROC, &children) == 0, "limit worker processes");
    REQUIRE(setrlimit(RLIMIT_NOFILE, &descriptors) == 0, "limit worker descriptors");
    REQUIRE(setrlimit(RLIMIT_CORE, &core) == 0, "disable worker core dumps");
    REQUIRE(chdir(job) == 0, "enter worker directory");
    int input = approval_fd;
    REQUIRE(input >= 0 && dup2(input, 0) >= 0 && dup2(log_fd, 1) >= 0 && dup2(log_fd, 2) >= 0, "connect worker output");
    REQUIRE(dup2(lock_fd, 3) >= 0, "inherit worker lock");
    for (int fd = 4; fd < maximum_fd; fd++) close(fd);
    execve(executable, args, env);
    _exit(127);
}

int64_t av_package_worker_footprint(pid_t pid) {
    struct rusage_info_v4 info;
    if (proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&info) != 0) return -1;
    return (int64_t)info.ri_phys_footprint;
}
