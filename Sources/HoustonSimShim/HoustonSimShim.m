#import "HoustonSimShim.h"
#import <dlfcn.h>

#if !__has_feature(objc_arc)
#error "HoustonSimShim expects ARC"
#endif

// The private ObjC surface used below, declared so the calls compile as
// ordinary message sends (ARC then gets ownership right; the init
// family returns +1).
@interface NSObject (HoustonSimPrivate)
+ (nullable id)sharedServiceContextForDeveloperDir:(NSString *)dir error:(NSError **)error;
- (nullable id)defaultDeviceSetWithError:(NSError **)error;
- (instancetype)initWithDevice:(id)device screenID:(unsigned int)screenID;
- (void)setDevice:(id)device;
@end

// SimDisplayView.connect(screen: SimDeviceScreen, inputs: ScreenInputDevice) throws
// is Swift-only: no ObjC selector. It's called through its dispatch thunk
// with the Swift calling convention: self in the context register, the
// error in the error register, and ScreenInputDevice (a resilient
// OptionSet in a library-evolution module) passed indirectly.
typedef void (*HoustonConnectFn)(
    void *screen, const uintptr_t *inputs,
    void * __attribute__((swift_context)) selfView,
    void * _Nullable * __attribute__((swift_error_result)) error
) __attribute__((swiftcall));

static NSString *loadedDeveloperDir;
static void *simulatorKit;
static HoustonConnectFn connectFn;
static id serviceContext;

static void setReason(NSString * _Nullable * _Nullable reason, NSString *text) {
    if (reason) *reason = text;
}

BOOL HoustonSimLoad(NSString *developerDir, NSString * _Nullable * _Nullable reason) {
    if (connectFn && [loadedDeveloperDir isEqualToString:developerDir]) return YES;
    if (!dlopen("/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator", RTLD_NOW)) {
        setReason(reason, @"CoreSimulator isn't installed. Install Xcode.");
        return NO;
    }
    NSString *kit = [[developerDir stringByDeletingLastPathComponent]
        stringByAppendingPathComponent:@"SharedFrameworks/SimulatorKit.framework/SimulatorKit"];
    simulatorKit = dlopen(kit.fileSystemRepresentation, RTLD_NOW);
    if (!simulatorKit) {
        setReason(reason, @"SimulatorKit isn't in this Xcode.");
        return NO;
    }
    connectFn = (HoustonConnectFn)dlsym(simulatorKit,
        "$s12SimulatorKit14SimDisplayViewC7connect6screen6inputsyAA0C12DeviceScreenC_AC0j5InputI0VtKFTj");
    if (!connectFn
        || !NSClassFromString(@"_TtC12SimulatorKit14SimDisplayView")
        || !NSClassFromString(@"_TtC12SimulatorKit15SimDeviceScreen")
        || !NSClassFromString(@"SimServiceContext")) {
        connectFn = NULL;
        setReason(reason, @"This Xcode's SimulatorKit isn't one Houston knows how to drive.");
        return NO;
    }
    NSError *error = nil;
    serviceContext = [(id)NSClassFromString(@"SimServiceContext")
        sharedServiceContextForDeveloperDir:developerDir error:&error];
    if (!serviceContext) {
        connectFn = NULL;
        setReason(reason, error.localizedDescription ?: @"CoreSimulator didn't start.");
        return NO;
    }
    loadedDeveloperDir = [developerDir copy];
    return YES;
}

NSView * _Nullable HoustonSimDisplayView(NSString *udid, NSString * _Nullable * _Nullable reason) {
    if (!connectFn || !serviceContext) {
        setReason(reason, @"The simulator frameworks aren't loaded.");
        return nil;
    }
    NSUUID *uuid = [[NSUUID alloc] initWithUUIDString:udid];
    NSError *error = nil;
    id set = [serviceContext defaultDeviceSetWithError:&error];
    id device = uuid ? [[set valueForKey:@"devicesByUDID"] objectForKey:uuid] : nil;
    if (!device) {
        setReason(reason, @"That simulator no longer exists.");
        return nil;
    }
    NSView *view = [[NSClassFromString(@"_TtC12SimulatorKit14SimDisplayView") alloc]
        initWithFrame:NSMakeRect(0, 0, 456, 910)];
    view.translatesAutoresizingMaskIntoConstraints = YES;
    [view setDevice:device];
    id screen = [[NSClassFromString(@"_TtC12SimulatorKit15SimDeviceScreen") alloc]
        initWithDevice:device screenID:1];
    if (!screen) {
        setReason(reason, @"The simulator's screen isn't available yet.");
        return nil;
    }
    // Digitizer + keyboard + buttons (ScreenInputDevice's raw bits).
    uintptr_t inputs = 7;
    void *swiftError = NULL;
    connectFn((__bridge void *)screen, &inputs, (__bridge void *)view, &swiftError);
    if (swiftError) {
        setReason(reason, @"Couldn't connect to the simulator's screen.");
        return nil;
    }
    return view;
}
