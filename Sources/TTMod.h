// TTMod — TT语音 去广告 + 会员伪装
// 公共声明: 日志 / hook 安装器 / 安全调用工具

#pragma once

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>

#pragma mark - log (Log.m)

// TTLog: 总会写入; TTLogV: 仅在调试构建或 tmp/ttmod.debug 存在时写入
void TTLogImpl(BOOL verbose, NSString *fmt, ...) NS_FORMAT_FUNCTION(2, 3);
#define TTLog(...)  TTLogImpl(NO, __VA_ARGS__)
#define TTLogV(...) TTLogImpl(YES, __VA_ARGS__)
void TTLogSetup(void);

#pragma mark - hook installer (Hook.m)

typedef struct TTHook {
    const char *cls;   // 类名; 多个候选用 '|' 分隔 (Swift mangled 名 | Module.Name)
    const char *sel;
    const char *ret;   // 接受的返回值类型编码, 如 "v" "B" "@" "d" "Ii" "Qq"; NULL 表示不校验
    IMP imp;
    IMP *orig;         // 可为 NULL
    BOOL done;         // 已安装 (或同一目标的另一个类型变体已安装)
    BOOL bad;          // 返回类型不匹配, 不再尝试
} TTHook;

#define TT_HOOK(c, s, r, i, o) { c, s, r, (IMP)(i), (IMP *)(o), NO, NO }
#define TT_COUNT(a) (sizeof(a) / sizeof((a)[0]))

void TTRegisterHooks(TTHook *hooks, size_t count);
void TTHookStart(void);

#pragma mark - helpers (Util.m)

BOOL TTResponds(id obj, const char *sel);
// 只调用 0 参数或只含整数/BOOL 参数的 block, 其余签名跳过 (不冒险传 nil 给 Swift 闭包)
// 限制: 最多 2 个参数, 一律传 (long)0。arm64 上整数/指针参数走 x1/x2, BOOL/char 只看低位, 不会出错;
//       不支持 struct (CGRect 等) 和浮点参数 —— 签名检查会跳过它们, 不要绕过这层检查直接调用。
void TTCallBlockSafely(id block, const char *tag);
// 每个 owner 各自一份伪造对象, 不再全局共享可变单例
id TTFakeFor(id owner, const void *key, id (^make)(void));
id TTNew(const char *cls);

#define TT_SET(o, s, T, v) do { if (TTResponds((o), (s))) ((void (*)(id, SEL, T))objc_msgSend)((o), sel_registerName(s), (T)(v)); } while (0)
#define TT_GET(o, s, T, dflt) (TTResponds((o), (s)) ? ((T (*)(id, SEL))objc_msgSend)((o), sel_registerName(s)) : (T)(dflt))

#pragma mark - modules

void TTAdsRegister(void);
void TTVipRegister(void);
void TTNobleRegister(void);
void TTProfileUIRegister(void);

// 会员/贵族只作用于自己 (VIP.m)
BOOL TTIsMe(id model);
