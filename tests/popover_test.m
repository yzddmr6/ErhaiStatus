// SPDX-License-Identifier: BSD-2-Clause-Patent
#import "StatusPopoverView.h"
#import "StatusFormat.h"
#import "Supply.h"
#include <assert.h>

// Preferences come from the registration domain only, so a run writes nothing to the user's defaults.
static ErhaiPrefStore *store(BOOL expanded, BOOL compute) {
    return [[ErhaiPrefStore alloc] initWithProfileDefaults:@{
        @"ShowPanelCompute": @(compute),
        @"ShowPanelNetwork": @YES,
        @"ShowPanelPower": @YES,
        @"ShowPanelBootSwitch": @YES,
        @"ExpandAllDetails": @(expanded),
    }];
}

// The panel as the profile given with -ProfilePath configures it, with that device's facts in place of this Mac's.
static ErhaiPanelModel *model(ErhaiProfile *profile, ErhaiPrefStore *prefs) {
    ErhaiMetricsCollector *metrics = [[ErhaiMetricsCollector alloc] initWithProfile:profile];
    ErhaiPanelModel *m = [ErhaiPanelModel modelWithProfile:profile metrics:metrics
                                                  controls:ErhaiMakeControls(profile, prefs)];
    m.deviceName = @"Tablet Pro";
    m.macOSLabel = @"macOS 27.2.1";
    m.platformVersion = @"0.14.0";
    m.platformCommit = @"abc1234def";
    m.author = @"author";
    m.kernelRelease = @"25.0.0";
    return m;
}

static ErhaiStatusPopoverController *panel(ErhaiProfile *profile, BOOL expanded) {
    ErhaiPrefStore *prefs = store(expanded, YES);
    ErhaiStatusPopoverController *c = [[ErhaiStatusPopoverController alloc] initWithModel:model(profile, prefs)
                                                                                    store:prefs];
    (void)c.view;
    NSMutableArray *targets = [NSMutableArray array];
    for (ErhaiBootTarget *t in profile.bootSwitch.targets) if (t.button) [targets addObject:t];
    [c updateBootTargets:targets pendingLabel:nil];
    return c;
}

static void feed(ErhaiStatusPopoverController *c, double totalGiB, double swapGiB, int pressure) {
    const uint64_t gib = 1ULL << 30;
    double history[kErhaiSparklineCap] = { 10, 20, 15, 30, 25, 23 };
    ErhaiCpuSample cpu = { .valid = YES, .totalPercent = 23, .userPercent = 15, .systemPercent = 8 };
    uint64_t total = (uint64_t)(totalGiB * gib);
    ErhaiMemSample mem = { .valid = YES, .totalBytes = total, .usedBytes = total / 1000 * 999,
                           .appBytes = total / 10 * 7, .wiredBytes = total / 10 * 2, .compressedBytes = total / 10,
                           .usedPercent = 99.9 };
    ErhaiPanelDetails d = { .available = ErhaiAvailableClusterFreq | ErhaiAvailableCpuTemp | ErhaiAvailableSpeedLimit |
                                         ErhaiAvailableGpuFreq,
                            .clusterCount = 2, .cpuTempValid = YES, .cpuTempC = 45, .speedLimitValid = YES,
                            .speedLimitPct = 100, .loadValid = YES, .load = { 11.5, 1.2, 0.9 }, .swapValid = YES,
                            .swapUsedBytes = (uint64_t)(swapGiB * gib), .pressureValid = YES,
                            .pressureLevel = pressure, .addressInterface = "en10", .address = "192.168.177.200",
                            .gpuIrqActive = YES, .gpuTempValid = YES, .gpuTempC = 105, .skinTempValid = YES,
                            .skinTempC = 55, .gpuFreqValid = YES, .gpuMaxMhz = 1100, .gpuLimitMhz = 900,
                            .displayValid = YES, .displayWidthPx = 2800, .displayHeightPx = 2000,
                            .displayRefreshHz = 144, .brightnessValid = YES, .brightnessPct = 100,
                            .storageValid = YES, .storageTotalBytes = 1907 * gib, .storageUsedBytes = 1000 * gib,
                            .uptimeSeconds = 99 * 86400 + 23 * 3600 };
    d.clusters[0] = (ErhaiClusterInfo){ .cores = 2, .freqValid = YES, .mhz = 4320, .limitMhz = 4320 };
    d.clusters[1] = (ErhaiClusterInfo){ .cores = 6, .freqValid = YES, .mhz = 3532.8, .limitMhz = 3532.8 };
    ErhaiNetSample net = { .valid = YES, .activeLink = YES, .primaryKind = ErhaiNetLinkWiFi, .primaryInterface = "en0",
                           .rxBytesPerSec = 1258291, .txBytesPerSec = 30720, .totalRxPackets = 123456789,
                           .totalTxPackets = 98765432, .totalErrors = 12345 };
    ErhaiPowerSample p = { .valid = YES, .batteryInstalled = YES, .online = YES, .charging = YES, .percent = 76,
                           .temperatureC = 32, .temperatureValid = YES, .timeToFullMin = 125,
                           .adapterDescription = "PD 3.0 USB-C Power Adapter", .healthValid = YES, .healthPct = 100,
                           .cyclesValid = YES, .cycleCount = 1500, .inputMv = 11000, .inputMa = 5900,
                           .inputW = 65, .loadW = 15, .batteryW = 50, .fastCharging = YES };
    [c updateWithCpu:cpu cpuSparkline:history cpuCount:6 memory:mem details:d network:net rxSparkline:history
         txSparkline:history netCount:6 power:p thermalState:NSProcessInfoThermalStateCritical];
}

static unsigned truncated(NSView *view) {
    unsigned n = 0;
    for (NSView *sub in view.subviews) {
        if (sub.hidden) continue;
        if ([sub isKindOfClass:[NSTextField class]]) {
            NSTextField *f = (NSTextField *)sub;
            CGFloat need = [f.cell cellSizeForBounds:NSMakeRect(0, 0, CGFLOAT_MAX, f.frame.size.height)].width;
            if (need > f.frame.size.width + 0.5) {
                fprintf(stderr, "truncated: \"%s\" needs %.1f, has %.1f\n", f.stringValue.UTF8String, need,
                        f.frame.size.width);
                ++n;
            }
        }
        n += truncated(sub);
    }
    return n;
}

// Memory of 8 to 128 GiB nearly full, swap up to tens of GiB, every pressure level: no text may be cut off.
static void testNothingTruncated(ErhaiProfile *profile) {
    ErhaiStatusPopoverController *c = panel(profile, YES);
    const double totals[] = { 8, 16, 24, 64, 128 };
    const double swaps[] = { 0, 0.1, 9.96, 45.5, 99.4 };
    const int pressures[] = { 1, 2, 4 };
    unsigned failures = 0;
    for (unsigned t = 0; t < 5; ++t) {
        for (unsigned w = 0; w < 5; ++w) {
            for (unsigned p = 0; p < 3; ++p) {
                feed(c, totals[t], swaps[w], pressures[p]);
                failures += truncated(c.view);
            }
        }
    }
    assert(failures == 0);
}

static void assertInside(NSView *view, NSView *parent) {
    assert(NSContainsRect(parent.bounds, view.frame));
}

// Exercise both layouts without querying or changing the host's charge controls.
@interface TestSupply : ErhaiSupply
@property (nonatomic) BOOL available;
@property (nonatomic) SupplyReading reading;
@end

@implementation TestSupply
- (BOOL)read:(SupplyReading *)r {
    *r = self.reading;
    return self.available;
}
@end

static void testSupply(ErhaiProfile *profile) {
    for (int expanded = 0; expanded <= 1; ++expanded) {
        ErhaiStatusPopoverController *c = panel(profile, expanded);
        TestSupply *supply = [TestSupply new];
        [c setValue:supply forKey:@"supply"];
        NSButton *button = [c valueForKey:@"supplyButton"];
        NSView *card = [c valueForKey:@"powerCard"];
        feed(c, 16, 0, 1);
        assert(button.hidden);
        CGFloat original = NSHeight(card.frame);
        supply.available = YES;
        supply.reading = (SupplyReading){ .online = true, .limit = 75, .held = true };
        feed(c, 16, 0, 1);
        assert(!button.hidden && NSHeight(card.frame) > original);
        assertInside(button, card);
        assert([button.title hasPrefix:L(@"supply.held")]);
        supply.reading = (SupplyReading){ .online = true, .bypass = true };
        feed(c, 16, 0, 1);
        assert([button.title hasPrefix:L(@"supply.active")]);
        supply.reading = (SupplyReading){ .requested = true, .suspended = true };
        feed(c, 16, 0, 1);
        assert([button.title hasPrefix:L(@"supply.battery")]);
        supply.available = NO;
        feed(c, 16, 0, 1);
        assert(button.hidden && NSHeight(card.frame) == original);
    }
}

// The visible rows of a card's details stack 17 points apart inside the card.
static void assertRows(NSView *list, NSView *card) {
    if (list.hidden) return;
    assert(NSMaxY(list.frame) <= NSHeight(card.frame));
    NSRect previous = NSZeroRect;
    for (NSView *row in list.subviews) {
        if (row.hidden || ![row isKindOfClass:[NSTextField class]]) continue;
        assertInside(row, list);
        if (!NSIsEmptyRect(previous) && NSMinY(row.frame) != NSMinY(previous)) {
            assert(NSMinY(row.frame) == NSMinY(previous) + 17.0);
        }
        previous = row.frame;
    }
}

// The cards stack 8 points apart across the full width in the order of the panel, the popover fits them, every row
// and button stays inside its card, and the header's pills follow its labels.
static void testLayout(ErhaiProfile *profile) {
    CGFloat collapsedPower = 0;
    for (int expanded = 0; expanded < 2; ++expanded) {
        ErhaiStatusPopoverController *c = panel(profile, expanded);
        feed(c, 16, 0, 1);
        NSMutableArray<NSString *> *order = [@[@"computeRow", @"netCard", @"powerCard", @"hwCard", @"expandToggleBtn",
                                               @"controlsCard", @"switchCard"] mutableCopy];
        if (!expanded) [order removeObject:@"hwCard"];
        CGFloat y = 0.0;
        for (NSString *name in order) {
            NSView *card = [c valueForKey:name];
            assert(!card.hidden && NSMinX(card.frame) == 0.0 && NSWidth(card.frame) == 336.0);
            assert(NSMinY(card.frame) == (y > 0.0 ? y + 8.0 : 0.0));
            y = NSMaxY(card.frame);
        }
        assert(((NSView *)[c valueForKey:@"hwCard"]).hidden == !expanded);
        assert(NSHeight(((NSView *)[c valueForKey:@"dashboardGroup"]).frame) == y);
        assert(c.preferredContentSize.height == 60.0 + y + 12.0);

        NSView *cpu = [c valueForKey:@"cpuCard"], *mem = [c valueForKey:@"memCard"];
        assert(NSEqualSizes(cpu.frame.size, mem.frame.size) && NSMinX(mem.frame) == NSMaxX(cpu.frame) + 8.0);
        assert(NSHeight(cpu.frame) == NSHeight(((NSView *)[c valueForKey:@"computeRow"]).frame));
        NSView *power = [c valueForKey:@"powerCard"];
        if (!expanded) collapsedPower = NSHeight(power.frame);
        else assert(NSHeight(power.frame) > collapsedPower);
        for (NSArray *pair in @[@[@"cpuDetail", @"cpuCard"], @[@"memDetail", @"memCard"], @[@"netDetail", @"netCard"],
                                @[@"powerDetail", @"powerCard"], @[@"hwDetail", @"hwCard"]]) {
            NSView *list = [c valueForKey:pair[0]], *card = [c valueForKey:pair[1]];
            if (card.hidden) continue;
            assert(list.hidden == !expanded);
            assertRows(list, card);
        }
        for (NSString *name in @[@"controlsCard", @"switchCard"]) {
            NSView *card = [c valueForKey:name];
            for (NSView *button in card.subviews) {
                if (!button.hidden) assertInside(button, card);
            }
        }

        NSView *title = [c valueForKey:@"titleLabel"], *version = [c valueForKey:@"versionPill"];
        NSView *os = [c valueForKey:@"macOSField"], *author = [c valueForKey:@"authorPill"];
        NSView *more = [c valueForKey:@"moreBtn"];
        assert(NSMinX(version.frame) > NSMaxX(title.frame) && NSMaxX(version.frame) < NSMinX(more.frame));
        assert(NSMinX(author.frame) > NSMaxX(os.frame) && NSMaxX(author.frame) < NSMinX(more.frame));
    }
}

@interface FakeLevelControl : ErhaiControl
@property (nonatomic) NSInteger level;
@end

@implementation FakeLevelControl
@synthesize level = _level;
- (NSString *)identifier { return @"lamp"; }   // beside the profile's own torch
- (NSString *)label { return @"Flashlight"; }
- (NSString *)symbol { return @"flashlight.on.fill"; }
- (NSArray<NSNumber *> *)levels { return @[@100, @300, @600, @1000]; }
- (ErhaiControlState)state { return _level > 0 ? ErhaiControlOn : ErhaiControlOff; }
- (void)turnOnAtLevel:(NSInteger)level { _level = level; }
@end

static NSSegmentedControl *segments(NSView *view) {
    if (view.hidden) return nil;
    if ([view isKindOfClass:[NSSegmentedControl class]]) return (NSSegmentedControl *)view;
    for (NSView *sub in view.subviews) {
        NSSegmentedControl *found = segments(sub);
        if (found) return found;
    }
    return nil;
}

// The levels show only while the control is on and grow the card by their row; the selection follows the level the
// device reports, and is empty at a level that is not offered.
static void testLevels(ErhaiProfile *profile) {
    FakeLevelControl *torch = [[FakeLevelControl alloc] init];
    ErhaiPrefStore *prefs = store(NO, YES);
    ErhaiPanelModel *m = model(profile, prefs);
    m.controls = [m.controls arrayByAddingObject:torch];
    ErhaiStatusPopoverController *c = [[ErhaiStatusPopoverController alloc] initWithModel:m store:prefs];
    (void)c.view;
    NSView *card = [c valueForKey:@"controlsCard"];
    CGFloat off = NSHeight(card.frame);
    assert(!segments(card));

    torch.level = 600;
    [c updateControls];
    NSSegmentedControl *choice = segments(card);
    assert(choice && choice.segmentCount == 4 && choice.selectedSegment == 2);
    assert(NSHeight(card.frame) > off && truncated(card) == 0);
    for (NSView *view in card.subviews) if (!view.hidden) assertInside(view, card);

    torch.level = 500;
    [c updateControls];
    assert(choice.selectedSegment == -1);

    choice.selectedSegment = 0;
    [NSApp sendAction:choice.action to:choice.target from:choice];
    assert(torch.level == 100);

    torch.level = 0;
    [c updateControls];
    assert(!segments(card) && NSHeight(card.frame) == off);
}

// Low logical screen heights (e.g. visibleFrame 840 pt in Issue #4) cap the popover height, keep the header
// pinned above the scroll view, preserve/clamp scroll position across real relayouts, and disable scrolling once content fits.
static void testMaxHeightAndScroll(ErhaiProfile *profile) {
    assert(ErhaiPopoverMaxHeightForVisibleHeight(0.0) == 0.0);
    assert(ErhaiPopoverMaxHeightForVisibleHeight(-100.0) == 0.0);
    assert(ErhaiPopoverMaxHeightForVisibleHeight(NAN) == 0.0);
    assert(ErhaiPopoverMaxHeightForVisibleHeight(INFINITY) == 0.0);
    assert(ErhaiPopoverMaxHeightForVisibleHeight(0.5) == 0.0);
    assert(ErhaiPopoverMaxHeightForVisibleHeight(840.0) == 792.0);
    assert(ErhaiPopoverMaxHeightForVisibleHeight(960.0) == 912.0);
    assert(ErhaiPopoverMaxHeightForVisibleHeight(160.0) == 160.0);
    assert(ErhaiPopoverMaxHeightForVisibleHeight(200.0) == 180.0);

    FakeLevelControl *torch = [[FakeLevelControl alloc] init];
    torch.level = 600;
    ErhaiPrefStore *prefs = store(YES, YES);
    ErhaiPanelModel *m = model(profile, prefs);
    m.controls = [m.controls arrayByAddingObject:torch];
    ErhaiStatusPopoverController *c = [[ErhaiStatusPopoverController alloc] initWithModel:m store:prefs];
    NSPopover *popover = [[NSPopover alloc] init];
    popover.contentViewController = c;
    c.owningPopover = popover;
    NSView *root = c.view;
    feed(c, 16, 0, 1);

    CGFloat fullHeight = c.preferredContentSize.height;
    assert(fullHeight > 840.0);
    NSScrollView *scroll = [c valueForKey:@"bodyScrollView"];
    NSView *doc = scroll.documentView;
    NSView *header = [c valueForKey:@"headerRow"];
    NSView *container = [c valueForKey:@"container"];
    assert(header.superview == container && !scroll.hasVerticalScroller);

    // Non-zero NSPopover-assigned origin on root view must stay untouched when maxContentHeight resizes popover.
    [root setFrameOrigin:NSMakePoint(13.0, 9.0)];
    NSRect beforeCap = root.frame;
    CGFloat maxH = ErhaiPopoverMaxHeightForVisibleHeight(840.0);
    assert(maxH == 792.0);
    c.maxContentHeight = maxH;
    assert(c.preferredContentSize.height == maxH);
    assert(popover.contentSize.height == maxH);
    assert(NSEqualPoints(root.frame.origin, beforeCap.origin));
    assert(NSEqualSizes(root.frame.size, beforeCap.size));
    assert(header.superview == container && NSMinY(header.frame) == 12.0);
    assert(scroll.hasVerticalScroller);
    assert(NSEqualRects(scroll.frame, NSMakeRect(0.0, 60.0, 360.0, maxH - 60.0)));
    assert(NSHeight(doc.frame) == fullHeight - 60.0);
    assert(truncated(c.view) == 0);

    // Trigger a real relayout while scrolled: torch on -> off shrinks docH by one level row (32 pt),
    // keeping an in-range offset intact and clamping a bottom offset to the new maxScrollY.
    [scroll.contentView scrollToPoint:NSMakePoint(0.0, 40.0)];
    [scroll reflectScrolledClipView:scroll.contentView];
    torch.level = 0;
    [c updateControls];
    CGFloat docAfterShrink = NSHeight(doc.frame);
    assert(docAfterShrink < fullHeight - 60.0);
    assert(fabs(scroll.contentView.bounds.origin.y - 40.0) < 0.5);

    torch.level = 600;
    [c updateControls];
    CGFloat maxScrollWithRow = MAX(0.0, NSHeight(doc.frame) - NSHeight(scroll.frame));
    assert(maxScrollWithRow > 32.0);
    [scroll.contentView scrollToPoint:NSMakePoint(0.0, maxScrollWithRow)];
    [scroll reflectScrolledClipView:scroll.contentView];
    torch.level = 0;
    [c updateControls];
    CGFloat maxScrollWithoutRow = MAX(0.0, NSHeight(doc.frame) - NSHeight(scroll.frame));
    assert(maxScrollWithoutRow < maxScrollWithRow);
    assert(fabs(scroll.contentView.bounds.origin.y - maxScrollWithoutRow) < 0.5);

    // Customize mode resets scroll to the top and scrolls when capped shorter than its height.
    c.customizeMode = YES;
    assert(fabs(scroll.contentView.bounds.origin.y) == 0.0);
    c.maxContentHeight = 400.0;
    assert(scroll.hasVerticalScroller && c.preferredContentSize.height == 400.0);
    c.customizeMode = NO;

    // updateMaxHeightForScreen:nil clears maxContentHeight back to 0 (unconstrained).
    [c updateMaxHeightForScreen:nil];
    assert(c.maxContentHeight == 0.0 && !scroll.hasVerticalScroller);
    assert(scroll.contentView.bounds.origin.y == 0.0);

    // INFINITY / NAN clamp to 0 without sticking.
    c.maxContentHeight = INFINITY;
    assert(c.maxContentHeight == 0.0);
    c.maxContentHeight = NAN;
    assert(c.maxContentHeight == 0.0);

    // Standalone controller (owningPopover == nil) resizes its effect view directly.
    ErhaiStatusPopoverController *standalone = [[ErhaiStatusPopoverController alloc] initWithModel:m store:prefs];
    (void)standalone.view;
    feed(standalone, 16, 0, 1);
    standalone.maxContentHeight = 400.0;
    assert(standalone.preferredContentSize.height == 400.0);
    assert(NSHeight(standalone.view.frame) == 400.0);
    standalone.maxContentHeight = 0.0;
    assert(NSHeight(standalone.view.frame) == standalone.preferredContentSize.height);
    assert(standalone.snapshotPNG.length > 0);
}

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        // Run with -ProfilePath naming a profile with a boot switch and controls, and the localizations beside the binary.
        assert(![NSLocalizedString(@"panel.cpu.title", nil) isEqualToString:@"panel.cpu.title"]);
        ErhaiProfile *profile = [ErhaiProfile load];
        assert(profile.bootSwitch && profile.controls.count == 2);
        assert([profile.controls[1].levels isEqual:(@[@100, @300, @600, @1000])]);

        ErhaiPrefStore *prefs = store(NO, YES);
        ErhaiStatusPopoverController *controller = [[ErhaiStatusPopoverController alloc]
            initWithModel:model(profile, prefs) store:prefs];
        NSView *root = controller.view;
        NSView *container = root.subviews.firstObject;
        NSSize dashboard = root.frame.size;
        controller.customizeMode = YES;

        // Stand in for the origin assigned by NSPopover after the mode switch.
        [root setFrameOrigin:NSMakePoint(13, 9)];
        NSRect customize = root.frame;
        assert(!NSEqualSizes(customize.size, dashboard));
        [controller prefsChanged];
        assert(NSEqualRects(root.frame, customize));
        assert(NSEqualRects(container.frame, root.bounds));

        controller.customizeMode = NO;
        assert(NSEqualSizes(root.frame.size, dashboard));
        assert(NSEqualPoints(root.frame.origin, customize.origin));
        assert(NSEqualRects(container.frame, root.bounds));

        // When hosted in an NSPopover, relayout must drive NSPopover.contentSize without
        // mutating the content view frame directly (which prevents NSPopover from growing
        // its window when expanding details and clips the top).
        NSPopover *popover = [[NSPopover alloc] init];
        ErhaiStatusPopoverController *hosted = [[ErhaiStatusPopoverController alloc] initWithModel:model(profile, prefs)
                                                                                             store:prefs];
        popover.contentViewController = hosted;
        hosted.owningPopover = popover;
        NSView *hostedRoot = hosted.view;
        NSSize collapsed = hosted.preferredContentSize;
        assert(NSEqualSizes(popover.contentSize, collapsed));
        [hostedRoot setFrameOrigin:NSMakePoint(13, 9)];
        NSRect beforeExpand = hostedRoot.frame;
        hosted.expanded = YES;
        assert(hosted.preferredContentSize.height > collapsed.height);
        assert(NSEqualSizes(popover.contentSize, hosted.preferredContentSize));
        assert(NSEqualPoints(hostedRoot.frame.origin, beforeExpand.origin));
        assert(NSEqualSizes(hostedRoot.frame.size, beforeExpand.size));

        testNothingTruncated(profile);
        testLayout(profile);
        testSupply(profile);
        testLevels(profile);
        testMaxHeightAndScroll(profile);
    }
    return 0;
}
