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
extern void *object_getClass(void *obj);
extern void *class_getInstanceMethod(void *cls, void *sel);
extern void *method_getImplementation(void *m);
extern void *method_setImplementation(void *m, void *imp);
extern void *sel_registerName(const char *name);
extern const char *object_getClassName(void *obj);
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
// EncoreApps16 builds for each iOS 17.x, identified by LC_UUID, have the two GOT slots we patch
// at different addresses. Unknown builds are left untouched.
struct minis_encore_slots { unsigned char uuid[16]; unsigned long f_off, tu_off; };
static const struct minis_encore_slots minis_encore_table[] = {
    {{0x9e,0xb7,0x04,0x4f,0xe1,0xea,0x36,0xe6,0xa8,0x5d,0x21,0xd1,0x3c,0xa5,0xd5,0x9c}, 0x2ce1e0, 0x2ce1e8}, // 17.0
    {{0x0b,0x34,0x85,0x55,0xdd,0x67,0x3f,0x30,0x8a,0xcf,0x48,0x97,0x7b,0x6e,0x72,0xbb}, 0x2cdeb8, 0x2cdec0}, // 17.1
    {{0xea,0xdd,0x6a,0xf8,0xe1,0x8e,0x3e,0x87,0x81,0xec,0xa1,0x35,0x28,0x1f,0x43,0x72}, 0x2cddc8, 0x2cddd0}, // 17.2
    {{0x3a,0x9b,0xb0,0xd7,0x1c,0x9d,0x32,0x8c,0xa7,0x3b,0xc7,0xef,0x8c,0x29,0x6f,0xb5}, 0x2cdda0, 0x2cdda8}, // 17.3
};
static int minis_encore_slot_offsets(const char *base, unsigned long *f_off, unsigned long *tu_off) {
    const unsigned int *h = (const unsigned int *)base;
    if (h[0] != 0xfeedfacfU) return 0;
    unsigned int ncmds = h[4];
    const char *p = base + 32;
    for (unsigned int i = 0; i < ncmds; i++) {
        unsigned int cmd = *(const unsigned int *)p;
        unsigned int sz = *(const unsigned int *)(p + 4);
        if (sz < 8) return 0;
        if (cmd == 0x1b) {
            const unsigned char *u = (const unsigned char *)(p + 8);
            for (unsigned long k = 0; k < sizeof(minis_encore_table) / sizeof(minis_encore_table[0]); k++) {
                if (0 == __builtin_memcmp(u, minis_encore_table[k].uuid, 16)) {
                    *f_off = minis_encore_table[k].f_off;
                    *tu_off = minis_encore_table[k].tu_off;
                    return 1;
                }
            }
            return 0;
        }
        p += sz;
    }
    return 0;
}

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
        unsigned long f_off = 0, tu_off = 0;
        if (!minis_encore_slot_offsets(base, &f_off, &tu_off)) continue;
        unsigned long *slot = (unsigned long *)(base + tu_off);
        unsigned long *fnslot = (unsigned long *)(base + f_off);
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
static void (*g_minis_addInteraction)(void *, void *, void *);
static void minis_addlog(const char *line) {
    const char *home = getenv("HOME"); if (!home) return;
    char path[512]; int n = 0;
    for (const char *p = home; *p && n < 420; p++) path[n++] = *p;
    const char *suf = "/tmp/minis_addinteraction.txt";
    for (const char *p = suf; *p && n < 500; p++) path[n++] = *p;
    path[n] = 0;
    int fd = open(path, O_WRONLY_ | O_CREAT_ | O_APPEND_, 0644);
    if (fd >= 0) { write(fd, line, __builtin_strlen(line)); write(fd, "\n", 1); close(fd); }
}
// UIView.addInteraction: rejects a non-UIInteraction object on iOS 17.0/17.1 (Encore's fake class),
// and nil too. Give the fake class the protocol; skip a nil interaction instead of throwing.
static void minis_addInteraction_fixed(void *self, void *cmd, void *interaction) {
    if (!interaction) { minis_addlog("nil interaction skipped"); return; }
    void *cls = object_getClass(interaction);
    void *proto = objc_getProtocol("UIInteraction");
    const char *cn = object_getClassName(interaction);
    char line[256]; int n = 0;
    if (cn) { const char *pre = "interaction class "; while (*pre && n < 200) line[n++] = *pre++; while (*cn && n < 240) line[n++] = *cn++; }
    line[n++] = ' '; line[n++] = (proto && class_conformsToProtocol(cls, proto)) ? '1' : '0'; line[n] = 0;
    minis_addlog(line);
    if (proto && cls && !class_conformsToProtocol(cls, proto)) class_addProtocol(cls, proto);
    if (g_minis_addInteraction) g_minis_addInteraction(self, cmd, interaction);
}
static void minis_swizzle_addInteraction(void) {
    if (g_minis_addInteraction) return;
    void *cls = objc_getClass("UIView");
    if (!cls) return;
    void *m = class_getInstanceMethod(cls, sel_registerName("addInteraction:"));
    if (!m) return;
    void *orig = method_getImplementation(m);
    if (!orig) return;
    g_minis_addInteraction = (void (*)(void *, void *, void *))orig;
    method_setImplementation(m, (void *)&minis_addInteraction_fixed);
}
static void minis_image_added_cb(const void *mh, long slide) {
    (void)mh; (void)slide;
    minis_fix_capture_event_interaction();
    minis_swizzle_addInteraction();
}
__attribute__((constructor))
static void minis_fix_capture_event_ctor(void) {
    minis_fix_capture_event_interaction();
    minis_swizzle_addInteraction();
    _dyld_register_func_for_add_image(minis_image_added_cb);
}
