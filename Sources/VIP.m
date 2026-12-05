#import "TTMod.h"

static const long long kFakeVipLevel = 9;
static const long long kFakeSpLevel = 8;

#pragma mark - 「我」是谁
//
// 从 TTSuperPlayerManager.mePlayer 记下自己的 account / uid,
// 之后 TTUGCUserInfo 等模型只有和自己对得上才改写。
// 还拿不到身份(或模型上没有这些字段)时退回旧行为: 对所有人生效。

static NSString *g_myAccount;
static NSString *g_myUid;

static NSString *idString(id obj, const char *sel)
{
    if (!TTResponds(obj, sel)) return nil;
    char rc[8];
    Method m = class_getInstanceMethod(object_getClass(obj), sel_registerName(sel));
    if (!m) return nil;
    method_getReturnType(m, rc, sizeof rc);
    if (rc[0] == '@') {
        id v = ((id (*)(id, SEL))objc_msgSend)(obj, sel_registerName(sel));
        NSString *s = [v description];
        return s.length ? s : nil;
    }
    if (strchr("iIlLqQ", rc[0])) {
        long long v = ((long long (*)(id, SEL))objc_msgSend)(obj, sel_registerName(sel));
        return v ? [NSString stringWithFormat:@"%lld", v] : nil;
    }
    return nil;
}

static void rememberMe(id player)
{
    if (g_myAccount || g_myUid) return;
    g_myAccount = idString(player, "account");
    g_myUid = idString(player, "uid");
    if (g_myAccount || g_myUid) TTLog(@"[vip] self identity known (account=%d uid=%d)", g_myAccount != nil, g_myUid != nil);
}

BOOL TTIsMe(id model)
{
    if (!model) return NO;
    if (!g_myAccount && !g_myUid) return YES;
    NSString *a = g_myAccount ? idString(model, "account") : nil;
    if (a) return [a isEqualToString:g_myAccount];
    NSString *u = g_myUid ? idString(model, "uid") : nil;
    if (u) return [u isEqualToString:g_myUid];
    return YES;
}

#pragma mark - 伪造模型 (每个 owner 一份)

static char kSPLevelKey, kSPInfoKey;

static id makeSPLevel(void)
{
    static BOOL broken = NO;
    if (broken) return nil;
    @try {
        id o = TTNew("TTSuperPlayerLevel");
        TT_SET(o, "setSpLevel:", long long, kFakeSpLevel);
        TT_SET(o, "setIsSvip:", BOOL, YES);
        TT_SET(o, "setSuperPlayerType:", long long, 2);
        TT_SET(o, "setIsYearMember:", BOOL, YES);
        TT_SET(o, "setSpValue:", long long, 88888);
        return o;
    } @catch (NSException *e) {
        broken = YES;
        TTLog(@"[vip] SPLevel build exception: %@", e.reason);
        return nil;
    }
}

static id makeSPInfo(void)
{
    static BOOL broken = NO;
    if (broken) return nil;
    @try {
        id o = TTNew("TTSuperPlayerInformation");
        TT_SET(o, "setLevel:", unsigned long long, kFakeSpLevel);
        TT_SET(o, "setIsSvip:", BOOL, YES);
        TT_SET(o, "setSuperPlayerType:", unsigned long long, 2);
        TT_SET(o, "setPrivileges:", id, [NSArray array]);
        long long now = (long long)[[NSDate date] timeIntervalSince1970];
        TT_SET(o, "setBeginTimestamp:", long long, now - 86400);
        TT_SET(o, "setEndTimestamp:", long long, now + 365LL * 86400);
        return o;
    } @catch (NSException *e) {
        broken = YES;
        TTLog(@"[vip] SPInformation build exception: %@", e.reason);
        return nil;
    }
}

#pragma mark - getters
// 整数 getter 同时登记 32 位和 64 位两个变体, 按真实类型编码挑一个装

#define TT_INT_DEFAULT(name, T, fake, cond)                                   \
    static T (*orig_##name)(id, SEL);                                         \
    static T h_##name(id self, SEL _cmd) {                                    \
        T v = orig_##name(self, _cmd);                                        \
        return (v == 0 && (cond)) ? (T)(fake) : v;                            \
    }

TT_INT_DEFAULT(ugc_vip32, unsigned int, kFakeVipLevel, TTIsMe(self))
TT_INT_DEFAULT(ugc_vip64, unsigned long long, kFakeVipLevel, TTIsMe(self))
TT_INT_DEFAULT(grow_vip32, unsigned int, kFakeVipLevel, YES)
TT_INT_DEFAULT(grow_vip64, unsigned long long, kFakeVipLevel, YES)
TT_INT_DEFAULT(sp_level32, unsigned int, kFakeSpLevel, YES)
TT_INT_DEFAULT(sp_level64, unsigned long long, kFakeSpLevel, YES)
TT_INT_DEFAULT(sp_status32, unsigned int, 1, YES)
TT_INT_DEFAULT(sp_status64, unsigned long long, 1, YES)

static id (*orig_ugc_sp)(id, SEL);
static id h_ugc_sp(id self, SEL _cmd)
{
    id v = orig_ugc_sp(self, _cmd);
    if (v || !TTIsMe(self)) return v;
    return TTFakeFor(self, &kSPLevelKey, ^{ return makeSPLevel(); });
}

static id (*orig_get_sp_level)(id, SEL);
static id h_get_sp_level(id self, SEL _cmd)
{
    id v = orig_get_sp_level(self, _cmd);
    return v ?: TTFakeFor(self, &kSPLevelKey, ^{ return makeSPLevel(); });
}

static id (*orig_get_info)(id, SEL);
static id h_get_info(id self, SEL _cmd)
{
    id v = orig_get_info(self, _cmd);
    return v ?: TTFakeFor(self, &kSPInfoKey, ^{ return makeSPInfo(); });
}

static BOOL h_yes(id self, SEL _cmd) { return YES; }
static BOOL h_no_account(id self, SEL _cmd, id account) { return NO; }

// 只改「我」自己的 TTSuperPlayer, 让 App 自己按会员态渲染
static id (*orig_mePlayer)(id, SEL);
static id h_mePlayer(id self, SEL _cmd)
{
    id p = orig_mePlayer(self, _cmd);
    if (!p) return nil;
    @try {
        rememberMe(p);
        if (TT_GET(p, "status", unsigned long long, 1) == 0) TT_SET(p, "setStatus:", unsigned long long, 3ULL);
        if (TTResponds(p, "information")) {
            id info = ((id (*)(id, SEL))objc_msgSend)(p, sel_registerName("information"));
            if (!info || info == (id)[NSNull null]) {
                id fake = makeSPInfo();
                if (fake) TT_SET(p, "setInformation:", id, fake);
            }
        }
    } @catch (NSException *e) {
        TTLog(@"[vip] mePlayer spoof exception: %@", e.reason);
    }
    return p;
}

static TTHook g_hooks[] = {
    TT_HOOK("TTSuperPlayerManager", "mePlayer", "@", h_mePlayer, &orig_mePlayer),
    TT_HOOK("TTUGCUserInfo", "vipLevel", "IiCcSs", h_ugc_vip32, &orig_ugc_vip32),
    TT_HOOK("TTUGCUserInfo", "vipLevel", "QqLl", h_ugc_vip64, &orig_ugc_vip64),
    TT_HOOK("TTMyGrowInfo", "vipLevel", "IiCcSs", h_grow_vip32, &orig_grow_vip32),
    TT_HOOK("TTMyGrowInfo", "vipLevel", "QqLl", h_grow_vip64, &orig_grow_vip64),
    TT_HOOK("TTUGCUserInfo", "superPlayerLevel", "@", h_ugc_sp, &orig_ugc_sp),
    TT_HOOK("TTSuperPlayerManager", "isMySuperPlayerActive", "Bc", h_yes, NULL),
    TT_HOOK("TTSuperPlayerManager", "isShowSuperPlayerAccount:", "Bc", h_no_account, NULL),
    TT_HOOK("TTSuperPlayer", "isSuperPlayerActive", "Bc", h_yes, NULL),
    TT_HOOK("TTSuperPlayer", "isYearMembership", "Bc", h_yes, NULL),
    TT_HOOK("TTSuperPlayer", "isSvip", "Bc", h_yes, NULL),
    TT_HOOK("TTSuperPlayer", "getLevel", "IiCcSs", h_sp_level32, &orig_sp_level32),
    TT_HOOK("TTSuperPlayer", "getLevel", "QqLl", h_sp_level64, &orig_sp_level64),
    TT_HOOK("TTSuperPlayer", "getVipStatus", "IiCcSs", h_sp_status32, &orig_sp_status32),
    TT_HOOK("TTSuperPlayer", "getVipStatus", "QqLl", h_sp_status64, &orig_sp_status64),
    TT_HOOK("TTSuperPlayer", "getInformation", "@", h_get_info, &orig_get_info),
    TT_HOOK("TTSuperPlayer", "getSuperPlayerLevel", "@", h_get_sp_level, &orig_get_sp_level),
    TT_HOOK("TTSuperPlayerLevel", "isSuperPlayer", "Bc", h_yes, NULL),
    TT_HOOK("TTSuperPlayerLevel", "isSvip", "Bc", h_yes, NULL),
    TT_HOOK("TTSuperPlayerInformation", "isSvip", "Bc", h_yes, NULL),
};

void TTVipRegister(void) { TTRegisterHooks(g_hooks, TT_COUNT(g_hooks)); }
