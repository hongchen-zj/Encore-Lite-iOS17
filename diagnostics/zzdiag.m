// zzdiag: a small diagnostic tweak. Logs the registers, the region and the image of the instruction
// that made an app die (SIGILL / SIGSEGV / SIGBUS / SIGABRT / SIGTRAP / SIGFPE), dumps the bytes at
// the faulting registers and says which images are loaded. Only for the app(s) its plist filters it to.
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include <mach/mach.h>
#include <mach/vm_map.h>
#include <mach/vm_region.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
extern int proc_regionfilename(int pid, uint64_t address, void *buffer, int buffersize);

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

// Which loaded image (by dyld's list, not dladdr) covers addr, and how big that image is.
static int image_contains(uint64_t addr, char *out, size_t cap) {
    int n = _dyld_image_count();
    for (int i = 0; i < n; i++) {
        const struct mach_header_64 *h = (const struct mach_header_64 *)_dyld_get_image_header(i);
        if (!h || h->magic != MH_MAGIC_64) continue;
        intptr_t slide = _dyld_get_image_vmaddr_slide(i);
        uint64_t base = (uint64_t)(uintptr_t)h, end = 0;
        const struct load_command *lc = (const struct load_command *)(h + 1);
        for (uint32_t c = 0; c < h->ncmds; c++) {
            if (lc->cmd == LC_SEGMENT_64) {
                const struct segment_command_64 *sg = (const struct segment_command_64 *)lc;
                uint64_t e = sg->vmaddr + slide + sg->vmsize;
                if (e > end) end = e;
            }
            lc = (const struct load_command *)((const char *)lc + lc->cmdsize);
        }
        if (addr >= base && addr < end) {
            snprintf(out, cap, "%p-%p [%s]", (void *)(uintptr_t)base, (void *)(uintptr_t)end,
                     _dyld_get_image_name(i) ?: "?");
            return 1;
        }
    }
    snprintf(out, cap, "no image of %d covers %p", n, (void *)(uintptr_t)addr);
    return 0;
}

static void region(const char *what, uint64_t addr, char *out, size_t cap) {
    vm_address_t a = (vm_address_t)(addr & ~0xFFFULL);
    vm_size_t size = 0;
    vm_region_basic_info_data_64_t info;
    mach_msg_type_number_t cnt = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t objname = MACH_PORT_NULL;
    memset(&info, 0, sizeof info);
    kern_return_t kr = MACH_SEND_INVALID_DATA;
    if (a) kr = vm_region_64(mach_task_self(), &a, &size, VM_REGION_BASIC_INFO_64,
                             (vm_region_info_t)&info, &cnt, &objname);
    if (kr == KERN_SUCCESS)
        snprintf(out, cap, "%s region %p-%p size 0x%llx prot %d", what, (void *)(uintptr_t)a,
                 (void *)(uintptr_t)(a + size), (unsigned long long)size, info.protection);
    else
        snprintf(out, cap, "%s region query failed kr=%d", what, kr);
}

static void dump(const char *what, uint64_t addr, int len, char *out, size_t cap) {
    unsigned char buf[96];
    vm_size_t got = 0;
    if (len > (int)sizeof buf) len = sizeof buf;
    if (!addr || addr < 0x1000) { snprintf(out, cap, "%s dump %p: not a pointer", what, (void *)(uintptr_t)addr); return; }
    kern_return_t kr = vm_read_overwrite(mach_task_self(), (vm_address_t)addr, (vm_size_t)len,
                                         (vm_address_t)buf, &got);
    if (kr != KERN_SUCCESS || got == 0) { snprintf(out, cap, "%s dump %p: unreadable kr=%d", what, (void *)(uintptr_t)addr, kr); return; }
    int o = snprintf(out, cap, "%s dump %p:", what, (void *)(uintptr_t)addr);
    for (unsigned i = 0; i < got && o < (int)cap - 4; i++) o += snprintf(out + o, cap - o, "%02x", buf[i]);
    snprintf(out + o, cap - o, " ...");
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
    {
        char c[800];
        image_contains(pc, c, sizeof c);
        snprintf(line, sizeof line, "dyld pc %s", c); addline(line);
        image_contains(lr, c, sizeof c);
        snprintf(line, sizeof line, "dyld lr %s", c); addline(line);
        region("pc", pc, c, sizeof c); addline(c);
        region("lr", lr, c, sizeof c); addline(c);
        region("far", far, c, sizeof c); addline(c);
        {
            char path[4096] = {0};
            int r = proc_regionfilename(getpid(), (uint64_t)pc, path, sizeof path);
            snprintf(c, sizeof c, "pc file: %s", r > 0 ? path : "(none)");
            addline(c);
            memset(path, 0, sizeof path);
            r = proc_regionfilename(getpid(), (uint64_t)lr, path, sizeof path);
            snprintf(c, sizeof c, "lr file: %s", r > 0 ? path : "(none)");
            addline(c);
        }
    }
    snprintf(line, sizeof line, "sp=%p fp=%p x0=%llx x1=%llx x2=%llx x3=%llx x4=%llx x5=%llx x6=%llx x7=%llx",
             (void *)(uintptr_t)sp, (void *)(uintptr_t)fp,
             uc->uc_mcontext->__ss.__x[0], uc->uc_mcontext->__ss.__x[1], uc->uc_mcontext->__ss.__x[2],
             uc->uc_mcontext->__ss.__x[3], uc->uc_mcontext->__ss.__x[4], uc->uc_mcontext->__ss.__x[5],
             uc->uc_mcontext->__ss.__x[6], uc->uc_mcontext->__ss.__x[7]);
    addline(line);
    snprintf(line, sizeof line, "x8=%llx x9=%llx x10=%llx x11=%llx x12=%llx x13=%llx x14=%llx x15=%llx",
             uc->uc_mcontext->__ss.__x[8], uc->uc_mcontext->__ss.__x[9], uc->uc_mcontext->__ss.__x[10],
             uc->uc_mcontext->__ss.__x[11], uc->uc_mcontext->__ss.__x[12], uc->uc_mcontext->__ss.__x[13],
             uc->uc_mcontext->__ss.__x[14], uc->uc_mcontext->__ss.__x[15]);
    addline(line);
    snprintf(line, sizeof line, "x16=%llx x17=%llx x18=%llx x19=%llx x20=%llx x21=%llx x22=%llx x23=%llx",
             uc->uc_mcontext->__ss.__x[16], uc->uc_mcontext->__ss.__x[17], uc->uc_mcontext->__ss.__x[18],
             uc->uc_mcontext->__ss.__x[19], uc->uc_mcontext->__ss.__x[20], uc->uc_mcontext->__ss.__x[21],
             uc->uc_mcontext->__ss.__x[22], uc->uc_mcontext->__ss.__x[23]);
    addline(line);
    snprintf(line, sizeof line, "x24=%llx x25=%llx x26=%llx x27=%llx x28=%llx",
             uc->uc_mcontext->__ss.__x[24], uc->uc_mcontext->__ss.__x[25], uc->uc_mcontext->__ss.__x[26],
             uc->uc_mcontext->__ss.__x[27], uc->uc_mcontext->__ss.__x[28]);
    addline(line);
    {
        char c[800];
        static const int regs[] = {0, 1, 2, 3, 8, 20, 21};
        for (unsigned i = 0; i < sizeof regs / sizeof *regs; i++) {
            dump("reg", (uint64_t)uc->uc_mcontext->__ss.__x[regs[i]], 48, c, sizeof c);
            snprintf(line, sizeof line, "x%d: %s", regs[i], c); addline(line);
        }
        dump("pc", pc, 32, c, sizeof c); snprintf(line, sizeof line, "pc code: %s", c); addline(line);
        dump("lr", lr - 16, 32, c, sizeof c); snprintf(line, sizeof line, "lr-16 code: %s", c); addline(line);
        /* the caller's buffer area around x29-0xc0 (Swift indirect results live here) */
        dump("fp-0xd0", fp - 0xd0, 64, c, sizeof c); snprintf(line, sizeof line, "fp-0xd0: %s", c); addline(line);
        dump("fp-0x90", fp - 0x90, 64, c, sizeof c); snprintf(line, sizeof line, "fp-0x90: %s", c); addline(line);
        dump("fp-0x50", fp - 0x50, 64, c, sizeof c); snprintf(line, sizeof line, "fp-0x50: %s", c); addline(line);
        dump("fp", fp, 64, c, sizeof c); snprintf(line, sizeof line, "fp: %s", c); addline(line);
    }
    {
        // frame-pointer backtrace from the faulting frame
        char c[600];
        uint64_t cur = fp;
        for (int i = 0; i < 24 && cur >= 0x1000; i++) {
            uint64_t pair[2] = {0, 0};
            vm_size_t got = 0;
            if (vm_read_overwrite(mach_task_self(), (vm_address_t)cur, sizeof pair, (vm_address_t)pair, &got) != KERN_SUCCESS || got != sizeof pair) break;
            uint64_t raw = pair[1];
            uint64_t ret = raw & 0x0000FFFFFFFFFFFFULL;
            snprintf(c, sizeof c, "bt%d fp=%llx[next=%llx] lr=%llx(masked %llx)", i,
                     (unsigned long long)cur, (unsigned long long)pair[0],
                     (unsigned long long)raw, (unsigned long long)ret);
            addline(c);
            if (!ret) break;
            Dl_info di; memset(&di, 0, sizeof di);
            if (dladdr((void *)(uintptr_t)ret, &di) && di.dli_fname)
                snprintf(c, sizeof c, "bt%d sym %s+0x%lx", i, di.dli_fname, (unsigned long)(ret - (uint64_t)(uintptr_t)di.dli_fbase));
            else
                snprintf(c, sizeof c, "bt%d sym %p (no image)", i, (void *)(uintptr_t)ret);
            addline(c);
            if (pair[0] <= cur) break;
            cur = pair[0];
        }
    }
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
