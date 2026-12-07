// Flat, non-skeuomorphic Portal 2 / Aperture signage skin renderer.
// Pure crisp vector geometry, flat matte surfaces, zero 3D domes, zero drop shadows, zero fake bolts.
#include <TargetConditionals.h>
#if TARGET_OS_IPHONE
#import "p2_aperture_skin.h"
#import <CoreText/CoreText.h>
#include <math.h>

static UIColor *p2_cyan(CGFloat a)   { return [UIColor colorWithRed:0.00 green:0.66 blue:1.00 alpha:a]; }
static UIColor *p2_orange(CGFloat a) { return [UIColor colorWithRed:1.00 green:0.48 blue:0.00 alpha:a]; }
static UIColor *p2_ink(CGFloat a)    { return [UIColor colorWithRed:0.05 green:0.07 blue:0.10 alpha:a]; }

static CGImageRef render_flat(CGSize ptSize, CGFloat scale, void (^draw)(CGContextRef ctx, CGSize sz)) {
    CGFloat w = ceil(ptSize.width * scale);
    CGFloat h = ceil(ptSize.height * scale);
    if (w < 2 || h < 2) return NULL;
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(NULL, (size_t)w, (size_t)h, 8, (size_t)w * 4, cs,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs);
    if (!ctx) return NULL;
    CGContextTranslateCTM(ctx, 0, h);
    CGContextScaleCTM(ctx, scale, -scale);
    CGContextSetAllowsAntialiasing(ctx, true);
    CGContextSetShouldAntialias(ctx, true);
    draw(ctx, ptSize);
    CGImageRef img = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    return img;
}

static void draw_label(CGContextRef ctx, NSString *text, CGPoint center, CGFloat size,
                       UIFontWeight weight, UIColor *color, CGFloat tracking) {
    if (!text.length || size < 4.0) return;
    UIFont *font = [UIFont systemFontOfSize:size weight:weight];
    NSDictionary *attrs = @{
        NSFontAttributeName: font,
        NSForegroundColorAttributeName: color,
        NSKernAttributeName: @(tracking),
    };
    NSAttributedString *as = [[NSAttributedString alloc] initWithString:text attributes:attrs];
    CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)as);
    CGFloat asc = 0, desc = 0, lead = 0;
    double tw = CTLineGetTypographicBounds(line, &asc, &desc, &lead);
    CGContextSaveGState(ctx);
    CGContextSetTextMatrix(ctx, CGAffineTransformMakeScale(1.0, -1.0));
    CGContextSetTextPosition(ctx, center.x - (CGFloat)tw * 0.5, center.y + (asc - desc) * 0.5);
    CTLineDraw(line, ctx);
    CGContextRestoreGState(ctx);
    CFRelease(line);
}

// Flat geometric portal oval glyph (iconic Portal 2 signage style, zero blur/glow).
static void draw_portal_oval(CGContextRef ctx, CGPoint c, CGFloat rx, CGFloat ry,
                             UIColor *stroke, CGFloat lineW) {
    CGContextSaveGState(ctx);
    CGContextSetStrokeColorWithColor(ctx, stroke.CGColor);
    CGContextSetLineWidth(ctx, lineW);
    CGRect r = CGRectMake(c.x - rx, c.y - ry, rx * 2.0, ry * 2.0);
    CGContextStrokeEllipseInRect(ctx, r);
    CGContextRestoreGState(ctx);
}

// Flat minimalist action glyphs (pure crisp strokes, zero gradients/shadows).
static void draw_action_icon(CGContextRef ctx, P2Btn btn, CGPoint c, CGFloat s, UIColor *fg) {
    CGContextSaveGState(ctx);
    CGContextSetStrokeColorWithColor(ctx, fg.CGColor);
    CGContextSetFillColorWithColor(ctx, fg.CGColor);
    CGContextSetLineCap(ctx, kCGLineCapRound);
    CGContextSetLineJoin(ctx, kCGLineJoinRound);
    CGFloat lw = MAX(1.8, s * 0.16);
    CGContextSetLineWidth(ctx, lw);

    switch (btn) {
        case P2_BTN_JUMP: {
            // Clean upward double-chevron
            for (int k = 0; k < 2; k++) {
                CGFloat dy = (k == 0 ? -s * 0.22 : s * 0.22);
                CGContextMoveToPoint(ctx, c.x - s * 0.44, c.y + dy + s * 0.16);
                CGContextAddLineToPoint(ctx, c.x, c.y + dy - s * 0.24);
                CGContextAddLineToPoint(ctx, c.x + s * 0.44, c.y + dy + s * 0.16);
            }
            CGContextStrokePath(ctx);
            break;
        }
        case P2_BTN_CROUCH: {
            // Downward chevron over crisp floor bar
            CGContextMoveToPoint(ctx, c.x - s * 0.42, c.y - s * 0.26);
            CGContextAddLineToPoint(ctx, c.x, c.y + s * 0.16);
            CGContextAddLineToPoint(ctx, c.x + s * 0.42, c.y - s * 0.26);
            CGContextMoveToPoint(ctx, c.x - s * 0.44, c.y + s * 0.42);
            CGContextAddLineToPoint(ctx, c.x + s * 0.44, c.y + s * 0.42);
            CGContextStrokePath(ctx);
            break;
        }
        case P2_BTN_USE: {
            // Flat isometric Aperture test cube outline (pick up / interact)
            CGFloat r = s * 0.50;
            CGFloat dx = r * 0.866;
            CGFloat dy = r * 0.50;
            CGPoint top = CGPointMake(c.x, c.y - r);
            CGPoint rt  = CGPointMake(c.x + dx, c.y - dy);
            CGPoint rb  = CGPointMake(c.x + dx, c.y + dy);
            CGPoint bot = CGPointMake(c.x, c.y + r);
            CGPoint lb  = CGPointMake(c.x - dx, c.y + dy);
            CGPoint lt  = CGPointMake(c.x - dx, c.y - dy);
            CGContextMoveToPoint(ctx, top.x, top.y);
            CGContextAddLineToPoint(ctx, rt.x, rt.y);
            CGContextAddLineToPoint(ctx, rb.x, rb.y);
            CGContextAddLineToPoint(ctx, bot.x, bot.y);
            CGContextAddLineToPoint(ctx, lb.x, lb.y);
            CGContextAddLineToPoint(ctx, lt.x, lt.y);
            CGContextClosePath(ctx);
            CGContextMoveToPoint(ctx, lt.x, lt.y);
            CGContextAddLineToPoint(ctx, c.x, c.y);
            CGContextAddLineToPoint(ctx, rt.x, rt.y);
            CGContextMoveToPoint(ctx, c.x, c.y);
            CGContextAddLineToPoint(ctx, bot.x, bot.y);
            CGContextStrokePath(ctx);
            break;
        }
        case P2_BTN_ZOOM: {
            // Crisp flat optical scope ring + 4 cardinal ticks
            CGFloat r = s * 0.36;
            CGContextStrokeEllipseInRect(ctx, CGRectMake(c.x - r, c.y - r, r * 2.0, r * 2.0));
            CGFloat t0 = r * 0.55, t1 = s * 0.56;
            CGContextMoveToPoint(ctx, c.x, c.y - t1); CGContextAddLineToPoint(ctx, c.x, c.y - t0);
            CGContextMoveToPoint(ctx, c.x, c.y + t0); CGContextAddLineToPoint(ctx, c.x, c.y + t1);
            CGContextMoveToPoint(ctx, c.x - t1, c.y); CGContextAddLineToPoint(ctx, c.x - t0, c.y);
            CGContextMoveToPoint(ctx, c.x + t0, c.y); CGContextAddLineToPoint(ctx, c.x + t1, c.y);
            CGContextStrokePath(ctx);
            break;
        }
        default:
            break;
    }
    CGContextRestoreGState(ctx);
}

// Authentic Aperture Laboratories 8-blade camera shutter iris logo.
// Exact geometric construction: outer circle of radius R minus centered regular octagon
// (apothem a = 0.37*R) and 8 uniform constant-width tangent slits (width g = 0.068*R).
static void draw_flat_aperture_mark(CGContextRef ctx, CGPoint c, CGFloat r, UIColor *color) {
    if (r < 4.0) return;
    CGRect layerRect = CGRectMake(c.x - r - 2.0, c.y - r - 2.0, (r + 2.0) * 2.0, (r + 2.0) * 2.0);
    CGContextSaveGState(ctx);
    CGContextBeginTransparencyLayerWithRect(ctx, layerRect, NULL);

    // 1. Solid outer disc
    CGContextSetFillColorWithColor(ctx, color.CGColor);
    CGContextFillEllipseInRect(ctx, CGRectMake(c.x - r, c.y - r, r * 2.0, r * 2.0));

    // 2. Subtract central regular octagon + 8 constant-width tangent shutter slits
    CGContextSetBlendMode(ctx, kCGBlendModeClear);
    const CGFloat a = r * 0.37;
    const CGFloat rIn = a / cos(M_PI / 8.0);
    const CGFloat g = r * 0.068;

    CGMutablePathRef oct = CGPathCreateMutable();
    for (int i = 0; i < 8; i++) {
        CGFloat ang = (CGFloat)i * (M_PI / 4.0) + (M_PI / 8.0);
        CGPoint pt = CGPointMake(c.x + cos(ang) * rIn, c.y + sin(ang) * rIn);
        if (i == 0) CGPathMoveToPoint(oct, NULL, pt.x, pt.y);
        else CGPathAddLineToPoint(oct, NULL, pt.x, pt.y);
    }
    CGPathCloseSubpath(oct);
    CGContextAddPath(ctx, oct);
    CGContextFillPath(ctx);
    CGPathRelease(oct);

    CGContextSetLineWidth(ctx, g);
    CGContextSetLineCap(ctx, kCGLineCapButt);
    for (int i = 0; i < 8; i++) {
        CGFloat theta = (CGFloat)i * (M_PI / 4.0) - M_PI_2;
        CGFloat nx = cos(theta), ny = sin(theta);
        CGFloat tx = -ny, ty = nx; // clockwise tangent extension along each octagon side
        CGFloat d = a - g * 0.5;
        CGFloat x0 = c.x + nx * d;
        CGFloat y0 = c.y + ny * d;
        CGFloat x1 = x0 + tx * (r * 1.25);
        CGFloat y1 = y0 + ty * (r * 1.25);
        CGContextMoveToPoint(ctx, x0, y0);
        CGContextAddLineToPoint(ctx, x1, y1);
    }
    CGContextStrokePath(ctx);

    CGContextEndTransparencyLayer(ctx);
    CGContextRestoreGState(ctx);
}

// ---- Flat Sprite Builders ----

static CGImageRef make_flat_deck(P2FlatSkinGeometry g, CGFloat scale) {
    CGSize sz = g.deckRect.size;
    if (sz.width < 40 || sz.height < 40) return NULL;
    return render_flat(sz, scale, ^(CGContextRef ctx, CGSize s) {
        CGFloat u = g.unit;
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();

        // 1. Calm deep midnight-slate wash (chill, spacious, OLED-friendly)
        NSArray *baseColors = @[
            (__bridge id)[UIColor colorWithRed:0.048 green:0.058 blue:0.078 alpha:1.0].CGColor,
            (__bridge id)[UIColor colorWithRed:0.068 green:0.080 blue:0.106 alpha:1.0].CGColor,
            (__bridge id)[UIColor colorWithRed:0.045 green:0.052 blue:0.070 alpha:1.0].CGColor,
        ];
        const CGFloat baseLocs[3] = {0.0, 0.52, 1.0};
        CGGradientRef baseGrad = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)baseColors, baseLocs);
        CGContextDrawLinearGradient(ctx, baseGrad, CGPointMake(0, 0), CGPointMake(0, s.height), 0);
        CGGradientRelease(baseGrad);

        // 2. Soft, chill ambient Portal color mist (subtle Cyan on left, warm Orange on right)
        CGFloat seamY = MAX(0.0, g.foldLineY - g.deckRect.origin.y);
        CGFloat mistR = MAX(s.width * 0.56, 220.0);
        const CGFloat mistLocs[2] = {0.0, 1.0};

        NSArray *cyanMist = @[
            (__bridge id)p2_cyan(0.085).CGColor,
            (__bridge id)p2_cyan(0.0).CGColor,
        ];
        CGGradientRef cg = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)cyanMist, mistLocs);
        CGPoint leftMistC = CGPointMake(s.width * 0.14, seamY + s.height * 0.16);
        CGContextDrawRadialGradient(ctx, cg, leftMistC, 0, leftMistC, mistR, 0);
        CGGradientRelease(cg);

        NSArray *orangeMist = @[
            (__bridge id)p2_orange(0.080).CGColor,
            (__bridge id)p2_orange(0.0).CGColor,
        ];
        CGGradientRef og = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)orangeMist, mistLocs);
        CGPoint rightMistC = CGPointMake(s.width * 0.86, seamY + s.height * 0.16);
        CGContextDrawRadialGradient(ctx, og, rightMistC, 0, rightMistC, mistR, 0);
        CGGradientRelease(og);

        // 3. Whisper-quiet architectural dot field (no boxes, no trackpad frames, super chill)
        CGFloat step = MAX(22.0 * u, 18.0);
        CGFloat dotR = 0.85;
        CGFloat cx = s.width * 0.5;
        CGFloat cy = seamY + (s.height - seamY) * 0.52;
        CGFloat maxDist = hypot(s.width * 0.55, s.height * 0.55);
        for (CGFloat y = seamY + step; y < s.height - 10.0; y += step) {
            for (CGFloat x = step * 0.8; x < s.width - 10.0; x += step) {
                CGFloat d = hypot(x - cx, y - cy) / MAX(maxDist, 1.0);
                CGFloat a = MAX(0.0, (1.0 - d * 1.15)) * 0.085;
                if (a > 0.01) {
                    CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:1.0 alpha:a].CGColor);
                    CGContextFillEllipseInRect(ctx, CGRectMake(x - dotR, y - dotR, dotR * 2.0, dotR * 2.0));
                }
            }
        }

        // 4. Authentic Aperture Laboratories shutter iris logo centered softly in the deck
        draw_flat_aperture_mark(ctx, CGPointMake(cx, cy), MIN(54.0 * u, s.height * 0.17),
                                [UIColor colorWithRed:0.88 green:0.94 blue:1.0 alpha:0.11]);

        // 5. Razor-clean 1.5 pt dual-color fold seam (Cyan left -> soft blend -> Orange right)
        NSArray *seamColors = @[
            (__bridge id)p2_cyan(0.80).CGColor,
            (__bridge id)p2_cyan(0.45).CGColor,
            (__bridge id)p2_orange(0.45).CGColor,
            (__bridge id)p2_orange(0.80).CGColor,
        ];
        const CGFloat seamLocs[4] = {0.0, 0.46, 0.54, 1.0};
        CGGradientRef sg = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)seamColors, seamLocs);
        CGContextSaveGState(ctx);
        CGContextClipToRect(ctx, CGRectMake(0, seamY, s.width, 1.5));
        CGContextDrawLinearGradient(ctx, sg, CGPointMake(0, seamY), CGPointMake(s.width, seamY), 0);
        CGContextRestoreGState(ctx);
        CGGradientRelease(sg);

        CGColorSpaceRelease(cs);
    });
}

static CGImageRef make_flat_round_button(P2Btn btn, NSString *label, CGFloat r, CGFloat scale,
                                         BOOL isDeck, BOOL pressed, BOOL latched) {
    CGFloat pad = 2.0;
    CGSize sz = CGSizeMake(r * 2.0 + pad * 2.0, r * 2.0 + pad * 2.0);
    return render_flat(sz, scale, ^(CGContextRef ctx, CGSize s) {
        CGPoint c = CGPointMake(s.width * 0.5, s.height * 0.5);
        CGRect rc = CGRectMake(c.x - r, c.y - r, r * 2.0, r * 2.0);

        UIColor *fill;
        UIColor *stroke;
        UIColor *fg;
        CGFloat lw = 1.4;

        if (pressed) {
            fill   = [UIColor colorWithWhite:0.95 alpha:0.96];
            stroke = [UIColor colorWithWhite:1.00 alpha:1.00];
            fg     = p2_ink(0.95);
            lw     = 1.6;
        } else if (latched) {
            fill   = p2_cyan(isDeck ? 0.24 : 0.30);
            stroke = p2_cyan(0.95);
            fg     = [UIColor colorWithWhite:0.98 alpha:0.98];
            lw     = 1.8;
        } else {
            fill   = isDeck ? [UIColor colorWithRed:0.135 green:0.158 blue:0.196 alpha:1.0]
                            : [UIColor colorWithRed:0.055 green:0.070 blue:0.095 alpha:0.42];
            stroke = [UIColor colorWithWhite:1.0 alpha:(isDeck ? 0.20 : 0.34)];
            fg     = [UIColor colorWithWhite:0.95 alpha:(isDeck ? 0.92 : 0.90)];
        }

        CGContextSetFillColorWithColor(ctx, fill.CGColor);
        CGContextFillEllipseInRect(ctx, rc);
        CGContextSetStrokeColorWithColor(ctx, stroke.CGColor);
        CGContextSetLineWidth(ctx, lw);
        CGContextStrokeEllipseInRect(ctx, CGRectInset(rc, lw * 0.5, lw * 0.5));

        draw_action_icon(ctx, btn, CGPointMake(c.x, c.y - r * 0.14), r * 0.66, fg);
        if (label.length) {
            draw_label(ctx, label, CGPointMake(c.x, c.y + r * 0.44), MAX(r * 0.26, 6.5),
                       UIFontWeightSemibold, [fg colorWithAlphaComponent:(pressed ? 0.92 : 0.72)], 0.5);
        }
    });
}

static CGImageRef make_flat_portal_trigger(BOOL isBlue, CGSize rectSize, CGFloat scale,
                                           BOOL isDeck, BOOL pressed) {
    CGFloat pad = 2.0;
    CGSize sz = CGSizeMake(rectSize.width + pad * 2.0, rectSize.height + pad * 2.0);
    return render_flat(sz, scale, ^(CGContextRef ctx, CGSize s) {
        (void)s;
        CGRect rc = CGRectMake(pad, pad, rectSize.width, rectSize.height);
        CGFloat cr = rc.size.height * 0.5;
        CGPathRef path = CGPathCreateWithRoundedRect(rc, cr, cr, NULL);

        UIColor *accent = isBlue ? p2_cyan(1.0) : p2_orange(1.0);
        UIColor *fill = pressed
            ? accent
            : (isBlue ? p2_cyan(isDeck ? 0.16 : 0.22) : p2_orange(isDeck ? 0.16 : 0.22));
        UIColor *baseDark = isDeck
            ? [UIColor colorWithRed:0.11 green:0.13 blue:0.17 alpha:1.0]
            : [UIColor colorWithRed:0.05 green:0.07 blue:0.09 alpha:0.38];
        UIColor *fg = pressed ? p2_ink(0.95) : [UIColor colorWithWhite:0.97 alpha:0.95];

        if (!pressed) {
            CGContextSetFillColorWithColor(ctx, baseDark.CGColor);
            CGContextAddPath(ctx, path);
            CGContextFillPath(ctx);
        }
        CGContextSetFillColorWithColor(ctx, fill.CGColor);
        CGContextAddPath(ctx, path);
        CGContextFillPath(ctx);

        CGFloat lw = pressed ? 1.8 : 1.5;
        CGContextSetStrokeColorWithColor(ctx, (pressed ? UIColor.whiteColor : accent).CGColor);
        CGContextSetLineWidth(ctx, lw);
        CGPathRef insetP = CGPathCreateWithRoundedRect(CGRectInset(rc, lw * 0.5, lw * 0.5),
                                                       MAX(cr - lw * 0.5, 1.0), MAX(cr - lw * 0.5, 1.0), NULL);
        CGContextAddPath(ctx, insetP);
        CGContextStrokePath(ctx);
        CGPathRelease(insetP);
        CGPathRelease(path);

        // Flat portal oval glyph + crisp label side by side
        CGFloat ry = rc.size.height * 0.28;
        CGFloat rx = ry * 0.56;
        CGFloat ovalX = CGRectGetMinX(rc) + rc.size.height * 0.40;
        CGFloat midY  = CGRectGetMidY(rc);
        draw_portal_oval(ctx, CGPointMake(ovalX, midY), rx, ry,
                         pressed ? p2_ink(0.92) : accent, MAX(1.8, rc.size.height * 0.065));

        NSString *text = isBlue ? @"BLUE" : @"ORANGE";
        CGFloat textMidX = (ovalX + rx + 4.0 + CGRectGetMaxX(rc) - rc.size.height * 0.22) * 0.5;
        CGFloat fs = MIN(rc.size.height * 0.29, 11.0);
        draw_label(ctx, text, CGPointMake(textMidX, midY), fs, UIFontWeightBold, fg, 0.6);
    });
}

static CGImageRef make_flat_system_pill(NSString *label, CGSize rectSize, CGFloat scale,
                                        BOOL isDeck, BOOL pressed) {
    CGFloat pad = 2.0;
    CGSize sz = CGSizeMake(rectSize.width + pad * 2.0, rectSize.height + pad * 2.0);
    return render_flat(sz, scale, ^(CGContextRef ctx, CGSize s) {
        (void)s;
        CGRect rc = CGRectMake(pad, pad, rectSize.width, rectSize.height);
        CGFloat cr = rc.size.height * 0.5;
        CGPathRef path = CGPathCreateWithRoundedRect(rc, cr, cr, NULL);

        UIColor *fill = pressed
            ? [UIColor colorWithWhite:0.95 alpha:0.95]
            : (isDeck ? [UIColor colorWithRed:0.13 green:0.15 blue:0.19 alpha:1.0]
                      : [UIColor colorWithRed:0.055 green:0.070 blue:0.095 alpha:0.42]);
        UIColor *stroke = pressed
            ? UIColor.whiteColor
            : [UIColor colorWithWhite:1.0 alpha:(isDeck ? 0.18 : 0.30)];
        UIColor *fg = pressed ? p2_ink(0.95) : [UIColor colorWithWhite:0.93 alpha:0.88];

        CGContextSetFillColorWithColor(ctx, fill.CGColor);
        CGContextAddPath(ctx, path);
        CGContextFillPath(ctx);

        CGContextSetStrokeColorWithColor(ctx, stroke.CGColor);
        CGContextSetLineWidth(ctx, 1.2);
        CGPathRef insetP = CGPathCreateWithRoundedRect(CGRectInset(rc, 0.6, 0.6),
                                                       MAX(cr - 0.6, 1.0), MAX(cr - 0.6, 1.0), NULL);
        CGContextAddPath(ctx, insetP);
        CGContextStrokePath(ctx);
        CGPathRelease(insetP);
        CGPathRelease(path);

        CGFloat fs = MIN(rc.size.height * 0.38, 10.5);
        draw_label(ctx, label, CGPointMake(CGRectGetMidX(rc), CGRectGetMidY(rc)),
                   fs, UIFontWeightSemibold, fg, 0.7);
    });
}

static CGImageRef make_flat_stick_ring(CGFloat ringR, CGFloat scale, BOOL isDeck, BOOL held) {
    CGFloat pad = 2.0;
    CGSize sz = CGSizeMake(ringR * 2.0 + pad * 2.0, ringR * 2.0 + pad * 2.0);
    return render_flat(sz, scale, ^(CGContextRef ctx, CGSize s) {
        CGPoint c = CGPointMake(s.width * 0.5, s.height * 0.5);
        CGRect rc = CGRectMake(c.x - ringR, c.y - ringR, ringR * 2.0, ringR * 2.0);

        UIColor *fill = isDeck
            ? [UIColor colorWithRed:0.070 green:0.082 blue:0.105 alpha:1.0]
            : [UIColor colorWithWhite:0.04 alpha:0.22];
        UIColor *stroke = held
            ? p2_cyan(0.82)
            : [UIColor colorWithWhite:1.0 alpha:(isDeck ? 0.22 : 0.28)];

        CGContextSetFillColorWithColor(ctx, fill.CGColor);
        CGContextFillEllipseInRect(ctx, rc);

        CGFloat lw = held ? 1.6 : 1.25;
        CGContextSetStrokeColorWithColor(ctx, stroke.CGColor);
        CGContextSetLineWidth(ctx, lw);
        CGContextStrokeEllipseInRect(ctx, CGRectInset(rc, lw * 0.5, lw * 0.5));

        // 4 clean flat cardinal alignment ticks
        CGContextSetStrokeColorWithColor(ctx, (held ? p2_cyan(0.55) : [UIColor colorWithWhite:1.0 alpha:0.20]).CGColor);
        CGContextSetLineWidth(ctx, 1.2);
        CGFloat r0 = ringR * 0.85, r1 = ringR * 0.96;
        for (int i = 0; i < 4; i++) {
            CGFloat a = (CGFloat)i * M_PI_2;
            CGContextMoveToPoint(ctx, c.x + cos(a) * r0, c.y + sin(a) * r0);
            CGContextAddLineToPoint(ctx, c.x + cos(a) * r1, c.y + sin(a) * r1);
        }
        CGContextStrokePath(ctx);
    });
}

static CGImageRef make_flat_stick_knob(CGFloat knobR, CGFloat scale, BOOL isDeck, BOOL held) {
    CGFloat pad = 2.0;
    CGSize sz = CGSizeMake(knobR * 2.0 + pad * 2.0, knobR * 2.0 + pad * 2.0);
    return render_flat(sz, scale, ^(CGContextRef ctx, CGSize s) {
        CGPoint c = CGPointMake(s.width * 0.5, s.height * 0.5);
        CGRect rc = CGRectMake(c.x - knobR, c.y - knobR, knobR * 2.0, knobR * 2.0);

        UIColor *fill = held
            ? [UIColor colorWithRed:0.18 green:0.23 blue:0.30 alpha:(isDeck ? 1.0 : 0.82)]
            : (isDeck ? [UIColor colorWithRed:0.15 green:0.18 blue:0.23 alpha:1.0]
                      : [UIColor colorWithRed:0.08 green:0.10 blue:0.14 alpha:0.55]);
        UIColor *stroke = held ? p2_cyan(0.95) : [UIColor colorWithWhite:1.0 alpha:(isDeck ? 0.34 : 0.45)];
        CGFloat lw = held ? 2.0 : 1.5;

        CGContextSetFillColorWithColor(ctx, fill.CGColor);
        CGContextFillEllipseInRect(ctx, rc);
        CGContextSetStrokeColorWithColor(ctx, stroke.CGColor);
        CGContextSetLineWidth(ctx, lw);
        CGContextStrokeEllipseInRect(ctx, CGRectInset(rc, lw * 0.5, lw * 0.5));

        // Minimal flat center dot
        CGFloat dr = MAX(2.5, knobR * 0.11);
        CGContextSetFillColorWithColor(ctx, (held ? p2_cyan(0.95) : [UIColor colorWithWhite:1.0 alpha:0.35]).CGColor);
        CGContextFillEllipseInRect(ctx, CGRectMake(c.x - dr, c.y - dr, dr * 2.0, dr * 2.0));
    });
}

static CGImageRef make_flat_look_reticle(CGFloat r, CGFloat scale) {
    CGFloat pad = 2.0;
    CGSize sz = CGSizeMake(r * 2.0 + pad * 2.0, r * 2.0 + pad * 2.0);
    return render_flat(sz, scale, ^(CGContextRef ctx, CGSize s) {
        CGPoint c = CGPointMake(s.width * 0.5, s.height * 0.5);
        CGFloat ar = r - 1.5;
        CGContextSetLineCap(ctx, kCGLineCapRound);
        CGContextSetLineWidth(ctx, 2.0);

        CGContextSetStrokeColorWithColor(ctx, p2_cyan(0.85).CGColor);
        CGContextAddArc(ctx, c.x, c.y, ar, M_PI * 0.62, M_PI * 1.38, 0);
        CGContextStrokePath(ctx);

        CGContextSetStrokeColorWithColor(ctx, p2_orange(0.85).CGColor);
        CGContextAddArc(ctx, c.x, c.y, ar, -M_PI * 0.38, M_PI * 0.38, 0);
        CGContextStrokePath(ctx);
    });
}

static CGImageRef make_flat_look_dot(CGFloat r, CGFloat scale) {
    CGFloat pad = 2.0;
    CGSize sz = CGSizeMake(r * 2.0 + pad * 2.0, r * 2.0 + pad * 2.0);
    return render_flat(sz, scale, ^(CGContextRef ctx, CGSize s) {
        CGPoint c = CGPointMake(s.width * 0.5, s.height * 0.5);
        CGRect rc = CGRectMake(c.x - r, c.y - r, r * 2.0, r * 2.0);
        CGContextSetFillColorWithColor(ctx, [UIColor colorWithWhite:1.0 alpha:0.20].CGColor);
        CGContextFillEllipseInRect(ctx, rc);
        CGContextSetStrokeColorWithColor(ctx, [UIColor colorWithWhite:1.0 alpha:0.75].CGColor);
        CGContextSetLineWidth(ctx, 1.5);
        CGContextStrokeEllipseInRect(ctx, CGRectInset(rc, 0.75, 0.75));
    });
}

// ---- P2ApertureDSSkin Implementation ----

@implementation P2ApertureDSSkin {
    CALayer *_root;
    CALayer *_deckLayer;
    CALayer *_controlsLayer;

    CALayer *_moveRingLayer;
    CALayer *_moveKnobLayer;
    CALayer *_lookRingLayer;
    CALayer *_lookKnobLayer;
    CALayer *_btnLayer[P2_BTN_COUNT];
    CAShapeLayer *_saveHoldRing;

    CGImageRef _deckImg;
    CGImageRef _ringIdle;
    CGImageRef _ringHeld;
    CGImageRef _knobIdle;
    CGImageRef _knobHeld;
    CGImageRef _lookRingImg;
    CGImageRef _lookKnobImg;
    CGImageRef _btnIdle[P2_BTN_COUNT];
    CGImageRef _btnPressed[P2_BTN_COUNT];
    CGImageRef _crouchLatchedImg;

    P2FlatSkinGeometry _geom;
    CGFloat _scale;
    BOOL _active;
    BOOL _hasSprites;
    uint32_t _lastMask;
    BOOL _lastMoveHeld;
    BOOL _lastCrouchLatched;
}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    _root = [CALayer layer];
    _root.hidden = YES;

    _deckLayer = [CALayer layer];
    [_root addSublayer:_deckLayer];

    _controlsLayer = [CALayer layer];
    [_root addSublayer:_controlsLayer];

    _moveRingLayer = [CALayer layer];
    [_controlsLayer addSublayer:_moveRingLayer];

    _moveKnobLayer = [CALayer layer];
    [_controlsLayer addSublayer:_moveKnobLayer];

    for (int i = 0; i < P2_BTN_COUNT; i++) {
        _btnLayer[i] = [CALayer layer];
        [_controlsLayer addSublayer:_btnLayer[i]];
    }

    _saveHoldRing = [CAShapeLayer layer];
    _saveHoldRing.fillColor = UIColor.clearColor.CGColor;
    _saveHoldRing.strokeColor = p2_orange(0.95).CGColor;
    _saveHoldRing.lineWidth = 2.0;
    _saveHoldRing.lineCap = kCALineCapRound;
    _saveHoldRing.strokeStart = 0.0;
    _saveHoldRing.strokeEnd = 0.0;
    _saveHoldRing.hidden = YES;
    [_controlsLayer addSublayer:_saveHoldRing];

    _lookRingLayer = [CALayer layer];
    _lookRingLayer.hidden = YES;
    [_controlsLayer addSublayer:_lookRingLayer];

    _lookKnobLayer = [CALayer layer];
    _lookKnobLayer.hidden = YES;
    [_controlsLayer addSublayer:_lookKnobLayer];

    return self;
}

- (void)releaseSprites {
    CGImageRelease(_deckImg); _deckImg = NULL;
    CGImageRelease(_ringIdle); _ringIdle = NULL;
    CGImageRelease(_ringHeld); _ringHeld = NULL;
    CGImageRelease(_knobIdle); _knobIdle = NULL;
    CGImageRelease(_knobHeld); _knobHeld = NULL;
    CGImageRelease(_lookRingImg); _lookRingImg = NULL;
    CGImageRelease(_lookKnobImg); _lookKnobImg = NULL;
    CGImageRelease(_crouchLatchedImg); _crouchLatchedImg = NULL;
    for (int i = 0; i < P2_BTN_COUNT; i++) {
        CGImageRelease(_btnIdle[i]); _btnIdle[i] = NULL;
        CGImageRelease(_btnPressed[i]); _btnPressed[i] = NULL;
    }
    _hasSprites = NO;
}

- (void)dealloc {
    [self releaseSprites];
}

- (CALayer *)rootLayer { return _root; }

- (void)attachToLayer:(CALayer *)parentLayer {
    if (_root.superlayer != parentLayer) {
        [parentLayer insertSublayer:_root atIndex:0];
    }
}

static void place_sprite(CALayer *layer, CGPoint center, CGImageRef img, CGFloat scale) {
    if (!img) return;
    CGFloat w = (CGFloat)CGImageGetWidth(img) / scale;
    CGFloat h = (CGFloat)CGImageGetHeight(img) / scale;
    layer.bounds = CGRectMake(0, 0, w, h);
    layer.position = center;
    layer.contents = (__bridge id)img;
    layer.contentsScale = scale;
}

- (void)rebuildSprites:(P2FlatSkinGeometry)g scale:(CGFloat)scale {
    [self releaseSprites];
    _scale = MAX(scale, 1.0);
    BOOL d = g.isDeck;

    if (d) _deckImg = make_flat_deck(g, _scale);
    _ringIdle = make_flat_stick_ring(g.moveRingR, _scale, d, NO);
    _ringHeld = make_flat_stick_ring(g.moveRingR, _scale, d, YES);
    _knobIdle = make_flat_stick_knob(g.moveKnobR, _scale, d, NO);
    _knobHeld = make_flat_stick_knob(g.moveKnobR, _scale, d, YES);
    _lookRingImg = make_flat_look_reticle(g.lookRingR, _scale);
    _lookKnobImg = make_flat_look_dot(g.lookKnobR, _scale);

    _btnIdle[P2_BTN_JUMP]      = make_flat_round_button(P2_BTN_JUMP,   @"JUMP",   g.faceR, _scale, d, NO,  NO);
    _btnPressed[P2_BTN_JUMP]   = make_flat_round_button(P2_BTN_JUMP,   @"JUMP",   g.faceR, _scale, d, YES, NO);
    _btnIdle[P2_BTN_CROUCH]    = make_flat_round_button(P2_BTN_CROUCH, @"CROUCH", g.faceR, _scale, d, NO,  NO);
    _btnPressed[P2_BTN_CROUCH] = make_flat_round_button(P2_BTN_CROUCH, @"CROUCH", g.faceR, _scale, d, YES, NO);
    _crouchLatchedImg          = make_flat_round_button(P2_BTN_CROUCH, @"CROUCH", g.faceR, _scale, d, NO,  YES);
    _btnIdle[P2_BTN_USE]       = make_flat_round_button(P2_BTN_USE,    @"USE",    g.faceR, _scale, d, NO,  NO);
    _btnPressed[P2_BTN_USE]    = make_flat_round_button(P2_BTN_USE,    @"USE",    g.faceR, _scale, d, YES, NO);
    _btnIdle[P2_BTN_ZOOM]      = make_flat_round_button(P2_BTN_ZOOM,   @"ZOOM",   g.faceR, _scale, d, NO,  NO);
    _btnPressed[P2_BTN_ZOOM]   = make_flat_round_button(P2_BTN_ZOOM,   @"ZOOM",   g.faceR, _scale, d, YES, NO);

    _btnIdle[P2_BTN_BLUE]      = make_flat_portal_trigger(YES, g.blueRect.size,   _scale, d, NO);
    _btnPressed[P2_BTN_BLUE]   = make_flat_portal_trigger(YES, g.blueRect.size,   _scale, d, YES);
    _btnIdle[P2_BTN_ORANGE]    = make_flat_portal_trigger(NO,  g.orangeRect.size, _scale, d, NO);
    _btnPressed[P2_BTN_ORANGE] = make_flat_portal_trigger(NO,  g.orangeRect.size, _scale, d, YES);

    _btnIdle[P2_BTN_SAVE]      = make_flat_system_pill(@"SAVE",  g.saveRect.size,  _scale, d, NO);
    _btnPressed[P2_BTN_SAVE]   = make_flat_system_pill(@"SAVE",  g.saveRect.size,  _scale, d, YES);
    _btnIdle[P2_BTN_PAUSE]     = make_flat_system_pill(@"PAUSE", g.pauseRect.size, _scale, d, NO);
    _btnPressed[P2_BTN_PAUSE]  = make_flat_system_pill(@"PAUSE", g.pauseRect.size, _scale, d, YES);

    _hasSprites = YES;
}

static BOOL geom_same(P2FlatSkinGeometry a, P2FlatSkinGeometry b) {
    return a.isDeck == b.isDeck &&
           fabs(a.unit - b.unit) < 0.002 &&
           CGRectEqualToRect(a.bounds, b.bounds) &&
           CGRectEqualToRect(a.deckRect, b.deckRect) &&
           CGPointEqualToPoint(a.moveCenter, b.moveCenter) &&
           CGPointEqualToPoint(a.faceCenter, b.faceCenter);
}

- (void)configureActive:(BOOL)active geometry:(P2FlatSkinGeometry)g scale:(CGFloat)scale {
    _active = active;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _root.hidden = !active;
    if (!active) {
        [CATransaction commit];
        return;
    }

    BOOL needRebuild = !_hasSprites || fabs(_scale - MAX(scale, 1.0)) > 0.05 || !geom_same(_geom, g);
    _geom = g;
    if (needRebuild) [self rebuildSprites:g scale:scale];

    _root.frame = _root.superlayer.bounds;
    _deckLayer.hidden = !g.isDeck;
    if (g.isDeck) {
        _deckLayer.frame = g.deckRect;
        _deckLayer.contents = (__bridge id)_deckImg;
        _deckLayer.contentsScale = _scale;
    }
    _controlsLayer.frame = _root.bounds;
    _controlsLayer.hidden = g.hideControls;

    place_sprite(_moveRingLayer, g.moveCenter, _ringIdle, _scale);
    place_sprite(_moveKnobLayer, g.moveCenter, _knobIdle, _scale);
    place_sprite(_lookRingLayer, g.lookCenter, _lookRingImg, _scale);
    place_sprite(_lookKnobLayer, g.lookCenter, _lookKnobImg, _scale);

    // Bottom = Jump, Right = Crouch, Left = Use, Top = Zoom
    CGPoint fPos[4] = {
        CGPointMake(g.faceCenter.x, g.faceCenter.y + g.faceGap),
        CGPointMake(g.faceCenter.x + g.faceGap, g.faceCenter.y),
        CGPointMake(g.faceCenter.x - g.faceGap, g.faceCenter.y),
        CGPointMake(g.faceCenter.x, g.faceCenter.y - g.faceGap),
    };
    for (int i = 0; i < 4; i++) place_sprite(_btnLayer[i], fPos[i], _btnIdle[i], _scale);

    place_sprite(_btnLayer[P2_BTN_BLUE],   CGPointMake(CGRectGetMidX(g.blueRect),   CGRectGetMidY(g.blueRect)),   _btnIdle[P2_BTN_BLUE],   _scale);
    place_sprite(_btnLayer[P2_BTN_ORANGE], CGPointMake(CGRectGetMidX(g.orangeRect), CGRectGetMidY(g.orangeRect)), _btnIdle[P2_BTN_ORANGE], _scale);
    place_sprite(_btnLayer[P2_BTN_SAVE],   CGPointMake(CGRectGetMidX(g.saveRect),   CGRectGetMidY(g.saveRect)),   _btnIdle[P2_BTN_SAVE],   _scale);
    place_sprite(_btnLayer[P2_BTN_PAUSE],  CGPointMake(CGRectGetMidX(g.pauseRect),  CGRectGetMidY(g.pauseRect)),  _btnIdle[P2_BTN_PAUSE],  _scale);

    // Quick-load hold progress outline around SAVE pill
    _saveHoldRing.frame = g.saveRect;
    CGFloat cr = g.saveRect.size.height * 0.5;
    CGPathRef sp = CGPathCreateWithRoundedRect(CGRectMake(0, 0, g.saveRect.size.width, g.saveRect.size.height), cr, cr, NULL);
    _saveHoldRing.path = sp;
    CGPathRelease(sp);

    _lastMask = ~0u;
    _lastMoveHeld = !g.hideControls;
    _lastCrouchLatched = !g.crouchLatched;
    [CATransaction commit];
}

- (void)updateButtons:(uint32_t)buttonMask
     moveCenterOffset:(CGPoint)moveCenterOffset
           moveOffset:(CGPoint)moveOffset
             moveHeld:(BOOL)moveHeld
           lookCenter:(CGPoint)lookCenter
           lookOffset:(CGPoint)lookOffset
             lookHeld:(BOOL)lookHeld
       controlsHidden:(BOOL)controlsHidden
        crouchLatched:(BOOL)crouchLatched
     saveHoldProgress:(CGFloat)saveHoldProgress {
    if (!_active || !_hasSprites) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];

    _controlsLayer.hidden = controlsHidden;
    if (!controlsHidden) {
        if (buttonMask != _lastMask || crouchLatched != _lastCrouchLatched) {
            for (int i = 0; i < P2_BTN_COUNT; i++) {
                BOOL on = ((buttonMask >> i) & 1u) != 0;
                CGImageRef img = on ? _btnPressed[i]
                                    : (i == P2_BTN_CROUCH && crouchLatched ? _crouchLatchedImg : _btnIdle[i]);
                _btnLayer[i].contents = (__bridge id)img;
            }
            _lastMask = buttonMask;
            _lastCrouchLatched = crouchLatched;
        }

        CGPoint ringCenter = CGPointMake(_geom.moveCenter.x + moveCenterOffset.x,
                                         _geom.moveCenter.y + moveCenterOffset.y);
        _moveRingLayer.position = ringCenter;
        _moveKnobLayer.position = CGPointMake(ringCenter.x + moveOffset.x, ringCenter.y + moveOffset.y);
        if (moveHeld != _lastMoveHeld) {
            _moveRingLayer.contents = (__bridge id)(moveHeld ? _ringHeld : _ringIdle);
            _moveKnobLayer.contents = (__bridge id)(moveHeld ? _knobHeld : _knobIdle);
            _lastMoveHeld = moveHeld;
        }

        _lookRingLayer.hidden = !lookHeld;
        _lookKnobLayer.hidden = !lookHeld;
        if (lookHeld) {
            _lookRingLayer.position = lookCenter;
            _lookKnobLayer.position = CGPointMake(lookCenter.x + lookOffset.x, lookCenter.y + lookOffset.y);
        }

        BOOL showSaveRing = saveHoldProgress > 0.02;
        _saveHoldRing.hidden = !showSaveRing;
        if (showSaveRing) {
            _saveHoldRing.strokeEnd = fmin(1.0, fmax(0.0, saveHoldProgress));
        }
    }
    [CATransaction commit];
}

@end
#endif
