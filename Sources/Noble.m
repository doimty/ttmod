#import "TTMod.h"

static const long long kNobleLevel = 9;
static char kNobleKey;

static id makeNobleInfo(void)
{
    static BOOL broken = NO;
    if (broken) return nil;
    @try {
        id o = TTNew("TTNobilityInfo");
        TT_SET(o, "setLevel:", long long, kNobleLevel);
        TT_SET(o, "setFLevel:", float, (float)kNobleLevel); // float/double 见下方变体
        TT_SET(o, "setVisible:", BOOL, YES);
        TT_SET(o, "setValue:", unsigned long long, 999999ULL);
        TT_SET(o, "setKeepValue:", unsigned long long, 999999ULL);
        return o;
    } @catch (NSException *e) {
        broken = YES;
        TTLog(@"[noble] NobleInfo build exception: %@", e.reason);
        return nil;
    }
}

#pragma mark - level / fLevel: 按真实返回类型挑变体

#define TT_AT_LEAST(name, T)                                                  \
    static T (*orig_##name)(id, SEL);                                         \
    static T h_##name(id self, SEL _cmd) {                                    \
        T v = orig_##name(self, _cmd);                                        \
        return v < (T)kNobleLevel ? (T)kNobleLevel : v;                       \
    }

TT_AT_LEAST(level32, unsigned int)
TT_AT_LEAST(level64, unsigned long long)
TT_AT_LEAST(flevel_f, float)
TT_AT_LEAST(flevel_d, double)

static id (*orig_noble_ugc)(id, SEL);
static id h_noble_ugc(id self, SEL _cmd)
{
    id v = orig_noble_ugc(self, _cmd);
    if (v || !TTIsMe(self)) return v;
    return TTFakeFor(self, &kNobleKey, ^{ return makeNobleInfo(); });
}

#pragma mark - 特权布尔

static BOOL h_true(id self, SEL _cmd) { return YES; }

static const char *kPrivileges[] = {
    "isTrumpet", "isChatingMessageColor", "isExclusiveNameplate",
    "isExclusiveMagicexpression", "isMicAperture", "isHightMicAperture",
    "isMicNicknameColor", "isEnterPgcInvisible", "isVisible",
    "isFriendRedName", "isExclusivePresent", "isOnlineInVisible",
    "isNobilityFriendRedV2", "isGodKingMicNicknameColor",
};

static TTHook g_priv[TT_COUNT(kPrivileges)];

static TTHook g_hooks[] = {
    TT_HOOK("TTNobilityInfo", "level", "IiCcSs", h_level32, &orig_level32),
    TT_HOOK("TTNobilityInfo", "level", "QqLl", h_level64, &orig_level64),
    TT_HOOK("TTNobilityInfo", "fLevel", "f", h_flevel_f, &orig_flevel_f),
    TT_HOOK("TTNobilityInfo", "fLevel", "d", h_flevel_d, &orig_flevel_d),
    TT_HOOK("TTUGCUserInfo", "nobilityInfo", "@", h_noble_ugc, &orig_noble_ugc),
};

void TTNobleRegister(void)
{
    for (size_t i = 0; i < TT_COUNT(kPrivileges); i++) {
        g_priv[i] = (TTHook)TT_HOOK("TTNobilityPrivilege", kPrivileges[i], "Bc", h_true, NULL);
    }
    TTRegisterHooks(g_hooks, TT_COUNT(g_hooks));
    TTRegisterHooks(g_priv, TT_COUNT(g_priv));
}
