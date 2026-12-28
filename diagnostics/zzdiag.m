// zzdiag: a small diagnostic tweak. Logs the registers and the image of the instruction that made an app die
// (SIGILL / SIGSEGV / SIGBUS / SIGABRT / SIGTRAP / SIGFPE) to NSLog and to /private/var/tmp/zzdiag-<pid>.log,
// and says which images are loaded. Only for the app(s) its plist filters it to.
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static char gLog[256];

static void addline(const char *s) {
    NSLog(@"[zzdiag] %s", s);
    if (!gLog[0]) return;
    FILE *f = fopen(gLog, "a");
    if (f) { fputs(s, f); fputc('\n', f); fclose(f); chmod(gLog, 0644); }
}

static void image(const char *what, uint64_t addr, char *out, size_t cap) {
    Dl_info di;
    memset(&di, 0, sizeof di);
    if (addr && dladdr((void *)(uintptr_t)addr, &di) && di.dli_fname)
        snprintf(out, cap, "%s %s+0x%lx", what, di.dli_fname, (unsigned long)(addr - (uint64_t)(uintptr_t)di.dli_fbase));
    else
        snprintf(out, cap, "%s %p (no image)", what, (void *)(uintptr_t)addr);
}

static void handler(int sig, siginfo_t *info, void *ctx) {
    ucontext_t *uc = (ucontext_t *)ctx;
    if (!uc) _exit(1);
    const uint64_t pc = (uint64_t)uc->uc_mcontext->__ss.__pc;
    const uint64_t lr = (uint64_t)uc->uc_mcontext->__ss.__lr;
    const uint64_t sp = (uint64_t)uc->uc_mcontext->__ss.__sp;
    const uint64_t fp = (uint64_t)uc->uc_mcontext->__ss.__fp;
    const uint64_t far = (uint64_t)uc->uc_mcontext->__es.__far;
    const uint32_t esr = (uint32_t)uc->uc_mcontext->__es.__esr;
    char line[1400], a[600], b[600];
    image("pc", pc, a, sizeof a);
    image("lr", lr, b, sizeof b);
    snprintf(line, sizeof line, "SIGNAL %d code=%d si_addr=%p esr=0x%x far=%p", sig, info ? info->si_code : 0,
             info ? info->si_addr : 0, esr, (void *)(uintptr_t)far);
    addline(line);
    snprintf(line, sizeof line, "%s", a); addline(line);
    snprintf(line, sizeof line, "%s", b); addline(line);
    snprintf(line, sizeof line, "sp=%p fp=%p x0=%llx x1=%llx x2=%llx x3=%llx x8=%llx x16=%llx x20=%llx x29=%llx",
             (void *)(uintptr_t)sp, (void *)(uintptr_t)fp,
             uc->uc_mcontext->__ss.__x[0], uc->uc_mcontext->__ss.__x[1], uc->uc_mcontext->__ss.__x[2], uc->uc_mcontext->__ss.__x[3],
             uc->uc_mcontext->__ss.__x[8], uc->uc_mcontext->__ss.__x[16], uc->uc_mcontext->__ss.__x[20], uc->uc_mcontext->__ss.__x[29]);
    addline(line);
    _exit(1);
}

__attribute__((constructor)) static void zzdiag_start(void) {
    @autoreleasepool {
        NSString *bid = NSBundle.mainBundle.bundleIdentifier;
        snprintf(gLog, sizeof gLog, "/private/var/tmp/zzdiag-%d.log", getpid());
        char line[1024];
        snprintf(line, sizeof line, "loaded in %s (%s), pid %d", bid.UTF8String ?: "?", NSProcessInfo.processInfo.processName.UTF8String, getpid());
        addline(line);
        struct sigaction sa;
        memset(&sa, 0, sizeof sa);
        sa.sa_sigaction = handler;
        sa.sa_flags = SA_SIGINFO | SA_NODEFER;
        sigemptyset(&sa.sa_mask);
        static const int sigs[] = {SIGILL, SIGSEGV, SIGBUS, SIGABRT, SIGTRAP, SIGFPE, SIGSYS};
        for (unsigned i = 0; i < sizeof sigs / sizeof *sigs; i++) sigaction(sigs[i], &sa, NULL);
    }
}
