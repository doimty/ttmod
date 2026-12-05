# v1.27.0 代码评审：6 个待修点

前提：本版架构优于旧版，以下只列**尚未解决**的问题，按严重度排序。行号对应 `Sources/`，均以 `f0c483d` 为准。

---

## 1. 硬崩溃抓不到（Log.m:10 / :12 / :40 / :78）

现状：只注册了 `NSUncaughtExceptionHandler`。SIGSEGV / SIGBUS / SIGABRT（除 ObjC 异常外）一律走不到，日志在崩溃点直接截断——之前的"点我的闪退"就是这样没有现场。

修法：
- 启动时 `open()` 一个日志 fd 常驻；
- `sigaction(SIGSEGV/SIGBUS/SIGABRT/SIGFPE/SIGILL, SA_SIGINFO)`，handler 里只用 `write(2)`（async-signal-safe），把 `si_addr`、`pc`、`lr`、`sp` 和崩溃前 50 行环形缓冲刷出去；
- `ucontext` 里可以取到 PC/LR/SP，配合 `dladdr` 可以定位到具体镜像+偏移。

## 2. `h_setImage` 没有递归保护（ProfileUI.m:58-62）

现状：
```objc
static void h_setImage(id self, SEL _cmd, id img)
{
    if (wantsIcon(self, NO)) { UIImage *w = spIcon(); if (w) img = w; }
    orig_setImage(self, _cmd, img);
}
```
如果 `YYAnimatedImageView -setImage:` 内部调用了 `[self setImage:]`（而不是 `[super setImage:]`），就会无限递归，最终栈溢出——表现是 gum-js-loop / 主线程 SIGBUS。

修法：`static __thread int depth;` 进入时 `if (depth > 1) { orig_setImage(...); return; } depth++;` 出口 `depth--;`。

## 3. `report()` 的 `j < i` 判断会吞掉真实的 missing（Hook.m:107-113）

```objc
for (...) {
    if (g_hooks[j]->done) satisfied = YES;
    if (j < i) { satisfied = YES; break; }   // 只要前面有同 target 的 hook 就算满足
}
```
结果是：同一 target 的前一个 hook 即使 `bad` 或一直没装上，后面这条也不会再报 `missing`。调试时看到的"全绿"不可信。

修法：`j < i` 只用于**去重打印**，不参与 satisfied 判定；`satisfied` 只认 `done`。

## 4. `hidden` + height=0 双保险依赖 height hook 装成功（ProfileUI.m:108-115）

现状：`noteCell` 里既 `hidden = YES`，又靠 `HoverPageView` / `PersonalCenterViewController` 的 `tableView:heightForRowAtIndexPath:` 返回 0。如果某版本类名变化导致 height hook 没装上，就会留下**不可见的 43pt 空行**——用户看到的就是"空白一大片"。

修法：`noteCell` 里检查对应 height hook 的 `done`；未就绪时退化为改文案（setText），不要只 hidden。

## 5. `spIcon()` 失败后不再重试（ProfileUI.m:17）

现状：`tried` 一旦置真，即使 `imageNamed:` 返回 nil 也永久返回 nil。如果首次调用早于 asset 可用（冷启动早期、Assets.car 懒加载），图标永远不出来。

修法：失败时 `tried = NO`，`dispatch_after` 200ms 重试一次；或者改成每次失败后指数退避，最多 3 次。

## 6. 热路径日志开销（Log.m:12 / :78）

现状：`writeLine` 每行 `fopen` + `fseek` + `fclose`。`setImage:` / `layoutSubviews` 这类高频路径在滚动时会打出大量日志，每次 3 个 syscall，主线程抖动明显。

修法：
- 进程内保持一个常开 `NSFileHandle`（或 fd），只 append；
- 仅在崩溃 handler 里 `write` 到独立 fd；
- 高频日志走 `TTLogV` 级别，默认关闭。

---

## 附：`TTCallBlockSafely`（Util.m:60）

对 2/3 参数 block 统一传 `(long)0`：函数指针调用点在 arm64 上 x0/x1/x2 是 64 位，传 `long` 不会截断；但如果签名是 `BOOL`/`char` 参数，调用方只看低 8 位，也没问题。**结论：可用，但建议在注释里标明"只支持整数/指针参数，不支持 struct"**，避免以后有人拿它调 `CGRect` 参数的 block。
