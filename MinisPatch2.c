// Patch Leica LUX GOT slots for the missing View.popoverTip (iOS 26) import + its opaque type descriptor.
extern unsigned int _dyld_image_count(void);
extern const void *_dyld_get_image_header(unsigned int i);
extern const char *_dyld_get_image_name(unsigned int i);
extern int mprotect(void *addr, unsigned long len, int prot);
extern char minis_popover_desc[] __asm__("_$s7SwiftUI4ViewP6TipKitE07popoverD0_11isPresented16attachmentAnchor9arrowEdge6actionQrAD0D0_pSg_AA7BindingVySbGSgAA017PopoverAttachmentJ0OAA0L0OSgyAD4TipsO6ActionVctFQOMQ");
extern void minis_popover_fn(void) __asm__("_$s7SwiftUI4ViewP6TipKitE07popoverD0_11isPresented16attachmentAnchor9arrowEdge6actionQrAD0D0_pSg_AA7BindingVySbGSgAA017PopoverAttachmentJ0OAA0L0OSgyAD4TipsO6ActionVctF");

#define SLOT_DESC 0x1c47210UL
#define SLOT_FN   0x1c47208UL

__attribute__((constructor))
static void minis_patch_tipkit_popover(void) {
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
        unsigned long *sd = (unsigned long *)(base + SLOT_DESC);
        unsigned long *sf = (unsigned long *)(base + SLOT_FN);
        mprotect((void *)((unsigned long)sd & ~0x3fffUL), 0x4000, 1 | 2);
        *sd = (unsigned long)minis_popover_desc;
        *sf = (unsigned long)&minis_popover_fn;
        mprotect((void *)((unsigned long)sd & ~0x3fffUL), 0x4000, 1);
        break;
    }
}
