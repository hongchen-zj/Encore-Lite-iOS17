/*
 * MuseExcGuardFix — 注入所有被适配的 App（原来只对 Muse 的 HatchApp）。
 *
 * iOS 17.2.1 内核对 EXCEPTION_DEFAULT / EXCEPTION_STATE / EXCEPTION_STATE_IDENTITY
 * 的 task/thread_set_exception_ports 会以 EXC_GUARD(kGUARD_EXC_EXCEPTION_BEHAVIOR_ENFORCE)
 * 直接 SIGKILL（崩溃报告里显示为 UNKNOWN_GUARD_TYPE_MACH_PORT flavor 6）。
 * Muse 21.0.0 自带的旧版 SentryCrash 正是用 EXCEPTION_DEFAULT|MACH_EXCEPTION_CODES
 * 注册 Mach 异常端口，所以启动时在 pthread_once 里被杀。
 *
 * 这里拦截这两个调用：对带端口的旧 behavior 返回内核会回的错误 KERN_NO_ACCESS（PR #82 的做法），
 * 让自带的 crash reporter 知道自己没装上、按没有 Mach 监视器的路继续；identity-protected 的合法调用、
 * 以及清掉端口的调用（port 无效）原样转发。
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
#define KERN_NO_ACCESS 8
#define KERN_FAILURE 5
#define MACH_PORT_NULL ((mach_port_t)0)
#define MACH_PORT_DEAD (~(mach_port_t)0)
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
static int succeed_for_hatch;   // 实验：让 HatchApp 自带的 SentryCrash 能装上，好写出崩溃报告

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
    if (port == MACH_PORT_NULL || port == MACH_PORT_DEAD || is_identity_protected(behavior)) {
        if (orig_task_set) return orig_task_set(task, mask, port, behavior, flavor);
        return KERN_FAILURE;
    }
    return succeed_for_hatch ? KERN_SUCCESS : KERN_NO_ACCESS;
}

static kern_return_t my_thread_set(mach_port_t thread, exception_mask_t mask, mach_port_t port,
                                   exception_behavior_t behavior, thread_state_flavor_t flavor)
{
    char line[160];
    snprintf(line, sizeof(line), "thread_set_exception_ports behavior=0x%x identity=%d", (unsigned)behavior, is_identity_protected(behavior));
    guard_log(line);
    if (port == MACH_PORT_NULL || port == MACH_PORT_DEAD || is_identity_protected(behavior)) {
        if (orig_thread_set) return orig_thread_set(thread, mask, port, behavior, flavor);
        return KERN_FAILURE;
    }
    return succeed_for_hatch ? KERN_SUCCESS : KERN_NO_ACCESS;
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
    // Every adapted app: iOS 17.2 kills any program whose crash reporter asks for a Mach exception port the old way
    // (EXC_GUARD). PR #82's ExceptionPorts17 does the same for all apps in the 17.2 libraries.
    succeed_for_hatch = (base && strcmp(base, "HatchApp") == 0) || strcmp(getprogname(), "HatchApp") == 0;
    guard_log(base ? base : "unknown target");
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
