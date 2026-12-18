#import <AppKit/AppKit.h>
#include <algorithm>

// Top-left origin, 100-unit design grid. Render each ICNS size directly.
static void make_icon_png(const char *path, int size, bool menu = false) {
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, size, size, 8, 0, cs, kCGImageAlphaPremultipliedLast);
    CGContextTranslateCTM(c, 0, size);
    CGContextScaleCTM(c, size / 100., -size / 100.);
    auto gradient = [&](CGPoint from, CGPoint to, unsigned a, unsigned b) {
        auto color = [](unsigned rgb) {
            return [NSColor colorWithSRGBRed:(rgb >> 16) / 255. green:((rgb >> 8) & 255) / 255.
                                        blue:(rgb & 255) / 255. alpha:1];
        };
        NSArray *colors = @[(__bridge id)color(a).CGColor, (__bridge id)color(b).CGColor];
        CGGradientRef g = CGGradientCreateWithColors(cs, (__bridge CFArrayRef)colors, nullptr);
        CGContextDrawLinearGradient(c, g, from, to,
            kCGGradientDrawsBeforeStartLocation | kCGGradientDrawsAfterEndLocation);
        CGGradientRelease(g);
    };
    auto rounded = [&](CGRect rect, CGFloat radius) {
        CGPathRef shape = CGPathCreateWithRoundedRect(rect, radius, radius, nullptr);
        CGContextAddPath(c, shape);
        CGPathRelease(shape);
    };
    CGFloat inset = size <= 32 ? 5 : 9.5;
    CGRect tile = CGRectInset(CGRectMake(0, 0, 100, 100), inset, inset);
    if (menu) {
        CGContextSaveGState(c);
        // Crop the controller to a 20-point template, retaining the falling pixels.
        CGContextScaleCTM(c, 100. / 74, 100. / 74);
        CGContextTranslateCTM(c, -14, -16);
    } else {
        if (size >= 64) {
            CGContextSaveGState(c);
            CGContextSetShadowWithColor(c, CGSizeMake(0, -size * .018), size * .026,
                                       [NSColor colorWithWhite:0 alpha:.32].CGColor);
            rounded(tile, 19);
            CGContextFillPath(c);
            CGContextRestoreGState(c);
        }
        rounded(tile, 19);
        CGContextClip(c);
        gradient({32, 9}, {64, 91}, 0x393939, 0x090909);
        CGContextSaveGState(c);
        CGContextTranslateCTM(c, 50, 50);
        if (size >= 64) CGContextScaleCTM(c, .94, .94);
        CGContextTranslateCTM(c, -50, -50);
    }

    // Punch the D-pad and buttons out of the controller.
    CGContextSaveGState(c);
    rounded(CGRectMake(16.5, 32.5, 65, 35), 5);
    for (double x : {56., 68.})
        CGContextAddEllipseInRect(c, CGRectMake(x - 4.8, 45.2, 9.6, 9.6));
    CGPoint cross[] = {{-1,-3}, {1,-3}, {1,-1}, {3,-1}, {3,1}, {1,1},
                       {1,3}, {-1,3}, {-1,1}, {-3,1}, {-3,-1}, {-1,-1}};
    for (auto &p : cross) p = {34 + 3.1*p.x, 50 + 3.1*p.y};
    CGContextAddLines(c, cross, 12);
    CGContextClosePath(c);
    CGContextEOClip(c);
    auto fill = [&] {
        CGContextClip(c);
        if (menu) {
            CGContextSetGrayFillColor(c, 0, 1);
            CGContextFillRect(c, CGRectMake(0, 0, 100, 100));
            return;
        }
        CGFloat colors[] = {1,1,1,1, 234./255,234./255,234./255,1,
                            .8,.8,.8,1, 150./255,150./255,150./255,1};
        CGFloat stops[] = {0, .48, .67, 1};
        auto g = CGGradientCreateWithColorComponents(cs, colors, stops, 4);
        CGContextDrawLinearGradient(c, g, {23,31}, {76,69}, 3);
        CGGradientRelease(g);
    };
    auto pixel = [&](double x, double y, double d, double radius) {
        rounded(CGRectMake(x-d/2, y-d/2, d, d), d*radius);
    };
    auto drop = [&](double x, double y, double d, double angle) {
        CGContextSaveGState(c);
        CGContextTranslateCTM(c, x, y);
        CGContextRotateCTM(c, angle);
        pixel(0, 0, d, .10);
        CGContextRestoreGState(c);
    };
    // Clip only the attached cells to the body. The detached cells follow
    // a quadratic curve based on their original position in the same grid.
    auto grid = [&](bool detached) {
        for (int i = 0; i < 13; ++i) for (int j = 0; j < 7; ++j) {
            bool loose = (j == 6 && i <= 7) || (j == 5 && i <= 5) ||
                         (j == 4 && i <= 1) || (j == 3 && i == 0);
            if (loose != detached) continue;
            double x = 79 - i*5, y = 35 + j*5;
            double t = std::clamp((x - 38 + (y - 50)*.85)/43, 0., 1.);
            double d = 5*(1 - .35*t*t);
            if (detached) {
                double distance = std::clamp((x - 40 + 1.8*(y - 65))/39, 0., 1.);
                double f = distance*distance;
                drop(x + 6.2*f, y + 6.3*f*(1 - .035*(65 - y)), d - .65*f*f, .62*f);
            } else {
                pixel(x, y, d, .075*(5 - d));
            }
        }
    };
    grid(false);
    for (double x : {56., 68.})
        CGContextAddEllipseInRect(c, CGRectMake(x - 6, 44, 12, 12));
    fill();
    CGContextRestoreGState(c);
    grid(true);
    drop(77.7, 76.5, 2.6, -.47);
    drop(68.5, 74, 2.35, .34);
    drop(82.4, 82, 1.85, .62);
    fill();
    CGContextRestoreGState(c);
    if (!menu) {
        rounded(CGRectInset(tile, .4, .4), 18.6);
        CGContextSetRGBStrokeColor(c, 1, .9, .8, .24);
        CGContextSetLineWidth(c, .8);
        CGContextStrokePath(c);
    }
    CGImageRef img = CGBitmapContextCreateImage(c);
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:img];
    [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[NSString stringWithUTF8String:path] atomically:YES];
    CGImageRelease(img);
    CGContextRelease(c);
    CGColorSpaceRelease(cs);
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 3) return 1;
        const char *icondir = argv[1];
        const int sizes[] = {16, 32, 64, 128, 256, 512, 1024};
        for (int sz : sizes) {
            char p[1024];
            if (sz <= 512) { snprintf(p, sizeof p, "%s/icon_%dx%d.png", icondir, sz, sz); make_icon_png(p, sz); }
            if (sz >= 32) { snprintf(p, sizeof p, "%s/icon_%dx%d@2x.png", icondir, sz / 2, sz / 2); make_icon_png(p, sz); }
        }
        for (int scale : {1, 2}) {
            char path[1024];
            snprintf(path, sizeof path, "%s/ControllerTemplate%s.png", argv[2], scale == 2 ? "@2x" : "");
            make_icon_png(path, 20 * scale, true);
        }
        return 0;
    }
}
