// SPDX-License-Identifier: BSD-2-Clause-Patent
// Quick controls: one-click switches shown at the top of the panel or as their own menu bar items.
#import <Foundation/Foundation.h>
#import "Prefs.h"
#import "Profile.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, ErhaiControlState) {
    ErhaiControlOff = 0,
    ErhaiControlOn,
    ErhaiControlNeedsAuthorization,
};

@interface ErhaiControl : NSObject
@property (nonatomic, readonly, copy) NSString *identifier;
@property (nonatomic, readonly, copy) NSString *label;
@property (nonatomic, readonly, copy) NSString *symbol;
@property (nonatomic, readonly) ErhaiControlState state;
// The strengths it can be switched on at, weakest first; empty for one that is only on or off.
@property (nonatomic, readonly, copy) NSArray<NSNumber *> *levels;
// The strength now, 0 while off. A device may hold it below the one asked for.
@property (nonatomic, readonly) NSInteger level;
// Called on the main queue whenever the state may have changed.
@property (nonatomic, copy, nullable) void (^onChange)(void);
- (void)toggle;
- (void)turnOnAtLevel:(NSInteger)level;
- (void)refresh;
@end

// The controls of this Mac: the profile's, then keeping the display awake and reversing the
// scroll direction of mice and of trackpads, which the store keeps. The scroll tap is installed by the first refresh.
NSArray<ErhaiControl *> *ErhaiMakeControls(ErhaiProfile *profile, ErhaiPrefStore *store);

NS_ASSUME_NONNULL_END
