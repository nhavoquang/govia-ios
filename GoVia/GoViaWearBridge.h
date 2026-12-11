#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Thin Objective-C wrapper around Huawei Wear Engine (iOS SDK 1.0.0.305).
/// Written in Objective-C so it calls the SDK's selectors exactly as documented.
/// When the SDK is not linked, every call fails with code -1 and `isSDKAvailable` is NO.
@interface GoViaWearBridge : NSObject

+ (BOOL)isSDKAvailable NS_SWIFT_NAME(isSDKAvailable());

/// Opens the Huawei Health app for the user to authorize GoVia; the result comes back via the callback URL scheme.
+ (void)authWithClientId:(NSString *)clientId
            clientSecret:(NSString *)clientSecret
                  scheme:(NSString *)scheme
            schemeSecret:(NSString *)schemeSecret
                  srcPkg:(NSString *)srcPkg
                 destPkg:(NSString *)destPkg
               ulink:(NSInteger)ulink
              completion:(void (^)(BOOL ok, NSInteger code))completion
    NS_SWIFT_NAME(auth(clientId:clientSecret:scheme:schemeSecret:srcPkg:destPkg:ulink:completion:));

/// Receives the Wear Engine SDK's own log lines (URL opened, "app version low", ...).
+ (void)startLog:(void (^)(NSString *line))onLine NS_SWIFT_NAME(startLog(_:));

/// Forward URLs opened with the callback scheme. Returns YES if the SDK was given the URL.
+ (BOOL)handleOpenURL:(NSURL *)url NS_SWIFT_NAME(handleOpenURL(_:));

/// Finds the paired watch (preferred connected one first, then first connected) and remembers it for later calls.
+ (void)findWatch:(void (^)(NSString * _Nullable name, NSInteger code))completion NS_SWIFT_NAME(findWatch(completion:));

/// Remembers the user's preferred watch name when multiple Huawei watches are connected at once.
+ (void)setPreferredWatchName:(NSString * _Nullable)name NS_SWIFT_NAME(setPreferredWatchName(_:));

/// Names of all currently connected (or paired) watches returned by the last `findWatch` call.
+ (NSArray<NSString *> *)availableWatchNames NS_SWIFT_NAME(availableWatchNames());

/// Asks the SDK to connect the remembered watch (the Huawei sample calls this before ping/send).
/// `info` names the SDK method used and the watch's connect state, for the on-screen log.
+ (void)connectWatch:(void (^)(NSInteger code, NSString *info))completion NS_SWIFT_NAME(connectWatch(completion:));

/// Asks whether the watch app is installed/running. Codes: 200 not installed, 201 not running, 202 running.
+ (void)pingWatchAppSrcPkg:(NSString *)srcPkg
                   destPkg:(NSString *)destPkg
                completion:(void (^)(NSInteger code))completion
    NS_SWIFT_NAME(pingWatchApp(srcPkg:destPkg:completion:));

/// Sends one text message (max 1 KB). Completion is called once; code 207 or 0 means success.
+ (void)sendText:(NSString *)text
          srcPkg:(NSString *)srcPkg
           srcFp:(NSString *)srcFp
         destPkg:(NSString *)destPkg
          destFp:(NSString *)destFp
      completion:(void (^)(NSInteger code))completion
    NS_SWIFT_NAME(send(text:srcPkg:srcFp:destPkg:destFp:completion:));

/// Sends a file; the watch stores it as internal://app/<name>. Completion is called once, with 207 when the watch has it.
/// `onProgress` gets 0-100.
+ (void)sendFileAtPath:(NSString *)path
                  name:(NSString *)name
                srcPkg:(NSString *)srcPkg
                 srcFp:(NSString *)srcFp
               destPkg:(NSString *)destPkg
                destFp:(NSString *)destFp
            onProgress:(void (^)(NSInteger percent))onProgress
            completion:(void (^)(NSInteger code))completion
    NS_SWIFT_NAME(sendFile(path:name:srcPkg:srcFp:destPkg:destFp:onProgress:completion:));

/// Asks the watch to drop a file transfer that is still running.
+ (void)cancelFileAtPath:(NSString *)path
                    name:(NSString *)name
                  srcPkg:(NSString *)srcPkg
                   srcFp:(NSString *)srcFp
                 destPkg:(NSString *)destPkg
                  destFp:(NSString *)destFp
    NS_SWIFT_NAME(cancelFile(path:name:srcPkg:srcFp:destPkg:destFp:));

/// Receives text messages from the watch app.
+ (void)registerReceiverSrcPkg:(NSString *)srcPkg
                         srcFp:(NSString *)srcFp
                       destPkg:(NSString *)destPkg
                        destFp:(NSString *)destFp
                     onMessage:(void (^)(NSString *text))onMessage
                    completion:(void (^)(NSInteger code))completion
    NS_SWIFT_NAME(registerReceiver(srcPkg:srcFp:destPkg:destFp:onMessage:completion:));

@end

NS_ASSUME_NONNULL_END
