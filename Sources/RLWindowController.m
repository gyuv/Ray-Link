#import "RLWindowController.h"
#import <CoreImage/CoreImage.h>

static NSColor *RLAccentPink(void) {
    return [NSColor colorWithRed:1.0 green:0.31 blue:0.64 alpha:1.0];
}

static NSColor *RLAccentCyan(void) {
    return [NSColor colorWithRed:0.22 green:0.86 blue:0.98 alpha:1.0];
}

@interface RLWindowController () {
    RLVideoRendererView *_videoView;
    NSTableView *_deviceTable;
    NSTextField *_statsLabel;
    NSTextField *_statusBanner;
    NSTextField *_toastLabel;
    NSView *_emptyOverlay;
    NSButton *_startStopBtn;
    NSButton *_muteBtn;
    NSButton *_installAdbBtn;
    NSButton *_fixFirewallBtn;
    NSButton *_pairAppleWiFiBtn;
    NSVisualEffectView *_sidebarView;
    NSLayoutConstraint *_sidebarWidthConstraint;
    BOOL _firewallBlockingWiFi;
    NSString *_localWiFiIP;

    NSMutableArray<RLDevice *> *_devices;
    RLDevice *_selectedDevice;
    RLMirrorState _mirrorState;

    RLAudioEngine *_audioEngine;
    RLAirPlayServer *_airPlayServer;
    RLAppleUSBBridge *_appleUSB;
    RLAppleHIDBridge *_appleHID;
    RLScrcpySession *_scrcpy;
    RLAppleHIDProbeResult *_lastAppleProbe;

    NSTimer *_pollTimer;
    NSTimer *_toastTimer;
    BOOL _stealthDimmed;
    NSString *_activeModeLabel;
    NSString *_activeDeviceName;
    NSString *_activeCodecLabel;

    // Wireless QR pairing state
    NSTimer *_qrPollTimer;
    NSString *_qrTokenName;
    NSString *_qrTokenPass;

    // Continuous trackpad/mouse scroll-as-drag state for iOS Wi-Fi HID
    BOOL _iosScrollActive;
    float _iosScrollU;
    float _iosScrollV;
    NSTimer *_iosScrollEndTimer;
}
@end

@implementation RLWindowController

- (instancetype)init {
    NSRect frame = NSMakeRect(0, 0, 1140, 740);
    NSWindow *win = [[NSWindow alloc] initWithContentRect:frame
                                                styleMask:(NSWindowStyleMaskTitled |
                                                           NSWindowStyleMaskClosable |
                                                           NSWindowStyleMaskMiniaturizable |
                                                           NSWindowStyleMaskResizable |
                                                           NSWindowStyleMaskFullSizeContentView)
                                                  backing:NSBackingStoreBuffered
                                                    defer:NO];
    win.title = @"Ray-Link";
    win.titlebarAppearsTransparent = YES;
    win.titleVisibility = NSWindowTitleHidden;
    win.backgroundColor = [NSColor colorWithRed:0.05 green:0.05 blue:0.09 alpha:1.0];
    win.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    win.minSize = NSMakeSize(820, 560);
    [win center];

    if ((self = [super initWithWindow:win])) {
        _devices = [NSMutableArray array];
        _audioEngine = [[RLAudioEngine alloc] init];
        _airPlayServer = [[RLAirPlayServer alloc] init];
        _airPlayServer.delegate = self;
        _appleUSB = [[RLAppleUSBBridge alloc] init];
        _appleUSB.delegate = self;
        _appleHID = [[RLAppleHIDBridge alloc] init];
        _appleHID.delegate = self;
        _scrcpy = [[RLScrcpySession alloc] init];
        _scrcpy.delegate = self;
        _activeModeLabel = @"Idle";
        _activeCodecLabel = @"H.264";
        _activeDeviceName = @"No device";

        [self buildUI];
        [self startBackgroundAirPlayAndCheckFirewall];
        [self refreshAllDevices];

        // Lightweight timer: 10s device refresh only when idle; zero background mDNS/HID subprocess spam
        _pollTimer = [NSTimer scheduledTimerWithTimeInterval:10.0
                                                      target:self
                                                    selector:@selector(pollTick:)
                                                    userInfo:nil
                                                     repeats:YES];
    }
    return self;
}

- (void)dealloc {
    [_pollTimer invalidate];
    [_qrPollTimer invalidate];
    [self shutdownAllSessions];
}

#pragma mark - Liquid Glass UI Construction

- (void)buildUI {
    NSView *root = self.window.contentView;
    root.wantsLayer = YES;

    // Left Liquid Glass Sidebar
    _sidebarView = [[NSVisualEffectView alloc] initWithFrame:NSZeroRect];
    _sidebarView.material = NSVisualEffectMaterialHUDWindow;
    _sidebarView.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    _sidebarView.state = NSVisualEffectStateActive;
    _sidebarView.translatesAutoresizingMaskIntoConstraints = NO;
    [root addSubview:_sidebarView];

    // Right Mirror Canvas with subtle obsidian-plum ambient backdrop
    _videoView = [[RLVideoRendererView alloc] initWithFrame:NSZeroRect];
    _videoView.touchDelegate = self;
    _videoView.translatesAutoresizingMaskIntoConstraints = NO;
    CAGradientLayer *ambient = [CAGradientLayer layer];
    ambient.colors = @[
        (id)[NSColor colorWithRed:0.04 green:0.04 blue:0.08 alpha:1.0].CGColor,
        (id)[NSColor colorWithRed:0.08 green:0.05 blue:0.13 alpha:1.0].CGColor,
        (id)[NSColor colorWithRed:0.03 green:0.06 blue:0.11 alpha:1.0].CGColor,
    ];
    ambient.startPoint = CGPointMake(0, 1);
    ambient.endPoint = CGPointMake(1, 0);
    ambient.frame = NSMakeRect(0, 0, 2000, 1400);
    ambient.autoresizingMask = kCALayerWidthSizable | kCALayerHeightSizable;
    [_videoView.layer insertSublayer:ambient atIndex:0];
    [root addSubview:_videoView];

    _sidebarWidthConstraint = [_sidebarView.widthAnchor constraintEqualToConstant:258];
    [NSLayoutConstraint activateConstraints:@[
        [_sidebarView.leadingAnchor constraintEqualToAnchor:root.leadingAnchor],
        [_sidebarView.topAnchor constraintEqualToAnchor:root.topAnchor],
        [_sidebarView.bottomAnchor constraintEqualToAnchor:root.bottomAnchor],
        _sidebarWidthConstraint,

        [_videoView.leadingAnchor constraintEqualToAnchor:_sidebarView.trailingAnchor],
        [_videoView.trailingAnchor constraintEqualToAnchor:root.trailingAnchor],
        [_videoView.topAnchor constraintEqualToAnchor:root.topAnchor],
        [_videoView.bottomAnchor constraintEqualToAnchor:root.bottomAnchor],
    ]];

    [self buildSidebarContents];
    [self buildCanvasOverlays];
}

- (NSButton *)styledButtonWithTitle:(NSString *)title action:(SEL)sel accent:(BOOL)accent {
    NSButton *btn = [NSButton buttonWithTitle:title target:self action:sel];
    btn.bezelStyle = NSBezelStyleRounded;
    btn.font = [NSFont systemFontOfSize:11.5 weight:NSFontWeightSemibold];
    btn.translatesAutoresizingMaskIntoConstraints = NO;
    if (accent) {
        btn.contentTintColor = [NSColor whiteColor];
        btn.wantsLayer = YES;
        btn.layer.backgroundColor = RLAccentPink().CGColor;
        btn.layer.cornerRadius = 10;
        btn.layer.shadowColor = RLAccentPink().CGColor;
        btn.layer.shadowOpacity = 0.35;
        btn.layer.shadowRadius = 10;
        btn.layer.shadowOffset = CGSizeMake(0, -2);
        btn.bordered = NO;
    }
    return btn;
}

- (void)buildSidebarContents {
    // Sleek glowing prism badge + brand title
    NSView *logoBadge = [[NSView alloc] initWithFrame:NSZeroRect];
    logoBadge.wantsLayer = YES;
    logoBadge.layer.cornerRadius = 9;
    CAGradientLayer *badgeGrad = [CAGradientLayer layer];
    badgeGrad.frame = CGRectMake(0, 0, 28, 28);
    badgeGrad.colors = @[(id)RLAccentCyan().CGColor, (id)RLAccentPink().CGColor];
    badgeGrad.startPoint = CGPointMake(0, 1);
    badgeGrad.endPoint = CGPointMake(1, 0);
    badgeGrad.cornerRadius = 9;
    [logoBadge.layer addSublayer:badgeGrad];
    logoBadge.translatesAutoresizingMaskIntoConstraints = NO;

    NSTextField *bolt = [NSTextField labelWithString:@"⚡"];
    bolt.font = [NSFont systemFontOfSize:14 weight:NSFontWeightBold];
    bolt.textColor = [NSColor whiteColor];
    bolt.alignment = NSTextAlignmentCenter;
    bolt.frame = NSMakeRect(0, 4, 28, 20);
    [logoBadge addSubview:bolt];

    NSTextField *brand = [NSTextField labelWithString:@"Ray-Link"];
    brand.font = [NSFont systemFontOfSize:18 weight:NSFontWeightBold];
    brand.textColor = [NSColor whiteColor];
    brand.translatesAutoresizingMaskIntoConstraints = NO;

    NSString *archTag =
#if defined(__arm64__)
        @"Apple Silicon";
#else
        @"Intel · Universal";
#endif
    NSTextField *subBrand = [NSTextField labelWithString:[NSString stringWithFormat:@"v%@ · %@", RAYLINK_VERSION, archTag]];
    subBrand.font = [NSFont systemFontOfSize:10.5 weight:NSFontWeightMedium];
    subBrand.textColor = RLAccentCyan();
    subBrand.translatesAutoresizingMaskIntoConstraints = NO;

    NSTextField *devHdr = [NSTextField labelWithString:@"DEVICES"];
    devHdr.font = [NSFont systemFontOfSize:10 weight:NSFontWeightBold];
    devHdr.textColor = [NSColor tertiaryLabelColor];
    devHdr.translatesAutoresizingMaskIntoConstraints = NO;

    NSButton *refreshBtn = [self styledButtonWithTitle:@"↻" action:@selector(refreshAllDevices) accent:NO];
    NSButton *wifiBtn = [self styledButtonWithTitle:@"Wi-Fi QR" action:@selector(openWirelessWiFiSheet) accent:NO];

    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.hasVerticalScroller = YES;
    scroll.drawsBackground = NO;

    _deviceTable = [[NSTableView alloc] initWithFrame:NSZeroRect];
    _deviceTable.backgroundColor = [NSColor clearColor];
    _deviceTable.headerView = nil;
    _deviceTable.rowHeight = 56;
    _deviceTable.intercellSpacing = NSMakeSize(0, 6);
    _deviceTable.selectionHighlightStyle = NSTableViewSelectionHighlightStyleNone;
    _deviceTable.dataSource = self;
    _deviceTable.delegate = self;
    NSTableColumn *col = [[NSTableColumn alloc] initWithIdentifier:@"dev"];
    col.width = 228;
    [_deviceTable addTableColumn:col];
    scroll.documentView = _deviceTable;

    _installAdbBtn = [self styledButtonWithTitle:@"Install ADB (~8 MB)" action:@selector(installAdbClicked:) accent:NO];
    _installAdbBtn.hidden = ([[RLADBClient shared] findAdbExecutable] != nil);

    _fixFirewallBtn = [self styledButtonWithTitle:@"🔓 Allow Wi-Fi in Firewall" action:@selector(fixFirewallClicked:) accent:NO];
    _fixFirewallBtn.hidden = YES;

    BOOL wifiPaired = [RLAppleHIDBridge hasAnyWiFiPairingRecord];
    _pairAppleWiFiBtn = [self styledButtonWithTitle:(wifiPaired ? @"✓ iPhone Wi-Fi Paired (Re-pair)" : @"⚡ Pair iPhone Wi-Fi (1× USB)")
                                             action:@selector(pairAppleWiFiClicked:)
                                             accent:NO];
    _pairAppleWiFiBtn.hidden = ([RLAppleHIDBridge helperExecutablePath] == nil);

    _startStopBtn = [self styledButtonWithTitle:@"Start Mirroring" action:@selector(toggleStartStop:) accent:YES];
    [_startStopBtn.heightAnchor constraintEqualToConstant:38].active = YES;

    // Minimal 4-icon utility strip (no cluttered remote control grid)
    _muteBtn = [self styledButtonWithTitle:@"🔊" action:@selector(toggleMute) accent:NO];
    _muteBtn.toolTip = @"Mute / Unmute Sound (⌘M)";
    NSButton *rotBtn = [self styledButtonWithTitle:@"↻90°" action:@selector(toggleRotate) accent:NO];
    rotBtn.toolTip = @"Rotate Display 90° (⌘R)";
    NSButton *obsBtn = [self styledButtonWithTitle:@"OBS" action:@selector(toggleOBSBorderlessMode) accent:NO];
    obsBtn.toolTip = @"Clean OBS Window (⌘B)";
    NSButton *settingsBtn = [self styledButtonWithTitle:@"⚙" action:@selector(openSettingsSheet) accent:NO];
    settingsBtn.toolTip = @"Settings (⌘,)";

    NSStackView *bottomRow = [NSStackView stackViewWithViews:@[_muteBtn, rotBtn, obsBtn, settingsBtn]];
    bottomRow.distribution = NSStackViewDistributionFillEqually;
    bottomRow.spacing = 6;
    bottomRow.translatesAutoresizingMaskIntoConstraints = NO;

    for (NSView *v in @[logoBadge, brand, subBrand, devHdr, refreshBtn, wifiBtn, scroll,
                        _pairAppleWiFiBtn, _fixFirewallBtn, _installAdbBtn, _startStopBtn, bottomRow]) {
        [_sidebarView addSubview:v];
    }

    [NSLayoutConstraint activateConstraints:@[
        [logoBadge.topAnchor constraintEqualToAnchor:_sidebarView.topAnchor constant:38],
        [logoBadge.leadingAnchor constraintEqualToAnchor:_sidebarView.leadingAnchor constant:16],
        [logoBadge.widthAnchor constraintEqualToConstant:28],
        [logoBadge.heightAnchor constraintEqualToConstant:28],

        [brand.topAnchor constraintEqualToAnchor:logoBadge.topAnchor constant:-2],
        [brand.leadingAnchor constraintEqualToAnchor:logoBadge.trailingAnchor constant:10],
        [subBrand.topAnchor constraintEqualToAnchor:brand.bottomAnchor constant:1],
        [subBrand.leadingAnchor constraintEqualToAnchor:brand.leadingAnchor],

        [devHdr.topAnchor constraintEqualToAnchor:logoBadge.bottomAnchor constant:22],
        [devHdr.leadingAnchor constraintEqualToAnchor:logoBadge.leadingAnchor],
        [refreshBtn.centerYAnchor constraintEqualToAnchor:devHdr.centerYAnchor],
        [refreshBtn.trailingAnchor constraintEqualToAnchor:wifiBtn.leadingAnchor constant:-6],
        [wifiBtn.centerYAnchor constraintEqualToAnchor:devHdr.centerYAnchor],
        [wifiBtn.trailingAnchor constraintEqualToAnchor:_sidebarView.trailingAnchor constant:-14],

        [scroll.topAnchor constraintEqualToAnchor:devHdr.bottomAnchor constant:10],
        [scroll.leadingAnchor constraintEqualToAnchor:_sidebarView.leadingAnchor constant:12],
        [scroll.trailingAnchor constraintEqualToAnchor:_sidebarView.trailingAnchor constant:-12],
        [scroll.bottomAnchor constraintEqualToAnchor:_pairAppleWiFiBtn.topAnchor constant:-8],

        [_pairAppleWiFiBtn.leadingAnchor constraintEqualToAnchor:_sidebarView.leadingAnchor constant:14],
        [_pairAppleWiFiBtn.trailingAnchor constraintEqualToAnchor:_sidebarView.trailingAnchor constant:-14],
        [_pairAppleWiFiBtn.bottomAnchor constraintEqualToAnchor:_fixFirewallBtn.topAnchor constant:-6],

        [_fixFirewallBtn.leadingAnchor constraintEqualToAnchor:_sidebarView.leadingAnchor constant:14],
        [_fixFirewallBtn.trailingAnchor constraintEqualToAnchor:_sidebarView.trailingAnchor constant:-14],
        [_fixFirewallBtn.bottomAnchor constraintEqualToAnchor:_installAdbBtn.topAnchor constant:-6],

        [_installAdbBtn.leadingAnchor constraintEqualToAnchor:_sidebarView.leadingAnchor constant:14],
        [_installAdbBtn.trailingAnchor constraintEqualToAnchor:_sidebarView.trailingAnchor constant:-14],
        [_installAdbBtn.bottomAnchor constraintEqualToAnchor:_startStopBtn.topAnchor constant:-8],

        [_startStopBtn.leadingAnchor constraintEqualToAnchor:_sidebarView.leadingAnchor constant:14],
        [_startStopBtn.trailingAnchor constraintEqualToAnchor:_sidebarView.trailingAnchor constant:-14],
        [_startStopBtn.bottomAnchor constraintEqualToAnchor:bottomRow.topAnchor constant:-14],

        [bottomRow.leadingAnchor constraintEqualToAnchor:_sidebarView.leadingAnchor constant:14],
        [bottomRow.trailingAnchor constraintEqualToAnchor:_sidebarView.trailingAnchor constant:-14],
        [bottomRow.bottomAnchor constraintEqualToAnchor:_sidebarView.bottomAnchor constant:-16],
    ]];
}

- (void)buildCanvasOverlays {
    // Top Glass Stats Pill
    _statsLabel = [NSTextField labelWithString:@"  Ready · AirPlay Wi-Fi Listening  "];
    _statsLabel.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium];
    _statsLabel.textColor = [NSColor colorWithWhite:0.94 alpha:0.92];
    _statsLabel.drawsBackground = YES;
    _statsLabel.backgroundColor = [NSColor colorWithRed:0.08 green:0.09 blue:0.15 alpha:0.76];
    _statsLabel.wantsLayer = YES;
    _statsLabel.layer.cornerRadius = 11;
    _statsLabel.layer.borderWidth = 1.0;
    _statsLabel.layer.borderColor = [NSColor colorWithWhite:1.0 alpha:0.12].CGColor;
    _statsLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [_videoView addSubview:_statsLabel];

    // Toast Pill
    _toastLabel = [NSTextField labelWithString:@""];
    _toastLabel.font = [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold];
    _toastLabel.textColor = [NSColor whiteColor];
    _toastLabel.drawsBackground = YES;
    _toastLabel.backgroundColor = [NSColor colorWithRed:0.95 green:0.25 blue:0.58 alpha:0.92];
    _toastLabel.wantsLayer = YES;
    _toastLabel.layer.cornerRadius = 11;
    _toastLabel.hidden = YES;
    _toastLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [_videoView addSubview:_toastLabel];

    // Frosted Glass Welcome Card
    NSVisualEffectView *card = [[NSVisualEffectView alloc] initWithFrame:NSZeroRect];
    card.material = NSVisualEffectMaterialHUDWindow;
    card.blendingMode = NSVisualEffectBlendingModeWithinWindow;
    card.state = NSVisualEffectStateActive;
    card.wantsLayer = YES;
    card.layer.cornerRadius = 20;
    card.layer.borderWidth = 1.0;
    card.layer.borderColor = [NSColor colorWithWhite:1.0 alpha:0.13].CGColor;
    card.translatesAutoresizingMaskIntoConstraints = NO;
    _emptyOverlay = card;
    [_videoView addSubview:_emptyOverlay];

    NSTextField *hero = [NSTextField labelWithString:@"Ray-Link Mirror Stage"];
    hero.font = [NSFont systemFontOfSize:22 weight:NSFontWeightBold];
    hero.textColor = [NSColor whiteColor];
    hero.alignment = NSTextAlignmentCenter;
    hero.translatesAutoresizingMaskIntoConstraints = NO;

    _statusBanner = [NSTextField wrappingLabelWithString:
        @"• iPhone / iPad (Wi-Fi): Control Center → Screen Mirroring → Ray-Link.\n"
        @"• iPhone / iPad (USB): Plug cable & tap Trust → Select device → Start.\n"
        @"• Android (Wi-Fi / USB): Scan QR via Wi-Fi QR or plug USB → Start."];
    _statusBanner.font = [NSFont systemFontOfSize:13 weight:NSFontWeightRegular];
    _statusBanner.textColor = [NSColor colorWithWhite:0.84 alpha:1.0];
    _statusBanner.alignment = NSTextAlignmentLeft;
    _statusBanner.translatesAutoresizingMaskIntoConstraints = NO;

    [_emptyOverlay addSubview:hero];
    [_emptyOverlay addSubview:_statusBanner];

    [NSLayoutConstraint activateConstraints:@[
        [_statsLabel.topAnchor constraintEqualToAnchor:_videoView.topAnchor constant:16],
        [_statsLabel.centerXAnchor constraintEqualToAnchor:_videoView.centerXAnchor],

        [_toastLabel.bottomAnchor constraintEqualToAnchor:_videoView.bottomAnchor constant:-22],
        [_toastLabel.centerXAnchor constraintEqualToAnchor:_videoView.centerXAnchor],

        [_emptyOverlay.centerXAnchor constraintEqualToAnchor:_videoView.centerXAnchor],
        [_emptyOverlay.centerYAnchor constraintEqualToAnchor:_videoView.centerYAnchor],
        [_emptyOverlay.widthAnchor constraintEqualToConstant:480],

        [hero.topAnchor constraintEqualToAnchor:_emptyOverlay.topAnchor constant:26],
        [hero.leadingAnchor constraintEqualToAnchor:_emptyOverlay.leadingAnchor constant:26],
        [hero.trailingAnchor constraintEqualToAnchor:_emptyOverlay.trailingAnchor constant:-26],

        [_statusBanner.topAnchor constraintEqualToAnchor:hero.bottomAnchor constant:14],
        [_statusBanner.leadingAnchor constraintEqualToAnchor:_emptyOverlay.leadingAnchor constant:26],
        [_statusBanner.trailingAnchor constraintEqualToAnchor:_emptyOverlay.trailingAnchor constant:-26],
        [_statusBanner.bottomAnchor constraintEqualToAnchor:_emptyOverlay.bottomAnchor constant:-26],
    ]];
}

#pragma mark - Device Discovery

- (void)pollTick:(NSTimer *)timer {
    if (_mirrorState != RLMirrorStateStreaming && _mirrorState != RLMirrorStateConnecting) {
        [self refreshAllDevices];
    }
    [self updateLiveStatsLabel];
}

- (void)updateLiveStatsLabel {
    if (![RLAppSettings shared].showLiveStats) {
        _statsLabel.hidden = YES;
        return;
    }
    _statsLabel.hidden = NO;
    if (_mirrorState == RLMirrorStateStreaming && _videoView.videoWidth > 0) {
        _statsLabel.stringValue = [NSString stringWithFormat:@"  %@ · %ux%u · %.1f fps · %@ · %@  ",
                                   _activeDeviceName,
                                   _videoView.videoWidth,
                                   _videoView.videoHeight,
                                   _videoView.currentFPS,
                                   _activeCodecLabel,
                                   _activeModeLabel];
    } else if (_mirrorState == RLMirrorStateWaitingAirPlay) {
        _statsLabel.stringValue = [NSString stringWithFormat:@"  AirPlay Receiver '%@' listening on Wi-Fi (port %u)  ",
                                   [RLAppSettings shared].airPlayName, _airPlayServer.boundPort];
    } else if (_mirrorState == RLMirrorStateConnecting) {
        _statsLabel.stringValue = [NSString stringWithFormat:@"  Connecting to %@...  ", _activeDeviceName];
    } else {
        _statsLabel.stringValue = @"  Ready · Pick a device & click Start Mirroring  ";
    }
}

- (void)refreshAllDevices {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableArray<RLDevice *> *usbAndAdb = [NSMutableArray array];

        // Apple USB Devices (CoreMediaIO / usbmuxd)
        [usbAndAdb addObjectsFromArray:[self->_appleUSB discoverAppleUSBDevices]];

        // Android USB & Wi-Fi Devices (ADB)
        RLADBClient *adb = [RLADBClient shared];
        BOOL hasAdb = ([adb findAdbExecutable] != nil);
        if (hasAdb) {
            [usbAndAdb addObjectsFromArray:[adb listDevices:nil]];
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            BOOL wifiPaired = [RLAppleHIDBridge hasAnyWiFiPairingRecord];
            self->_pairAppleWiFiBtn.title = wifiPaired ? @"✓ iPhone Wi-Fi Paired (Re-pair)" : @"⚡ Pair iPhone Wi-Fi (1× USB)";

            NSMutableArray<RLDevice *> *found = [NSMutableArray array];

            // Always include AirPlay Wi-Fi Receiver entry (built on main queue for thread safety)
            RLDevice *ap = [[RLDevice alloc] init];
            ap.deviceId = @"airplay-receiver";
            ap.displayName = [NSString stringWithFormat:@"%@ (AirPlay Wi-Fi)", [RLAppSettings shared].airPlayName];
            ap.modelName = @"iPhone / iPad";
            ap.osVersion = @"Same Wi-Fi · Zero Cable";
            ap.platform = RLPlatformApple;
            ap.transport = RLTransportWiFi;
            ap.isAuthorized = YES;
            ap.isAirPlayReceiver = YES;
            if (self->_firewallBlockingWiFi) {
                ap.statusText = @"⚠️ Blocked by macOS Firewall · Click Allow Wi-Fi";
            } else if (self->_airPlayServer.isRunning) {
                NSString *base = self->_localWiFiIP.length > 0
                    ? [NSString stringWithFormat:@"Listening on %@:%u", self->_localWiFiIP, self->_airPlayServer.boundPort]
                    : @"Listening on Wi-Fi (Control Center → Screen Mirroring)";
                ap.statusText = wifiPaired ? [base stringByAppendingString:@" · Wi-Fi HID ✓"] : base;
            } else {
                ap.statusText = wifiPaired ? @"Ready · AirPlay + Wi-Fi HID ✓" : @"Ready · AirPlay Receiver";
            }
            [found addObject:ap];
            [found addObjectsFromArray:usbAndAdb];

            self->_installAdbBtn.hidden = hasAdb;
            NSString *prevID = self->_selectedDevice.deviceId;
            self->_devices = found;
            [self->_deviceTable reloadData];
            NSInteger idxToSelect = 0;
            if (prevID) {
                for (NSUInteger i = 0; i < found.count; i++) {
                    if ([found[i].deviceId isEqualToString:prevID]) {
                        idxToSelect = (NSInteger)i;
                        break;
                    }
                }
            }
            if (found.count > 0) {
                self->_selectedDevice = found[(NSUInteger)idxToSelect];
                [self->_deviceTable selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)idxToSelect] byExtendingSelection:NO];
                [self refreshDeviceRowStyles];
            }
        });
    });
}

#pragma mark - Table DataSource / Delegate

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
    return (NSInteger)_devices.count;
}

- (nullable NSView *)tableView:(NSTableView *)tableView viewForTableColumn:(NSTableColumn *)tableColumn row:(NSInteger)row {
    RLDevice *dev = _devices[(NSUInteger)row];
    NSTableCellView *cell = [tableView makeViewWithIdentifier:@"DevCell" owner:self];
    if (!cell) {
        cell = [[NSTableCellView alloc] initWithFrame:NSMakeRect(0, 0, 224, 54)];
        cell.identifier = @"DevCell";
        cell.wantsLayer = YES;
        cell.layer.cornerRadius = 11;
        cell.layer.borderWidth = 1.0;

        NSTextField *title = [NSTextField labelWithString:@""];
        title.tag = 100;
        title.font = [NSFont systemFontOfSize:12.5 weight:NSFontWeightSemibold];
        title.textColor = [NSColor whiteColor];
        title.frame = NSMakeRect(12, 28, 200, 18);
        NSTextField *sub = [NSTextField labelWithString:@""];
        sub.tag = 101;
        sub.font = [NSFont systemFontOfSize:10.5 weight:NSFontWeightRegular];
        sub.textColor = [NSColor secondaryLabelColor];
        sub.frame = NSMakeRect(12, 8, 200, 16);
        [cell addSubview:title];
        [cell addSubview:sub];
    }
    [self applyCellSelectionStyle:cell selected:(tableView.selectedRow == row)];

    NSTextField *title = [cell viewWithTag:100];
    NSTextField *sub = [cell viewWithTag:101];
    NSString *icon = (dev.platform == RLPlatformApple)
        ? (dev.transport == RLTransportWiFi ? @"📡 " : @"🍎 ")
        : (dev.transport == RLTransportWiFi ? @"📶 " : @"🤖 ");
    title.stringValue = [icon stringByAppendingString:dev.displayName];
    sub.stringValue = dev.statusText;
    return cell;
}

- (void)applyCellSelectionStyle:(NSTableCellView *)cell selected:(BOOL)selected {
    cell.layer.backgroundColor = selected
        ? [NSColor colorWithRed:1.0 green:0.31 blue:0.64 alpha:0.16].CGColor
        : [NSColor colorWithWhite:1.0 alpha:0.05].CGColor;
    cell.layer.borderColor = selected
        ? [NSColor colorWithRed:1.0 green:0.31 blue:0.64 alpha:0.55].CGColor
        : [NSColor colorWithWhite:1.0 alpha:0.08].CGColor;
}

- (void)refreshDeviceRowStyles {
    NSInteger sel = _deviceTable.selectedRow;
    for (NSInteger i = 0; i < (NSInteger)_devices.count; i++) {
        NSTableCellView *cell = [_deviceTable viewAtColumn:0 row:i makeIfNecessary:NO];
        if (cell) {
            [self applyCellSelectionStyle:cell selected:(i == sel)];
        }
    }
}

- (void)tableViewSelectionDidChange:(NSNotification *)notification {
    NSInteger r = _deviceTable.selectedRow;
    if (r >= 0 && r < (NSInteger)_devices.count) {
        _selectedDevice = _devices[(NSUInteger)r];
    }
    [self refreshDeviceRowStyles];
}

#pragma mark - Background AirPlay & Firewall Check

- (void)startBackgroundAirPlayAndCheckFirewall {
    RLAppSettings *cfg = [RLAppSettings shared];
    if (!_airPlayServer.isRunning) {
        NSError *err = nil;
        [_airPlayServer startWithName:cfg.airPlayName port:cfg.airPlayPort allowHEVC:cfg.airPlayHEVC error:&err];
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *ip = [RLAirPlayServer primaryWiFiIPv4Address];
        uint16_t port = self->_airPlayServer.boundPort ?: cfg.airPlayPort;
        BOOL reachable = ip ? [RLAirPlayServer isLANReachableOnIP:ip port:port] : YES;
        BOOL fwOn = [RLAirPlayServer isMacOSFirewallEnabled];
        BOOL blocked = (ip != nil && !reachable && fwOn);
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_localWiFiIP = ip;
            self->_firewallBlockingWiFi = blocked;
            self->_fixFirewallBtn.hidden = !blocked;
            [self updateWelcomeBannerText];
            [self refreshAllDevices];
        });
    });
}

- (void)updateWelcomeBannerText {
    if (_mirrorState == RLMirrorStateStreaming) return;
    RLAppSettings *cfg = [RLAppSettings shared];
    NSString *ipHint = _localWiFiIP.length > 0
        ? [NSString stringWithFormat:@"%@:%u", _localWiFiIP, _airPlayServer.boundPort ?: cfg.airPlayPort]
        : @"same Wi-Fi";
    NSString *fwNote = _firewallBlockingWiFi
        ? @"\n⚠️ macOS Firewall is blocking incoming AirPlay connections! Click \"Allow Wi-Fi in macOS Firewall\" in the sidebar.\n"
        : @"";
    _statusBanner.stringValue = [NSString stringWithFormat:
        @"📡 iPhone / iPad (Wi-Fi AirPlay — Active on %@):\n"
        @"   Open Control Center → Screen Mirroring → tap \"%@\" on your iPhone/iPad.%@\n"
        @"🍎 iPhone / iPad (USB Cable):\n"
        @"   Plug in cable → unlock iPhone & tap Trust This Computer → select device in sidebar & press Start.\n\n"
        @"🤖 Android (USB & Wi-Fi):\n"
        @"   Enable USB Debugging (or click Wi-Fi / QR in sidebar) → select phone & press Start.",
        ipHint, cfg.airPlayName, fwNote];
}

- (void)fixFirewallClicked:(id)sender {
    NSString *errMsg = nil;
    if ([RLAirPlayServer authorizeAppInMacOSFirewallWithError:&errMsg]) {
        [self showToast:@"Ray-Link allowed in macOS Firewall! Refreshing AirPlay..."];
        [_airPlayServer stop];
        [self startBackgroundAirPlayAndCheckFirewall];
    } else {
        [self showToast:errMsg ?: @"Could not update macOS Firewall"];
    }
}

#pragma mark - Start / Stop Mirroring

- (void)toggleStartStop:(id)sender {
    if (_mirrorState == RLMirrorStateStreaming || _mirrorState == RLMirrorStateConnecting) {
        [self shutdownAllSessions];
        return;
    }
    if (!_selectedDevice) {
        [self showToast:@"Select a device from the list first"];
        return;
    }
    if (!_selectedDevice.isAuthorized) {
        [self showToast:_selectedDevice.statusText];
        return;
    }

    RLAppSettings *cfg = [RLAppSettings shared];
    [_videoView resetStream];
    if (!_selectedDevice.isAirPlayReceiver) {
        _emptyOverlay.hidden = YES;
    }

    if (_selectedDevice.isAirPlayReceiver) {
        _activeDeviceName = cfg.airPlayName;
        _activeModeLabel = @"AirPlay Wi-Fi";
        _activeCodecLabel = cfg.airPlayHEVC ? @"HEVC/H.264" : @"H.264";
        if (cfg.audioEnabled) {
            [_audioEngine startWithFormat:RLAudioStreamFormatAACELD44k error:nil];
        }
        [self startBackgroundAirPlayAndCheckFirewall];
        if (_firewallBlockingWiFi) {
            [self showToast:@"macOS Firewall is blocking Wi-Fi! Click 'Allow Wi-Fi in macOS Firewall'"];
        } else {
            [self showToast:[NSString stringWithFormat:@"AirPlay '%@' active — open Control Center → Screen Mirroring on iOS", cfg.airPlayName]];
        }
    } else if (_selectedDevice.platform == RLPlatformApple && _selectedDevice.avDeviceUniqueID) {
        [_airPlayServer stop];
        _activeDeviceName = _selectedDevice.displayName;
        _activeModeLabel = @"Apple USB";
        _activeCodecLabel = @"CoreMediaIO";
        _appleUSB.muted = !cfg.audioEnabled;
        NSError *err = nil;
        if (![_appleUSB startMirroringDeviceWithUniqueID:_selectedDevice.avDeviceUniqueID error:&err]) {
            [self showToast:err.localizedDescription ?: @"Apple USB capture failed"];
            [self shutdownAllSessions];
            return;
        }
        _mirrorState = RLMirrorStateConnecting;
        _startStopBtn.title = @"Stop Mirroring";
    } else if (_selectedDevice.platform == RLPlatformAndroid && _selectedDevice.adbSerial) {
        [_airPlayServer stop];
        _activeDeviceName = _selectedDevice.displayName;
        _activeModeLabel = (_selectedDevice.transport == RLTransportWiFi) ? @"Android Wi-Fi" : @"Android USB";
        _activeCodecLabel = cfg.preferHEVC ? @"H.265" : @"H.264";
        if (cfg.audioEnabled) {
            [_audioEngine startWithFormat:RLAudioStreamFormatPCM48kStereo error:nil];
        }
        _mirrorState = RLMirrorStateConnecting;
        _startStopBtn.title = @"Stop Mirroring";
        [_scrcpy startWithSerial:_selectedDevice.adbSerial settings:cfg];
    }
    [self updateLiveStatsLabel];
}

- (void)shutdownAllSessions {
    _iosScrollActive = NO;
    [_iosScrollEndTimer invalidate];
    _iosScrollEndTimer = nil;
    [_airPlayServer stop];
    [_appleUSB stopMirroring];
    [_appleHID stopSession];
    [_scrcpy stop];
    [_audioEngine stop];
    [_videoView resetStream];
    _mirrorState = RLMirrorStateIdle;
    _emptyOverlay.hidden = NO;
    _startStopBtn.title = @"Start Mirroring";
    [self startBackgroundAirPlayAndCheckFirewall];
    [self updateLiveStatsLabel];
}

- (void)pairAppleWiFiClicked:(id)sender {
    _pairAppleWiFiBtn.enabled = NO;
    [self showToast:@"Scanning USB iPhone/iPad for Wi-Fi Control setup..."];
    [_appleHID probeWithCompletion:^(RLAppleHIDProbeResult *res) {
        if (!res) {
            self->_pairAppleWiFiBtn.enabled = YES;
            NSAlert *a = [[NSAlert alloc] init];
            a.messageText = @"Apple Wi-Fi Helper Unavailable";
            a.informativeText = @"The raylink-apple-hid helper binary could not be launched from the app bundle.";
            [a runModal];
            return;
        }
        NSDictionary *firstUSB = res.usbDevices.firstObject;
        if (!firstUSB) {
            self->_pairAppleWiFiBtn.enabled = YES;
            NSAlert *a = [[NSAlert alloc] init];
            a.messageText = @"Connect iPhone / iPad via USB Once";
            a.informativeText = @"Plug your iPhone/iPad into this Mac using a USB cable, unlock it, tap 'Trust This Computer', turn ON Settings → Privacy & Security → Developer Mode (iOS 17+), then click again.";
            [a runModal];
            return;
        }
        if (![firstUSB[@"paired"] boolValue]) {
            self->_pairAppleWiFiBtn.enabled = YES;
            NSAlert *a = [[NSAlert alloc] init];
            a.messageText = @"Trust This Computer Required";
            a.informativeText = @"Unlock your iPhone/iPad and tap 'Trust' on the prompt, then click again.";
            [a runModal];
            return;
        }
        NSString *udid = firstUSB[@"udid"];
        [self->_appleHID prepareWiFiForUDID:udid statusUpdate:^(NSString *status) {
            [self showToast:status];
        } completion:^(BOOL success, NSString *message) {
            self->_pairAppleWiFiBtn.enabled = YES;
            [self showToast:message];
            [self refreshAllDevices];
            NSAlert *a = [[NSAlert alloc] init];
            a.messageText = success ? @"iPhone Wi-Fi Control Paired!" : @"iPhone Wi-Fi Pairing Failed";
            a.informativeText = success
                ? @"You can unplug the USB cable now.\n\nTo mirror & control wirelessly:\n1. Make sure Mac & iPhone are on the same Wi-Fi.\n2. Open Control Center → Screen Mirroring → tap Ray-Link."
                : (message ?: @"Ensure Developer Mode is ON and iPhone is unlocked.");
            [a runModal];
        }];
    }];
}

#pragma mark - Engine Delegates

- (void)airPlayServerDidChangeState:(RLMirrorState)state deviceName:(NSString *)deviceName {
    _mirrorState = state;
    if (deviceName.length > 0) _activeDeviceName = deviceName;
    if (state == RLMirrorStateStreaming) {
        _emptyOverlay.hidden = YES;
        _startStopBtn.title = @"Stop Mirroring";
        if (!_appleHID.isSessionActive && [RLAppleHIDBridge helperExecutablePath] != nil) {
            [_appleHID startSessionOverWiFi:YES udid:nil];
        }
    } else if (state == RLMirrorStateWaitingAirPlay) {
        _emptyOverlay.hidden = NO;
        _startStopBtn.title = @"Start Mirroring";
        [_audioEngine stop];
        [_appleHID stopSession];
        [self updateWelcomeBannerText];
    }
    [self updateLiveStatsLabel];
}

- (void)airPlayServerDidReceiveVideoConfig:(NSData *)atomData isHEVC:(BOOL)isHEVC width:(uint32_t)width height:(uint32_t)height {
    _activeCodecLabel = isHEVC ? @"HEVC" : @"H.264";
    [_videoView configureWithAtom:atomData isHEVC:isHEVC width:width height:height];
}

- (void)airPlayServerDidReceiveVideoFrame:(NSData *)avccFrame {
    [_videoView enqueueLengthPrefixedFrame:avccFrame];
}

- (void)airPlayServerDidReceiveAudioPacket:(NSData *)aacEldFrame {
    if ([RLAppSettings shared].audioEnabled && !_audioEngine.isRunning) {
        [_audioEngine startWithFormat:RLAudioStreamFormatAACELD44k error:nil];
    }
    if (_audioEngine.isRunning) {
        [_audioEngine enqueueAudioPacket:aacEldFrame];
    }
}

- (void)airPlayServerDidFailWithError:(NSString *)message {
    [self showToast:message];
}

- (void)appleUSBBridgeDidUpdateDevices:(NSArray<RLDevice *> *)devices {
    [self refreshAllDevices];
}

- (void)appleUSBBridgeDidOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer {
    [_videoView enqueueSampleBuffer:sampleBuffer];
}

- (void)appleUSBBridgeDidChangeState:(RLMirrorState)state message:(NSString *)message {
    _mirrorState = state;
    if (message.length > 0) _activeDeviceName = message;
    _emptyOverlay.hidden = (state == RLMirrorStateStreaming);
    if (state == RLMirrorStateStreaming && !_appleHID.isSessionActive && [RLAppleHIDBridge helperExecutablePath] != nil) {
        [_appleHID startSessionOverWiFi:NO udid:nil];
    }
    [self updateLiveStatsLabel];
}

- (void)appleHIDBridgeDidConnectOverWiFi:(BOOL)isWiFi udid:(NSString *)udid {
    _activeModeLabel = isWiFi ? @"AirPlay + Wi-Fi HID" : @"Apple USB + HID";
    [self showToast:isWiFi ? @"iPhone Wi-Fi Mouse & Keyboard Control Active!" : @"iPhone USB Mouse & Keyboard Control Active!"];
    [self updateLiveStatsLabel];
}

- (void)appleHIDBridgeDidReceiveStatus:(NSString *)message {
    [self showToast:message];
}

- (void)appleHIDBridgeDidDisconnectWithError:(NSString *)errorMessage {
    if (errorMessage.length > 0 && _mirrorState == RLMirrorStateStreaming) {
        [self showToast:errorMessage];
    }
}

- (void)scrcpyDidChangeState:(RLMirrorState)state message:(NSString *)message {
    _mirrorState = state;
    if (state == RLMirrorStateStreaming) {
        if (message.length > 0) _activeDeviceName = message;
        _emptyOverlay.hidden = YES;
    } else if (state == RLMirrorStateError) {
        [self showToast:message ?: @"Android mirroring stopped"];
        [self shutdownAllSessions];
    }
    [self updateLiveStatsLabel];
}

- (void)scrcpyDidReceiveVideoPacket:(NSData *)packet isHEVC:(BOOL)isHEVC isConfig:(BOOL)isConfig width:(uint32_t)width height:(uint32_t)height {
    [_videoView enqueueAnnexBPacket:packet isHEVC:isHEVC isConfig:isConfig width:width height:height];
}

- (void)scrcpyDidReceiveAudioPCM:(NSData *)pcmData {
    [_audioEngine enqueueAudioPacket:pcmData];
}

- (void)scrcpyDidReceiveDeviceClipboard:(NSString *)text {
    [[RLVisionOCR shared] copyTextToPasteboard:text];
    [self showToast:@"Synced clipboard from Android"];
}

#pragma mark - Touch, Keyboard & Drag-Drop

- (void)mirrorViewDidTouchAction:(uint8_t)action normalizedX:(float)u normalizedY:(float)v {
    if (_scrcpy.isRunning) {
        [_scrcpy sendTouchAction:action normalizedX:u normalizedY:v];
    } else if (_appleHID.isSessionActive) {
        BOOL landscape = (_videoView.videoWidth > _videoView.videoHeight);
        BOOL contact = (action != 1); // 0=DOWN, 2=MOVE -> contact=YES; 1=UP -> contact=NO
        [_appleHID sendTouchContact:contact normalizedU:u normalizedV:v isLandscape:landscape];
    }
}

- (void)mirrorViewDidScrollDeltaX:(float)dx deltaY:(float)dy normalizedX:(float)u normalizedY:(float)v {
    if (_scrcpy.isRunning) {
        [_scrcpy sendScrollDeltaX:dx deltaY:dy normalizedX:u normalizedY:v];
    } else if (_appleHID.isSessionActive) {
        if (fabsf(dx) < 0.01f && fabsf(dy) < 0.01f) return;
        BOOL landscape = (_videoView.videoWidth > _videoView.videoHeight);
        if (!_iosScrollActive) {
            _iosScrollActive = YES;
            _iosScrollU = fmaxf(0.06f, fminf(0.94f, u));
            _iosScrollV = fmaxf(0.08f, fminf(0.92f, v));
            [_appleHID sendTouchContact:YES normalizedU:_iosScrollU normalizedV:_iosScrollV isLandscape:landscape];
        }
        _iosScrollU = fmaxf(0.04f, fminf(0.96f, _iosScrollU + dx * 0.003f));
        _iosScrollV = fmaxf(0.06f, fminf(0.94f, _iosScrollV + dy * 0.003f));
        [_appleHID sendTouchContact:YES normalizedU:_iosScrollU normalizedV:_iosScrollV isLandscape:landscape];

        [_iosScrollEndTimer invalidate];
        __weak typeof(self) weakSelf = self;
        _iosScrollEndTimer = [NSTimer scheduledTimerWithTimeInterval:0.11 repeats:NO block:^(NSTimer * _Nonnull t) {
            __strong typeof(weakSelf) s = weakSelf;
            if (!s || !s->_iosScrollActive) return;
            s->_iosScrollActive = NO;
            BOOL ls = (s->_videoView.videoWidth > s->_videoView.videoHeight);
            [s->_appleHID sendTouchContact:NO normalizedU:s->_iosScrollU normalizedV:s->_iosScrollV isLandscape:ls];
        }];
    }
}

- (void)mirrorViewDidPressKey:(NSEvent *)event isDown:(BOOL)isDown {
    if (_scrcpy.isRunning) {
        if (!isDown) return;
        if ((event.modifierFlags & NSEventModifierFlagCommand) && [event.charactersIgnoringModifiers.lowercaseString isEqualToString:@"v"]) {
            [self btnPasteClipboard:nil];
            return;
        }
        unsigned short kc = event.keyCode;
        int32_t androidKC = 0;
        if (kc == 36) androidKC = 66;
        else if (kc == 51) androidKC = 67;
        else if (kc == 53) androidKC = 111;
        else if (kc == 48) androidKC = 61;
        else if (kc == 123) androidKC = 21;
        else if (kc == 124) androidKC = 22;
        else if (kc == 125) androidKC = 20;
        else if (kc == 126) androidKC = 19;

        if (androidKC != 0) {
            [_scrcpy sendKeyTap:androidKC meta:0];
        } else if (event.characters.length > 0 && !(event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl))) {
            [_scrcpy sendText:event.characters];
        }
        return;
    }

    if (_appleHID.isSessionActive) {
        if (!isDown) return;
        if (event.modifierFlags & NSEventModifierFlagCommand) {
            NSString *ch = event.charactersIgnoringModifiers.lowercaseString;
            if ([ch isEqualToString:@"c"]) { [_appleHID sendAction:@"copy" text:nil]; return; }
            if ([ch isEqualToString:@"v"]) { [self btnPasteClipboard:nil]; return; }
            if ([ch isEqualToString:@"x"]) { [_appleHID sendAction:@"cut" text:nil]; return; }
            if ([ch isEqualToString:@"a"]) { [_appleHID sendAction:@"select-all" text:nil]; return; }
            if ([ch isEqualToString:@"z"]) { [_appleHID sendAction:@"undo" text:nil]; return; }
            if ([ch isEqualToString:@"h"]) { [_appleHID sendButton:@"home"]; return; }
            if ([ch isEqualToString:@"k"]) { [_appleHID sendAction:@"toggle-keyboard" text:nil]; return; }
            return;
        }
        unsigned short kc = event.keyCode;
        uint8_t hidUsage = 0;
        if (kc == 36) hidUsage = 0x28;       // Return
        else if (kc == 51) hidUsage = 0x2A;  // Backspace
        else if (kc == 53) hidUsage = 0x29;  // Escape
        else if (kc == 48) hidUsage = 0x2B;  // Tab
        else if (kc == 123) hidUsage = 0x50; // Left
        else if (kc == 124) hidUsage = 0x4F; // Right
        else if (kc == 125) hidUsage = 0x51; // Down
        else if (kc == 126) hidUsage = 0x52; // Up

        if (hidUsage != 0) {
            [_appleHID sendHIDUsages:@[@(hidUsage)]];
            [_appleHID sendHIDUsages:@[]];
        } else if (event.characters.length > 0 && !(event.modifierFlags & NSEventModifierFlagControl)) {
            [_appleHID sendText:event.characters];
        }
    }
}

- (void)mirrorViewDidDropFiles:(NSArray<NSURL *> *)urls {
    NSString *serial = _scrcpy.activeSerial ?: _selectedDevice.adbSerial;
    if (!serial || _selectedDevice.platform != RLPlatformAndroid) {
        [self showToast:@"File drop supports Android (APK install & /sdcard/Download push)"];
        return;
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        RLADBClient *adb = [RLADBClient shared];
        for (NSURL *url in urls) {
            BOOL isAPK = [url.pathExtension.lowercaseString isEqualToString:@"apk"];
            dispatch_async(dispatch_get_main_queue(), ^{
                [self showToast:isAPK ? [NSString stringWithFormat:@"Installing %@...", url.lastPathComponent]
                                      : [NSString stringWithFormat:@"Sending %@ to Downloads...", url.lastPathComponent]];
            });
            NSError *err = nil;
            BOOL ok = isAPK
                ? [adb installAPKAtURL:url serial:serial error:&err]
                : [adb pushFileURL:url toRemoteDir:@"/sdcard/Download" serial:serial progress:nil error:&err];
            dispatch_async(dispatch_get_main_queue(), ^{
                [self showToast:ok ? [NSString stringWithFormat:@"Done: %@", url.lastPathComponent]
                                   : (err.localizedDescription ?: @"Transfer failed")];
            });
        }
    });
}

#pragma mark - Quick Actions & Shortcuts

- (void)btnHome:(id)sender {
    if (_scrcpy.isRunning) [_scrcpy sendKeyTap:3 meta:0];
    else if (_appleHID.isSessionActive) [_appleHID sendButton:@"home"];
}
- (void)btnBack:(id)sender {
    if (_scrcpy.isRunning) [_scrcpy sendBackOrScreenOn];
    else if (_appleHID.isSessionActive) [_appleHID sendButton:@"home"];
}
- (void)btnNotifications:(id)sender { if (_scrcpy.isRunning) [_scrcpy sendExpandNotifications]; }
- (void)btnQuickSettings:(id)sender { if (_scrcpy.isRunning) [_scrcpy sendExpandSettings]; }
- (void)btnLock:(id)sender {
    if (_scrcpy.isRunning) [_scrcpy sendKeyTap:26 meta:0];
    else if (_appleHID.isSessionActive) [_appleHID sendAction:@"lock" text:nil];
}

- (void)btnStealthDim:(id)sender {
    if (_scrcpy.isRunning) {
        _stealthDimmed = !_stealthDimmed;
        [_scrcpy sendSetDisplayPower:!_stealthDimmed];
        [self showToast:_stealthDimmed ? @"Device screen dimmed (0%)" : @"Device screen restored"];
    } else if (_appleHID.isSessionActive) {
        [_appleHID sendAction:@"stealth" text:nil];
    }
}

- (void)btnPasteClipboard:(id)sender {
    NSString *clip = [[NSPasteboard generalPasteboard] stringForType:NSPasteboardTypeString];
    if (clip.length > 0 && _scrcpy.isRunning) {
        [_scrcpy sendSetClipboard:clip paste:YES];
        [self showToast:@"Pasted Mac clipboard to device"];
    } else if (clip.length > 0 && _appleHID.isSessionActive) {
        [_appleHID sendAction:@"paste-pc" text:clip];
        [self showToast:@"Typed Mac clipboard to iPhone"];
    }
}

- (void)toggleRotate {
    _videoView.rotationDegrees = (_videoView.rotationDegrees + 90) % 360;
    if (_scrcpy.isRunning && _videoView.rotationDegrees == 0) {
        [_scrcpy sendRotateDevice];
    }
    [self showToast:_videoView.rotationDegrees == 0
        ? @"Display rotation reset (0°)"
        : [NSString stringWithFormat:@"Display rotated %ld° (⌘R)", (long)_videoView.rotationDegrees]];
}

- (void)toggleMute {
    BOOL newMute = !_audioEngine.muted;
    _audioEngine.muted = newMute;
    _appleUSB.muted = newMute;
    _muteBtn.title = newMute ? @"🔇" : @"🔊";
    [self showToast:newMute ? @"Sound muted" : @"Sound unmuted"];
}

- (void)toggleOBSBorderlessMode {
    BOOL clean = (_sidebarWidthConstraint.constant > 0);
    _sidebarWidthConstraint.constant = clean ? 0 : 258;
    _sidebarView.hidden = clean;
    _statsLabel.hidden = clean || ![RLAppSettings shared].showLiveStats;
    [self showToast:clean ? @"OBS Clean Window enabled (⌘B to restore)" : @"Sidebar restored"];
}

- (void)triggerOCRCopy {
    [_videoView captureCurrentFrame:^(CGImageRef image) {
        if (!image) {
            [self showToast:@"No active video frame for OCR"];
            return;
        }
        [[RLVisionOCR shared] recognizeTextInCGImage:image completion:^(NSString *text, NSError *error) {
            if (text.length > 0) {
                [self showToast:[NSString stringWithFormat:@"Copied %lu chars via Apple Vision OCR", (unsigned long)text.length]];
            } else {
                [self showToast:@"No readable text detected on screen"];
            }
        }];
    }];
}

- (void)triggerSnapshot {
    [_videoView captureCurrentFrame:^(CGImageRef image) {
        if (!image) {
            [self showToast:@"No active video frame to capture"];
            return;
        }
        NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:image];
        NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        if (!png) return;
        NSString *desktop = NSSearchPathForDirectoriesInDomains(NSDesktopDirectory, NSUserDomainMask, YES).firstObject ?: NSHomeDirectory();
        NSDateFormatter *df = [[NSDateFormatter alloc] init];
        df.dateFormat = @"yyyyMMdd-HHmmss";
        NSString *fname = [NSString stringWithFormat:@"Ray-Link-%@.png", [df stringFromDate:[NSDate date]]];
        NSString *outPath = [desktop stringByAppendingPathComponent:fname];
        if ([png writeToFile:outPath atomically:YES]) {
            [self showToast:[NSString stringWithFormat:@"Saved snapshot: %@", fname]];
        }
    }];
}

- (void)installAdbClicked:(id)sender {
    _installAdbBtn.enabled = NO;
    [[RLADBClient shared] installOfficialPlatformToolsWithProgress:^(double p, NSString *status) {
        [self showToast:status];
    } completion:^(BOOL success, NSString *errMsg) {
        self->_installAdbBtn.enabled = YES;
        [self showToast:success ? @"Google ADB installed! Refreshing devices..." : (errMsg ?: @"ADB install failed")];
        [self refreshAllDevices];
    }];
}

#pragma mark - Wireless ADB & QR Pairing Modal

- (void)openWirelessWiFiSheet {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"Android Wireless Setup (Same Wi-Fi)";
    alert.informativeText = @"Scan QR in Developer options → Wireless debugging → Pair device with QR code, OR enter an IP:port + 6-digit pairing code, OR switch a USB phone to Wi-Fi.";
    [alert addButtonWithTitle:@"Close"];
    [alert addButtonWithTitle:@"Switch USB Phone → Wi-Fi"];
    [alert addButtonWithTitle:@"Pair / Connect IP"];

    NSView *box = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 380, 270)];

    // Generate random QR pairing token
    _qrTokenName = [NSString stringWithFormat:@"raylink-%06u", arc4random_uniform(999999)];
    _qrTokenPass = [NSString stringWithFormat:@"%06u", arc4random_uniform(999999)];
    NSString *qrPayload = [RLADBClient wirelessQRPayloadWithName:_qrTokenName password:_qrTokenPass];
    CIImage *ciQR = [CIFilter filterWithName:@"CIQRCodeGenerator"
                         withInputParameters:@{@"inputMessage": [qrPayload dataUsingEncoding:NSUTF8StringEncoding],
                                               @"inputCorrectionLevel": @"M"}].outputImage;
    NSImageView *qrView = [[NSImageView alloc] initWithFrame:NSMakeRect(105, 86, 170, 170)];
    if (ciQR) {
        CGAffineTransform scale = CGAffineTransformMakeScale(8.0, 8.0);
        CIImage *scaled = [ciQR imageByApplyingTransform:scale];
        NSCIImageRep *rep = [NSCIImageRep imageRepWithCIImage:scaled];
        NSImage *img = [[NSImage alloc] initWithSize:rep.size];
        [img addRepresentation:rep];
        qrView.image = img;
    }

    NSTextField *ipField = [[NSTextField alloc] initWithFrame:NSMakeRect(10, 44, 220, 26)];
    ipField.placeholderString = @"192.168.1.25:37099";
    NSTextField *codeField = [[NSTextField alloc] initWithFrame:NSMakeRect(240, 44, 130, 26)];
    codeField.placeholderString = @"6-digit code (opt)";
    NSTextField *qrHint = [NSTextField labelWithString:@"Waiting for QR scan on same Wi-Fi..."];
    qrHint.alignment = NSTextAlignmentCenter;
    qrHint.font = [NSFont systemFontOfSize:11];
    qrHint.frame = NSMakeRect(10, 10, 360, 20);

    [box addSubview:qrView];
    [box addSubview:ipField];
    [box addSubview:codeField];
    [box addSubview:qrHint];
    alert.accessoryView = box;

    // Poll mDNS for QR scan auto-pairing
    [_qrPollTimer invalidate];
    _qrPollTimer = [NSTimer scheduledTimerWithTimeInterval:1.5 repeats:YES block:^(NSTimer * _Nonnull t) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
            RLADBClient *adb = [RLADBClient shared];
            NSArray<RLMdnsServiceInfo *> *svcs = [adb mdnsServices];
            for (RLMdnsServiceInfo *s in svcs) {
                if ([s.name isEqualToString:self->_qrTokenName] && [s.kind containsString:@"_adb-tls-pairing"]) {
                    NSString *reply = nil;
                    if ([adb pairWiFiEndpoint:s.host port:s.port code:self->_qrTokenPass replyOut:&reply]) {
                        for (RLMdnsServiceInfo *c in [adb mdnsServices]) {
                            if ([c.host isEqualToString:s.host] && [c.kind containsString:@"_adb-tls-connect"]) {
                                [adb connectWiFiEndpoint:c.host port:c.port replyOut:nil];
                            }
                        }
                        dispatch_async(dispatch_get_main_queue(), ^{
                            [t invalidate];
                            qrHint.stringValue = [NSString stringWithFormat:@"Paired %@!", s.host];
                            [self refreshAllDevices];
                        });
                    }
                }
            }
        });
    }];

    NSModalResponse resp = [alert runModal];
    [_qrPollTimer invalidate];
    _qrPollTimer = nil;

    if (resp == NSAlertSecondButtonReturn) {
        // Switch USB -> Wi-Fi
        NSString *serial = _selectedDevice.adbSerial;
        if (!serial || _selectedDevice.platform != RLPlatformAndroid || _selectedDevice.transport != RLTransportUSB) {
            [self showToast:@"Select a USB-connected Android device first"];
            return;
        }
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSError *err = nil;
            NSString *ep = [[RLADBClient shared] switchUSBDeviceToWiFi:serial error:&err];
            dispatch_async(dispatch_get_main_queue(), ^{
                [self showToast:ep ? [NSString stringWithFormat:@"Switched to Wi-Fi: %@ (unplug cable!)", ep]
                                   : (err.localizedDescription ?: @"Failed to switch to Wi-Fi")];
                [self refreshAllDevices];
            });
        });
    } else if (resp == NSAlertThirdButtonReturn) {
        NSString *host = @"";
        uint16_t port = 0;
        if (![RLADBClient parseEndpoint:ipField.stringValue outHost:&host outPort:&port]) {
            [self showToast:@"Enter host:port (e.g. 192.168.1.25:5555)"];
            return;
        }
        NSString *code = [codeField.stringValue stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSString *reply = nil;
            BOOL ok = NO;
            if (code.length == 6) {
                ok = [[RLADBClient shared] pairWiFiEndpoint:host port:port code:code replyOut:&reply];
            } else {
                ok = [[RLADBClient shared] connectWiFiEndpoint:host port:port replyOut:&reply];
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                [self showToast:reply ?: (ok ? @"Connected" : @"Failed")];
                [self refreshAllDevices];
            });
        });
    }
}

#pragma mark - Android Apps Launcher Sheet

- (void)openAndroidAppsSheet {
    NSString *serial = _scrcpy.activeSerial ?: _selectedDevice.adbSerial;
    if (!serial || _selectedDevice.platform != RLPlatformAndroid) {
        [self showToast:@"Select or mirror an Android device to browse apps"];
        return;
    }
    NSArray<RLAndroidApp *> *apps = [[RLADBClient shared] listLaunchableAppsForSerial:serial];
    if (apps.count == 0) {
        [self showToast:@"No 3rd-party Android apps returned"];
        return;
    }
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = [NSString stringWithFormat:@"Android Apps (%lu)", (unsigned long)apps.count];
    alert.informativeText = @"Pick an app to launch on your phone:";
    NSPopUpButton *popup = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 0, 320, 28) pullsDown:NO];
    for (RLAndroidApp *a in apps) {
        [popup addItemWithTitle:[NSString stringWithFormat:@"%@ (%@)", a.label, a.packageName]];
    }
    alert.accessoryView = popup;
    [alert addButtonWithTitle:@"Launch"];
    [alert addButtonWithTitle:@"Cancel"];
    if ([alert runModal] == NSAlertFirstButtonReturn) {
        NSInteger idx = popup.indexOfSelectedItem;
        if (idx >= 0 && idx < (NSInteger)apps.count) {
            RLAndroidApp *chosen = apps[(NSUInteger)idx];
            if (_scrcpy.isRunning) {
                [_scrcpy sendStartApp:chosen.packageName];
            } else {
                [[RLADBClient shared] launchPackage:chosen.packageName serial:serial];
            }
            [self showToast:[NSString stringWithFormat:@"Launching %@", chosen.label]];
        }
    }
}

#pragma mark - Settings Sheet

- (void)openSettingsSheet {
    RLAppSettings *cfg = [RLAppSettings shared];
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"Ray-Link Settings";
    alert.informativeText = @"Configure video quality, AirPlay receiver, sound, and window behavior.";
    [alert addButtonWithTitle:@"Save"];
    [alert addButtonWithTitle:@"Cancel"];

    NSView *panel = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 380, 240)];

    NSTextField *nameLbl = [NSTextField labelWithString:@"AirPlay Name:"];
    nameLbl.frame = NSMakeRect(0, 206, 130, 20);
    NSTextField *nameField = [[NSTextField alloc] initWithFrame:NSMakeRect(135, 204, 240, 24)];
    nameField.stringValue = cfg.airPlayName;

    NSTextField *resLbl = [NSTextField labelWithString:@"Android Max Size:"];
    resLbl.frame = NSMakeRect(0, 172, 130, 20);
    NSPopUpButton *resPop = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(135, 170, 240, 24) pullsDown:NO];
    [resPop addItemsWithTitles:@[@"1920 px (Recommended)", @"1440 px", @"1080 px", @"Native (0)"]];
    if (cfg.maxSize == 1440) [resPop selectItemAtIndex:1];
    else if (cfg.maxSize == 1080) [resPop selectItemAtIndex:2];
    else if (cfg.maxSize == 0) [resPop selectItemAtIndex:3];

    NSTextField *fpsLbl = [NSTextField labelWithString:@"Android Max FPS:"];
    fpsLbl.frame = NSMakeRect(0, 138, 130, 20);
    NSPopUpButton *fpsPop = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(135, 136, 240, 24) pullsDown:NO];
    [fpsPop addItemsWithTitles:@[@"60 fps", @"90 fps", @"120 fps"]];
    if (cfg.maxFps == 90) [fpsPop selectItemAtIndex:1];
    else if (cfg.maxFps == 120) [fpsPop selectItemAtIndex:2];

    NSButton *hevcAndroid = [NSButton checkboxWithTitle:@"Prefer H.265 (HEVC) on Android" target:nil action:nil];
    hevcAndroid.state = cfg.preferHEVC ? NSControlStateValueOn : NSControlStateValueOff;
    hevcAndroid.frame = NSMakeRect(0, 102, 360, 22);

    NSButton *hevcAirPlay = [NSButton checkboxWithTitle:@"Allow HEVC in AirPlay Receiver" target:nil action:nil];
    hevcAirPlay.state = cfg.airPlayHEVC ? NSControlStateValueOn : NSControlStateValueOff;
    hevcAirPlay.frame = NSMakeRect(0, 76, 360, 22);

    NSButton *audioChk = [NSButton checkboxWithTitle:@"Enable Synced Audio on Mac" target:nil action:nil];
    audioChk.state = cfg.audioEnabled ? NSControlStateValueOn : NSControlStateValueOff;
    audioChk.frame = NSMakeRect(0, 50, 360, 22);

    NSButton *statsChk = [NSButton checkboxWithTitle:@"Show Live FPS & Codec HUD" target:nil action:nil];
    statsChk.state = cfg.showLiveStats ? NSControlStateValueOn : NSControlStateValueOff;
    statsChk.frame = NSMakeRect(0, 24, 360, 22);

    NSButton *topChk = [NSButton checkboxWithTitle:@"Keep Window Always on Top" target:nil action:nil];
    topChk.state = cfg.alwaysOnTop ? NSControlStateValueOn : NSControlStateValueOff;
    topChk.frame = NSMakeRect(0, 0, 360, 22);

    for (NSView *v in @[nameLbl, nameField, resLbl, resPop, fpsLbl, fpsPop, hevcAndroid, hevcAirPlay, audioChk, statsChk, topChk]) {
        [panel addSubview:v];
    }
    alert.accessoryView = panel;

    if ([alert runModal] == NSAlertFirstButtonReturn) {
        cfg.airPlayName = nameField.stringValue.length > 0 ? nameField.stringValue : @"Ray-Link";
        NSInteger ri = resPop.indexOfSelectedItem;
        cfg.maxSize = (ri == 1) ? 1440 : (ri == 2) ? 1080 : (ri == 3) ? 0 : 1920;
        NSInteger fi = fpsPop.indexOfSelectedItem;
        cfg.maxFps = (fi == 1) ? 90 : (fi == 2) ? 120 : 60;
        cfg.preferHEVC = (hevcAndroid.state == NSControlStateValueOn);
        cfg.airPlayHEVC = (hevcAirPlay.state == NSControlStateValueOn);
        cfg.audioEnabled = (audioChk.state == NSControlStateValueOn);
        cfg.showLiveStats = (statsChk.state == NSControlStateValueOn);
        cfg.alwaysOnTop = (topChk.state == NSControlStateValueOn);
        [cfg save];
        self.window.level = cfg.alwaysOnTop ? NSFloatingWindowLevel : NSNormalWindowLevel;
        [self updateLiveStatsLabel];
        [self refreshAllDevices];
        [self showToast:@"Settings saved"];
    }
}

#pragma mark - Toast Helper

- (void)showToast:(NSString *)message {
    if (message.length == 0) return;
    _toastLabel.stringValue = [NSString stringWithFormat:@"  %@  ", message];
    _toastLabel.hidden = NO;
    [_toastTimer invalidate];
    _toastTimer = [NSTimer scheduledTimerWithTimeInterval:3.2 repeats:NO block:^(NSTimer * _Nonnull timer) {
        self->_toastLabel.hidden = YES;
    }];
}

@end
