// Native iOS Steam3 authentication, Portal 2 (AppID 620) ownership verification,
// CDN depot downloader (game data + Linux depot 661), and automatic on-device ELF prep.
#include <TargetConditionals.h>
#if TARGET_OS_IPHONE
#import "p2_steam_client.h"
#import <CommonCrypto/CommonDigest.h>
#import <Security/Security.h>
#include <fcntl.h>
#include <math.h>
#include <stdatomic.h>
#include <stdio.h>
#include <sys/stat.h>
#include <unistd.h>
#include <zlib.h>
#include "p2_elfprep.h"
#include "p2_steam_proto.h"

static uint64_t extract_steamid_from_jwt(NSString *_Nullable jwt) {
    if (!jwt.length) return 0;
    NSArray<NSString *> *parts = [jwt componentsSeparatedByString:@"."];
    if (parts.count < 2) return 0;
    NSMutableString *b64 = [[parts[1] stringByReplacingOccurrencesOfString:@"-" withString:@"+"]
                                      stringByReplacingOccurrencesOfString:@"_" withString:@"/"].mutableCopy;
    while (b64.length % 4 != 0) [b64 appendString:@"="];
    NSData *payload = [[NSData alloc] initWithBase64EncodedString:b64 options:0];
    if (!payload.length) return 0;
    id obj = [NSJSONSerialization JSONObjectWithData:payload options:0 error:nil];
    if (![obj isKindOfClass:[NSDictionary class]]) return 0;
    id sub = obj[@"sub"];
    if (!sub) return 0;
    NSString *subStr = [NSString stringWithFormat:@"%@", sub];
    return strtoull(subStr.UTF8String, NULL, 10);
}

static NSData *_Nullable gunzip_nsdata(NSData *src) {
    if (!src.length) return nil;
    z_stream zs;
    memset(&zs, 0, sizeof(zs));
    if (inflateInit2(&zs, 16 + MAX_WBITS) != Z_OK) return nil;
    NSMutableData *out = [NSMutableData dataWithLength:MAX((NSUInteger)65536, src.length * 4)];
    zs.next_in = (Bytef *)src.bytes;
    zs.avail_in = (uInt)src.length;
    for (;;) {
        if (zs.total_out >= out.length) [out increaseLengthBy:out.length];
        zs.next_out = (Bytef *)out.mutableBytes + zs.total_out;
        zs.avail_out = (uInt)(out.length - zs.total_out);
        int rc = inflate(&zs, Z_NO_FLUSH);
        if (rc == Z_STREAM_END) break;
        if (rc != Z_OK) { inflateEnd(&zs); return nil; }
    }
    out.length = (NSUInteger)zs.total_out;
    inflateEnd(&zs);
    return out;
}

static NSString *const kP2SteamErrorDomain = @"P2SteamClient";
static const uint32_t kPortal2AppID = 620u;
static const uint32_t kPortal2LinuxDepotID = 661u;
// Exact depot 661 manifest matching config/game-roots.json and the statically lifted ARM64 binary
// (see README.upstream.md). Steam CDN permanently serves historical manifest GIDs so future Valve
// patches to depot 661 cannot shift .data offsets and break already-compiled IPAs.
static const uint64_t kPortal2LinuxManifestGID = 8940703274703023246ULL;

@implementation P2SteamAuthChallenge
@end

@implementation P2SteamDownloadProgress
@end

static NSError *steam_error(NSInteger code, NSString *msg) {
    return [NSError errorWithDomain:kP2SteamErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: msg ?: @"Steam error"}];
}

static NSString *url_encode_form(NSString *s) {
    NSMutableCharacterSet *allowed = [NSMutableCharacterSet alphanumericCharacterSet];
    [allowed addCharactersInString:@"-._~"];
    return [s stringByAddingPercentEncodingWithAllowedCharacters:allowed] ?: @"";
}

static NSString *hex_sha1(const uint8_t sha[20]) {
    static const char kHex[] = "0123456789abcdef";
    char buf[41];
    for (int i = 0; i < 20; ++i) {
        buf[i * 2] = kHex[(sha[i] >> 4) & 0xf];
        buf[i * 2 + 1] = kHex[sha[i] & 0xf];
    }
    buf[40] = '\0';
    return [NSString stringWithUTF8String:buf];
}

static BOOL file_matches_sha1(NSString *path, uint64_t expectedSize, const uint8_t expectedSha[20]) {
    struct stat st;
    if (stat(path.fileSystemRepresentation, &st) != 0 || !S_ISREG(st.st_mode)) return NO;
    if ((uint64_t)st.st_size != expectedSize) return NO;
    // Empty expected SHA means no hash recorded; accept matching size
    int all_zero = 1;
    for (int i = 0; i < 20; ++i) if (expectedSha[i] != 0) { all_zero = 0; break; }
    if (all_zero) return YES;

    int fd = open(path.fileSystemRepresentation, O_RDONLY);
    if (fd < 0) return NO;
    CC_SHA1_CTX ctx;
    CC_SHA1_Init(&ctx);
    uint8_t buf[65536];
    ssize_t n;
    while ((n = read(fd, buf, sizeof(buf))) > 0) {
        CC_SHA1_Update(&ctx, buf, (CC_LONG)n);
    }
    close(fd);
    if (n < 0) return NO;
    uint8_t digest[20];
    CC_SHA1_Final(digest, &ctx);
    return memcmp(digest, expectedSha, 20) == 0;
}

static BOOL should_keep_game_file(const char *rel_path) {
    // Keep the exact Portal 2 data trees needed on iOS (matching tools/games.py ios_data)
    // and skip multi-GB optional soundtrack / authoring SDK payloads.
    static const char *const kPrefixes[] = {
        "bin/", "platform/", "update/", "portal2/", "portal2_dlc1/", "portal2_dlc2/",
    };
    for (size_t i = 0; i < sizeof(kPrefixes) / sizeof(*kPrefixes); ++i) {
        if (strncasecmp(rel_path, kPrefixes[i], strlen(kPrefixes[i])) == 0) return YES;
    }
    return NO;
}

static NSString *eresult_message(int32_t eresult) {
    switch (eresult) {
        case 5:  return @"Invalid Steam username or password.";
        case 15: return @"Portal 2 was not found in this Steam account's library.";
        case 18: return @"Steam account not found.";
        case 20: return @"Steam service temporarily unavailable. Please try again.";
        case 63: return @"Steam Guard verification required.";
        case 65: return @"Invalid Steam Guard code. Please check and try again.";
        case 84: return @"Too many Steam login attempts. Please wait a few minutes and try again.";
        case 85: return @"Steam Guard Mobile Authenticator code required.";
        case 88: return @"Two-factor code mismatch. Please try again.";
        default: return [NSString stringWithFormat:@"Steam returned error code %d.", (int)eresult];
    }
}

@interface P2SteamClient () {
    _Atomic int _cancelled;
    _Atomic uint64_t _authGeneration;
    uint64_t _clientID;
    uint64_t _steamID;
    int32_t _sessionID;
    int32_t _guardCodeType;
    uint64_t _nextJobID;
}
@property (nonatomic, copy) NSString *accountName;
@property (nonatomic, copy) NSData *requestID;
@property (nonatomic, copy) NSString *refreshToken;
@property (nonatomic, strong) NSURLSession *httpSession;
@property (nonatomic, strong) NSURLSession *cdnSession;
@property (nonatomic, strong, nullable) NSURLSessionWebSocketTask *wsTask;
@property (nonatomic, strong) dispatch_queue_t workQueue;
@property (nonatomic, strong) dispatch_queue_t cmLock;
@property (nonatomic, strong) dispatch_semaphore_t pollWakeSem;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, void (^)(NSData *body, int32_t eresult)> *jobWaiters;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, void (^)(P2SteamPacket pkt)> *emsgWaiters;
@property (nonatomic, strong, nullable) dispatch_source_t heartbeatTimer;
@end

@implementation P2SteamClient

- (instancetype)init {
    self = [super init];
    if (self) {
        _workQueue = dispatch_queue_create("com.portal2.steam.work", DISPATCH_QUEUE_SERIAL);
        _cmLock = dispatch_queue_create("com.portal2.steam.cmlock", DISPATCH_QUEUE_SERIAL);
        _pollWakeSem = dispatch_semaphore_create(0);
        _jobWaiters = [NSMutableDictionary new];
        _emsgWaiters = [NSMutableDictionary new];
        _nextJobID = 1000;

        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        cfg.timeoutIntervalForRequest = 30;
        cfg.timeoutIntervalForResource = 120;
        _httpSession = [NSURLSession sessionWithConfiguration:cfg];

        NSURLSessionConfiguration *cdnCfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        cdnCfg.HTTPMaximumConnectionsPerHost = 8;
        cdnCfg.timeoutIntervalForRequest = 30;
        cdnCfg.timeoutIntervalForResource = 180;
        _cdnSession = [NSURLSession sessionWithConfiguration:cdnCfg];
    }
    return self;
}

- (void)dealloc {
    [self cancel];
}

- (BOOL)isAuthenticated {
    return self.refreshToken.length > 0;
}

- (void)wakeAuthPoll {
    dispatch_semaphore_signal(self.pollWakeSem);
}

- (void)signOut {
    [self cancel];
    self.refreshToken = nil;
    self.accountName = nil;
    self->_steamID = 0;
    self->_clientID = 0;
    self.requestID = nil;
}

- (void)cancel {
    atomic_store(&_cancelled, 1);
    atomic_fetch_add(&_authGeneration, 1);
    dispatch_semaphore_signal(self.pollWakeSem);
    dispatch_async(self.cmLock, ^{
        if (self.heartbeatTimer) {
            dispatch_source_cancel(self.heartbeatTimer);
            self.heartbeatTimer = nil;
        }
        [self.wsTask cancelWithCloseCode:NSURLSessionWebSocketCloseCodeGoingAway reason:nil];
        self.wsTask = nil;
        [self.jobWaiters removeAllObjects];
        [self.emsgWaiters removeAllObjects];
    });
    [self.cdnSession invalidateAndCancel];
    NSURLSessionConfiguration *cdnCfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    cdnCfg.HTTPMaximumConnectionsPerHost = 8;
    cdnCfg.timeoutIntervalForRequest = 30;
    cdnCfg.timeoutIntervalForResource = 180;
    self.cdnSession = [NSURLSession sessionWithConfiguration:cdnCfg];
}

// ---- Synchronous HTTP helper on workQueue ----

- (nullable NSDictionary *)httpJSONRequest:(NSURLRequest *)req
                                  eresult:(int32_t *_Nullable)outEResult
                                    error:(NSError **)outError {
    if (atomic_load(&_cancelled)) {
        if (outError) *outError = steam_error(-999, @"Cancelled.");
        return nil;
    }
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    __block NSData *respData = nil;
    __block NSHTTPURLResponse *httpResp = nil;
    __block NSError *netErr = nil;

    NSURLSessionDataTask *task = [self.httpSession dataTaskWithRequest:req
                                                     completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        respData = d;
        httpResp = [r isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)r : nil;
        netErr = e;
        dispatch_semaphore_signal(sem);
    }];
    [task resume];
    dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);

    if (atomic_load(&_cancelled)) {
        if (outError) *outError = steam_error(-999, @"Cancelled.");
        return nil;
    }
    if (netErr) {
        if (outError) *outError = netErr;
        return nil;
    }
    int32_t er = 1;
    NSString *erHeader = httpResp.allHeaderFields[@"x-eresult"] ?: httpResp.allHeaderFields[@"X-eresult"];
    if (erHeader.length) er = (int32_t)erHeader.integerValue;
    if (outEResult) *outEResult = er;

    if (!respData.length) {
        if (outError) *outError = steam_error(er != 1 ? er : -1, er != 1 ? eresult_message(er) : @"Empty response from Steam.");
        return nil;
    }
    NSError *jsonErr = nil;
    id obj = [NSJSONSerialization JSONObjectWithData:respData options:0 error:&jsonErr];
    if (![obj isKindOfClass:[NSDictionary class]]) {
        if (outError) *outError = jsonErr ?: steam_error(-2, @"Unexpected response from Steam.");
        return nil;
    }
    return (NSDictionary *)obj;
}

- (nullable NSDictionary *)postSteamAuthMethod:(NSString *)method
                                      protobuf:(const P2PbBuf *)pb
                                       eresult:(int32_t *_Nullable)outEResult
                                         error:(NSError **)outError {
    NSData *pbData = [NSData dataWithBytes:pb->data length:pb->len];
    NSString *b64 = [pbData base64EncodedStringWithOptions:0];
    NSString *urlStr = [NSString stringWithFormat:@"https://api.steampowered.com/IAuthenticationService/%@/v1/?format=json", method];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:urlStr]];
    req.HTTPMethod = @"POST";
    [req setValue:@"application/x-www-form-urlencoded" forHTTPHeaderField:@"Content-Type"];
    NSString *body = [NSString stringWithFormat:@"input_protobuf_encoded=%@", url_encode_form(b64)];
    req.HTTPBody = [body dataUsingEncoding:NSUTF8StringEncoding];
    return [self httpJSONRequest:req eresult:outEResult error:outError];
}

// ---- Step 1a: Begin Passwordless QR / Steam App Login ----

- (void)beginQRLoginWithCompletion:(void (^)(NSString *_Nullable, NSError *_Nullable))completion {
    atomic_store(&_cancelled, 0);
    uint64_t myGen = atomic_fetch_add(&_authGeneration, 1) + 1;
    dispatch_semaphore_signal(self.pollWakeSem);
    self.refreshToken = nil;
    self.accountName = nil;

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        P2PbBuf reqPb;
        p2_pb_init(&reqPb);
        p2_steam_encode_begin_auth_qr(&reqPb);
        int32_t er = 1;
        NSError *err = nil;
        NSDictionary *json = [self postSteamAuthMethod:@"BeginAuthSessionViaQR"
                                              protobuf:&reqPb
                                               eresult:&er
                                                 error:&err];
        p2_pb_free(&reqPb);
        if (atomic_load(&self->_authGeneration) != myGen) return;
        if (!json || er != 1) {
            NSError *finalErr = (er != 1) ? steam_error(er, eresult_message(er)) : (err ?: steam_error(-17, @"Could not start Steam QR sign-in."));
            fprintf(stderr, "[steam] BeginAuthSessionViaQR failed: er=%d err=%s\n", (int)er, finalErr.localizedDescription.UTF8String);
            dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, finalErr); });
            return;
        }
        NSDictionary *resp = [json[@"response"] isKindOfClass:[NSDictionary class]] ? json[@"response"] : nil;
        NSString *cidStr = [NSString stringWithFormat:@"%@", resp[@"client_id"] ?: @"0"];
        NSString *reqB64 = resp[@"request_id"];
        NSString *urlStr = resp[@"challenge_url"];
        self->_clientID = strtoull(cidStr.UTF8String, NULL, 10);
        self->_steamID = 0;
        self.requestID = reqB64.length ? [[NSData alloc] initWithBase64EncodedString:reqB64 options:0] : nil;

        if (!self->_clientID || !self.requestID.length || !urlStr.length) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(nil, steam_error(-18, @"Steam did not return a QR challenge URL."));
            });
            return;
        }
        fprintf(stderr, "[steam] QR session started: client_id=%llu\n", (unsigned long long)self->_clientID);
        dispatch_async(dispatch_get_main_queue(), ^{ completion(urlStr, nil); });
    });
}

// ---- Step 1: Begin Steam Login ----

- (void)beginLoginWithUsername:(NSString *)username
                      password:(NSString *)password
                    completion:(void (^)(P2SteamAuthChallenge *_Nullable, NSError *_Nullable))completion {
    atomic_store(&_cancelled, 0);
    uint64_t myGen = atomic_fetch_add(&_authGeneration, 1) + 1;
    dispatch_semaphore_signal(self.pollWakeSem);
    NSString *user = [username stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!user.length || !password.length) {
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(nil, steam_error(-10, @"Please enter your Steam username and password."));
        });
        return;
    }
    self.accountName = user;
    self.refreshToken = nil;

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        if (atomic_load(&self->_authGeneration) != myGen) return;
        // 1. Fetch RSA public key for account
        NSString *rsaURL = [NSString stringWithFormat:
            @"https://api.steampowered.com/IAuthenticationService/GetPasswordRSAPublicKey/v1/?account_name=%@",
            url_encode_form(user)];
        NSError *err = nil;
        int32_t er = 1;
        NSDictionary *rsaJson = [self httpJSONRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:rsaURL]]
                                              eresult:&er
                                                error:&err];
        if (!rsaJson) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, err); });
            return;
        }
        NSDictionary *rsaResp = [rsaJson[@"response"] isKindOfClass:[NSDictionary class]] ? rsaJson[@"response"] : nil;
        NSString *modHex = rsaResp[@"publickey_mod"];
        NSString *expHex = rsaResp[@"publickey_exp"];
        NSString *tsStr = [NSString stringWithFormat:@"%@", rsaResp[@"timestamp"] ?: @"0"];
        if (!modHex.length || !expHex.length) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(nil, steam_error(er, @"Steam did not return an encryption key. Check your username."));
            });
            return;
        }

        // 2. Encrypt password with PKCS#1 v1.5 RSA using Security.framework
        P2PbBuf der;
        p2_pb_init(&der);
        if (p2_steam_build_rsa_der(modHex.UTF8String, expHex.UTF8String, &der) != 0) {
            p2_pb_free(&der);
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(nil, steam_error(-11, @"Failed to parse Steam RSA key."));
            });
            return;
        }
        NSData *derData = [NSData dataWithBytes:der.data length:der.len];
        p2_pb_free(&der);

        NSDictionary *keyAttrs = @{
            (__bridge id)kSecAttrKeyType: (__bridge id)kSecAttrKeyTypeRSA,
            (__bridge id)kSecAttrKeyClass: (__bridge id)kSecAttrKeyClassPublic,
        };
        CFErrorRef secErr = NULL;
        SecKeyRef pubKey = SecKeyCreateWithData((__bridge CFDataRef)derData, (__bridge CFDictionaryRef)keyAttrs, &secErr);
        if (!pubKey) {
            NSString *msg = secErr ? [(__bridge NSError *)secErr localizedDescription] : @"Could not construct RSA key.";
            if (secErr) CFRelease(secErr);
            dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, steam_error(-12, msg)); });
            return;
        }
        NSData *pwData = [password dataUsingEncoding:NSUTF8StringEncoding];
        NSData *cipher = (__bridge_transfer NSData *)SecKeyCreateEncryptedData(
            pubKey, kSecKeyAlgorithmRSAEncryptionPKCS1, (__bridge CFDataRef)pwData, &secErr);
        CFRelease(pubKey);
        if (!cipher) {
            NSString *msg = secErr ? [(__bridge NSError *)secErr localizedDescription] : @"Password encryption failed.";
            if (secErr) CFRelease(secErr);
            dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, steam_error(-13, msg)); });
            return;
        }
        NSString *encPwB64 = [cipher base64EncodedStringWithOptions:0];

        // 3. BeginAuthSessionViaCredentials
        P2PbBuf reqPb;
        p2_pb_init(&reqPb);
        uint64_t tsVal = strtoull(tsStr.UTF8String, NULL, 10);
        p2_steam_encode_begin_auth_credentials(user.UTF8String, encPwB64.UTF8String, tsVal, &reqPb);
        NSDictionary *beginJson = [self postSteamAuthMethod:@"BeginAuthSessionViaCredentials"
                                                   protobuf:&reqPb
                                                    eresult:&er
                                                      error:&err];
        p2_pb_free(&reqPb);
        if (!beginJson) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, err); });
            return;
        }
        if (er != 1) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(nil, steam_error(er, eresult_message(er)));
            });
            return;
        }
        NSDictionary *resp = [beginJson[@"response"] isKindOfClass:[NSDictionary class]] ? beginJson[@"response"] : nil;
        NSString *cidStr = [NSString stringWithFormat:@"%@", resp[@"client_id"] ?: @"0"];
        NSString *sidStr = [NSString stringWithFormat:@"%@", resp[@"steamid"] ?: @"0"];
        NSString *reqB64 = resp[@"request_id"];
        self->_clientID = strtoull(cidStr.UTF8String, NULL, 10);
        self->_steamID = strtoull(sidStr.UTF8String, NULL, 10);
        self.requestID = reqB64.length ? [[NSData alloc] initWithBase64EncodedString:reqB64 options:0] : nil;

        if (!self->_clientID || !self.requestID.length) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(nil, steam_error(-14, @"Invalid credentials or Steam rejected the login request."));
            });
            return;
        }

        NSArray *confs = [resp[@"allowed_confirmations"] isKindOfClass:[NSArray class]] ? resp[@"allowed_confirmations"] : @[];
        BOOL hasMobileApp = NO, hasDeviceCode = NO, hasEmailCode = NO;
        NSString *emailHint = nil;
        for (NSDictionary *c in confs) {
            if (![c isKindOfClass:[NSDictionary class]]) continue;
            NSInteger ctype = [c[@"confirmation_type"] integerValue];
            if (ctype == 4) hasMobileApp = YES;
            else if (ctype == 3) hasDeviceCode = YES;
            else if (ctype == 2) {
                hasEmailCode = YES;
                if ([c[@"associated_message"] isKindOfClass:[NSString class]]) emailHint = c[@"associated_message"];
            }
        }

        P2SteamAuthChallenge *ch = [P2SteamAuthChallenge new];
        if (hasMobileApp) {
            ch.mode = P2SteamGuardModeMobileApp;
            ch.acceptsCodeFallback = hasDeviceCode;
            self->_guardCodeType = 3;
            ch.detailMessage = hasDeviceCode
                ? @"Approve this sign-in in the Steam Mobile App, or enter your 5-character Steam Guard code below."
                : @"Open the Steam Mobile App on your phone and approve this sign-in request.";
        } else if (hasDeviceCode) {
            ch.mode = P2SteamGuardModeDeviceCode;
            ch.acceptsCodeFallback = YES;
            self->_guardCodeType = 3;
            ch.detailMessage = @"Enter the 5-character code from your Steam Guard Mobile Authenticator.";
        } else if (hasEmailCode) {
            ch.mode = P2SteamGuardModeEmailCode;
            ch.acceptsCodeFallback = YES;
            self->_guardCodeType = 2;
            ch.detailMessage = emailHint.length
                ? [NSString stringWithFormat:@"Enter the 5-character Steam Guard code sent to %@.", emailHint]
                : @"Enter the 5-character Steam Guard code sent to your email.";
        } else {
            ch.mode = P2SteamGuardModeNone;
            ch.detailMessage = @"Finishing sign-in...";
        }

        dispatch_async(dispatch_get_main_queue(), ^{ completion(ch, nil); });
    });
}

// ---- Step 2a: Submit 5-char Steam Guard code ----

- (void)submitGuardCode:(NSString *)code completion:(void (^)(NSError *_Nullable))completion {
    NSString *trimmed = [[code stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] uppercaseString];
    if (trimmed.length < 4) {
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(steam_error(-15, @"Please enter your 5-character Steam Guard code."));
        });
        return;
    }
    uint64_t cid = self->_clientID;
    uint64_t sid = self->_steamID;
    int32_t ctype = self->_guardCodeType ? self->_guardCodeType : 3;
    // Run on a concurrent queue so this is NEVER blocked behind PollAuthSessionStatus!
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        P2PbBuf pb;
        p2_pb_init(&pb);
        p2_steam_encode_update_guard_code(cid, sid, trimmed.UTF8String, ctype, &pb);
        int32_t er = 1;
        NSError *err = nil;
        NSDictionary *json = [self postSteamAuthMethod:@"UpdateAuthSessionWithSteamGuardCode"
                                              protobuf:&pb
                                               eresult:&er
                                                 error:&err];
        p2_pb_free(&pb);
        if (!json || er != 1) {
            NSError *finalErr = (er != 1) ? steam_error(er, eresult_message(er)) : err;
            fprintf(stderr, "[steam] UpdateAuthSessionWithSteamGuardCode failed: er=%d err=%s\n",
                    (int)er, finalErr.localizedDescription.UTF8String);
            dispatch_async(dispatch_get_main_queue(), ^{ completion(finalErr); });
            return;
        }
        fprintf(stderr, "[steam] Steam Guard code accepted (ctype=%d)\n", (int)ctype);
        [self wakeAuthPoll];
        dispatch_async(dispatch_get_main_queue(), ^{ completion(nil); });
    });
}

// ---- Step 2b: Poll for refresh_token ----

- (void)pollUntilAuthenticatedWithStatus:(void (^_Nullable)(NSString *))statusBlock
                        challengeRefresh:(void (^_Nullable)(NSString *))refreshBlock
                              completion:(void (^)(NSError *_Nullable))completion {
    uint64_t myGen = atomic_load(&_authGeneration);
    NSData *reqID = [self.requestID copy];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        int consecutiveNetErrs = 0;
        BOOL announcedInteraction = NO;
        for (int attempt = 0; attempt < 240; ++attempt) {
            if (atomic_load(&self->_cancelled) || atomic_load(&self->_authGeneration) != myGen) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    completion(steam_error(-999, @"Cancelled."));
                });
                return;
            }
            P2PbBuf pb;
            p2_pb_init(&pb);
            p2_steam_encode_poll_auth_status(self->_clientID, reqID.bytes, reqID.length, &pb);
            int32_t er = 1;
            NSError *err = nil;
            NSDictionary *json = [self postSteamAuthMethod:@"PollAuthSessionStatus"
                                                  protobuf:&pb
                                                   eresult:&er
                                                     error:&err];
            p2_pb_free(&pb);

            if (atomic_load(&self->_cancelled) || atomic_load(&self->_authGeneration) != myGen) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    completion(steam_error(-999, @"Cancelled."));
                });
                return;
            }

            // Switching to the Steam Mobile App backgrounds iOS and drops in-flight sockets
            // (-1005 NetworkConnectionLost / -1001 TimedOut / etc.). Retry seamlessly instead
            // of aborting the auth session!
            if (!json || er == 20) {
                consecutiveNetErrs++;
                fprintf(stderr, "[steam] PollAuthSessionStatus transient error (%d/25): er=%d err=%s\n",
                        consecutiveNetErrs, (int)er, err.localizedDescription.UTF8String);
                if (consecutiveNetErrs >= 25) {
                    NSError *finalErr = (er != 1) ? steam_error(er, eresult_message(er))
                                                  : (err ?: steam_error(-19, @"Lost connection to Steam while waiting for approval."));
                    dispatch_async(dispatch_get_main_queue(), ^{ completion(finalErr); });
                    return;
                }
                dispatch_semaphore_wait(self.pollWakeSem, dispatch_time(DISPATCH_TIME_NOW, 1500 * NSEC_PER_MSEC));
                continue;
            }
            consecutiveNetErrs = 0;

            if (er != 1) {
                fprintf(stderr, "[steam] PollAuthSessionStatus fatal er=%d\n", (int)er);
                dispatch_async(dispatch_get_main_queue(), ^{
                    completion(steam_error(er, eresult_message(er)));
                });
                return;
            }
            NSDictionary *resp = [json[@"response"] isKindOfClass:[NSDictionary class]] ? json[@"response"] : nil;
            id newCIDObj = resp[@"new_client_id"];
            if (newCIDObj) {
                uint64_t nextCID = strtoull([NSString stringWithFormat:@"%@", newCIDObj].UTF8String, NULL, 10);
                if (nextCID) self->_clientID = nextCID;
            }
            NSString *newURL = [resp[@"new_challenge_url"] isKindOfClass:[NSString class]] ? resp[@"new_challenge_url"] : nil;
            if (newURL.length && refreshBlock) {
                dispatch_async(dispatch_get_main_queue(), ^{ refreshBlock(newURL); });
            }
            if ([resp[@"had_remote_interaction"] boolValue] && !announcedInteraction) {
                announcedInteraction = YES;
                if (statusBlock) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        statusBlock(@"Opened in Steam app — tap Approve to continue");
                    });
                }
            }
            NSString *rt = [resp[@"refresh_token"] isKindOfClass:[NSString class]] ? resp[@"refresh_token"] : nil;
            NSString *acct = [resp[@"account_name"] isKindOfClass:[NSString class]] ? resp[@"account_name"] : nil;
            if (acct.length) self.accountName = acct;
            if (rt.length) {
                self.refreshToken = rt;
                if (!self->_steamID) {
                    self->_steamID = extract_steamid_from_jwt(rt);
                }
                fprintf(stderr, "[steam] Authenticated as '%s' (steamid=%llu)\n",
                        self.accountName.UTF8String ?: "", (unsigned long long)self->_steamID);
                dispatch_async(dispatch_get_main_queue(), ^{ completion(nil); });
                return;
            }
            if (statusBlock && attempt == 0 && !announcedInteraction) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    statusBlock(@"Waiting for Steam approval...");
                });
            }
            dispatch_semaphore_wait(self.pollWakeSem, dispatch_time(DISPATCH_TIME_NOW, 2000 * NSEC_PER_MSEC));
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(steam_error(-16, @"Timed out waiting for Steam confirmation."));
        });
    });
}

// ---- Steam CM WebSocket helpers ----

static void cm_multi_cb(void *ctx, const uint8_t *pkt_bytes, size_t pkt_len) {
    P2SteamClient *client = (__bridge P2SteamClient *)ctx;
    P2SteamPacket sub;
    if (p2_steam_unpack_msg(pkt_bytes, pkt_len, &sub) == 0) {
        [client dispatchSinglePacket:&sub];
    }
}

- (void)handleRawWSFrame:(NSData *)data {
    P2SteamPacket pkt;
    if (p2_steam_unpack_msg(data.bytes, data.length, &pkt) != 0) return;
    if (pkt.emsg == P2_EMSG_MULTI) {
        p2_steam_unpack_multi(pkt.body, pkt.body_len, cm_multi_cb, (__bridge void *)self);
        return;
    }
    [self dispatchSinglePacket:&pkt];
}

- (void)dispatchSinglePacket:(const P2SteamPacket *)pkt {
    NSData *bodyCopy = [NSData dataWithBytes:pkt->body length:pkt->body_len];
    P2SteamPacket copy = *pkt;
    copy.body = bodyCopy.bytes;
    copy.body_len = bodyCopy.length;

    dispatch_async(self.cmLock, ^{
        if (copy.steamid && !self->_steamID) self->_steamID = copy.steamid;
        if (copy.sessionid && !self->_sessionID) self->_sessionID = copy.sessionid;

        if (copy.jobid_target) {
            NSNumber *jkey = @(copy.jobid_target);
            void (^jcb)(NSData *, int32_t) = self.jobWaiters[jkey];
            if (jcb) {
                [self.jobWaiters removeObjectForKey:jkey];
                jcb(bodyCopy, copy.eresult);
                return;
            }
        }
        NSNumber *ekey = @(copy.emsg);
        void (^ecb)(P2SteamPacket) = self.emsgWaiters[ekey];
        if (ecb) {
            [self.emsgWaiters removeObjectForKey:ekey];
            ecb(copy);
        }
    });
}

- (void)pumpWSReceive {
    NSURLSessionWebSocketTask *ws = self.wsTask;
    if (!ws || atomic_load(&_cancelled)) return;
    __weak typeof(self) weakSelf = self;
    [ws receiveMessageWithCompletionHandler:^(NSURLSessionWebSocketMessage *msg, NSError *err) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || atomic_load(&strongSelf->_cancelled)) return;
        if (err) {
            return;
        }
        if (msg.type == NSURLSessionWebSocketMessageTypeData && msg.data.length) {
            [strongSelf handleRawWSFrame:msg.data];
        }
        [strongSelf pumpWSReceive];
    }];
}

- (BOOL)sendCMPacket:(uint32_t)emsg
               jobID:(uint64_t)jobID
       targetJobName:(const char *_Nullable)targetJobName
                body:(const uint8_t *_Nullable)body
             bodyLen:(size_t)bodyLen
               error:(NSError **)outError {
    P2PbBuf pkt;
    p2_pb_init(&pkt);
    uint64_t sid = self->_steamID ? self->_steamID : 0x0110000100000000ULL;
    if (p2_steam_pack_msg(&pkt, emsg, sid, self->_sessionID, jobID, targetJobName, body, bodyLen) != 0) {
        p2_pb_free(&pkt);
        if (outError) *outError = steam_error(-20, @"Failed to encode Steam packet.");
        return NO;
    }
    NSData *payload = [NSData dataWithBytes:pkt.data length:pkt.len];
    p2_pb_free(&pkt);

    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    __block NSError *sendErr = nil;
    NSURLSessionWebSocketMessage *msg = [[NSURLSessionWebSocketMessage alloc] initWithData:payload];
    [self.wsTask sendMessage:msg completionHandler:^(NSError *e) {
        sendErr = e;
        dispatch_semaphore_signal(sem);
    }];
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC));
    if (sendErr) {
        if (outError) *outError = sendErr;
        return NO;
    }
    return YES;
}

- (nullable NSData *)cmRequestEMsg:(uint32_t)reqEMsg
                        expectEMsg:(uint32_t)respEMsg
                     targetJobName:(const char *_Nullable)targetJobName
                              body:(const uint8_t *_Nullable)body
                           bodyLen:(size_t)bodyLen
                       outEResult:(int32_t *_Nullable)outEResult
                             error:(NSError **)outError {
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    __block NSData *respData = nil;
    __block int32_t respER = 1;
    __block uint64_t jid = 0;

    dispatch_sync(self.cmLock, ^{
        jid = ++self->_nextJobID;
        if (targetJobName || respEMsg == P2_EMSG_SERVICE_METHOD_RESPONSE) {
            self.jobWaiters[@(jid)] = ^(NSData *b, int32_t er) {
                respData = b;
                respER = er;
                dispatch_semaphore_signal(sem);
            };
        } else {
            self.emsgWaiters[@(respEMsg)] = ^(P2SteamPacket pkt) {
                respData = [NSData dataWithBytes:pkt.body length:pkt.body_len];
                respER = pkt.eresult;
                dispatch_semaphore_signal(sem);
            };
        }
    });

    if (![self sendCMPacket:reqEMsg jobID:jid targetJobName:targetJobName body:body bodyLen:bodyLen error:outError]) {
        dispatch_sync(self.cmLock, ^{
            [self.jobWaiters removeObjectForKey:@(jid)];
            [self.emsgWaiters removeObjectForKey:@(respEMsg)];
        });
        return nil;
    }

    long timedOut = dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 25 * NSEC_PER_SEC));
    if (timedOut != 0 || atomic_load(&_cancelled)) {
        dispatch_sync(self.cmLock, ^{
            [self.jobWaiters removeObjectForKey:@(jid)];
            [self.emsgWaiters removeObjectForKey:@(respEMsg)];
        });
        if (outError) *outError = steam_error(-21, atomic_load(&_cancelled) ? @"Cancelled." : @"Timed out waiting for Steam server.");
        return nil;
    }
    if (outEResult) *outEResult = respER;
    return respData;
}

- (void)startHeartbeat {
    dispatch_async(self.cmLock, ^{
        if (self.heartbeatTimer) {
            dispatch_source_cancel(self.heartbeatTimer);
            self.heartbeatTimer = nil;
        }
        dispatch_source_t t = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
                                                     dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
        dispatch_source_set_timer(t, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC), 20 * NSEC_PER_SEC, 2 * NSEC_PER_SEC);
        __weak typeof(self) weakSelf = self;
        dispatch_source_set_event_handler(t, ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf || atomic_load(&strongSelf->_cancelled) || !strongSelf.wsTask) return;
            [strongSelf sendCMPacket:P2_EMSG_CLIENT_HEARTBEAT jobID:0 targetJobName:NULL body:NULL bodyLen:0 error:nil];
        });
        self.heartbeatTimer = t;
        dispatch_resume(t);
    });
}

// ---- Step 3: Verify ownership, download Portal 2 + Linux depot 661, run p2_elfprep ----

- (void)downloadPortal2ToDocuments:(NSString *)documentsPath
                          progress:(void (^)(P2SteamDownloadProgress *))progressBlock
                        completion:(void (^)(NSError *_Nullable))completion {
    atomic_store(&_cancelled, 0);
    if (!self.refreshToken.length || !self.accountName.length) {
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(steam_error(-30, @"Please sign in to Steam first."));
        });
        return;
    }

    void (^emit)(P2SteamDownloadPhase, NSString *, NSString *, double, double, uint64_t, uint64_t, uint64_t, uint64_t, double) =
        ^(P2SteamDownloadPhase phase, NSString *stage, NSString *detail,
          double frac, double pFrac, uint64_t done, uint64_t total,
          uint64_t pDone, uint64_t pTotal, double bps) {
            if (!progressBlock) return;
            P2SteamDownloadProgress *p = [P2SteamDownloadProgress new];
            p.phase = phase;
            p.stage = stage;
            p.detail = detail;
            p.fraction = fmin(fmax(frac, 0.0), 1.0);
            p.phaseFraction = fmin(fmax(pFrac, 0.0), 1.0);
            p.bytesDone = done;
            p.bytesTotal = total;
            p.phaseBytesDone = pDone;
            p.phaseBytesTotal = pTotal;
            p.bytesPerSecond = bps;
            dispatch_async(dispatch_get_main_queue(), ^{ progressBlock(p); });
        };

    dispatch_async(self.workQueue, ^{
        NSError *err = nil;
        emit(P2SteamDownloadPhaseConnecting, @"Connecting to Steam...", @"Finding nearest Steam content servers", 0.01, 0, 0, 0, 0, 0, 0);

        // 1. Discover CM WebSocket servers
        NSURL *cmListURL = [NSURL URLWithString:@"https://api.steampowered.com/ISteamDirectory/GetCMListForConnect/v1/?cellid=0&cmtype=websockets&maxcount=6"];
        NSDictionary *cmJson = [self httpJSONRequest:[NSURLRequest requestWithURL:cmListURL] eresult:NULL error:&err];
        NSArray *cmServers = cmJson[@"response"][@"serverlist"];
        if (![cmServers isKindOfClass:[NSArray class]] || !cmServers.count) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(err ?: steam_error(-31, @"Could not reach Steam directory servers."));
            });
            return;
        }

        // 2. Discover HTTPS CDN cache servers
        NSURL *cdnListURL = [NSURL URLWithString:@"https://api.steampowered.com/IContentServerDirectoryService/GetServersForSteamPipe/v1/?cell_id=0&max_servers=16"];
        NSDictionary *cdnJson = [self httpJSONRequest:[NSURLRequest requestWithURL:cdnListURL] eresult:NULL error:&err];
        NSMutableArray<NSString *> *cdnHosts = [NSMutableArray new];
        NSArray *rawServers = cdnJson[@"response"][@"servers"];
        if ([rawServers isKindOfClass:[NSArray class]]) {
            for (NSDictionary *s in rawServers) {
                if (![s isKindOfClass:[NSDictionary class]]) continue;
                NSString *type = s[@"type"] ?: @"";
                NSString *host = s[@"vhost"] ?: s[@"host"];
                if (host.length && ([type isEqualToString:@"SteamCache"] || [type isEqualToString:@"CDN"])) {
                    [cdnHosts addObject:host];
                }
            }
        }
        if (!cdnHosts.count) {
            [cdnHosts addObject:@"cache1-lax1.steamcontent.com"];
            [cdnHosts addObject:@"fastly.cdn.steampipe.steamcontent.com"];
        }

        // 3. Connect WebSocket CM & ClientLogon
        BOOL loggedIn = NO;
        for (NSDictionary *entry in cmServers) {
            if (atomic_load(&self->_cancelled)) break;
            NSString *ep = entry[@"endpoint"];
            if (!ep.length) continue;
            NSURL *wsURL = [NSURL URLWithString:[NSString stringWithFormat:@"wss://%@/cmsocket/", ep]];
            self.wsTask = [self.httpSession webSocketTaskWithURL:wsURL];
            [self.wsTask resume];
            [self pumpWSReceive];

            P2PbBuf logon;
            p2_pb_init(&logon);
            p2_pb_field_varint(&logon, 1, 65580);      // protocol_version
            p2_pb_field_string(&logon, 6, "english");  // client_language
            p2_pb_field_varint(&logon, 7, 20);         // client_os_type
            p2_pb_field_varint(&logon, 8, 1);          // should_remember_password
            p2_pb_field_string(&logon, 50, self.accountName.UTF8String);
            p2_pb_field_string(&logon, 108, self.refreshToken.UTF8String);
            NSData *resp = [self cmRequestEMsg:P2_EMSG_CLIENT_LOGON
                                    expectEMsg:P2_EMSG_CLIENT_LOGON_RESPONSE
                                 targetJobName:NULL
                                          body:logon.data
                                       bodyLen:logon.len
                                   outEResult:NULL
                                         error:&err];
            p2_pb_free(&logon);
            if (!resp) {
                [self.wsTask cancelWithCloseCode:NSURLSessionWebSocketCloseCodeNormalClosure reason:nil];
                self.wsTask = nil;
                continue;
            }
            // Parse CMsgClientLogOnResponse field 1 (eresult)
            int32_t loginER = 0;
            P2PbReader r;
            p2_pb_reader_init(&r, resp.bytes, resp.length);
            P2PbField f;
            while (p2_pb_next(&r, &f) > 0) {
                if (f.field == 1 && f.wire == 0) loginER = (int32_t)f.varint;
            }
            if (loginER == 1) {
                fprintf(stderr, "[steam] CM ClientLogon succeeded on %s\n", ep.UTF8String);
                loggedIn = YES;
                [self startHeartbeat];
                break;
            }
            fprintf(stderr, "[steam] CM ClientLogon failed on %s: eresult=%d\n", ep.UTF8String, (int)loginER);
            err = steam_error(loginER, eresult_message(loginER));
            [self.wsTask cancelWithCloseCode:NSURLSessionWebSocketCloseCodeNormalClosure reason:nil];
            self.wsTask = nil;
        }
        if (!loggedIn) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(err ?: steam_error(-32, @"Could not sign into Steam CM server."));
            });
            return;
        }

        // 4. Query PICS AppInfo for Portal 2 (AppID 620) to discover all game + Linux depots
        emit(P2SteamDownloadPhaseConnecting, @"Checking Steam library...", @"Fetching Portal 2 manifest list", 0.03, 0, 0, 0, 0, 0, 0);
        P2PbBuf appReq, picsReq;
        p2_pb_init(&appReq);
        p2_pb_field_varint(&appReq, 1, kPortal2AppID);
        p2_pb_init(&picsReq);
        p2_pb_field_bytes(&picsReq, 2, appReq.data, appReq.len); // field 2 = apps (field 1 is packages!)
        p2_pb_field_varint(&picsReq, 3, 0); // meta_data_only = false
        p2_pb_field_varint(&picsReq, 5, 1); // supports_package_tokens = true
        p2_pb_free(&appReq);

        NSData *picsResp = [self cmRequestEMsg:P2_EMSG_PICS_PRODUCT_INFO_REQ
                                    expectEMsg:P2_EMSG_PICS_PRODUCT_INFO_RESP
                                 targetJobName:NULL
                                          body:picsReq.data
                                       bodyLen:picsReq.len
                                   outEResult:NULL
                                         error:&err];
        p2_pb_free(&picsReq);
        if (!picsResp) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(err); });
            return;
        }

        // Extract AppInfo text VDF buffer (field 1 = repeated AppInfo -> field 5 = buffer,
        // or fetch via https://<http_host>/appinfo/620/sha/<hex_sha>.txt.gz if Steam offloaded it)
        const uint8_t *vdfPtr = NULL;
        size_t vdfLen = 0;
        NSData *httpVdfData = nil;
        NSString *picsHttpHost = nil;
        uint8_t appSha[20] = {0};
        BOOL hasAppSha = NO;
        {
            P2PbReader r;
            p2_pb_reader_init(&r, picsResp.bytes, picsResp.length);
            P2PbField f;
            while (p2_pb_next(&r, &f) > 0) {
                if (f.field == 8 && f.wire == 2 && f.len > 0) {
                    picsHttpHost = [[NSString alloc] initWithBytes:f.bytes length:f.len encoding:NSUTF8StringEncoding];
                } else if (f.field == 1 && f.wire == 2) {
                    P2PbReader ar;
                    p2_pb_reader_init(&ar, f.bytes, f.len);
                    P2PbField af;
                    uint32_t aid = 0;
                    const uint8_t *buf = NULL;
                    size_t blen = 0;
                    uint8_t shaTmp[20] = {0};
                    BOOL gotSha = NO;
                    while (p2_pb_next(&ar, &af) > 0) {
                        if (af.field == 1 && af.wire == 0) aid = (uint32_t)af.varint;
                        else if (af.field == 4 && af.wire == 2 && af.len == 20) { memcpy(shaTmp, af.bytes, 20); gotSha = YES; }
                        else if (af.field == 5 && af.wire == 2) { buf = af.bytes; blen = af.len; }
                    }
                    if (aid == kPortal2AppID) {
                        if (buf && blen) { vdfPtr = buf; vdfLen = blen; }
                        if (gotSha) { memcpy(appSha, shaTmp, 20); hasAppSha = YES; }
                    }
                }
            }
        }
        if ((!vdfPtr || !vdfLen) && picsHttpHost.length && hasAppSha) {
            NSString *aiURL = [NSString stringWithFormat:@"https://%@/appinfo/%u/sha/%@.txt.gz",
                               picsHttpHost, kPortal2AppID, hex_sha1(appSha)];
            dispatch_semaphore_t asem = dispatch_semaphore_create(0);
            __block NSData *gz = nil;
            [[self.httpSession dataTaskWithURL:[NSURL URLWithString:aiURL]
                             completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
                (void)r; (void)e;
                if (d.length) gz = d;
                dispatch_semaphore_signal(asem);
            }] resume];
            dispatch_semaphore_wait(asem, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC));
            if (gz.length) {
                httpVdfData = gunzip_nsdata(gz) ?: gz;
                vdfPtr = httpVdfData.bytes;
                vdfLen = httpVdfData.length;
            }
        }
        P2SteamDepotInfo depots[32];
        size_t depotCount = 0;
        if (!vdfPtr || p2_steam_parse_app_depots((const char *)vdfPtr, vdfLen, depots, 32, &depotCount) != 0) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(steam_error(-33, @"Failed to parse Portal 2 depot metadata from Steam."));
            });
            return;
        }

        // Verify both Linux depot (661) and at least one game data depot were found
        BOOL hasLinux = NO, hasGame = NO;
        for (size_t i = 0; i < depotCount; ++i) {
            if (depots[i].depot_id == kPortal2LinuxDepotID) {
                depots[i].is_linux = 1;
                depots[i].manifest_gid = kPortal2LinuxManifestGID;
                hasLinux = YES;
            } else if (!depots[i].is_linux) {
                hasGame = YES;
            }
        }
        if (!hasLinux || !hasGame) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(steam_error(-34, @"Incomplete Portal 2 depot list from Steam."));
            });
            return;
        }

        // Sort so game depots download first, then Linux depot (661) last
        for (size_t i = 0; i < depotCount; ++i) {
            for (size_t j = i + 1; j < depotCount; ++j) {
                if (depots[i].is_linux && !depots[j].is_linux) {
                    P2SteamDepotInfo tmp = depots[i];
                    depots[i] = depots[j];
                    depots[j] = tmp;
                }
            }
        }

        // 5. Request depot decryption keys (this authoritatively verifies Steam library ownership!)
        //    and manifest request codes, then download & parse manifests for every depot.
        emit(P2SteamDownloadPhaseConnecting, @"Verifying Portal 2 ownership...", @"Authorizing game & Linux depots", 0.05, 0, 0, 0, 0, 0, 0);
        uint8_t depotKeys[32][32];
        P2SteamManifest manifests[32];
        memset(manifests, 0, sizeof(manifests));
        uint64_t grandTotalBytes = 0;
        uint64_t gameTotalBytes = 0;
        uint64_t linuxTotalBytes = 0;

        for (size_t di = 0; di < depotCount; ++di) {
            if (atomic_load(&self->_cancelled)) {
                for (size_t k = 0; k < di; ++k) p2_steam_manifest_free(&manifests[k]);
                dispatch_async(dispatch_get_main_queue(), ^{ completion(steam_error(-999, @"Cancelled.")); });
                return;
            }
            uint32_t did = depots[di].depot_id;
            P2PbBuf kreq;
            p2_pb_init(&kreq);
            p2_pb_field_varint(&kreq, 1, did);
            p2_pb_field_varint(&kreq, 2, kPortal2AppID);
            NSData *kresp = [self cmRequestEMsg:P2_EMSG_CLIENT_GET_DEPOT_KEY
                                     expectEMsg:P2_EMSG_CLIENT_GET_DEPOT_KEY_RESP
                                  targetJobName:NULL
                                           body:kreq.data
                                        bodyLen:kreq.len
                                    outEResult:NULL
                                          error:&err];
            p2_pb_free(&kreq);
            int32_t keyER = 0;
            BOOL gotKey = NO;
            if (kresp) {
                P2PbReader r;
                p2_pb_reader_init(&r, kresp.bytes, kresp.length);
                P2PbField f;
                while (p2_pb_next(&r, &f) > 0) {
                    if (f.field == 1 && f.wire == 0) keyER = (int32_t)f.varint;
                    else if (f.field == 3 && f.wire == 2 && f.len == 32) {
                        memcpy(depotKeys[di], f.bytes, 32);
                        gotKey = YES;
                    }
                }
            }
            if (!gotKey || keyER != 1) {
                for (size_t k = 0; k < di; ++k) p2_steam_manifest_free(&manifests[k]);
                NSString *msg = (keyER == 15 || keyER == 24)
                    ? @"Portal 2 was not found in your Steam library. Sign in with the Steam account that owns Portal 2."
                    : [NSString stringWithFormat:@"Could not authorize Portal 2 depot %u (%@)", did, eresult_message(keyER)];
                dispatch_async(dispatch_get_main_queue(), ^{
                    completion(steam_error(keyER ? keyER : -35, msg));
                });
                return;
            }

            // GetManifestRequestCode#1
            P2PbBuf mreq;
            p2_pb_init(&mreq);
            p2_pb_field_varint(&mreq, 1, kPortal2AppID);
            p2_pb_field_varint(&mreq, 2, did);
            p2_pb_field_varint(&mreq, 3, depots[di].manifest_gid);
            p2_pb_field_string(&mreq, 4, "public");
            NSData *mresp = [self cmRequestEMsg:P2_EMSG_SERVICE_METHOD_CALL_CLIENT
                                     expectEMsg:P2_EMSG_SERVICE_METHOD_RESPONSE
                                  targetJobName:"ContentServerDirectory.GetManifestRequestCode#1"
                                           body:mreq.data
                                        bodyLen:mreq.len
                                    outEResult:NULL
                                          error:&err];
            p2_pb_free(&mreq);
            uint64_t reqCode = 0;
            if (mresp) {
                P2PbReader r;
                p2_pb_reader_init(&r, mresp.bytes, mresp.length);
                P2PbField f;
                while (p2_pb_next(&r, &f) > 0) {
                    if (f.field == 1 && f.wire == 0) reqCode = f.varint;
                }
            }

            // Download manifest from CDN
            emit(P2SteamDownloadPhaseConnecting, @"Loading manifests...",
                 [NSString stringWithFormat:@"Depot %u (%zu/%zu)", did, di + 1, depotCount],
                 0.05 + 0.03 * ((double)(di + 1) / (double)depotCount), 0, 0, 0, 0, 0, 0);
            NSData *manifestRaw = nil;
            for (NSUInteger hi = 0; hi < cdnHosts.count && !manifestRaw; ++hi) {
                NSString *murl = reqCode
                    ? [NSString stringWithFormat:@"https://%@/depot/%u/manifest/%llu/5/%llu",
                       cdnHosts[hi], did, (unsigned long long)depots[di].manifest_gid, (unsigned long long)reqCode]
                    : [NSString stringWithFormat:@"https://%@/depot/%u/manifest/%llu/5",
                       cdnHosts[hi], did, (unsigned long long)depots[di].manifest_gid];
                dispatch_semaphore_t msem = dispatch_semaphore_create(0);
                __block NSData *md = nil;
                __block NSInteger sc = 0;
                [[self.cdnSession dataTaskWithURL:[NSURL URLWithString:murl]
                                completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
                    (void)e;
                    if ([r isKindOfClass:[NSHTTPURLResponse class]]) sc = ((NSHTTPURLResponse *)r).statusCode;
                    if (sc == 200 && d.length) md = d;
                    dispatch_semaphore_signal(msem);
                }] resume];
                dispatch_semaphore_wait(msem, DISPATCH_TIME_FOREVER);
                manifestRaw = md;
            }
            if (!manifestRaw || p2_steam_parse_manifest(manifestRaw.bytes, manifestRaw.length, depotKeys[di], &manifests[di]) != 0) {
                for (size_t k = 0; k <= di; ++k) p2_steam_manifest_free(&manifests[k]);
                dispatch_async(dispatch_get_main_queue(), ^{
                    completion(steam_error(-36, [NSString stringWithFormat:@"Failed to download manifest for depot %u.", did]));
                });
                return;
            }
            for (size_t fi = 0; fi < manifests[di].file_count; ++fi) {
                if (depots[di].is_linux) {
                    linuxTotalBytes += manifests[di].files[fi].size;
                    grandTotalBytes += manifests[di].files[fi].size;
                } else if (should_keep_game_file(manifests[di].files[fi].path)) {
                    gameTotalBytes += manifests[di].files[fi].size;
                    grandTotalBytes += manifests[di].files[fi].size;
                }
            }
        }

        // Done with CM WebSocket once keys + manifests are downloaded!
        dispatch_async(self.cmLock, ^{
            if (self.heartbeatTimer) { dispatch_source_cancel(self.heartbeatTimer); self.heartbeatTimer = nil; }
            [self.wsTask cancelWithCloseCode:NSURLSessionWebSocketCloseCodeNormalClosure reason:nil];
            self.wsTask = nil;
        });

        // 6. Download all depot files into Documents/game and Documents/linux with 6-way parallelism
        NSString *gameDir = [documentsPath stringByAppendingPathComponent:@"game"];
        NSString *linuxDir = [documentsPath stringByAppendingPathComponent:@"linux"];
        NSString *prepDir = [documentsPath stringByAppendingPathComponent:@"prep"];
        NSFileManager *fm = NSFileManager.defaultManager;
        [fm createDirectoryAtPath:gameDir withIntermediateDirectories:YES attributes:nil error:nil];
        [fm createDirectoryAtPath:linuxDir withIntermediateDirectories:YES attributes:nil error:nil];

        __block _Atomic uint64_t bytesDone = 0;
        __block _Atomic uint64_t gameBytesDone = 0;
        __block _Atomic uint64_t linuxBytesDone = 0;
        __block _Atomic int failed = 0;
        __block NSError *firstFail = nil;
        NSLock *failLock = [NSLock new];
        CFAbsoluteTime tStart = CFAbsoluteTimeGetCurrent();
        __block CFAbsoluteTime lastEmit = 0;

        dispatch_semaphore_t chunkSlots = dispatch_semaphore_create(6);
        dispatch_group_t grp = dispatch_group_create();

        for (size_t di = 0; di < depotCount && !atomic_load(&failed) && !atomic_load(&self->_cancelled); ++di) {
            BOOL isLinux = depots[di].is_linux != 0;
            P2SteamDownloadPhase phase = isLinux ? P2SteamDownloadPhaseLinux : P2SteamDownloadPhaseGame;
            uint64_t phaseTotal = isLinux ? linuxTotalBytes : gameTotalBytes;
            NSString *rootDir = isLinux ? linuxDir : gameDir;
            NSString *stageName = isLinux
                ? @"Downloading Linux runtime..."
                : @"Downloading Portal 2...";
            const uint8_t *dkey = depotKeys[di];
            uint32_t did = depots[di].depot_id;

            for (size_t fi = 0; fi < manifests[di].file_count && !atomic_load(&failed) && !atomic_load(&self->_cancelled); ++fi) {
                const P2ManifestFile *mf = &manifests[di].files[fi];
                if (!isLinux && !should_keep_game_file(mf->path)) continue;

                NSString *relNS = [NSString stringWithUTF8String:mf->path];
                NSString *dstPath = [rootDir stringByAppendingPathComponent:relNS];

                // Skip already-downloaded & SHA-1 verified files (supports seamless resume!)
                if (file_matches_sha1(dstPath, mf->size, mf->sha_content)) {
                    uint64_t done = atomic_fetch_add(&bytesDone, mf->size) + mf->size;
                    uint64_t pDone = isLinux
                        ? (atomic_fetch_add(&linuxBytesDone, mf->size) + mf->size)
                        : (atomic_fetch_add(&gameBytesDone, mf->size) + mf->size);
                    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
                    if (now - lastEmit > 0.15) {
                        lastEmit = now;
                        double frac = grandTotalBytes ? (0.08 + 0.87 * ((double)done / (double)grandTotalBytes)) : 0.5;
                        double pFrac = phaseTotal ? ((double)pDone / (double)phaseTotal) : 1.0;
                        emit(phase, stageName, [NSString stringWithFormat:@"Verified %@", relNS.lastPathComponent],
                             frac, pFrac, done, grandTotalBytes, pDone, phaseTotal, 0);
                    }
                    continue;
                }

                [fm createDirectoryAtPath:dstPath.stringByDeletingLastPathComponent
              withIntermediateDirectories:YES
                               attributes:nil
                                    error:nil];

                // Write to a sibling temp file, then atomically rename when all chunks succeed
                NSString *tmpPath = [dstPath stringByAppendingString:@".p2part"];
                int fd = open(tmpPath.fileSystemRepresentation, O_CREAT | O_RDWR | O_TRUNC, 0644);
                if (fd < 0) {
                    [failLock lock];
                    if (!firstFail) firstFail = steam_error(-37, [NSString stringWithFormat:@"Cannot create file %@", relNS]);
                    [failLock unlock];
                    atomic_store(&failed, 1);
                    break;
                }
                if (mf->size > 0) (void)ftruncate(fd, (off_t)mf->size);

                // Download all chunks of this file in parallel (up to 6 concurrent chunks)
                dispatch_group_t fileGrp = dispatch_group_create();
                for (size_t ci = 0; ci < mf->chunk_count && !atomic_load(&failed) && !atomic_load(&self->_cancelled); ++ci) {
                    P2ManifestChunk ch = mf->chunks[ci];
                    dispatch_semaphore_wait(chunkSlots, DISPATCH_TIME_FOREVER);
                    dispatch_group_enter(fileGrp);
                    dispatch_group_enter(grp);

                    NSString *shaHex = hex_sha1(ch.sha);
                    NSUInteger startHost = (NSUInteger)((di * 31 + fi * 7 + ci) % cdnHosts.count);
                    uint8_t keyCopy[32];
                    memcpy(keyCopy, dkey, 32);
                    NSData *keyData = [NSData dataWithBytes:keyCopy length:32];

                    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                        BOOL ok = NO;
                        NSString *lastReason = @"network";
                        for (int attempt = 0; attempt < 6 && !ok && !atomic_load(&self->_cancelled) && !atomic_load(&failed); ++attempt) {
                            NSString *host = cdnHosts[(startHost + (NSUInteger)attempt) % cdnHosts.count];
                            NSString *curl = [NSString stringWithFormat:@"https://%@/depot/%u/chunk/%@", host, did, shaHex];
                            dispatch_semaphore_t csem = dispatch_semaphore_create(0);
                            __block NSData *rawChunk = nil;
                            __block NSInteger httpCode = 0;
                            __block NSError *httpErr = nil;
                            [[self.cdnSession dataTaskWithURL:[NSURL URLWithString:curl]
                                            completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
                                httpErr = e;
                                httpCode = [r isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)r).statusCode : 0;
                                if (httpCode == 200 && d.length) rawChunk = d;
                                dispatch_semaphore_signal(csem);
                            }] resume];
                            dispatch_semaphore_wait(csem, DISPATCH_TIME_FOREVER);
                            if (!rawChunk.length) {
                                lastReason = httpCode ? [NSString stringWithFormat:@"HTTP %ld", (long)httpCode]
                                                      : (httpErr.localizedDescription ?: @"network error");
                                continue;
                            }

                            uint8_t *dec = NULL;
                            size_t decLen = 0;
                            if (p2_steam_symmetric_decrypt(rawChunk.bytes, rawChunk.length, keyData.bytes, &dec, &decLen) != 0) {
                                lastReason = [NSString stringWithFormat:@"decrypt failed (%lu B)", (unsigned long)rawChunk.length];
                                continue;
                            }
                            uint8_t *plain = NULL;
                            size_t plainLen = 0;
                            int drc = p2_steam_decompress_chunk(dec, decLen, ch.cb_original, &plain, &plainLen);
                            if (drc != 0) {
                                uint8_t b0 = decLen > 0 ? dec[0] : 0, b1 = decLen > 1 ? dec[1] : 0;
                                uint8_t b2 = decLen > 2 ? dec[2] : 0, b3 = decLen > 3 ? dec[3] : 0;
                                lastReason = [NSString stringWithFormat:@"decompress (%02X %02X %02X %02X, %zu B)", b0, b1, b2, b3, decLen];
                                free(dec);
                                continue;
                            }
                            free(dec);

                            ssize_t wr = pwrite(fd, plain, plainLen, (off_t)ch.offset);
                            free(plain);
                            if (wr == (ssize_t)plainLen) {
                                ok = YES;
                                uint64_t done = atomic_fetch_add(&bytesDone, plainLen) + plainLen;
                                uint64_t pDone = isLinux
                                    ? (atomic_fetch_add(&linuxBytesDone, plainLen) + plainLen)
                                    : (atomic_fetch_add(&gameBytesDone, plainLen) + plainLen);
                                CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
                                if (now - lastEmit > 0.15) {
                                    lastEmit = now;
                                    double elapsed = fmax(0.1, now - tStart);
                                    double frac = grandTotalBytes ? (0.08 + 0.87 * ((double)done / (double)grandTotalBytes)) : 0.5;
                                    double pFrac = phaseTotal ? ((double)pDone / (double)phaseTotal) : 1.0;
                                    emit(phase, stageName, relNS.lastPathComponent,
                                         frac, pFrac, done, grandTotalBytes, pDone, phaseTotal, (double)done / elapsed);
                                }
                            } else {
                                lastReason = @"disk write failed";
                            }
                        }
                        if (!ok && !atomic_load(&self->_cancelled)) {
                            fprintf(stderr, "[steam] chunk failed for %s: %s\n", relNS.UTF8String, lastReason.UTF8String);
                            [failLock lock];
                            if (!firstFail) {
                                firstFail = steam_error(-38, [NSString stringWithFormat:@"Failed downloading %@ (%@)",
                                                              relNS.lastPathComponent, lastReason]);
                            }
                            [failLock unlock];
                            atomic_store(&failed, 1);
                        }
                        dispatch_group_leave(fileGrp);
                        dispatch_group_leave(grp);
                        dispatch_semaphore_signal(chunkSlots);
                    });
                }
                dispatch_group_wait(fileGrp, DISPATCH_TIME_FOREVER);
                close(fd);
                if (!atomic_load(&failed) && !atomic_load(&self->_cancelled)) {
                    [fm removeItemAtPath:dstPath error:nil];
                    [fm moveItemAtPath:tmpPath toPath:dstPath error:nil];
                } else {
                    [fm removeItemAtPath:tmpPath error:nil];
                }
            }
            if (!atomic_load(&failed) && !atomic_load(&self->_cancelled)) {
                uint64_t done = atomic_load(&bytesDone);
                emit(phase, stageName, isLinux ? @"Linux runtime downloaded" : @"Portal 2 downloaded",
                     grandTotalBytes ? (0.08 + 0.87 * ((double)done / (double)grandTotalBytes)) : 0.95,
                     1.0, done, grandTotalBytes, phaseTotal, phaseTotal, 0);
            }
        }
        dispatch_group_wait(grp, DISPATCH_TIME_FOREVER);
        for (size_t di = 0; di < depotCount; ++di) p2_steam_manifest_free(&manifests[di]);

        if (atomic_load(&self->_cancelled)) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(steam_error(-999, @"Download cancelled.")); });
            return;
        }
        if (atomic_load(&failed)) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(firstFail ?: steam_error(-39, @"Steam download interrupted. Tap Retry to resume."));
            });
            return;
        }

        // 7. Automatically prepare Documents/prep/ on-device from Documents/linux/!
        emit(P2SteamDownloadPhasePrep, @"Preparing Linux runtime...", @"Relocating Linux modules on device", 0.96, 0.95, grandTotalBytes, grandTotalBytes, linuxTotalBytes, linuxTotalBytes, 0);
        char prepErr[512] = "";
        int prc = p2_elfprep_prepare("portal2",
                                     linuxDir.fileSystemRepresentation,
                                     prepDir.fileSystemRepresentation,
                                     NULL, NULL,
                                     prepErr, sizeof(prepErr));
        if (prc != 0) {
            NSString *msg = prepErr[0] ? [NSString stringWithUTF8String:prepErr] : @"Failed to prepare Linux modules.";
            dispatch_async(dispatch_get_main_queue(), ^{ completion(steam_error(-40, msg)); });
            return;
        }

        // Exclude downloaded game/linux/prep from iCloud backups
        for (NSString *dir in @[gameDir, linuxDir, prepDir]) {
            NSURL *u = [NSURL fileURLWithPath:dir isDirectory:YES];
            [u setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
        }

        emit(P2SteamDownloadPhasePrep, @"Ready to play!", @"Portal 2 installed and verified", 1.0, 1.0, grandTotalBytes, grandTotalBytes, linuxTotalBytes, linuxTotalBytes, 0);
        dispatch_async(dispatch_get_main_queue(), ^{ completion(nil); });
    });
}

@end
#endif
