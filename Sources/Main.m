#import "TTMod.h"

__attribute__((constructor)) static void ttmod_init(void)
{
    @autoreleasepool {
        TTLogSetup();
        NSString *ver = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
        TTLog(@"=== loaded TTMod %s (TT %@) ===", TTMOD_VERSION, ver ?: @"?");
        TTAdsRegister();
        TTVipRegister();
        TTNobleRegister();
        TTProfileUIRegister();
        TTHookStart();
    }
}
