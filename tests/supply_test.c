// SPDX-License-Identifier: BSD-2-Clause-Patent
#include "Supply.h"
#include <assert.h>

int main(void) {
    SupplyReading r = { .online = true, .capacity = 7599 };
    assert(bypassTarget(r) == 75 && supplyMode(r) == SupplyNormal && maySuspend(r));
    r.limit = 75;
    assert(supplyMode(r) == SupplyLimited);
    r.held = true;
    assert(supplyMode(r) == SupplyHeld);
    r.bypass = true;
    assert(supplyMode(r) == SupplyBypass);
    r.requested = true;
    assert(supplyMode(r) == SupplyPending && !maySuspend(r) && !bypassTarget(r));
    r.suspended = true;
    assert(supplyMode(r) == SupplyPending);
    r.bypass = false;
    assert(supplyMode(r) == SupplyBattery);
    r.requested = false;
    r.bypass = true;
    assert(supplyMode(r) == SupplyBypass && maySuspend(r) && bypassTarget(r) == 75);
    r.online = false;
    assert(!bypassTarget(r) && !maySuspend(r) && supplyMode(r) == SupplyLimited);

    // The kernel cancels at an integer state of charge <= 10. A target of 100 removes the limit.
    for (int raw = -1; raw <= 10001; ++raw) {
        r = (SupplyReading){ .online = true, .capacity = raw };
        assert(maySuspend(r) == (raw >= 1100 && raw <= 10000));
        int target = bypassTarget(r);
        if (raw < 0 || raw >= 10000) assert(!target);
        else if (raw < 5500) assert(target == 55);
        else assert(target * 100 <= raw && raw < (target + 1) * 100);
    }
    return 0;
}
