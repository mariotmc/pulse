#import "Monitor.h"
#import <IOKit/IOKitLib.h>
#import <IOKit/hidsystem/IOHIDEventSystemClient.h>
#import <IOKit/hidsystem/IOHIDServiceClient.h>
#import <IOKit/storage/IOBlockStorageDriver.h>
#import <mach/mach.h>
#import <mach/mach_time.h>

static uint64_t diskBytes(void) {
    io_iterator_t disks;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(kIOBlockStorageDriverClass), &disks) != KERN_SUCCESS) return 0;
    uint64_t bytes = 0;
    io_object_t disk;
    while ((disk = IOIteratorNext(disks))) {
        NSDictionary *stats = CFBridgingRelease(IORegistryEntryCreateCFProperty(disk, CFSTR(kIOBlockStorageDriverStatisticsKey), NULL, 0));
        bytes += [stats[@kIOBlockStorageDriverStatisticsBytesReadKey] unsignedLongLongValue];
        bytes += [stats[@kIOBlockStorageDriverStatisticsBytesWrittenKey] unsignedLongLongValue];
        IOObjectRelease(disk);
    }
    IOObjectRelease(disks);
    return bytes;
}

Host readHost(void) {
    mach_timebase_info_data_t scale;
    mach_timebase_info(&scale);
    Host host = {
        .time = mach_absolute_time(),
        .frequency = 1e9 * scale.denom / scale.numer,
        .cores = (uint32_t)NSProcessInfo.processInfo.activeProcessorCount,
        .disk = diskBytes(),
    };
    mach_port_t port = mach_host_self();
    mach_msg_type_number_t count = HOST_CPU_LOAD_INFO_COUNT;
    host_statistics(port, HOST_CPU_LOAD_INFO, (host_info_t)host.ticks, &count);
    vm_statistics64_data_t memory;
    count = HOST_VM_INFO64_COUNT;
    if (host_statistics64(port, HOST_VM_INFO64, (host_info64_t)&memory, &count) == KERN_SUCCESS) {
        uint64_t pages = memory.internal_page_count + memory.wire_count + memory.compressor_page_count;
        host.memory = (pages - memory.purgeable_count) * vm_kernel_page_size;
    }
    mach_port_deallocate(mach_task_self(), port);
    return host;
}

extern IOHIDEventSystemClientRef IOHIDEventSystemClientCreate(CFAllocatorRef) __attribute__((weak_import));
extern void IOHIDEventSystemClientSetMatching(IOHIDEventSystemClientRef, CFDictionaryRef) __attribute__((weak_import));
extern CFTypeRef IOHIDServiceClientCopyEvent(IOHIDServiceClientRef, int64_t, int32_t, int64_t) __attribute__((weak_import));
extern double IOHIDEventGetFloatValue(CFTypeRef, int32_t) __attribute__((weak_import));

@implementation Temperatures {
    IOHIDEventSystemClientRef client;
    NSMutableArray *cpu;
    NSMutableArray *gpu;
}

- (instancetype)init {
    self = [super init];
    if (!self || !IOHIDEventSystemClientCreate || !IOHIDEventSystemClientSetMatching ||
        !IOHIDServiceClientCopyEvent || !IOHIDEventGetFloatValue) return nil;
    client = IOHIDEventSystemClientCreate(NULL);
    if (!client) return nil;
    NSDictionary *filter = @{@"PrimaryUsagePage": @0xff00, @"PrimaryUsage": @5};
    IOHIDEventSystemClientSetMatching(client, (__bridge CFDictionaryRef)filter);
    cpu = [NSMutableArray array];
    gpu = [NSMutableArray array];
    NSArray *services = CFBridgingRelease(IOHIDEventSystemClientCopyServices(client));
    for (id service in services) {
        NSString *name = CFBridgingRelease(IOHIDServiceClientCopyProperty((__bridge IOHIDServiceClientRef)service, CFSTR("Product")));
        if ([name hasPrefix:@"pACC MTR Temp Sensor"] || [name hasPrefix:@"eACC MTR Temp Sensor"]) [cpu addObject:service];
        if ([name hasPrefix:@"GPU MTR Temp Sensor"]) [gpu addObject:service];
    }
    return cpu.count || gpu.count ? self : nil;
}

- (void)dealloc {
    if (client) CFRelease(client);
}

- (void)append:(NSString *)name sensors:(NSArray *)sensors to:(NSMutableArray *)parts {
    const int temperature = 15;
    double total = 0;
    int count = 0;
    for (id sensor in sensors) {
        CFTypeRef event = IOHIDServiceClientCopyEvent((__bridge IOHIDServiceClientRef)sensor, temperature, 0, 0);
        if (!event) continue;
        double value = IOHIDEventGetFloatValue(event, temperature << 16);
        CFRelease(event);
        if (value > 0 && value < 150) {
            total += value;
            count++;
        }
    }
    if (count) [parts addObject:[NSString stringWithFormat:@"%@  %.0f°C", name, total / count]];
}

- (NSString *)readings {
    NSMutableArray *parts = [NSMutableArray array];
    [self append:@"CPU" sensors:cpu to:parts];
    [self append:@"GPU" sensors:gpu to:parts];
    return [parts componentsJoinedByString:@"     "];
}
@end
