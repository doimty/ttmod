# TTMod

TT语音（`com.yiyou.tt`）6.90.0 的去广告 + 会员伪装 tweak。

## 代码结构

| 文件 | 内容 |
| --- | --- |
| `Sources/TTMod.h` | 公共声明、`TT_HOOK` / `TT_SET` 宏 |
| `Sources/Hook.m` | hook 安装器 |
| `Sources/Ads.m` | 开屏 / 插屏 / 激励视频拦截 |
| `Sources/VIP.m` | 超级玩家 / vipLevel 伪装 |
| `Sources/Noble.m` | 贵族等级与特权 |
| `Sources/ProfileUI.m` | 个人页大会员图标、折叠「开通超级玩家」入口 |
| `Sources/Log.m` | 日志与崩溃记录 |
| `Sources/Util.m` | 安全调用 block、每个对象各自的伪造模型 |
| `Sources/Main.m` | 入口 |

每个模块用 `TT_HOOK(类, 方法, 接受的返回类型, 实现, &orig)` 登记一张表，入口统一交给安装器。

## 安装器行为

- `orig` 在替换实现之前写好，不存在 `orig` 为 NULL 的窗口期
- 继承来的方法用 `class_addMethod` 加到子类上，父类不受影响
- 校验返回值类型编码，不匹配就跳过；同一个方法可以登记多个类型变体（如 32/64 位、float/double），按实际类型挑一个装
- 类名支持多个候选：`_TtC13UserComponent13HoverPageView|UserComponent.HoverPageView`
- 启动时装一遍，之后每加载一个镜像（`_dyld_register_func_for_add_image`）和启动完成时各补挂一次
- 启动完成 5 秒后在日志里列出没装上的（`missing`）和类型不符的（`type-mismatch`）

## 行为

**广告**：应用层开屏/插屏管理器、TTModernAdDataVisitorManager、ABU / CSJ / GM / DM / AdScope / XAd / BeiZi / MS / Baidu 各 SDK 的展示入口。拦截后会调用 `closeBlock`（仅当它不带对象参数时），让等广告结束的流程照常往下走。

兜底拦截 `present` / 窗口 `addSubview:` / `makeKeyAndVisible`：只拦 `Ads.m` 里 `kAdExact` 精确名单，或者「广告 SDK 前缀 + 广告关键词」都满足的类。只命中关键词的类只记日志（`looks like ad but not blocked`），确认是广告后加进名单。

**会员**：`vipLevel`、`superPlayerLevel`、`TTSuperPlayer` 一组 getter、`mePlayer` 的 status / information。从 `mePlayer` 记下自己的 account / uid 后，`TTUGCUserInfo` 上的改写只对自己生效；拿不到身份时退回对所有人生效。

**贵族**：`TTNobilityInfo.level / fLevel` 至少为 9，自己的 `nobilityInfo` 为空时补一个，`TTNobilityPrivilege` 特权布尔全开。

伪造的模型对象挂在各自的 owner 上（关联对象），不再共享同一个可变单例。

会员是服务端下发的，本地改写只影响 UI 标识与本地判定，真实权益仍以服务端为准。

## 日志

`tmp/ttmod.log`（App 沙盒），超过 512KB 轮转为 `ttmod.log.1`。

- 正式包只记关键事件：被拦的广告、安装汇总、异常
- 调试包（不带 `FINALPACKAGE=1`）或 `tmp/` 下存在 `ttmod.debug` 文件时记详细日志
- 未捕获的 ObjC 异常会把原因和调用栈写进去（`[crash]` 开头）
- SIGSEGV / SIGBUS / SIGABRT / SIGFPE / SIGILL / SIGTRAP 由信号 handler 记录（`[crash] signal` 开头）：`si_addr`、pc / lr / sp（带镜像 + 偏移，无符号名，镜像表在加载时登记，handler 内不调 dladdr）、fp 回溯、崩溃前最近 50 行日志；之后交还给系统崩溃报告

## 构建

GitHub Actions 自动构建，产物：`TTMod.dylib`（TrollFools 注入用）与 `com.doimty.ttmod_*.deb`。推 `vX.Y.Z` tag 会自动建 Release 并附上这两个文件，版本号取自 tag；没有 tag 时取 `layout/DEBIAN/control`。

本地构建：

```sh
make package FINALPACKAGE=1
```

## 安装

- **TrollFools**：把 `TTMod.dylib` 注入 `com.yiyou.tt`。
- **deb**：`dpkg -i com.doimty.ttmod_*.deb` 后 `killall -9 TT`（roothide 走安装器映射，包内为标准 rootful 路径）。
