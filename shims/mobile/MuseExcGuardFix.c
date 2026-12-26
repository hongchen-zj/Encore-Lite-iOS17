/*
 * MuseExcGuardFix — 只注入 com.facebook.hatch。
 *
 * iOS 17.2.1 内核对 EXCEPTION_DEFAULT / EXCEPTION_STATE / EXCEPTION_STATE_IDENTITY
 * 的 task/thread_set_exception_ports 会以 EXC_GUARD(kGUARD_EXC_EXCEPTION_BEHAVIOR_ENFORCE)
 * 直接 SIGKILL（崩溃报告里显示为 UNKNOWN_GUARD_TYPE_MACH_PORT flavor 6）。
 * Muse 21.0.0 自带的旧版 SentryCrash 正是用 EXCEPTION_DEFAULT|MACH_EXCEPTION_CODES
 * 注册 Mach 异常端口，所以启动时在 pthread_once 里被杀。
 *
 * 这里拦截这两个调用：对非 identity-protected 的旧 behavior 直接返回 KERN_SUCCESS，
 * 不向内核注册（崩溃上报的 Mach 异常监视器失效，但信号处理器和 App 本身正常运行）。
 * identity-protected 的合法调用原样转发。
 */
#include <dlfcn.h>
#include <stddef.h>
#include <stdio.h>
#include <string.h>
#include <fcntl.h>
#include <unistd.h>
#include <stdlib.h>
#include <sys/syslog.h>
#include <mach-o/dyld.h>
#include <stdint.h>

typedef unsigned int mach_port_t;
typedef unsigned int exception_mask_t;
typedef int exception_behavior_t;
typedef unsigned int thread_state_flavor_t;
typedef int kern_return_t;
typedef mach_port_t task_t;
typedef mach_port_t thread_act_t;

#define KERN_SUCCESS 0
#define MACH_EXCEPTION_CODES 0x80000000u
#define EXCEPTION_DEFAULT 1
#define EXCEPTION_STATE 2
#define EXCEPTION_STATE_IDENTITY 3
#define EXCEPTION_IDENTITY_PROTECTED 4
#define EXCEPTION_STATE_IDENTITY_PROTECTED 5

extern kern_return_t task_set_exception_ports(task_t, exception_mask_t, mach_port_t, exception_behavior_t, thread_state_flavor_t);
extern kern_return_t thread_set_exception_ports(thread_act_t, exception_mask_t, mach_port_t, exception_behavior_t, thread_state_flavor_t);

typedef kern_return_t (*set_ports_fn)(mach_port_t, exception_mask_t, mach_port_t, exception_behavior_t, thread_state_flavor_t);
typedef void (*hook_fn)(void *, void *, void **);

static set_ports_fn orig_task_set;
static set_ports_fn orig_thread_set;

static void guard_log(const char *line)
{
    syslog(LOG_NOTICE, "MuseExcGuardFix: %s", line);
    char path[1024];
    const char *home = getenv("HOME");
    int fd = -1;
    if (home && *home) {
        snprintf(path, sizeof(path), "%s/Documents/muse-guard.log", home);
        fd = open(path, O_WRONLY | O_CREAT | O_APPEND, 0666);
    }
    if (fd < 0) fd = open("/tmp/muse-guard.log", O_WRONLY | O_CREAT | O_APPEND, 0666);
    if (fd < 0) fd = open("/private/var/tmp/muse-guard.log", O_WRONLY | O_CREAT | O_APPEND, 0666);
    if (fd >= 0) {
        write(fd, line, strlen(line));
        write(fd, "\n", 1);
        close(fd);
    }
}

static int is_identity_protected(exception_behavior_t behavior)
{
    unsigned int base = ((unsigned int)behavior) & ~MACH_EXCEPTION_CODES;
    return base == EXCEPTION_IDENTITY_PROTECTED || base == EXCEPTION_STATE_IDENTITY_PROTECTED;
}

static kern_return_t my_task_set(mach_port_t task, exception_mask_t mask, mach_port_t port,
                                 exception_behavior_t behavior, thread_state_flavor_t flavor)
{
    char line[160];
    snprintf(line, sizeof(line), "task_set_exception_ports behavior=0x%x identity=%d", (unsigned)behavior, is_identity_protected(behavior));
    guard_log(line);
    if (!is_identity_protected(behavior)) return KERN_FAILURE;
    if (orig_task_set) return orig_task_set(task, mask, port, behavior, flavor);
    return KERN_SUCCESS;
}

static kern_return_t my_thread_set(mach_port_t thread, exception_mask_t mask, mach_port_t port,
                                   exception_behavior_t behavior, thread_state_flavor_t flavor)
{
    char line[160];
    snprintf(line, sizeof(line), "thread_set_exception_ports behavior=0x%x identity=%d", (unsigned)behavior, is_identity_protected(behavior));
    guard_log(line);
    if (!is_identity_protected(behavior)) return KERN_FAILURE;
    if (orig_thread_set) return orig_thread_set(thread, mask, port, behavior, flavor);
    return KERN_SUCCESS;
}

__attribute__((constructor)) static void MuseExcGuardFix_init(void)
{
    char exe[1024];
    uint32_t exe_size = sizeof(exe);
    const char *base = NULL;
    if (_NSGetExecutablePath(exe, &exe_size) == 0) {
        base = strrchr(exe, '/');
        base = base ? base + 1 : exe;
    }
    if (!(base && strcmp(base, "HatchApp") == 0) && strcmp(getprogname(), "HatchApp") != 0) {
        return;     // 全局加载时只对 Muse 的 HatchApp 生效
    }
    guard_log("ctor: target HatchApp");
    hook_fn hook = (hook_fn)dlsym(RTLD_DEFAULT, "MSHookFunction");
    if (!hook) {
        void *kit = dlopen("/usr/lib/libellekit.dylib", RTLD_LAZY);
        if (kit) hook = (hook_fn)dlsym(kit, "MSHookFunction");
    }
    guard_log(hook ? "ctor: MSHookFunction found" : "ctor: MSHookFunction NOT found");
    if (!hook) return;
    hook((void *)task_set_exception_ports, (void *)my_task_set, (void **)&orig_task_set);
    hook((void *)thread_set_exception_ports, (void *)my_thread_set, (void **)&orig_thread_set);
    guard_log(orig_task_set && orig_thread_set ? "ctor: hooks installed" : "ctor: hook install FAILED");
}
