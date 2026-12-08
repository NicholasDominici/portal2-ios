// Native iOS Liquid Glass Portal 2 Setup UI:
// - Passwordless Steam Mobile App / QR sign-in + username/password fallback
// - Automatic download of BOTH Portal 2 game files and Steam Linux build (depot 661)
// - On-device ELF module preparation (p2_elfprep) and Files app folder importer
#include <TargetConditionals.h>
#if TARGET_OS_IPHONE
#import <CoreImage/CoreImage.h>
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
extern UIWindow *p2_scene_bootstrap_window(void);  // scene_ios.m
extern void p2_scene_set_setup_orientation_override(BOOL allow_all); // scene_ios.m

@interface P2SetupNavController : UINavigationController
@end

@implementation P2SetupNavController
- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad
        ? UIInterfaceOrientationMaskAll
        : UIInterfaceOrientationMaskAllButUpsideDown;
}
- (BOOL)shouldAutorotate { return YES; }
- (BOOL)prefersStatusBarHidden { return YES; }
@end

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
        if (![fm copyItemAtPath:sp toPath:dp error:&copyErr]) return NO;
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

static UIImage *make_qr_image(NSString *text, CGFloat sizePx) {
    if (!text.length) return nil;
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    CIFilter *filter = [CIFilter filterWithName:@"CIQRCodeGenerator"];
    [filter setValue:data forKey:@"inputMessage"];
    [filter setValue:@"M" forKey:@"inputCorrectionLevel"];
    CIImage *ci = filter.outputImage;
    if (!ci) return nil;
    CGFloat scale = sizePx / MAX(1.0, ci.extent.size.width);
    CIImage *scaled = [ci imageByApplyingTransform:CGAffineTransformMakeScale(scale, scale)];
    CIContext *ctx = [CIContext contextWithOptions:nil];
    CGImageRef cg = [ctx createCGImage:scaled fromRect:scaled.extent];
    if (!cg) return nil;
    UIImage *img = [UIImage imageWithCGImage:cg];
    CGImageRelease(cg);
    return img;
}

// ---- Native Liquid Glass Helpers ----

static UIVisualEffectView *make_glass_card(CGFloat cornerRadius) {
    UIVisualEffect *effect = nil;
#if __has_include(<UIKit/UIGlassEffect.h>)
    if (@available(iOS 26.0, *)) {
        UIGlassEffect *g = [UIGlassEffect effectWithStyle:UIGlassEffectStyleRegular];
        g.tintColor = [UIColor colorWithWhite:1.0 alpha:0.04];
        effect = g;
    }
#endif
    if (!effect) {
        effect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterialDark];
    }
    UIVisualEffectView *vev = [[UIVisualEffectView alloc] initWithEffect:effect];
    vev.translatesAutoresizingMaskIntoConstraints = NO;
    vev.layer.cornerRadius = cornerRadius;
    vev.layer.cornerCurve = kCACornerCurveContinuous;
    vev.clipsToBounds = YES;
    return vev;
}

static UIButton *make_glass_button(NSString *title,
                                   NSString *_Nullable symbol,
                                   BOOL prominent,
                                   UIColor *_Nullable tint,
                                   id target,
                                   SEL action) {
    UIButtonConfiguration *cfg = nil;
#if __has_include(<UIKit/UIGlassEffect.h>)
    if (@available(iOS 26.0, *)) {
        cfg = prominent ? [UIButtonConfiguration prominentGlassButtonConfiguration]
                        : [UIButtonConfiguration glassButtonConfiguration];
    }
#endif
    if (!cfg) {
        cfg = prominent ? [UIButtonConfiguration filledButtonConfiguration]
                        : [UIButtonConfiguration tintedButtonConfiguration];
        cfg.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    }
    cfg.title = title;
    if (tint) cfg.baseBackgroundColor = tint;
    cfg.baseForegroundColor = UIColor.whiteColor;
    cfg.contentInsets = NSDirectionalEdgeInsetsMake(12, 18, 12, 18);
    cfg.titleLineBreakMode = NSLineBreakByTruncatingTail;
    cfg.titleTextAttributesTransformer = ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *inAttr) {
        NSMutableDictionary *d = [inAttr mutableCopy];
        d[NSFontAttributeName] = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
        return d;
    };
    if (symbol.length) {
        UIImageSymbolConfiguration *sc = [UIImageSymbolConfiguration configurationWithPointSize:14 weight:UIImageSymbolWeightSemibold];
        cfg.image = [UIImage systemImageNamed:symbol withConfiguration:sc];
        cfg.imagePadding = 8;
    }
    UIButton *b = [UIButton buttonWithConfiguration:cfg primaryAction:nil];
    b.translatesAutoresizingMaskIntoConstraints = NO;
    [b addTarget:target action:action forControlEvents:UIControlEventTouchUpInside];
    [b.heightAnchor constraintGreaterThanOrEqualToConstant:46].active = YES;
    return b;
}

// Soft atmospheric dark canvas so iOS 26/27 Liquid Glass has subtle depth to refract
@interface P2GlassCanvasView : UIView
@property (nonatomic, strong) CAGradientLayer *baseGrad;
@property (nonatomic, strong) CAGradientLayer *blueMist;
@property (nonatomic, strong) CAGradientLayer *orangeMist;
@end

@implementation P2GlassCanvasView
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _baseGrad = [CAGradientLayer layer];
        _baseGrad.colors = @[
            (__bridge id)[UIColor colorWithRed:0.06 green:0.08 blue:0.12 alpha:1.0].CGColor,
            (__bridge id)[UIColor colorWithRed:0.04 green:0.05 blue:0.08 alpha:1.0].CGColor,
        ];
        _baseGrad.startPoint = CGPointMake(0.2, 0.0);
        _baseGrad.endPoint = CGPointMake(0.8, 1.0);
        [self.layer addSublayer:_baseGrad];

        _blueMist = [CAGradientLayer layer];
        _blueMist.type = kCAGradientLayerRadial;
        _blueMist.colors = @[
            (__bridge id)[UIColor colorWithRed:0.08 green:0.46 blue:0.88 alpha:0.22].CGColor,
            (__bridge id)[UIColor colorWithRed:0.08 green:0.46 blue:0.88 alpha:0.0].CGColor,
        ];
        _blueMist.startPoint = CGPointMake(0.18, 0.20);
        _blueMist.endPoint = CGPointMake(0.75, 0.85);
        [self.layer addSublayer:_blueMist];

        _orangeMist = [CAGradientLayer layer];
        _orangeMist.type = kCAGradientLayerRadial;
        _orangeMist.colors = @[
            (__bridge id)[UIColor colorWithRed:0.85 green:0.42 blue:0.12 alpha:0.12].CGColor,
            (__bridge id)[UIColor colorWithRed:0.85 green:0.42 blue:0.12 alpha:0.0].CGColor,
        ];
        _orangeMist.startPoint = CGPointMake(0.85, 0.82);
        _orangeMist.endPoint = CGPointMake(0.25, 0.25);
        [self.layer addSublayer:_orangeMist];
    }
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    self.baseGrad.frame = self.bounds;
    self.blueMist.frame = self.bounds;
    self.orangeMist.frame = self.bounds;
}
@end

@interface P2StatusLine : UIView
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *titleLbl;
@property (nonatomic, strong) UILabel *stateLbl;
- (void)setReady:(BOOL)ready stateText:(NSString *)text;
@end

@implementation P2StatusLine
- (instancetype)initWithTitle:(NSString *)title {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        self.translatesAutoresizingMaskIntoConstraints = NO;
        _iconView = [UIImageView new];
        _iconView.translatesAutoresizingMaskIntoConstraints = NO;
        _iconView.contentMode = UIViewContentModeScaleAspectFit;

        _titleLbl = [UILabel new];
        _titleLbl.text = title;
        _titleLbl.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
        _titleLbl.textColor = [UIColor colorWithWhite:0.90 alpha:1.0];

        _stateLbl = [UILabel new];
        _stateLbl.font = [UIFont systemFontOfSize:13 weight:UIFontWeightRegular];
        _stateLbl.textAlignment = NSTextAlignmentRight;
        [_stateLbl setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[_iconView, _titleLbl, _stateLbl]];
        row.translatesAutoresizingMaskIntoConstraints = NO;
        row.axis = UILayoutConstraintAxisHorizontal;
        row.alignment = UIStackViewAlignmentCenter;
        row.spacing = 8;
        [self addSubview:row];
        [NSLayoutConstraint activateConstraints:@[
            [_iconView.widthAnchor constraintEqualToConstant:16],
            [_iconView.heightAnchor constraintEqualToConstant:16],
            [row.topAnchor constraintEqualToAnchor:self.topAnchor constant:2],
            [row.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-2],
            [row.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [row.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        ]];
        [self setReady:NO stateText:@"Not installed"];
    }
    return self;
}
- (void)setReady:(BOOL)ready stateText:(NSString *)text {
    self.stateLbl.text = text;
    if (ready) {
        self.iconView.image = [UIImage systemImageNamed:@"checkmark.circle.fill"];
        self.iconView.tintColor = UIColor.systemGreenColor;
        self.stateLbl.textColor = UIColor.systemGreenColor;
    } else {
        self.iconView.image = [UIImage systemImageNamed:@"circle"];
        self.iconView.tintColor = [UIColor colorWithWhite:1.0 alpha:0.35];
        self.stateLbl.textColor = [UIColor colorWithWhite:1.0 alpha:0.50];
    }
}
@end

// ---- Main Liquid Glass Setup View Controller ----

@interface P2GameSetupViewController : UIViewController <UIDocumentPickerDelegate, UITextFieldDelegate> {
    _Atomic int _importCancelled;
}
@property (nonatomic, copy) NSString *appName;
@property (nonatomic, copy) NSString *gameID;
@property (nonatomic, copy) NSString *documentsDir;
@property (nonatomic, assign) BOOL blockingLaunchMode;
@property (nonatomic, copy, nullable) void (^onReadyToLaunch)(void);

@property (nonatomic, strong) P2SteamClient *steamClient;
@property (nonatomic, copy, nullable) NSString *qrChallengeURL;
@property (nonatomic, assign) BOOL busy;
@property (nonatomic, assign) BOOL usePasswordAuth;
@property (nonatomic, assign) BOOL qrActive;

@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIStackView *outerStack;
@property (nonatomic, strong) UIStackView *leftCol;
@property (nonatomic, strong) UIStackView *rightCol;
@property (nonatomic, strong) NSLayoutConstraint *outerTopC;
@property (nonatomic, strong) NSLayoutConstraint *outerBottomC;
@property (nonatomic, strong) NSLayoutConstraint *outerLeadingC;
@property (nonatomic, strong) NSLayoutConstraint *outerTrailingC;
@property (nonatomic, strong) NSLayoutConstraint *outerPrefWidthC;

// Left summary & Play CTA
@property (nonatomic, strong) P2StatusLine *gameRow;
@property (nonatomic, strong) P2StatusLine *linuxRow;
@property (nonatomic, strong) UIButton *launchBtn;

// Segmented switcher (Steam | Files)
@property (nonatomic, strong) UISegmentedControl *sourceSeg;
@property (nonatomic, strong) UIView *steamPane;
@property (nonatomic, strong) UIView *importPane;

// QR / Steam App sign-in pane
@property (nonatomic, strong) UIView *qrSection;
@property (nonatomic, strong) UIView *qrFrameView;
@property (nonatomic, strong) UIImageView *qrImageView;
@property (nonatomic, strong) UIActivityIndicatorView *qrSpinner;
@property (nonatomic, strong) UIButton *openSteamAppBtn;
@property (nonatomic, strong) UIButton *switchToPasswordBtn;

// Password sign-in pane
@property (nonatomic, strong) UIView *passwordSection;
@property (nonatomic, strong) UITextField *userField;
@property (nonatomic, strong) UITextField *passField;
@property (nonatomic, strong) UIButton *pwEyeBtn;
@property (nonatomic, strong) UIButton *steamBtn;
@property (nonatomic, strong) UIButton *switchToQRBtn;

// Steam Guard inline box
@property (nonatomic, strong) UIView *guardBox;
@property (nonatomic, strong) UIActivityIndicatorView *guardSpinner;
@property (nonatomic, strong) UILabel *guardHintLbl;
@property (nonatomic, strong) UITextField *guardCodeField;
@property (nonatomic, strong) UIButton *guardVerifyBtn;

// Download / import progress glass card
@property (nonatomic, strong) UIVisualEffectView *progressCard;
@property (nonatomic, strong) UILabel *progressStageLbl;
@property (nonatomic, strong) UILabel *progressPctLbl;
@property (nonatomic, strong) UILabel *progressDetailLbl;
@property (nonatomic, strong) UIProgressView *progressBar;
@property (nonatomic, strong) UIButton *cancelBtn;

// Status / error message
@property (nonatomic, strong) UILabel *messageLbl;

// Files Importer controls
@property (nonatomic, strong) UIButton *importBtn;
@property (nonatomic, strong) UIButton *cmdCopyBtn;
@property (nonatomic, strong) UIButton *refreshBtn;
@end

@implementation P2GameSetupViewController

- (UITextField *)makeGlassFieldWithPlaceholder:(NSString *)ph secure:(BOOL)secure {
    UITextField *tf = [UITextField new];
    tf.translatesAutoresizingMaskIntoConstraints = NO;
    tf.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
    tf.textColor = UIColor.whiteColor;
    tf.tintColor = UIColor.systemBlueColor;
    tf.font = [UIFont systemFontOfSize:15 weight:UIFontWeightRegular];
    tf.attributedPlaceholder = [[NSAttributedString alloc]
        initWithString:ph
            attributes:@{NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.38]}];
    tf.autocorrectionType = UITextAutocorrectionTypeNo;
    tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
    tf.spellCheckingType = UITextSpellCheckingTypeNo;
    tf.secureTextEntry = secure;
    tf.layer.cornerRadius = 12;
    tf.layer.cornerCurve = kCACornerCurveContinuous;
    tf.layer.borderWidth = 1.0;
    tf.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.10].CGColor;
    tf.leftView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 14, 1)];
    tf.leftViewMode = UITextFieldViewModeAlways;
    tf.delegate = self;
    [tf.heightAnchor constraintEqualToConstant:44].active = YES;
    return tf;
}

- (void)loadView {
    self.view = [[P2GlassCanvasView alloc] initWithFrame:UIScreen.mainScreen.bounds];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.steamClient = [P2SteamClient new];

    UINavigationBarAppearance *navApp = [UINavigationBarAppearance new];
    [navApp configureWithTransparentBackground];
    self.navigationController.navigationBar.standardAppearance = navApp;
    self.navigationController.navigationBar.scrollEdgeAppearance = navApp;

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
    self.scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    [self.view addSubview:self.scrollView];

    UIView *contentWrap = [UIView new];
    contentWrap.translatesAutoresizingMaskIntoConstraints = NO;
    [self.scrollView addSubview:contentWrap];

    self.outerStack = [UIStackView new];
    self.outerStack.translatesAutoresizingMaskIntoConstraints = NO;
    self.outerStack.axis = UILayoutConstraintAxisVertical;
    self.outerStack.spacing = 28;
    [contentWrap addSubview:self.outerStack];

    self.leftCol = [UIStackView new];
    self.leftCol.axis = UILayoutConstraintAxisVertical;
    self.leftCol.spacing = 16;

    self.rightCol = [UIStackView new];
    self.rightCol.axis = UILayoutConstraintAxisVertical;
    self.rightCol.spacing = 12;

    [self.outerStack addArrangedSubview:self.leftCol];
    [self.outerStack addArrangedSubview:self.rightCol];

    self.outerTopC = [self.outerStack.topAnchor constraintGreaterThanOrEqualToAnchor:contentWrap.topAnchor constant:24];
    self.outerBottomC = [self.outerStack.bottomAnchor constraintLessThanOrEqualToAnchor:contentWrap.bottomAnchor constant:-24];
    self.outerLeadingC = [self.outerStack.leadingAnchor constraintGreaterThanOrEqualToAnchor:contentWrap.leadingAnchor constant:36];
    self.outerTrailingC = [self.outerStack.trailingAnchor constraintLessThanOrEqualToAnchor:contentWrap.trailingAnchor constant:-36];
    self.outerPrefWidthC = [self.outerStack.widthAnchor constraintEqualToAnchor:contentWrap.widthAnchor constant:-72];
    self.outerPrefWidthC.priority = UILayoutPriorityDefaultHigh;

    NSLayoutConstraint *wrapIdealH = [contentWrap.heightAnchor constraintEqualToAnchor:self.scrollView.frameLayoutGuide.heightAnchor];
    wrapIdealH.priority = UILayoutPriorityDefaultLow;
    NSLayoutConstraint *outerCenterY = [self.outerStack.centerYAnchor constraintEqualToAnchor:contentWrap.centerYAnchor];
    outerCenterY.priority = UILayoutPriorityDefaultHigh;

    [NSLayoutConstraint activateConstraints:@[
        [self.scrollView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [self.scrollView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.scrollView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.scrollView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],

        [contentWrap.topAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.topAnchor],
        [contentWrap.leadingAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.leadingAnchor],
        [contentWrap.trailingAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.trailingAnchor],
        [contentWrap.bottomAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.bottomAnchor],
        [contentWrap.widthAnchor constraintEqualToAnchor:self.scrollView.frameLayoutGuide.widthAnchor],
        [contentWrap.heightAnchor constraintGreaterThanOrEqualToAnchor:self.scrollView.frameLayoutGuide.heightAnchor],
        wrapIdealH,

        [self.outerStack.centerXAnchor constraintEqualToAnchor:contentWrap.centerXAnchor],
        outerCenterY,
        self.outerTopC,
        self.outerBottomC,
        [self.outerStack.widthAnchor constraintLessThanOrEqualToConstant:760],
        self.outerLeadingC,
        self.outerTrailingC,
        self.outerPrefWidthC,
    ]];

    [self buildLeftColumn];
    [self buildRightColumn];
    [self updateResponsiveLayout:self.view.bounds.size];
    [self refreshStatusAndAutoPrep:YES];
    [self startQRAuthSession];
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad
        ? UIInterfaceOrientationMaskAll
        : UIInterfaceOrientationMaskAllButUpsideDown;
}

- (BOOL)shouldAutorotate {
    return YES;
}

- (BOOL)prefersStatusBarHidden {
    return YES;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    p2_scene_set_setup_orientation_override(YES);
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    if (self.isBeingDismissed || self.navigationController.isBeingDismissed) {
        [self.steamClient cancel];
    }
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    if (self.isBeingDismissed || self.navigationController.isBeingDismissed) {
        p2_scene_set_setup_orientation_override(NO);
    }
}

- (void)viewSafeAreaInsetsDidChange {
    [super viewSafeAreaInsetsDidChange];
    [self updateResponsiveLayout:self.view.bounds.size];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self updateResponsiveLayout:self.view.bounds.size];
}

- (void)updateResponsiveLayout:(CGSize)size {
    BOOL wide = size.width >= 640.0;
    UILayoutConstraintAxis axis = wide ? UILayoutConstraintAxisHorizontal : UILayoutConstraintAxisVertical;
    if (self.outerStack.axis != axis) {
        self.outerStack.axis = axis;
        self.outerStack.alignment = wide ? UIStackViewAlignmentCenter : UIStackViewAlignmentFill;
        self.outerStack.distribution = wide ? UIStackViewDistributionFillEqually : UIStackViewDistributionFill;
        self.outerStack.spacing = wide ? 32.0 : 20.0;
        self.leftCol.spacing = wide ? 16.0 : 12.0;
    }

    // Keep horizontal margins symmetric so asymmetric hardware safe areas
    // (such as a corner camera cutout or landscape Dynamic Island) never shove
    // the layout toward one side of the display.
    UIEdgeInsets safe = self.view.safeAreaInsets;
    CGFloat maxSideSafe = MAX(safe.left, safe.right);
    CGFloat hMargin;
    if (!wide) {
        hMargin = MAX(22.0, MIN(maxSideSafe, 32.0));
    } else if (size.height >= 435.0) {
        // Tall landscape displays (e.g. unfolded Duo, iPad): any camera dot sits
        // in the top corner above the vertically-centered columns, so use clean
        // balanced margins rather than the full hardware corner inset.
        hMargin = 36.0;
    } else {
        // Standard landscape iPhones where the Dynamic Island sits mid-edge.
        hMargin = MAX(32.0, MIN(maxSideSafe, 56.0));
    }

    CGFloat topMargin = MAX(20.0, wide ? safe.top : (safe.top + 8.0));
    CGFloat bottomMargin = MAX(20.0, safe.bottom + 4.0);

    self.outerLeadingC.constant = hMargin;
    self.outerTrailingC.constant = -hMargin;
    self.outerPrefWidthC.constant = -(hMargin * 2.0);
    self.outerTopC.constant = topMargin;
    self.outerBottomC.constant = -bottomMargin;
}

// ---- Left Column: Clean Title, Honest Subtitle, Status, Liquid Glass Play ----

- (void)buildLeftColumn {
    UILabel *titleLbl = [UILabel new];
    titleLbl.text = self.appName.length ? self.appName : @"Portal 2";
    titleLbl.font = [UIFont systemFontOfSize:32 weight:UIFontWeightBold];
    titleLbl.textColor = UIColor.whiteColor;
    [self.leftCol addArrangedSubview:titleLbl];

    UILabel *lead = [UILabel new];
    lead.text = @"Sign in to your Steam account to download Portal 2 and its Linux build automatically, or import files from your device.";
    lead.font = [UIFont systemFontOfSize:14 weight:UIFontWeightRegular];
    lead.textColor = [UIColor colorWithWhite:1.0 alpha:0.68];
    lead.numberOfLines = 0;
    [self.leftCol addArrangedSubview:lead];

    UIView *div = [UIView new];
    div.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
    [div.heightAnchor constraintEqualToConstant:1].active = YES;
    [self.leftCol addArrangedSubview:div];

    self.gameRow = [[P2StatusLine alloc] initWithTitle:@"Portal 2"];
    self.linuxRow = [[P2StatusLine alloc] initWithTitle:@"Linux runtime"];
    UIStackView *checks = [[UIStackView alloc] initWithArrangedSubviews:@[self.gameRow, self.linuxRow]];
    checks.axis = UILayoutConstraintAxisVertical;
    checks.spacing = 6;
    [self.leftCol addArrangedSubview:checks];

    self.launchBtn = make_glass_button(@"Play", @"play.fill", YES, UIColor.systemGreenColor, self, @selector(launchTapped));
    [self.leftCol addArrangedSubview:self.launchBtn];
}

// ---- Right Column: Native Liquid Glass Card (Steam QR / Password | Files) ----

- (void)buildRightColumn {
    UIVisualEffectView *glassCard = make_glass_card(26);
    UIStackView *ps = [UIStackView new];
    ps.translatesAutoresizingMaskIntoConstraints = NO;
    ps.axis = UILayoutConstraintAxisVertical;
    ps.spacing = 16;
    [glassCard.contentView addSubview:ps];
    [NSLayoutConstraint activateConstraints:@[
        [ps.topAnchor constraintEqualToAnchor:glassCard.contentView.topAnchor constant:20],
        [ps.leadingAnchor constraintEqualToAnchor:glassCard.contentView.leadingAnchor constant:20],
        [ps.trailingAnchor constraintEqualToAnchor:glassCard.contentView.trailingAnchor constant:-20],
        [ps.bottomAnchor constraintEqualToAnchor:glassCard.contentView.bottomAnchor constant:-20],
    ]];

    self.sourceSeg = [[UISegmentedControl alloc] initWithItems:@[@"Steam", @"Files"]];
    self.sourceSeg.selectedSegmentIndex = 0;
    [self.sourceSeg addTarget:self action:@selector(sourceSegmentChanged:) forControlEvents:UIControlEventValueChanged];
    [ps addArrangedSubview:self.sourceSeg];

    // --- Steam Pane (QR / Steam App primary, Password fallback) ---
    self.steamPane = [UIView new];
    UIStackView *sp = [UIStackView new];
    sp.translatesAutoresizingMaskIntoConstraints = NO;
    sp.axis = UILayoutConstraintAxisVertical;
    sp.spacing = 12;
    [self.steamPane addSubview:sp];
    [NSLayoutConstraint activateConstraints:@[
        [sp.topAnchor constraintEqualToAnchor:self.steamPane.topAnchor],
        [sp.leadingAnchor constraintEqualToAnchor:self.steamPane.leadingAnchor],
        [sp.trailingAnchor constraintEqualToAnchor:self.steamPane.trailingAnchor],
        [sp.bottomAnchor constraintEqualToAnchor:self.steamPane.bottomAnchor],
    ]];

    // 1. Passwordless QR / Approve in Steam App section
    self.qrSection = [UIView new];
    UIStackView *qs = [UIStackView new];
    qs.translatesAutoresizingMaskIntoConstraints = NO;
    qs.axis = UILayoutConstraintAxisVertical;
    qs.alignment = UIStackViewAlignmentCenter;
    qs.spacing = 12;
    [self.qrSection addSubview:qs];
    [NSLayoutConstraint activateConstraints:@[
        [qs.topAnchor constraintEqualToAnchor:self.qrSection.topAnchor],
        [qs.leadingAnchor constraintEqualToAnchor:self.qrSection.leadingAnchor],
        [qs.trailingAnchor constraintEqualToAnchor:self.qrSection.trailingAnchor],
        [qs.bottomAnchor constraintEqualToAnchor:self.qrSection.bottomAnchor],
    ]];

    self.qrFrameView = [UIView new];
    self.qrFrameView.translatesAutoresizingMaskIntoConstraints = NO;
    self.qrFrameView.backgroundColor = UIColor.whiteColor;
    self.qrFrameView.layer.cornerRadius = 16;
    self.qrFrameView.layer.cornerCurve = kCACornerCurveContinuous;
    [self.qrFrameView.widthAnchor constraintEqualToConstant:156].active = YES;
    [self.qrFrameView.heightAnchor constraintEqualToConstant:156].active = YES;

    self.qrImageView = [UIImageView new];
    self.qrImageView.translatesAutoresizingMaskIntoConstraints = NO;
    self.qrImageView.contentMode = UIViewContentModeScaleAspectFit;
    self.qrImageView.layer.magnificationFilter = kCAFilterNearest;
    [self.qrFrameView addSubview:self.qrImageView];

    self.qrSpinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    self.qrSpinner.translatesAutoresizingMaskIntoConstraints = NO;
    self.qrSpinner.color = UIColor.darkGrayColor;
    [self.qrFrameView addSubview:self.qrSpinner];

    [NSLayoutConstraint activateConstraints:@[
        [self.qrImageView.topAnchor constraintEqualToAnchor:self.qrFrameView.topAnchor constant:12],
        [self.qrImageView.bottomAnchor constraintEqualToAnchor:self.qrFrameView.bottomAnchor constant:-12],
        [self.qrImageView.leadingAnchor constraintEqualToAnchor:self.qrFrameView.leadingAnchor constant:12],
        [self.qrImageView.trailingAnchor constraintEqualToAnchor:self.qrFrameView.trailingAnchor constant:-12],
        [self.qrSpinner.centerXAnchor constraintEqualToAnchor:self.qrFrameView.centerXAnchor],
        [self.qrSpinner.centerYAnchor constraintEqualToAnchor:self.qrFrameView.centerYAnchor],
    ]];
    [qs addArrangedSubview:self.qrFrameView];

    UILabel *qrCaption = [UILabel new];
    qrCaption.text = @"Scan with the Steam app, or approve directly on this device.";
    qrCaption.font = [UIFont systemFontOfSize:12 weight:UIFontWeightRegular];
    qrCaption.textColor = [UIColor colorWithWhite:1.0 alpha:0.65];
    qrCaption.textAlignment = NSTextAlignmentCenter;
    qrCaption.numberOfLines = 0;
    [qs addArrangedSubview:qrCaption];

    self.openSteamAppBtn = make_glass_button(@"Open Steam App", @"arrow.up.forward.app", YES, UIColor.systemBlueColor, self, @selector(openSteamAppTapped));
    [qs addArrangedSubview:self.openSteamAppBtn];
    [self.openSteamAppBtn.widthAnchor constraintEqualToAnchor:qs.widthAnchor].active = YES;

    self.switchToPasswordBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.switchToPasswordBtn setTitle:@"Use username & password" forState:UIControlStateNormal];
    self.switchToPasswordBtn.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    self.switchToPasswordBtn.tintColor = [UIColor colorWithWhite:1.0 alpha:0.68];
    [self.switchToPasswordBtn addTarget:self action:@selector(showPasswordAuthTapped) forControlEvents:UIControlEventTouchUpInside];
    [qs addArrangedSubview:self.switchToPasswordBtn];
    [sp addArrangedSubview:self.qrSection];

    // 2. Username & Password section
    self.passwordSection = [UIView new];
    self.passwordSection.hidden = YES;
    UIStackView *pw = [UIStackView new];
    pw.translatesAutoresizingMaskIntoConstraints = NO;
    pw.axis = UILayoutConstraintAxisVertical;
    pw.spacing = 12;
    [self.passwordSection addSubview:pw];
    [NSLayoutConstraint activateConstraints:@[
        [pw.topAnchor constraintEqualToAnchor:self.passwordSection.topAnchor],
        [pw.leadingAnchor constraintEqualToAnchor:self.passwordSection.leadingAnchor],
        [pw.trailingAnchor constraintEqualToAnchor:self.passwordSection.trailingAnchor],
        [pw.bottomAnchor constraintEqualToAnchor:self.passwordSection.bottomAnchor],
    ]];

    self.userField = [self makeGlassFieldWithPlaceholder:@"Steam username" secure:NO];
    self.userField.returnKeyType = UIReturnKeyNext;
    self.passField = [self makeGlassFieldWithPlaceholder:@"Password" secure:YES];
    self.passField.returnKeyType = UIReturnKeyGo;

    self.pwEyeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.pwEyeBtn.frame = CGRectMake(0, 0, 38, 44);
    self.pwEyeBtn.tintColor = [UIColor colorWithWhite:1.0 alpha:0.55];
    UIImageSymbolConfiguration *eyeCfg = [UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightMedium];
    [self.pwEyeBtn setImage:[UIImage systemImageNamed:@"eye" withConfiguration:eyeCfg] forState:UIControlStateNormal];
    [self.pwEyeBtn addTarget:self action:@selector(togglePasswordVisibility) forControlEvents:UIControlEventTouchUpInside];
    self.passField.rightView = self.pwEyeBtn;
    self.passField.rightViewMode = UITextFieldViewModeAlways;

    self.steamBtn = make_glass_button(@"Sign in", nil, YES, UIColor.systemBlueColor, self, @selector(steamSignInTapped));

    // Inline Steam Guard box
    self.guardBox = [UIView new];
    self.guardBox.hidden = YES;
    self.guardBox.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.06];
    self.guardBox.layer.cornerRadius = 14;
    self.guardBox.layer.cornerCurve = kCACornerCurveContinuous;
    UIStackView *gs = [UIStackView new];
    gs.translatesAutoresizingMaskIntoConstraints = NO;
    gs.axis = UILayoutConstraintAxisVertical;
    gs.spacing = 10;
    [self.guardBox addSubview:gs];
    [NSLayoutConstraint activateConstraints:@[
        [gs.topAnchor constraintEqualToAnchor:self.guardBox.topAnchor constant:12],
        [gs.leadingAnchor constraintEqualToAnchor:self.guardBox.leadingAnchor constant:12],
        [gs.trailingAnchor constraintEqualToAnchor:self.guardBox.trailingAnchor constant:-12],
        [gs.bottomAnchor constraintEqualToAnchor:self.guardBox.bottomAnchor constant:-12],
    ]];
    self.guardSpinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    self.guardHintLbl = [UILabel new];
    self.guardHintLbl.font = [UIFont systemFontOfSize:13];
    self.guardHintLbl.textColor = [UIColor colorWithWhite:0.90 alpha:1.0];
    self.guardHintLbl.numberOfLines = 0;
    UIStackView *gRow = [[UIStackView alloc] initWithArrangedSubviews:@[self.guardSpinner, self.guardHintLbl]];
    gRow.axis = UILayoutConstraintAxisHorizontal;
    gRow.alignment = UIStackViewAlignmentCenter;
    gRow.spacing = 8;
    [gs addArrangedSubview:gRow];

    self.guardCodeField = [self makeGlassFieldWithPlaceholder:@"Steam Guard code" secure:NO];
    self.guardCodeField.autocapitalizationType = UITextAutocapitalizationTypeAllCharacters;
    self.guardCodeField.font = [UIFont monospacedSystemFontOfSize:17 weight:UIFontWeightSemibold];
    self.guardCodeField.textAlignment = NSTextAlignmentCenter;
    self.guardCodeField.leftView = nil;
    self.guardCodeField.leftViewMode = UITextFieldViewModeNever;
    [gs addArrangedSubview:self.guardCodeField];

    self.guardVerifyBtn = make_glass_button(@"Confirm Code", nil, YES, UIColor.systemBlueColor, self, @selector(verifyGuardCodeTapped));
    [gs addArrangedSubview:self.guardVerifyBtn];

    self.switchToQRBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.switchToQRBtn setTitle:@"Use QR code instead" forState:UIControlStateNormal];
    self.switchToQRBtn.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    self.switchToQRBtn.tintColor = [UIColor colorWithWhite:1.0 alpha:0.68];
    [self.switchToQRBtn addTarget:self action:@selector(showQRAuthTapped) forControlEvents:UIControlEventTouchUpInside];

    [pw addArrangedSubview:self.userField];
    [pw addArrangedSubview:self.passField];
    [pw addArrangedSubview:self.steamBtn];
    [pw addArrangedSubview:self.guardBox];
    [pw addArrangedSubview:self.switchToQRBtn];
    [sp addArrangedSubview:self.passwordSection];

    [ps addArrangedSubview:self.steamPane];

    // --- Files Pane ---
    self.importPane = [UIView new];
    self.importPane.hidden = YES;
    UIStackView *ip = [UIStackView new];
    ip.translatesAutoresizingMaskIntoConstraints = NO;
    ip.axis = UILayoutConstraintAxisVertical;
    ip.spacing = 12;
    [self.importPane addSubview:ip];
    [NSLayoutConstraint activateConstraints:@[
        [ip.topAnchor constraintEqualToAnchor:self.importPane.topAnchor],
        [ip.leadingAnchor constraintEqualToAnchor:self.importPane.leadingAnchor],
        [ip.trailingAnchor constraintEqualToAnchor:self.importPane.trailingAnchor],
        [ip.bottomAnchor constraintEqualToAnchor:self.importPane.bottomAnchor],
    ]];

    UILabel *impCopy = [UILabel new];
    impCopy.text = @"Select your Portal 2 folder or Steam Linux build (depot 661) from Files. On Windows or Mac, fetch the Linux build in the Steam console:";
    impCopy.font = [UIFont systemFontOfSize:13];
    impCopy.textColor = [UIColor colorWithWhite:1.0 alpha:0.72];
    impCopy.numberOfLines = 0;
    [ip addArrangedSubview:impCopy];

    UIView *cmdRow = [UIView new];
    cmdRow.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.07];
    cmdRow.layer.cornerRadius = 12;
    cmdRow.layer.cornerCurve = kCACornerCurveContinuous;
    UILabel *cmdLbl = [UILabel new];
    cmdLbl.translatesAutoresizingMaskIntoConstraints = NO;
    cmdLbl.text = @"download_depot 620 661";
    cmdLbl.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightMedium];
    cmdLbl.adjustsFontSizeToFitWidth = YES;
    cmdLbl.minimumScaleFactor = 0.8;
    cmdLbl.textColor = [UIColor colorWithWhite:0.92 alpha:1.0];

    self.cmdCopyBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.cmdCopyBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [self.cmdCopyBtn setTitle:@"Copy" forState:UIControlStateNormal];
    self.cmdCopyBtn.titleLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
    self.cmdCopyBtn.tintColor = UIColor.systemBlueColor;
    [self.cmdCopyBtn addTarget:self action:@selector(copyDepotCommandTapped) forControlEvents:UIControlEventTouchUpInside];

    [cmdRow addSubview:cmdLbl];
    [cmdRow addSubview:self.cmdCopyBtn];
    [NSLayoutConstraint activateConstraints:@[
        [cmdLbl.leadingAnchor constraintEqualToAnchor:cmdRow.leadingAnchor constant:12],
        [cmdLbl.topAnchor constraintEqualToAnchor:cmdRow.topAnchor constant:11],
        [cmdLbl.bottomAnchor constraintEqualToAnchor:cmdRow.bottomAnchor constant:-11],
        [self.cmdCopyBtn.trailingAnchor constraintEqualToAnchor:cmdRow.trailingAnchor constant:-12],
        [self.cmdCopyBtn.centerYAnchor constraintEqualToAnchor:cmdRow.centerYAnchor],
        [self.cmdCopyBtn.leadingAnchor constraintGreaterThanOrEqualToAnchor:cmdLbl.trailingAnchor constant:8],
    ]];
    [ip addArrangedSubview:cmdRow];

    self.importBtn = make_glass_button(@"Choose Folder from Files", @"folder", YES, UIColor.systemBlueColor, self, @selector(importFolderTapped));
    [ip addArrangedSubview:self.importBtn];

    self.refreshBtn = make_glass_button(@"Rescan Files", @"arrow.clockwise", NO, nil, self, @selector(refreshTapped));
    [ip addArrangedSubview:self.refreshBtn];

    [ps addArrangedSubview:self.importPane];
    [self.rightCol addArrangedSubview:glassCard];

    // --- Liquid Glass Progress Card ---
    self.progressCard = make_glass_card(20);
    self.progressCard.hidden = YES;
    UIStackView *pr = [UIStackView new];
    pr.translatesAutoresizingMaskIntoConstraints = NO;
    pr.axis = UILayoutConstraintAxisVertical;
    pr.spacing = 8;
    [self.progressCard.contentView addSubview:pr];
    [NSLayoutConstraint activateConstraints:@[
        [pr.topAnchor constraintEqualToAnchor:self.progressCard.contentView.topAnchor constant:14],
        [pr.leadingAnchor constraintEqualToAnchor:self.progressCard.contentView.leadingAnchor constant:16],
        [pr.trailingAnchor constraintEqualToAnchor:self.progressCard.contentView.trailingAnchor constant:-16],
        [pr.bottomAnchor constraintEqualToAnchor:self.progressCard.contentView.bottomAnchor constant:-14],
    ]];

    self.progressStageLbl = [UILabel new];
    self.progressStageLbl.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    self.progressStageLbl.textColor = UIColor.whiteColor;
    self.progressPctLbl = [UILabel new];
    self.progressPctLbl.font = [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightSemibold];
    self.progressPctLbl.textColor = UIColor.systemBlueColor;
    self.progressPctLbl.textAlignment = NSTextAlignmentRight;
    [self.progressPctLbl setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *prTop = [[UIStackView alloc] initWithArrangedSubviews:@[self.progressStageLbl, self.progressPctLbl]];
    prTop.axis = UILayoutConstraintAxisHorizontal;
    [pr addArrangedSubview:prTop];

    self.progressBar = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    self.progressBar.progressTintColor = UIColor.systemBlueColor;
    self.progressBar.trackTintColor = [UIColor colorWithWhite:1.0 alpha:0.12];
    [pr addArrangedSubview:self.progressBar];

    self.progressDetailLbl = [UILabel new];
    self.progressDetailLbl.font = [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightRegular];
    self.progressDetailLbl.textColor = [UIColor colorWithWhite:1.0 alpha:0.65];
    self.progressDetailLbl.numberOfLines = 2;
    [pr addArrangedSubview:self.progressDetailLbl];

    self.cancelBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.cancelBtn setTitle:@"Cancel" forState:UIControlStateNormal];
    self.cancelBtn.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    self.cancelBtn.tintColor = UIColor.systemRedColor;
    self.cancelBtn.contentHorizontalAlignment = UIControlContentHorizontalAlignmentRight;
    [self.cancelBtn addTarget:self action:@selector(cancelOperationTapped) forControlEvents:UIControlEventTouchUpInside];
    [pr addArrangedSubview:self.cancelBtn];

    [self.rightCol addArrangedSubview:self.progressCard];

    self.messageLbl = [UILabel new];
    self.messageLbl.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    self.messageLbl.numberOfLines = 0;
    self.messageLbl.hidden = YES;
    [self.rightCol addArrangedSubview:self.messageLbl];
}

// ---- Segment & Auth Mode Switching ----

- (void)sourceSegmentChanged:(UISegmentedControl *)seg {
    [self.view endEditing:YES];
    BOOL isSteam = (seg.selectedSegmentIndex == 0);
    self.steamPane.hidden = !isSteam;
    self.importPane.hidden = isSteam;
    if (isSteam && !self.usePasswordAuth && !self.qrActive && !self.busy) {
        [self startQRAuthSession];
    }
}

- (void)showPasswordAuthTapped {
    [self.steamClient cancel];
    self.qrActive = NO;
    self.usePasswordAuth = YES;
    self.qrSection.hidden = YES;
    self.passwordSection.hidden = NO;
    [self showMessage:nil isError:NO];
}

- (void)showQRAuthTapped {
    [self.view endEditing:YES];
    [self.steamClient cancel];
    self.usePasswordAuth = NO;
    self.passwordSection.hidden = YES;
    self.qrSection.hidden = NO;
    [self showMessage:nil isError:NO];
    [self startQRAuthSession];
}

- (void)startQRAuthSession {
    if (self.busy || self.usePasswordAuth) return;
    self.qrActive = YES;
    self.qrChallengeURL = nil;
    self.qrImageView.image = nil;
    self.openSteamAppBtn.enabled = NO;
    [self.qrSpinner startAnimating];

    __weak typeof(self) weakSelf = self;
    [self.steamClient beginQRLoginWithCompletion:^(NSString *challengeURL, NSError *err) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || s.usePasswordAuth) return;
        [s.qrSpinner stopAnimating];
        if (err || !challengeURL.length) {
            s.qrActive = NO;
            [s showMessage:err.localizedDescription ?: @"Could not load Steam QR code. You can sign in with password instead." isError:YES];
            return;
        }
        s.qrChallengeURL = challengeURL;
        s.qrImageView.image = make_qr_image(challengeURL, 320);
        s.openSteamAppBtn.enabled = YES;

        // Background poll for QR / Steam App approval
        [s.steamClient pollUntilAuthenticatedWithStatus:nil
                                       challengeRefresh:^(NSString *newURL) {
            __strong typeof(weakSelf) s2 = weakSelf;
            if (!s2 || s2.usePasswordAuth) return;
            s2.qrChallengeURL = newURL;
            s2.qrImageView.image = make_qr_image(newURL, 320);
        } completion:^(NSError *pollErr) {
            __strong typeof(weakSelf) s2 = weakSelf;
            if (!s2 || s2.usePasswordAuth) return;
            s2.qrActive = NO;
            if (pollErr) {
                if (pollErr.code != -999) {
                    [s2 showMessage:pollErr.localizedDescription isError:YES];
                }
                return;
            }
            [s2 startSteamDownload];
        }];
    }];
}

- (void)openSteamAppTapped {
    if (!self.qrChallengeURL.length) return;
    NSURL *url = [NSURL URLWithString:self.qrChallengeURL];
    if (url) {
        [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
    }
}

- (void)copyDepotCommandTapped {
    UIPasteboard.generalPasteboard.string = @"download_depot 620 661";
    [self.cmdCopyBtn setTitle:@"Copied" forState:UIControlStateNormal];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self.cmdCopyBtn setTitle:@"Copy" forState:UIControlStateNormal];
    });
}

- (void)togglePasswordVisibility {
    self.passField.secureTextEntry = !self.passField.secureTextEntry;
    NSString *img = self.passField.secureTextEntry ? @"eye" : @"eye.slash";
    UIImageSymbolConfiguration *eyeCfg = [UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightMedium];
    [self.pwEyeBtn setImage:[UIImage systemImageNamed:img withConfiguration:eyeCfg] forState:UIControlStateNormal];
}

- (void)textFieldDidBeginEditing:(UITextField *)tf {
    tf.layer.borderColor = UIColor.systemBlueColor.CGColor;
}

- (void)textFieldDidEndEditing:(UITextField *)tf {
    tf.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.10].CGColor;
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
    self.messageLbl.textColor = isError ? UIColor.systemRedColor : UIColor.systemGreenColor;
    self.messageLbl.hidden = NO;
}

- (void)setBusyState:(BOOL)busy {
    self.busy = busy;
    self.steamBtn.enabled = !busy;
    self.openSteamAppBtn.enabled = !busy && self.qrChallengeURL.length > 0;
    self.importBtn.enabled = !busy;
    self.refreshBtn.enabled = !busy;
    self.userField.enabled = !busy;
    self.passField.enabled = !busy;
    self.progressCard.hidden = !busy;
    if (!busy) [self.guardSpinner stopAnimating];
}

- (void)refreshStatusAndAutoPrep:(BOOL)autoPrep {
    NSString *gameDir = [self.documentsDir stringByAppendingPathComponent:@"game"];
    NSString *linuxDir = [self.documentsDir stringByAppendingPathComponent:@"linux"];
    NSString *prepDir = [self.documentsDir stringByAppendingPathComponent:@"prep"];
    const char *gid = self.gameID.length ? self.gameID.UTF8String : "portal2";

    BOOL hasGame = has_portal2_game_files(gameDir);
    BOOL hasLinux = has_portal2_linux_files(linuxDir);
    BOOL hasPrep = p2_elfprep_is_ready(gid, prepDir.fileSystemRepresentation) != 0;

    if (autoPrep && hasLinux && !hasPrep && !self.busy) {
        [self setBusyState:YES];
        self.progressStageLbl.text = @"Preparing Linux runtime...";
        self.progressPctLbl.text = @"50%";
        self.progressDetailLbl.text = @"Relocating Portal 2 Linux libraries";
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
                    [self showMessage:[NSString stringWithFormat:@"Could not prepare Linux runtime: %@", errText] isError:YES];
                } else {
                    [self showMessage:@"Portal 2 is ready to play." isError:NO];
                }
                [self refreshStatusAndAutoPrep:NO];
            });
        });
        return;
    }

    [self.gameRow setReady:hasGame stateText:hasGame ? @"Ready" : @"Not installed"];
    [self.linuxRow setReady:(hasLinux && hasPrep) stateText:(hasLinux && hasPrep) ? @"Ready" : (hasLinux ? @"Preparing" : @"Not installed")];

    BOOL allReady = hasGame && hasLinux && hasPrep;
    self.launchBtn.enabled = allReady && !self.busy;
}

// ---- Steam Password Login Flow ----

- (void)steamSignInTapped {
    [self.view endEditing:YES];
    [self showMessage:nil isError:NO];
    self.guardBox.hidden = YES;
    [self setBusyState:YES];
    self.progressStageLbl.text = @"Signing in...";
    self.progressPctLbl.text = @"5%";
    self.progressDetailLbl.text = @"Connecting to Steam";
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
            [s.guardSpinner startAnimating];
            [s pollAndDownload];
        } else {
            [s setBusyState:NO];
            [s.guardCodeField becomeFirstResponder];
        }
    }];
}

- (void)verifyGuardCodeTapped {
    [self.view endEditing:YES];
    [self showMessage:nil isError:NO];
    [self setBusyState:YES];
    [self.guardSpinner startAnimating];
    self.progressStageLbl.text = @"Verifying code...";
    self.progressPctLbl.text = @"8%";
    self.progressDetailLbl.text = @"Checking Steam Guard code";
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
    self.progressStageLbl.text = @"Waiting for Steam approval...";
    self.progressPctLbl.text = @"10%";
    self.progressDetailLbl.text = @"Approve this sign-in in the Steam Mobile App";

    __weak typeof(self) weakSelf = self;
    [self.steamClient pollUntilAuthenticatedWithStatus:^(NSString *status) {
        weakSelf.progressDetailLbl.text = status;
    } challengeRefresh:nil completion:^(NSError *err) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        if (err) {
            [s setBusyState:NO];
            [s showMessage:err.localizedDescription isError:YES];
            return;
        }
        [s.guardSpinner stopAnimating];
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
        s.progressPctLbl.text = [NSString stringWithFormat:@"%.0f%%", p.fraction * 100.0];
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
            [s showMessage:@"Portal 2 and its Linux build are ready to play." isError:NO];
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
    self.progressStageLbl.text = @"Importing Portal 2...";
    self.progressPctLbl.text = @"5%";
    self.progressDetailLbl.text = [NSString stringWithFormat:@"Scanning %@", picked.lastPathComponent];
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
                self.progressPctLbl.text = [NSString stringWithFormat:@"%.0f%%", prog * 100.0f];
                self.progressDetailLbl.text = det;
                self.progressBar.progress = prog;
            });
        };

        BOOL hasSubGame = has_portal2_game_files([src stringByAppendingPathComponent:@"game"]);
        BOOL hasSubLinux = has_portal2_linux_files([src stringByAppendingPathComponent:@"linux"]);
        BOOL hasSubPrep = p2_elfprep_is_ready(gid, [src stringByAppendingPathComponent:@"prep"].fileSystemRepresentation) != 0;

        if (hasSubGame || hasSubLinux || hasSubPrep) {
            if (hasSubGame) {
                report(@"Importing game files...", @"Copying game/", 0.15f);
                importedGame = copy_tree_with_progress([src stringByAppendingPathComponent:@"game"], gameDst, &self->_importCancelled,
                                                       ^(NSString *f, uint64_t b) { report(@"Importing game files...", [NSString stringWithFormat:@"%@ (%@)", f, fmt_bytes(b)], 0.45f); });
            }
            if (hasSubLinux && !atomic_load(&self->_importCancelled)) {
                report(@"Importing Linux build...", @"Copying linux/", 0.72f);
                importedLinux = copy_tree_with_progress([src stringByAppendingPathComponent:@"linux"], linuxDst, &self->_importCancelled,
                                                        ^(NSString *f, uint64_t b) { report(@"Importing Linux build...", [NSString stringWithFormat:@"%@ (%@)", f, fmt_bytes(b)], 0.82f); });
            }
            if (hasSubPrep && !atomic_load(&self->_importCancelled)) {
                report(@"Importing runtime modules...", @"Copying prep/", 0.90f);
                importedPrep = copy_tree_with_progress([src stringByAppendingPathComponent:@"prep"], prepDst, &self->_importCancelled, nil);
            }
        } else {
            if (has_portal2_game_files(src)) {
                NSArray<NSString *> *subtrees = @[@"portal2", @"portal2_dlc1", @"portal2_dlc2", @"platform", @"update", @"bin"];
                [fm createDirectoryAtPath:gameDst withIntermediateDirectories:YES attributes:nil error:nil];
                for (NSUInteger i = 0; i < subtrees.count && !atomic_load(&self->_importCancelled); ++i) {
                    NSString *sub = subtrees[i];
                    NSString *sp = [src stringByAppendingPathComponent:sub];
                    if (!dir_exists(sp)) continue;
                    float frac = 0.10f + 0.60f * ((float)i / (float)subtrees.count);
                    report(@"Importing game files...", [NSString stringWithFormat:@"Copying %@/", sub], frac);
                    copy_tree_with_progress(sp, [gameDst stringByAppendingPathComponent:sub], &self->_importCancelled,
                                            ^(NSString *f, uint64_t b) { report(@"Importing game files...", [NSString stringWithFormat:@"%@/%@ (%@)", sub, f, fmt_bytes(b)], frac); });
                }
                importedGame = has_portal2_game_files(gameDst);
            }
            if (has_portal2_linux_files(src) && !atomic_load(&self->_importCancelled)) {
                report(@"Importing Linux build...", @"Copying portal2_linux & linux32 libraries", 0.78f);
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
            errMsg = @"No Portal 2 game files (portal2/pak01_dir.vpk) or Linux build (portal2_linux) found in that folder.";
        } else if (has_portal2_linux_files(linuxDst) && !p2_elfprep_is_ready(gid, prepDst.fileSystemRepresentation)) {
            report(@"Preparing Linux runtime...", @"Relocating Portal 2 libraries", 0.94f);
            char perr[512] = "";
            if (p2_elfprep_prepare(gid, linuxDst.fileSystemRepresentation, prepDst.fileSystemRepresentation,
                                   NULL, NULL, perr, sizeof(perr)) != 0) {
                errMsg = [NSString stringWithFormat:@"Linux build imported, but preparation failed: %s", perr[0] ? perr : "unknown error"];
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
                [self showMessage:@"Portal 2 imported and ready to play." isError:NO];
            } else if (importedGame && !has_portal2_linux_files(linuxDst)) {
                [self showMessage:@"Game files imported. Sign in with Steam or import your Linux build (depot 661) next." isError:NO];
            } else if (importedLinux && !has_portal2_game_files(gameDst)) {
                [self showMessage:@"Linux runtime ready. Next, import your Portal 2 game folder." isError:NO];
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
    [self.steamClient cancel];
    if (self.onReadyToLaunch) self.onReadyToLaunch();
    if (!self.blockingLaunchMode) [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)closeTapped {
    [self.steamClient cancel];
    [self dismissViewControllerAnimated:YES completion:nil];
}

@end

// ---- C Bridge entrypoints ----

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

    P2SetupNavController *nav = [[P2SetupNavController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationFullScreen;
    nav.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;

    p2_scene_set_setup_orientation_override(YES);
    [win.rootViewController presentViewController:nav animated:NO completion:nil];
    while (!done) {
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.05, true);
    }
    p2_scene_set_setup_orientation_override(NO);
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

        P2SetupNavController *nav = [[P2SetupNavController alloc] initWithRootViewController:vc];
        nav.modalPresentationStyle = UIModalPresentationPageSheet;
        nav.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
        p2_scene_set_setup_orientation_override(YES);
        [top presentViewController:nav animated:YES completion:nil];
    });
}
#endif
