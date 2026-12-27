// A virtual 2x display on the CI runner, made the main one, so that films are as sharp as on a Retina Mac.
#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
@interface CGVirtualDisplayDescriptor : NSObject
@property(strong) dispatch_queue_t queue; @property(copy) NSString *name;
@property unsigned int maxPixelsWide, maxPixelsHigh, productID, vendorID, serialNum;
@property CGSize sizeInMillimeters; @property CGPoint redPrimary, greenPrimary, bluePrimary, whitePoint;
@property(copy) void (^terminationHandler)(id, id);
@end
@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(unsigned int)w height:(unsigned int)h refreshRate:(double)r;
@end
@interface CGVirtualDisplaySettings : NSObject
@property unsigned int hiDPI; @property(strong) NSArray *modes;
@end
@interface CGVirtualDisplay : NSObject
@property(readonly) unsigned int displayID;
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)d;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)s;
@end
int main(void) { @autoreleasepool {
  CGVirtualDisplayDescriptor *d = [NSClassFromString(@"CGVirtualDisplayDescriptor") new];
  d.queue = dispatch_get_main_queue(); d.name = @"Film"; d.maxPixelsWide = 1600; d.maxPixelsHigh = 1200;
  d.sizeInMillimeters = CGSizeMake(180, 135); d.productID = 0x1234; d.vendorID = 0x3456; d.serialNum = 1;
  CGVirtualDisplay *v = [[NSClassFromString(@"CGVirtualDisplay") alloc] initWithDescriptor:d];
  CGVirtualDisplaySettings *s = [NSClassFromString(@"CGVirtualDisplaySettings") new]; s.hiDPI = 1;
  Class M = NSClassFromString(@"CGVirtualDisplayMode");
  s.modes = @[[[M alloc] initWithWidth:800 height:600 refreshRate:60], [[M alloc] initWithWidth:1600 height:1200 refreshRate:60]];
  BOOL ok = [v applySettings:s];
  printf("virtual display %u applied %d\n", v.displayID, ok); fflush(stdout);
  sleep(1);
  NSDictionary *o = @{(id)kCGDisplayShowDuplicateLowResolutionModes: @YES};
  NSArray *modes = CFBridgingRelease(CGDisplayCopyAllDisplayModes(v.displayID, (__bridge CFDictionaryRef)o));
  for (id m in modes) { CGDisplayModeRef r = (__bridge CGDisplayModeRef)m;
    if (CGDisplayModeGetPixelWidth(r) == 2 * CGDisplayModeGetWidth(r) && CGDisplayModeGetWidth(r) == 800) { CGDisplaySetDisplayMode(v.displayID, r, NULL); break; } }
  CGDirectDisplayID old = CGMainDisplayID(); CGDisplayConfigRef c;
  CGBeginDisplayConfiguration(&c); CGConfigureDisplayOrigin(c, v.displayID, 0, 0); CGConfigureDisplayOrigin(c, old, 800, 0);
  printf("main: %d\n", CGCompleteDisplayConfiguration(c, kCGConfigureForSession)); sleep(1);
  CGDisplayModeRef m = CGDisplayCopyDisplayMode(v.displayID);
  printf("mode %zu pt %zu px, main is %u\n", CGDisplayModeGetWidth(m), CGDisplayModeGetPixelWidth(m), CGMainDisplayID()); fflush(stdout);
  [[NSRunLoop mainRunLoop] run]; [v description];
} }
