#import "TTMod.h"

#pragma mark - 个人页大会员图标
//
// 定位规则集中在这里, App 改版时只改这几个常量。
// 判定结果缓存在视图上, 只在 didMoveToWindow 时重新计算, 不再每次 setImage 都爬父视图。

static const char *kIconAncestorTokens[] = { "PersonalDetail" };
static const int kIconAncestorDepth = 10;
static const CGFloat kIconSize = 28, kIconTolerance = 2;
static NSString *const kIconNames[] = {
    @"ic_profile_superplayer_lv8", @"ic_profile_superplayer_lv1", @"ic_profile_superplayer_lv",
};

static char kIsProfileIconKey;

// 失败不永久放弃: 冷启动早期 Assets.car 可能还没就绪, 按 0.2s / 0.4s 退避再试, 最多 3 次。
// 只在主线程调用 (wantsIcon 已保证)。重试由之后的 setImage / layoutSubviews 触发, 不另开定时器。
static const int kIconMaxTries = 3;

static UIImage *spIcon(void)
{
    static UIImage *img;
    static int tries;
    static CFTimeInterval nextTry;
    if (img || tries >= kIconMaxTries) return img;
    CFTimeInterval now = CACurrentMediaTime();
    if (now < nextTry) return nil;
    tries++;
    for (size_t i = 0; i < TT_COUNT(kIconNames) && !img; i++) img = [UIImage imageNamed:kIconNames[i]];
    if (img) {
        if (tries > 1) TTLog(@"[vip] superplayer icon asset loaded on try %d", tries);
    } else if (tries >= kIconMaxTries) {
        TTLog(@"[vip] superplayer icon asset not found after %d tries", tries);
    } else {
        nextTry = now + 0.2 * (1 << (tries - 1));
        TTLogV(@"[vip] superplayer icon asset not ready, retry %d", tries);
    }
    return img;
}

static BOOL computeIsProfileIcon(UIView *v)
{
    UIView *p = v;
    for (int i = 0; i < kIconAncestorDepth && p; i++, p = p.superview) {
        const char *cn = object_getClassName(p);
        for (size_t k = 0; k < TT_COUNT(kIconAncestorTokens); k++)
            if (cn && strstr(cn, kIconAncestorTokens[k])) return YES;
    }
    return NO;
}

static BOOL isProfileIcon(UIView *v, BOOL refresh)
{
    NSNumber *cached = refresh ? nil : objc_getAssociatedObject(v, &kIsProfileIconKey);
    if (cached) return cached.boolValue;
    BOOL r = v.window ? computeIsProfileIcon(v) : NO;
    if (v.window) objc_setAssociatedObject(v, &kIsProfileIconKey, @(r), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return r;
}

static BOOL wantsIcon(UIView *v, BOOL refresh)
{
    if (![NSThread isMainThread]) return NO;
    CGRect b = v.bounds;
    if (fabs(b.size.width - kIconSize) > kIconTolerance || fabs(b.size.height - kIconSize) > kIconTolerance) return NO;
    return isProfileIcon(v, refresh);
}

// 递归保护: 如果 YYAnimatedImageView 内部是 [self setImage:] 而不是 [super setImage:],
// 或者 fixIcon 里的 v.image = w 又触发了 layout -> fixIcon, 重入时只走原实现, 不再做替换逻辑。
static __thread int g_iconDepth;

static void (*orig_setImage)(id, SEL, id);
static void h_setImage(id self, SEL _cmd, id img)
{
    if (g_iconDepth > 0) { orig_setImage(self, _cmd, img); return; }
    g_iconDepth++;
    @try {
        if (wantsIcon(self, NO)) { UIImage *w = spIcon(); if (w) img = w; }
    } @catch (NSException *e) { }
    orig_setImage(self, _cmd, img);
    g_iconDepth--;
}

static void fixIcon(UIImageView *v, BOOL refresh)
{
    if (g_iconDepth > 0) return;
    g_iconDepth++;
    @try {
        if (wantsIcon(v, refresh)) {
            UIImage *w = spIcon();
            if (w && v.image != w) v.image = w;
        }
    } @catch (NSException *e) { }
    g_iconDepth--;
}

static void (*orig_layout)(id, SEL);
static void h_layout(id self, SEL _cmd)
{
    orig_layout(self, _cmd);
    fixIcon(self, NO);
}

static void (*orig_didMove)(id, SEL);
static void h_didMove(id self, SEL _cmd)
{
    orig_didMove(self, _cmd);
    fixIcon(self, YES);
}

#pragma mark - 折叠「开通超级玩家」入口行
//
// 在 cellForRow 认出 SuperPlayerEntryCell, 记住位置;
// 位置第一次确定/变化时 begin/endUpdates 一次重算高度, 不 reloadData, 不会循环。

static __weak UITableView *g_entryTable;
static NSInteger g_entrySection = -1, g_entryRow = -1;

static BOOL isEntryCell(id cell)
{
    const char *cn = cell ? object_getClassName(cell) : NULL;
    return cn && strstr(cn, "SuperPlayerEntryCell") != NULL;
}

static BOOL isEntryIP(UITableView *tv, NSIndexPath *ip)
{
    return tv && ip && tv == g_entryTable && ip.section == g_entrySection && ip.row == g_entryRow;
}

static BOOL heightHookReady(IMP heightImp);

static void noteCell(UITableView *tv, NSIndexPath *ip, UITableViewCell *cell, IMP heightImp)
{
    if (!tv || !ip) return;
    if (!isEntryCell(cell)) {
        if (isEntryIP(tv, ip)) { g_entrySection = g_entryRow = -1; } // 数据变了, 这行已不是入口
        return;
    }
    // hidden 必须和 height=0 配套: height hook 没装上 (类名改版等) 时只 hidden 会留下一块不可见的空行,
    // 这时宁可让入口照常显示, 也不要「空白一大片」。
    if (!heightHookReady(heightImp)) {
        cell.hidden = NO;
        static BOOL warned;
        if (!warned) { warned = YES; TTLog(@"[vip] height hook not installed, entry row left visible"); }
        return;
    }
    cell.hidden = YES;
    if (isEntryIP(tv, ip)) return;
    g_entryTable = tv; g_entrySection = ip.section; g_entryRow = ip.row;
    TTLogV(@"[vip] entry row at %ld-%ld, collapsing", (long)ip.section, (long)ip.row);
    __weak UITableView *weakTv = tv;
    dispatch_async(dispatch_get_main_queue(), ^{
        UITableView *t = weakTv;
        if (!t.window) return;
        @try { [t beginUpdates]; [t endUpdates]; }
        @catch (NSException *e) { TTLog(@"[vip] collapse exception: %@", e.reason); }
    });
}

typedef double (*HeightFn)(id, SEL, UITableView *, NSIndexPath *);
typedef id (*CellFn)(id, SEL, UITableView *, NSIndexPath *);

#define TT_TABLE_HOOKS(tag)                                                              \
    static HeightFn orig_height_##tag;                                                   \
    static CellFn orig_cell_##tag;                                                       \
    static double h_height_##tag(id self, SEL _cmd, UITableView *tv, NSIndexPath *ip) {  \
        if (isEntryIP(tv, ip)) return 0.0;                                               \
        return orig_height_##tag(self, _cmd, tv, ip);                                    \
    }                                                                                    \
    static id h_cell_##tag(id self, SEL _cmd, UITableView *tv, NSIndexPath *ip) {        \
        id c = orig_cell_##tag(self, _cmd, tv, ip);                                      \
        @try { noteCell(tv, ip, c, (IMP)h_height_##tag); } @catch (NSException *e) { }                        \
        return c;                                                                        \
    }

TT_TABLE_HOOKS(hover)
TT_TABLE_HOOKS(pc)

static TTHook g_hooks[] = {
    TT_HOOK("YYAnimatedImageView", "setImage:", "v", h_setImage, &orig_setImage),
    TT_HOOK("YYAnimatedImageView", "layoutSubviews", "v", h_layout, &orig_layout),
    TT_HOOK("YYAnimatedImageView", "didMoveToWindow", "v", h_didMove, &orig_didMove),
    TT_HOOK("_TtC13UserComponent13HoverPageView|UserComponent.HoverPageView",
            "tableView:heightForRowAtIndexPath:", "d", h_height_hover, &orig_height_hover),
    TT_HOOK("_TtC13UserComponent13HoverPageView|UserComponent.HoverPageView",
            "tableView:cellForRowAtIndexPath:", "@", h_cell_hover, &orig_cell_hover),
    TT_HOOK("PersonalCenterViewController", "tableView:heightForRowAtIndexPath:", "d", h_height_pc, &orig_height_pc),
    TT_HOOK("PersonalCenterViewController", "tableView:cellForRowAtIndexPath:", "@", h_cell_pc, &orig_cell_pc),
};

static BOOL heightHookReady(IMP heightImp)
{
    for (size_t i = 0; i < TT_COUNT(g_hooks); i++)
        if (g_hooks[i].imp == heightImp) return g_hooks[i].done;
    return NO;
}

void TTProfileUIRegister(void) { TTRegisterHooks(g_hooks, TT_COUNT(g_hooks)); }
