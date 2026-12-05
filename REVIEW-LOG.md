# Log.m 崩溃收集：3 个 async-signal-safe 问题

版本基线 `main`（v1.27.1）。

---

## 1. `dladdr()` 不该出现在信号处理里（Log.m:107-112）

现状：
```c
// 注: dladdr 严格说不在 async-signal-safe 列表里, 但只读 dyld 已有数据, 是崩溃收集器的通行做法
if (addr && dladdr((const void *)addr, &info) && info.dli_fname) { ... }
```
`dladdr` 内部走 dyld 的 image 表并可能取锁。如果崩溃发生在持锁线程（例如 dyld 正在绑定符号，或另一个线程正在 dlopen），handler 会死锁，日志写不出去、进程也挂住。

修法（无锁只读）：
```c
static const char *imgPathFor(uintptr_t addr) {
    uint32_t n = _dyld_image_count();
    for (uint32_t i = 0; i < n; i++) {
        const struct mach_header *h = _dyld_get_image_header(i);
        if (!h) continue;
        intptr_t slide = _dyld_get_image_vmaddr_slide(i);
        uintptr_t base = (uintptr_t)h + slide;
        // 精确做法：从 load commands 取 __TEXT 的 vmsize
        if (addr >= base && addr < base + (64u << 20)) return _dyld_get_image_name(i);
    }
    return "-";
}
```
拿不到 vmsize 时退化为“区间起点最大且 ≤ addr 的那个 image”，精度差一点但不会死锁。

## 2. handler 里的 `fsync()`（Log.m:191 / :224）

`fsync` 不在 async-signal-safe 列表，可能长时间阻塞（闪存写入、F_FULLFSYNC 语义）。崩溃现场日志丢一点无所谓，但进程不能在这里挂住。

修法：handler 内只 `write(2)`；需要落盘可靠性时，在 `atexit` 或正常退出路径再 `fsync`。

## 3. 轮转关闭旧 fd 与 handler 的竞态（Log.m:32-34）

现状：
```c
int old = atomic_exchange(&g_logFd, fd);
if (old >= 0) close(old);
```
handler 的执行路径是 `int fd = atomic_load(&g_logFd)`，之后才 `writeAll(fd, ...)`。若两步之间发生轮转，handler 拿到的是**已被 close 的 fd**，`write` 返回 EBADF，崩溃日志整段丢失。

修法：旧 fd 不关（生命周期内最多泄漏几个 fd，可接受），或 `dispatch_after(5s)` 再关。

---

## 附：`restorePrev(sig)` 之后的行为

同步故障（SEGV/BUS/ILL/FPE）恢复原 handler 后直接 `return`，指令重新执行、由原 handler 处理——语义正确。

建议 `restorePrev` 里对 `SIG_DFL` 显式 `signal(sig, SIG_DFL)`，而不是依赖“原来的就是默认行为”。系统收集器（CrashReporter / PLCrashReporter）会装自己的 handler，恢复顺序错了会二次崩溃。
