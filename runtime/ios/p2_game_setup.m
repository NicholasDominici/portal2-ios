// Native iOS Steam-themed Portal 2 Setup, Steam Login & Auto-Downloader, and Files Importer.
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
extern UIWindow *p2_scene_bootstrap_window(void);  // scene_ios.m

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

// ---- Crisp Steam UI Primitives ----

@interface P2SteamMarkView : UIView
@end

@implementation P2SteamMarkView
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.opaque = NO;
    }
    return self;
}
- (void)drawRect:(CGRect)rect {
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) return;
    CGFloat s = MIN(rect.size.width, rect.size.height);
    CGPoint c = CGPointMake(CGRectGetMidX(rect), CGRectGetMidY(rect));
    CGFloat r = s * 0.48;

    CGContextSaveGState(ctx);
    UIBezierPath *disc = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(c.x - r, c.y - r, r * 2, r * 2)];
    [disc addClip];
    [[UIColor colorWithRed:0.12 green:0.20 blue:0.29 alpha:1.0] setFill];
    [disc fill];

    CGPoint pTop = CGPointMake(c.x + r * 0.25, c.y - r * 0.16);
    CGPoint pMid = CGPointMake(c.x - r * 0.14, c.y + r * 0.34);
    CGPoint pLeft = CGPointMake(c.x - r * 0.96, c.y + r * 0.02);

    [[UIColor colorWithWhite:0.92 alpha:1.0] setStroke];
    [[UIColor colorWithWhite:0.92 alpha:1.0] setFill];

    UIBezierPath *arm = [UIBezierPath bezierPath];
    [arm moveToPoint:pLeft];
    [arm addLineToPoint:pMid];
    arm.lineWidth = r * 0.28;
    arm.lineCapStyle = kCGLineCapRound;
    [arm stroke];

    UIBezierPath *rod = [UIBezierPath bezierPath];
    [rod moveToPoint:pMid];
    [rod addLineToPoint:pTop];
    rod.lineWidth = r * 0.34;
    rod.lineCapStyle = kCGLineCapRound;
    [rod stroke];

    CGFloat r1 = r * 0.34, r1i = r * 0.21, r1c = r * 0.12;
    [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(pTop.x - r1, pTop.y - r1, r1 * 2, r1 * 2)] fill];
    [[UIColor colorWithRed:0.106 green:0.157 blue:0.220 alpha:1.0] setFill];
    [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(pTop.x - r1i, pTop.y - r1i, r1i * 2, r1i * 2)] fill];
    [[UIColor colorWithWhite:0.92 alpha:1.0] setFill];
    [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(pTop.x - r1c, pTop.y - r1c, r1c * 2, r1c * 2)] fill];

    CGFloat r2 = r * 0.24, r2i = r * 0.145, r2c = r * 0.08;
    [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(pMid.x - r2, pMid.y - r2, r2 * 2, r2 * 2)] fill];
    [[UIColor colorWithRed:0.106 green:0.157 blue:0.220 alpha:1.0] setFill];
    [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(pMid.x - r2i, pMid.y - r2i, r2i * 2, r2i * 2)] fill];
    [[UIColor colorWithWhite:0.92 alpha:1.0] setFill];
    [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(pMid.x - r2c, pMid.y - r2c, r2c * 2, r2c * 2)] fill];

    CGContextRestoreGState(ctx);
}
@end

// Authentic flat-gradient Steam button (#06BFFF -> #2D73FF for Steam Blue, #75B022 -> #588A1B for Play Green)
@interface P2SteamActionButton : UIButton
@property (nonatomic, strong) CAGradientLayer *gradLayer;
@end

@implementation P2SteamActionButton
+ (instancetype)buttonWithTitle:(NSString *)title
                         symbol:(nullable NSString *)symbol
                         colors:(NSArray<UIColor *> *)colors
                         target:(id)target
                         action:(SEL)action {
    P2SteamActionButton *b = [P2SteamActionButton buttonWithType:UIButtonTypeSystem];
    b.translatesAutoresizingMaskIntoConstraints = NO;
    b.layer.cornerRadius = 4;
    b.clipsToBounds = YES;
    b.tintColor = UIColor.whiteColor;

    UIButtonConfiguration *cfg = [UIButtonConfiguration plainButtonConfiguration];
    cfg.title = title;
    cfg.baseForegroundColor = UIColor.whiteColor;
    cfg.cornerStyle = UIButtonConfigurationCornerStyleFixed;
    cfg.background.cornerRadius = 4;
    cfg.background.backgroundColor = UIColor.clearColor;
    cfg.titleLineBreakMode = NSLineBreakByTruncatingTail;
    cfg.contentInsets = NSDirectionalEdgeInsetsMake(11, 14, 11, 14);
    cfg.titleTextAttributesTransformer = ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *inAttr) {
        NSMutableDictionary *d = [inAttr mutableCopy];
        d[NSFontAttributeName] = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
        return d;
    };
    if (symbol.length) {
        UIImageSymbolConfiguration *sc = [UIImageSymbolConfiguration configurationWithPointSize:14 weight:UIImageSymbolWeightSemibold];
        cfg.image = [UIImage systemImageNamed:symbol withConfiguration:sc];
        cfg.imagePadding = 8;
    }
    b.configuration = cfg;

    CAGradientLayer *gl = [CAGradientLayer layer];
    NSMutableArray *cgCols = [NSMutableArray arrayWithCapacity:colors.count];
    for (UIColor *c in colors) [cgCols addObject:(__bridge id)c.CGColor];
    gl.colors = cgCols;
    gl.startPoint = CGPointMake(0.0, 0.5);
    gl.endPoint = CGPointMake(1.0, 0.5);
    [b.layer insertSublayer:gl atIndex:0];
    b.gradLayer = gl;

    [b addTarget:target action:action forControlEvents:UIControlEventTouchUpInside];
    [b.heightAnchor constraintEqualToConstant:44].active = YES;
    return b;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    self.gradLayer.frame = self.bounds;
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    self.alpha = highlighted ? 0.85 : (self.enabled ? 1.0 : 0.35);
}

- (void)setEnabled:(BOOL)enabled {
    [super setEnabled:enabled];
    self.alpha = enabled ? 1.0 : 0.35;
}
@end

@interface P2SteamSurfaceView : UIView
@property (nonatomic, strong) CAGradientLayer *bgGrad;
@end

@implementation P2SteamSurfaceView
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        _bgGrad = [CAGradientLayer layer];
        _bgGrad.colors = @[
            (__bridge id)[UIColor colorWithRed:0.106 green:0.157 blue:0.220 alpha:1.0].CGColor, // #1B2838
            (__bridge id)[UIColor colorWithRed:0.090 green:0.102 blue:0.129 alpha:1.0].CGColor, // #171A21
        ];
        _bgGrad.startPoint = CGPointMake(0.5, 0.0);
        _bgGrad.endPoint = CGPointMake(0.5, 0.75);
        [self.layer addSublayer:_bgGrad];
    }
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    self.bgGrad.frame = self.bounds;
}
@end

// Quiet inline checklist row (no heavy card border)
@interface P2SteamCheckRow : UIView
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *titleLbl;
@property (nonatomic, strong) UILabel *stateLbl;
- (void)setReady:(BOOL)ready stateText:(NSString *)text;
@end

@implementation P2SteamCheckRow
- (instancetype)initWithTitle:(NSString *)title {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        self.translatesAutoresizingMaskIntoConstraints = NO;
        _iconView = [UIImageView new];
        _iconView.translatesAutoresizingMaskIntoConstraints = NO;
        _iconView.contentMode = UIViewContentModeScaleAspectFit;

        _titleLbl = [UILabel new];
        _titleLbl.text = title;
        _titleLbl.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
        _titleLbl.textColor = [UIColor colorWithRed:0.78 green:0.83 blue:0.89 alpha:1.0];

        _stateLbl = [UILabel new];
        _stateLbl.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
        _stateLbl.textAlignment = NSTextAlignmentRight;
        [_stateLbl setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];

        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[_iconView, _titleLbl, _stateLbl]];
        row.translatesAutoresizingMaskIntoConstraints = NO;
        row.axis = UILayoutConstraintAxisHorizontal;
        row.alignment = UIStackViewAlignmentCenter;
        row.spacing = 8;
        [self addSubview:row];

        [NSLayoutConstraint activateConstraints:@[
            [_iconView.widthAnchor constraintEqualToConstant:15],
            [_iconView.heightAnchor constraintEqualToConstant:15],
            [row.topAnchor constraintEqualToAnchor:self.topAnchor constant:3],
            [row.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-3],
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
        UIColor *green = [UIColor colorWithRed:0.545 green:0.773 blue:0.247 alpha:1.0]; // #8BC53F
        self.iconView.image = [UIImage systemImageNamed:@"checkmark.circle.fill"];
        self.iconView.tintColor = green;
        self.stateLbl.textColor = green;
    } else {
        UIColor *muted = [UIColor colorWithRed:0.52 green:0.56 blue:0.62 alpha:1.0];
        self.iconView.image = [UIImage systemImageNamed:@"circle"];
        self.iconView.tintColor = muted;
        self.stateLbl.textColor = muted;
    }
}
@end

// ---- Main Steam-Themed Setup Controller ----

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
@property (nonatomic, assign) NSInteger activeTab;

@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIStackView *outerStack;
@property (nonatomic, strong) UIStackView *leftCol;
@property (nonatomic, strong) UIStackView *rightCol;

// Install status & Play CTA
@property (nonatomic, strong) P2SteamCheckRow *gameRow;
@property (nonatomic, strong) P2SteamCheckRow *linuxRow;
@property (nonatomic, strong) P2SteamActionButton *launchBtn;

// Tabs
@property (nonatomic, strong) UIButton *tabSteamBtn;
@property (nonatomic, strong) UIButton *tabImportBtn;
@property (nonatomic, strong) UIView *tabSteamLine;
@property (nonatomic, strong) UIView *tabImportLine;
@property (nonatomic, strong) UIView *steamPane;
@property (nonatomic, strong) UIView *importPane;

// Steam Sign-In
@property (nonatomic, strong) UITextField *userField;
@property (nonatomic, strong) UITextField *passField;
@property (nonatomic, strong) UIButton *pwEyeBtn;
@property (nonatomic, strong) P2SteamActionButton *steamBtn;

// Steam Guard
@property (nonatomic, strong) UIView *guardBox;
@property (nonatomic, strong) UIActivityIndicatorView *guardSpinner;
@property (nonatomic, strong) UILabel *guardHintLbl;
@property (nonatomic, strong) UITextField *guardCodeField;
@property (nonatomic, strong) P2SteamActionButton *guardVerifyBtn;

// Progress panel
@property (nonatomic, strong) UIView *progressCard;
@property (nonatomic, strong) UILabel *progressStageLbl;
@property (nonatomic, strong) UILabel *progressPctLbl;
@property (nonatomic, strong) UILabel *progressDetailLbl;
@property (nonatomic, strong) UIProgressView *progressBar;
@property (nonatomic, strong) UIButton *cancelBtn;

// Message line
@property (nonatomic, strong) UILabel *messageLbl;

// Files Importer
@property (nonatomic, strong) P2SteamActionButton *importBtn;
@property (nonatomic, strong) UIButton *cmdCopyBtn;
@property (nonatomic, strong) UIButton *refreshBtn;
@end

@implementation P2GameSetupViewController

- (UIColor *)steamBlue { return [UIColor colorWithRed:0.098 green:0.600 blue:1.0 alpha:1.0]; }      // #1999FF
- (UIColor *)steamCyan { return [UIColor colorWithRed:0.024 green:0.749 blue:1.0 alpha:1.0]; }      // #06BFFF
- (UIColor *)steamBlueEnd { return [UIColor colorWithRed:0.176 green:0.451 blue:1.0 alpha:1.0]; }   // #2D73FF
- (UIColor *)steamPanelBG { return [UIColor colorWithRed:0.094 green:0.102 blue:0.129 alpha:1.0]; } // #181A21
- (UIColor *)steamFieldBG { return [UIColor colorWithRed:0.196 green:0.208 blue:0.235 alpha:1.0]; } // #32353C
- (UIColor *)steamHairline { return [UIColor colorWithRed:0.22 green:0.25 blue:0.30 alpha:0.65]; }
- (UIColor *)steamMuted { return [UIColor colorWithRed:0.686 green:0.686 blue:0.686 alpha:1.0]; }   // #AFAFAF

- (UIView *)makePanel {
    UIView *v = [UIView new];
    v.translatesAutoresizingMaskIntoConstraints = NO;
    v.backgroundColor = [self steamPanelBG];
    v.layer.cornerRadius = 8;
    v.layer.borderWidth = 1.0;
    v.layer.borderColor = [self steamHairline].CGColor;
    return v;
}

- (UILabel *)makeFieldLabel:(NSString *)text blue:(BOOL)blue {
    UILabel *l = [UILabel new];
    l.attributedText = [[NSAttributedString alloc]
        initWithString:text.uppercaseString
            attributes:@{
                NSFontAttributeName: [UIFont systemFontOfSize:11 weight:UIFontWeightSemibold],
                NSForegroundColorAttributeName: blue ? [self steamBlue] : [self steamMuted],
                NSKernAttributeName: @0.5,
            }];
    return l;
}

- (UITextField *)makeSteamFieldWithPlaceholder:(NSString *)ph secure:(BOOL)secure {
    UITextField *tf = [UITextField new];
    tf.translatesAutoresizingMaskIntoConstraints = NO;
    tf.backgroundColor = [self steamFieldBG];
    tf.textColor = UIColor.whiteColor;
    tf.tintColor = [self steamCyan];
    tf.font = [UIFont systemFontOfSize:15 weight:UIFontWeightRegular];
    tf.attributedPlaceholder = [[NSAttributedString alloc]
        initWithString:ph
            attributes:@{NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.26]}];
    tf.autocorrectionType = UITextAutocorrectionTypeNo;
    tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
    tf.spellCheckingType = UITextSpellCheckingTypeNo;
    tf.secureTextEntry = secure;
    tf.layer.cornerRadius = 4;
    tf.layer.borderWidth = 1.0;
    tf.layer.borderColor = UIColor.clearColor.CGColor;
    tf.leftView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 12, 1)];
    tf.leftViewMode = UITextFieldViewModeAlways;
    tf.delegate = self;
    [tf.heightAnchor constraintEqualToConstant:44].active = YES;
    return tf;
}

- (void)loadView {
    self.view = [[P2SteamSurfaceView alloc] initWithFrame:UIScreen.mainScreen.bounds];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.steamClient = [P2SteamClient new];

    UINavigationBarAppearance *navApp = [UINavigationBarAppearance new];
    [navApp configureWithTransparentBackground];
    self.navigationController.navigationBar.standardAppearance = navApp;
    self.navigationController.navigationBar.scrollEdgeAppearance = navApp;
    self.navigationController.navigationBar.tintColor = [self steamBlue];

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

    [NSLayoutConstraint activateConstraints:@[
        [self.scrollView.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [self.scrollView.leadingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.leadingAnchor],
        [self.scrollView.trailingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor],
        [self.scrollView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],

        [contentWrap.topAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.topAnchor],
        [contentWrap.leadingAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.leadingAnchor],
        [contentWrap.trailingAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.trailingAnchor],
        [contentWrap.bottomAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.bottomAnchor],
        [contentWrap.widthAnchor constraintEqualToAnchor:self.scrollView.frameLayoutGuide.widthAnchor],
        [contentWrap.heightAnchor constraintGreaterThanOrEqualToAnchor:self.scrollView.frameLayoutGuide.heightAnchor],

        [self.outerStack.centerXAnchor constraintEqualToAnchor:contentWrap.centerXAnchor],
        [self.outerStack.centerYAnchor constraintEqualToAnchor:contentWrap.centerYAnchor],
        [self.outerStack.topAnchor constraintGreaterThanOrEqualToAnchor:contentWrap.topAnchor constant:24],
        [self.outerStack.bottomAnchor constraintLessThanOrEqualToAnchor:contentWrap.bottomAnchor constant:-24],
        [self.outerStack.widthAnchor constraintLessThanOrEqualToConstant:780],
        [self.outerStack.leadingAnchor constraintGreaterThanOrEqualToAnchor:contentWrap.leadingAnchor constant:28],
        [self.outerStack.trailingAnchor constraintLessThanOrEqualToAnchor:contentWrap.trailingAnchor constant:-28],
    ]];
    NSLayoutConstraint *prefW = [self.outerStack.widthAnchor constraintEqualToAnchor:contentWrap.widthAnchor constant:-56];
    prefW.priority = UILayoutPriorityDefaultHigh;
    prefW.active = YES;

    [self buildLeftColumn];
    [self buildRightColumn];
    [self selectTab:0 animated:NO];
    [self updateResponsiveLayout:self.view.bounds.size];
    [self refreshStatusAndAutoPrep:YES];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self updateResponsiveLayout:self.view.bounds.size];
}

- (void)updateResponsiveLayout:(CGSize)size {
    BOOL wide = size.width >= 660.0;
    UILayoutConstraintAxis axis = wide ? UILayoutConstraintAxisHorizontal : UILayoutConstraintAxisVertical;
    if (self.outerStack.axis != axis) {
        self.outerStack.axis = axis;
        self.outerStack.alignment = wide ? UIStackViewAlignmentCenter : UIStackViewAlignmentFill;
        self.outerStack.distribution = wide ? UIStackViewDistributionFillEqually : UIStackViewDistributionFill;
    }
}

// ---- Left Column: Steam Header, Compact Install Status, Steam Green Play ----

- (void)buildLeftColumn {
    P2SteamMarkView *mark = [[P2SteamMarkView alloc] initWithFrame:CGRectMake(0, 0, 34, 34)];
    mark.translatesAutoresizingMaskIntoConstraints = NO;
    [mark.widthAnchor constraintEqualToConstant:34].active = YES;
    [mark.heightAnchor constraintEqualToConstant:34].active = YES;

    UILabel *titleLbl = [UILabel new];
    titleLbl.text = self.appName.length ? self.appName : @"Portal 2";
    titleLbl.font = [UIFont systemFontOfSize:26 weight:UIFontWeightBold];
    titleLbl.textColor = UIColor.whiteColor;

    UIStackView *hdr = [[UIStackView alloc] initWithArrangedSubviews:@[mark, titleLbl]];
    hdr.axis = UILayoutConstraintAxisHorizontal;
    hdr.alignment = UIStackViewAlignmentCenter;
    hdr.spacing = 12;
    [self.leftCol addArrangedSubview:hdr];

    UILabel *lead = [UILabel new];
    lead.text = @"Sign in with Steam to download your copy of Portal 2, or import the game and Linux build from Files.";
    lead.font = [UIFont systemFontOfSize:14 weight:UIFontWeightRegular];
    lead.textColor = [UIColor colorWithRed:0.72 green:0.78 blue:0.84 alpha:1.0];
    lead.numberOfLines = 0;
    [self.leftCol addArrangedSubview:lead];

    // Subtle divider
    UIView *div = [UIView new];
    div.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
    [div.heightAnchor constraintEqualToConstant:1].active = YES;
    [self.leftCol addArrangedSubview:div];

    self.gameRow = [[P2SteamCheckRow alloc] initWithTitle:@"Portal 2 files"];
    self.linuxRow = [[P2SteamCheckRow alloc] initWithTitle:@"Linux build (depot 661)"];
    UIStackView *checks = [[UIStackView alloc] initWithArrangedSubviews:@[self.gameRow, self.linuxRow]];
    checks.axis = UILayoutConstraintAxisVertical;
    checks.spacing = 6;
    [self.leftCol addArrangedSubview:checks];

    self.launchBtn = [P2SteamActionButton buttonWithTitle:@"Play"
                                                   symbol:@"play.fill"
                                                   colors:@[
                                                       [UIColor colorWithRed:0.459 green:0.690 blue:0.133 alpha:1.0], // #75B022
                                                       [UIColor colorWithRed:0.345 green:0.541 blue:0.106 alpha:1.0], // #588A1B
                                                   ]
                                                   target:self
                                                   action:@selector(launchTapped)];
    [self.leftCol addArrangedSubview:self.launchBtn];

    // Give left column a comfortable width cap in landscape so right form stays crisp (~400pt)
    NSLayoutConstraint *leftW = [self.leftCol.widthAnchor constraintEqualToConstant:280];
    leftW.priority = UILayoutPriorityDefaultLow;
    leftW.active = YES;
}

// ---- Right Column: Clean Steam Sign-In / Import Files Panel ----

- (UIButton *)makeTabButton:(NSString *)title tag:(NSInteger)tag lineOut:(UIView **)lineOut {
    UIButtonConfiguration *cfg = [UIButtonConfiguration plainButtonConfiguration];
    cfg.title = title;
    cfg.contentInsets = NSDirectionalEdgeInsetsMake(12, 8, 12, 8);
    cfg.titleTextAttributesTransformer = ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *inAttr) {
        NSMutableDictionary *d = [inAttr mutableCopy];
        d[NSFontAttributeName] = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
        return d;
    };
    UIButton *b = [UIButton buttonWithConfiguration:cfg primaryAction:nil];
    b.translatesAutoresizingMaskIntoConstraints = NO;
    b.tag = tag;
    [b addTarget:self action:@selector(tabTapped:) forControlEvents:UIControlEventTouchUpInside];

    UIView *line = [UIView new];
    line.translatesAutoresizingMaskIntoConstraints = NO;
    line.backgroundColor = [self steamBlue];
    [b addSubview:line];
    [NSLayoutConstraint activateConstraints:@[
        [line.leadingAnchor constraintEqualToAnchor:b.leadingAnchor],
        [line.trailingAnchor constraintEqualToAnchor:b.trailingAnchor],
        [line.bottomAnchor constraintEqualToAnchor:b.bottomAnchor],
        [line.heightAnchor constraintEqualToConstant:2],
    ]];
    *lineOut = line;
    return b;
}

- (void)buildRightColumn {
    UIView *panel = [self makePanel];
    UIStackView *ps = [UIStackView new];
    ps.translatesAutoresizingMaskIntoConstraints = NO;
    ps.axis = UILayoutConstraintAxisVertical;
    ps.spacing = 16;
    [panel addSubview:ps];
    [NSLayoutConstraint activateConstraints:@[
        [ps.topAnchor constraintEqualToAnchor:panel.topAnchor constant:6],
        [ps.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor constant:22],
        [ps.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor constant:-22],
        [ps.bottomAnchor constraintEqualToAnchor:panel.bottomAnchor constant:-22],
    ]];

    UIView *l0 = nil, *l1 = nil;
    self.tabSteamBtn = [self makeTabButton:@"Steam" tag:0 lineOut:&l0];
    self.tabImportBtn = [self makeTabButton:@"Files" tag:1 lineOut:&l1];
    self.tabSteamLine = l0;
    self.tabImportLine = l1;

    UIStackView *tabs = [[UIStackView alloc] initWithArrangedSubviews:@[self.tabSteamBtn, self.tabImportBtn]];
    tabs.axis = UILayoutConstraintAxisHorizontal;
    tabs.distribution = UIStackViewDistributionFillEqually;

    UIView *tabSep = [UIView new];
    tabSep.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.07];
    [tabSep.heightAnchor constraintEqualToConstant:1].active = YES;

    UIStackView *tabWrap = [[UIStackView alloc] initWithArrangedSubviews:@[tabs, tabSep]];
    tabWrap.axis = UILayoutConstraintAxisVertical;
    [ps addArrangedSubview:tabWrap];

    // --- Tab 0: Steam Login ---
    self.steamPane = [UIView new];
    UIStackView *sp = [UIStackView new];
    sp.translatesAutoresizingMaskIntoConstraints = NO;
    sp.axis = UILayoutConstraintAxisVertical;
    sp.spacing = 14;
    [self.steamPane addSubview:sp];
    [NSLayoutConstraint activateConstraints:@[
        [sp.topAnchor constraintEqualToAnchor:self.steamPane.topAnchor],
        [sp.leadingAnchor constraintEqualToAnchor:self.steamPane.leadingAnchor],
        [sp.trailingAnchor constraintEqualToAnchor:self.steamPane.trailingAnchor],
        [sp.bottomAnchor constraintEqualToAnchor:self.steamPane.bottomAnchor],
    ]];

    UIStackView *uGrp = [UIStackView new];
    uGrp.axis = UILayoutConstraintAxisVertical;
    uGrp.spacing = 6;
    self.userField = [self makeSteamFieldWithPlaceholder:@"" secure:NO];
    self.userField.returnKeyType = UIReturnKeyNext;
    [uGrp addArrangedSubview:[self makeFieldLabel:@"Sign in with account name" blue:YES]];
    [uGrp addArrangedSubview:self.userField];
    [sp addArrangedSubview:uGrp];

    UIStackView *pGrp = [UIStackView new];
    pGrp.axis = UILayoutConstraintAxisVertical;
    pGrp.spacing = 6;
    self.passField = [self makeSteamFieldWithPlaceholder:@"" secure:YES];
    self.passField.returnKeyType = UIReturnKeyGo;
    self.pwEyeBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.pwEyeBtn.frame = CGRectMake(0, 0, 38, 44);
    self.pwEyeBtn.tintColor = [UIColor colorWithWhite:0.62 alpha:1.0];
    UIImageSymbolConfiguration *eyeCfg = [UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightMedium];
    [self.pwEyeBtn setImage:[UIImage systemImageNamed:@"eye" withConfiguration:eyeCfg] forState:UIControlStateNormal];
    [self.pwEyeBtn addTarget:self action:@selector(togglePasswordVisibility) forControlEvents:UIControlEventTouchUpInside];
    self.passField.rightView = self.pwEyeBtn;
    self.passField.rightViewMode = UITextFieldViewModeAlways;
    [pGrp addArrangedSubview:[self makeFieldLabel:@"Password" blue:NO]];
    [pGrp addArrangedSubview:self.passField];
    [sp addArrangedSubview:pGrp];

    self.steamBtn = [P2SteamActionButton buttonWithTitle:@"Sign in"
                                                  symbol:nil
                                                  colors:@[[self steamCyan], [self steamBlueEnd]]
                                                  target:self
                                                  action:@selector(steamSignInTapped)];
    [sp addArrangedSubview:self.steamBtn];

    // Steam Guard inline box
    self.guardBox = [UIView new];
    self.guardBox.hidden = YES;
    self.guardBox.backgroundColor = [UIColor colorWithRed:0.12 green:0.15 blue:0.20 alpha:1.0];
    self.guardBox.layer.cornerRadius = 6;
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
    self.guardSpinner.color = [self steamCyan];
    self.guardHintLbl = [UILabel new];
    self.guardHintLbl.font = [UIFont systemFontOfSize:13 weight:UIFontWeightRegular];
    self.guardHintLbl.textColor = [UIColor colorWithWhite:0.88 alpha:1.0];
    self.guardHintLbl.numberOfLines = 0;
    UIStackView *gRow = [[UIStackView alloc] initWithArrangedSubviews:@[self.guardSpinner, self.guardHintLbl]];
    gRow.axis = UILayoutConstraintAxisHorizontal;
    gRow.alignment = UIStackViewAlignmentCenter;
    gRow.spacing = 8;
    [gs addArrangedSubview:gRow];

    self.guardCodeField = [self makeSteamFieldWithPlaceholder:@"Enter 5-character code" secure:NO];
    self.guardCodeField.autocapitalizationType = UITextAutocapitalizationTypeAllCharacters;
    self.guardCodeField.font = [UIFont monospacedSystemFontOfSize:17 weight:UIFontWeightSemibold];
    self.guardCodeField.textAlignment = NSTextAlignmentCenter;
    self.guardCodeField.leftView = nil;
    self.guardCodeField.leftViewMode = UITextFieldViewModeNever;
    [gs addArrangedSubview:self.guardCodeField];

    self.guardVerifyBtn = [P2SteamActionButton buttonWithTitle:@"Confirm Code"
                                                        symbol:nil
                                                        colors:@[[self steamCyan], [self steamBlueEnd]]
                                                        target:self
                                                        action:@selector(verifyGuardCodeTapped)];
    [gs addArrangedSubview:self.guardVerifyBtn];
    [sp addArrangedSubview:self.guardBox];

    [ps addArrangedSubview:self.steamPane];

    // --- Tab 1: Import Files ---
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
    impCopy.font = [UIFont systemFontOfSize:13 weight:UIFontWeightRegular];
    impCopy.textColor = [UIColor colorWithRed:0.74 green:0.79 blue:0.85 alpha:1.0];
    impCopy.numberOfLines = 0;
    [ip addArrangedSubview:impCopy];

    // Useful copyable command row
    UIView *cmdRow = [UIView new];
    cmdRow.backgroundColor = [UIColor colorWithRed:0.13 green:0.15 blue:0.19 alpha:1.0];
    cmdRow.layer.cornerRadius = 4;
    UILabel *cmdLbl = [UILabel new];
    cmdLbl.translatesAutoresizingMaskIntoConstraints = NO;
    cmdLbl.text = @"download_depot 620 661";
    cmdLbl.font = [UIFont monospacedSystemFontOfSize:11.5 weight:UIFontWeightMedium];
    cmdLbl.adjustsFontSizeToFitWidth = YES;
    cmdLbl.minimumScaleFactor = 0.8;
    cmdLbl.textColor = [UIColor colorWithRed:0.65 green:0.86 blue:1.0 alpha:1.0];

    self.cmdCopyBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    self.cmdCopyBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [self.cmdCopyBtn setTitle:@"Copy" forState:UIControlStateNormal];
    self.cmdCopyBtn.titleLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
    self.cmdCopyBtn.tintColor = [self steamBlue];
    [self.cmdCopyBtn addTarget:self action:@selector(copyDepotCommandTapped) forControlEvents:UIControlEventTouchUpInside];

    [cmdRow addSubview:cmdLbl];
    [cmdRow addSubview:self.cmdCopyBtn];
    [NSLayoutConstraint activateConstraints:@[
        [cmdLbl.leadingAnchor constraintEqualToAnchor:cmdRow.leadingAnchor constant:12],
        [cmdLbl.topAnchor constraintEqualToAnchor:cmdRow.topAnchor constant:10],
        [cmdLbl.bottomAnchor constraintEqualToAnchor:cmdRow.bottomAnchor constant:-10],
        [self.cmdCopyBtn.trailingAnchor constraintEqualToAnchor:cmdRow.trailingAnchor constant:-12],
        [self.cmdCopyBtn.centerYAnchor constraintEqualToAnchor:cmdRow.centerYAnchor],
        [self.cmdCopyBtn.leadingAnchor constraintGreaterThanOrEqualToAnchor:cmdLbl.trailingAnchor constant:8],
    ]];
    [ip addArrangedSubview:cmdRow];

    self.importBtn = [P2SteamActionButton buttonWithTitle:@"Choose Folder from Files"
                                                   symbol:nil
                                                   colors:@[[self steamCyan], [self steamBlueEnd]]
                                                   target:self
                                                   action:@selector(importFolderTapped)];
    [ip addArrangedSubview:self.importBtn];

    self.refreshBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.refreshBtn setTitle:@"Rescan Files Folder" forState:UIControlStateNormal];
    self.refreshBtn.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    self.refreshBtn.tintColor = [self steamMuted];
    [self.refreshBtn addTarget:self action:@selector(refreshTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.refreshBtn.heightAnchor constraintEqualToConstant:34].active = YES;
    [ip addArrangedSubview:self.refreshBtn];

    [ps addArrangedSubview:self.importPane];
    [self.rightCol addArrangedSubview:panel];

    // --- Steam Downloads Progress Panel ---
    self.progressCard = [self makePanel];
    self.progressCard.hidden = YES;
    UIStackView *pr = [UIStackView new];
    pr.translatesAutoresizingMaskIntoConstraints = NO;
    pr.axis = UILayoutConstraintAxisVertical;
    pr.spacing = 8;
    [self.progressCard addSubview:pr];
    [NSLayoutConstraint activateConstraints:@[
        [pr.topAnchor constraintEqualToAnchor:self.progressCard.topAnchor constant:14],
        [pr.leadingAnchor constraintEqualToAnchor:self.progressCard.leadingAnchor constant:18],
        [pr.trailingAnchor constraintEqualToAnchor:self.progressCard.trailingAnchor constant:-18],
        [pr.bottomAnchor constraintEqualToAnchor:self.progressCard.bottomAnchor constant:-14],
    ]];

    self.progressStageLbl = [UILabel new];
    self.progressStageLbl.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    self.progressStageLbl.textColor = UIColor.whiteColor;
    self.progressPctLbl = [UILabel new];
    self.progressPctLbl.font = [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightSemibold];
    self.progressPctLbl.textColor = [self steamBlue];
    self.progressPctLbl.textAlignment = NSTextAlignmentRight;
    [self.progressPctLbl setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *prTop = [[UIStackView alloc] initWithArrangedSubviews:@[self.progressStageLbl, self.progressPctLbl]];
    prTop.axis = UILayoutConstraintAxisHorizontal;
    [pr addArrangedSubview:prTop];

    self.progressBar = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    self.progressBar.progressTintColor = [self steamBlue];
    self.progressBar.trackTintColor = [UIColor colorWithWhite:1.0 alpha:0.10];
    self.progressBar.layer.cornerRadius = 2;
    self.progressBar.clipsToBounds = YES;
    [self.progressBar.heightAnchor constraintEqualToConstant:4].active = YES;
    [pr addArrangedSubview:self.progressBar];

    self.progressDetailLbl = [UILabel new];
    self.progressDetailLbl.font = [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightRegular];
    self.progressDetailLbl.textColor = [self steamMuted];
    self.progressDetailLbl.numberOfLines = 2;
    [pr addArrangedSubview:self.progressDetailLbl];

    self.cancelBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.cancelBtn setTitle:@"Cancel" forState:UIControlStateNormal];
    self.cancelBtn.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    self.cancelBtn.tintColor = [UIColor colorWithRed:0.95 green:0.42 blue:0.40 alpha:1.0];
    self.cancelBtn.contentHorizontalAlignment = UIControlContentHorizontalAlignmentRight;
    [self.cancelBtn addTarget:self action:@selector(cancelOperationTapped) forControlEvents:UIControlEventTouchUpInside];
    [pr addArrangedSubview:self.cancelBtn];

    [self.rightCol addArrangedSubview:self.progressCard];

    // Quiet inline status/error line
    self.messageLbl = [UILabel new];
    self.messageLbl.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    self.messageLbl.numberOfLines = 0;
    self.messageLbl.hidden = YES;
    [self.rightCol addArrangedSubview:self.messageLbl];
}

// ---- Interactions ----

- (void)tabTapped:(UIButton *)sender {
    [self.view endEditing:YES];
    [self selectTab:sender.tag animated:YES];
}

- (void)selectTab:(NSInteger)idx animated:(BOOL)animated {
    self.activeTab = idx;
    BOOL isSteam = (idx == 0);
    void (^apply)(void) = ^{
        self.steamPane.hidden = !isSteam;
        self.importPane.hidden = isSteam;
        self.tabSteamLine.alpha = isSteam ? 1.0 : 0.0;
        self.tabImportLine.alpha = isSteam ? 0.0 : 1.0;
        self.tabSteamBtn.tintColor = isSteam ? UIColor.whiteColor : [self steamMuted];
        self.tabImportBtn.tintColor = isSteam ? [self steamMuted] : UIColor.whiteColor;
    };
    if (animated) [UIView animateWithDuration:0.15 animations:apply];
    else apply();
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
    tf.layer.borderColor = [self steamBlue].CGColor;
}

- (void)textFieldDidEndEditing:(UITextField *)tf {
    tf.layer.borderColor = UIColor.clearColor.CGColor;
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
        ? [UIColor colorWithRed:0.95 green:0.44 blue:0.40 alpha:1.0]
        : [UIColor colorWithRed:0.545 green:0.773 blue:0.247 alpha:1.0];
    self.messageLbl.hidden = NO;
}

- (void)setBusyState:(BOOL)busy {
    self.busy = busy;
    self.steamBtn.enabled = !busy;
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
        self.progressStageLbl.text = @"Preparing Linux build...";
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
                    [self showMessage:[NSString stringWithFormat:@"Could not prepare Linux modules: %@", errText] isError:YES];
                } else {
                    [self showMessage:@"Portal 2 is ready to play." isError:NO];
                }
                [self refreshStatusAndAutoPrep:NO];
            });
        });
        return;
    }

    [self.gameRow setReady:hasGame stateText:hasGame ? @"Ready" : @"Missing"];
    [self.linuxRow setReady:(hasLinux && hasPrep) stateText:(hasLinux && hasPrep) ? @"Ready" : (hasLinux ? @"Preparing" : @"Missing")];

    BOOL allReady = hasGame && hasLinux && hasPrep;
    self.launchBtn.enabled = allReady && !self.busy;
}

// ---- Steam Login Flow ----

- (void)steamSignInTapped {
    [self.view endEditing:YES];
    [self showMessage:nil isError:NO];
    self.guardBox.hidden = YES;
    [self setBusyState:YES];
    self.progressStageLbl.text = @"Signing in to Steam...";
    self.progressPctLbl.text = @"5%";
    self.progressDetailLbl.text = @"Contacting Steam authentication servers";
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
    self.progressStageLbl.text = @"Verifying Steam Guard...";
    self.progressPctLbl.text = @"8%";
    self.progressDetailLbl.text = @"Checking code with Steam";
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
    self.progressStageLbl.text = @"Waiting for Steam Guard...";
    self.progressPctLbl.text = @"10%";
    self.progressDetailLbl.text = @"Approve in the Steam Mobile App";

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
            [s showMessage:@"Portal 2 downloaded and ready to play." isError:NO];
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
            report(@"Preparing Linux build...", @"Relocating Portal 2 libraries", 0.94f);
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
                [self showMessage:@"Game files imported. Next, import your Steam Linux build (depot 661)." isError:NO];
            } else if (importedLinux && !has_portal2_game_files(gameDst)) {
                [self showMessage:@"Linux build imported. Next, import your Portal 2 game folder." isError:NO];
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
