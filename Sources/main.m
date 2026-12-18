#import <AppKit/AppKit.h>
#import "RLWindowController.h"
#import "RLADBClient.h"

@interface RLAppDelegate : NSObject <NSApplicationDelegate>
@property (nonatomic, strong) RLWindowController *mainController;
@property (nonatomic, strong) NSStatusItem *statusItem;
@end

@implementation RLAppDelegate

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
    [self setupMainMenu];
    [self setupStatusItem];

    _mainController = [[RLWindowController alloc] init];
    [_mainController showWindow:nil];
    [NSApp activateIgnoringOtherApps:YES];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender {
    return NO;
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    [_mainController shutdownAllSessions];
    [[RLADBClient shared] stopServerIfStartedByUs];
    return NSTerminateNow;
}

- (void)setupStatusItem {
    _statusItem = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
    _statusItem.button.title = @"⚡Ray-Link";
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Ray-Link"];
    [menu addItemWithTitle:@"Show Ray-Link Window" action:@selector(showMainWindow:) keyEquivalent:@""];
    [menu addItem:[NSMenuItem separatorItem]];
    [menu addItemWithTitle:@"OCR Screen Copy (⌥C)" action:@selector(menuOCR:) keyEquivalent:@""];
    [menu addItemWithTitle:@"Take Snapshot (⌘S)" action:@selector(menuSnapshot:) keyEquivalent:@""];
    [menu addItemWithTitle:@"Mute / Unmute (⌥M)" action:@selector(menuMute:) keyEquivalent:@""];
    [menu addItem:[NSMenuItem separatorItem]];
    [menu addItemWithTitle:@"Quit Ray-Link" action:@selector(terminate:) keyEquivalent:@"q"];
    _statusItem.menu = menu;
}

- (void)setupMainMenu {
    NSMenu *bar = [[NSMenu alloc] init];
    NSMenuItem *appItem = [[NSMenuItem alloc] init];
    [bar addItem:appItem];
    NSMenu *appMenu = [[NSMenu alloc] initWithTitle:@"Ray-Link"];
    [appMenu addItemWithTitle:@"About Ray-Link" action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
    [appMenu addItemWithTitle:@"Settings..." action:@selector(menuSettings:) keyEquivalent:@","];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [appMenu addItemWithTitle:@"Quit Ray-Link" action:@selector(terminate:) keyEquivalent:@"q"];
    [appItem setSubmenu:appMenu];

    NSMenuItem *viewItem = [[NSMenuItem alloc] init];
    [bar addItem:viewItem];
    NSMenu *viewMenu = [[NSMenu alloc] initWithTitle:@"View"];
    [viewMenu addItemWithTitle:@"Toggle OBS Clean Mode" action:@selector(menuOBS:) keyEquivalent:@"b"];
    [viewMenu addItemWithTitle:@"Rotate 90°" action:@selector(menuRotate:) keyEquivalent:@"r"];
    [viewMenu addItemWithTitle:@"Toggle Full Screen" action:@selector(toggleFullScreen:) keyEquivalent:@"f"];
    [viewItem setSubmenu:viewMenu];

    NSMenuItem *actionsItem = [[NSMenuItem alloc] init];
    [bar addItem:actionsItem];
    NSMenu *actionsMenu = [[NSMenu alloc] initWithTitle:@"Actions"];
    [actionsMenu addItemWithTitle:@"OCR Screen Copy" action:@selector(menuOCR:) keyEquivalent:@"c"];
    [actionsMenu addItemWithTitle:@"Save PNG Snapshot" action:@selector(menuSnapshot:) keyEquivalent:@"s"];
    [actionsMenu addItemWithTitle:@"Mute / Unmute Audio" action:@selector(menuMute:) keyEquivalent:@"m"];
    [actionsMenu addItemWithTitle:@"Android Wi-Fi / QR Setup..." action:@selector(menuWiFi:) keyEquivalent:@"w"];
    [actionsMenu addItemWithTitle:@"Android Apps Launcher..." action:@selector(menuApps:) keyEquivalent:@"l"];
    [actionsItem setSubmenu:actionsMenu];

    [NSApp setMainMenu:bar];
}

- (void)showMainWindow:(id)sender {
    [_mainController showWindow:nil];
    [NSApp activateIgnoringOtherApps:YES];
}
- (void)menuSettings:(id)sender { [_mainController openSettingsSheet]; }
- (void)menuOBS:(id)sender { [_mainController toggleOBSBorderlessMode]; }
- (void)menuRotate:(id)sender { [_mainController toggleRotate]; }
- (void)menuOCR:(id)sender { [_mainController triggerOCRCopy]; }
- (void)menuSnapshot:(id)sender { [_mainController triggerSnapshot]; }
- (void)menuMute:(id)sender { [_mainController toggleMute]; }
- (void)menuWiFi:(id)sender { [_mainController openWirelessWiFiSheet]; }
- (void)menuApps:(id)sender { [_mainController openAndroidAppsSheet]; }

@end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSApplication *app = [NSApplication sharedApplication];
        RLAppDelegate *delegate = [[RLAppDelegate alloc] init];
        app.delegate = delegate;
        [app run];
    }
    return 0;
}
