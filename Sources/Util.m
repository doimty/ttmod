#import "TTMod.h"

BOOL TTResponds(id obj, const char *sel)
{
    return obj && [obj respondsToSelector:sel_registerName(sel)];
}

id TTNew(const char *cls)
{
    Class C = objc_getClass(cls);
    return C ? [[C alloc] init] : nil;
}

id TTFakeFor(id owner, const void *key, id (^make)(void))
{
    if (!owner) return nil;
    id v = objc_getAssociatedObject(owner, key);
    if (v) return v;
    v = make();
    if (v) objc_setAssociatedObject(owner, key, v, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return v;
}

#pragma mark - block 签名

// Clang block ABI
struct TTBlockDesc {
    unsigned long reserved;
    unsigned long size;
    // 若 BLOCK_HAS_COPY_DISPOSE: copy, dispose
    // 若 BLOCK_HAS_SIGNATURE: const char *signature
};
struct TTBlock {
    void *isa;
    int flags;
    int reserved;
    void (*invoke)(void);
    struct TTBlockDesc *desc;
};
enum {
    TT_BLOCK_HAS_COPY_DISPOSE = (1 << 25),
    TT_BLOCK_HAS_SIGNATURE    = (1 << 30),
};

static const char *blockSignature(id block)
{
    struct TTBlock *b = (__bridge struct TTBlock *)block;
    if (!(b->flags & TT_BLOCK_HAS_SIGNATURE) || !b->desc) return NULL;
    uint8_t *p = (uint8_t *)b->desc + sizeof(struct TTBlockDesc);
    if (b->flags & TT_BLOCK_HAS_COPY_DISPOSE) p += 2 * sizeof(void *);
    return *(const char **)p;
}

static BOOL isIntLike(const char *t)
{
    while (*t && strchr("rnNoORVA", *t)) t++;
    return *t && strchr("cCsSiIlLqQB", *t) != NULL;
}

// 仅支持整数/指针/BOOL 参数 (最多 2 个, 统一传 (long)0), 不支持 struct / 浮点参数, 见 TTMod.h
void TTCallBlockSafely(id block, const char *tag)
{
    if (!block) return;
    const char *sig = blockSignature(block);
    if (!sig) { TTLogV(@"[block] %s: no signature, skipped", tag); return; }
    NSMethodSignature *ms = nil;
    @try { ms = [NSMethodSignature signatureWithObjCTypes:sig]; } @catch (NSException *e) { }
    if (!ms) return;
    NSUInteger n = ms.numberOfArguments; // 第 0 个是 block 自身
    for (NSUInteger i = 1; i < n; i++) {
        if (!isIntLike([ms getArgumentTypeAtIndex:i])) {
            TTLogV(@"[block] %s: sig %s has non-integer arg, skipped", tag, sig);
            return;
        }
    }
    id b = block;
    dispatch_async(dispatch_get_main_queue(), ^{
        @try {
            switch (n) {
                case 1: ((void (^)(void))b)(); break;
                case 2: ((void (^)(long))b)(0); break;
                case 3: ((void (^)(long, long))b)(0, 0); break;
                default: return;
            }
            TTLogV(@"[block] %s: called", tag);
        } @catch (NSException *e) {
            TTLog(@"[block] %s exception: %@", tag, e.reason);
        }
    });
}
