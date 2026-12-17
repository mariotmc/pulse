#import "Monitor.h"

static NSString *const titles[] = {@"App name", @"CPU", @"Memory", @"Disk", @"Network"};
static const CGFloat widths[] = {0, 104, 127, 137, 145};
static const CGFloat padding = 20;

static NSString *reading(double value, NSInteger column) {
    if (!isfinite(value)) return @"–";
    switch (column) {
        case 1: return [NSString stringWithFormat:@"%.1f%%", value];
        case 2:
            if (value >= 1e9) return [NSString stringWithFormat:@"%.2f GB", value / 1e9];
            return [NSString stringWithFormat:@"%.1f MB", value / 1e6];
        case 3: return [NSString stringWithFormat:@"%.2f MB/s", value / 1e6];
        default: return [NSString stringWithFormat:@"%.2f Mbps", value * 8 / 1e6];
    }
}

@interface Heading : NSButton
@property (copy) NSString *total;
@property NSInteger direction;
@end

@implementation Heading
- (NSRect)focusRingMaskBounds { return NSInsetRect(self.bounds, 4, 4); }
- (void)drawFocusRingMask { [[NSBezierPath bezierPathWithRoundedRect:self.focusRingMaskBounds xRadius:6 yRadius:6] fill]; }

- (void)drawRect:(NSRect)rect {
    [NSColor.controlBackgroundColor setFill];
    NSRectFill(self.bounds);
    [NSColor.separatorColor setFill];
    NSRectFill(NSMakeRect(0, NSHeight(self.bounds) - 0.5, NSWidth(self.bounds), 0.5));
    if (self.highlighted) {
        [NSColor.quaternaryLabelColor setFill];
        NSRectFill(self.bounds);
    }
    NSColor *accent = NSColor.controlAccentColor;
    CGFloat trailing = self.bounds.size.width - padding;
    if (self.tag) {
        [NSColor.separatorColor setFill];
        NSRectFill(NSMakeRect(0, 12, 0.5, self.bounds.size.height - 24));
        NSMutableAttributedString *text = [[NSMutableAttributedString alloc] initWithString:self.total attributes:@{
            NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:20 weight:NSFontWeightSemibold],
            NSForegroundColorAttributeName: self.direction ? accent : NSColor.labelColor
        }];
        NSRange space = [self.total rangeOfString:@" "];
        if (space.location != NSNotFound) {
            [text addAttributes:@{
                NSFontAttributeName: [NSFont systemFontOfSize:12],
                NSForegroundColorAttributeName: self.direction ? accent : NSColor.secondaryLabelColor
            } range:NSMakeRange(space.location, text.length - space.location)];
        }
        [text drawAtPoint:NSMakePoint(trailing - text.size.width, 10)];
    }
    NSDictionary *style = @{
        NSFontAttributeName: [NSFont systemFontOfSize:12 weight:self.direction ? NSFontWeightSemibold : NSFontWeightMedium],
        NSForegroundColorAttributeName: self.direction ? accent : NSColor.secondaryLabelColor
    };
    CGFloat width = [self.title sizeWithAttributes:style].width;
    CGFloat x = self.tag ? trailing - width : padding + 15;
    [self.title drawAtPoint:NSMakePoint(x, 41) withAttributes:style];
    if (self.direction) {
        CGFloat center = self.tag ? x - 10 : x + width + 10;
        NSBezierPath *arrow = [NSBezierPath bezierPath];
        arrow.lineWidth = 1.6;
        arrow.lineCapStyle = NSLineCapStyleRound;
        [arrow moveToPoint:NSMakePoint(center - 4, 49 + self.direction * 2)];
        [arrow lineToPoint:NSMakePoint(center, 49 - self.direction * 2)];
        [arrow lineToPoint:NSMakePoint(center + 4, 49 + self.direction * 2)];
        [accent setStroke];
        [arrow stroke];
    }
}
@end

@interface Stripe : NSTableRowView
@property BOOL shaded;
@end

@implementation Stripe
- (void)drawBackgroundInRect:(NSRect)dirtyRect {
    if (self.shaded) {
        [NSColor.alternatingContentBackgroundColors[1] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, 7, 0) xRadius:6 yRadius:6] fill];
    }
}
@end

@interface Activity : NSObject <NSApplicationDelegate, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate>
@end

@implementation Activity {
    NSWindow *window;
    NSTableView *list;
    NSTextField *footer;
    NSTextField *thermal;
    Temperatures *sensors;
    Network *network;
    Heading *headers[5];
    NSTimer *timer;
    Monitor *monitor;
    Table table;
    NSInteger sortColumn;
    BOOL ascending;
    BOOL expanded;
    NSMutableDictionary<NSNumber *, NSMutableArray<NSRunningApplication *> *> *targets;
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    sortColumn = 1;
    NSMenu *bar = [NSMenu new];
    NSMenu *app = [NSMenu new];
    [bar addItemWithTitle:@"Activity" action:nil keyEquivalent:@""].submenu = app;
    [app addItemWithTitle:@"Hide Activity" action:@selector(hide:) keyEquivalent:@"h"];
    [app addItem:NSMenuItem.separatorItem];
    [app addItemWithTitle:@"Quit Activity" action:@selector(terminate:) keyEquivalent:@"q"];
    NSMenu *file = [[NSMenu alloc] initWithTitle:@"Window"];
    [bar addItemWithTitle:@"Window" action:nil keyEquivalent:@""].submenu = file;
    [file addItemWithTitle:@"Minimize" action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    [file addItemWithTitle:@"Close" action:@selector(performClose:) keyEquivalent:@"w"];
    NSApp.mainMenu = bar;

    window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 825, 380)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable
        backing:NSBackingStoreBuffered defer:NO];
    window.title = @"Activity";
    window.releasedWhenClosed = NO;
    window.delegate = self;
    window.contentMinSize = NSMakeSize(712, 208);
    window.toolbarStyle = NSWindowToolbarStyleUnifiedCompact;
    window.toolbar = [[NSToolbar alloc] initWithIdentifier:@"Activity"];
    window.toolbar.showsBaselineSeparator = YES;
    sensors = [Temperatures new];
    if (sensors) {
        thermal = [NSTextField labelWithString:@""];
        thermal.font = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightMedium];
        thermal.textColor = NSColor.secondaryLabelColor;
        thermal.alignment = NSTextAlignmentRight;
        thermal.frame = NSMakeRect(0, 6, 190, 18);
        NSTitlebarAccessoryViewController *accessory = [NSTitlebarAccessoryViewController new];
        accessory.layoutAttribute = NSLayoutAttributeRight;
        accessory.view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 210, 30)];
        [accessory.view addSubview:thermal];
        [window addTitlebarAccessoryViewController:accessory];
    }
    NSView *content = window.contentView;
    NSRect bounds = content.bounds;
    NSView *head = [[NSView alloc] initWithFrame:NSMakeRect(0, NSHeight(bounds) - 68, NSWidth(bounds), 68)];
    head.autoresizingMask = NSViewMinYMargin;
    [content addSubview:head];
    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 31, NSWidth(bounds), NSHeight(bounds) - 99)];
    scroll.hasVerticalScroller = YES;
    scroll.autohidesScrollers = YES;
    scroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    scroll.automaticallyAdjustsContentInsets = NO;
    list = [[NSTableView alloc] initWithFrame:scroll.contentView.bounds];
    list.style = NSTableViewStylePlain;
    list.rowHeight = 34;
    list.intercellSpacing = NSZeroSize;
    list.headerView = nil;
    list.allowsColumnReordering = NO;
    list.columnAutoresizingStyle = NSTableViewFirstColumnOnlyAutoresizingStyle;
    list.floatsGroupRows = NO;
    CGFloat x = NSWidth(bounds);
    for (NSInteger i = 4; i >= 0; i--) {
        CGFloat width = i ? widths[i] : x;
        x -= width;
        Heading *button = [Heading buttonWithTitle:titles[i] target:self action:@selector(sort:)];
        button.bordered = NO;
        button.tag = i;
        button.total = @"–";
        button.frame = NSMakeRect(x, 0, width, 68);
        button.autoresizingMask = i ? NSViewMinXMargin : NSViewWidthSizable;
        headers[i] = button;
        [head addSubview:button];
    }
    for (NSInteger i = 0; i < 5; i++) {
        NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:titles[i]];
        column.title = titles[i];
        column.width = NSWidth(headers[i].frame);
        column.resizingMask = i ? NSTableColumnNoResizing : NSTableColumnAutoresizingMask;
        [list addTableColumn:column];
    }
    list.delegate = self;
    list.dataSource = self;
    list.target = self;
    list.action = @selector(clicked:);
    list.menu = [NSMenu new];
    list.menu.delegate = self;
    scroll.documentView = list;
    scroll.contentView.postsFrameChangedNotifications = YES;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(sizeHeaders:) name:NSViewFrameDidChangeNotification object:scroll.contentView];
    [content addSubview:scroll];
    NSBox *line = [[NSBox alloc] initWithFrame:NSMakeRect(0, 29, NSWidth(bounds), 3)];
    line.boxType = NSBoxSeparator;
    line.autoresizingMask = NSViewWidthSizable;
    [content addSubview:line];
    footer = [NSTextField labelWithString:@""];
    footer.font = [NSFont systemFontOfSize:12];
    footer.textColor = NSColor.secondaryLabelColor;
    footer.frame = NSMakeRect(16, 6, 160, 18);
    [content addSubview:footer];
    window.initialFirstResponder = list;
    [window center];
    [window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [self resume];
}

- (void)sizeHeaders:(NSNotification *)note {
    NSView *clip = note.object;
    [headers[0].superview setFrameSize:NSMakeSize(NSWidth(clip.bounds), 68)];
}

- (void)resume {
    if (timer || window.miniaturized || NSApp.hidden) return;
    if (monitor) free_monitor(monitor);
    table = (Table){0};
    monitor = new_monitor();
    network = [Network new];
    [self refresh:nil];
    [network poll:^(NSDictionary *bytes) {}];
    timer = [NSTimer scheduledTimerWithTimeInterval:1 target:self selector:@selector(tick:) userInfo:nil repeats:YES];
    timer.tolerance = 0.05;
}

- (void)pause {
    [timer invalidate];
    timer = nil;
    network = nil;
}

- (void)windowDidMiniaturize:(NSNotification *)note { [self pause]; }
- (void)windowDidDeminiaturize:(NSNotification *)note { [self resume]; }
- (void)applicationDidHide:(NSNotification *)note { [self pause]; }
- (void)applicationDidUnhide:(NSNotification *)note { [self resume]; }
- (void)applicationWillTerminate:(NSNotification *)note {
    [self pause];
    if (monitor) free_monitor(monitor);
}
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)app { return YES; }

- (void)tick:(NSTimer *)timer {
    if (network) [network poll:^(NSDictionary *bytes) { [self refresh:bytes]; }];
    else [self refresh:nil];
}

- (void)refresh:(NSDictionary<NSNumber *, NSNumber *> *)bytes {
    NSArray<NSRunningApplication *> *running = NSWorkspace.sharedWorkspace.runningApplications;
    NSMutableDictionary *leaders = [NSMutableDictionary dictionary];
    targets = [NSMutableDictionary dictionary];
    App apps[running.count + 1];
    size_t count = 0;
    for (NSRunningApplication *app in running) {
        if (app.activationPolicy != NSApplicationActivationPolicyRegular || app.terminated || app.processIdentifier <= 0) continue;
        NSString *name = app.localizedName ?: app.executableURL.lastPathComponent ?: @"Unknown app";
        NSNumber *pid = @(app.processIdentifier);
        id key = app.bundleIdentifier ?: pid;
        NSNumber *main = leaders[key] ?: pid;
        leaders[key] = main;
        if (!targets[main]) targets[main] = [NSMutableArray array];
        [targets[main] addObject:app];
        apps[count++] = (App){pid.intValue, main.intValue, name.UTF8String};
    }
    pid_t selection = [self selectedPID];
    Transfer transfers[bytes.count + 1];
    size_t length = 0;
    for (NSNumber *pid in bytes) transfers[length++] = (Transfer){pid.intValue, bytes[pid].unsignedLongLongValue};
    take_sample(monitor, readHost(), apps, count, bytes ? transfers : NULL, length);
    [self displayRows:selection];
    thermal.stringValue = sensors.readings;
}

- (pid_t)selectedPID {
    NSInteger i = list.selectedRow;
    return (NSUInteger)i < table.count ? table.rows[i].pid : INT_MIN;
}

- (void)displayRows:(pid_t)selection {
    table = sorted_table(monitor, sortColumn, ascending, expanded);
    for (NSInteger i = 0; i < 5; i++) {
        Heading *header = headers[i];
        NSString *total = i ? reading(table.totals[i - 1], i) : @"";
        NSInteger direction = i == sortColumn ? (ascending ? 1 : -1) : 0;
        if (header.direction == direction && [total isEqualToString:header.total]) continue;
        header.total = total;
        header.direction = direction;
        NSString *order = header.direction ? (ascending ? @", ascending" : @", descending") : @"";
        header.accessibilityLabel = [NSString stringWithFormat:@"%@ %@%@", titles[i], i ? header.total : @"", order];
        header.needsDisplay = YES;
    }
    if (list.numberOfRows != table.count) {
        [list reloadData];
    } else {
        [list enumerateAvailableRowViewsUsingBlock:^(NSTableRowView *row, NSInteger index) {
            for (NSInteger i = 0; i < 5; i++) {
                [self updateCell:[row viewAtColumn:i] column:i item:self->table.rows[index]];
            }
        }];
    }
    NSString *count = [NSString stringWithFormat:@"%zu %@", table.apps, table.apps == 1 ? @"app" : @"apps"];
    if (![footer.stringValue isEqualToString:count]) footer.stringValue = count;
    if (selection == self.selectedPID) return;
    for (size_t i = 0; i < table.count; i++) {
        if (table.rows[i].pid == selection) {
            [list selectRowIndexes:[NSIndexSet indexSetWithIndex:i] byExtendingSelection:NO];
            return;
        }
    }
    [list deselectAll:nil];
}

- (void)sort:(NSButton *)sender {
    ascending = sortColumn == sender.tag ? !ascending : sender.tag == 0;
    sortColumn = sender.tag;
    [self displayRows:self.selectedPID];
    [list scrollRowToVisible:0];
}

- (void)clicked:(id)sender {
    if ((NSUInteger)list.clickedRow < table.count && table.rows[list.clickedRow].pid == 0) [self toggle:nil];
}

- (void)toggle:(id)sender {
    expanded = !expanded;
    [self displayRows:INT_MIN];
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)view { return table.count; }

- (NSTableRowView *)tableView:(NSTableView *)view rowViewForRow:(NSInteger)row {
    Stripe *stripe = [view makeViewWithIdentifier:@"stripe" owner:self];
    if (!stripe) {
        stripe = [Stripe new];
        stripe.identifier = @"stripe";
    }
    stripe.shaded = row % 2;
    return stripe;
}

- (NSView *)tableView:(NSTableView *)view viewForTableColumn:(NSTableColumn *)column row:(NSInteger)index {
    NSInteger i = [view.tableColumns indexOfObjectIdenticalTo:column];
    NSString *identifier = i ? @"metric" : @"name";
    NSTableCellView *cell = [view makeViewWithIdentifier:identifier owner:self];
    if (!cell) {
        cell = [[NSTableCellView alloc] initWithFrame:NSMakeRect(0, 0, column.width, 34)];
        cell.identifier = identifier;
        NSTextField *label = [NSTextField labelWithString:@""];
        label.alignment = i ? NSTextAlignmentRight : NSTextAlignmentLeft;
        label.lineBreakMode = NSLineBreakByTruncatingTail;
        label.autoresizingMask = NSViewWidthSizable;
        [cell addSubview:label];
        cell.textField = label;
        if (i) {
            label.font = [NSFont monospacedDigitSystemFontOfSize:13 weight:NSFontWeightRegular];
            label.frame = NSMakeRect(0, 7, column.width - padding + 2, 19);
        } else {
            NSButton *arrow = [NSButton buttonWithTitle:@"" target:self action:@selector(toggle:)];
            arrow.bezelStyle = NSBezelStyleDisclosure;
            [arrow setButtonType:NSButtonTypeOnOff];
            arrow.frame = NSMakeRect(12, 6, 22, 22);
            arrow.accessibilityLabel = @"System & background processes";
            [cell addSubview:arrow];
        }
    }
    [self updateCell:cell column:i item:table.rows[index]];
    return cell;
}

- (void)updateCell:(NSTableCellView *)cell column:(NSInteger)i item:(Row)item {
    NSTextField *label = cell.textField;
    if (!i) {
        NSButton *arrow = cell.subviews.lastObject;
        arrow.hidden = item.pid != 0;
        if (!arrow.hidden) arrow.state = expanded;
        CGFloat left = item.pid < 0 ? padding + 32 : padding + 13;
        label.frame = NSMakeRect(left, 7, NSWidth(cell.bounds) - left - 4, 19);
        label.font = [NSFont systemFontOfSize:item.pid < 0 ? 12 : 13];
    }
    NSColor *color = item.pid < 0 ? NSColor.secondaryLabelColor : NSColor.labelColor;
    if (label.textColor != color) label.textColor = color;
    NSString *text = i ? reading(item.values[i - 1], i) : @(item.name);
    if ([text isEqualToString:label.stringValue]) return;
    label.stringValue = text;
    cell.toolTip = i && !isfinite(item.values[i - 1]) ? @"No reading available" : nil;
}

- (void)menuNeedsUpdate:(NSMenu *)menu {
    [menu removeAllItems];
    if ((NSUInteger)list.clickedRow >= table.count) return;
    Row item = table.rows[list.clickedRow];
    NSArray<NSRunningApplication *> *apps = targets[@(item.pid)];
    if (!apps.count || [apps.firstObject.bundleIdentifier isEqualToString:@"com.apple.finder"]) return;
    NSMenuItem *quit = [menu addItemWithTitle:[@"Quit " stringByAppendingString:@(item.name)] action:@selector(quitApp:) keyEquivalent:@""];
    quit.target = self;
    quit.representedObject = apps;
}

- (void)quitApp:(NSMenuItem *)sender {
    for (NSRunningApplication *app in sender.representedObject) {
        if ([app isEqual:NSRunningApplication.currentApplication]) [NSApp terminate:nil];
        else if (!app.terminated && ![app terminate]) NSBeep();
    }
}
@end

int main(void) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        Activity *delegate = [Activity new];
        app.delegate = delegate;
        [app run];
    }
    return 0;
}
