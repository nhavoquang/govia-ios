#import "GoViaWearBridge.h"

#if __has_include(<WearEngineSDK/WearEngineSDK.h>)
#import <WearEngineSDK/WearEngineSDK.h>
#define GOVIA_HAS_WEAR_ENGINE 1
#else
#define GOVIA_HAS_WEAR_ENGINE 0
#endif

#import <objc/runtime.h>
#import <objc/message.h>

static void FNMain(dispatch_block_t block) {
    if ([NSThread isMainThread]) {
        block();
    } else {
        dispatch_async(dispatch_get_main_queue(), block);
    }
}

#if GOVIA_HAS_WEAR_ENGINE
static WESDevice *gWatch = nil;
static void (^gIncomingHandler)(NSString *) = nil;
static BOOL gHookedIncoming = NO;

/// Watch Fit 4 / LiteOS firmware sends watch->phone P2P packets with `srcFingerPrint = nil`
/// and `destFingerPrint = nil` (confirmed in WESP2P SDK logs). Huawei's `WESReceiverCallbackModel`
/// compares `isEqualToString:` against non-nil fingerprints and silently drops the packet!
/// Intercepting `handSendWithDeviceIdentify:p2pData:` on `WESP2PMessageCoreManager` delivers
/// every `com.nhavo.govia -> com.nhavo.govia.ios` packet reliably while keeping original SDK flow.
static void FNInstallIncomingHook(void) {
    if (gHookedIncoming) {
        return;
    }
    gHookedIncoming = YES;
    Class cls = NSClassFromString(@"WESP2PMessageCoreManager");
    SEL sel = NSSelectorFromString(@"handSendWithDeviceIdentify:p2pData:");
    if (!cls || !sel) {
        return;
    }
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) {
        return;
    }
    typedef void (*OrigFn)(id, SEL, id, id);
    __block OrigFn orig = NULL;
    IMP imp = imp_implementationWithBlock(^(id selfObj, id devId, WESP2PData *p2pData) {
        if (p2pData != nil) {
            NSString *src = p2pData.srcPkgName ?: @"";
            if ([src isEqualToString:@"com.nhavo.govia"]) {
                NSData *raw = p2pData.response ?: p2pData.payloadData;
                if (raw.length > 0 && gIncomingHandler != nil) {
                    NSString *txt = [[NSString alloc] initWithData:raw encoding:NSUTF8StringEncoding];
                    if (txt.length > 0) {
                        void (^cb)(NSString *) = gIncomingHandler;
                        FNMain(^{ cb(txt); });
                    }
                }
            }
        }
        if (orig != NULL) {
            orig(selfObj, sel, devId, p2pData);
        }
    });
    orig = (OrigFn)method_setImplementation(m, imp);
}

static WESIdentityInfo *FNIdentity(NSString *pkg, NSString *fp) {
    WESIdentityInfo *info = [[WESIdentityInfo alloc] init];
    info.mPackageName = pkg;
    info.mFingerPrint = fp;
    return info;
}
#endif

@implementation GoViaWearBridge

+ (BOOL)isSDKAvailable {
    return GOVIA_HAS_WEAR_ENGINE ? YES : NO;
}

+ (void)authWithClientId:(NSString *)clientId
            clientSecret:(NSString *)clientSecret
                  scheme:(NSString *)scheme
            schemeSecret:(NSString *)schemeSecret
                  srcPkg:(NSString *)srcPkg
                 destPkg:(NSString *)destPkg
                   ulink:(NSInteger)ulink
              completion:(void (^)(BOOL, NSInteger))completion {
#if GOVIA_HAS_WEAR_ENGINE
    WESAuthCallback callback = ^(BOOL isAuthSuccess, NSInteger errorCode) {
        FNMain(^{ completion(isAuthSuccess, errorCode); });
    };
    if (ulink > 0) {
        // ulink: 1 = Global, 2 = China, 3 = Europe, 4 = Russia.
        [[HiWear getAuthClient] authWithClientId:clientId
                                          scheme:scheme
                                    schemeSecret:schemeSecret
                                    clientSecret:clientSecret
                                      srcPkgName:srcPkg
                                     destPkgName:destPkg
                                       ulinkType:(WESULinkType)ulink
                                        callback:callback];
    } else {
        [[HiWear getAuthClient] authWithClientId:clientId
                                          scheme:scheme
                                    schemeSecret:schemeSecret
                                    clientSecret:clientSecret
                                      srcPkgName:srcPkg
                                     destPkgName:destPkg
                                        callback:callback];
    }
#else
    completion(NO, -1);
#endif
}

+ (void)startLog:(void (^)(NSString *))onLine {
#if GOVIA_HAS_WEAR_ENGINE
    [HiWear startLogWithBlock:^(NSString *log) {
        NSString *line = [log copy];
        FNMain(^{ onLine(line); });
    }];
#endif
}

+ (BOOL)handleOpenURL:(NSURL *)url {
#if GOVIA_HAS_WEAR_ENGINE
    [[HiWear getAuthClient] processAuthResultWith:url];
    return YES;
#else
    return NO;
#endif
}

static NSArray<WESDevice *> *gDevices = nil;
static NSString *gPreferredName = nil;

+ (void)setPreferredWatchName:(NSString *)name {
    gPreferredName = name;
#if GOVIA_HAS_WEAR_ENGINE
    if (name != nil && gDevices != nil) {
        for (WESDevice *device in gDevices) {
            if ([device.deviceName isEqualToString:name]) {
                gWatch = device;
                break;
            }
        }
    }
#endif
}

+ (NSArray<NSString *> *)availableWatchNames {
#if GOVIA_HAS_WEAR_ENGINE
    if (gDevices == nil || gDevices.count == 0) { return @[]; }
    NSMutableArray<NSString *> *connected = [NSMutableArray array];
    NSMutableArray<NSString *> *others = [NSMutableArray array];
    for (WESDevice *device in gDevices) {
        NSString *n = device.deviceName;
        if (n.length == 0) { continue; }
        if ([device isConnected]) {
            if (![connected containsObject:n]) { [connected addObject:n]; }
        } else {
            if (![others containsObject:n]) { [others addObject:n]; }
        }
    }
    for (NSString *n in others) {
        if (![connected containsObject:n]) { [connected addObject:n]; }
    }
    return connected;
#else
    return @[];
#endif
}

+ (void)findWatch:(void (^)(NSString * _Nullable, NSInteger))completion {
#if GOVIA_HAS_WEAR_ENGINE
    [[HiWear getDeviceClient] getCommonDevices:^(WearEngineServerErrorCode status, NSArray<WESDevice *> *deviceArr) {
        gDevices = deviceArr;
        WESDevice *pick = nil;
        if (gPreferredName.length > 0) {
            for (WESDevice *device in deviceArr) {
                if ([device.deviceName isEqualToString:gPreferredName]) {
                    pick = device;
                    break;
                }
            }
        }
        if (pick == nil) {
            for (WESDevice *device in deviceArr) {
                if ([device isConnected]) {
                    pick = device;
                    break;
                }
            }
        }
        if (pick == nil) {
            pick = deviceArr.firstObject;
        }
        gWatch = pick;
        NSString *name = pick.deviceName;
        FNMain(^{ completion(name, (NSInteger)status); });
    }];
#else
    completion(nil, -1);
#endif
}

+ (void)connectWatch:(void (^)(NSInteger, NSString *))completion {
#if GOVIA_HAS_WEAR_ENGINE
    if (gWatch == nil) {
        completion(4, @"no watch");
        return;
    }
    id client = [HiWear getDeviceClient];
    NSNumber *state = [gWatch valueForKey:@"connectState"];
    NSString *before = [NSString stringWithFormat:@"state=%@ isConn=%d", state, (int)[gWatch isConnected]];
    // The header was not available when this was written: look the connect method up at run time.
    NSArray<NSString *> *names = @[@"connectDevice:connectCallback:", @"connect:callback:", @"connect:completion:",
                                   @"connect:connectCallback:", @"connect:block:"];
    SEL found = NULL;
    for (NSString *n in names) {
        if ([client respondsToSelector:NSSelectorFromString(n)]) { found = NSSelectorFromString(n); break; }
    }
    if (found == NULL) {
        NSMutableArray *all = [NSMutableArray array];
        unsigned int count = 0;
        Method *list = class_copyMethodList([client class], &count);
        for (unsigned int i = 0; i < count; i++) {
            [all addObject:NSStringFromSelector(method_getName(list[i]))];
        }
        free(list);
        completion(-2, [NSString stringWithFormat:@"%@; no connect selector; methods: %@", before, [all componentsJoinedByString:@" "]]);
        return;
    }
    void (^cb)(NSInteger, NSInteger) = ^(NSInteger status, NSInteger connectState) {
        NSString *info = [NSString stringWithFormat:@"%@ -> %@ status=%ld state=%ld", before, NSStringFromSelector(found), (long)status, (long)connectState];
        FNMain(^{ completion(status, info); });
    };
    ((void (*)(id, SEL, id, id))objc_msgSend)(client, found, gWatch, cb);
#else
    completion(-1, @"no sdk");
#endif
}

+ (void)pingWatchAppSrcPkg:(NSString *)srcPkg
                   destPkg:(NSString *)destPkg
                completion:(void (^)(NSInteger))completion {
#if GOVIA_HAS_WEAR_ENGINE
    if (gWatch == nil) {
        completion(4);
        return;
    }
    [[HiWear getP2PClient] ping:gWatch
                     srcPkgName:srcPkg
                    destPkgName:destPkg
                   pingCallback:^(WearEngineServerErrorCode status) {
        FNMain(^{ completion((NSInteger)status); });
    }];
#else
    completion(-1);
#endif
}

+ (void)sendText:(NSString *)text
          srcPkg:(NSString *)srcPkg
           srcFp:(NSString *)srcFp
         destPkg:(NSString *)destPkg
          destFp:(NSString *)destFp
      completion:(void (^)(NSInteger))completion {
#if GOVIA_HAS_WEAR_ENGINE
    if (gWatch == nil) {
        completion(4);
        return;
    }
    WESP2PMessage *message = [WESP2PMessage initWithPayload:text];
    __block BOOL finished = NO;
    [[HiWear getP2PClient] send:gWatch
                        message:message
                        srcInfo:FNIdentity(srcPkg, srcFp)
                       destInfo:FNIdentity(destPkg, destFp)
                   sendCallback:^(WearEngineServerErrorCode status, int sendProgress) {
        NSInteger code = (NSInteger)status;
        // Code 0 with progress < 100 is an in-progress report; wait for the final one.
        if (code == 0 && sendProgress < 100) {
            return;
        }
        FNMain(^{
            if (finished) {
                return;
            }
            finished = YES;
            completion(code);
        });
    }];
#else
    completion(-1);
#endif
}

+ (void)sendFileAtPath:(NSString *)path
                  name:(NSString *)name
                srcPkg:(NSString *)srcPkg
                 srcFp:(NSString *)srcFp
               destPkg:(NSString *)destPkg
                destFp:(NSString *)destFp
            onProgress:(void (^)(NSInteger))onProgress
            completion:(void (^)(NSInteger))completion {
#if GOVIA_HAS_WEAR_ENGINE
    if (gWatch == nil) {
        completion(4);
        return;
    }
    WESP2PMessage *message = [WESP2PMessage initWithFilePath:path withFileName:name];
    message.type = WESP2PMessageTypeFile;
    __block BOOL finished = NO;
    [[HiWear getP2PClient] send:gWatch
                        message:message
                        srcInfo:FNIdentity(srcPkg, srcFp)
                       destInfo:FNIdentity(destPkg, destFp)
                   sendCallback:^(WearEngineServerErrorCode status, int sendProgress) {
        NSInteger code = (NSInteger)status;
        FNMain(^{
            if (finished) {
                return;
            }
            // Code 0 is only a progress report, also at 100 %: the watch still has to check the file (then 207).
            if (code == 0) {
                onProgress(sendProgress);
                return;
            }
            finished = YES;
            completion(code);
        });
    }];
#else
    completion(-1);
#endif
}

+ (void)cancelFileAtPath:(NSString *)path
                    name:(NSString *)name
                  srcPkg:(NSString *)srcPkg
                   srcFp:(NSString *)srcFp
                 destPkg:(NSString *)destPkg
                  destFp:(NSString *)destFp {
#if GOVIA_HAS_WEAR_ENGINE
    if (gWatch == nil) {
        return;
    }
    WESFileIdentification *file = [[WESFileIdentification alloc] init];
    file.fileName = name;
    file.filePath = path;
    [[HiWear getP2PClient] cancelFileTransfer:gWatch
                           fileIdentification:file
                                      srcInfo:FNIdentity(srcPkg, srcFp)
                                     destInfo:FNIdentity(destPkg, destFp)
                   cancelFileTransferCallback:^(int status) {}];
#endif
}

+ (void)registerReceiverSrcPkg:(NSString *)srcPkg
                         srcFp:(NSString *)srcFp
                       destPkg:(NSString *)destPkg
                        destFp:(NSString *)destFp
                     onMessage:(void (^)(NSString *))onMessage
                    completion:(void (^)(NSInteger))completion {
#if GOVIA_HAS_WEAR_ENGINE
    if (gWatch == nil) {
        completion(4);
        return;
    }
    gIncomingHandler = [onMessage copy];
    FNInstallIncomingHook();
    __block BOOL reported = NO;
    [[HiWear getP2PClient] registerReceiver:gWatch
                                    srcInfo:FNIdentity(srcPkg, srcFp)
                                   destInfo:FNIdentity(destPkg, destFp)
                           receiverCallback:^(WearEngineServerErrorCode status, WESP2PMessage *message) {
        NSData *data = message.data ?: message.p2pData.response ?: message.p2pData.payloadData;
        NSString *text = data.length > 0 ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
        FNMain(^{
            if (!reported) {
                reported = YES;
                completion((NSInteger)status);
            }
            if (text.length > 0 && gIncomingHandler == nil) {
                onMessage(text);
            }
        });
    }];
#else
    completion(-1);
#endif
}

@end
