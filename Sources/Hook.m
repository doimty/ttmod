#import "TTMod.h"
#include <mach-o/dyld.h>
#include <stdatomic.h>

// 安装策略
//   - orig 指针在替换实现「之前」写好, 不存在 orig 为 NULL 的窗口期
//   - 方法是继承来的: class_addMethod 到子类, 父类不受影响
//   - 校验返回值类型编码, 不匹配就跳过 (同一目标可登记多个类型变体)
//   - 每加载一个镜像、以及启动完成时补挂一次, 不再按时间轮询后放弃

#define TT_MAX_HOOKS 192

static TTHook *g_hooks[TT_MAX_HOOKS];
static size_t g_count;
static atomic_int g_pending;
static BOOL g_reported;

void TTRegisterHooks(TTHook *hooks, size_t count)
{
    for (size_t i = 0; i < count; i++) {
        if (g_count >= TT_MAX_HOOKS) { TTLog(@"[hook] registry full"); return; }
        g_hooks[g_count++] = &hooks[i];
    }
}

static Class resolveClass(const char *spec)
{
    char buf[256];
    strlcpy(buf, spec, sizeof buf);
    char *save = NULL;
    for (char *tok = strtok_r(buf, "|", &save); tok; tok = strtok_r(NULL, "|", &save)) {
        Class c = objc_getClass(tok);
        if (c) return c;
    }
    return Nil;
}

static char returnCode(Method m)
{
    char buf[64];
    method_getReturnType(m, buf, sizeof buf);
    const char *p = buf;
    while (*p && strchr("rnNoORVA", *p)) p++;
    return *p;
}

static BOOL sameTarget(TTHook *a, TTHook *b)
{
    return strcmp(a->cls, b->cls) == 0 && strcmp(a->sel, b->sel) == 0;
}

static void markSiblings(TTHook *h)
{
    for (size_t i = 0; i < g_count; i++) {
        TTHook *o = g_hooks[i];
        if (o != h && sameTarget(o, h)) o->done = YES;
    }
}

static void hookOne(TTHook *h)
{
    Class c = resolveClass(h->cls);
    if (!c) return;
    SEL sel = sel_registerName(h->sel);
    Method m = class_getInstanceMethod(c, sel);
    if (!m) return;

    char rc = returnCode(m);
    if (h->ret && !(rc && strchr(h->ret, rc))) {
        h->bad = YES;
        TTLogV(@"[hook] %s -%s ret '%c' not in \"%s\", variant skipped", h->cls, h->sel, rc ? rc : '?', h->ret);
        return;
    }

    IMP old = method_getImplementation(m);
    if (h->orig) *h->orig = old; // 先写 orig, 再换实现

    if (class_addMethod(c, sel, h->imp, method_getTypeEncoding(m))) {
        TTLogV(@"[hook] %s -%s (inherited, override added)", class_getName(c), h->sel);
    } else {
        IMP prev = method_setImplementation(m, h->imp);
        if (h->orig && prev != old) *h->orig = prev;
        TTLogV(@"[hook] %s -%s", class_getName(c), h->sel);
    }
    h->done = YES;
    markSiblings(h);
}

static void report(BOOL force)
{
    size_t installed = 0, pendingCnt = 0;
    for (size_t i = 0; i < g_count; i++) {
        TTHook *h = g_hooks[i];
        if (h->done) { installed++; continue; }
        BOOL satisfied = NO;
        for (size_t j = 0; j < g_count; j++)
            if (g_hooks[j]->done && sameTarget(g_hooks[j], h)) { satisfied = YES; break; }
        if (!satisfied && !h->bad) pendingCnt++;
    }
    if (pendingCnt && !force) return;
    if (g_reported) return;
    g_reported = YES;
    TTLog(@"[hook] settled: %zu/%zu entries active", installed, g_count);
    for (size_t i = 0; i < g_count; i++) {
        TTHook *h = g_hooks[i];
        if (h->done) continue;
        // satisfied 只认 done; 「前面已有同目标条目」只用于去重打印, 不算满足
        BOOL satisfied = NO, printed = NO, allBad = YES;
        for (size_t j = 0; j < g_count; j++) {
            TTHook *o = g_hooks[j];
            if (!sameTarget(o, h)) continue;
            if (o->done) satisfied = YES;
            if (!o->bad) allBad = NO;
            if (j < i) printed = YES; // 同一目标只报一次 (由第一条报)
        }
        if (satisfied || printed) continue;
        // 所有变体都类型不符才报 type-mismatch, 否则是真的没找到
        TTLog(@"[hook] %s %s -%s", allBad ? "type-mismatch" : "missing", h->cls, h->sel);
    }
}

static void installPass(void)
{
    for (size_t i = 0; i < g_count; i++) {
        TTHook *h = g_hooks[i];
        if (h->done || h->bad) continue;
        @try { hookOne(h); } @catch (NSException *e) {
            h->bad = YES;
            TTLog(@"[hook] %s -%s exception: %@", h->cls, h->sel, e.reason);
        }
    }
    report(NO);
}

static void onImageAdded(const struct mach_header *mh, intptr_t slide)
{
    if (atomic_exchange(&g_pending, 1)) return; // 合并成一次
    dispatch_async(dispatch_get_main_queue(), ^{
        atomic_store(&g_pending, 0);
        installPass();
    });
}

void TTHookStart(void)
{
    installPass();
    _dyld_register_func_for_add_image(onImageAdded);
    [[NSNotificationCenter defaultCenter]
        addObserverForName:UIApplicationDidFinishLaunchingNotification object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
        installPass();
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ report(YES); });
    }];
}
