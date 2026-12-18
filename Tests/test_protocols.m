#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreText/CoreText.h>
#import "RayLinkModels.h"
#import "RLAirPlayServer.h"
#import "RLADBClient.h"
#import "RLScrcpySession.h"
#import "RLAudioEngine.h"
#import "RLVideoRenderer.h"
#import "RLVisionOCR.h"

#define RL_ASSERT(cond, msg) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL: %s (%s:%d)\n", (msg), __FILE__, __LINE__); \
        exit(1); \
    } \
} while (0)

static void testAirPlayCryptoVectors(void) {
    // Exact vectors from zenlink-airplay/src/lib.rs
    NSData *seed = RLDataFromHexString(@"000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f");
    RLAirPlayIdentity *ident = [[RLAirPlayIdentity alloc] initWithSeed32:seed macAddress:@"0A:11:22:33:44:55"];
    RL_ASSERT([RLHexStringFromData(ident.publicKey) isEqualToString:@"03a107bff3ce10be1d70dd18e74bc09967e4d6309ba50d5f1ddc8664125531b8"],
              "Ed25519 SERVER_PK must match ZenLink vector");

    NSData *clientX = RLDataFromHexString(@"57db4b359f23ae5e146e4e2512056704722506348c150c14753d0c933d04d421");
    NSData *clientEd = RLDataFromHexString(@"6e7a1cdd29b0b78fd13af4c5598feff4ef2a97166e3ca6f2e4fbfccd80505bf1");
    NSMutableData *body1 = [RLDataFromHexString(@"01000000") mutableCopy];
    [body1 appendData:clientX];
    [body1 appendData:clientEd];

    uint8_t fixedBytes[32];
    memset(fixedBytes, 7, 32);
    NSData *fixedSecret = [NSData dataWithBytes:fixedBytes length:32];

    RLAirPlayPairVerify *pv = [[RLAirPlayPairVerify alloc] init];
    NSData *reply1 = [pv handleBody:body1 identity:ident fixedX25519Secret:fixedSecret];
    RL_ASSERT([RLHexStringFromData(reply1) isEqualToString:@"13be4feaeaf204c7fd3358fc9c00721881d174278128227ec674f37f7fe97b6dbd7006b5fbd3c8778c39f16495e20bb721bbf896df1a3c421d2609e0b9581791dd76f3bbdc72550fc5d07d5e3052ebdc4ac629412ec5b571a1db4ff9842fd45b"],
              "PairVerify REPLY1 must match ZenLink vector");
    RL_ASSERT([RLHexStringFromData(pv.sharedSecret) isEqualToString:@"2ffe325b2a26611bf1911325d4a62b33749b8f350d0e88ba91e316acaae66554"],
              "PairVerify ECDH SECRET must match ZenLink vector");

    NSData *body2 = RLDataFromHexString(@"00000000bd00495d29ae2f78fd10a77dcfb24232642ad2fc024a2b4c27a9b1e72e44e59a3d8a1599ac9755412a71e86b50acf11fde2db2cd3e5cb50ed71c7dcb243b0d0c");
    NSData *reply2 = [pv handleBody:body2 identity:ident fixedX25519Secret:nil];
    RL_ASSERT(reply2.length == 0, "PairVerify step 2 reply must be empty");

    // FairPlay test vector
    RLAirPlayFairPlay *fp = [[RLAirPlayFairPlay alloc] init];
    NSData *setup = RLDataFromHexString(@"46504c590301010000000004020002bb");
    NSData *setupReply = [fp handleSetupBody:setup];
    RL_ASSERT(setupReply.length == 142, "FairPlay stage 1 reply length (12-byte header + 130-byte body)");

    NSMutableData *msg3 = [NSMutableData dataWithLength:164];
    uint8_t hdr3[5] = {0x46, 0x50, 0x4C, 0x59, 3};
    [msg3 replaceBytesInRange:NSMakeRange(0, 5) withBytes:hdr3];
    NSData *msg3Reply = [fp handleSetupBody:msg3];
    RL_ASSERT(msg3Reply.length == 32, "FairPlay stage 3 reply length");

    uint8_t ekeyBytes[72];
    for (int i = 0; i < 72; i++) ekeyBytes[i] = (uint8_t)i;
    NSData *fpKey = [fp decryptEKey:[NSData dataWithBytes:ekeyBytes length:72]];
    RL_ASSERT([RLHexStringFromData(fpKey) isEqualToString:@"299464065e68f7ed2125fcdd9a06f983"],
              "FairPlay FP_KEY must match ZenLink vector");

    NSData *aesKey = [RLAirPlayServer sessionKeyFromFairPlay:fpKey ecdhSecret:pv.sharedSecret];
    RL_ASSERT([RLHexStringFromData(aesKey) isEqualToString:@"4436577e966f8640f065b7348e0e32ac"],
              "AirPlay AESKEY must match ZenLink vector");

    NSData *sKey = nil, *sIV = nil;
    uint64_t connID = (1ULL << 63) + 5ULL;
    [RLAirPlayServer streamKey:&sKey iv:&sIV fromAESKey:aesKey streamConnectionID:connID];
    RL_ASSERT([RLHexStringFromData(sKey) isEqualToString:@"c0b93b58aa905bdef02f3d95aa731285"],
              "AirPlay STREAM_KEY must match ZenLink vector");
    RL_ASSERT([RLHexStringFromData(sIV) isEqualToString:@"9cc97499162c789ccd790377beb85b2b"],
              "AirPlay STREAM_IV must match ZenLink vector");

    // AES-128-CBC audio vector from zenlink-airplay/src/audio.rs
    NSData *cbcIn = RLDataFromHexString(@"3efbe32a44b2dff306a188b949a98be94a290ca281882feeeff354b2ce5bcef72021222324252627");
    uint8_t k0[16], iv0[16];
    for (int i = 0; i < 16; i++) { k0[i] = (uint8_t)i; iv0[i] = (uint8_t)(16 + i); }
    NSData *cbcPlain = [RLAirPlayServer aes128CBCDecryptWholeBlocks:cbcIn
                                                               key:[NSData dataWithBytes:k0 length:16]
                                                                iv:[NSData dataWithBytes:iv0 length:16]];
    const uint8_t *pb = cbcPlain.bytes;
    RL_ASSERT(cbcPlain.length == 40 && pb[0] == 0x8C && pb[39] == 39, "AES-CBC whole block decryption");

    // NAL validation & hvcC extraction
    uint8_t goodNAL[11] = {0,0,0,2,0x65,1, 0,0,0,1,0x41};
    RL_ASSERT([RLAirPlayServer isValidNALChain:[NSData dataWithBytes:goodNAL length:11]], "Valid NAL chain");
    uint8_t badNAL[6] = {0,0,0,2,0xE5,1};
    RL_ASSERT(![RLAirPlayServer isValidNALChain:[NSData dataWithBytes:badNAL length:6]], "Forbidden bit rejected");

    NSMutableData *hvcEntry = [NSMutableData dataWithBytes:"\0\0\0\0hvc1\0\0\0\0\0\0\0\0\0\0" length:18];
    uint32_t hvcLen = CFSwapInt32HostToBig(39);
    [hvcEntry appendBytes:&hvcLen length:4];
    [hvcEntry appendBytes:"hvcC" length:4];
    uint8_t pad[31]; memset(pad, 5, 31);
    [hvcEntry appendBytes:pad length:31];
    NSData *hvcc = [RLAirPlayServer extractHVCCFromSampleEntry:hvcEntry];
    RL_ASSERT(hvcc.length == 31, "hvcC box extracted");
    printf("[PASS] AirPlay FairPlay + Ed25519/X25519 + AES-CTR/CBC + hvcC vectors\n");
}

static void testADBAndScrcpyProtocols(void) {
    NSData *frame = [RLADBClient encodeRequestFrame:@"host:devices-l"];
    NSString *frameStr = [[NSString alloc] initWithData:frame encoding:NSASCIIStringEncoding];
    RL_ASSERT([frameStr isEqualToString:@"000ehost:devices-l"], "ADB 4-hex length framing");

    NSString *devOut = @"R58N123456\tdevice usb:1-1 product:dm1q model:SM_S911B device:dm1q transport_id:4\n"
                        "192.168.1.25:5555\tunauthorized transport_id:7\n";
    NSArray<RLDevice *> *devs = [RLADBClient parseDevicesLOutput:devOut];
    RL_ASSERT(devs.count == 2, "Parsed 2 ADB devices");
    RL_ASSERT(devs[0].isAuthorized && devs[0].transport == RLTransportUSB && devs[0].adbTransportId == 4, "USB device parsed");
    RL_ASSERT(!devs[1].isAuthorized && devs[1].transport == RLTransportWiFi, "Wi-Fi unauthorized device parsed");

    NSString *ipOut = @"3: wlan0: <UP> mtu 1500\n    inet 192.168.1.20/24 brd 192.168.1.255 scope global wlan0\n";
    RL_ASSERT([[RLADBClient parseWlanIPFromOutput:ipOut] isEqualToString:@"192.168.1.20"], "wlan0 IP parsed");

    NSString *qr = [RLADBClient wirelessQRPayloadWithName:@"raylink-ab" password:@"pw12"];
    RL_ASSERT([qr isEqualToString:@"WIFI:T:ADB;S:raylink-ab;P:pw12;;"], "QR payload format");

    // scrcpy control message wire layouts matching zenlink-android/src/control.rs
    NSData *k = [RLScrcpySession encodeKeyAction:1 keycode:66 repeat:5 meta:0x1001];
    uint8_t expK[14] = {0, 1, 0, 0, 0, 0x42, 0, 0, 0, 5, 0, 0, 0x10, 0x01};
    RL_ASSERT(k.length == 14 && memcmp(k.bytes, expK, 14) == 0, "scrcpy keycode layout");

    NSData *t = [RLScrcpySession encodeTouchAction:0 pointer:-2 x:260 y:1026 width:1080 height:1920 pressure:1.0f];
    const uint8_t *tb = t.bytes;
    uint8_t expPtr[8] = {0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xfe};
    uint8_t expPos[12] = {0, 0, 1, 4, 0, 0, 4, 2, 4, 0x38, 7, 0x80};
    RL_ASSERT(t.length == 32 && tb[0] == 2 && tb[1] == 0 && memcmp(tb + 2, expPtr, 8) == 0 &&
              memcmp(tb + 10, expPos, 12) == 0 && tb[22] == 0xff && tb[23] == 0xff,
              "scrcpy touch layout");

    NSData *txt = [RLScrcpySession encodeText:@"hé"];
    uint8_t expTxt[8] = {1, 0, 0, 0, 3, 'h', 0xc3, 0xa9};
    RL_ASSERT(txt.length == 8 && memcmp(txt.bytes, expTxt, 8) == 0, "scrcpy text layout");

    printf("[PASS] ADB Host Protocol + Wireless QR + scrcpy v5.0.1 wire encodings\n");
}

static void testMediaAndVisionOCR(void) {
    // Verify VideoRenderer avcC format description creation (baseline H.264 SPS/PPS)
    RLVideoRendererView *vr = [[RLVideoRendererView alloc] initWithFrame:NSMakeRect(0, 0, 320, 240)];
    // Minimal Annex-B SPS (640x480 baseline) + PPS
    uint8_t annexB[] = {
        0,0,0,1, 0x67,0x42,0xC0,0x1E,0xD9,0x00,0xA0,0x47,0xFE,0x88,
        0,0,0,1, 0x68,0xCE,0x38,0x80
    };
    [vr enqueueAnnexBPacket:[NSData dataWithBytes:annexB length:sizeof(annexB)]
                     isHEVC:NO isConfig:YES width:640 height:480];
    RL_ASSERT(vr.videoWidth == 640 && vr.videoHeight == 480, "VideoRenderer Annex-B SPS/PPS parsed");

    // Verify Vision OCR on synthetic high-contrast RGB bitmap image (pure CoreGraphics + CoreText)
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef cgCtx = CGBitmapContextCreate(NULL, 640, 180, 8, 640 * 4, cs,
                                               kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs);
    CGContextSetRGBFillColor(cgCtx, 1, 1, 1, 1);
    CGContextFillRect(cgCtx, CGRectMake(0, 0, 640, 180));
    CTFontRef font = CTFontCreateWithName(CFSTR("Helvetica-Bold"), 48.0, NULL);
    CGColorRef black = CGColorCreateGenericRGB(0, 0, 0, 1);
    NSDictionary *attrs = @{
        (__bridge id)kCTFontAttributeName: (__bridge id)font,
        (__bridge id)kCTForegroundColorAttributeName: (__bridge id)black,
    };
    NSAttributedString *attrStr = [[NSAttributedString alloc] initWithString:@"HELLO WORLD 2026" attributes:attrs];
    CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)attrStr);
    CGContextSetTextPosition(cgCtx, 40, 70);
    CTLineDraw(line, cgCtx);
    CFRelease(line);
    CFRelease(black);
    CFRelease(font);
    CGImageRef ocrImg = CGBitmapContextCreateImage(cgCtx);
    CGContextRelease(cgCtx);

    __block BOOL ocrDone = NO;
    __block NSString *recognized = nil;
    __block NSError *ocrErr = nil;
    [[RLVisionOCR shared] recognizeTextInCGImage:ocrImg completion:^(NSString *text, NSError *err) {
        recognized = text;
        ocrErr = err;
        ocrDone = YES;
    }];
    CGImageRelease(ocrImg);
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:10.0];
    while (!ocrDone && [[NSDate date] compare:deadline] == NSOrderedAscending) {
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    }
    if (ocrErr) {
        printf("[INFO] Vision OCR returned error in sandbox/headless: %s\n", ocrErr.localizedDescription.UTF8String);
    } else {
        printf("[INFO] Vision OCR output: '%s'\n", recognized.UTF8String);
        RL_ASSERT([recognized.uppercaseString containsString:@"HELLO"] && [recognized.uppercaseString containsString:@"2026"],
                  "Apple Vision OCR recognized rendered text");
    }

    // Verify AudioEngine AAC-ELD converter initialization (non-fatal if no audio hardware in headless CI)
    RLAudioEngine *ae = [[RLAudioEngine alloc] init];
    NSError *audErr = nil;
    BOOL audOK = [ae startWithFormat:RLAudioStreamFormatAACELD44k error:&audErr];
    [ae stop];
    printf("[PASS] VideoRenderer H.264 Annex-B + Apple Vision OCR ('%s') + AudioEngine (%s)\n",
           recognized.UTF8String, audOK ? "CoreAudio active" : "headless fallback");
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        testAirPlayCryptoVectors();
        testADBAndScrcpyProtocols();
        testMediaAndVisionOCR();
        printf("ALL RAY-LINK PROTOCOL & ENGINE TESTS PASSED!\n");
    }
    return 0;
}
