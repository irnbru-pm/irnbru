#include <sys/types.h>
#include <stdint.h>
static const int64_t IRNBRU_MAX_BOTTLE_FILE_BYTES = INT64_C(64) << 30;
static const int IRNBRU_MAX_INDEX_OUTPUT_BYTES = 16 * 1024 * 1024;
// Returns a child process-group leader, or -1. All arguments are fixed by the daemon.
pid_t av_spawn_package_worker(const char *executable, const char *job, const char *formula,
                             uid_t uid, gid_t gid, int log_fd, int lock_fd, int approval_fd);

int64_t av_package_worker_footprint(pid_t pid);

// Runs a sealed index tool in the supplied sandbox. Returns the captured byte count or a negative status.
int av_run_index_tool(const char *query, const char *profile, const char *libraries,
                      const char *arguments, uid_t uid, gid_t gid, char *output, int capacity);
