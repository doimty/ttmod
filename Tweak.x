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

#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dispatch/dispatch.h>
#include <string.h>
#include <math.h>

static NSString *g_logPath;

static void TTLog(NSString *fmt, ...)
{
    va_list ap;
    va_start(ap, fmt);
    NSString *line = [[NSString alloc] initWithFormat:fmt arguments:ap];
    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    [df setDateFormat:@"HH:mm:ss.SSS"];
    line = [NSString stringWithFormat:@"%@ %@", [df stringFromDate:[NSDate date]], line];
    va_end(ap);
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
static const long long kFakeSpLevel = 8;

#pragma mark - helpers

static id SPLevel(void)
{
    static id cached = nil;
    if (cached) return cached;
    Class C = objc_getClass("TTSuperPlayerLevel");
    if (!C) return nil;
    id o = ((id (*)(id, SEL))objc_msgSend)((id)C, sel_registerName("alloc"));
    o = ((id (*)(id, SEL))objc_msgSend)(o, sel_registerName("init"));
    ((void (*)(id, SEL, long long))objc_msgSend)(o, sel_registerName("setSpLevel:"), kFakeSpLevel);
    ((void (*)(id, SEL, BOOL))objc_msgSend)(o, sel_registerName("setIsSvip:"), YES);
    ((void (*)(id, SEL, int))objc_msgSend)(o, sel_registerName("setSuperPlayerType:"), 2);
    ((void (*)(id, SEL, BOOL))objc_msgSend)(o, sel_registerName("setIsYearMember:"), YES);
    ((void (*)(id, SEL, long long))objc_msgSend)(o, sel_registerName("setSpValue:"), 88888);
    cached = o;
    return o;
}

static id SPInformation(void)
{
    static id cached = nil;
    if (cached) return cached;
    Class C = objc_getClass("TTSuperPlayerInformation");
    if (!C) return nil;
    id o = ((id (*)(id, SEL))objc_msgSend)((id)C, sel_registerName("alloc"));
    o = ((id (*)(id, SEL))objc_msgSend)(o, sel_registerName("init"));
    ((void (*)(id, SEL, unsigned long long))objc_msgSend)(o, sel_registerName("setLevel:"), (unsigned long long)kFakeSpLevel);
    ((void (*)(id, SEL, BOOL))objc_msgSend)(o, sel_registerName("setIsSvip:"), YES);
    ((void (*)(id, SEL, unsigned long long))objc_msgSend)(o, sel_registerName("setSuperPlayerType:"), 2);
    id arr = ((id (*)(id, SEL))objc_msgSend)((id)objc_getClass("NSArray"), sel_registerName("array"));
    ((void (*)(id, SEL, id))objc_msgSend)(o, sel_registerName("setPrivileges:"), arr);
    long long now = (long long)[[NSDate date] timeIntervalSince1970];
    ((void (*)(id, SEL, long long))objc_msgSend)(o, sel_registerName("setBeginTimestamp:"), now - 86400);
    ((void (*)(id, SEL, long long))objc_msgSend)(o, sel_registerName("setEndTimestamp:"), now + 365 * 86400);
    cached = o;
    return o;
}

#pragma mark - ad hooks

static void h_splash_show(id self, SEL _cmd, id posId, id show, id close) { }
static void h_inter_show(id self, SEL _cmd, id cfg, id show, id close) { }
static void h_advisitor(id self, SEL _cmd, id data) { }

static BOOL h_yes(id self, SEL _cmd) { return YES; }
static void h_void(id self, SEL _cmd) { }
static void h_void1(id self, SEL _cmd, id a) { }
static BOOL h_no1(id self, SEL _cmd, id a) { return NO; }

// 通用兜底: 拦截广告类 view controller 的 present
static void (*orig_present)(id, SEL, id, BOOL, id);
static void h_present(id self, SEL _cmd, id vc, BOOL animated, id completion)
{
    const char *cn = object_getClassName(vc);
    static int s_present_logged = 0;
    if (cn && s_present_logged < 120) { s_present_logged++; TTLog(@"[present] %s", cn); }
    if (cn && (strstr(cn, "Splash") || strstr(cn, "Interstitial") ||
               strstr(cn, "RewardVideo") || strstr(cn, "AdViewController"))) {
        TTLog(@"[ad] blocked present: %s", cn);
        return;
    }
    orig_present(self, _cmd, vc, animated, completion);
}

// 通用兜底: 拦截全屏广告 view 插入
static void (*orig_addSubview)(id, SEL, id);
static void h_addSubview(id self, SEL _cmd, id view)
{
    if ([self isKindOfClass:[UIWindow class]]) {
        const char *cn = object_getClassName(view);
        CGRect f = [view frame];
        CGSize s = [UIScreen mainScreen].bounds.size;
        BOOL full = (f.size.width >= s.width * 0.9 && f.size.height >= s.height * 0.9);
        static int s_sub_logged = 0;
        if (full && cn && s_sub_logged < 120) { s_sub_logged++; TTLog(@"[winsub] %s", cn); }
        if (full && cn && (strstr(cn, "Splash") || strstr(cn, "AdView") || strstr(cn, "BannerAd") ||
                           strstr(cn, "AdContainer") || strstr(cn, "Interstitial"))) {
            TTLog(@"[ad] blocked window addSubview: %s", cn);
            return;
        }
    }
    orig_addSubview(self, _cmd, view);
}

#pragma mark - vip hooks

static unsigned int (*orig_ugc_vip)(id, SEL);
static unsigned int h_ugc_vip(id self, SEL _cmd)
{
    unsigned int v = orig_ugc_vip ? orig_ugc_vip(self, _cmd) : 0;
    if (!v) TTLog(@"[vip] %s.vipLevel -> %u", object_getClassName(self), kFakeVipLevel);
    return v ? v : kFakeVipLevel;
}

static unsigned int (*orig_grow_vip)(id, SEL);
static unsigned int h_grow_vip(id self, SEL _cmd)
{
    unsigned int v = orig_grow_vip ? orig_grow_vip(self, _cmd) : 0;
    if (!v) TTLog(@"[vip] %s.vipLevel -> %u", object_getClassName(self), kFakeVipLevel);
    return v ? v : kFakeVipLevel;
}

// 大会员图标: 非会员时 _superPlayerLevel 为 nil
static id (*orig_ugc_sp)(id, SEL);
static id h_ugc_sp(id self, SEL _cmd)
{
    id v = orig_ugc_sp ? orig_ugc_sp(self, _cmd) : nil;
    if (!v) TTLog(@"[vip] TTUGCUserInfo.superPlayerLevel nil -> fake");
    return v ? v : SPLevel();
}

static unsigned long long (*orig_get_level)(id, SEL);
static unsigned long long h_get_level(id self, SEL _cmd)
{
    unsigned long long v = orig_get_level ? orig_get_level(self, _cmd) : 0;
    if (!v) TTLog(@"[vip] TTSuperPlayer.getLevel 0 -> %lld", kFakeSpLevel);
    return v ? v : (unsigned long long)kFakeSpLevel;
}

static id (*orig_get_sp_level)(id, SEL);
static id h_get_sp_level(id self, SEL _cmd)
{
    id v = orig_get_sp_level ? orig_get_sp_level(self, _cmd) : nil;
    if (!v) TTLog(@"[vip] TTSuperPlayer.getSuperPlayerLevel nil -> fake");
    return v ? v : SPLevel();
}

static unsigned long long (*orig_vip_status)(id, SEL);
static unsigned long long h_vip_status(id self, SEL _cmd)
{
    unsigned long long v = orig_vip_status ? orig_vip_status(self, _cmd) : 0;
    if (!v) TTLog(@"[vip] TTSuperPlayer.getVipStatus 0 -> 1");
    return v ? v : 1;
}

static id (*orig_get_info)(id, SEL);
static id h_get_info(id self, SEL _cmd)
{
    id v = orig_get_info ? orig_get_info(self, _cmd) : nil;
    if (!v) TTLog(@"[vip] TTSuperPlayer.getInformation nil -> fake");
    return v ? v : SPInformation();
}

// 隐藏 "开通TT超级玩家" 充值横幅
static BOOL h_show_account(id self, SEL _cmd, id account)
{
    TTLog(@"[vip] isShowSuperPlayerAccount: called -> NO");
    return NO;
}

static void (*orig_makeKey)(id, SEL);
static void h_makeKey(id self, SEL _cmd)
{
    const char *cn = object_getClassName(self);
    id rvc = ((id (*)(id, SEL))objc_msgSend)(self, sel_registerName("rootViewController"));
    const char *rn = rvc ? object_getClassName(rvc) : "";
    TTLog(@"[win] makeKeyAndVisible %s root=%s", cn, rn ? rn : "(null)");
    if ((cn && (strstr(cn, "Splash") || strstr(cn, "AdWindow") || strstr(cn, "AdViewController"))) ||
        (rn && (strstr(rn, "Splash") || strstr(rn, "AdViewController") || strstr(rn, "Interstitial")))) {
        TTLog(@"[ad] blocked ad window: %s", cn);
        return;
    }
    orig_makeKey(self, _cmd);
}

#pragma mark - profile icon fixup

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
    return img;
}

static int g_icon_injected = 0;

static void sweepIcon(UIView *v, int depth)
{
    if (!v || depth > 48) return;
    const char *cn = object_getClassName(v);
    if (cn && strcmp(cn, "YYAnimatedImageView") == 0 && isProfileIcon(v)) {
        // 必须用 bounds: 存在 transform 时 frame 与 bounds 不等
        CGRect b = v.bounds;
        if (fabs(b.size.width - 28) <= 2 && fabs(b.size.height - 28) <= 2 && v.window) {
            UIImage *want = SPIcon();
            id cur = [v valueForKey:@"image"];
            if (want && cur != want) {
                [(UIImageView *)v setImage:want];
                g_icon_injected++;
                if (g_icon_injected <= 12) TTLog(@"[vip] icon -> colored (%d)", g_icon_injected);
            }
        }
    }
    for (UIView *sv in v.subviews) sweepIcon(sv, depth + 1);
}

static void onIconAppear(UIView *v)
{
    const char *cn = object_getClassName(v);
    if (!cn || strcmp(cn, "YYAnimatedImageView") != 0 || !isProfileIcon(v)) return;
    CGRect b = v.bounds;
    if (fabs(b.size.width - 28) > 2 || fabs(b.size.height - 28) > 2) return;
    UIImage *want = SPIcon();
    if (!want) return;
    id cur = [v valueForKey:@"image"];
    if (cur == want) return;
    @try {
        [(UIImageView *)v setImage:want];
        g_icon_injected++;
        if (g_icon_injected <= 20) TTLog(@"[vip] icon -> colored @didMoveToWindow (%d)", g_icon_injected);
    } @catch (NSException *e) {
        TTLog(@"[vip] setImage exception: %s", e.reason.UTF8String);
    }
}

static void (*orig_didMove)(id, SEL);
static void h_didMove(id self, SEL _cmd)
{
    orig_didMove(self, _cmd);
    onIconAppear(self);
}


static int g_dump_left = 0;

static void dumpLabels(UIView *v, int d, NSMutableString *acc)
{
    if (!v || d > 4) return;
    const char *cn = object_getClassName(v);
    if (cn && strstr(cn, "Label")) {
        NSString *t = [(UILabel *)v text];
        if (t.length) [acc appendFormat:@"[%@]", t];
    }
    for (UIView *sv in v.subviews) dumpLabels(sv, d + 1, acc);
}

static void dumpTables(void)
{
    @try {
        UIApplication *app = [UIApplication sharedApplication];
        if (app.applicationState != UIApplicationStateActive) return;
        if (g_dump_left <= 0) return;
        g_dump_left--;
        NSMutableArray *stack = [NSMutableArray arrayWithObject:app.keyWindow ?: (id)[NSNull null]];
        while (stack.count) {
            id cur = stack.lastObject; [stack removeLastObject];
            if (!cur || cur == [NSNull null]) continue;
            UIView *v = (UIView *)cur;
            const char *cn = object_getClassName(v);
            if (cn && strstr(cn, "TableView")) {
                NSArray *cells = [(UITableView *)v visibleCells];
                TTLog(@"[dump] table %s cells=%lu", cn, (unsigned long)cells.count);
                for (UITableViewCell *c in cells) {
                    NSMutableString *acc = [NSMutableString string];
                    dumpLabels(c, 0, acc);
                    CGRect f = c.frame;
                    TTLog(@"[dump]   %s h=%.0f y=%.0f %@", object_getClassName(c), f.size.height, f.origin.y, acc);
                }
            }
            for (UIView *sv in v.subviews) [stack addObject:sv];
        }
    } @catch (NSException *e) {
        TTLog(@"[dump] exception %s", e.reason.UTF8String);
    }
}

static void sweepTick(void)
{
    @try {
        UIApplication *app = [UIApplication sharedApplication];
        if (app.applicationState != UIApplicationStateActive) return;
        UIWindow *key = app.keyWindow;
        if (!key) return;
        sweepIcon(key, 0);
    } @catch (NSException *e) {
        TTLog(@"[sweep] exception: %s", e.reason.UTF8String);
    }
}

static void logWindows(void)
{
    @try {
        NSArray *ws = [UIApplication sharedApplication].windows;
        TTLog(@"[win] count=%lu", (unsigned long)ws.count);
        for (UIWindow *w in ws) {
            const char *cn = object_getClassName(w);
            TTLog(@"[win] %s lvl=%.0f hidden=%d", cn, w.windowLevel, (int)w.hidden);
        }
    } @catch (NSException *e) {
        TTLog(@"[win] exception: %s", e.reason.UTF8String);
    }
}

#pragma mark - nobility (贵族)

static const int kNobleLevel = 9;

static id NobleInfo(void)
{
    static id cached = nil;
    if (cached) return cached;
    Class C = objc_getClass("TTNobilityInfo");
    if (!C) return nil;
    id o = ((id (*)(id, SEL))objc_msgSend)((id)C, sel_registerName("alloc"));
    o = ((id (*)(id, SEL))objc_msgSend)(o, sel_registerName("init"));
    ((void (*)(id, SEL, int))objc_msgSend)(o, sel_registerName("setLevel:"), kNobleLevel);
    ((void (*)(id, SEL, float))objc_msgSend)(o, sel_registerName("setFLevel:"), (float)kNobleLevel);
    ((void (*)(id, SEL, BOOL))objc_msgSend)(o, sel_registerName("setVisible:"), YES);
    ((void (*)(id, SEL, unsigned long long))objc_msgSend)(o, sel_registerName("setValue:"), 999999ULL);
    ((void (*)(id, SEL, unsigned long long))objc_msgSend)(o, sel_registerName("setKeepValue:"), 999999ULL);
    cached = o;
    TTLog(@"[noble] fake TTNobilityInfo level=%d", kNobleLevel);
    return o;
}

static float (*orig_noble_flevel)(id, SEL);
static float h_noble_flevel(id self, SEL _cmd)
{
    float v = orig_noble_flevel ? orig_noble_flevel(self, _cmd) : 0;
    if (v < (float)kNobleLevel) TTLog(@"[noble] fLevel %.0f -> %d", v, kNobleLevel);
    return v < (float)kNobleLevel ? (float)kNobleLevel : v;
}

static unsigned int (*orig_noble_level)(id, SEL);
static unsigned int h_noble_level(id self, SEL _cmd)
{
    unsigned int v = orig_noble_level ? orig_noble_level(self, _cmd) : 0;
    if (v < (unsigned)kNobleLevel) TTLog(@"[noble] level %u -> %d", v, kNobleLevel);
    return v < (unsigned)kNobleLevel ? (unsigned)kNobleLevel : v;
}

// TTNobilityInfo 挂在各个用户模型上: nil 时补一个
static id (*orig_noble_ugc)(id, SEL);
static id h_noble_ugc(id self, SEL _cmd)
{
    id v = orig_noble_ugc ? orig_noble_ugc(self, _cmd) : nil;
    if (!v) TTLog(@"[noble] TTUGCUserInfo.nobilityInfo nil -> fake");
    return v ? v : NobleInfo();
}

static id (*orig_noble_member)(id, SEL);
static id h_noble_member(id self, SEL _cmd)
{
    id v = orig_noble_member ? orig_noble_member(self, _cmd) : nil;
    if (!v) TTLog(@"[noble] TTChannelMemberInfo.nobilityInfo nil -> fake");
    return v ? v : NobleInfo();
}

static id (*orig_noble_contact)(id, SEL);
static id h_noble_contact(id self, SEL _cmd)
{
    id v = orig_noble_contact ? orig_noble_contact(self, _cmd) : nil;
    if (!v) TTLog(@"[noble] TTContact.nobilityInfo nil -> fake");
    return v ? v : NobleInfo();
}

// TTNobilityPrivilege: 全部特权布尔打开
static BOOL h_noble_priv_true(id self, SEL _cmd)
{
    return YES;
}

static void enableNoblePrivileges(void)
{
    Class C = objc_getClass("TTNobilityPrivilege");
    if (!C) return;
    const char *selNames[] = {
        "isTrumpet", "isChatingMessageColor", "isExclusiveNameplate",
        "isExclusiveMagicexpression", "isMicAperture", "isHightMicAperture",
        "isMicNicknameColor", "isEnterPgcInvisible", "isVisible",
        "isFriendRedName", "isExclusivePresent", "isOnlineInVisible",
        "isNobilityFriendRedV2", "isGodKingMicNicknameColor"
    };
    for (unsigned i = 0; i < sizeof(selNames) / sizeof(selNames[0]); i++) {
        Method m = class_getInstanceMethod(C, sel_registerName(selNames[i]));
        if (m) method_setImplementation(m, (IMP)h_noble_priv_true);
    }
    TTLog(@"[noble] privilege booleans forced true");
}

#pragma mark - SuperPlayer entry banner

#pragma mark - fake player
static void rememberEntryCell(id cell);

static id FakePlayer(void)
{
    static id p = nil;
    if (p) return p;
    Class C = objc_getClass("TTSuperPlayer");
    if (!C) return nil;
    @try {
        p = ((id (*)(id, SEL))objc_msgSend)((id)C, sel_registerName("alloc"));
        p = ((id (*)(id, SEL))objc_msgSend)(p, sel_registerName("init"));
        ((void (*)(id, SEL, id))objc_msgSend)(p, sel_registerName("setAccount:"), @"spoof");
        ((void (*)(id, SEL, BOOL))objc_msgSend)(p, sel_registerName("setIsMe:"), YES);
        ((void (*)(id, SEL, unsigned long long))objc_msgSend)(p, sel_registerName("setStatus:"), 3ULL);
        ((void (*)(id, SEL, id))objc_msgSend)(p, sel_registerName("setInformation:"), SPInformation());
        ((void (*)(id, SEL, id))objc_msgSend)(p, sel_registerName("setSpecialConcernList:"), [NSArray array]);
        TTLog(@"[vip] FakePlayer built (status=3, lv8 year svip)");
    } @catch (NSException *e) {
        TTLog(@"[vip] FakePlayer exception: %s", e.reason.UTF8String);
        p = nil;
    }
    return p;
}

static __thread int s_setplayer_depth = 0;
static void (*orig_entry_setplayer2)(id, SEL, id);
static void h_entry_setplayer2(id self, SEL _cmd, id player)
{
    if (s_setplayer_depth > 0) { orig_entry_setplayer2(self, _cmd, player); return; }
    s_setplayer_depth++;
    id fake = FakePlayer();
    orig_entry_setplayer2(self, _cmd, fake ?: player);
    s_setplayer_depth--;
    rememberEntryCell(self);
}

static id (*orig_player_uid)(id, SEL, unsigned int);
static id h_player_uid(id self, SEL _cmd, unsigned int uid)
{
    id v = orig_player_uid ? orig_player_uid(self, _cmd, uid) : nil;
    if (v) {
        unsigned long long st = ((unsigned long long (*)(id, SEL))objc_msgSend)(v, sel_registerName("status"));
        if (st) return v;
    }
    return FakePlayer() ?: v;
}

static id (*orig_player_acct)(id, SEL, id);
static id h_player_acct(id self, SEL _cmd, id acct)
{
    id v = orig_player_acct ? orig_player_acct(self, _cmd, acct) : nil;
    if (v && ((unsigned long long (*)(id, SEL))objc_msgSend)(v, sel_registerName("status"))) return v;
    return FakePlayer() ?: v;
}

#pragma mark - mePlayer spoof

static unsigned long long (*orig_status)(id, SEL);
static unsigned long long h_status(id self, SEL _cmd)
{
    unsigned long long v = orig_status ? orig_status(self, _cmd) : 0;
    return v ? v : 3ULL;
}

static id (*orig_mePlayer)(id, SEL);
static id h_mePlayer(id self, SEL _cmd)
{
    id p = orig_mePlayer ? orig_mePlayer(self, _cmd) : nil;
    if (!p) return nil;
    @try {
        unsigned long long st = ((unsigned long long (*)(id, SEL))objc_msgSend)(p, sel_registerName("status"));
        if (!st) {
            ((void (*)(id, SEL, unsigned long long))objc_msgSend)(p, sel_registerName("setStatus:"), 3ULL);
            TTLog(@"[vip] mePlayer.status 0 -> 3");
        }
        id info = ((id (*)(id, SEL))objc_msgSend)(p, sel_registerName("information"));
        if (!info || info == [NSNull null]) {
            ((void (*)(id, SEL, id))objc_msgSend)(p, sel_registerName("setInformation:"), SPInformation());
            TTLog(@"[vip] mePlayer.information nil -> fake lv8 year svip");
        }
    } @catch (NSException *e) {
        TTLog(@"[vip] mePlayer spoof exception: %s", e.reason.UTF8String);
    }
    return p;
}

#pragma mark - collapse entry row

static UITableView *g_entryTable = nil;
static NSInteger g_entrySection = -1, g_entryRow = -1;

static int g_reload_count = 0;

static void rememberEntryCell(id cell)
{
    @try {
        UIView *v = (UIView *)cell;
        while (v && ![v isKindOfClass:[UITableView class]]) v = v.superview;
        if (!v) return;
        UITableView *tv = (UITableView *)v;
        NSIndexPath *ip = [tv indexPathForCell:(UITableViewCell *)cell];
        if (!ip) return;
        g_entryTable = tv; g_entrySection = ip.section; g_entryRow = ip.row;
        static int logged = 0;
        if (logged < 3) { logged++; TTLog(@"[vip] entry row at %ld-%ld, collapse scheduled", (long)ip.section, (long)ip.row); }
        if (g_reload_count >= 2) return;
        g_reload_count++;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            @try { [tv reloadData]; } @catch (NSException *e) { }
        });
    } @catch (NSException *e) {
        TTLog(@"[vip] rememberEntry exception: %s", e.reason.UTF8String);
    }
}

static double (*orig_height)(id, SEL, UITableView *, NSIndexPath *);
static double h_height(id self, SEL _cmd, UITableView *tv, NSIndexPath *ip)
{
    if (tv && tv == g_entryTable && ip && ip.section == g_entrySection && ip.row == g_entryRow) return 0.0;
    return orig_height ? orig_height(self, _cmd, tv, ip) : 44.0;
}

#pragma mark - setImage interception

static void (*orig_setImage)(id, SEL, id);
static __thread int s_setimg_depth = 0;

static void (*orig_sp_layout)(id, SEL);
static void h_sp_layout(id self, SEL _cmd)
{
    orig_sp_layout(self, _cmd);
    @try {
        if (self && strcmp(object_getClassName(self), "YYAnimatedImageView") == 0 && isProfileIcon((UIView *)self)) {
            CGRect b = ((UIView *)self).bounds;
            if (fabs(b.size.width - 28) <= 2 && fabs(b.size.height - 28) <= 2) {
                UIImage *want = SPIcon();
                id cur = [self valueForKey:@"image"];
                if (want && cur != want) {
                    [(UIImageView *)self setImage:want];
                    g_icon_injected++;
                    if (g_icon_injected <= 6 || g_icon_injected % 50 == 0)
                        TTLog(@"[vip] icon -> instant @layout (%d)", g_icon_injected);
                }
            }
        }
    } @catch (NSException *e) { }
}

static void h_setImage(id self, SEL _cmd, id img)
{
    if (s_setimg_depth > 1) { orig_setImage(self, _cmd, img); return; }
    s_setimg_depth++;
    @try {
        const char *cn = object_getClassName(self);
        if (cn && strcmp(cn, "YYAnimatedImageView") == 0 && isProfileIcon((UIView *)self)) {
            CGRect b = ((UIView *)self).bounds;
            if (fabs(b.size.width - 28) <= 2 && fabs(b.size.height - 28) <= 2) {
                UIImage *want = SPIcon();
                if (want && img != want) {
                    img = want;
                    g_icon_injected++;
                    if (g_icon_injected % 20 == 1)
                        TTLog(@"[vip] setImage intercepted -> colored (%d)", g_icon_injected);
                }
            }
        }
    } @catch (NSException *e) {
        TTLog(@"[vip] setImage hook exception: %s", e.reason.UTF8String);
    }
    orig_setImage(self, _cmd, img);
    s_setimg_depth--;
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
    // ads
    {"_TtC13TTADComponent17TTADSplashManager", "showSplashAdMsgWithCliPosId:showBlock:closeBlock:", (IMP)h_splash_show, NULL, 0},
    {"_TtC13TTADComponent23TTInterstitialAdManager", "showInterstitialAdMsgWithCfg:showBlock:closeBlock:", (IMP)h_inter_show, NULL, 0},
    {"TTModernAdDataVisitorManager", "dispatchToVistiorsWithAdData:", (IMP)h_advisitor, NULL, 0},
    {"ABUSplashAd", "showInWindow:", (IMP)h_no1, NULL, 0},
    {"ABUSplashAd", "showInWindowWithBlock:", (IMP)h_no1, NULL, 0},
    {"ABUInterstitialAd", "showAdFromRootViewController:", (IMP)h_no1, NULL, 0},
    {"ABURewardedVideoAd", "showAdFromRootViewController:", (IMP)h_no1, NULL, 0},
    {"MSBaseSplashAd", "showPlatformAd", (IMP)h_void, NULL, 0},
    {"MSBaseSplashAd", "showPlatformAdWithBottomView:", (IMP)h_void1, NULL, 0},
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
    {"UIView", "didMoveToWindow", (IMP)h_didMove, (IMP *)&orig_didMove, 0},
    {"YYAnimatedImageView", "setImage:", (IMP)h_setImage, (IMP *)&orig_setImage, 0},
    {"TTSuperPlayerManager", "mePlayer", (IMP)h_mePlayer, (IMP *)&orig_mePlayer, 0},
    {"TTSuperPlayerManager", "playerForUid:", (IMP)h_player_uid, (IMP *)&orig_player_uid, 0},
    {"TTSuperPlayerManager", "playerForAccount:", (IMP)h_player_acct, (IMP *)&orig_player_acct, 0},
    {"_TtC13UserComponent20SuperPlayerEntryCell", "setSuperPlayerWithPlayer:", (IMP)h_entry_setplayer2, (IMP *)&orig_entry_setplayer2, 0},
    {"_TtC13UserComponent13HoverPageView", "tableView:heightForRowAtIndexPath:", (IMP)h_height, (IMP *)&orig_height, 0},
    {"PersonalCenterViewController", "tableView:heightForRowAtIndexPath:", (IMP)h_height, (IMP *)&orig_height, 0},
    {"TTSuperPlayer", "status", (IMP)h_status, (IMP *)&orig_status, 0},
    {"YYAnimatedImageView", "layoutSubviews", (IMP)h_sp_layout, (IMP *)&orig_sp_layout, 0},
    // vip
    {"TTUGCUserInfo", "vipLevel", (IMP)h_ugc_vip, (IMP *)&orig_ugc_vip, 0},
    {"TTMyGrowInfo", "vipLevel", (IMP)h_grow_vip, (IMP *)&orig_grow_vip, 0},
    {"TTUGCUserInfo", "superPlayerLevel", (IMP)h_ugc_sp, (IMP *)&orig_ugc_sp, 0},
    {"TTSuperPlayerManager", "isMySuperPlayerActive", (IMP)h_yes, NULL, 0},
    {"TTSuperPlayerManager", "isShowSuperPlayerAccount:", (IMP)h_show_account, NULL, 0},
    {"TTSuperPlayer", "isSuperPlayerActive", (IMP)h_yes, NULL, 0},
    {"TTSuperPlayer", "isYearMembership", (IMP)h_yes, NULL, 0},
    {"TTSuperPlayer", "getLevel", (IMP)h_get_level, (IMP *)&orig_get_level, 0},
    {"TTSuperPlayer", "getInformation", (IMP)h_get_info, (IMP *)&orig_get_info, 0},
    {"TTSuperPlayer", "getSuperPlayerLevel", (IMP)h_get_sp_level, (IMP *)&orig_get_sp_level, 0},
    {"TTSuperPlayer", "getVipStatus", (IMP)h_vip_status, (IMP *)&orig_vip_status, 0},
    {"TTSuperPlayer", "isSvip", (IMP)h_yes, NULL, 0},
    {"TTSuperPlayerLevel", "isSuperPlayer", (IMP)h_yes, NULL, 0},
    {"TTSuperPlayerLevel", "isSvip", (IMP)h_yes, NULL, 0},
    {"TTSuperPlayerInformation", "isSvip", (IMP)h_yes, NULL, 0},
    {"TTNobilityInfo", "level", (IMP)h_noble_level, (IMP *)&orig_noble_level, 0},
    {"TTNobilityInfo", "fLevel", (IMP)h_noble_flevel, (IMP *)&orig_noble_flevel, 0},
    {"TTUGCUserInfo", "nobilityInfo", (IMP)h_noble_ugc, (IMP *)&orig_noble_ugc, 0},
    {"TTChannelMemberInfo", "nobilityInfo", (IMP)h_noble_member, (IMP *)&orig_noble_member, 0},
    {"TTContact", "nobilityInfo", (IMP)h_noble_contact, (IMP *)&orig_noble_contact, 0},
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

static int g_last_hooked = -1;
static int g_stall = 0;

static void finish_install(void)
{
    enableNoblePrivileges();
    TTLog(@"[hook] settled: %d/%d installed (%d unavailable)", NSPECS - remaining(), NSPECS, remaining());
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
    TTLog(@"=== loaded ===");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ logWindows(); });
        g_dump_left = 20;
        for (int i = 0; i < 20; i++) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((8.0 + i * 2.0) * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ dumpTables(); });
        }
        for (int i = 0; i < 240; i++) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((1.0 + i * 0.25) * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ sweepTick(); });
        }
        for (int i = 0; i < 120; i++) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((62.0 + i * 3.0) * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ sweepTick(); });
        }
    });
    install_pass();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(300 * NSEC_PER_MSEC)),
                   dispatch_get_main_queue(), ^{ tick(); });
}
