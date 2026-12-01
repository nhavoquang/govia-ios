#import "GoViaWearBridge.h"

#if __has_include(<WearEngineSDK/WearEngineSDK.h>)
#import <WearEngineSDK/WearEngineSDK.h>
#define GOVIA_HAS_WEAR_ENGINE 1
#else
#define GOVIA_HAS_WEAR_ENGINE 0
#endif

#if GOVIA_HAS_WEAR_ENGINE
static WESDevice *gWatch = nil;

static WESIdentityInfo *FNIdentity(NSString *pkg, NSString *fp) {
    WESIdentityInfo *info = [[WESIdentityInfo alloc] init];
    info.mPackageName = pkg;
    info.mFingerPrint = fp;
    return info;
}
#endif

static void FNMain(dispatch_block_t block) {
    if ([NSThread isMainThread]) {
        block();
    } else {
        dispatch_async(dispatch_get_main_queue(), block);
    }
}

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

+ (void)findWatch:(void (^)(NSString * _Nullable, NSInteger))completion {
#if GOVIA_HAS_WEAR_ENGINE
    [[HiWear getDeviceClient] getCommonDevices:^(WearEngineServerErrorCode status, NSArray<WESDevice *> *deviceArr) {
        WESDevice *pick = nil;
        for (WESDevice *device in deviceArr) {
            if ([device isConnected]) {
                pick = device;
                break;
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
    __block BOOL reported = NO;
    [[HiWear getP2PClient] registerReceiver:gWatch
                                    srcInfo:FNIdentity(srcPkg, srcFp)
                                   destInfo:FNIdentity(destPkg, destFp)
                           receiverCallback:^(WearEngineServerErrorCode status, WESP2PMessage *message) {
        NSData *data = message.data;
        NSString *text = data.length > 0 ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
        FNMain(^{
            if (!reported) {
                reported = YES;
                completion((NSInteger)status);
            }
            if (text.length > 0) {
                onMessage(text);
            }
        });
    }];
#else
    completion(-1);
#endif
}

@end
