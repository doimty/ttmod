// TTMod — TT语音 去广告 + 会员图标
// Target: com.yiyou.tt (TT语音 6.90.0), iOS 15+
//
// 设计要点:
//   1) 不伪装 isSuperPlayer/isSvip/superPlayerLevel —— 伪装会让 UI 走"会员分支"，
//      去取服务器下发的彩色图标，伪造对象没有图标数据，结果整块空白。
//   2) 保留 App 原本的灰色占位图，再把它替换成彩色图标 ic_profile_superplayer_lv1。
//   3) 开通横幅由 isShowSuperPlayerAccount: 控制，直接返回 NO。
//   4) 广告按应用层 -> 美数 -> ABU -> 各 SDK 层层阻断，另加 present/窗口级兜底。

#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dispatch/dispatch.h>
#include <string.h>
#include <math.h>

#pragma mark - log

static NSString *g_logPath;

static void TTLog(NSString *fmt, ...)
{
    va_list ap;
    va_start(ap, fmt);
    NSString *line = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    [df setDateFormat:@"HH:mm:ss.SSS"];
    line = [NSString stringWithFormat:@"%@ %@", [df stringFromDate:[NSDate date]], line];
    if (!g_logPath) {
        g_logPath = [NSTemporaryDirectory() stringByAppendingPathComponent:@"ttmod.log"];
    }
    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:g_logPath];
    if (!fh) {
        [[NSFileManager defaultManager] createFileAtPath:g_logPath contents:nil attributes:nil];
        fh = [NSFileHandle fileHandleForWritingAtPath:g_logPath];
    }
    if (fh) {
        [fh seekToEndOfFile];
        [fh writeData:[[line stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding]];
        [fh closeFile];
    }
    NSLog(@"[TTMod] %@", line);
}

static const unsigned int kFakeVipLevel = 9;

#pragma mark - ad hooks

static void h_splash_show(id self, SEL _cmd, id posId, id show, id close) { }
static void h_inter_show(id self, SEL _cmd, id cfg, id show, id close) { }
static void h_advisitor(id self, SEL _cmd, id data) { }
static void h_void(id self, SEL _cmd) { }
static BOOL h_no1(id self, SEL _cmd, id a) { return NO; }
static BOOL h_yes(id self, SEL _cmd) { return YES; }

static void (*orig_present)(id, SEL, id, BOOL, id);
static void h_present(id self, SEL _cmd, id vc, BOOL animated, id completion)
{
    const char *cn = object_getClassName(vc);
    static int n = 0;
    if (cn && n < 120) { n++; TTLog(@"[present] %s", cn); }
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
    if ([self isKindOfClass:[UIWindow class]]) {
        const char *cn = object_getClassName(view);
        CGRect f = [view frame];
        CGSize s = [UIScreen mainScreen].bounds.size;
        BOOL full = (f.size.width >= s.width * 0.9 && f.size.height >= s.height * 0.9);
        static int n = 0;
        if (full && cn && n < 120) { n++; TTLog(@"[winsub] %s", cn); }
        if (full && cn && (strstr(cn, "Splash") || strstr(cn, "AdView") ||
                           strstr(cn, "BannerAd") || strstr(cn, "AdContainer") ||
                           strstr(cn, "Interstitial"))) {
            TTLog(@"[ad] blocked window addSubview: %s", cn);
            return;
        }
    }
    orig_addSubview(self, _cmd, view);
}

static void (*orig_makeKey)(id, SEL);
static void h_makeKey(id self, SEL _cmd)
{
    const char *cn = object_getClassName(self);
    id rvc = ((id (*)(id, SEL))objc_msgSend)(self, sel_registerName("rootViewController"));
    const char *rn = rvc ? object_getClassName(rvc) : "";
    TTLog(@"[win] makeKeyAndVisible %s root=%s", cn, rn ? rn : "(null)");
    if ((cn && (strstr(cn, "Splash") || strstr(cn, "AdWindow"))) ||
        (rn && (strstr(rn, "Splash") || strstr(rn, "AdViewController")))) {
        TTLog(@"[ad] blocked ad window: %s", cn);
        return;
    }
    orig_makeKey(self, _cmd);
}

#pragma mark - vip hooks

// 只隐藏"开通TT超级玩家"充值横幅，不改会员状态
static BOOL h_show_account(id self, SEL _cmd, id account)
{
    TTLog(@"[vip] isShowSuperPlayerAccount: -> NO");
    return NO;
}

static unsigned int (*orig_ugc_vip)(id, SEL);
static unsigned int h_ugc_vip(id self, SEL _cmd)
{
    unsigned int v = orig_ugc_vip ? orig_ugc_vip(self, _cmd) : 0;
    return v ? v : kFakeVipLevel;
}

#pragma mark - profile icon

static UIImage *SPIcon(void)
{
    static UIImage *img = nil;
    if (img) return img;
    img = [UIImage imageNamed:@"ic_profile_superplayer_lv1"];
    if (!img) img = [UIImage imageNamed:@"ic_profile_superplayer_lv"];
    if (!img) img = [UIImage imageNamed:@"uni_superplayer_yearmember_lv1"];
    return img;
}

static int g_icon_hits = 0;

static void sweepIcon(UIView *v, int depth)
{
    if (!v || depth > 12) return;
    const char *cn = object_getClassName(v);
    if (cn && strcmp(cn, "YYAnimatedImageView") == 0) {
        CGRect f = v.frame;
        if (fabs(f.size.width - 28) <= 3 && fabs(f.size.height - 28) <= 3) {
            UIImage *want = SPIcon();
            id cur = [v valueForKey:@"image"];
            if (want && cur != want) {
                [(UIImageView *)v setImage:want];
                g_icon_hits++;
                if (g_icon_hits <= 10) TTLog(@"[vip] profile icon -> colored (%d)", g_icon_hits);
            }
        }
    }
    for (UIView *sv in v.subviews) sweepIcon(sv, depth + 1);
}

static void sweepTick(void)
{
    UIWindow *w = [UIApplication sharedApplication].keyWindow;
    if (w) sweepIcon(w, 0);
}

#pragma mark - installer

typedef struct {
    const char *cls;
    const char *sel;
    IMP imp;
    IMP *orig;
    int done;
} HookSpec;

static HookSpec g_specs[] = {
    {"_TtC13TTADComponent17TTADSplashManager", "showSplashAdMsgWithCliPosId:showBlock:closeBlock:", (IMP)h_splash_show, NULL, 0},
    {"_TtC13TTADComponent23TTInterstitialAdManager", "showInterstitialAdMsgWithCfg:showBlock:closeBlock:", (IMP)h_inter_show, NULL, 0},
    {"TTModernAdDataVisitorManager", "dispatchToVistiorsWithAdData:", (IMP)h_advisitor, NULL, 0},
    {"ABUSplashAd", "showInWindow:", (IMP)h_no1, NULL, 0},
    {"ABUSplashAd", "showInWindowWithBlock:", (IMP)h_no1, NULL, 0},
    {"ABUInterstitialAd", "showAdFromRootViewController:", (IMP)h_no1, NULL, 0},
    {"ABURewardedVideoAd", "showAdFromRootViewController:", (IMP)h_no1, NULL, 0},
    {"MSBaseSplashAd", "showPlatformAd", (IMP)h_void, NULL, 0},
    {"MSBaseSplashAd", "showPlatformAdWithBottomView:", (IMP)h_no1, NULL, 0},
    {"CSJSplashAd", "showSplashViewInRootViewController:", (IMP)h_no1, NULL, 0},
    {"GMSplashAd", "showSplashViewInRootViewController:", (IMP)h_no1, NULL, 0},
    {"DM_SplashAd", "showSplashViewInRootViewController:", (IMP)h_no1, NULL, 0},
    {"AdScopeADNSplashAd", "showSplashViewInRootViewController:", (IMP)h_no1, NULL, 0},
    {"XAdBaseSplashAd", "showAdInWindow:", (IMP)h_no1, NULL, 0},
    {"BeiZiSplash", "BeiZi_showSplashAdWithWindow:", (IMP)h_no1, NULL, 0},
    {"MSSplashAd", "showSplashAdInWindow:", (IMP)h_no1, NULL, 0},
    {"BaiduMobAdSplash", "showInContainerView:", (IMP)h_no1, NULL, 0},
    {"UIWindow", "makeKeyAndVisible", (IMP)h_makeKey, (IMP *)&orig_makeKey, 0},
    {"UIViewController", "presentViewController:animated:completion:", (IMP)h_present, (IMP *)&orig_present, 0},
    {"UIView", "addSubview:", (IMP)h_addSubview, (IMP *)&orig_addSubview, 0},
    {"TTUGCUserInfo", "vipLevel", (IMP)h_ugc_vip, (IMP *)&orig_ugc_vip, 0},
    {"TTSuperPlayerManager", "isShowSuperPlayerAccount:", (IMP)h_show_account, NULL, 0},
};

#define NSPECS ((int)(sizeof(g_specs) / sizeof(g_specs[0])))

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
        Class c = objc_getClass(sp->cls);
        if (!c) continue;
        Method m = class_getInstanceMethod(c, sel_registerName(sp->sel));
        if (!m) continue;
        IMP old = method_setImplementation(m, sp->imp);
        if (sp->orig) *sp->orig = old;
        sp->done = 1;
        TTLog(@"[hook] %s -%s", sp->cls, sp->sel);
    }
}

static void tick(void)
{
    install_pass();
    if (remaining() == 0) {
        TTLog(@"[hook] all %d installed", NSPECS);
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(300 * NSEC_PER_MSEC)),
                   dispatch_get_main_queue(), ^{ tick(); });
}

__attribute__((constructor)) static void ttmod_init(void)
{
    TTLog(@"=== loaded ===");
    install_pass();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(300 * NSEC_PER_MSEC)),
                   dispatch_get_main_queue(), ^{ tick(); });
    // 头像区 SP 图标补色: 前 60 秒每 1.5 秒扫一次
    for (int i = 0; i < 40; i++) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(i * 1.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ sweepTick(); });
    }
}
