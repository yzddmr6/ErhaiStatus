// SPDX-License-Identifier: BSD-2-Clause-Patent
#pragma once
#include <stdbool.h>

// ErhaiPower ChargeModel.h, ChargeControls.h and PowerValues.h. Charge limits
// use integer percent. The gauge and the driver's comparisons use 0.01%.
typedef struct {
    int capacity, limit;
    bool online, held, bypass, requested, suspended;
} SupplyReading;

enum SupplyMode { SupplyNormal, SupplyLimited, SupplyHeld, SupplyBypass, SupplyPending, SupplyBattery };

static inline enum SupplyMode supplyMode(SupplyReading r) {
    // Fast charging can suspend the buck too. Only a user hold owns this control.
    if (r.requested) return r.suspended && !r.bypass ? SupplyBattery : SupplyPending;
    if (r.online && r.bypass) return SupplyBypass;
    if (r.limit >= 55 && r.limit < 100) return r.online && r.held ? SupplyHeld : SupplyLimited;
    return SupplyNormal;
}

static inline int bypassTarget(SupplyReading r) {
    if (!r.online || r.requested || r.capacity < 0 || r.capacity >= 10000) return 0;
    return r.capacity < 5500 ? 55 : r.capacity / 100;
}

static inline bool maySuspend(SupplyReading r) {
    return r.online && !r.requested && r.capacity >= 1100 && r.capacity <= 10000;
}

#ifdef __OBJC__
#import <Foundation/Foundation.h>

@interface ErhaiSupply : NSObject
- (BOOL)read:(SupplyReading *)reading;
- (int)previousLimitFor:(SupplyReading)reading;
- (BOOL)setLimit:(int)limit restoring:(BOOL)restoring from:(SupplyReading)reading;
- (BOOL)suspendInput:(BOOL)suspend;
@end
#endif
