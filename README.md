# TTMod

TT语音（`com.yiyou.tt`）6.90.0 的去广告 + 会员伪装 tweak。

## 行为

广告（9 个入口）：

- `_TtC13TTADComponent17TTADSplashManager -showSplashAdMsgWithCliPosId:showBlock:closeBlock:`
- `_TtC13TTADComponent23TTInterstitialAdManager -showInterstitialAdMsgWithCfg:showBlock:closeBlock:`
- `TTModernAdDataVisitorManager -dispatchToVistiorsWithAdData:`
- `ABUSplashAd -showInWindow:` / `-showInWindowWithBlock:`
- `ABUInterstitialAd -showAdFromRootViewController:`
- `ABURewardedVideoAd -showAdFromRootViewController:`
- `MSBaseSplashAd -showPlatformAd` / `-showPlatformAdWithBottomView:`

会员（7 个 getter）：

- `TTUGCUserInfo -vipLevel`（仅当原值为 0 时返回 9）
- `TTMyGrowInfo -vipLevel`（同上）
- `TTSuperPlayerManager -isMySuperPlayerActive`
- `TTSuperPlayer -isSuperPlayerActive` / `-isYearMembership`
- `TTSuperPlayerLevel -isSvip`
- `TTSuperPlayerInformation -isSvip`

会员是服务端下发的，本地改写只影响 UI 标识与本地判定，真实权益仍以服务端为准。

## 构建

GitHub Actions 自动构建，产物：`dist/TTMod.dylib`（TrollFools 注入用）与 `packages/com.doimty.ttmod_*.deb`（libhooker 注入用）。

本地构建：

```sh
make package FINALPACKAGE=1 ARCHS=arm64
```

## 安装

- **TrollFools**：把 `TTMod.dylib` 注入 `com.yiyou.tt`。
- **deb**：`dpkg -i com.doimty.ttmod_*.deb` 后 `killall -9 TT`（roothide 走安装器映射，包内为标准 rootful 路径）。

## 时序

注入早于 App 的 ObjC 类注册：constructor 里先挂一遍，之后每 300ms 在主线程补挂缺的类，全部装上或连续 12 次无进展就停。
继承来的方法会先 `class_addMethod` 到子类再挂，不会改到父类。

## 日志

`tmp/ttmod.log`（App 沙盒）。未捕获的 ObjC 异常会把原因和调用栈写进去（`[crash]` 开头）。
