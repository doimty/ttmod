#import "TTMod.h"
#include <fcntl.h>
#include <unistd.h>
#include <signal.h>
#include <dlfcn.h>
#include <pthread.h>
#include <stdatomic.h>
#include <sys/stat.h>
#include <os/lock.h>
#include <mach/thread_status.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>

static const off_t kLogMaxBytes = 512 * 1024; // 超过后轮转为 ttmod.log.1

static NSString *g_logPath;
static NSString *g_logPathOld;
static dispatch_queue_t g_logQueue;
static NSDateFormatter *g_fmt;
static BOOL g_verbose;
static NSUncaughtExceptionHandler *g_prevHandler;

// 常开的日志 fd: 只在日志队列上打开/轮转, 崩溃 handler 里只读取它来 write(2)
static atomic_int g_logFd = -1;
static off_t g_logSize; // 只在日志队列上访问

#pragma mark - 文件写入 (日志队列)

static void openLogFd(void)
{
    int fd = open(g_logPath.fileSystemRepresentation, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0644);
    if (fd < 0) return;
    struct stat st;
    g_logSize = fstat(fd, &st) == 0 ? st.st_size : 0;
    // 旧 fd 故意不关: 崩溃 handler 可能刚 load 到它还没 write, 关掉会 EBADF 丢整段崩溃日志。
    // 每 512KB 才轮转一次, 进程生命周期内泄漏几个 fd 可以接受。
    atomic_store(&g_logFd, fd);
}

static void rotateIfNeeded(void)
{
    if (g_logSize <= kLogMaxBytes) return;
    rename(g_logPath.fileSystemRepresentation, g_logPathOld.fileSystemRepresentation); // 覆盖旧的 .1
    openLogFd(); // 换上新 fd, 旧 fd 保持打开 (见 openLogFd)
}

static void writeAll(int fd, const char *p, size_t n)
{
    while (n > 0) {
        ssize_t w = write(fd, p, n);
        if (w <= 0) return;
        p += w; n -= (size_t)w;
    }
}

static void writeLine(NSData *data, BOOL sync)
{
    int fd = atomic_load(&g_logFd);
    if (fd < 0) { openLogFd(); fd = atomic_load(&g_logFd); }
    if (fd < 0) return;
    writeAll(fd, data.bytes, data.length);
    g_logSize += (off_t)data.length;
    if (sync) fsync(fd);
    rotateIfNeeded();
}

#pragma mark - 环形缓冲 (最近 50 行, 给崩溃 handler 用)

#define TT_RING_LINES 50
#define TT_RING_WIDTH 240

static char g_ring[TT_RING_LINES][TT_RING_WIDTH];
static atomic_uint g_ringNext;
static os_unfair_lock g_ringLock = OS_UNFAIR_LOCK_INIT;

static void ringPush(const char *s)
{
    os_unfair_lock_lock(&g_ringLock);
    unsigned idx = atomic_load(&g_ringNext) % TT_RING_LINES;
    strlcpy(g_ring[idx], s, TT_RING_WIDTH);
    atomic_store(&g_ringNext, atomic_load(&g_ringNext) + 1);
    os_unfair_lock_unlock(&g_ringLock);
}

#pragma mark - async-signal-safe 输出工具

static void sigPuts(int fd, const char *s) { writeAll(fd, s, strlen(s)); }

static void sigHex(int fd, uintptr_t v)
{
    char buf[19] = "0x";
    for (int i = 0; i < 16; i++) {
        unsigned d = (unsigned)((v >> ((15 - i) * 4)) & 0xF);
        buf[2 + i] = (char)(d < 10 ? '0' + d : 'a' + d - 10);
    }
    buf[18] = 0;
    sigPuts(fd, buf);
}

static void sigDec(int fd, long v)
{
    char buf[24]; int i = 23; buf[i] = 0;
    BOOL neg = v < 0; unsigned long u = neg ? (unsigned long)(-v) : (unsigned long)v;
    do { buf[--i] = (char)('0' + u % 10); u /= 10; } while (u && i > 1);
    if (neg) buf[--i] = '-';
    sigPuts(fd, buf + i);
}

#pragma mark - 镜像表 (加载时登记, handler 里只读)
//
// 不在 handler 里调 dladdr / _dyld_*: 它们会走 dyld 的锁, 崩在持锁线程上时 handler 会死锁。
// 改为在 _dyld_register_func_for_add_image 回调 (正常上下文) 里把 [起点, 起点+__TEXT 大小) 和名字记进静态数组,
// handler 只做无锁线性查找。代价是没有符号名, 只有「镜像 + 偏移」, 足够离线符号化。

#define TT_MAX_IMAGES 2048

typedef struct { uintptr_t base, end; const char *name; } TTImage;
static TTImage g_images[TT_MAX_IMAGES];
static atomic_uint g_imageCount;

static uintptr_t textSize(const struct mach_header *mh)
{
    if (mh->magic != MH_MAGIC_64) return 0;
    const struct load_command *lc = (const struct load_command *)((const struct mach_header_64 *)mh + 1);
    for (uint32_t i = 0; i < mh->ncmds; i++) {
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            if (strncmp(seg->segname, SEG_TEXT, sizeof seg->segname) == 0) return (uintptr_t)seg->vmsize;
        }
        lc = (const struct load_command *)((const char *)lc + lc->cmdsize);
    }
    return 0;
}

static void onImageAdded(const struct mach_header *mh, intptr_t slide)
{
    unsigned n = atomic_load(&g_imageCount);
    if (n >= TT_MAX_IMAGES) return;
    uintptr_t size = textSize(mh);
    if (!size) return;
    Dl_info info; // 这里是正常上下文, 可以用 dladdr
    const char *path = (dladdr(mh, &info) && info.dli_fname) ? info.dli_fname : "?";
    const char *slash = strrchr(path, '/');
    // dli_fname 指向 dyld 内部常驻字符串, 镜像不卸载就一直有效; 为保险起见复制一份
    g_images[n] = (TTImage){ (uintptr_t)mh, (uintptr_t)mh + size, strdup(slash ? slash + 1 : path) };
    atomic_store(&g_imageCount, n + 1); // 先写条目再发布计数, handler 不会读到半条
}

static const TTImage *imageFor(uintptr_t addr)
{
    unsigned n = atomic_load(&g_imageCount);
    for (unsigned i = 0; i < n; i++)
        if (addr >= g_images[i].base && addr < g_images[i].end) return &g_images[i];
    return NULL;
}

// 地址 -> "镜像名 + 偏移", 全程 async-signal-safe
static void sigAddr(int fd, const char *label, uintptr_t addr)
{
    sigPuts(fd, label); sigHex(fd, addr);
    const TTImage *img = addr ? imageFor(addr) : NULL;
    if (img) {
        sigPuts(fd, "  "); sigPuts(fd, img->name ? img->name : "?");
        sigPuts(fd, " + "); sigHex(fd, addr - img->base);
    }
    sigPuts(fd, "\n");
}

#pragma mark - 信号处理

static const int kSignals[] = { SIGSEGV, SIGBUS, SIGABRT, SIGFPE, SIGILL, SIGTRAP };
static struct sigaction g_prevSig[TT_COUNT(kSignals)];
static atomic_int g_inSignal;

static const char *sigName(int sig)
{
    switch (sig) {
        case SIGSEGV: return "SIGSEGV"; case SIGBUS: return "SIGBUS";
        case SIGABRT: return "SIGABRT"; case SIGFPE: return "SIGFPE";
        case SIGILL: return "SIGILL";   case SIGTRAP: return "SIGTRAP";
        default: return "SIG?";
    }
}

// 交还给之前的 handler。原来是 SIG_DFL 时显式 signal(sig, SIG_DFL), 不依赖保存的结构体;
// 原来是 SIG_IGN 时也改回默认: 对同步故障忽略会让指令无限重新执行。
static void restorePrev(int sig)
{
    for (size_t i = 0; i < TT_COUNT(kSignals); i++) {
        if (kSignals[i] != sig) continue;
        const struct sigaction *p = &g_prevSig[i];
        BOOL plain = !(p->sa_flags & SA_SIGINFO);
        if (plain && (p->sa_handler == SIG_DFL || p->sa_handler == SIG_IGN)) signal(sig, SIG_DFL);
        else sigaction(sig, p, NULL);
        return;
    }
    signal(sig, SIG_DFL);
}

static void onSignal(int sig, siginfo_t *si, void *ctx)
{
    int fd = atomic_load(&g_logFd);
    if (!atomic_exchange(&g_inSignal, 1) && fd >= 0) {
        sigPuts(fd, "\n[crash] signal "); sigPuts(fd, sigName(sig));
        sigPuts(fd, " code="); sigDec(fd, si ? si->si_code : 0);
        sigPuts(fd, " addr="); sigHex(fd, si ? (uintptr_t)si->si_addr : 0);
        sigPuts(fd, pthread_main_np() ? " thread=main\n" : " thread=bg\n");

        uintptr_t pc = 0, lr = 0, sp = 0, fp = 0;
#if defined(__arm64__)
        ucontext_t *uc = (ucontext_t *)ctx;
        if (uc && uc->uc_mcontext) {
            pc = (uintptr_t)arm_thread_state64_get_pc(uc->uc_mcontext->__ss);
            lr = (uintptr_t)arm_thread_state64_get_lr(uc->uc_mcontext->__ss);
            sp = (uintptr_t)arm_thread_state64_get_sp(uc->uc_mcontext->__ss);
            fp = (uintptr_t)arm_thread_state64_get_fp(uc->uc_mcontext->__ss);
        }
#endif
        sigAddr(fd, "  pc ", pc);
        sigAddr(fd, "  lr ", lr);
        sigPuts(fd, "  sp "); sigHex(fd, sp); sigPuts(fd, "\n");

        // 沿 fp 链回溯, 只在当前线程栈范围内走, 防止二次崩溃
        pthread_t self = pthread_self();
        uintptr_t hi = (uintptr_t)pthread_get_stackaddr_np(self);
        uintptr_t lo = hi - pthread_get_stacksize_np(self);
        for (int i = 0; i < 32 && fp && !(fp & 0xF) && fp > lo && fp + 16 <= hi; i++) {
            uintptr_t *frame = (uintptr_t *)fp;
            uintptr_t ret = frame[1];
#if defined(__arm64__)
            ret &= 0x0000007FFFFFFFFFULL; // 去掉 arm64e PAC 位
#endif
            if (!ret) break;
            sigPuts(fd, "  #"); sigDec(fd, i); sigAddr(fd, " ", ret);
            uintptr_t next = frame[0];
            if (next <= fp) break;
            fp = next;
        }

        sigPuts(fd, "[crash] last log lines:\n");
        unsigned end = atomic_load(&g_ringNext);
        unsigned start = end > TT_RING_LINES ? end - TT_RING_LINES : 0;
        for (unsigned i = start; i < end; i++) {
            const char *l = g_ring[i % TT_RING_LINES];
            sigPuts(fd, "  | "); writeAll(fd, l, strnlen(l, TT_RING_WIDTH)); sigPuts(fd, "\n");
        }
        // 不 fsync: 它不是 async-signal-safe, 可能长时间阻塞; write 进内核后进程退出也不会丢
    }
    // 交还给之前的 handler (系统崩溃报告 / 其他收集器)
    restorePrev(sig);
    if (sig == SIGABRT || (si && si->si_code == SI_USER)) raise(sig);
    // 同步故障 (SEGV/BUS/ILL/FPE/TRAP) 直接返回, 指令重新执行后由之前的 handler 处理
}

static void installSignalHandlers(void)
{
    // 备用信号栈: 栈溢出 (比如无限递归) 时原栈已经用完, 没有它 handler 本身会再崩
    static char altStack[64 * 1024];
    stack_t ss = { .ss_sp = altStack, .ss_size = sizeof altStack, .ss_flags = 0 };
    sigaltstack(&ss, NULL);

    struct sigaction sa;
    memset(&sa, 0, sizeof sa);
    sa.sa_sigaction = onSignal;
    sa.sa_flags = SA_SIGINFO | SA_ONSTACK;
    sigemptyset(&sa.sa_mask);
    for (size_t i = 0; i < TT_COUNT(kSignals); i++) sigaction(kSignals[i], &sa, &g_prevSig[i]);
}

#pragma mark - ObjC 异常

static void onUncaught(NSException *e)
{
    NSString *s = [NSString stringWithFormat:@"[crash] %@: %@\n%@\n", e.name, e.reason,
                   [e.callStackSymbols componentsJoinedByString:@"\n"]];
    NSLog(@"[TTMod] %@", s);
    // 直接写常开 fd, 不经日志队列: 异常可能就抛在日志队列上, dispatch_sync 会死锁
    NSData *d = [s dataUsingEncoding:NSUTF8StringEncoding];
    int fd = atomic_load(&g_logFd);
    if (fd >= 0 && d) writeAll(fd, d.bytes, d.length); // 同样不 fsync, 紧接着会 abort
    if (g_prevHandler) g_prevHandler(e);
}

void TTLogSetup(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *tmp = NSTemporaryDirectory();
        g_logPath = [tmp stringByAppendingPathComponent:@"ttmod.log"];
        g_logPathOld = [tmp stringByAppendingPathComponent:@"ttmod.log.1"];
        g_logQueue = dispatch_queue_create("com.doimty.ttmod.log", DISPATCH_QUEUE_SERIAL);
        g_fmt = [[NSDateFormatter alloc] init];
        g_fmt.dateFormat = @"HH:mm:ss.SSS";
#ifdef TTMOD_VERBOSE
        g_verbose = YES;
#else
        g_verbose = [[NSFileManager defaultManager]
                        fileExistsAtPath:[tmp stringByAppendingPathComponent:@"ttmod.debug"]];
#endif
        dispatch_sync(g_logQueue, ^{ openLogFd(); }); // 信号 handler 装上前 fd 必须已就绪
        g_prevHandler = NSGetUncaughtExceptionHandler();
        NSSetUncaughtExceptionHandler(&onUncaught);
        _dyld_register_func_for_add_image(onImageAdded); // 立即为已加载镜像各回调一次
        installSignalHandlers();
    });
}

void TTLogImpl(BOOL verbose, NSString *fmt, ...)
{
    TTLogSetup();
    if (verbose && !g_verbose) return;
    va_list ap;
    va_start(ap, fmt);
    NSString *body = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    NSDate *now = [NSDate date];
    const char *c = body.UTF8String;
    if (c) ringPush(c);
    if (g_verbose) NSLog(@"[TTMod] %@", body); // 正式包不再每行 NSLog
    dispatch_async(g_logQueue, ^{
        // NSDateFormatter 只在日志队列上使用, 无需加锁
        NSString *line = [NSString stringWithFormat:@"%@ %@\n", [g_fmt stringFromDate:now], body];
        writeLine([line dataUsingEncoding:NSUTF8StringEncoding], NO);
    });
}
