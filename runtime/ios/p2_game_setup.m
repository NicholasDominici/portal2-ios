// Native iOS Portal 2 Setup, Files Importer, and Steam Auto-Downloader UI.
#include <TargetConditionals.h>
#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <stdatomic.h>
#include <stdio.h>
#include <sys/stat.h>
#import "p2_game_setup.h"
#import "p2_steam_client.h"
#include "p2_elfprep.h"
#include "game_ios.h"
#include "scene_ios.h"

extern UIViewController *p2_scene_overlay_vc(void); // scene_ios.m

// ---- Game data inspection & smart folder import helpers ----

static BOOL dir_exists(NSString *path) {
    BOOL isDir = NO;
    return [NSFileManager.defaultManager fileExistsAtPath:path isDirectory:&isDir] && isDir;
}

static BOOL file_exists(NSString *path) {
    BOOL isDir = NO;
    return [NSFileManager.defaultManager fileExistsAtPath:path isDirectory:&isDir] && !isDir;
}

static BOOL has_portal2_game_files(NSString *dir) {
    return dir_exists([dir stringByAppendingPathComponent:@"portal2"]) &&
           (file_exists([dir stringByAppendingPathComponent:@"portal2/pak01_dir.vpk"]) ||
            dir_exists([dir stringByAppendingPathComponent:@"portal2/maps"]));
}

static BOOL has_portal2_linux_files(NSString *dir) {
    return file_exists([dir stringByAppendingPathComponent:@"portal2_linux"]) &&
           file_exists([dir stringByAppendingPathComponent:@"bin/linux32/libtier0.so"]);
}

static void exclude_dir_from_backup(NSString *path) {
    if (!dir_exists(path)) return;
    NSURL *u = [NSURL fileURLWithPath:path isDirectory:YES];
    [u setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
}

static BOOL copy_tree_with_progress(NSString *src,
                                    NSString *dst,
                                    _Atomic int *cancelled,
                                    void (^progress)(NSString *file, uint64_t bytes)) {
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm createDirectoryAtPath:dst withIntermediateDirectories:YES attributes:nil error:nil];
    NSDirectoryEnumerator<NSString *> *en = [fm enumeratorAtPath:src];
    NSString *rel = nil;
    uint64_t totalBytes = 0;
    CFAbsoluteTime lastEmit = 0;
    while ((rel = [en nextObject]) != nil) {
        if (cancelled && atomic_load(cancelled)) return NO;
        NSString *sp = [src stringByAppendingPathComponent:rel];
        NSString *dp = [dst stringByAppendingPathComponent:rel];
        BOOL isDir = NO;
        if (![fm fileExistsAtPath:sp isDirectory:&isDir]) continue;
        if (isDir) {
            [fm createDirectoryAtPath:dp withIntermediateDirectories:YES attributes:nil error:nil];
            continue;
        }
        [fm createDirectoryAtPath:dp.stringByDeletingLastPathComponent
      withIntermediateDirectories:YES
                       attributes:nil
                            error:nil];
        [fm removeItemAtPath:dp error:nil];
        NSError *copyErr = nil;
        if (![fm copyItemAtPath:sp toPath:dp error:&copyErr]) {
            return NO;
        }
        NSDictionary *attrs = [fm attributesOfItemAtPath:dp error:nil];
        totalBytes += [attrs[NSFileSize] unsignedLongLongValue];
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        if (progress && now - lastEmit > 0.15) {
            lastEmit = now;
            progress(rel.lastPathComponent, totalBytes);
        }
    }
    if (progress) progress(@"Done", totalBytes);
    return YES;
}

static NSString *fmt_bytes(uint64_t b) {
    if (b >= 1024ULL * 1024ULL * 1024ULL) {
        return [NSString stringWithFormat:@"%.2f GB", (double)b / (1024.0 * 1024.0 * 1024.0)];
    }
    if (b >= 1024ULL * 1024ULL) {
        return [NSString stringWithFormat:@"%.1f MB", (double)b / (1024.0 * 1024.0)];
    }
    if (b >= 1024ULL) {
        return [NSString stringWithFormat:@"%.0f KB", (double)b / 1024.0];
    }
    return [NSString stringWithFormat:@"%llu B", (unsigned long long)b];
}

// ---- Aperture Laboratories Native iOS Setup Controller ----

@interface P2GameSetupViewController : UIViewController <UIDocumentPickerDelegate, UITextFieldDelegate> {
    _Atomic int _importCancelled;
}
@property (nonatomic, copy) NSString *appName;
@property (nonatomic, copy) NSString *gameID;
@property (nonatomic, copy) NSString *documentsDir;
@property (nonatomic, assign) BOOL blockingLaunchMode;
@property (nonatomic, copy, nullable) void (^onReadyToLaunch)(void);

@property (nonatomic, strong) P2SteamClient *steamClient;
@property (nonatomic, assign) BOOL busy;

@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIStackView *stack;

// Status rows
@property (nonatomic, strong) UIImageView *gameIcon;
@property (nonatomic, strong) UILabel *gameStatusLbl;
@property (nonatomic, strong) UIImageView *linuxIcon;
@property (nonatomic, strong) UILabel *linuxStatusLbl;
@property (nonatomic, strong) UIImageView *prepIcon;
@property (nonatomic, strong) UILabel *prepStatusLbl;

// Steam login card
@property (nonatomic, strong) UITextField *userField;
@property (nonatomic, strong) UITextField *passField;
@property (nonatomic, strong) UIButton *steamBtn;
@property (nonatomic, strong) UIView *guardBox;
@property (nonatomic, strong) UILabel *guardHintLbl;
@property (nonatomic, strong) UITextField *guardCodeField;
@property (nonatomic, strong) UIButton *guardVerifyBtn;

// Progress / error card
@property (nonatomic, strong) UIView *progressCard;
@property (nonatomic, strong) UILabel *progressStageLbl;
@property (nonatomic, strong) UILabel *progressDetailLbl;
@property (nonatomic, strong) UIProgressView *progressBar;
@property (nonatomic, strong) UIButton *cancelBtn;
@property (nonatomic, strong) UILabel *messageLbl;

// Import & Launch buttons
@property (nonatomic, strong) UIButton *importBtn;
@property (nonatomic, strong) UIButton *launchBtn;
@end

@implementation P2GameSetupViewController

- (UIColor *)apertureCyan { return [UIColor colorWithRed:0.10 green:0.64 blue:1.0 alpha:1.0]; }
- (UIColor *)apertureOrange { return [UIColor colorWithRed:0.96 green:0.48 blue:0.11 alpha:1.0]; }
- (UIColor *)cardBG { return [UIColor colorWithRed:0.09 green:0.11 blue:0.15 alpha:1.0]; }
- (UIColor *)fieldBG { return [UIColor colorWithRed:0.06 green:0.08 blue:0.11 alpha:1.0]; }

- (UIView *)makeCard {
    UIView *v = [UIView new];
    v.translatesAutoresizingMaskIntoConstraints = NO;
    v.backgroundColor = [self cardBG];
    v.layer.cornerRadius = 16;
    v.layer.borderWidth = 1.0;
    v.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.09].CGColor;
    return v;
}

- (UITextField *)makeFieldWithPlaceholder:(NSString *)ph secure:(BOOL)secure {
    UITextField *tf = [UITextField new];
    tf.translatesAutoresizingMaskIntoConstraints = NO;
    tf.backgroundColor = [self fieldBG];
    tf.textColor = UIColor.whiteColor;
    tf.tintColor = [self apertureCyan];
    tf.font = [UIFont systemFontOfSize:15 weight:UIFontWeightRegular];
    tf.attributedPlaceholder = [[NSAttributedString alloc]
        initWithString:ph
            attributes:@{NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.38]}];
    tf.autocorrectionType = UITextAutocorrectionTypeNo;
    tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
    tf.spellCheckingType = UITextSpellCheckingTypeNo;
    tf.secureTextEntry = secure;
    tf.layer.cornerRadius = 10;
    tf.layer.borderWidth = 1.0;
    tf.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.10].CGColor;
    tf.leftView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 12, 1)];
    tf.leftViewMode = UITextFieldViewModeAlways;
    tf.delegate = self;
    [tf.heightAnchor constraintEqualToConstant:44].active = YES;
    return tf;
}

- (UIButton *)makeButtonWithTitle:(NSString *)title symbol:(NSString *)sym bg:(UIColor *)bg action:(SEL)sel {
    UIButtonConfiguration *cfg = [UIButtonConfiguration filledButtonConfiguration];
    cfg.title = title;
    cfg.baseBackgroundColor = bg;
    cfg.baseForegroundColor = UIColor.whiteColor;
    cfg.cornerStyle = UIButtonConfigurationCornerStyleMedium;
    cfg.contentInsets = NSDirectionalEdgeInsetsMake(12, 16, 12, 16);
    if (sym.length) {
        cfg.image = [UIImage systemImageNamed:sym];
        cfg.imagePadding = 8;
    }
    UIButton *b = [UIButton buttonWithConfiguration:cfg primaryAction:nil];
    b.translatesAutoresizingMaskIntoConstraints = NO;
    [b addTarget:self action:sel forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (UIView *)makeStatusRowWithTitle:(NSString *)title iconOut:(UIImageView **)iconOut statusOut:(UILabel **)statusOut {
    UIStackView *row = [UIStackView new];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 10;

    UIImageView *iv = [UIImageView new];
    iv.translatesAutoresizingMaskIntoConstraints = NO;
    [iv.widthAnchor constraintEqualToConstant:22].active = YES;
    [iv.heightAnchor constraintEqualToConstant:22].active = YES;
    iv.contentMode = UIViewContentModeScaleAspectFit;

    UILabel *tl = [UILabel new];
    tl.text = title;
    tl.textColor = UIColor.whiteColor;
    tl.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];

    UILabel *sl = [UILabel new];
    sl.textColor = [UIColor colorWithWhite:0.75 alpha:1.0];
    sl.font = [UIFont systemFontOfSize:12 weight:UIFontWeightRegular];
    sl.textAlignment = NSTextAlignmentRight;
    [sl setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

    [row addArrangedSubview:iv];
    [row addArrangedSubview:tl];
    [row addArrangedSubview:sl];
    *iconOut = iv;
    *statusOut = sl;
    return row;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.view.backgroundColor = [UIColor colorWithRed:0.047 green:0.063 blue:0.086 alpha:1.0];
    self.title = [NSString stringWithFormat:@"%@ Setup", self.appName ?: @"Portal 2"];
    self.steamClient = [P2SteamClient new];

    if (!self.blockingLaunchMode) {
        self.navigationItem.rightBarButtonItem =
            [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                          target:self
                                                          action:@selector(closeTapped)];
    }

    UITapGestureRecognizer *dismissKB = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(endEditingTap)];
    dismissKB.cancelsTouchesInView = NO;
    [self.view addGestureRecognizer:dismissKB];

    self.scrollView = [UIScrollView new];
    self.scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    self.scrollView.alwaysBounceVertical = YES;
    self.scrollView.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    [self.view addSubview:self.scrollView];

    self.stack = [UIStackView new];
    self.stack.translatesAutoresizingMaskIntoConstraints = NO;
    self.stack.axis = UILayoutConstraintAxisVertical;
    self.stack.spacing = 16;
    [self.scrollView addSubview:self.stack];

    [NSLayoutConstraint activateConstraints:@[
        [self.scrollView.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [self.scrollView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.scrollView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.scrollView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [self.stack.topAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.topAnchor constant:16],
        [self.stack.bottomAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.bottomAnchor constant:-28],
        [self.stack.centerXAnchor constraintEqualToAnchor:self.scrollView.frameLayoutGuide.centerXAnchor],
        [self.stack.widthAnchor constraintLessThanOrEqualToConstant:560],
        [self.stack.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.scrollView.frameLayoutGuide.leadingAnchor constant:16],
        [self.stack.trailingAnchor constraintLessThanOrEqualToAnchor:self.scrollView.frameLayoutGuide.trailingAnchor constant:-16],
    ]];
    NSLayoutConstraint *prefW = [self.stack.widthAnchor constraintEqualToAnchor:self.scrollView.frameLayoutGuide.widthAnchor constant:-32];
    prefW.priority = UILayoutPriorityDefaultHigh;
    prefW.active = YES;

    // Header
    UILabel *hdr = [UILabel new];
    hdr.text = @"APERTURE SCIENCE · GAME DATA";
    hdr.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightBold];
    hdr.textColor = [self apertureCyan];
    [self.stack addArrangedSubview:hdr];

    UILabel *sub = [UILabel new];
    sub.text = @"Sign in with your Steam account to download Portal 2 automatically, or import your Portal 2 & Linux files from the Files app.";
    sub.font = [UIFont systemFontOfSize:14 weight:UIFontWeightRegular];
    sub.textColor = [UIColor colorWithWhite:0.78 alpha:1.0];
    sub.numberOfLines = 0;
    [self.stack addArrangedSubview:sub];

    // 1. Status Card
    UIView *statusCard = [self makeCard];
    UIStackView *stStack = [UIStackView new];
    stStack.translatesAutoresizingMaskIntoConstraints = NO;
    stStack.axis = UILayoutConstraintAxisVertical;
    stStack.spacing = 10;
    [statusCard addSubview:stStack];
    [NSLayoutConstraint activateConstraints:@[
        [stStack.topAnchor constraintEqualToAnchor:statusCard.topAnchor constant:14],
        [stStack.leadingAnchor constraintEqualToAnchor:statusCard.leadingAnchor constant:16],
        [stStack.trailingAnchor constraintEqualToAnchor:statusCard.trailingAnchor constant:-16],
        [stStack.bottomAnchor constraintEqualToAnchor:statusCard.bottomAnchor constant:-14],
    ]];
    UIImageView *gi = nil, *li = nil, *pi = nil;
    UILabel *gs = nil, *ls = nil, *ps = nil;
    [stStack addArrangedSubview:[self makeStatusRowWithTitle:@"Portal 2 Game Files" iconOut:&gi statusOut:&gs]];
    [stStack addArrangedSubview:[self makeStatusRowWithTitle:@"Steam Linux Build (Depot 661)" iconOut:&li statusOut:&ls]];
    [stStack addArrangedSubview:[self makeStatusRowWithTitle:@"Prepared Runtime Modules" iconOut:&pi statusOut:&ps]];
    self.gameIcon = gi; self.gameStatusLbl = gs;
    self.linuxIcon = li; self.linuxStatusLbl = ls;
    self.prepIcon = pi; self.prepStatusLbl = ps;
    [self.stack addArrangedSubview:statusCard];

    // 2. Steam Login & Automatic Download Card
    UIView *steamCard = [self makeCard];
    UIStackView *smStack = [UIStackView new];
    smStack.translatesAutoresizingMaskIntoConstraints = NO;
    smStack.axis = UILayoutConstraintAxisVertical;
    smStack.spacing = 12;
    [steamCard addSubview:smStack];
    [NSLayoutConstraint activateConstraints:@[
        [smStack.topAnchor constraintEqualToAnchor:steamCard.topAnchor constant:16],
        [smStack.leadingAnchor constraintEqualToAnchor:steamCard.leadingAnchor constant:16],
        [smStack.trailingAnchor constraintEqualToAnchor:steamCard.trailingAnchor constant:-16],
        [smStack.bottomAnchor constraintEqualToAnchor:steamCard.bottomAnchor constant:-16],
    ]];

    UILabel *smTitle = [UILabel new];
    smTitle.text = @"Option 1 · Sign in with Steam";
    smTitle.font = [UIFont systemFontOfSize:16 weight:UIFontWeightBold];
    smTitle.textColor = UIColor.whiteColor;
    [smStack addArrangedSubview:smTitle];

    UILabel *smDesc = [UILabel new];
    smDesc.text = @"Verifies Portal 2 in your Steam library and downloads the game + Linux build straight to your device. Credentials go directly to Steam and are never stored.";
    smDesc.font = [UIFont systemFontOfSize:13];
    smDesc.textColor = [UIColor colorWithWhite:0.70 alpha:1.0];
    smDesc.numberOfLines = 0;
    [smStack addArrangedSubview:smDesc];

    self.userField = [self makeFieldWithPlaceholder:@"Steam Username" secure:NO];
    self.userField.returnKeyType = UIReturnKeyNext;
    self.passField = [self makeFieldWithPlaceholder:@"Steam Password" secure:YES];
    self.passField.returnKeyType = UIReturnKeyGo;
    self.steamBtn = [self makeButtonWithTitle:@"Sign in & Download Portal 2"
                                       symbol:@"arrow.down.circle.fill"
                                           bg:[self apertureCyan]
                                       action:@selector(steamSignInTapped)];
    [smStack addArrangedSubview:self.userField];
    [smStack addArrangedSubview:self.passField];
    [smStack addArrangedSubview:self.steamBtn];

    // Inline Steam Guard verification box (hidden until requested)
    self.guardBox = [UIView new];
    self.guardBox.hidden = YES;
    UIStackView *gStack = [UIStackView new];
    gStack.translatesAutoresizingMaskIntoConstraints = NO;
    gStack.axis = UILayoutConstraintAxisVertical;
    gStack.spacing = 10;
    [self.guardBox addSubview:gStack];
    [NSLayoutConstraint activateConstraints:@[
        [gStack.topAnchor constraintEqualToAnchor:self.guardBox.topAnchor constant:6],
        [gStack.leadingAnchor constraintEqualToAnchor:self.guardBox.leadingAnchor],
        [gStack.trailingAnchor constraintEqualToAnchor:self.guardBox.trailingAnchor],
        [gStack.bottomAnchor constraintEqualToAnchor:self.guardBox.bottomAnchor],
    ]];
    self.guardHintLbl = [UILabel new];
    self.guardHintLbl.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    self.guardHintLbl.textColor = [self apertureOrange];
    self.guardHintLbl.numberOfLines = 0;
    self.guardCodeField = [self makeFieldWithPlaceholder:@"5-character Steam Guard code" secure:NO];
    self.guardCodeField.autocapitalizationType = UITextAutocapitalizationTypeAllCharacters;
    self.guardVerifyBtn = [self makeButtonWithTitle:@"Verify Steam Guard Code"
                                             symbol:@"lock.shield.fill"
                                                 bg:[self apertureOrange]
                                             action:@selector(verifyGuardCodeTapped)];
    [gStack addArrangedSubview:self.guardHintLbl];
    [gStack addArrangedSubview:self.guardCodeField];
    [gStack addArrangedSubview:self.guardVerifyBtn];
    [smStack addArrangedSubview:self.guardBox];
    [self.stack addArrangedSubview:steamCard];

    // 3. Progress Card (hidden until downloading or importing)
    self.progressCard = [self makeCard];
    self.progressCard.hidden = YES;
    UIStackView *prStack = [UIStackView new];
    prStack.translatesAutoresizingMaskIntoConstraints = NO;
    prStack.axis = UILayoutConstraintAxisVertical;
    prStack.spacing = 8;
    [self.progressCard addSubview:prStack];
    [NSLayoutConstraint activateConstraints:@[
        [prStack.topAnchor constraintEqualToAnchor:self.progressCard.topAnchor constant:14],
        [prStack.leadingAnchor constraintEqualToAnchor:self.progressCard.leadingAnchor constant:16],
        [prStack.trailingAnchor constraintEqualToAnchor:self.progressCard.trailingAnchor constant:-16],
        [prStack.bottomAnchor constraintEqualToAnchor:self.progressCard.bottomAnchor constant:-14],
    ]];
    self.progressStageLbl = [UILabel new];
    self.progressStageLbl.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    self.progressStageLbl.textColor = UIColor.whiteColor;
    self.progressDetailLbl = [UILabel new];
    self.progressDetailLbl.font = [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightRegular];
    self.progressDetailLbl.textColor = [UIColor colorWithWhite:0.72 alpha:1.0];
    self.progressDetailLbl.numberOfLines = 2;
    self.progressBar = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    self.progressBar.tintColor = [self apertureCyan];
    self.progressBar.trackTintColor = [UIColor colorWithWhite:1.0 alpha:0.12];
    self.cancelBtn = [self makeButtonWithTitle:@"Cancel"
                                        symbol:@"xmark.circle"
                                            bg:[UIColor colorWithRed:0.35 green:0.14 blue:0.15 alpha:1.0]
                                        action:@selector(cancelOperationTapped)];
    [prStack addArrangedSubview:self.progressStageLbl];
    [prStack addArrangedSubview:self.progressDetailLbl];
    [prStack addArrangedSubview:self.progressBar];
    [prStack addArrangedSubview:self.cancelBtn];
    [self.stack addArrangedSubview:self.progressCard];

    // Inline error / info banner
    self.messageLbl = [UILabel new];
    self.messageLbl.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    self.messageLbl.textColor = [UIColor colorWithRed:1.0 green:0.45 blue:0.38 alpha:1.0];
    self.messageLbl.numberOfLines = 0;
    self.messageLbl.hidden = YES;
    [self.stack addArrangedSubview:self.messageLbl];

    // 4. Import from Files Card
    UIView *impCard = [self makeCard];
    UIStackView *imStack = [UIStackView new];
    imStack.translatesAutoresizingMaskIntoConstraints = NO;
    imStack.axis = UILayoutConstraintAxisVertical;
    imStack.spacing = 10;
    [impCard addSubview:imStack];
    [NSLayoutConstraint activateConstraints:@[
        [imStack.topAnchor constraintEqualToAnchor:impCard.topAnchor constant:16],
        [imStack.leadingAnchor constraintEqualToAnchor:impCard.leadingAnchor constant:16],
        [imStack.trailingAnchor constraintEqualToAnchor:impCard.trailingAnchor constant:-16],
        [imStack.bottomAnchor constraintEqualToAnchor:impCard.bottomAnchor constant:-16],
    ]];
    UILabel *imTitle = [UILabel new];
    imTitle.text = @"Option 2 · Import from Files";
    imTitle.font = [UIFont systemFontOfSize:16 weight:UIFontWeightBold];
    imTitle.textColor = UIColor.whiteColor;
    UILabel *imDesc = [UILabel new];
    imDesc.text = @"Already copied your Portal 2 game folder and Steam Linux build (depot 661) onto your iPhone, iCloud Drive, or USB drive? Pick the folder here — Portal 2 prepares its runtime modules automatically on-device.";
    imDesc.font = [UIFont systemFontOfSize:13];
    imDesc.textColor = [UIColor colorWithWhite:0.70 alpha:1.0];
    imDesc.numberOfLines = 0;
    self.importBtn = [self makeButtonWithTitle:@"Import Game Folder from Files"
                                        symbol:@"folder.badge.plus"
                                            bg:[UIColor colorWithWhite:0.20 alpha:1.0]
                                        action:@selector(importFolderTapped)];
    [imStack addArrangedSubview:imTitle];
    [imStack addArrangedSubview:imDesc];
    [imStack addArrangedSubview:self.importBtn];
    [self.stack addArrangedSubview:impCard];

    // 5. Bottom Launch / Refresh row
    self.launchBtn = [self makeButtonWithTitle:[NSString stringWithFormat:@"Launch %@", self.appName ?: @"Portal 2"]
                                        symbol:@"play.fill"
                                            bg:[UIColor colorWithRed:0.14 green:0.65 blue:0.35 alpha:1.0]
                                        action:@selector(launchTapped)];
    [self.stack addArrangedSubview:self.launchBtn];

    UIButton *refreshBtn = [self makeButtonWithTitle:@"Check Files Folder Again"
                                              symbol:@"arrow.clockwise"
                                                  bg:[UIColor colorWithWhite:0.14 alpha:1.0]
                                              action:@selector(refreshTapped)];
    [self.stack addArrangedSubview:refreshBtn];

    [self refreshStatusAndAutoPrep:YES];
}

- (void)endEditingTap { [self.view endEditing:YES]; }

- (BOOL)textFieldShouldReturn:(UITextField *)tf {
    if (tf == self.userField) { [self.passField becomeFirstResponder]; return NO; }
    if (tf == self.passField) { [tf resignFirstResponder]; [self steamSignInTapped]; return NO; }
    if (tf == self.guardCodeField) { [tf resignFirstResponder]; [self verifyGuardCodeTapped]; return NO; }
    return YES;
}

- (void)showMessage:(nullable NSString *)msg isError:(BOOL)isError {
    if (!msg.length) {
        self.messageLbl.hidden = YES;
        return;
    }
    self.messageLbl.text = msg;
    self.messageLbl.textColor = isError
        ? [UIColor colorWithRed:1.0 green:0.45 blue:0.38 alpha:1.0]
        : [UIColor colorWithRed:0.35 green:0.88 blue:0.55 alpha:1.0];
    self.messageLbl.hidden = NO;
}

- (void)setBusyState:(BOOL)busy {
    self.busy = busy;
    self.steamBtn.enabled = !busy;
    self.importBtn.enabled = !busy;
    self.userField.enabled = !busy;
    self.passField.enabled = !busy;
    self.progressCard.hidden = !busy;
}

- (void)applyStatusIcon:(UIImageView *)iv label:(UILabel *)lbl ok:(BOOL)ok text:(NSString *)text {
    iv.image = [UIImage systemImageNamed:ok ? @"checkmark.circle.fill" : @"circle.dashed"];
    iv.tintColor = ok ? [UIColor colorWithRed:0.25 green:0.84 blue:0.45 alpha:1.0]
                      : [UIColor colorWithWhite:0.45 alpha:1.0];
    lbl.text = text;
    lbl.textColor = ok ? [UIColor colorWithRed:0.45 green:0.90 blue:0.58 alpha:1.0]
                       : [UIColor colorWithWhite:0.60 alpha:1.0];
}

- (void)refreshStatusAndAutoPrep:(BOOL)autoPrep {
    NSString *gameDir = [self.documentsDir stringByAppendingPathComponent:@"game"];
    NSString *linuxDir = [self.documentsDir stringByAppendingPathComponent:@"linux"];
    NSString *prepDir = [self.documentsDir stringByAppendingPathComponent:@"prep"];
    const char *gid = self.gameID.length ? self.gameID.UTF8String : "portal2";

    BOOL hasGame = has_portal2_game_files(gameDir);
    BOOL hasLinux = has_portal2_linux_files(linuxDir);
    BOOL hasPrep = p2_elfprep_is_ready(gid, prepDir.fileSystemRepresentation) != 0;

    // Auto-prepare Documents/prep/ on-device whenever Documents/linux/ is already present!
    if (autoPrep && hasLinux && !hasPrep && !self.busy) {
        [self setBusyState:YES];
        self.progressStageLbl.text = @"Preparing Linux Runtime Modules...";
        self.progressDetailLbl.text = @"Relocating Portal 2 Linux libraries on device";
        self.progressBar.progress = 0.5f;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            char err[512] = "";
            int rc = p2_elfprep_prepare(gid, linuxDir.fileSystemRepresentation,
                                        prepDir.fileSystemRepresentation,
                                        NULL, NULL, err, sizeof(err));
            exclude_dir_from_backup(prepDir);
            NSString *errText = err[0] ? [NSString stringWithUTF8String:err] : @"unknown error";
            dispatch_async(dispatch_get_main_queue(), ^{
                [self setBusyState:NO];
                if (rc != 0) {
                    [self showMessage:[NSString stringWithFormat:@"Could not prepare Linux modules: %@", errText] isError:YES];
                } else {
                    [self showMessage:@"Runtime modules prepared automatically on device." isError:NO];
                }
                [self refreshStatusAndAutoPrep:NO];
            });
        });
        return;
    }

    [self applyStatusIcon:self.gameIcon label:self.gameStatusLbl ok:hasGame text:hasGame ? @"Ready" : @"Missing"];
    [self applyStatusIcon:self.linuxIcon label:self.linuxStatusLbl ok:hasLinux text:hasLinux ? @"Ready" : @"Missing"];
    [self applyStatusIcon:self.prepIcon label:self.prepStatusLbl ok:hasPrep text:hasPrep ? @"Ready" : (hasLinux ? @"Auto-preparing..." : @"Auto from Linux")];

    BOOL allReady = hasGame && hasLinux && hasPrep;
    self.launchBtn.enabled = allReady && !self.busy;
    self.launchBtn.alpha = allReady ? 1.0 : 0.45;
}

// ---- Steam Login Flow ----

- (void)steamSignInTapped {
    [self.view endEditing:YES];
    [self showMessage:nil isError:NO];
    self.guardBox.hidden = YES;
    [self setBusyState:YES];
    self.progressStageLbl.text = @"Signing in to Steam...";
    self.progressDetailLbl.text = @"Encrypting credentials with Steam RSA key";
    self.progressBar.progress = 0.05f;

    __weak typeof(self) weakSelf = self;
    [self.steamClient beginLoginWithUsername:self.userField.text ?: @""
                                    password:self.passField.text ?: @""
                                  completion:^(P2SteamAuthChallenge *ch, NSError *err) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        if (err) {
            [s setBusyState:NO];
            [s showMessage:err.localizedDescription isError:YES];
            return;
        }
        if (ch.mode == P2SteamGuardModeNone) {
            [s pollAndDownload];
            return;
        }
        s.guardHintLbl.text = ch.detailMessage;
        s.guardCodeField.hidden = !ch.acceptsCodeFallback;
        s.guardVerifyBtn.hidden = !ch.acceptsCodeFallback;
        s.guardBox.hidden = NO;
        if (ch.mode == P2SteamGuardModeMobileApp) {
            // Start polling right away so tapping Approve in Steam Mobile App completes automatically!
            [s pollAndDownload];
        } else {
            // Wait for user to type the 5-character Email/Authenticator code
            [s setBusyState:NO];
            [s.guardCodeField becomeFirstResponder];
        }
    }];
}

- (void)verifyGuardCodeTapped {
    [self.view endEditing:YES];
    [self showMessage:nil isError:NO];
    [self setBusyState:YES];
    self.progressStageLbl.text = @"Verifying Steam Guard...";
    self.progressDetailLbl.text = @"Confirming 5-character code with Steam";
    self.progressBar.progress = 0.08f;

    __weak typeof(self) weakSelf = self;
    [self.steamClient submitGuardCode:self.guardCodeField.text ?: @"" completion:^(NSError *err) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        if (err) {
            [s setBusyState:NO];
            [s showMessage:err.localizedDescription isError:YES];
            return;
        }
        [s pollAndDownload];
    }];
}

- (void)pollAndDownload {
    [self setBusyState:YES];
    self.progressStageLbl.text = @"Waiting for Steam confirmation...";
    self.progressDetailLbl.text = @"Approve in Steam Mobile App or wait a moment";

    __weak typeof(self) weakSelf = self;
    [self.steamClient pollUntilAuthenticatedWithStatus:^(NSString *status) {
        weakSelf.progressDetailLbl.text = status;
    } completion:^(NSError *err) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        if (err) {
            [s setBusyState:NO];
            [s showMessage:err.localizedDescription isError:YES];
            return;
        }
        s.guardBox.hidden = YES;
        s.passField.text = @"";
        [s startSteamDownload];
    }];
}

- (void)startSteamDownload {
    [self setBusyState:YES];
    [self showMessage:nil isError:NO];
    __weak typeof(self) weakSelf = self;
    [self.steamClient downloadPortal2ToDocuments:self.documentsDir
                                        progress:^(P2SteamDownloadProgress *p) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        s.progressStageLbl.text = p.stage;
        if (p.bytesTotal > 0) {
            NSString *speed = p.bytesPerSecond > 1024 ? [NSString stringWithFormat:@" · %@/s", fmt_bytes((uint64_t)p.bytesPerSecond)] : @"";
            s.progressDetailLbl.text = [NSString stringWithFormat:@"%@ / %@%@\n%@",
                                        fmt_bytes(p.bytesDone), fmt_bytes(p.bytesTotal), speed, p.detail ?: @""];
        } else {
            s.progressDetailLbl.text = p.detail ?: @"";
        }
        s.progressBar.progress = (float)p.fraction;
    } completion:^(NSError *err) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        [s setBusyState:NO];
        [s refreshStatusAndAutoPrep:NO];
        if (err) {
            [s showMessage:err.localizedDescription isError:YES];
        } else {
            [s showMessage:@"Portal 2 downloaded & verified! Tap Launch Portal 2 to play." isError:NO];
        }
    }];
}

// ---- Files App Folder Importer ----

- (void)importFolderTapped {
    [self showMessage:nil isError:NO];
    UIDocumentPickerViewController *picker =
        [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeFolder]];
    picker.delegate = self;
    picker.allowsMultipleSelection = NO;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    (void)controller;
    NSURL *picked = urls.firstObject;
    if (!picked) return;

    atomic_store(&_importCancelled, 0);
    [self setBusyState:YES];
    self.progressStageLbl.text = @"Importing Portal 2 Files...";
    self.progressDetailLbl.text = [NSString stringWithFormat:@"Inspecting %@", picked.lastPathComponent];
    self.progressBar.progress = 0.05f;

    NSString *docs = self.documentsDir;
    const char *gid = self.gameID.length ? self.gameID.UTF8String : "portal2";

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL scoped = [picked startAccessingSecurityScopedResource];
        NSString *src = picked.path;
        NSString *gameDst = [docs stringByAppendingPathComponent:@"game"];
        NSString *linuxDst = [docs stringByAppendingPathComponent:@"linux"];
        NSString *prepDst = [docs stringByAppendingPathComponent:@"prep"];
        NSFileManager *fm = NSFileManager.defaultManager;

        BOOL importedGame = NO, importedLinux = NO, importedPrep = NO;
        NSString *errMsg = nil;

        void (^report)(NSString *, NSString *, float) = ^(NSString *st, NSString *det, float prog) {
            dispatch_async(dispatch_get_main_queue(), ^{
                self.progressStageLbl.text = st;
                self.progressDetailLbl.text = det;
                self.progressBar.progress = prog;
            });
        };

        // Case 1: Companion Portal2-Data bundle (contains game/, linux/, and optionally prep/)
        BOOL hasSubGame = has_portal2_game_files([src stringByAppendingPathComponent:@"game"]);
        BOOL hasSubLinux = has_portal2_linux_files([src stringByAppendingPathComponent:@"linux"]);
        BOOL hasSubPrep = p2_elfprep_is_ready(gid, [src stringByAppendingPathComponent:@"prep"].fileSystemRepresentation) != 0;

        if (hasSubGame || hasSubLinux || hasSubPrep) {
            if (hasSubGame) {
                report(@"Importing Portal 2 Game Files...", @"Copying game/", 0.15f);
                importedGame = copy_tree_with_progress([src stringByAppendingPathComponent:@"game"], gameDst, &self->_importCancelled,
                                                       ^(NSString *f, uint64_t b) { report(@"Importing Portal 2 Game Files...", [NSString stringWithFormat:@"%@ (%@)", f, fmt_bytes(b)], 0.45f); });
            }
            if (hasSubLinux && !atomic_load(&self->_importCancelled)) {
                report(@"Importing Steam Linux Build...", @"Copying linux/", 0.72f);
                importedLinux = copy_tree_with_progress([src stringByAppendingPathComponent:@"linux"], linuxDst, &self->_importCancelled,
                                                        ^(NSString *f, uint64_t b) { report(@"Importing Steam Linux Build...", [NSString stringWithFormat:@"%@ (%@)", f, fmt_bytes(b)], 0.82f); });
            }
            if (hasSubPrep && !atomic_load(&self->_importCancelled)) {
                report(@"Importing Runtime Modules...", @"Copying prep/", 0.90f);
                importedPrep = copy_tree_with_progress([src stringByAppendingPathComponent:@"prep"], prepDst, &self->_importCancelled, nil);
            }
        } else {
            // Case 2: Direct Portal 2 game install or combined Steam Linux install (portal2/ + portal2_linux)
            if (has_portal2_game_files(src)) {
                NSArray<NSString *> *subtrees = @[@"portal2", @"portal2_dlc1", @"portal2_dlc2", @"platform", @"update", @"bin"];
                [fm createDirectoryAtPath:gameDst withIntermediateDirectories:YES attributes:nil error:nil];
                for (NSUInteger i = 0; i < subtrees.count && !atomic_load(&self->_importCancelled); ++i) {
                    NSString *sub = subtrees[i];
                    NSString *sp = [src stringByAppendingPathComponent:sub];
                    if (!dir_exists(sp)) continue;
                    float frac = 0.10f + 0.60f * ((float)i / (float)subtrees.count);
                    report(@"Importing Portal 2 Game Files...", [NSString stringWithFormat:@"Copying %@/", sub], frac);
                    copy_tree_with_progress(sp, [gameDst stringByAppendingPathComponent:sub], &self->_importCancelled,
                                            ^(NSString *f, uint64_t b) { report(@"Importing Portal 2 Game Files...", [NSString stringWithFormat:@"%@/%@ (%@)", sub, f, fmt_bytes(b)], frac); });
                }
                importedGame = has_portal2_game_files(gameDst);
            }
            // Case 3: Steam Linux depot 661 (standalone or inside combined Linux Portal 2 folder)
            if (has_portal2_linux_files(src) && !atomic_load(&self->_importCancelled)) {
                report(@"Importing Steam Linux Build...", @"Copying portal2_linux & linux32 libraries", 0.78f);
                [fm createDirectoryAtPath:linuxDst withIntermediateDirectories:YES attributes:nil error:nil];
                NSString *exeSrc = [src stringByAppendingPathComponent:@"portal2_linux"];
                NSString *exeDst = [linuxDst stringByAppendingPathComponent:@"portal2_linux"];
                [fm removeItemAtPath:exeDst error:nil];
                [fm copyItemAtPath:exeSrc toPath:exeDst error:nil];
                if (dir_exists([src stringByAppendingPathComponent:@"bin/linux32"])) {
                    copy_tree_with_progress([src stringByAppendingPathComponent:@"bin/linux32"],
                                            [linuxDst stringByAppendingPathComponent:@"bin/linux32"],
                                            &self->_importCancelled, nil);
                }
                if (dir_exists([src stringByAppendingPathComponent:@"portal2/bin/linux32"])) {
                    copy_tree_with_progress([src stringByAppendingPathComponent:@"portal2/bin/linux32"],
                                            [linuxDst stringByAppendingPathComponent:@"portal2/bin/linux32"],
                                            &self->_importCancelled, nil);
                }
                importedLinux = has_portal2_linux_files(linuxDst);
            }
        }

        if (scoped) [picked stopAccessingSecurityScopedResource];

        if (atomic_load(&self->_importCancelled)) {
            errMsg = @"Import cancelled.";
        } else if (!importedGame && !importedLinux && !importedPrep) {
            errMsg = @"That folder didn't contain Portal 2 game files (portal2/pak01_dir.vpk) or the Steam Linux build (portal2_linux + bin/linux32/libtier0.so).";
        } else if (has_portal2_linux_files(linuxDst) && !p2_elfprep_is_ready(gid, prepDst.fileSystemRepresentation)) {
            report(@"Preparing Runtime Modules...", @"Relocating Linux binaries on device", 0.94f);
            char perr[512] = "";
            if (p2_elfprep_prepare(gid, linuxDst.fileSystemRepresentation, prepDst.fileSystemRepresentation,
                                   NULL, NULL, perr, sizeof(perr)) != 0) {
                errMsg = [NSString stringWithFormat:@"Linux build imported, but module prep failed: %s", perr[0] ? perr : "unknown error"];
            } else {
                importedPrep = YES;
            }
        }

        exclude_dir_from_backup(gameDst);
        exclude_dir_from_backup(linuxDst);
        exclude_dir_from_backup(prepDst);

        dispatch_async(dispatch_get_main_queue(), ^{
            [self setBusyState:NO];
            [self refreshStatusAndAutoPrep:NO];
            if (errMsg) {
                [self showMessage:errMsg isError:YES];
            } else if (has_portal2_game_files(gameDst) && has_portal2_linux_files(linuxDst) &&
                       p2_elfprep_is_ready(gid, prepDst.fileSystemRepresentation)) {
                [self showMessage:@"All Portal 2 files imported and prepared! Tap Launch Portal 2 to play." isError:NO];
            } else if (importedGame && !has_portal2_linux_files(linuxDst)) {
                [self showMessage:@"Portal 2 game files imported! Now import your Steam Linux build folder (depot 661) or sign in with Steam." isError:NO];
            } else if (importedLinux && !has_portal2_game_files(gameDst)) {
                [self showMessage:@"Steam Linux build imported & prepared! Now import your Portal 2 game folder." isError:NO];
            }
        });
    });
}

- (void)cancelOperationTapped {
    atomic_store(&_importCancelled, 1);
    [self.steamClient cancel];
}

- (void)refreshTapped {
    [self showMessage:nil isError:NO];
    [self refreshStatusAndAutoPrep:YES];
}

- (void)launchTapped {
    if (self.onReadyToLaunch) self.onReadyToLaunch();
    if (!self.blockingLaunchMode) [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)closeTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}

@end

// ---- C Bridge entrypoints ----

extern UIWindow *p2_scene_bootstrap_window(void); // scene_ios.m

void rt_ios_present_game_setup_blocking(const char *app_name,
                                        const char *game_id,
                                        const char *documents_dir) {
    if (![NSThread isMainThread]) return;
    UIWindow *win = p2_scene_bootstrap_window();
    if (!win || !win.rootViewController) return;

    P2GameSetupViewController *vc = [P2GameSetupViewController new];
    vc.appName = (app_name && *app_name) ? [NSString stringWithUTF8String:app_name] : @"Portal 2";
    vc.gameID = (game_id && *game_id) ? [NSString stringWithUTF8String:game_id] : @"portal2";
    vc.documentsDir = (documents_dir && *documents_dir) ? [NSString stringWithUTF8String:documents_dir] : NSHomeDirectory();
    vc.blockingLaunchMode = YES;

    __block BOOL done = NO;
    vc.onReadyToLaunch = ^{ done = YES; };

    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationFullScreen;
    nav.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;

    [win.rootViewController presentViewController:nav animated:NO completion:nil];
    while (!done) {
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.05, true);
    }
    [win.rootViewController dismissViewControllerAnimated:YES completion:nil];
    for (int i = 0; i < 8; ++i) {
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.04, true);
    }
}

void rt_ios_present_game_setup_from_settings(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *root = p2_scene_overlay_vc();
        if (!root) return;
        UIViewController *top = root;
        while (top.presentedViewController) top = top.presentedViewController;

        const rt_ios_game *game = rt_ios_current_game();
        const char *home = getenv("HOME");
        NSString *docs = home ? [[NSString stringWithUTF8String:home] stringByAppendingPathComponent:@"Documents"]
                              : [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];

        P2GameSetupViewController *vc = [P2GameSetupViewController new];
        vc.appName = !strcmp(game->name, "hl2") ? @"Half-Life 2"
                   : !strcmp(game->name, "portal1") ? @"Portal" : @"Portal 2";
        vc.gameID = [NSString stringWithUTF8String:game->name];
        vc.documentsDir = docs;
        vc.blockingLaunchMode = NO;

        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
        nav.modalPresentationStyle = UIModalPresentationPageSheet;
        nav.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
        [top presentViewController:nav animated:YES completion:nil];
    });
}
#endif
