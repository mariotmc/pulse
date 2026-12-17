#import "Monitor.h"

typedef void *Manager;
typedef void *Source;
extern Manager NStatManagerCreate(CFAllocatorRef, dispatch_queue_t, void (^)(Source)) __attribute__((weak_import));
extern void NStatManagerAddAllTCP(Manager) __attribute__((weak_import));
extern void NStatManagerAddAllUDP(Manager) __attribute__((weak_import));
extern void NStatManagerQueryAllSourcesUpdate(Manager, dispatch_block_t) __attribute__((weak_import));
extern void NStatManagerDestroy(Manager) __attribute__((weak_import));
extern void NStatSourceQueryDescription(Source) __attribute__((weak_import));
extern void NStatSourceSetDescriptionBlock(Source, void (^)(NSDictionary *)) __attribute__((weak_import));
extern void NStatSourceSetCountsBlock(Source, void (^)(NSDictionary *)) __attribute__((weak_import));
extern NSString *const kNStatSrcKeyPID __attribute__((weak_import));
extern NSString *const kNStatSrcKeyRxBytes __attribute__((weak_import));
extern NSString *const kNStatSrcKeyTxBytes __attribute__((weak_import));

@implementation Network {
    Manager manager;
    NSMutableDictionary<NSNumber *, NSNumber *> *changes;
    BOOL ready;
}

- (instancetype)init {
    self = [super init];
    if (!self || !NStatManagerCreate || !NStatManagerAddAllTCP || !NStatManagerAddAllUDP ||
        !NStatManagerQueryAllSourcesUpdate || !NStatManagerDestroy || !NStatSourceQueryDescription ||
        !NStatSourceSetDescriptionBlock || !NStatSourceSetCountsBlock || !&kNStatSrcKeyPID ||
        !&kNStatSrcKeyRxBytes || !&kNStatSrcKeyTxBytes) return nil;
    changes = [NSMutableDictionary dictionary];
    __weak Network *weakSelf = self;
    manager = NStatManagerCreate(NULL, dispatch_get_main_queue(), ^(Source source) {
        __block NSNumber *pid;
        __block uint64_t previous = 0;
        NStatSourceSetDescriptionBlock(source, ^(NSDictionary *properties) {
            pid = properties[kNStatSrcKeyPID];
        });
        NStatSourceSetCountsBlock(source, ^(NSDictionary *counts) {
            Network *network = weakSelf;
            uint64_t bytes = [counts[kNStatSrcKeyRxBytes] unsignedLongLongValue] + [counts[kNStatSrcKeyTxBytes] unsignedLongLongValue];
            if (network && network->ready && bytes > previous && pid) {
                uint64_t current = network->changes[pid].unsignedLongLongValue;
                network->changes[pid] = @(current + bytes - previous);
            }
            previous = bytes;
        });
        NStatSourceQueryDescription(source);
    });
    if (!manager) return nil;
    NStatManagerAddAllTCP(manager);
    NStatManagerAddAllUDP(manager);
    return self;
}

- (void)poll:(void (^)(NSDictionary<NSNumber *, NSNumber *> *))finished {
    __weak Network *weakSelf = self;
    NStatManagerQueryAllSourcesUpdate(manager, ^{
        Network *network = weakSelf;
        if (!network) return;
        finished(network->ready ? network->changes : nil);
        [network->changes removeAllObjects];
        network->ready = YES;
    });
}

- (void)dealloc {
    if (manager) NStatManagerDestroy(manager);
}
@end
