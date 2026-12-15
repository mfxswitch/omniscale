#import <AppKit/AppKit.h>

// icon: rounded dark tile with "FSR 4", rendered with CoreGraphics (no window needed)
static void make_icon_png(const char *path, int size) {
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef c = CGBitmapContextCreate(NULL, size, size, 8, 0, cs, kCGImageAlphaPremultipliedLast);
    const CGFloat r = size * 0.22, inset = size * 0.04;
    CGRect rect = CGRectMake(inset, inset, size - 2 * inset, size - 2 * inset);
    CGPathRef rr = CGPathCreateWithRoundedRect(rect, r, r, NULL);
    CGContextAddPath(c, rr);
    CGContextClip(c);
    CGFloat comps[8] = {0.55, 0.12, 0.12, 1.0, 0.20, 0.05, 0.05, 1.0};
    CGGradientRef g = CGGradientCreateWithColorComponents(cs, comps, NULL, 2);
    CGContextDrawLinearGradient(c, g, CGPointMake(0, size), CGPointMake(0, 0), 0);
    CGGradientRelease(g);
    CGPathRelease(rr);
    NSFont *f = [NSFont boldSystemFontOfSize:size * 0.30];
    NSDictionary *attrs = @{NSFontAttributeName: f, NSForegroundColorAttributeName: NSColor.whiteColor};
    NSAttributedString *s1 = [[NSAttributedString alloc] initWithString:@"FSR" attributes:attrs];
    NSAttributedString *s2 = [[NSAttributedString alloc] initWithString:@"4" attributes:attrs];
    NSGraphicsContext *gc = [NSGraphicsContext graphicsContextWithCGContext:c flipped:NO];
    [NSGraphicsContext saveGraphicsState];
    [NSGraphicsContext setCurrentContext:gc];
    NSSize a = s1.size, b = s2.size;
    [s1 drawAtPoint:NSMakePoint((size - a.width) / 2, size * 0.50)];
    [s2 drawAtPoint:NSMakePoint((size - b.width) / 2, size * 0.16)];
    [NSGraphicsContext restoreGraphicsState];
    CGImageRef img = CGBitmapContextCreateImage(c);
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:img];
    [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:[NSString stringWithUTF8String:path] atomically:YES];
    CGImageRelease(img);
    CGContextRelease(c);
    CGColorSpaceRelease(cs);
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 2) return 1;
        const char *icondir = argv[1];
        const int sizes[] = {16, 32, 64, 128, 256, 512, 1024};
        for (int sz : sizes) {
            char p[1024];
            if (sz <= 512) { snprintf(p, sizeof p, "%s/icon_%dx%d.png", icondir, sz, sz); make_icon_png(p, sz); }
            if (sz >= 32) { snprintf(p, sizeof p, "%s/icon_%dx%d@2x.png", icondir, sz / 2, sz / 2); make_icon_png(p, sz); }
        }
        return 0;
    }
}
