#import <AppKit/AppKit.h>
#import "RayLinkModels.h"
#import "RLVideoRenderer.h"
#import "RLAudioEngine.h"
#import "RLAirPlayServer.h"
#import "RLAppleUSBBridge.h"
#import "RLADBClient.h"
#import "RLScrcpySession.h"
#import "RLVisionOCR.h"
#import "RLAppleHIDBridge.h"

NS_ASSUME_NONNULL_BEGIN

@interface RLWindowController : NSWindowController <
    NSTableViewDataSource,
    NSTableViewDelegate,
    RLVideoTouchDelegate,
    RLAirPlayServerDelegate,
    RLAppleUSBBridgeDelegate,
    RLScrcpySessionDelegate,
    RLAppleHIDBridgeDelegate
>

- (instancetype)init;
- (void)refreshAllDevices;
- (void)shutdownAllSessions;
- (void)triggerOCRCopy;
- (void)triggerSnapshot;
- (void)toggleMute;
- (void)toggleRotate;
- (void)toggleOBSBorderlessMode;
- (void)openSettingsSheet;
- (void)openWirelessWiFiSheet;
- (void)openAndroidAppsSheet;

@end

NS_ASSUME_NONNULL_END
