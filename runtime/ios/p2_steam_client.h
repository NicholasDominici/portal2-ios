// Native iOS Steam authentication, Portal 2 library ownership check, and automatic
// game + Steam Linux build (depot 661) downloader.
#pragma once
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, P2SteamGuardMode) {
    P2SteamGuardModeNone = 0,
    P2SteamGuardModeMobileApp = 1,   // Approve in Steam Mobile App (can also accept 5-char code if offered)
    P2SteamGuardModeDeviceCode = 2,  // 5-char Steam Guard Mobile Authenticator code
    P2SteamGuardModeEmailCode = 3,   // 5-char code sent to account email
};

@interface P2SteamAuthChallenge : NSObject
@property (nonatomic, assign) P2SteamGuardMode mode;
@property (nonatomic, assign) BOOL acceptsCodeFallback;
@property (nonatomic, copy) NSString *detailMessage;
@end

@interface P2SteamDownloadProgress : NSObject
@property (nonatomic, copy) NSString *stage;           // e.g. "Connecting to Steam...", "Downloading Portal 2...", "Preparing Linux modules..."
@property (nonatomic, copy) NSString *detail;          // current file or depot info
@property (nonatomic, assign) double fraction;         // 0.0 .. 1.0
@property (nonatomic, assign) uint64_t bytesDone;
@property (nonatomic, assign) uint64_t bytesTotal;
@property (nonatomic, assign) double bytesPerSecond;
@end

@interface P2SteamClient : NSObject

@property (nonatomic, readonly, copy, nullable) NSString *accountName;
@property (nonatomic, readonly, assign) BOOL isAuthenticated;

// Step 1a: Begin passwordless QR / Steam Mobile App sign-in (returns https://s.team/q/... challenge URL).
- (void)beginQRLoginWithCompletion:(void (^)(NSString *_Nullable challengeURL,
                                             NSError *_Nullable error))completion;

// Step 1b: Begin Steam login with username + password (encrypted with Steam's RSA public key).
- (void)beginLoginWithUsername:(NSString *)username
                      password:(NSString *)password
                    completion:(void (^)(P2SteamAuthChallenge *_Nullable challenge,
                                         NSError *_Nullable error))completion;

// Step 2a (if DeviceCode / EmailCode): submit the 5-character Steam Guard code.
- (void)submitGuardCode:(NSString *)code
             completion:(void (^)(NSError *_Nullable error))completion;

// Step 2b: Poll Steam until login is approved (supports QR challenge refresh URLs as well as
// Mobile App / code confirmation).
- (void)pollUntilAuthenticatedWithStatus:(void (^_Nullable)(NSString *status))statusBlock
                        challengeRefresh:(void (^_Nullable)(NSString *newChallengeURL))refreshBlock
                              completion:(void (^)(NSError *_Nullable error))completion;

// Step 3: Connect to Steam CM, verify Portal 2 (AppID 620) ownership in the user's library,
// download Portal 2 game files (Documents/game) + Steam Linux build depot 661 (Documents/linux),
// and run on-device p2_elfprep to generate Documents/prep.
- (void)downloadPortal2ToDocuments:(NSString *)documentsPath
                          progress:(void (^)(P2SteamDownloadProgress *progress))progressBlock
                        completion:(void (^)(NSError *_Nullable error))completion;

// Cancels any in-flight authentication, WebSocket, or CDN download tasks cleanly.
- (void)cancel;

@end

NS_ASSUME_NONNULL_END
