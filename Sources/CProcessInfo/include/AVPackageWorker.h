#include <sys/types.h>
// Returns a child process-group leader, or -1. All arguments are fixed by the daemon.
pid_t av_spawn_package_worker(const char *executable, const char *job, const char *formula,
                             uid_t uid, gid_t gid, int log_fd, int lock_fd);
