// Flat, non-skeuomorphic Portal 2 / Aperture signage skin renderer for iOS & iPhone Duo.
// Renders clean Retina CoreGraphics sprites for both:
//   - Flat translucent Landscape HUD overlay (translucent = YES)
//   - Flat matte OLED-charcoal iPhone Duo DS Split / TV deck (translucent = NO)
#pragma once
#include <TargetConditionals.h>
#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#include <stdint.h>

NS_ASSUME_NONNULL_BEGIN

// Pure Portal 2 control set — every button maps 1:1 to a real Portal 2 action.
// Zero generic console placeholders (no A/B/X/Y, no L3/R3, no D-pad, no duplicates).
typedef NS_ENUM(NSInteger, P2Btn) {
    P2_BTN_JUMP = 0,     // Space (+jump) — bottom of right thumb diamond
    P2_BTN_CROUCH,       // LCtrl (+duck) — right of right thumb diamond (tap latches / hold momentary)
    P2_BTN_USE,          // E (+use)      — left of right thumb diamond
    P2_BTN_ZOOM,         // Middle Click (+zoom) — top of right thumb diamond
    P2_BTN_BLUE,         // Left Click (+attack)  — top-left Blue Portal trigger
    P2_BTN_ORANGE,       // Right Click (+attack2)— top-right Orange Portal trigger
    P2_BTN_SAVE,         // Tap F6 (Quick Save) / Hold 0.55s F9 (Quick Load) — top-center left
    P2_BTN_PAUSE,        // Escape (Pause) — top-center right
    P2_BTN_COUNT
};

typedef struct {
    BOOL isDeck;             // YES = DS split / TV pad matte deck; NO = translucent landscape HUD overlay
    CGFloat unit;            // layout scale
    CGRect bounds;           // full host view bounds
    CGRect deckRect;         // lower matte deck area (DS split / TV pad)
    CGRect controlsRect;     // active touch control bounds
    CGFloat foldLineY;       // Y of the crisp horizontal Cyan->Orange fold seam (in bounds coords)

    // Left dynamic analog walk stick
    CGPoint moveCenter;
    CGFloat moveRingR;
    CGFloat moveKnobR;

    // Right thumb action diamond (Jump / Use / Crouch / Zoom)
    CGPoint faceCenter;
    CGFloat faceGap;
    CGFloat faceR;

    // Floating swipe-to-look reticle / optional virtual look stick
    CGPoint lookCenter;
    CGFloat lookRingR;
    CGFloat lookKnobR;

    // Top shoulder portal triggers & center system pills
    CGRect blueRect;
    CGRect orangeRect;
    CGRect saveRect;
    CGRect pauseRect;
    CGRect gearRect;

    BOOL hideControls;
    BOOL crouchLatched;
} P2FlatSkinGeometry;

@interface P2ApertureDSSkin : NSObject
@property (nonatomic, readonly) CALayer *rootLayer;
- (instancetype)init NS_DESIGNATED_INITIALIZER;
- (void)attachToLayer:(CALayer *)parentLayer;
- (void)configureActive:(BOOL)active geometry:(P2FlatSkinGeometry)geom scale:(CGFloat)scale;
- (void)updateButtons:(uint32_t)buttonMask
     moveCenterOffset:(CGPoint)moveCenterOffset
           moveOffset:(CGPoint)moveOffset
             moveHeld:(BOOL)moveHeld
           lookCenter:(CGPoint)lookCenter
           lookOffset:(CGPoint)lookOffset
             lookHeld:(BOOL)lookHeld
       controlsHidden:(BOOL)controlsHidden
        crouchLatched:(BOOL)crouchLatched
     saveHoldProgress:(CGFloat)saveHoldProgress;
@end

NS_ASSUME_NONNULL_END
#endif
