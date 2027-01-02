#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// iOS has no public way to ask how another app's install is going, so these go through LaunchServices' private
// classes. All of them look the classes and methods up at run time and give back nothing when they are missing or
// refuse, so a future iOS that drops them costs a progress bar and not a crash. Outside iOS they always give nothing.

/// The progress iOS keeps for an app it is installing, or nil when it is not installing it (or will not say).
FOUNDATION_EXPORT NSProgress *_Nullable SystemAppsInstallProgress(NSString *bundleID);

/// What LaunchServices knows about an installed app: "installed" (NSNumber), "version", "build", "team", "path"
/// (NSString) and "registered" (NSDate). Keys it does not reveal are left out. Nil when the app is unknown.
///
/// On a device, a sandboxed app only learns about itself. About all others iOS says "not installed" and nothing else.
FOUNDATION_EXPORT NSDictionary<NSString *, id> *_Nullable SystemAppsRecord(NSString *bundleID);

/// Whether some app on this device declares a type of file with this identifier. iOS tells that to everybody.
FOUNDATION_EXPORT BOOL SystemAppsDeclareType(NSString *identifier);

/// Opens an installed app. False when it could not even be asked.
FOUNDATION_EXPORT BOOL SystemAppsOpen(NSString *bundleID);

/// Leaves this app for the Home Screen, as if somebody had swiped up. Only for the main thread. False when it could not
/// even be asked.
FOUNDATION_EXPORT BOOL SystemAppsGoHome(void);

NS_ASSUME_NONNULL_END
