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

static UIImage *spIcon(void)
{
    static UIImage *img;
    static BOOL tried;
    if (!tried) {
        tried = YES;
        for (size_t i = 0; i < TT_COUNT(kIconNames) && !img; i++) img = [UIImage imageNamed:kIconNames[i]];
        if (!img) TTLog(@"[vip] superplayer icon asset not found");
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

static void (*orig_setImage)(id, SEL, id);
static void h_setImage(id self, SEL _cmd, id img)
{
    @try {
        if (wantsIcon(self, NO)) { UIImage *w = spIcon(); if (w) img = w; }
    } @catch (NSException *e) { }
    orig_setImage(self, _cmd, img);
}

static void fixIcon(UIImageView *v, BOOL refresh)
{
    @try {
        if (!wantsIcon(v, refresh)) return;
        UIImage *w = spIcon();
        if (w && v.image != w) v.image = w;
    } @catch (NSException *e) { }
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

static void noteCell(UITableView *tv, NSIndexPath *ip, UITableViewCell *cell)
{
    if (!tv || !ip) return;
    if (!isEntryCell(cell)) {
        if (isEntryIP(tv, ip)) { g_entrySection = g_entryRow = -1; } // 数据变了, 这行已不是入口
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
        @try { noteCell(tv, ip, c); } @catch (NSException *e) { }                        \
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

void TTProfileUIRegister(void) { TTRegisterHooks(g_hooks, TT_COUNT(g_hooks)); }
