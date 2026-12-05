// TTMod — TT语音 去广告 + 会员伪装
// Target: com.yiyou.tt (TT语音 6.90.0), iOS 15+
//
// 静态依据（TT 6.90.0 ObjC 元数据）:
//   广告: TTADComponent(应用层) -> MS 美数 -> ABU 聚合 -> CSJ/GDT/KS
//   会员: TTUGCUserInfo._superPlayerLevel (TTSuperPlayerLevel)
//         TTSuperPlayerManager -isShowSuperPlayerAccount:  (开通横幅)
//         TTSuperPlayer -getLevel/-getVipStatus/-getInformation
//
// 注入早于 App 类注册: 先立即挂一遍，再每 300ms 补挂缺的，全部装上就停。
//
// v1.26 闪退修复要点:
//   1. 安装器不再改到父类: 继承来的方法先 class_addMethod 到子类
//   2. 每个 hook 各用各的 orig 指针 (以前两个 heightForRow 共用一个)
//   3. 删除 FakePlayer: 不再把一个 isMe=YES / account=@"spoof" 的假对象
//      塞给所有用户和 Swift 的 SuperPlayerEntryCell
//   4. 伪造模型对象时每个 setter 先 respondsToSelector，整体 @try
//   5. nobilityInfo 只补自己能看到的 TTUGCUserInfo，不再给所有联系人/房间成员发假贵族
//   6. 去掉调试用的 360 个定时器、视图树 dump、全局 UIView didMoveToWindow
//   7. 记录未捕获异常到 ttmod.log，方便下次定位

#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dispatch/dispatch.h>
#include <string.h>
#include <math.h>

#pragma mark - log

static NSString *g_logPath;
static dispatch_queue_t g_logQueue;
static NSDateFormatter *g_logFmt;

static void TTLog(NSString *fmt, ...)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        g_logPath = [[NSTemporaryDirectory() stringByAppendingPathComponent:@"ttmod.log"] retain];
        g_logQueue = dispatch_queue_create("ttmod.log", DISPATCH_QUEUE_SERIAL);
        g_logFmt = [[NSDateFormatter alloc] init];
        [g_logFmt setDateFormat:@"HH:mm:ss.SSS"];
    });
    va_list ap;
    va_start(ap, fmt);
    NSString *body = [[[NSString alloc] initWithFormat:fmt arguments:ap] autorelease];
    va_end(ap);
    NSDate *now = [NSDate date];
    NSString *line = nil;
    @synchronized (g_logFmt) {
        line = [[NSString alloc] initWithFormat:@"%@ %@\n", [g_logFmt stringFromDate:now], body];
    }
    NSLog(@"[TTMod] %@", body);
    dispatch_async(g_logQueue, ^{
        NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:g_logPath];
        if (!fh) {
            [[NSFileManager defaultManager] createFileAtPath:g_logPath contents:nil attributes:nil];
            fh = [NSFileHandle fileHandleForWritingAtPath:g_logPath];
        }
        if (fh) {
            [fh seekToEndOfFile];
            [fh writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
            [fh closeFile];
        }
        [line release];
    });
}

// 崩溃前把异常原因和调用栈同步写进日志
static NSUncaughtExceptionHandler *g_prevExcHandler;
static void ttmod_exc_handler(NSException *e)
{
    NSString *s = [NSString stringWithFormat:@"[crash] %@: %@\n%@\n",
                   e.name, e.reason, [e.callStackSymbols componentsJoinedByString:@"\n"]];
    NSLog(@"[TTMod] %@", s);
    if (g_logPath) {
        NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:g_logPath];
        if (fh) {
            [fh seekToEndOfFile];
            [fh writeData:[s dataUsingEncoding:NSUTF8StringEncoding]];
            [fh synchronizeFile];
            [fh closeFile];
        }
    }
    if (g_prevExcHandler) g_prevExcHandler(e);
}

static const unsigned int kFakeVipLevel = 9;
static const long long kFakeSpLevel = 8;

#pragma mark - safe setters

static inline BOOL RS(id o, const char *s) { return o && [o respondsToSelector:sel_registerName(s)]; }
#define SET_I64(o, s, v)  do { if (RS(o, s)) ((void (*)(id, SEL, long long))objc_msgSend)(o, sel_registerName(s), (long long)(v)); } while (0)
#define SET_U64(o, s, v)  do { if (RS(o, s)) ((void (*)(id, SEL, unsigned long long))objc_msgSend)(o, sel_registerName(s), (unsigned long long)(v)); } while (0)
#define SET_BOOL(o, s, v) do { if (RS(o, s)) ((void (*)(id, SEL, BOOL))objc_msgSend)(o, sel_registerName(s), (BOOL)(v)); } while (0)
#define SET_F32(o, s, v)  do { if (RS(o, s)) ((void (*)(id, SEL, float))objc_msgSend)(o, sel_registerName(s), (float)(v)); } while (0)
#define SET_OBJ(o, s, v)  do { if (RS(o, s)) ((void (*)(id, SEL, id))objc_msgSend)(o, sel_registerName(s), (id)(v)); } while (0)

static id NewObj(const char *cls)
{
    Class C = objc_getClass(cls);
    if (!C) return nil;
    return [[C alloc] init]; // +1, 由调用方缓存
}

#pragma mark - fake models

static id SPLevel(void)
{
    static id cached = nil;
    static BOOL failed = NO;
    if (cached || failed) return cached;
    @try {
        id o = NewObj("TTSuperPlayerLevel");
        if (!o) return nil;
        SET_I64(o, "setSpLevel:", kFakeSpLevel);
        SET_BOOL(o, "setIsSvip:", YES);
        SET_I64(o, "setSuperPlayerType:", 2);
        SET_BOOL(o, "setIsYearMember:", YES);
        SET_I64(o, "setSpValue:", 88888);
        cached = o;
    } @catch (NSException *e) {
        failed = YES;
        TTLog(@"[vip] SPLevel build exception: %@", e.reason);
    }
    return cached;
}

static id SPInformation(void)
{
    static id cached = nil;
    static BOOL failed = NO;
    if (cached || failed) return cached;
    @try {
        id o = NewObj("TTSuperPlayerInformation");
        if (!o) return nil;
        SET_U64(o, "setLevel:", kFakeSpLevel);
        SET_BOOL(o, "setIsSvip:", YES);
        SET_U64(o, "setSuperPlayerType:", 2);
        SET_OBJ(o, "setPrivileges:", [NSArray array]);
        long long now = (long long)[[NSDate date] timeIntervalSince1970];
        SET_I64(o, "setBeginTimestamp:", now - 86400);
        SET_I64(o, "setEndTimestamp:", now + 365LL * 86400);
        cached = o;
    } @catch (NSException *e) {
        failed = YES;
        TTLog(@"[vip] SPInformation build exception: %@", e.reason);
    }
    return cached;
}

#pragma mark - ad hooks

static void h_splash_show(id self, SEL _cmd, id posId, id show, id close) { }
static void h_inter_show(id self, SEL _cmd, id cfg, id show, id close) { }
static void h_advisitor(id self, SEL _cmd, id data) { }

static BOOL h_yes(id self, SEL _cmd) { return YES; }
static void h_void(id self, SEL _cmd) { }
static void h_void1(id self, SEL _cmd, id a) { }
static BOOL h_no1(id self, SEL _cmd, id a) { return NO; }

static void (*orig_present)(id, SEL, id, BOOL, id);
static void h_present(id self, SEL _cmd, id vc, BOOL animated, id completion)
{
    const char *cn = vc ? object_getClassName(vc) : NULL;
    if (cn && (strstr(cn, "Splash") || strstr(cn, "Interstitial") ||
               strstr(cn, "RewardVideo") || strstr(cn, "AdViewController"))) {
        TTLog(@"[ad] blocked present: %s", cn);
        return;
    }
    orig_present(self, _cmd, vc, animated, completion);
}

static void (*orig_addSubview)(id, SEL, id);
static void h_addSubview(id self, SEL _cmd, id view)
{
    if (view && [self isKindOfClass:[UIWindow class]]) {
        const char *cn = object_getClassName(view);
        if (cn && (strstr(cn, "Splash") || strstr(cn, "AdView") || strstr(cn, "BannerAd") ||
                   strstr(cn, "AdContainer") || strstr(cn, "Interstitial"))) {
            CGRect f = [view frame];
            CGSize s = [UIScreen mainScreen].bounds.size;
            if (f.size.width >= s.width * 0.9 && f.size.height >= s.height * 0.9) {
                TTLog(@"[ad] blocked window addSubview: %s", cn);
                return;
            }
        }
    }
    orig_addSubview(self, _cmd, view);
}

static void (*orig_makeKey)(id, SEL);
static void h_makeKey(id self, SEL _cmd)
{
    const char *cn = object_getClassName(self);
    id rvc = [(UIWindow *)self rootViewController];
    const char *rn = rvc ? object_getClassName(rvc) : NULL;
    if ((cn && (strstr(cn, "Splash") || strstr(cn, "AdWindow") || strstr(cn, "AdViewController"))) ||
        (rn && (strstr(rn, "Splash") || strstr(rn, "AdViewController") || strstr(rn, "Interstitial")))) {
        TTLog(@"[ad] blocked ad window: %s", cn);
        return;
    }
    orig_makeKey(self, _cmd);
}

#pragma mark - vip hooks

static unsigned int (*orig_ugc_vip)(id, SEL);
static unsigned int h_ugc_vip(id self, SEL _cmd)
{
    unsigned int v = orig_ugc_vip ? orig_ugc_vip(self, _cmd) : 0;
    return v ? v : kFakeVipLevel;
}

static unsigned int (*orig_grow_vip)(id, SEL);
static unsigned int h_grow_vip(id self, SEL _cmd)
{
    unsigned int v = orig_grow_vip ? orig_grow_vip(self, _cmd) : 0;
    return v ? v : kFakeVipLevel;
}

static id (*orig_ugc_sp)(id, SEL);
static id h_ugc_sp(id self, SEL _cmd)
{
    id v = orig_ugc_sp ? orig_ugc_sp(self, _cmd) : nil;
    return v ? v : SPLevel();
}

static unsigned long long (*orig_get_level)(id, SEL);
static unsigned long long h_get_level(id self, SEL _cmd)
{
    unsigned long long v = orig_get_level ? orig_get_level(self, _cmd) : 0;
    return v ? v : (unsigned long long)kFakeSpLevel;
}

static id (*orig_get_sp_level)(id, SEL);
static id h_get_sp_level(id self, SEL _cmd)
{
    id v = orig_get_sp_level ? orig_get_sp_level(self, _cmd) : nil;
    return v ? v : SPLevel();
}

static unsigned long long (*orig_vip_status)(id, SEL);
static unsigned long long h_vip_status(id self, SEL _cmd)
{
    unsigned long long v = orig_vip_status ? orig_vip_status(self, _cmd) : 0;
    return v ? v : 1;
}

static id (*orig_get_info)(id, SEL);
static id h_get_info(id self, SEL _cmd)
{
    id v = orig_get_info ? orig_get_info(self, _cmd) : nil;
    return v ? v : SPInformation();
}

static BOOL h_show_account(id self, SEL _cmd, id account) { return NO; }

// 只改「我」自己的 TTSuperPlayer，让 App 自己按会员态渲染
static id (*orig_mePlayer)(id, SEL);
static id h_mePlayer(id self, SEL _cmd)
{
    id p = orig_mePlayer ? orig_mePlayer(self, _cmd) : nil;
    if (!p) return nil;
    @try {
        if (RS(p, "status") &&
            ((unsigned long long (*)(id, SEL))objc_msgSend)(p, sel_registerName("status")) == 0) {
            SET_U64(p, "setStatus:", 3ULL);
        }
        if (RS(p, "information")) {
            id info = ((id (*)(id, SEL))objc_msgSend)(p, sel_registerName("information"));
            if (!info || info == [NSNull null]) {
                id fake = SPInformation();
                if (fake) SET_OBJ(p, "setInformation:", fake);
            }
        }
    } @catch (NSException *e) {
        TTLog(@"[vip] mePlayer spoof exception: %@", e.reason);
    }
    return p;
}

#pragma mark - profile icon

static BOOL isProfileIcon(UIView *v)
{
    UIView *p = v;
    for (int i = 0; i < 10 && p; i++) {
        const char *cn = object_getClassName(p);
        if (cn && strstr(cn, "PersonalDetail")) return YES;
        p = p.superview;
    }
    return NO;
}

static UIImage *SPIcon(void)
{
    static UIImage *img = nil;
    if (img) return img;
    img = [UIImage imageNamed:@"ic_profile_superplayer_lv8"];
    if (!img) img = [UIImage imageNamed:@"ic_profile_superplayer_lv1"];
    if (!img) img = [UIImage imageNamed:@"ic_profile_superplayer_lv"];
    [img retain];
    return img;
}

static BOOL wantsSPIcon(UIView *v)
{
    if (![NSThread isMainThread]) return NO;
    CGRect b = v.bounds;
    if (fabs(b.size.width - 28) > 2 || fabs(b.size.height - 28) > 2) return NO;
    return isProfileIcon(v);
}

static void (*orig_setImage)(id, SEL, id);
static __thread int s_setimg_depth = 0;
static void h_setImage(id self, SEL _cmd, id img)
{
    if (s_setimg_depth > 0) { orig_setImage(self, _cmd, img); return; }
    s_setimg_depth++;
    @try {
        if (wantsSPIcon((UIView *)self)) {
            UIImage *want = SPIcon();
            if (want) img = want;
        }
    } @catch (NSException *e) { }
    orig_setImage(self, _cmd, img);
    s_setimg_depth--;
}

static void fixIcon(UIView *v)
{
    @try {
        if (!wantsSPIcon(v)) return;
        UIImage *want = SPIcon();
        if (want && [(UIImageView *)v image] != want) [(UIImageView *)v setImage:want];
    } @catch (NSException *e) { }
}

static void (*orig_sp_layout)(id, SEL);
static void h_sp_layout(id self, SEL _cmd)
{
    orig_sp_layout(self, _cmd);
    fixIcon((UIView *)self);
}

static void (*orig_yy_didMove)(id, SEL);
static void h_yy_didMove(id self, SEL _cmd)
{
    orig_yy_didMove(self, _cmd);
    fixIcon((UIView *)self);
}

#pragma mark - nobility (贵族)

static const int kNobleLevel = 9;

static id NobleInfo(void)
{
    static id cached = nil;
    static BOOL failed = NO;
    if (cached || failed) return cached;
    @try {
        id o = NewObj("TTNobilityInfo");
        if (!o) return nil;
        SET_I64(o, "setLevel:", kNobleLevel);
        SET_F32(o, "setFLevel:", kNobleLevel);
        SET_BOOL(o, "setVisible:", YES);
        SET_U64(o, "setValue:", 999999ULL);
        SET_U64(o, "setKeepValue:", 999999ULL);
        cached = o;
    } @catch (NSException *e) {
        failed = YES;
        TTLog(@"[noble] NobleInfo build exception: %@", e.reason);
    }
    return cached;
}

static float (*orig_noble_flevel)(id, SEL);
static float h_noble_flevel(id self, SEL _cmd)
{
    float v = orig_noble_flevel ? orig_noble_flevel(self, _cmd) : 0;
    return v < (float)kNobleLevel ? (float)kNobleLevel : v;
}

static unsigned int (*orig_noble_level)(id, SEL);
static unsigned int h_noble_level(id self, SEL _cmd)
{
    unsigned int v = orig_noble_level ? orig_noble_level(self, _cmd) : 0;
    return v < (unsigned)kNobleLevel ? (unsigned)kNobleLevel : v;
}

static id (*orig_noble_ugc)(id, SEL);
static id h_noble_ugc(id self, SEL _cmd)
{
    id v = orig_noble_ugc ? orig_noble_ugc(self, _cmd) : nil;
    return v ? v : NobleInfo();
}

static BOOL h_noble_priv_true(id self, SEL _cmd) { return YES; }

static void enableNoblePrivileges(void)
{
    Class C = objc_getClass("TTNobilityPrivilege");
    if (!C) return;
    const char *selNames[] = {
        // 不强开 isTrumpet: 小喇叭次数在服务端，客户端以为有特权就会进房拉取，
        // 服务端拒绝 -> 每次进房提示「拉取小喇叭失败」
        "isChatingMessageColor", "isExclusiveNameplate",
        "isExclusiveMagicexpression", "isMicAperture", "isHightMicAperture",
        "isMicNicknameColor", "isEnterPgcInvisible", "isVisible",
        "isFriendRedName", "isExclusivePresent", "isOnlineInVisible",
        "isNobilityFriendRedV2", "isGodKingMicNicknameColor"
    };
    for (unsigned i = 0; i < sizeof(selNames) / sizeof(selNames[0]); i++) {
        SEL s = sel_registerName(selNames[i]);
        Method m = class_getInstanceMethod(C, s);
        if (!m) continue;
        if (!class_addMethod(C, s, (IMP)h_noble_priv_true, method_getTypeEncoding(m)))
            method_setImplementation(m, (IMP)h_noble_priv_true);
    }
}

#pragma mark - collapse SuperPlayer entry row
//
// 以前: setSuperPlayerWithPlayer: 里找 indexPath -> 永远是 nil (cell 还没进表)，
//       日志里一次 "entry row at" 都没出现过，折叠从没生效。
// 现在: 在 cellForRow 里认出 SuperPlayerEntryCell，记住位置，
//       只在位置第一次确定/变化时 begin/endUpdates 一次重算高度，不 reloadData，不会循环。

static UITableView *g_entryTable = nil;      // 只做指针比较，不发消息
static NSInteger g_entrySection = -1, g_entryRow = -1;

static BOOL isEntryCell(id cell)
{
    const char *cn = cell ? object_getClassName(cell) : NULL;
    return cn && strstr(cn, "SuperPlayerEntryCell") != NULL;
}

static void noteEntryCell(UITableView *tv, NSIndexPath *ip, UITableViewCell *cell)
{
    if (!tv || !ip || !isEntryCell(cell)) return;
    cell.hidden = YES;
    if (tv == g_entryTable && ip.section == g_entrySection && ip.row == g_entryRow) return;
    g_entryTable = tv; g_entrySection = ip.section; g_entryRow = ip.row;
    TTLog(@"[vip] entry row at %ld-%ld, collapsing", (long)ip.section, (long)ip.row);
    UITableView *keep = [tv retain];
    dispatch_async(dispatch_get_main_queue(), ^{
        @try {
            if (keep.window) { [keep beginUpdates]; [keep endUpdates]; }
        } @catch (NSException *e) {
            TTLog(@"[vip] collapse exception: %@", e.reason);
        }
        [keep release];
    });
}

static BOOL isEntryIP(UITableView *tv, NSIndexPath *ip)
{
    return tv && tv == g_entryTable && ip && ip.section == g_entrySection && ip.row == g_entryRow;
}

typedef double (*HeightFn)(id, SEL, UITableView *, NSIndexPath *);
typedef id (*CellFn)(id, SEL, UITableView *, NSIndexPath *);

static HeightFn orig_height_hover, orig_height_pc;
static CellFn orig_cell_hover, orig_cell_pc;

static double h_height_hover(id self, SEL _cmd, UITableView *tv, NSIndexPath *ip)
{
    if (isEntryIP(tv, ip)) return 0.0;
    return orig_height_hover(self, _cmd, tv, ip);
}
static double h_height_pc(id self, SEL _cmd, UITableView *tv, NSIndexPath *ip)
{
    if (isEntryIP(tv, ip)) return 0.0;
    return orig_height_pc(self, _cmd, tv, ip);
}
static id h_cell_hover(id self, SEL _cmd, UITableView *tv, NSIndexPath *ip)
{
    id c = orig_cell_hover(self, _cmd, tv, ip);
    @try { noteEntryCell(tv, ip, c); } @catch (NSException *e) { }
    return c;
}
static id h_cell_pc(id self, SEL _cmd, UITableView *tv, NSIndexPath *ip)
{
    id c = orig_cell_pc(self, _cmd, tv, ip);
    @try { noteEntryCell(tv, ip, c); } @catch (NSException *e) { }
    return c;
}

#pragma mark - installer

typedef struct {
    const char *cls;
    const char *sel;
    IMP imp;
    IMP *orig;
    int done;
} HookSpec;

#define HK(c, s, i, o) {c, s, (IMP)(i), (IMP *)(o), 0}

static HookSpec g_specs[] = {
    // ads
    HK("_TtC13TTADComponent17TTADSplashManager", "showSplashAdMsgWithCliPosId:showBlock:closeBlock:", h_splash_show, NULL),
    HK("_TtC13TTADComponent23TTInterstitialAdManager", "showInterstitialAdMsgWithCfg:showBlock:closeBlock:", h_inter_show, NULL),
    HK("TTModernAdDataVisitorManager", "dispatchToVistiorsWithAdData:", h_advisitor, NULL),
    HK("ABUSplashAd", "showInWindow:", h_no1, NULL),
    HK("ABUSplashAd", "showInWindowWithBlock:", h_no1, NULL),
    HK("ABUInterstitialAd", "showAdFromRootViewController:", h_no1, NULL),
    HK("ABURewardedVideoAd", "showAdFromRootViewController:", h_no1, NULL),
    HK("MSBaseSplashAd", "showPlatformAd", h_void, NULL),
    HK("MSBaseSplashAd", "showPlatformAdWithBottomView:", h_void1, NULL),
    HK("CSJSplashAd", "showSplashViewInRootViewController:", h_no1, NULL),
    HK("GMSplashAd", "showSplashViewInRootViewController:", h_no1, NULL),
    HK("DM_SplashAd", "showSplashViewInRootViewController:", h_no1, NULL),
    HK("AdScopeADNSplashAd", "showSplashViewInRootViewController:", h_no1, NULL),
    HK("XAdBaseSplashAd", "showAdInWindow:", h_no1, NULL),
    HK("BeiZiSplash", "BeiZi_showSplashAdWithWindow:", h_no1, NULL),
    HK("MSSplashAd", "showSplashAdInWindow:", h_no1, NULL),
    HK("BaiduMobAdSplash", "showInContainerView:", h_no1, NULL),
    HK("UIWindow", "makeKeyAndVisible", h_makeKey, &orig_makeKey),
    HK("UIViewController", "presentViewController:animated:completion:", h_present, &orig_present),
    HK("UIWindow", "addSubview:", h_addSubview, &orig_addSubview),
    // profile icon (只挂在 YYAnimatedImageView 自己身上)
    HK("YYAnimatedImageView", "setImage:", h_setImage, &orig_setImage),
    HK("YYAnimatedImageView", "layoutSubviews", h_sp_layout, &orig_sp_layout),
    HK("YYAnimatedImageView", "didMoveToWindow", h_yy_didMove, &orig_yy_didMove),
    // entry row collapse: 每个类各自的 orig
    HK("_TtC13UserComponent13HoverPageView", "tableView:heightForRowAtIndexPath:", h_height_hover, &orig_height_hover),
    HK("_TtC13UserComponent13HoverPageView", "tableView:cellForRowAtIndexPath:", h_cell_hover, &orig_cell_hover),
    HK("PersonalCenterViewController", "tableView:heightForRowAtIndexPath:", h_height_pc, &orig_height_pc),
    HK("PersonalCenterViewController", "tableView:cellForRowAtIndexPath:", h_cell_pc, &orig_cell_pc),
    // vip
    HK("TTSuperPlayerManager", "mePlayer", h_mePlayer, &orig_mePlayer),
    HK("TTUGCUserInfo", "vipLevel", h_ugc_vip, &orig_ugc_vip),
    HK("TTMyGrowInfo", "vipLevel", h_grow_vip, &orig_grow_vip),
    HK("TTUGCUserInfo", "superPlayerLevel", h_ugc_sp, &orig_ugc_sp),
    HK("TTSuperPlayerManager", "isMySuperPlayerActive", h_yes, NULL),
    HK("TTSuperPlayerManager", "isShowSuperPlayerAccount:", h_show_account, NULL),
    HK("TTSuperPlayer", "isSuperPlayerActive", h_yes, NULL),
    HK("TTSuperPlayer", "isYearMembership", h_yes, NULL),
    HK("TTSuperPlayer", "getLevel", h_get_level, &orig_get_level),
    HK("TTSuperPlayer", "getInformation", h_get_info, &orig_get_info),
    HK("TTSuperPlayer", "getSuperPlayerLevel", h_get_sp_level, &orig_get_sp_level),
    HK("TTSuperPlayer", "getVipStatus", h_vip_status, &orig_vip_status),
    HK("TTSuperPlayer", "isSvip", h_yes, NULL),
    HK("TTSuperPlayerLevel", "isSuperPlayer", h_yes, NULL),
    HK("TTSuperPlayerLevel", "isSvip", h_yes, NULL),
    HK("TTSuperPlayerInformation", "isSvip", h_yes, NULL),
    // nobility
    HK("TTNobilityInfo", "level", h_noble_level, &orig_noble_level),
    HK("TTNobilityInfo", "fLevel", h_noble_flevel, &orig_noble_flevel),
    HK("TTUGCUserInfo", "nobilityInfo", h_noble_ugc, &orig_noble_ugc),
};

#define NSPECS ((int)(sizeof(g_specs) / sizeof(g_specs[0])))

// 方法是继承来的: 往子类加一个覆盖，orig 指向父类实现，父类不受影响。
// 方法是本类自己的: 直接替换。
static BOOL hookOne(HookSpec *sp)
{
    Class c = objc_getClass(sp->cls);
    if (!c) return NO;
    SEL sel = sel_registerName(sp->sel);
    Method m = class_getInstanceMethod(c, sel);
    if (!m) return NO;
    IMP old;
    if (class_addMethod(c, sel, sp->imp, method_getTypeEncoding(m))) {
        old = method_getImplementation(m);
        TTLog(@"[hook] %s -%s (inherited, override added)", sp->cls, sp->sel);
    } else {
        old = method_setImplementation(m, sp->imp);
        TTLog(@"[hook] %s -%s", sp->cls, sp->sel);
    }
    if (sp->orig) *sp->orig = old;
    return YES;
}

static int remaining(void)
{
    int n = 0;
    for (int i = 0; i < NSPECS; i++) if (!g_specs[i].done) n++;
    return n;
}

static void install_pass(void)
{
    for (int i = 0; i < NSPECS; i++) {
        HookSpec *sp = &g_specs[i];
        if (sp->done) continue;
        if (hookOne(sp)) sp->done = 1;
    }
}

static int g_last_hooked = -1;
static int g_stall = 0;

static void finish_install(void)
{
    enableNoblePrivileges();
    TTLog(@"[hook] settled: %d/%d installed", NSPECS - remaining(), NSPECS);
    for (int i = 0; i < NSPECS; i++)
        if (!g_specs[i].done) TTLog(@"[hook] missing %s -%s", g_specs[i].cls, g_specs[i].sel);
}

static void tick(void)
{
    install_pass();
    if (remaining() == 0) { finish_install(); return; }
    if (g_last_hooked == NSPECS - remaining()) {
        if (++g_stall >= 12) { finish_install(); return; }
    } else {
        g_last_hooked = NSPECS - remaining();
        g_stall = 0;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(300 * NSEC_PER_MSEC)),
                   dispatch_get_main_queue(), ^{ tick(); });
}

__attribute__((constructor)) static void ttmod_init(void)
{
    @autoreleasepool {
        TTLog(@"=== loaded v1.26.1 ===");
        g_prevExcHandler = NSGetUncaughtExceptionHandler();
        NSSetUncaughtExceptionHandler(&ttmod_exc_handler);
        install_pass();
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(300 * NSEC_PER_MSEC)),
                   dispatch_get_main_queue(), ^{ tick(); });
}
