#import "TTMod.h"

static const unsigned long long kLogMaxBytes = 512 * 1024; // 超过后轮转为 ttmod.log.1

static NSString *g_logPath;
static NSString *g_logPathOld;
static dispatch_queue_t g_logQueue;
static NSDateFormatter *g_fmt;
static BOOL g_verbose;
static NSUncaughtExceptionHandler *g_prevHandler;

static void writeLine(NSData *data, BOOL sync)
{
    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:g_logPath];
    if (!fh) {
        [[NSFileManager defaultManager] createFileAtPath:g_logPath contents:nil attributes:nil];
        fh = [NSFileHandle fileHandleForWritingAtPath:g_logPath];
    }
    if (!fh) return;
    unsigned long long size = [fh seekToEndOfFile];
    if (size > kLogMaxBytes) {
        [fh closeFile];
        NSFileManager *fm = [NSFileManager defaultManager];
        [fm removeItemAtPath:g_logPathOld error:nil];
        [fm moveItemAtPath:g_logPath toPath:g_logPathOld error:nil];
        [fm createFileAtPath:g_logPath contents:nil attributes:nil];
        fh = [NSFileHandle fileHandleForWritingAtPath:g_logPath];
        if (!fh) return;
    }
    [fh writeData:data];
    if (sync) [fh synchronizeFile];
    [fh closeFile];
}

static void onUncaught(NSException *e)
{
    NSString *s = [NSString stringWithFormat:@"[crash] %@: %@\n%@\n", e.name, e.reason,
                   [e.callStackSymbols componentsJoinedByString:@"\n"]];
    NSLog(@"[TTMod] %@", s);
    if (g_logPath) writeLine([s dataUsingEncoding:NSUTF8StringEncoding], YES);
    if (g_prevHandler) g_prevHandler(e);
}

void TTLogSetup(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *tmp = NSTemporaryDirectory();
        g_logPath = [tmp stringByAppendingPathComponent:@"ttmod.log"];
        g_logPathOld = [tmp stringByAppendingPathComponent:@"ttmod.log.1"];
        g_logQueue = dispatch_queue_create("com.doimty.ttmod.log", DISPATCH_QUEUE_SERIAL);
        g_fmt = [[NSDateFormatter alloc] init];
        g_fmt.dateFormat = @"HH:mm:ss.SSS";
#ifdef TTMOD_VERBOSE
        g_verbose = YES;
#else
        g_verbose = [[NSFileManager defaultManager]
                        fileExistsAtPath:[tmp stringByAppendingPathComponent:@"ttmod.debug"]];
#endif
        g_prevHandler = NSGetUncaughtExceptionHandler();
        NSSetUncaughtExceptionHandler(&onUncaught);
    });
}

void TTLogImpl(BOOL verbose, NSString *fmt, ...)
{
    TTLogSetup();
    if (verbose && !g_verbose) return;
    va_list ap;
    va_start(ap, fmt);
    NSString *body = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    NSDate *now = [NSDate date];
    NSLog(@"[TTMod] %@", body);
    dispatch_async(g_logQueue, ^{
        // NSDateFormatter 只在日志队列上使用, 无需加锁
        NSString *line = [NSString stringWithFormat:@"%@ %@\n", [g_fmt stringFromDate:now], body];
        writeLine([line dataUsingEncoding:NSUTF8StringEncoding], NO);
    });
}
