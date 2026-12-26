// encore-muse-memory: keep a higher jetsam limit on Muse's HatchApp while it starts.
#include <stdbool.h>
#include <stdint.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <signal.h>
#include <errno.h>
#include <sys/syslog.h>

extern int memorystatus_control(uint32_t command, int32_t pid, uint32_t flags, void *buffer, size_t buffersize);
extern int proc_listallpids(void *buffer, int buffersize);
extern int proc_pidpath(int pid, void *buffer, uint32_t buffersize);

enum { SET_TASK_LIMIT = 6, LIMIT_MB = 5120, MAX_PIDS = 4096, MAX_TARGETS = 32 };

static int pids[MAX_PIDS];
static int targets[MAX_TARGETS];
static int target_count;
static int logged[MAX_TARGETS];

static bool is_muse(const char *path) {
    return strstr(path, "/HatchApp.app/HatchApp") != NULL;
}

static void scan_targets(void) {
    int n = proc_listallpids(pids, sizeof pids);
    if (n <= 0) return;
    if (n > MAX_PIDS) n = MAX_PIDS;
    for (int i = 0; i < n && target_count < MAX_TARGETS; i++) {
        bool seen = false;
        for (int j = 0; j < target_count; j++) if (targets[j] == pids[i]) seen = true;
        if (seen) continue;
        char path[1024];
        if (proc_pidpath(pids[i], path, sizeof path) <= 0) continue;
        if (is_muse(path)) {
            targets[target_count] = pids[i];
            logged[target_count] = 0;
            target_count++;
            syslog(LOG_NOTICE, "encore-muse-memory: found HatchApp pid=%d", pids[i]);
        }
    }
}

int main(void) {
    signal(SIGPIPE, SIG_IGN);
    syslog(LOG_NOTICE, "encore-muse-memory: started uid=%d", getuid());
    int tick = 0;
    for (;;) {
        if (target_count == 0 || (tick++ % 25) == 0) scan_targets();
        int alive = 0;
        for (int i = 0; i < target_count; i++) {
            int pid = targets[i];
            char path[1024];
            if (proc_pidpath(pid, path, sizeof path) <= 0 || !is_muse(path)) continue;
            int ret = memorystatus_control(SET_TASK_LIMIT, pid, LIMIT_MB, NULL, 0);
            if (!logged[i]) {
                syslog(LOG_NOTICE, "encore-muse-memory: SET_TASK_LIMIT pid=%d mb=%d ret=%d errno=%d", pid, LIMIT_MB, ret, errno);
                logged[i] = 1;
            }
            targets[alive++] = pid;
            logged[alive - 1] = logged[i];
        }
        target_count = alive;
        usleep(target_count ? 2000 : 100000);
    }
}
