#include <mach/mach.h>
#include <pthread.h>
extern void minis_metal_probe(void);
extern void minis_watchdog_start(void);
// C part of the TipView shim: patch Leica LUX's weak-import GOT slot for the iOS 26
// TipKit.TipView initializer to our Swift implementation, and record crashes.
extern unsigned int _dyld_image_count(void);
extern const void *_dyld_get_image_header(unsigned int i);
extern const char *_dyld_get_image_name(unsigned int i);
extern int mprotect(void *addr, unsigned long len, int prot);
extern char *getenv(const char *);
extern int open(const char *path, int oflag, ...);
extern long write(int fd, const void *buf, unsigned long n);
extern int close(int fd);
extern int sigaction(int sig, const void *act, void *oact);
extern void _exit(int status);
extern void minis_tipview_impl(void) __asm__("_$s6TipKit0A4ViewV_11isPresented9arrowEdge6actionACyAA03AnyA0VGAA0A0_pSg_7SwiftUI7BindingVySbGSgAL0G0OSgyAA4TipsO6ActionVctcAHRszrlufC");
extern void *objc_getClass(const char *name);
extern void *objc_getProtocol(const char *name);
extern unsigned char class_addProtocol(void *cls, void *protocol);
extern unsigned char class_conformsToProtocol(void *cls, void *protocol);
extern void _dyld_register_func_for_add_image(void (*func)(const void *mh, long slide));

unsigned int minis_dyld_image_count(void) { return _dyld_image_count(); }
const char *minis_dyld_get_image_name(unsigned int i) { return _dyld_get_image_name(i); }
const void *minis_dyld_get_image_header(unsigned int i) { return _dyld_get_image_header(i); }
extern pthread_t pthread_main_thread_np(void);
unsigned int minis_main_thread_port(void) { return pthread_mach_thread_np(pthread_main_thread_np()); }

static thread_act_array_t g_tlist;
static mach_msg_type_number_t g_tcount;
void minis_task_threads_release(void) {
    if (!g_tlist) return;
    for (unsigned int i = 0; i < g_tcount; i++) mach_port_deallocate(mach_task_self(), g_tlist[i]);
    if (g_tlist) vm_deallocate(mach_task_self(), (vm_address_t)g_tlist, g_tcount * sizeof(thread_t));
    g_tlist = 0; g_tcount = 0;
}
int minis_task_threads(unsigned int *out, int cap) {
    if (g_tlist) minis_task_threads_release();
    if (task_threads(mach_task_self(), &g_tlist, &g_tcount) != KERN_SUCCESS) { g_tlist = 0; g_tcount = 0; return -1; }
    int n = (int)g_tcount < cap ? (int)g_tcount : cap;
    for (int i = 0; i < n; i++) out[i] = (unsigned int)g_tlist[i];
    return n;
}

#define O_WRONLY_ 0x1
#define O_CREAT_  0x200
#define O_APPEND_ 0x8
#define SLOT_OFFSET 0x1c470f8UL

static char cbuf[32768];
static int cpos;
static void cputs(const char *s) { while (*s) { if (cpos < (int)sizeof(cbuf) - 2) cbuf[cpos++] = *s; s++; } }
static void chex(unsigned long v) {
    char t[19]; t[0]='0'; t[1]='x';
    for (int i = 0; i < 16; i++) t[2+i] = "0123456789abcdef"[(v >> (60 - 4*i)) & 15];
    t[18] = 0; cputs(t);
}
static void chexdump(const unsigned char *p, int n) {
    for (int i = 0; i < n; i += 16) {
        cputs("  "); chex((unsigned long)(p + i)); cputs(":");
        for (int j = 0; j < 16 && i + j < n; j++) {
            if (cpos < (int)sizeof(cbuf) - 4) { cbuf[cpos++] = ' '; cbuf[cpos++] = "0123456789abcdef"[p[i+j] >> 4]; cbuf[cpos++] = "0123456789abcdef"[p[i+j] & 15]; }
        }
        if (cpos < (int)sizeof(cbuf) - 2) cbuf[cpos++] = '\n';
    }
}
static void write_out(const char *name) {
    const char *home = getenv("HOME");
    if (!home) return;
    char path[512]; int n = 0;
    for (const char *p = home; *p && n < 400; p++) path[n++] = *p;
    for (const char *p = name; *p && n < 500; p++) path[n++] = *p;
    path[n] = 0;
    int fd = open(path, O_WRONLY_ | O_CREAT_ | O_APPEND_, 0644);
    if (fd >= 0) { write(fd, cbuf, cpos); close(fd); }
}
static void crash_handler(int sig, void *info, void *uc) {
    cpos = 0;
    cputs("CRASH sig="); chex((unsigned long)sig); cputs("\ninfo:\n"); chexdump((const unsigned char *)info, 64);
    cputs("uc:\n"); chexdump((const unsigned char *)uc, 400);
    unsigned long mcp0 = *(unsigned long *)((char *)uc + 48);
    if (mcp0) {
        unsigned int cc = _dyld_image_count();
        unsigned long pc0 = *(unsigned long *)(mcp0 + 16 + 0x100);
        unsigned long sp0 = *(unsigned long *)(mcp0 + 16 + 0xf8);
        unsigned long fpp = *(unsigned long *)(mcp0 + 16 + 0xe8);
        unsigned long bestb = 0; const char *bestn = "?";
        for (unsigned int i = 0; i < cc; i++) {
            unsigned long bb = (unsigned long)_dyld_get_image_header(i);
            if (bb <= pc0 && bb > bestb) { bestb = bb; bestn = _dyld_get_image_name(i); }
        }
        cputs("pcimg "); chex(pc0); cputs(" "); cputs(bestn ? bestn : "?"); cputs(" +"); chex(pc0 - bestb); cputs("\n");
        for (int k = 0; k < 24 && fpp; k++) {
            if (fpp < sp0 || fpp > sp0 + 0x40000 || (fpp & 7)) break;
            unsigned long *fr = (unsigned long *)fpp;
            unsigned long lr = fr[1];
            unsigned long b2 = 0; const char *n2 = "?";
            for (unsigned int i = 0; i < cc; i++) {
                unsigned long bb = (unsigned long)_dyld_get_image_header(i);
                if (bb <= lr && bb > b2) { b2 = bb; n2 = _dyld_get_image_name(i); }
            }
            cputs("fr "); chex(lr); cputs(" "); cputs(n2 ? n2 : "?"); cputs(" +"); chex(lr - b2); cputs("\n");
            fpp = fr[0];
        }
    }
    // image list: "img <base> <name>"
    unsigned int cnt = _dyld_image_count();
    for (unsigned int i = 0; i < cnt && i < 600; i++) {
        const char *nm = _dyld_get_image_name(i);
        const void *hb = _dyld_get_image_header(i);
        cputs("img "); chex((unsigned long)hb); cputs(" "); cputs(nm ? nm : "?"); cputs("\n");
    }
    write_out("/tmp/minis_crash.txt");
    _exit(139);
}

__attribute__((constructor))
static void minis_patch_got(void) {
    /* metal probe disabled after diagnostics */
    minis_watchdog_start();
    struct { void *h; unsigned int mask; int flags; } sa;
    sa.h = (void *)crash_handler; sa.mask = 0; sa.flags = 0x40;
    sigaction(11, &sa, 0); sigaction(10, &sa, 0); sigaction(4, &sa, 0); /* SIGTRAP left to system */

    unsigned int n = _dyld_image_count();
    for (unsigned int i = 0; i < n; i++) {
        const char *nm = _dyld_get_image_name(i);
        if (!nm) continue;
        int match = 0;
        const char *needle = "Leica LUX.app/Leica LUX";
        for (const char *p = nm; *p; p++) {
            const char *q = p; const char *r = needle;
            while (*r && *q == *r) { q++; r++; }
            if (*r == 0) { match = 1; break; }
        }
        if (!match) continue;
        char *base = (char *)_dyld_get_image_header(i);
        unsigned long *slot = (unsigned long *)(base + SLOT_OFFSET);
        unsigned long page = ((unsigned long)slot) & ~0x3fffUL;
        mprotect((void *)page, 0x4000, 1 | 2);
        int was = (*slot != 0);
        *slot = (unsigned long)&minis_tipview_impl;
        mprotect((void *)page, 0x4000, 1);
        cpos = 0; cputs("GOT patched was_nonzero="); chex((unsigned long)was); cputs("\n");
        write_out("/tmp/minis_patch.txt");
        break;
    }
}

extern char minis_typed_next_fn[] __asm__("_$sScIsE4next7ElementQzSgyYa7FailureQzYKF");
extern char minis_typed_next_tu[] __asm__("_$sScIsE4next7ElementQzSgyYa7FailureQzYKFTu");

// EncoreApps16's Observation shim witness thunk calls AsyncIteratorProtocol.next() (typed throws)
// through a weak async function pointer at DATA_CONST 0x2cddd0, which is NULL on iOS 17.
// Point it at Encore's own async stand-in so next() completes with nil instead of crashing.
static void minis_patch_encore_async_slot(void) {
    unsigned int n = _dyld_image_count();
    for (unsigned int i = 0; i < n; i++) {
        const char *nm = _dyld_get_image_name(i);
        if (!nm) continue;
        const char *needle = "/EncoreApps16.dylib";
        unsigned long len = 0; while (nm[len]) len++;
        unsigned long nl = 0; while (needle[nl]) nl++;
        if (len < nl) continue;
        if (0 != __builtin_memcmp(nm + len - nl, needle, nl)) continue;
        char *base = (char *)_dyld_get_image_header(i);
        unsigned long *slot = (unsigned long *)(base + 0x2cddd0);
        unsigned long *fnslot = (unsigned long *)(base + 0x2cddc8);
        unsigned long page = ((unsigned long)slot) & ~0x3fffUL;
        mprotect((void *)page, 0x4000, 1 | 2);
        *slot = (unsigned long)&minis_typed_next_tu;
        *fnslot = (unsigned long)&minis_typed_next_fn;
        mprotect((void *)page, 0x4000, 1);
        break;
    }
}

__attribute__((constructor))
static void minis_patch_encore_ctor(void) { minis_patch_encore_async_slot(); }

// iOS 17.0/17.1 have no AVCaptureEventInteraction; EncoreUIKit16's shim defines it as a plain
// NSObject, and -[UIView addInteraction:] throws NSInvalidArgumentException ("not UIInteraction")
// because the class does not conform to UIInteraction. Add the conformance at runtime.
static void minis_fix_capture_event_interaction(void) {
    void *cls = objc_getClass("AVCaptureEventInteraction");
    if (!cls) return;
    void *proto = objc_getProtocol("UIInteraction");
    if (!proto) return;
    if (!class_conformsToProtocol(cls, proto)) class_addProtocol(cls, proto);
}
static void minis_image_added_cb(const void *mh, long slide) {
    (void)mh; (void)slide;
    minis_fix_capture_event_interaction();
}
__attribute__((constructor))
static void minis_fix_capture_event_ctor(void) {
    minis_fix_capture_event_interaction();
    _dyld_register_func_for_add_image(minis_image_added_cb);
}
