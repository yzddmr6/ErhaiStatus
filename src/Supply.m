// SPDX-License-Identifier: BSD-2-Clause-Patent
#import "Supply.h"
#import "Registry.h"

@implementation ErhaiSupply {
    ErhaiService *_service;
}

- (instancetype)init {
    self = [super init];
    if (self) _service = [[ErhaiService alloc] initWithClass:@"ErhaiPower"];
    return self;
}

- (BOOL)read:(SupplyReading *)r {
    io_service_t service = _service.service;
    if (!service) return NO;
    NSDictionary *model = ErhaiRegProperty(service, @"ChargeModel");
    if (![model isKindOfClass:NSDictionary.class]) return NO;
    for (NSString *key in @[@"ChargeLimit", @"Held", @"BypassMode", @"InputSuspendRequested", @"InputSuspended"]) {
        if (![model[key] isKindOfClass:NSNumber.class]) return NO;
    }
    int64_t raw = -1, online = 0;
    BOOL valid = [ErhaiRegProperty(service, @"TelemetryValid") boolValue] &&
                 ErhaiRegInt(ErhaiRegProperty(service, @"PackCapacityHundredthPercent"), &raw) &&
                 raw >= 0 && raw <= 10000 && ErhaiRegInt(ErhaiRegProperty(service, @"ExternalOnline"), &online);
    int64_t inputLimit = -1;
    BOOL inputOff = ErhaiRegInt(model[@"InputLimitUA"], &inputLimit) && inputLimit == 0;
    *r = (SupplyReading){ .capacity = valid ? (int)raw : -1, .online = valid && online != 0,
                          .limit = [model[@"ChargeLimit"] intValue], .held = [model[@"Held"] boolValue],
                          .bypass = [model[@"BypassMode"] boolValue],
                          .requested = [model[@"InputSuspendRequested"] boolValue],
                          .suspended = inputOff && [model[@"InputSuspended"] boolValue] };
    return YES;
}

// Restore only while the driver still reports the target we set. An intervening
// change in System Settings should not bring back an unrelated old limit.
- (int)previousLimitFor:(SupplyReading)r {
    NSUserDefaults *prefs = NSUserDefaults.standardUserDefaults;
    if (!r.limit || [prefs integerForKey:@"BypassTarget"] != r.limit) return 0;
    int previous = (int)[prefs integerForKey:@"BypassPreviousLimit"];
    return previous >= 55 && previous <= 100 ? previous : 0;
}

- (BOOL)setLimit:(int)limit restoring:(BOOL)restoring from:(SupplyReading)r {
    NSDictionary *request = @{@"erhai-charge-limit": @(limit)};
    if (IORegistryEntrySetCFProperties(_service.service, (__bridge CFDictionaryRef)request) != KERN_SUCCESS) return NO;
    NSUserDefaults *prefs = NSUserDefaults.standardUserDefaults;
    if (!restoring) {
        if (!r.limit || [prefs integerForKey:@"BypassTarget"] != r.limit)
            [prefs setInteger:r.limit forKey:@"BypassPreviousLimit"];
        [prefs setInteger:limit forKey:@"BypassTarget"];
    } else {
        [prefs removeObjectForKey:@"BypassTarget"];
        [prefs removeObjectForKey:@"BypassPreviousLimit"];
    }
    return YES;
}

// The kernel reserves input suspension for root. Elevate only this fixed system
// command. No path to a user-writable executable, profile data or password is passed.
- (BOOL)suspendInput:(BOOL)suspend {
    SupplyReading r;
    if (![self read:&r] || (suspend ? !maySuspend(r) : !r.requested)) return NO;
    NSString *source = [NSString stringWithFormat:
        @"set js to \"ObjC.import('Foundation');"
         "$.NSBundle.bundleWithPath('/System/Library/Frameworks/IOKit.framework').load;"
         "ObjC.bindFunction('IOServiceMatching',['void *',['char *']]);"
         "ObjC.bindFunction('IOServiceGetMatchingService',['unsigned int',['unsigned int','void *']]);"
         "ObjC.bindFunction('IORegistryEntrySetCFProperties',['int',['unsigned int','id']]);"
         "var s=$.IOServiceGetMatchingService(0,$.IOServiceMatching('ErhaiPower'));"
         "var p=$.NSDictionary.dictionaryWithObjectForKey($.NSNumber.numberWithInt(%d),$('erhai-input-suspend'));"
         "if(!s || $.IORegistryEntrySetCFProperties(s,p)!==0) throw Error('ErhaiPower');\"\n"
         "do shell script (\"/usr/bin/osascript -l JavaScript -e \" & quoted form of js) with administrator privileges",
        suspend ? 15 * 60 : 0];
    NSDictionary *error = nil;
    NSAppleScript *script = [[NSAppleScript alloc] initWithSource:source];
    return [script executeAndReturnError:&error] != nil || [error[NSAppleScriptErrorNumber] intValue] == -128;
}

@end
