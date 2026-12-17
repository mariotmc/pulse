#import <Cocoa/Cocoa.h>

typedef struct Monitor Monitor;

typedef struct {
    uint64_t time;
    double frequency;
    uint32_t cores;
    uint32_t ticks[4];
    uint64_t memory;
    uint64_t disk;
} Host;

typedef struct {
    pid_t pid;
    pid_t main;
    const char *name;
} App;

typedef struct {
    pid_t pid;
    uint64_t bytes;
} Transfer;

typedef struct {
    pid_t pid;
    const char *name;
    double values[4];
} Row;

typedef struct {
    const Row *rows;
    size_t count;
    size_t apps;
    double totals[4];
} Table;

Monitor *new_monitor(void);
void free_monitor(Monitor *monitor);
void take_sample(Monitor *monitor, Host host, const App *apps, size_t count, const Transfer *transfers, size_t length);
Table sorted_table(Monitor *monitor, size_t column, bool ascending, bool open);
Host readHost(void);

@interface Network : NSObject
- (void)poll:(void (^)(NSDictionary<NSNumber *, NSNumber *> *))finished;
@end

@interface Temperatures : NSObject
- (NSString *)readings;
@end
