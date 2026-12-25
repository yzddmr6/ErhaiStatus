// SPDX-License-Identifier: BSD-2-Clause-Patent
#import "StatusPopoverView.h"
#import "StatusFormat.h"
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

static ErhaiProfile *loadTempProfile(NSString *body) {
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:
                      [NSString stringWithFormat:@"erhaistatus-test-%@.json5", NSUUID.UUID.UUIDString]];
    NSError *err = nil;
    assert([body writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&err]);
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSDictionary *saved = [defaults volatileDomainForName:NSArgumentDomain];
    NSMutableDictionary *args = saved ? [saved mutableCopy] : [NSMutableDictionary dictionary];
    args[@"ProfilePath"] = path;
    [defaults setVolatileDomain:args forName:NSArgumentDomain];
    ErhaiProfile *profile = [ErhaiProfile load];
    if (saved) [defaults setVolatileDomain:saved forName:NSArgumentDomain];
    else [defaults removeVolatileDomainForName:NSArgumentDomain];
    [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
    return profile;
}

static void testLevelProfileValidationAndAbsentService(void) {
    NSArray<NSString *> *invalid = @[
        @"[true, 500]",
        @"[false, 500]",
        @"[100.5, 500]",
        @"[100.0, 500]",
        @"[1e2, 500]",
        @"[-100, 500]",
        @"[0, 500]",
        @"[500, 500]",
        @"[500, 200]",
        @"[\"500\"]",
        @"[null]",
        @"[2147483648]",
        @"[18446744073709551617]",
        @"[]",
    ];
    for (NSString *levels in invalid) {
        // Include a valid sentinel control so a JSON5 parse failure cannot masquerade as rejection.
        NSString *json = [NSString stringWithFormat:
            @"{ schema: 1, controls: ["
             "{ id: \"ok\", kind: \"preference-toggle\", label: \"Ok\", symbol: \"circle\", domain: \"org.erhai.test\", key: \"k\" },"
             "{ id: \"bad\", kind: \"iokit-level\", label: \"Bad\", symbol: \"sun.max\", "
             "iokit: \"ErhaiNoSuchServiceForTest\", set: \"Set\", level: \"Level\", levels: %@ }] }", levels];
        ErhaiProfile *p = loadTempProfile(json);
        assert(p.controls.count == 1 && [p.controls[0].identifier isEqualToString:@"ok"]);
    }

    NSString *boundsJson =
        @"{ schema: 1, controls: [{ id: \"bounds\", kind: \"iokit-level\", label: \"Bounds\", symbol: \"sun.max\", "
         "iokit: \"ErhaiNoSuchServiceForTest\", set: \"Set\", level: \"Level\", levels: [1, 2147483647] }] }";
    ErhaiProfile *bounds = loadTempProfile(boundsJson);
    assert(bounds.controls.count == 1 && [bounds.controls[0].levels isEqual:(@[@1, @2147483647])]);

    NSString *validJson =
        @"{ schema: 1, controls: [{ id: \"lamp\", kind: \"iokit-level\", label: \"Lamp\", symbol: \"sun.max\", "
         "iokit: \"ErhaiNoSuchServiceForTest\", set: \"Set\", level: \"Level\", levels: [200, 500, 800, 1000] }] }";
    ErhaiProfile *valid = loadTempProfile(validJson);
    assert(valid.controls.count == 1);
    assert([valid.controls[0].levels isEqual:(@[@200, @500, @800, @1000])]);

    ErhaiPrefStore *prefs = store(NO, YES);
    NSArray<ErhaiControl *> *controls = ErhaiMakeControls(valid, prefs);
    ErhaiControl *lamp = controls[0];
    assert([lamp.identifier isEqualToString:@"lamp"]);
    assert(lamp.level == 0 && lamp.state == ErhaiControlOff);
    [lamp refresh];
    [lamp turnOnAtLevel:500];
    assert([prefs levelOfControl:@"lamp"] == 0);
    [lamp toggle];
    assert(lamp.level == 0 && lamp.state == ErhaiControlOff);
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
        testLevels(profile);
        testLevelProfileValidationAndAbsentService();
    }
    return 0;
}
