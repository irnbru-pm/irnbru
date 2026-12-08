#include <sys/types.h>
#include <stdint.h>
static const int IRNBRU_MAX_BOTTLE_FILE_BYTES = 1024 * 1024 * 1024;
// Returns a child process-group leader, or -1. All arguments are fixed by the daemon.
pid_t av_spawn_package_worker(const char *executable, const char *job, const char *formula,
                             uid_t uid, gid_t gid, int log_fd, int lock_fd, int approval_fd);

int64_t av_package_worker_footprint(pid_t pid);

// Executes a sealed loader query as the preparation account. Returns captured byte count or -1.
int av_query_loaders(const char *query, const char *profile, const char *libraries,
                     const char *modules, uid_t uid, gid_t gid, char *output, int capacity);
