#import "TTMod.h"

#pragma mark - 广告类名判定
//
// 以前: 类名里含 "Splash"/"AdView"/"Interstitial" 一律拦, 容易误伤正常页面。
// 现在: 精确名单 + (广告 SDK 前缀 且 含广告关键词) 才拦;
//       只命中关键词、不在名单的类只记日志不拦, 方便以后补进名单。

static const char *kAdExact[] = {
    "OctSplashImageViewController",
    "TTADSDK.TTAdWindow",
};

static const char *kAdPrefixes[] = {
    "TTAD", "TTADSDK.", "_TtC13TTADComponent", "TTADComponent.",
    "ABU", "CSJ", "BU", "GDT", "KS", "MS", "GM", "DM_", "AdScope", "XAd",
    "BeiZi", "BaiduMob", "Oct",
};

static const char *kAdTokens[] = {
    "Splash", "Interstitial", "RewardVideo", "RewardedVideo",
    "AdView", "AdWindow", "AdContainer", "BannerAd",
};

static BOOL inList(const char *cn, const char **list, size_t n, BOOL prefix)
{
    for (size_t i = 0; i < n; i++) {
        if (prefix ? strncmp(cn, list[i], strlen(list[i])) == 0 : strcmp(cn, list[i]) == 0) return YES;
    }
    return NO;
}

static BOOL hasToken(const char *cn)
{
    for (size_t i = 0; i < TT_COUNT(kAdTokens); i++)
        if (strstr(cn, kAdTokens[i])) return YES;
    return NO;
}

static BOOL isAdClassName(const char *cn)
{
    if (!cn) return NO;
    if (inList(cn, kAdExact, TT_COUNT(kAdExact), NO)) return YES;
    if (!hasToken(cn)) return NO;
    if (inList(cn, kAdPrefixes, TT_COUNT(kAdPrefixes), YES)) return YES;
    static NSMutableSet *seen;
    if (!seen) seen = [NSMutableSet set];
    NSString *k = @(cn);
    if (![seen containsObject:k]) {
        [seen addObject:k];
        TTLog(@"[ad] looks like ad but not blocked (add to kAdExact if it is): %s", cn);
    }
    return NO;
}

static void logBlocked(const char *what, const char *cn)
{
    static int n = 0;
    if (n++ < 50) TTLog(@"[ad] blocked %s: %s", what, cn);
}

#pragma mark - 应用层 / SDK 展示入口
// 拦截后调用 closeBlock, 让等待广告结束的流程正常往下走 (以前直接吞掉, 只能等超时)

static void h_splash_show(id self, SEL _cmd, id posId, id show, id close)
{
    logBlocked("splash", object_getClassName(self));
    TTCallBlockSafely(close, "splash.close");
}

static void h_inter_show(id self, SEL _cmd, id cfg, id show, id close)
{
    logBlocked("interstitial", object_getClassName(self));
    TTCallBlockSafely(close, "interstitial.close");
}

static void h_advisitor(id self, SEL _cmd, id data) { }
static void h_void(id self, SEL _cmd) { }
static void h_void1(id self, SEL _cmd, id a) { }
static BOOL h_no1(id self, SEL _cmd, id a) { return NO; }

#pragma mark - 通用兜底

static void (*orig_present)(id, SEL, id, BOOL, id);
static void h_present(id self, SEL _cmd, id vc, BOOL animated, id completion)
{
    const char *cn = vc ? object_getClassName(vc) : NULL;
    if (isAdClassName(cn)) {
        logBlocked("present", cn);
        if (completion) {
            void (^done)(void) = completion;
            dispatch_async(dispatch_get_main_queue(), ^{ done(); });
        }
        return;
    }
    orig_present(self, _cmd, vc, animated, completion);
}

static void (*orig_addSubview)(id, SEL, id);
static void h_addSubview(id self, SEL _cmd, id view)
{
    if (view) {
        const char *cn = object_getClassName(view);
        if (isAdClassName(cn)) {
            CGRect f = [(UIView *)view frame];
            CGSize s = [UIScreen mainScreen].bounds.size;
            if (f.size.width >= s.width * 0.9 && f.size.height >= s.height * 0.9) {
                logBlocked("window addSubview", cn);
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
    UIViewController *root = [(UIWindow *)self rootViewController];
    const char *rn = root ? object_getClassName(root) : NULL;
    if (isAdClassName(cn) || isAdClassName(rn)) {
        logBlocked("window", cn);
        return;
    }
    orig_makeKey(self, _cmd);
}

static TTHook g_hooks[] = {
    TT_HOOK("_TtC13TTADComponent17TTADSplashManager|TTADComponent.TTADSplashManager",
            "showSplashAdMsgWithCliPosId:showBlock:closeBlock:", "v", h_splash_show, NULL),
    TT_HOOK("_TtC13TTADComponent23TTInterstitialAdManager|TTADComponent.TTInterstitialAdManager",
            "showInterstitialAdMsgWithCfg:showBlock:closeBlock:", "v", h_inter_show, NULL),
    TT_HOOK("TTModernAdDataVisitorManager", "dispatchToVistiorsWithAdData:", "v", h_advisitor, NULL),
    TT_HOOK("ABUSplashAd", "showInWindow:", "Bv", h_no1, NULL),
    TT_HOOK("ABUSplashAd", "showInWindowWithBlock:", "Bv", h_no1, NULL),
    TT_HOOK("ABUInterstitialAd", "showAdFromRootViewController:", "Bv", h_no1, NULL),
    TT_HOOK("ABURewardedVideoAd", "showAdFromRootViewController:", "Bv", h_no1, NULL),
    TT_HOOK("MSBaseSplashAd", "showPlatformAd", "v", h_void, NULL),
    TT_HOOK("MSBaseSplashAd", "showPlatformAdWithBottomView:", "v", h_void1, NULL),
    TT_HOOK("CSJSplashAd", "showSplashViewInRootViewController:", "Bv", h_no1, NULL),
    TT_HOOK("GMSplashAd", "showSplashViewInRootViewController:", "Bv", h_no1, NULL),
    TT_HOOK("DM_SplashAd", "showSplashViewInRootViewController:", "Bv", h_no1, NULL),
    TT_HOOK("AdScopeADNSplashAd", "showSplashViewInRootViewController:", "Bv", h_no1, NULL),
    TT_HOOK("XAdBaseSplashAd", "showAdInWindow:", "Bv", h_no1, NULL),
    TT_HOOK("BeiZiSplash", "BeiZi_showSplashAdWithWindow:", "Bv", h_no1, NULL),
    TT_HOOK("MSSplashAd", "showSplashAdInWindow:", "Bv", h_no1, NULL),
    TT_HOOK("BaiduMobAdSplash", "showInContainerView:", "Bv", h_no1, NULL),
    TT_HOOK("UIWindow", "makeKeyAndVisible", "v", h_makeKey, &orig_makeKey),
    TT_HOOK("UIViewController", "presentViewController:animated:completion:", "v", h_present, &orig_present),
    TT_HOOK("UIWindow", "addSubview:", "v", h_addSubview, &orig_addSubview),
};

void TTAdsRegister(void) { TTRegisterHooks(g_hooks, TT_COUNT(g_hooks)); }
