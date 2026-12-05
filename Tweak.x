// TTMod — TT语音 去广告 + 会员伪装
// Target: com.yiyou.tt (TT语音 6.90.0), iOS 15+
//
// 广告链路: 应用层 TTADComponent -> 美数(MS) -> ABU 聚合 -> CSJ/GDT/KS
// 会员模型: TTUGCUserInfo / TTMyGrowInfo / TTSuperPlayer(+Level/Information)

#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>

// vipLevel 只在服务端返回 0 时才改写，避免掩盖真实等级
static const unsigned int kFakeVipLevel = 9;

#pragma mark - Ads

%group Ads

// 开屏（应用层入口，Swift 类在运行时为这个名字）
%hook _TtC13TTADComponent17TTADSplashManager
- (void)showSplashAdMsgWithCliPosId:(id)posId showBlock:(id)show closeBlock:(id)close {}
%end

// 插屏
%hook _TtC13TTADComponent23TTInterstitialAdManager
- (void)showInterstitialAdMsgWithCfg:(id)cfg showBlock:(id)show closeBlock:(id)close {}
%end

// 现代广告数据分发：不把 adData 派发给 UI
%hook TTModernAdDataVisitorManager
- (void)dispatchToVistiorsWithAdData:(id)data {}
%end

// ABU 聚合层：三网通杀的 show 入口
%hook ABUSplashAd
- (BOOL)showInWindow:(id)window { return NO; }
- (BOOL)showInWindowWithBlock:(id)block { return NO; }
%end

%hook ABUInterstitialAd
- (BOOL)showAdFromRootViewController:(id)vc { return NO; }
%end

%hook ABURewardedVideoAd
- (BOOL)showAdFromRootViewController:(id)vc { return NO; }
%end

// 美数自有平台广告
%hook MSBaseSplashAd
- (void)showPlatformAd {}
- (void)showPlatformAdWithBottomView:(id)bottom {}
%end

%end

#pragma mark - VIP

%group VIP

%hook TTUGCUserInfo
- (unsigned int)vipLevel {
    unsigned int v = %orig;
    return v ? v : kFakeVipLevel;
}
%end

%hook TTMyGrowInfo
- (unsigned int)vipLevel {
    unsigned int v = %orig;
    return v ? v : kFakeVipLevel;
}
%end

%hook TTSuperPlayerManager
- (BOOL)isMySuperPlayerActive { return YES; }
%end

%hook TTSuperPlayer
- (BOOL)isSuperPlayerActive { return YES; }
- (BOOL)isYearMembership { return YES; }
%end

%hook TTSuperPlayerLevel
- (BOOL)isSvip { return YES; }
%end

%hook TTSuperPlayerInformation
- (BOOL)isSvip { return YES; }
%end

%end

#pragma mark - Init

// 注入发生在 App 类注册之前，延迟到主线程再 hook，并做一次补挂
%ctor {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        %init(Ads);
        %init(VIP);
        NSLog(@"[TTMod] hooks installed (ads=9, vip=7)");
    });
}
