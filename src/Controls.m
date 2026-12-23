// SPDX-License-Identifier: BSD-2-Clause-Patent
#import "Controls.h"
#import "StatusFormat.h"
#import <AppKit/AppKit.h>
#include <ApplicationServices/ApplicationServices.h>
#include <IOKit/IOMessage.h>
#include <IOKit/pwr_mgt/IOPMLib.h>
#include <notify.h>
#include <os/log.h>
#include <stdatomic.h>

static os_log_t controlLog(void) {
    static os_log_t log;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ log = os_log_create(NSBundle.mainBundle.bundleIdentifier.UTF8String ?: "", "controls"); });
    return log;
}

// Exported by CoreGraphics and IOKit without a header; Scroll Reverser and LinearMouse use the same calls.
typedef struct __IOHIDEvent *ErhaiHIDEventRef;
extern ErhaiHIDEventRef CGEventCopyIOHIDEvent(CGEventRef event);
extern uint64_t IOHIDEventGetSenderID(ErhaiHIDEventRef event);
extern double IOHIDEventGetFloatValue(ErhaiHIDEventRef event, uint32_t field);
extern void IOHIDEventSetFloatValue(ErhaiHIDEventRef event, uint32_t field, double value);
// kIOHIDEventFieldScrollX and Y: IOHIDEventFieldBase(kIOHIDEventTypeScroll = 6) | 0 and | 1.
#define HID_FIELD_SCROLL_X ((6u << 16) | 0u)
#define HID_FIELD_SCROLL_Y ((6u << 16) | 1u)

@interface ErhaiControl ()
@property (nonatomic, copy) NSString *identifier;
@property (nonatomic, copy) NSString *label;
@property (nonatomic, copy) NSString *symbol;
- (void)changed;
@end

@implementation ErhaiControl

- (ErhaiControlState)state {
    return ErhaiControlOff;
}

- (BOOL)available {
    return YES;
}

- (NSArray<ErhaiControlLevel *> *)levels {
    return @[];
}

- (NSInteger)selectedLevel {
    return 0;
}

- (NSInteger)reportedLevel {
    return 0;
}

- (NSString *)levelUnit {
    return @"";
}

- (void)toggle {
}

- (void)selectLevel:(NSInteger)level {
    (void)level;
}

- (void)refresh {
}

- (void)changed {
    if (self.onChange) self.onChange();
}

@end

#pragma mark - Preference toggle

@interface ErhaiPreferenceControl : ErhaiControl
@end

@implementation ErhaiPreferenceControl {
    ErhaiControlSpec *_spec;
    BOOL _value;
    int _token;
}

- (instancetype)initWithSpec:(ErhaiControlSpec *)spec {
    self = [super init];
    if (!self) return nil;
    _spec = spec;
    self.identifier = spec.identifier;
    self.label = spec.label;
    self.symbol = spec.symbol;
    _token = NOTIFY_TOKEN_INVALID;
    if (spec.notify) {
        __weak typeof(self) weakSelf = self;
        notify_register_dispatch(spec.notify.UTF8String, &_token, dispatch_get_main_queue(), ^(int token) {
            (void)token;
            [weakSelf refresh];
        });
    }
    [self read];
    return self;
}

- (void)dealloc {
    if (_token != NOTIFY_TOKEN_INVALID) notify_cancel(_token);
}

- (void)read {
    CFStringRef domain = (__bridge CFStringRef)_spec.domain;
    CFPreferencesAppSynchronize(domain);
    Boolean valid = false;
    BOOL stored = CFPreferencesGetAppBooleanValue((__bridge CFStringRef)_spec.key, domain, &valid) && valid;
    _value = stored != _spec.invert;
}

- (ErhaiControlState)state {
    return _value ? ErhaiControlOn : ErhaiControlOff;
}

- (void)refresh {
    [self read];
    [self changed];
}

- (void)toggle {
    [self read];
    BOOL stored = (!_value) != _spec.invert;
    CFStringRef domain = (__bridge CFStringRef)_spec.domain;
    CFPreferencesSetAppValue((__bridge CFStringRef)_spec.key, stored ? kCFBooleanTrue : kCFBooleanFalse, domain);
    CFPreferencesAppSynchronize(domain);
    if (_spec.notify) notify_post(_spec.notify.UTF8String);
    [self refresh];
}

@end

#pragma mark - IOKit level control

@interface ErhaiIOKitLevelControl : ErhaiControl
@end

static void iokitLevelMatched(void *refCon, io_iterator_t iterator);
static void iokitLevelInterest(void *refCon, io_service_t service, uint32_t messageType, void *messageArgument);

@implementation ErhaiIOKitLevelControl {
    ErhaiControlSpec *_spec;
    IONotificationPortRef _notifyPort;
    io_iterator_t _matchIter;
    io_object_t _interestNote;
    io_service_t _service;
    BOOL _lit;
    NSInteger _selectedLevel;
    NSInteger _reportedLevel;
}

- (instancetype)initWithSpec:(ErhaiControlSpec *)spec {
    self = [super init];
    if (!self) return nil;
    _spec = spec;
    self.identifier = spec.identifier;
    self.label = spec.label;
    self.symbol = spec.symbol;
    _selectedLevel = spec.defaultLevel;
    [self startWatching];
    return self;
}

- (void)dealloc {
    if (_interestNote) IOObjectRelease(_interestNote);
    if (_matchIter) IOObjectRelease(_matchIter);
    if (_service) IOObjectRelease(_service);
    if (_notifyPort) IONotificationPortDestroy(_notifyPort);
}

- (void)startWatching {
    _notifyPort = IONotificationPortCreate(kIOMainPortDefault);
    if (!_notifyPort) return;
    CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(_notifyPort), kCFRunLoopCommonModes);
    CFMutableDictionaryRef matching = IOServiceMatching(_spec.service.className.UTF8String);
    if (!matching ||
        IOServiceAddMatchingNotification(_notifyPort, kIOMatchedNotification, matching, iokitLevelMatched,
                                         (__bridge void *)self, &_matchIter) != kIOReturnSuccess) {
        IONotificationPortDestroy(_notifyPort);
        _notifyPort = NULL;
        return;
    }
    [self drainMatched:_matchIter];
}

- (void)drainMatched:(io_iterator_t)iterator {
    BOOL matched = NO;
    io_service_t svc;
    while ((svc = IOIteratorNext(iterator)) != IO_OBJECT_NULL) {
        if (_service) {
            IOObjectRelease(svc);
            continue;
        }
        _service = svc;
        if (_notifyPort) {
            io_object_t note = IO_OBJECT_NULL;
            if (IOServiceAddInterestNotification(_notifyPort, _service, kIOGeneralInterest, iokitLevelInterest,
                                                 (__bridge void *)self, &note) == kIOReturnSuccess) {
                _interestNote = note;
            }
        }
        [self readProperties];
        matched = YES;
    }
    if (matched) [self changed];
}

- (void)handleInterest:(uint32_t)messageType {
    if (messageType == kIOMessageServiceIsTerminated) {
        if (_interestNote) {
            IOObjectRelease(_interestNote);
            _interestNote = IO_OBJECT_NULL;
        }
        if (_service) {
            IOObjectRelease(_service);
            _service = IO_OBJECT_NULL;
        }
        _lit = NO;
        _reportedLevel = 0;
        [self changed];
        return;
    }
    if (messageType == kIOMessageServicePropertyChange) {
        [self readProperties];
        [self changed];
    }
}

- (void)readProperties {
    if (!_service) {
        _lit = NO;
        _reportedLevel = 0;
        return;
    }
    id litObj = ErhaiRegProperty(_service, _spec.litKey);
    int64_t litInt = 0;
    _lit = ErhaiRegInt(litObj, &litInt) && litInt != 0;
    id levelObj = ErhaiRegProperty(_service, _spec.levelKey);
    int64_t levelInt = 0;
    BOOL levelIsNum = [levelObj isKindOfClass:[NSNumber class]] &&
                      CFGetTypeID((__bridge CFTypeRef)levelObj) != CFBooleanGetTypeID();
    _reportedLevel = (levelIsNum && ErhaiRegInt(levelObj, &levelInt) && levelInt > 0) ? (NSInteger)levelInt : 0;
}

- (BOOL)available {
    return _service != IO_OBJECT_NULL;
}

- (ErhaiControlState)state {
    return (_service != IO_OBJECT_NULL && _lit) ? ErhaiControlOn : ErhaiControlOff;
}

- (NSArray<ErhaiControlLevel *> *)levels {
    return _spec.levels;
}

- (NSInteger)selectedLevel {
    return _selectedLevel;
}

- (NSInteger)reportedLevel {
    return _reportedLevel;
}

- (NSString *)levelUnit {
    return _spec.unit ?: @"";
}

- (BOOL)writeLevel:(NSInteger)level {
    if (!_service) return NO;
    NSDictionary *props = @{ _spec.setKey: @(level) };
    kern_return_t kr = IORegistryEntrySetCFProperties(_service, (__bridge CFDictionaryRef)props);
    if (kr != kIOReturnSuccess) {
        os_log_error(controlLog(), "iokit-level %{public}@ write %ld failed: 0x%x",
                     self.identifier, (long)level, kr);
        [self readProperties];
        [self changed];
        return NO;
    }
    [self readProperties];
    [self changed];
    return YES;
}

- (void)toggle {
    if (!_service) return;
    [self readProperties];
    [self writeLevel:_lit ? 0 : _selectedLevel];
}

- (void)selectLevel:(NSInteger)level {
    if (level <= 0) return;
    if (_service && _lit) {
        if ([self writeLevel:level]) {
            _selectedLevel = level;
            [self changed];
        }
        return;
    }
    _selectedLevel = level;
    [self changed];
}

- (void)refresh {
    if (!_service) return;
    BOOL oldLit = _lit;
    NSInteger oldReported = _reportedLevel;
    [self readProperties];
    if (_lit != oldLit || _reportedLevel != oldReported) [self changed];
}

@end

static void iokitLevelMatched(void *refCon, io_iterator_t iterator) {
    [(__bridge ErhaiIOKitLevelControl *)refCon drainMatched:iterator];
}

static void iokitLevelInterest(void *refCon, io_service_t service, uint32_t messageType, void *messageArgument) {
    (void)service;
    (void)messageArgument;
    [(__bridge ErhaiIOKitLevelControl *)refCon handleInterest:messageType];
}

#pragma mark - Keep awake

@interface ErhaiKeepAwakeControl : ErhaiControl
@end

@implementation ErhaiKeepAwakeControl {
    IOPMAssertionID _assertion;
}

- (instancetype)init {
    self = [super init];
    if (!self) return nil;
    self.identifier = @"keep-awake";
    self.label = L(@"control.keepAwake");
    self.symbol = @"cup.and.saucer";
    return self;
}

- (void)dealloc {
    if (_assertion) IOPMAssertionRelease(_assertion);
}

- (ErhaiControlState)state {
    return _assertion ? ErhaiControlOn : ErhaiControlOff;
}

- (void)toggle {
    if (_assertion) {
        IOPMAssertionRelease(_assertion);
        _assertion = 0;
    } else if (IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleDisplaySleep, kIOPMAssertionLevelOn,
                                           (__bridge CFStringRef)NSProcessInfo.processInfo.processName, &_assertion) != kIOReturnSuccess) {
        _assertion = 0;
    }
    [self changed];
}

@end

#pragma mark - Scroll direction

enum {
    kReverseMouse = 1u << 0,
    kReverseTrackpad = 1u << 1,
};

typedef NS_ENUM(uint8_t, ErhaiScrollDevice) {
    ErhaiScrollUnknown = 0,
    ErhaiScrollMouse,
    ErhaiScrollTrackpad,
};

typedef struct {
    uint64_t sender;
    ErhaiScrollDevice device;
} ErhaiSenderKind;

static _Atomic uint32_t gReverse;
static CFMachPortRef gTap;
// A tap once installed proves the permission, whether from the user or from the app's signature.
static BOOL gTapAllowed;
// Touched only on the tap's thread.
enum { kSenderCacheSize = 16 };
static ErhaiSenderKind gSenders[kSenderCacheSize];
static unsigned gSenderNext;

// The sender is the registry entry ID of the HID event service. Multitouch trackpads send from a child of their
// AppleMultitouchTrackpadHIDEventDriver; a service user space created is not in the registry.
static ErhaiScrollDevice deviceOfSender(uint64_t sender) {
    for (unsigned i = 0; i < kSenderCacheSize; ++i) {
        if (gSenders[i].sender == sender) return gSenders[i].device;
    }
    ErhaiScrollDevice device = ErhaiScrollUnknown;
    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(sender));
    if (svc) {
        BOOL trackpad = [ErhaiRegProperty(svc, @"HIDScrollAccelerationType") isEqual:@"HIDTrackpadScrollAcceleration"] ||
                        ErhaiRegConformsUpward(svc, "AppleMultitouchTrackpadHIDEventDriver");
        IOObjectRelease(svc);
        device = trackpad ? ErhaiScrollTrackpad : ErhaiScrollMouse;
    }
    gSenders[gSenderNext] = (ErhaiSenderKind){ sender, device };
    gSenderNext = (gSenderNext + 1) % kSenderCacheSize;
    return device;
}

static CGEventRef scrollTap(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *info) {
    (void)proxy;
    (void)info;
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        if (gTap) CGEventTapEnable(gTap, true);
        return event;
    }
    if (type != kCGEventScrollWheel) return event;
    uint32_t reverse = atomic_load_explicit(&gReverse, memory_order_relaxed);
    ErhaiHIDEventRef hid = CGEventCopyIOHIDEvent(event);
    ErhaiScrollDevice device = ErhaiScrollUnknown;
    if (hid) {
        uint64_t sender = IOHIDEventGetSenderID(hid);
        if (sender) device = deviceOfSender(sender);
    }
    if (device == ErhaiScrollUnknown) {
        BOOL continuous = CGEventGetIntegerValueField(event, kCGScrollWheelEventIsContinuous) != 0;
        BOOL phased = CGEventGetIntegerValueField(event, kCGScrollWheelEventScrollPhase) != 0 ||
                      CGEventGetIntegerValueField(event, kCGScrollWheelEventMomentumPhase) != 0;
        device = continuous && phased ? ErhaiScrollTrackpad : ErhaiScrollMouse;
    }
    if (reverse & (device == ErhaiScrollTrackpad ? kReverseTrackpad : kReverseMouse)) {
        int64_t d1 = CGEventGetIntegerValueField(event, kCGScrollWheelEventDeltaAxis1);
        int64_t d2 = CGEventGetIntegerValueField(event, kCGScrollWheelEventDeltaAxis2);
        double f1 = CGEventGetDoubleValueField(event, kCGScrollWheelEventFixedPtDeltaAxis1);
        double f2 = CGEventGetDoubleValueField(event, kCGScrollWheelEventFixedPtDeltaAxis2);
        int64_t p1 = CGEventGetIntegerValueField(event, kCGScrollWheelEventPointDeltaAxis1);
        int64_t p2 = CGEventGetIntegerValueField(event, kCGScrollWheelEventPointDeltaAxis2);
        // Setting a line delta recomputes the point and fixed-point deltas, so those go last (Scroll Reverser MouseTap.m).
        CGEventSetIntegerValueField(event, kCGScrollWheelEventDeltaAxis1, -d1);
        CGEventSetIntegerValueField(event, kCGScrollWheelEventDeltaAxis2, -d2);
        CGEventSetDoubleValueField(event, kCGScrollWheelEventFixedPtDeltaAxis1, -f1);
        CGEventSetDoubleValueField(event, kCGScrollWheelEventFixedPtDeltaAxis2, -f2);
        CGEventSetIntegerValueField(event, kCGScrollWheelEventPointDeltaAxis1, -p1);
        CGEventSetIntegerValueField(event, kCGScrollWheelEventPointDeltaAxis2, -p2);
        if (hid) {
            IOHIDEventSetFloatValue(hid, HID_FIELD_SCROLL_X, -IOHIDEventGetFloatValue(hid, HID_FIELD_SCROLL_X));
            IOHIDEventSetFloatValue(hid, HID_FIELD_SCROLL_Y, -IOHIDEventGetFloatValue(hid, HID_FIELD_SCROLL_Y));
        }
    }
    if (hid) CFRelease(hid);
    return event;
}

// A session tap on its own thread, so a busy main thread or a modal panel never slows scrolling for the whole system.
static BOOL installScrollTap(void) {
    if (gTap) return YES;
    CFMachPortRef port = CGEventTapCreate(kCGSessionEventTap, kCGHeadInsertEventTap, kCGEventTapOptionDefault,
                                          CGEventMaskBit(kCGEventScrollWheel), scrollTap, NULL);
    if (!port) return NO;
    gTapAllowed = YES;
    CFRunLoopSourceRef source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0);
    gTap = port;
    NSThread *thread = [[NSThread alloc] initWithBlock:^{
        CFRunLoopAddSource(CFRunLoopGetCurrent(), source, kCFRunLoopCommonModes);
        // Returns once removeScrollTap invalidates the port and the run loop has no source left.
        CFRunLoopRun();
        CFRelease(source);
    }];
    thread.name = @"scroll-tap";
    thread.qualityOfService = NSQualityOfServiceUserInteractive;
    [thread start];
    return YES;
}

static void removeScrollTap(void) {
    if (!gTap) return;
    CFMachPortRef port = gTap;
    gTap = NULL;
    CGEventTapEnable(port, false);
    CFMachPortInvalidate(port);
    CFRelease(port);
}

static NSString *const kTrustChanged = @"com.apple.accessibility.api";

@interface ErhaiScrollControl : ErhaiControl
@end

@implementation ErhaiScrollControl {
    uint32_t _bit;
    ErhaiFlag _flag;
    ErhaiPrefStore *_store;
    NSArray<ErhaiScrollControl *> *_siblings;
}

- (instancetype)initWithBit:(uint32_t)bit store:(ErhaiPrefStore *)store {
    self = [super init];
    if (!self) return nil;
    _bit = bit;
    _store = store;
    BOOL mouse = bit == kReverseMouse;
    _flag = mouse ? ErhaiFlagReverseMouse : ErhaiFlagReverseTrackpad;
    self.identifier = mouse ? @"reverse-mouse" : @"reverse-trackpad";
    self.label = L(mouse ? @"control.reverseMouse" : @"control.reverseTrackpad");
    self.symbol = mouse ? @"computermouse" : @"rectangle.and.hand.point.up.left";
    return self;
}

- (void)setSiblings:(NSArray<ErhaiScrollControl *> *)siblings {
    _siblings = siblings;
}

- (BOOL)wanted {
    return _store.prefs.flags[_flag];
}

// Installs the tap only while a direction is reversed. An app allowed or denied Accessibility posts kTrustChanged;
// the tap may then install.
- (void)apply {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSArray<ErhaiScrollControl *> *siblings = self->_siblings;
        [[NSDistributedNotificationCenter defaultCenter] addObserverForName:kTrustChanged object:nil queue:nil
                                                                 usingBlock:^(NSNotification *note) {
            (void)note;
            for (ErhaiScrollControl *c in siblings) [c refresh];
        }];
    });
    uint32_t reverse = 0;
    for (ErhaiScrollControl *c in _siblings) {
        if ([c wanted]) reverse |= c->_bit;
    }
    atomic_store(&gReverse, reverse);
    if (reverse) installScrollTap();
    else removeScrollTap();
}

- (ErhaiControlState)state {
    if (!gTapAllowed && !AXIsProcessTrusted()) return ErhaiControlNeedsAuthorization;
    return [self wanted] ? ErhaiControlOn : ErhaiControlOff;
}

- (void)toggle {
    BOOL wanted = [self wanted];
    if ([self state] == ErhaiControlNeedsAuthorization && wanted) {
        NSURL *url = [NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"];
        [[NSWorkspace sharedWorkspace] openURL:url];
        return;
    }
    ErhaiPrefs prefs = _store.prefs;
    prefs.flags[_flag] = !wanted;
    [_store save:prefs];
    [self apply];
    if (!wanted && !gTap) {
        AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)@{ (__bridge NSString *)kAXTrustedCheckOptionPrompt: @YES });
    }
    for (ErhaiScrollControl *c in _siblings) [c changed];
}

- (void)refresh {
    [self apply];
    [self changed];
}

@end

NSArray<ErhaiControl *> *ErhaiMakeControls(ErhaiProfile *profile, ErhaiPrefStore *store) {
    NSMutableArray<ErhaiControl *> *controls = [NSMutableArray array];
    for (ErhaiControlSpec *spec in profile.controls) {
        if (spec.kind == ErhaiControlKindIOKitLevel) {
            [controls addObject:[[ErhaiIOKitLevelControl alloc] initWithSpec:spec]];
        } else {
            [controls addObject:[[ErhaiPreferenceControl alloc] initWithSpec:spec]];
        }
    }
    [controls addObject:[[ErhaiKeepAwakeControl alloc] init]];
    ErhaiScrollControl *mouse = [[ErhaiScrollControl alloc] initWithBit:kReverseMouse store:store];
    ErhaiScrollControl *trackpad = [[ErhaiScrollControl alloc] initWithBit:kReverseTrackpad store:store];
    NSArray *scroll = @[mouse, trackpad];
    [mouse setSiblings:scroll];
    [trackpad setSiblings:scroll];
    [controls addObjectsFromArray:scroll];
    return controls;
}
