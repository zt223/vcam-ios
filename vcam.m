// ============================================================
//  自研 VCam v1 —— 相机采样层注入（sideload 版，不需要越狱）
//
//  做法：抖音拍视频/直播走 AVCaptureVideoDataOutput，
//        我们替换它的 setSampleBufferDelegate:queue:，
//        在外面包一层 delegate；回调里把摄像头帧换成我们生成的帧。
//        因为是在采样回调层替换，抖音拿到的就是"摄像头数据"。
//
//  v1：本地视频注入 + 画面扰动（对标 G9 的本地模式）
//  v2：USB/TCP 接收（HJUD 协议，PC 端已就绪）
// ============================================================

#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreImage/CoreImage.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static BOOL gEnabled = YES;

// ---------------- 日志 ----------------
static void VLog(NSString *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"vcam.log"];
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        [@"" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }
    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
    [fh seekToEndOfFile];
    [fh writeData:[[s stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding]];
    [fh closeFile];
}

// ---------------- 素材 ----------------
static NSString *VCamDir(void) {
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    return [docs stringByAppendingPathComponent:@"vcam"];
}

static NSURL *VCamCurrentVideoURL(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *dir = VCamDir();
    [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];

    NSString *sel = [dir stringByAppendingPathComponent:@"current.txt"];
    NSString *name = [[NSString stringWithContentsOfFile:sel encoding:NSUTF8StringEncoding error:nil]
                      stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (name.length) {
        NSURL *u = [name hasPrefix:@"/"] ? [NSURL fileURLWithPath:name]
                                         : [NSURL fileURLWithPath:[dir stringByAppendingPathComponent:name]];
        if ([fm fileExistsAtPath:u.path]) return u;
    }
    for (NSString *f in [fm contentsOfDirectoryAtPath:dir error:nil]) {
        NSString *low = f.lowercaseString;
        if ([low hasSuffix:@".mp4"] || [low hasSuffix:@".mov"] || [low hasSuffix:@".m4v"]) {
            return [NSURL fileURLWithPath:[dir stringByAppendingPathComponent:f]];
        }
    }
    return nil;
}

// ---------------- 播放器 ----------------
@interface VCamPlayer : NSObject
@property (nonatomic, strong) AVPlayer *player;
@property (nonatomic, strong) AVPlayerItemVideoOutput *output;
@property (nonatomic, strong) CIContext *ci;
@property (nonatomic, assign) int w, h;
@end

@implementation VCamPlayer

+ (instancetype)shared {
    static VCamPlayer *s; static dispatch_once_t o;
    dispatch_once(&o, ^{ s = [VCamPlayer new]; s.ci = [CIContext context]; });
    return s;
}

- (void)prepare:(NSURL *)url w:(int)w h:(int)h {
    if (!url || (self.player && self.w == w && self.h == h)) return;
    NSDictionary *attrs = @{ (id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA),
                             (id)kCVPixelBufferWidthKey : @(w),
                             (id)kCVPixelBufferHeightKey : @(h),
                             (id)kCVPixelBufferIOSurfacePropertiesKey : @{} };
    AVPlayerItem *item = [AVPlayerItem playerItemWithURL:url];
    self.output = [[AVPlayerItemVideoOutput alloc] initWithPixelBufferAttributes:attrs];
    [item addOutput:self.output];
    self.player = [AVPlayer playerWithPlayerItem:item];
    self.player.muted = YES;
    self.player.actionAtItemEnd = AVPlayerActionAtItemEndNone;
    self.w = w; self.h = h;
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(loop:)
                                                 name:AVPlayerItemDidPlayToEndTimeNotification object:item];
    [self.player play];
    VLog(@"[vcam] player %dx%d %@", w, h, url.lastPathComponent);
}

- (void)loop:(NSNotification *)n { [self.player seekToTime:kCMTimeZero]; [self.player play]; }

// 取当前帧 + 扰动
- (CVPixelBufferRef)frame CF_RETURNS_RETAINED {
    if (!self.output) return NULL;
    CMTime t = [self.output itemTimeForHostTime:CACurrentMediaTime()];
    if (![self.output hasNewPixelBufferForItemTime:t]) t = self.player.currentTime;
    CVPixelBufferRef pb = [self.output copyPixelBufferForItemTime:t itemTimeForDisplay:NULL];
    return pb ? [self perturb:pb] : NULL;
}

- (CVPixelBufferRef)perturb:(CVPixelBufferRef)src CF_RETURNS_RETAINED {
    double t = CACurrentMediaTime();
    CGFloat w = CVPixelBufferGetWidth(src), h = CVPixelBufferGetHeight(src);
    CIImage *img = [CIImage imageWithCVPixelBuffer:src];

    // 放大 1.01~1.02 + 正弦漂移，保证不露黑边
    CGFloat zoom = 1.014 + 0.006 * sin(t / 17.0);
    CIImage *scaled = [img imageByApplyingTransform:CGAffineTransformMakeScale(zoom, zoom)];
    CGFloat dx = (w * zoom - w) / 2.0 + 3.0 * sin(t / 13.0);
    CGFloat dy = (h * zoom - h) / 2.0 + 3.0 * sin(t / 23.0);
    CIImage *cropped = [scaled imageByCroppingToRect:CGRectMake(dx, dy, w, h)];

    // 亮度/饱和呼吸
    CIFilter *cc = [CIFilter filterWithName:@"CIColorControls"];
    [cc setValue:cropped forKey:kCIInputImageKey];
    [cc setValue:@(0.004 * sin(t / 11.0)) forKey:kCIInputBrightnessKey];
    [cc setValue:@(1.01 + 0.01 * sin(t / 29.0)) forKey:kCIInputSaturationKey];
    CIImage *out = cc.outputImage ?: cropped;

    // 颗粒（每帧随机）
    CIFilter *rnd = [CIFilter filterWithName:@"CIRandomGenerator"];
    CIImage *grain = [rnd.outputImage imageByCroppingToRect:CGRectMake(0, 0, w, h)];
    CIFilter *mono = [CIFilter filterWithName:@"CIColorMatrix"];
    [mono setValue:grain forKey:kCIInputImageKey];
    CIVector *v = [CIVector vectorWithX:0.035 Y:0.035 Z:0.035 W:0];
    [mono setValue:v forKey:@"inputRVector"];
    [mono setValue:v forKey:@"inputGVector"];
    [mono setValue:v forKey:@"inputBVector"];
    [mono setValue:[CIVector vectorWithX:0 Y:0 Z:0 W:0] forKey:@"inputAVector"];
    CIFilter *add = [CIFilter filterWithName:@"CIAdditionCompositing"];
    [add setValue:out forKey:kCIInputImageKey];
    [add setValue:mono.outputImage forKey:kCIInputBackgroundImageKey];
    CIImage *final = add.outputImage ?: out;

    CVPixelBufferRef dst = NULL;
    NSDictionary *attrs = @{ (id)kCVPixelBufferIOSurfacePropertiesKey : @{} };
    if (CVPixelBufferCreate(kCFAllocatorDefault, (size_t)w, (size_t)h,
                            kCVPixelFormatType_32BGRA,
                            (__bridge CFDictionaryRef)attrs, &dst) == kCVReturnSuccess) {
        [self.ci render:final toCVPixelBuffer:dst];
    }
    CVPixelBufferRelease(src);
    return dst;
}
@end

// ---------------- delegate 代理 ----------------
@interface VCamProxy : NSObject <AVCaptureVideoDataOutputSampleBufferDelegate>
@property (nonatomic, weak) id real;
@end

@implementation VCamProxy

- (BOOL)respondsToSelector:(SEL)sel {
    return [super respondsToSelector:sel] || [self.real respondsToSelector:sel];
}
- (id)forwardingTargetForSelector:(SEL)sel {
    return [self.real respondsToSelector:sel] ? self.real : nil;
}

- (void)captureOutput:(AVCaptureOutput *)output
didOutputSampleBuffer:(CMSampleBufferRef)sbuf
       fromConnection:(AVCaptureConnection *)conn {
    if (!gEnabled || ![output isKindOfClass:[AVCaptureVideoDataOutput class]] || !self.real) {
        [self.real captureOutput:output didOutputSampleBuffer:sbuf fromConnection:conn];
        return;
    }
    CVImageBufferRef src = CMSampleBufferGetImageBuffer(sbuf);
    if (!src) {
        [self.real captureOutput:output didOutputSampleBuffer:sbuf fromConnection:conn];
        return;
    }
    int w = (int)CVPixelBufferGetWidth(src), h = (int)CVPixelBufferGetHeight(src);
    [[VCamPlayer shared] prepare:VCamCurrentVideoURL() w:w h:h];
    CVPixelBufferRef mine = [[VCamPlayer shared] frame];
    if (!mine) {
        [self.real captureOutput:output didOutputSampleBuffer:sbuf fromConnection:conn];
        return;
    }
    CMVideoFormatDescriptionRef fmt = NULL;
    CMVideoFormatDescriptionCreateForImageBuffer(kCFAllocatorDefault, mine, &fmt);
    CMSampleTimingInfo timing = { CMTimeMake(1, 30),
                                  CMSampleBufferGetPresentationTimeStamp(sbuf), kCMTimeInvalid };
    CMSampleBufferRef outb = NULL;
    CMSampleBufferCreateReadyWithImageBuffer(kCFAllocatorDefault, mine, fmt, &timing, &outb);
    CVPixelBufferRelease(mine);
    if (fmt) CFRelease(fmt);
    if (outb) {
        [self.real captureOutput:output didOutputSampleBuffer:outb fromConnection:conn];
        CFRelease(outb);
    } else {
        [self.real captureOutput:output didOutputSampleBuffer:sbuf fromConnection:conn];
    }
}
@end

// ---------------- swizzle ----------------
static IMP gOrigSetDelegate = NULL;

static void vcam_setSampleBufferDelegate(id self, SEL _cmd, id delegate, dispatch_queue_t queue) {
    VCamProxy *proxy = nil;
    if (delegate && ![delegate isKindOfClass:NSClassFromString(@"VCamProxy")]) {
        proxy = [VCamProxy new];
        proxy.real = delegate;
        VLog(@"[vcam] wrap %@", NSStringFromClass([delegate class]));
    }
    ((void (*)(id, SEL, id, dispatch_queue_t))gOrigSetDelegate)(self, _cmd, proxy ?: delegate, queue);
}

__attribute__((constructor))
static void VCamInit(void) {
    VLog(@"[vcam] loaded pid=%d", getpid());
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        Class cls = NSClassFromString(@"AVCaptureVideoDataOutput");
        SEL sel = NSSelectorFromString(@"setSampleBufferDelegate:queue:");
        Method m = cls ? class_getInstanceMethod(cls, sel) : NULL;
        if (m) {
            gOrigSetDelegate = method_getImplementation(m);
            method_setImplementation(m, (IMP)vcam_setSampleBufferDelegate);
            VLog(@"[vcam] hooked");
        } else {
            VLog(@"[vcam] hook failed: %@", cls);
        }
    });
}
