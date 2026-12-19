#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Loads CoreSimulator and Xcode's SimulatorKit (private frameworks) from
/// the given developer directory. NO with a reason when either is missing.
BOOL HoustonSimLoad(NSString *developerDir, NSString * _Nullable * _Nullable reason);

/// A live display of a BOOTED device's main screen, the same view
/// Simulator.app draws: it renders the framebuffer and turns clicks into
/// touches. Call HoustonSimLoad first.
NSView * _Nullable HoustonSimDisplayView(NSString *udid, NSString * _Nullable * _Nullable reason);

NS_ASSUME_NONNULL_END
