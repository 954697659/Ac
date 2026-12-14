
#import <UIKit/UIKit.h>
#import <Vision/Vision.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#include <mach/mach_time.h>
#import <unistd.h>
#import <stdlib.h>
#import <math.h>
#import <string.h>
#include <sys/sysctl.h>
#include <stdio.h>
#include <CommonCrypto/CommonDigest.h>

#ifndef PT_DENY_ATTACH
#define PT_DENY_ATTACH 31
#endif
extern int ptrace(int _request, int _pid, void *_addr, int _data);

/* 手动触点优先：只记最近一次真实触摸时间，用观察手势实现，绝不拦截事件 */
static volatile CFAbsoluteTime gUserTouchStamp = 0.0;

/* 自己注入点击 / 滑动的时间窗：这段时间里手势回调收到的触摸是我们的，不是用户的 */
static volatile CFAbsoluteTime gInjectGuard = 0.0;

static void ACNoteUserTouch(void)
{
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();

    /* 关键：注入的点击也会走一遍手势回调。要是把它记成「用户在操作」，
       ACUserBusy 就会一直为真，后续点击全被 defer 掉，表现成点一下就不动了 */
    if (now < gInjectGuard) return;

    gUserTouchStamp = now;
}

static void ACInjectGuardHold(double sec)
{
    CFAbsoluteTime until = CFAbsoluteTimeGetCurrent() + sec;

    if (until > gInjectGuard) gInjectGuard = until;
}

static BOOL ACUserBusy(void)
{
    if (gUserTouchStamp <= 0.0) return NO;
    return (CFAbsoluteTimeGetCurrent() - gUserTouchStamp < 0.16);
}

/* 最后一次真实触摸的时刻，识图用它判断「这一帧是不是已经过时了」 */
static CFAbsoluteTime ACUserTouchTime(void)
{
    return gUserTouchStamp;
}

/* 我们自己刚注入过点击的时刻：那一下也会被当成「用户摸过屏幕」，
   判断过时的时候要把它排掉，不然每点一下就白丢一帧 */
static CFAbsoluteTime gLastInjectTime = 0.0;

static BOOL ACFrameStale(CFAbsoluteTime tSnap)
{
    CFAbsoluteTime gate = tSnap;

    /* 自己刚点完的 0.2 秒内画面变化是点击产生的，不算「用户干扰」，
       否则插件会把自己的点击当成别人动手，一直判定帧过时而不点 */
    if (gLastInjectTime > gate) gate = gLastInjectTime + 0.20;
    return (ACUserTouchTime() > gate);
}

@interface ACTouchWatch : UIGestureRecognizer
@end

@implementation ACTouchWatch
- (void)touchesBegan:(NSSet *)touches withEvent:(UIEvent *)event
{
    [super touchesBegan:touches withEvent:event];
    ACNoteUserTouch();

    /* 记完必须立刻失败：这个手势如果一直停在 Possible，UIKit 会为了等它的结果
       把整窗触摸一直挂着，表现为「人点哪都没反应」（注入的点击走另一条路，照样能打） */
    if (self.state == UIGestureRecognizerStatePossible) {
        /* state 是只读属性，只能走 KVC 置成 Failed；包一层免得个别系统上抛异常 */
        @try {
            [self setValue:@(UIGestureRecognizerStateFailed) forKey:@"state"];
        } @catch (NSException *e) { }
    }
}
- (void)touchesMoved:(NSSet *)touches withEvent:(UIEvent *)event
{
    [super touchesMoved:touches withEvent:event];
    ACNoteUserTouch();
}
- (void)touchesEnded:(NSSet *)touches withEvent:(UIEvent *)event
{
    [super touchesEnded:touches withEvent:event];
    ACNoteUserTouch();
}
- (void)touchesCancelled:(NSSet *)touches withEvent:(UIEvent *)event
{
    [super touchesCancelled:touches withEvent:event];
    ACNoteUserTouch();
}
@end

static void ACAttachTouchWatchAll(void)
{
    UIApplication *app = [UIApplication sharedApplication];

    for (UIWindow *w in app.windows) {
        BOOL has = NO;

        if (!w) continue;
        if (w.windowLevel >= 1999.0) continue;

        for (UIGestureRecognizer *g in w.gestureRecognizers) {
            if ([g isKindOfClass:[ACTouchWatch class]]) {
                has = YES;
                break;
            }
        }
        if (has) continue;

        @try {
            ACTouchWatch *g = [[ACTouchWatch alloc] initWithTarget:nil action:NULL];

            g.cancelsTouchesInView = NO;
            g.delaysTouchesBegan = NO;
            g.delaysTouchesEnded = NO;
            [w addGestureRecognizer:g];
        } @catch (NSException *e) { }
    }
}

/* 只用到 AVAudioPlayer 的两个读数接口，动态创建的对象按协议取用，避免直接 import */
@protocol ACMusicPlayable <NSObject>
- (NSTimeInterval)currentTime;
- (NSTimeInterval)duration;
- (void)setCurrentTime:(NSTimeInterval)t;
@end

/* 前向声明：这些函数在文件里定义得比较靠后，Xcode 16 下 C99 隐式声明会直接报 error */
static UIColor *ACGreen(void);
static UIColor *ACPurple(void);
static UIColor *ACCyan(void);
static UIColor *ACInk(void);
static UIColor *ACGlassTint(void);
static UIColor *ACGlassEdge(void);
static UIColor *ACPanelTint(void);
static UIColor *ACPanelEdge(void);
static UIColor *ACPanelGrey(void);
static UIColor *ACPanelLite(void);
static UIColor *ACNeon(void);
static UIFont *ACMon(CGFloat sz);
static UIFont *ACMonBold(CGFloat sz);
static UIImage *ACMusicGradIcon(UIImage *sym, CGSize size);
static void ACQQFavNote(NSString *s);

#ifdef AC_RELEASE
#define NSLog(...) do {} while (0)
#endif

#import "Matcher.h"

#pragma mark - 悬浮球图标（内嵌 168x168 PNG，base64）


static const char kBallIconGirl[] = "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";

static UIImage *ACBallIcon(void)
{
    static UIImage *img = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *src = kBallIconGirl;
        NSString *s = [[NSString alloc] initWithUTF8String:src];
        NSData *d = [[NSData alloc] initWithBase64EncodedString:s
                                                        options:NSDataBase64DecodingIgnoreUnknownCharacters];
        img = [UIImage imageWithData:d];
    });
    return img;
}

#pragma mark - 常量与全局状态

static NSString * const kACVersion     = @"2.0.1";
static NSString *gFindTestMsg = nil;
static BOOL gFindTestOK = NO;
static double gFindTestScore = 0.0;
static char kACRectsKey;
static const double kDefaultThreshold = 0.80;
static const int    kMaxDepth         = 10;

static BOOL            gRunning        = NO;
static NSMutableArray *gScript         = nil;
static NSMutableArray *gEditTarget     = nil;
static NSString       *gEditTargetName = nil;
static __weak id       gUI             = nil;
static __weak UIView  *gMusicCard      = nil;

#pragma mark - 基础工具

static const CGFloat kACOverlayLevel = 1999.0;

/* ---- 新建弹窗的默认规格：所有新窗口都按这一套做 ----
 * 尺寸 320×260（屏幕窄时自动收到屏宽-24）
 * 左上角 标题 14 粗（不挂铅笔图标；只有动作步骤窗才补）
 * 标题下面一条 1pt 白 30% 横线
 * 右上角 蓝圈调整键（点开可编辑大小） + 红圈关闭键
 * 直接调 [self acNewCard:@"标题"] 拿到的就是套好这套头的空卡
 */
static const CGFloat kACCardW      = 320.0;
static const CGFloat kACCardH      = 260.0;
static const CGFloat kACCardHead   = 34.0;

static BOOL ACSetKey(id obj, NSString *key, id value);
static void ACInstallURLBlock(void);

static UIWindow *ACKeyWindow(void)
{
    UIWindow *best = nil;
    for (UIWindow *w in [UIApplication sharedApplication].windows) {
        if (w.hidden) continue;
        if (w.windowLevel != UIWindowLevelNormal) continue;
        if (w.bounds.size.width < 1.0) continue;
        best = w;
    }
    if (!best) best = [UIApplication sharedApplication].windows.firstObject;
    return best;
}

static CGPoint ACPointInWindow(UIWindow *w, CGPoint p)
{
    CGPoint o = CGPointZero;

    if (!w) return p;
    @try { o = [w convertPoint:CGPointZero toWindow:nil]; } @catch (NSException *e) { o = CGPointZero; }

    return CGPointMake(p.x - o.x, p.y - o.y);
}

static UIView *ACHitViewAt(CGPoint p, UIWindow **outWin)
{
    UIApplication *app = [UIApplication sharedApplication];
    NSMutableArray *cands = [NSMutableArray array];
    UIWindow *key = nil;
    UIView *best = nil;
    UIWindow *bestWin = nil;
    NSInteger bestDepth = -1;
    NSInteger i;

    for (UIWindow *w in app.windows) {
        if (!w || w.hidden) continue;
        if (w.windowLevel >= kACOverlayLevel) continue;   /* 自己的浮层绝不能被当成点击目标 */
        if (w.bounds.size.width < 1.0 || w.bounds.size.height < 1.0) continue;
        if (w.isKeyWindow && !key) key = w;
        [cands addObject:w];
    }

    if (key) {
        [cands removeObject:key];
        [cands insertObject:key atIndex:0];
    }

    for (i = 0; i < (NSInteger)cands.count; i++) {
        UIWindow *w = cands[(NSUInteger)i];
        CGPoint q = ACPointInWindow(w, p);
        UIView *hit = nil;

        @try { hit = [w hitTest:q withEvent:nil]; } @catch (NSException *e) { hit = nil; }
        if (!hit || hit == w) continue;

        NSInteger depth = 0;
        for (UIView *v = hit; v && v != w; v = v.superview) depth++;

        if (depth > bestDepth) {
            bestDepth = depth;
            best = hit;
            bestWin = w;
        }
    }

    if (best && outWin) *outWin = bestWin;
    return best;
}


static CGFloat ACScreenScale(void)
{
    CGFloat s = [UIScreen mainScreen].scale;
    return s > 0 ? s : 2.0;
}

/* 找图截图用的出图比例：最多 2x。
   3x 全屏 drawViewHierarchyInRect 每次要几十毫秒、还在主线程，
   脚本一跑就一卡一卡；2x 出图快一倍多，模板会同比缩放，精度不受影响 */
static CGFloat ACShotScale(void)
{
    CGFloat s = ACScreenScale();

    if (s > 2.0) s = 2.0;
    return s;
}

#pragma mark - 换机自动换算

static BOOL ACManualBase(CGSize *size, CGFloat *scale)
{
    (void)size;
    (void)scale;
    return NO;
}

static CGSize ACBaseSizeForStep(NSDictionary *step, CGFloat *outScale)
{
    CGSize ms;
    CGFloat msc = 3.0;
    CGFloat w, h, s;

    if (ACManualBase(&ms, &msc)) {
        if (outScale) *outScale = msc;
        return ms;
    }

    w = [step[@"sw"] doubleValue];
    h = [step[@"sh"] doubleValue];
    s = [step[@"sscale"] doubleValue];

    if (w > 1.0 && h > 1.0) {
        if (outScale) *outScale = (s > 0.5 ? s : 2.0);
        return CGSizeMake(w, h);
    }

    if (outScale) *outScale = ACScreenScale();
    return CGSizeZero;
}

static CGRect ACScreenBounds(void)
{
    CGRect sb = [UIScreen mainScreen].bounds;
    CGRect best = CGRectNull;
    CGFloat bestArea = 0.0;
    CGFloat baseArea = sb.size.width * sb.size.height;

    @try {
        for (UIWindow *w in [UIApplication sharedApplication].windows) {
            CGRect b;
            CGFloat area;
            BOOL swapped;

            if (!w || w.isHidden) continue;
            if (w.windowLevel > 1000.0) continue;
            b = w.bounds;
            if (b.size.width < 100.0 || b.size.height < 100.0) continue;

            swapped = (b.size.width > sb.size.height - 3.0 && b.size.width < sb.size.height + 3.0 &&
                       b.size.height > sb.size.width - 3.0 && b.size.height < sb.size.width + 3.0);
            if (swapped) continue;

            area = b.size.width * b.size.height;
            if (area <= baseArea * 1.02) continue;

            if (area > bestArea) {
                bestArea = area;
                best = CGRectMake(0, 0, b.size.width, b.size.height);
            }
        }
    } @catch (NSException *e) {}

    if (!CGRectIsNull(best)) return best;
    return sb;
}

static CGRect ACOverlayVisibleRect(UIWindow *win)
{
    CGRect r = win ? win.bounds : ACScreenBounds();
    CGRect s = [UIScreen mainScreen].bounds;

    if (r.size.width < 1.0 || r.size.height < 1.0) r = s;
    if (s.size.width > 60.0 && s.size.height > 60.0) {
        CGRect x = CGRectIntersection(r, s);

        if (!CGRectIsNull(x) && x.size.width > 60.0 && x.size.height > 60.0) r = x;
        else r = s;
    }
    return r;
}

static BOOL gScreenGuard = NO;
static BOOL gBallHidden = NO;

static CGRect gPickInitRect;
static BOOL gPickHasInit = NO;

/* 识图浮卡拖过的位置：换步骤、重建卡片之后还落回原处 */
static CGPoint gFindCardOff = {0.0, 0.0};
static BOOL gFindCardMoved = NO;
static CGPoint gFindCardBase = {0.0, 0.0};
static BOOL gFindCardLoaded = NO;
static CGFloat gFindCardScale = 1.0;
static BOOL gFindCardScaleLoaded = NO;

static CGRect gPickLimitRect;
static BOOL gPickHasLimit = NO;

static CGRect ACClampRectToLimit(CGRect r, CGRect lim, BOOL has)
{
    if (!has) return r;

    if (r.size.width > lim.size.width) r.size.width = lim.size.width;
    if (r.size.height > lim.size.height) r.size.height = lim.size.height;
    if (r.origin.x < lim.origin.x) r.origin.x = lim.origin.x;
    if (r.origin.y < lim.origin.y) r.origin.y = lim.origin.y;
    if (CGRectGetMaxX(r) > CGRectGetMaxX(lim)) r.origin.x = CGRectGetMaxX(lim) - r.size.width;
    if (CGRectGetMaxY(r) > CGRectGetMaxY(lim)) r.origin.y = CGRectGetMaxY(lim) - r.size.height;
    if (r.origin.x < lim.origin.x) r.origin.x = lim.origin.x;
    if (r.origin.y < lim.origin.y) r.origin.y = lim.origin.y;

    return r;
}

static CGSize gLastUISize = {0, 0};

static NSMutableSet *gOpenSteps = nil;

static NSString *ACFoldKey(id step)
{
    if (!step) return nil;
    return [NSString stringWithFormat:@"%p", step];
}

static BOOL ACFolded(id step)
{
    NSString *k = ACFoldKey(step);

    if (!k) return YES;
    if (!gOpenSteps) return YES;
    return ![gOpenSteps containsObject:k];
}

static void ACToggleFold(id step)
{
    NSString *k = ACFoldKey(step);

    if (!k) return;
    if (!gOpenSteps) gOpenSteps = [[NSMutableSet alloc] init];
    if ([gOpenSteps containsObject:k]) [gOpenSteps removeObject:k];
    else [gOpenSteps addObject:k];
}

static CGPoint ACScalePointForStep(NSDictionary *step, CGPoint p)
{
    CGRect sb = ACScreenBounds();
    CGSize base = ACBaseSizeForStep(step, NULL);

    if (base.width < 1.0 || base.height < 1.0) return p;
    if (fabs(base.width - sb.size.width) < 0.5 && fabs(base.height - sb.size.height) < 0.5) return p;

    return CGPointMake(p.x * sb.size.width / base.width,
                       p.y * sb.size.height / base.height);
}

static CGFloat ACTemplateScaleForStep(NSDictionary *step)
{
    CGRect sb = ACScreenBounds();
    CGFloat baseScale = 3.0;
    CGSize base = ACBaseSizeForStep(step, &baseScale);
    CGFloat nowScale = ACShotScale();
    CGFloat f;

    if (base.width < 1.0) return 1.0;

    {
        /* 模板像素是按「拍它的那次截图比例」存的：新模板 2x，老模板 3x。
           拿模板自己的比例换算，不能拿屏幕比例顶替 */
        double tsc = [step[@"tscale"] doubleValue];

        if (tsc > 0.5) baseScale = tsc;
    }

    f = (sb.size.width / base.width) * (nowScale / (baseScale > 0.5 ? baseScale : 2.0));
    if (f < 0.25) f = 0.25;
    if (f > 4.0) f = 4.0;
    if (fabs(f - 1.0) < 0.02) return 1.0;
    return f;
}

static UIImage *ACScaleImage(UIImage *img, CGFloat f)
{
    CGSize sz;
    UIImage *out;
    CGRect r;

    if (!img || f <= 0.0) return img;
    if (fabs(f - 1.0) < 0.02) return img;

    sz = CGSizeMake(MAX(2.0, img.size.width * f), MAX(2.0, img.size.height * f));
    if (sz.width > 1200.0 || sz.height > 1200.0) return img;

    UIGraphicsBeginImageContextWithOptions(sz, NO, 1.0);
    r = CGRectMake(0, 0, sz.width, sz.height);
    [img drawInRect:r];
    out = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();

    return out ? out : img;
}

static UIImage *ACSnapshot(void)
{
    UIWindow *key = ACKeyWindow();
    CGRect r;
    BOOL ok;
    UIImage *img;

    if (!key) return nil;
    r = key.bounds;
    if (r.size.width < 1.0 || r.size.height < 1.0) return nil;

    UIGraphicsBeginImageContextWithOptions(r.size, NO, ACShotScale());
    ok = [key drawViewHierarchyInRect:r afterScreenUpdates:NO];
    img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return ok ? img : nil;
}

static UIImage *ACSnapshotRegion(CGRect want)
{
    UIWindow *key = ACKeyWindow();
    CGRect bounds;
    CGFloat s = ACShotScale();
    CGFloat x, y, w, h;
    UIImage *img;

    if (!key) return nil;

    bounds = key.bounds;
    want = CGRectIntersection(want, bounds);
    if (want.size.width < 4.0 || want.size.height < 4.0) return nil;

    x = floor(want.origin.x);
    y = floor(want.origin.y);
    w = ceil(CGRectGetMaxX(want)) - x;
    h = ceil(CGRectGetMaxY(want)) - y;
    if (w < 4.0 || h < 4.0) return nil;

    UIGraphicsBeginImageContextWithOptions(CGSizeMake(w, h), NO, s);
    {
        CGContextRef ctx = UIGraphicsGetCurrentContext();

        if (ctx) {
            CGContextTranslateCTM(ctx, -x, -y);
            [key drawViewHierarchyInRect:bounds afterScreenUpdates:NO];
        }
    }
    img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();

    return img;
}

static UIImage *ACSnapshotRegionSync(CGRect want)
{
    __block UIImage *img = nil;
    dispatch_semaphore_t sem;

    if ([NSThread isMainThread]) return ACSnapshotRegion(want);

    sem = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_main_queue(), ^{
        img = ACSnapshotRegion(want);
        dispatch_semaphore_signal(sem);
    });

    if (dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW,
                                                   (int64_t)(600 * NSEC_PER_MSEC))) != 0) {
        return nil;
    }
    return img;
}

static CGRect ACStepRegion(NSDictionary *step, BOOL *hasRegion)
{
    CGRect r = CGRectMake([step[@"rx"] doubleValue], [step[@"ry"] doubleValue],
                          [step[@"rw"] doubleValue], [step[@"rh"] doubleValue]);

    if (hasRegion) *hasRegion = NO;
    if (![step[@"regional"] boolValue]) return CGRectZero;
    if (r.size.width < 3 || r.size.height < 3) return CGRectZero;

    r = CGRectIntersection(r, ACScreenBounds());
    if (r.size.width < 3 || r.size.height < 3) return CGRectZero;
    if (hasRegion) *hasRegion = YES;

    return r;
}

/* 识字卡预览用的整屏截图缓存：
   切「全屏 / 区域」时只是换裁剪范围，没必要重新截屏。
   重新截屏会让下层 App（尤其游戏）的画面闪黑一下，所以 3 秒内直接复用。 */
static UIImage *ACSnapshotSync(void);

static UIImage *gReadShotCache = nil;
static NSTimeInterval gReadShotTime = 0.0;

static void ACReadShotClear(void)
{
    gReadShotCache = nil;
    gReadShotTime = 0.0;
}

static UIImage *ACReadShotFull(BOOL forceFresh)
{
    NSTimeInterval now = CFAbsoluteTimeGetCurrent();

    UIImage *img;

    if (!forceFresh && gReadShotCache && (now - gReadShotTime) < 3.0) return gReadShotCache;

    img = ACSnapshotSync();
    if (img) {
        gReadShotCache = img;
        gReadShotTime = CFAbsoluteTimeGetCurrent();
        return img;
    }

    /* 这一帧没截到：1.5 秒内的旧图还能用，再旧就不点了，免得照旧坐标乱点 */
    if (gReadShotCache && (now - gReadShotTime) < 1.5) return gReadShotCache;
    return nil;
}

/* 从整屏图里按窗口坐标裁一块出来，比例按图实际尺寸算，别写死 3x */
static UIImage *ACReadShotCrop(UIImage *src, CGRect rect, CGRect winBounds)
{
    CGImageRef cg;
    CGImageRef part;
    CGRect px;
    UIImage *out;
    CGFloat sc;

    if (!src || rect.size.width < 3.0 || rect.size.height < 3.0) return nil;
    cg = src.CGImage;
    if (!cg) return nil;

    sc = (winBounds.size.width > 1.0) ? (src.size.width / winBounds.size.width) : 1.0;
    if (sc <= 0.01) sc = 1.0;

    px = CGRectMake(floor(rect.origin.x * sc), floor(rect.origin.y * sc),
                    ceil(rect.size.width * sc), ceil(rect.size.height * sc));
    px = CGRectIntersection(px, CGRectMake(0, 0, CGImageGetWidth(cg), CGImageGetHeight(cg)));
    if (px.size.width < 1.0 || px.size.height < 1.0) return nil;

    part = CGImageCreateWithImageInRect(cg, px);
    if (!part) return nil;

    out = [UIImage imageWithCGImage:part scale:sc orientation:UIImageOrientationUp];
    CGImageRelease(part);
    return out;
}

/* 截图本来用 dispatch_sync 死等主线程，主线程一旦被下层 App 的渲染卡住
   （游戏、WebKit 常见），整个脚本循环就跟着停，表现成「点一下就再也不动」。
   现在改成异步 + 超时：拿不到就返回 nil，让调用方退回上一张图，循环绝不卡死。 */
static UIImage *ACSnapshotSync(void)
{
    __block UIImage *img = nil;
    dispatch_semaphore_t sem;

    if ([NSThread isMainThread]) return ACSnapshot();

    sem = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_main_queue(), ^{
        img = ACSnapshot();
        dispatch_semaphore_signal(sem);
    });

    if (dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW,
                                                   (int64_t)(600 * NSEC_PER_MSEC))) != 0) {
        return nil;
    }
    return img;
}

/* 灰度缓冲按线程复用：识图/识字每帧都要一块 3MB 上下，别每次都 calloc + memset。
 * 调用方不要再 free，缓冲归这层管，下次同一线程直接接着用。 */
static __thread uint8_t *tGrayPool = NULL;
static __thread size_t tGrayPoolCap = 0;

static uint8_t *ACGrayBuffer(UIImage *img, int *outW, int *outH)
{
    CGImageRef cg;
    int w, h;
    uint8_t *buf;
    size_t need;
    CGColorSpaceRef cs;
    CGContextRef ctx;

    if (!img) return NULL;
    cg = img.CGImage;
    if (!cg) return NULL;

    w = (int)CGImageGetWidth(cg);
    h = (int)CGImageGetHeight(cg);
    if (w <= 0 || h <= 0) return NULL;

    need = (size_t)w * (size_t)h;
    if (need > tGrayPoolCap) {
        uint8_t *nb = (uint8_t *)realloc(tGrayPool, need);

        if (!nb) return NULL;
        tGrayPool = nb;
        tGrayPoolCap = need;
    }
    buf = tGrayPool;
    if (!buf) return NULL;

    cs = CGColorSpaceCreateDeviceGray();
    ctx = CGBitmapContextCreate(buf, (size_t)w, (size_t)h, 8, (size_t)w, cs, kCGImageAlphaNone);
    if (!ctx) {
        CGColorSpaceRelease(cs);
        return NULL;
    }
    CGContextSetGrayFillColor(ctx, 1.0, 1.0);
    CGContextFillRect(ctx, CGRectMake(0, 0, w, h));
    CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), cg);
    CGContextRelease(ctx);
    CGColorSpaceRelease(cs);

    *outW = w;
    *outH = h;
    return buf;
}

static NSString *ACDir(void)
{
    NSString *docs = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    NSString *dir = [docs stringByAppendingPathComponent:@"AutoClicker"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                             withIntermediateDirectories:YES
                                              attributes:nil
                                                   error:NULL];
    return dir;
}

static NSString *ACScriptPath(void)
{
    return [ACDir() stringByAppendingPathComponent:@"script.plist"];
}

static BOOL ACSetKey(id obj, NSString *key, id value)
{
    @try {
        [obj setValue:value forKey:key];
        return YES;
    } @catch (NSException *e) {
        return NO;
    }
}

static void ACNotify(NSString *msg)
{
    static NSString *lastMsg = nil;
    static CFAbsoluteTime lastAt = 0.0;
    CFAbsoluteTime now;
    __weak id ui = gUI;

    if (!msg) return;
    /* 同一条字反复发没意义，120ms 内直接吞掉，少打主线程 */
    now = CFAbsoluteTimeGetCurrent();
    if (lastMsg && [lastMsg isEqualToString:msg] && now - lastAt < 0.12) return;
    lastMsg = msg;
    lastAt = now;
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([ui respondsToSelector:@selector(setHUD:)]) {
            [ui performSelector:@selector(setHUD:) withObject:msg];
        }
    });
}

static void ACShowBadgeDur(NSString *text, double dur)
{
    __weak id ui = gUI;
    if (!text) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([ui respondsToSelector:@selector(showBadgeDurInfo:)]) {
            [ui performSelector:@selector(showBadgeDurInfo:)
                     withObject:@[text, @(dur)]];
        }
    });
}

static NSString *ACDurText(double d)
{
    if (d <= 0) return @"常显";
    if (d == (double)(long)d) return [NSString stringWithFormat:@"%ld 秒", (long)d];
    return [NSString stringWithFormat:@"%.1f 秒", d];
}

#pragma mark - 点击注入（免越狱可行通道）

static SEL ACSelOf(NSString *s)
{
    return NSSelectorFromString(s);
}

static BOOL ACResp(id o, SEL s)
{
    return (o != nil && [o respondsToSelector:s]);
}

static BOOL gTapDebug = NO;        /* 每次点击后在 HUD 显示命中结果，排障用 */
static void (^gTapHUDBlock)(NSString *) = nil;
static NSArray *gReadMarks = nil;      /* 识字预览最近一次命中的框，图片像素坐标，放大用 */
static NSString *gTapLastInfo = nil;   /* 最近一次点击走了哪条通道，测试面板用 */
static NSString *gTapLastHit = nil;    /* 最近一次点击命中的视图类名 */
static UIView *gTapPickView = nil;     /* 测试点击：截获"点哪测哪"的那一下 */

static void ACTapDebugShow(NSString *info)
{
    if (!info) return;

    gTapLastInfo = info;
    if (!gTapDebug) return;
    if (gTapHUDBlock) {
        @try { gTapHUDBlock(info); } @catch (NSException *e) { }
    }
}

static void ACTouchCallID(id o, NSString *name, id arg)
{
    SEL s;

    if (!o) return;
    s = ACSelOf(name);
    if (!ACResp(o, s)) return;
    @try { ((void (*)(id, SEL, id))objc_msgSend)(o, s, arg); } @catch (NSException *e) { }
}

static void ACTouchCallBool(id o, NSString *name, BOOL arg)
{
    SEL s;

    if (!o) return;
    s = ACSelOf(name);
    if (!ACResp(o, s)) return;
    @try { ((void (*)(id, SEL, BOOL))objc_msgSend)(o, s, arg); } @catch (NSException *e) { }
}

static void ACTouchCallU32(id o, NSString *name, unsigned int arg)
{
    SEL s;

    if (!o) return;
    s = ACSelOf(name);
    if (!ACResp(o, s)) return;
    @try { ((void (*)(id, SEL, unsigned int))objc_msgSend)(o, s, arg); } @catch (NSException *e) { }
}

/* 合成触摸必须把内部字段补齐：pathIndex / pathIdentity / isFirstTouchForView
   缺任何一项，UIKit 会在派发阶段把它当成非法触摸直接丢掉（表现为点了没反应）。 */
static UITouch *ACTouchNew(UIWindow *win, UIView *view, CGPoint p)
{
    static BOOL canInitInView = NO;
    static BOOL checked = NO;
    UITouch *t = nil;
    NSValue *loc = [NSValue valueWithCGPoint:p];

    if (!checked) {
        checked = YES;
        canInitInView = [UITouch instancesRespondToSelector:ACSelOf(@"initInView:")];
    }
    if (canInitInView) {
        @try {
            t = ((id (*)(id, SEL, id))objc_msgSend)([UITouch alloc], ACSelOf(@"initInView:"), view);
        } @catch (NSException *e) { t = nil; }
    }
    if (!t) t = [[UITouch alloc] init];

    ACSetKey(t, @"window", win);
    ACSetKey(t, @"view", view);
    ACSetKey(t, @"gestureView", view);
    ACSetKey(t, @"locationInWindow", loc);
    ACSetKey(t, @"previousLocationInWindow", loc);
    ACSetKey(t, @"tapCount", @(1));
    ACSetKey(t, @"timestamp", @([NSProcessInfo processInfo].systemUptime));
    ACSetKey(t, @"pathIndex", @(1));
    ACSetKey(t, @"pathIdentity", @(1));
    ACSetKey(t, @"isFirstTouchForView", @(YES));
    ACSetKey(t, @"force", @(0.0));
    ACSetKey(t, @"maximumPossibleForce", @(1.0));
    ACSetKey(t, @"edgeType", @(0));

    ACTouchCallID(t, @"_setWindow:", win);
    ACTouchCallID(t, @"_setView:", view);
    ACTouchCallBool(t, @"_setIsFirstTouchForView:", YES);
    ACTouchCallU32(t, @"_setPathIndex:", 1);
    ACTouchCallU32(t, @"_setPathIdentity:", 1);
    {
        SEL s = ACSelOf(@"_setLocationInWindow:resetPrevious:");

        if (ACResp(t, s)) {
            @try {
                ((void (*)(id, SEL, CGPoint, BOOL))objc_msgSend)(t, s, p, YES);
            } @catch (NSException *e) { }
        }
    }
    return t;
}

static void ACTouchSetPhase(UITouch *t, UITouchPhase ph, CGPoint p)
{
    NSValue *loc = [NSValue valueWithCGPoint:p];

    if (!t) return;
    ACSetKey(t, @"phase", @(ph));
    ACSetKey(t, @"tapCount", @(1));
    ACSetKey(t, @"timestamp", @([NSProcessInfo processInfo].systemUptime));
    if (ph == UITouchPhaseBegan) {
        ACSetKey(t, @"previousLocationInWindow", loc);
    }
    ACSetKey(t, @"locationInWindow", loc);

    {
        SEL s = ACSelOf(@"_setPhase:");

        if (ACResp(t, s)) {
            @try { ((void (*)(id, SEL, long long))objc_msgSend)(t, s, (long long)ph); } @catch (NSException *e) { }
        }
    }
    {
        SEL s = ACSelOf(@"_setTimestamp:");

        if (ACResp(t, s)) {
            @try {
                ((void (*)(id, SEL, double))objc_msgSend)(t, s, [NSProcessInfo processInfo].systemUptime);
            } @catch (NSException *e) { }
        }
    }
    {
        SEL s = ACSelOf(@"_setLocationInWindow:resetPrevious:");

        if (ACResp(t, s)) {
            @try {
                ((void (*)(id, SEL, CGPoint, BOOL))objc_msgSend)(t, s, p, (ph == UITouchPhaseBegan));
            } @catch (NSException *e) { }
        }
    }
}

static UIEvent *ACTouchEventNew(void)
{
    UIApplication *app = [UIApplication sharedApplication];
    SEL s = ACSelOf(@"_touchesEvent");
    UIEvent *ev = nil;

    if (app && [app respondsToSelector:s]) {
        @try { ev = ((id (*)(id, SEL))objc_msgSend)(app, s); } @catch (NSException *e) { ev = nil; }
    }
    if (![ev isKindOfClass:[UIEvent class]]) ev = [[UIEvent alloc] init];
    ACSetKey(ev, @"timestamp", @([NSProcessInfo processInfo].systemUptime));
    return ev;
}

static void ACTouchEventAdd(UIEvent *ev, UITouch *t)
{
    SEL s = ACSelOf(@"_addTouch:forDelayedDelivery:");
    NSSet *set = [NSSet setWithObject:t];

    if (!ev || !t) return;
    if ([ev respondsToSelector:s]) {
        @try { ((void (*)(id, SEL, id, BOOL))objc_msgSend)(ev, s, t, NO); } @catch (NSException *e) { }
    }
    ACSetKey(ev, @"touches", set);
    ACSetKey(ev, @"_touches", set);
}

/* 按真实顺序投递：先走 UIApplication（真机事件也是这条），再退到窗口私有派发 */
static BOOL ACTouchDeliver(UIEvent *ev, UIWindow *win, UIView *hit, NSSet *set, BOOL began)
{
    UIApplication *app = [UIApplication sharedApplication];
    SEL sSend = ACSelOf(@"_sendTouchesForEvent:");

    if (ev && win) ACSetKey(ev, @"hitTestWindow", win);

    if (app && ev) {
        @try { [app sendEvent:ev]; return YES; } @catch (NSException *e) { }
    }
    if (win && ev && [win respondsToSelector:sSend]) {
        @try { ((void (*)(id, SEL, id))objc_msgSend)(win, sSend, ev); return YES; } @catch (NSException *e) { }
    }
    if (win && ev) {
        @try { [win sendEvent:ev]; return YES; } @catch (NSException *e) { }
    }
    if (hit) {
        @try {
            if (began) [hit touchesBegan:set withEvent:ev];
            else [hit touchesEnded:set withEvent:ev];
            return YES;
        } @catch (NSException *e) { }
    }
    return NO;
}

static NSArray *ACGestureStates(UIView *hit)
{
    NSMutableArray *a = [NSMutableArray array];

    for (UIView *v = hit; v; v = v.superview) {
        for (UIGestureRecognizer *g in v.gestureRecognizers) {
            if (!g) continue;
            [a addObject:@((NSInteger)g.state)];
        }
    }
    return a;
}

/* 判断这次合成触摸有没有真的进到 App 的响应链：
   控件被按下（highlighted）或手势状态变了，就说明管线是通的。 */
static BOOL ACTouchAccepted(UIView *hit, UIControl *ctrl, NSArray *before)
{
    NSArray *after;
    NSUInteger i, n;

    if (ctrl && ctrl.highlighted) return YES;

    after = ACGestureStates(hit);
    if (after.count != before.count) return YES;
    for (i = 0, n = after.count; i < n; i++) {
        if (![after[(NSUInteger)i] isEqual:before[(NSUInteger)i]]) return YES;
    }
    return NO;
}

/* 列表兜底：触摸管线进不去时，直接叫列表代理选中这一行 */
static void ACCellSelect(UIView *hit)
{
    UIView *v;
    UITableViewCell *tcell = nil;
    UITableView *tv = nil;
    UICollectionViewCell *ccell = nil;
    UICollectionView *cv = nil;
    NSIndexPath *ip;

    for (v = hit; v; v = v.superview) {
        if (!tcell && [v isKindOfClass:[UITableViewCell class]]) tcell = (UITableViewCell *)v;
        if (!ccell && [v isKindOfClass:[UICollectionViewCell class]]) ccell = (UICollectionViewCell *)v;
    }

    if (tcell) {
        for (v = tcell.superview; v; v = v.superview) {
            if ([v isKindOfClass:[UITableView class]]) { tv = (UITableView *)v; break; }
        }
        if (tv) {
            ip = [tv indexPathForCell:tcell];
            if (ip) {
                @try {
                    id del = tv.delegate;
                    SEL s = ACSelOf(@"tableView:didSelectRowAtIndexPath:");

                    if (del && [del respondsToSelector:s]) {
                        ((void (*)(id, SEL, id, id))objc_msgSend)(del, s, tv, ip);
                    }
                    [tv deselectRowAtIndexPath:ip animated:NO];
                } @catch (NSException *e) { }
                return;
            }
        }
    }

    if (ccell) {
        for (v = ccell.superview; v; v = v.superview) {
            if ([v isKindOfClass:[UICollectionView class]]) { cv = (UICollectionView *)v; break; }
        }
        if (cv) {
            ip = [cv indexPathForCell:ccell];
            if (ip) {
                @try {
                    id del = cv.delegate;
                    SEL s = ACSelOf(@"collectionView:didSelectItemAtIndexPath:");

                    if (del && [del respondsToSelector:s]) {
                        ((void (*)(id, SEL, id, id))objc_msgSend)(del, s, cv, ip);
                    }
                    [cv deselectItemAtIndexPath:ip animated:NO];
                } @catch (NSException *e) { }
                return;
            }
        }

        /* SwiftUI 的列表没有 delegate，只能靠无障碍激活 */
        {
            SEL act = NSSelectorFromString(@"accessibilityActivate");

            @try {
                if ([ccell respondsToSelector:act]) {
                    ((BOOL (*)(id, SEL))objc_msgSend)(ccell, act);
                }
            } @catch (NSException *e) { }
        }
    }
}

/* SwiftUI / 自绘界面：合成触摸进不去，就直接激活这个位置上的无障碍元素，
   SwiftUI 的按钮、列表行基本都实现了 accessibilityActivate，这条路不依赖事件管线 */
static BOOL ACAXActivateAt(CGPoint p, UIWindow *win)
{
    NSMutableArray *stack = [NSMutableArray array];
    id found = nil;
    NSInteger guard = 0;

    if (win) [stack addObject:win];

    while (stack.count > 0 && !found && guard < 4000) {
        UIView *v = [stack lastObject];
        NSInteger n, i;

        [stack removeLastObject];
        guard++;

        if (!v || v.hidden || v.alpha < 0.02) continue;

        @try {
            n = [v accessibilityElementCount];
        } @catch (NSException *e) { n = 0; }

        if (n > 0 && n < 400) {
            for (i = 0; i < n; i++) {
                id e = nil;
                CGRect f;

                @try { e = [v accessibilityElementAtIndex:i]; } @catch (NSException *e) { e = nil; }
                if (!e) continue;

                @try { f = [e accessibilityFrame]; }
                @catch (NSException *e) { f = CGRectZero; }

                if (f.size.width > 0.0 && f.size.height > 0.0 &&
                    CGRectContainsPoint(f, p)) {
                    found = e;
                    break;
                }
                if ([e isKindOfClass:[UIView class]]) [stack addObject:e];
            }
        }

        for (UIView *sv in v.subviews) [stack addObject:sv];
    }

    if (!found) return NO;

    {
        SEL act = NSSelectorFromString(@"accessibilityActivate");

        if (![found respondsToSelector:act]) return NO;

        @try {
            return ((BOOL (*)(id, SEL))objc_msgSend)(found, act);
        } @catch (NSException *e) { return NO; }
    }
}

/* 直接叫醒命中链上的点按手势（管线进不去时兜底，比如 SwiftUI / 自绘视图） */
static void ACFireTapGestures(UIView *hit)
{
    Class grc = [UIGestureRecognizer class];
    Ivar iv = class_getInstanceVariable(grc, "_targets");
    UIView *v;

    if (!iv) return;

    for (v = hit; v; v = v.superview) {
        for (UIGestureRecognizer *g in v.gestureRecognizers) {
            NSArray *arr;

            if (![g isKindOfClass:[UITapGestureRecognizer class]]) continue;
            if (!g.isEnabled || g.state != UIGestureRecognizerStatePossible) continue;

            arr = object_getIvar(g, iv);
            if (![arr isKindOfClass:[NSArray class]]) continue;

            for (id pair in arr) {
                id tgt = nil;
                id act = nil;
                SEL sel = NULL;

                @try {
                    tgt = [pair valueForKey:@"target"];
                    act = [pair valueForKey:@"action"];
                } @catch (NSException *e) { continue; }

                if ([act isKindOfClass:[NSString class]]) sel = NSSelectorFromString(act);
                else if ([act isKindOfClass:[NSValue class]]) sel = (SEL)[act pointerValue];
                if (!sel || !tgt || ![tgt respondsToSelector:sel]) continue;

                @try { ((void (*)(id, SEL, id))objc_msgSend)(tgt, sel, g); } @catch (NSException *e) { }
            }
        }
    }
}

/* 一条合成触摸的完整按下-抬起。回执 stage：0 管线没反应 / 1 管线通 / 2 控件直发 */
static void ACUIKitTap(UIWindow *win, UIView *hit, CGPoint p, int hold, BOOL allowDirect,
                       void (^done)(NSInteger stage))
{
    UITouch *t;
    UIEvent *ev;
    NSSet *set;
    UIControl *ctrl = nil;
    NSArray *before;
    BOOL pipeOK = NO;

    if (!done) done = ^(NSInteger st) { (void)st; };
    if (hold < 20) hold = 20;
    if (hold > 600) hold = 600;

    for (UIView *v = hit; v; v = v.superview) {
        if ([v isKindOfClass:[UIControl class]]) { ctrl = (UIControl *)v; break; }
    }

    if (!win || !hit) {
        if (allowDirect && ctrl && ctrl.allTargets.count > 0) {
            @try { [ctrl sendActionsForControlEvents:UIControlEventTouchUpInside]; } @catch (NSException *e) { }
            done(2);
            return;
        }
        done(0);
        return;
    }

    t = ACTouchNew(win, hit, p);
    ev = ACTouchEventNew();
    set = [NSSet setWithObject:t];
    before = ACGestureStates(hit);

    if (t) {
        ACTouchSetPhase(t, UITouchPhaseBegan, p);
        ACTouchEventAdd(ev, t);
        ACTouchDeliver(ev, win, hit, set, YES);
        pipeOK = ACTouchAccepted(hit, ctrl, before);
    }

    if (!pipeOK && allowDirect) {
        if (ctrl && ctrl.enabled && ctrl.allTargets.count > 0) {
            ACTapDebugShow([NSString stringWithFormat:@"点击：控件直发 %@", NSStringFromClass([ctrl class])]);
            @try { [ctrl sendActionsForControlEvents:UIControlEventTouchUpInside]; } @catch (NSException *e) { }
            done(2);
            return;
        }
        ACTapDebugShow([NSString stringWithFormat:@"点击：直喂 %@", NSStringFromClass([hit class])]);
        if (t) {
            @try { [hit touchesBegan:set withEvent:ev]; } @catch (NSException *e) { }
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)hold * NSEC_PER_MSEC),
                       dispatch_get_main_queue(), ^{
            if (t) {
                ACTouchSetPhase(t, UITouchPhaseEnded, p);
                ACTouchEventAdd(ev, t);
                @try { [hit touchesEnded:set withEvent:ev]; } @catch (NSException *e) { }
            }
            ACFireTapGestures(hit);
            ACCellSelect(hit);
            done(2);
        });
        return;
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)hold * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
        if (t) {
            ACTouchSetPhase(t, UITouchPhaseEnded, p);
            ACTouchEventAdd(ev, t);
            ACTouchDeliver(ev, win, hit, set, NO);
        }
        if (pipeOK) {
            ACTapDebugShow([NSString stringWithFormat:@"点击：管线通 %@", NSStringFromClass([hit class])]);
            done(1);
        } else {
            ACTapDebugShow([NSString stringWithFormat:@"点击：管线没反应 %@", NSStringFromClass([hit class])]);
            done(0);
        }
    });
}

/* ===================== 点击引擎：UIKit 注入 / 系统 HID 注入可切换 =====================
   部分注入环境（TrollStore / 全能签）里 UIEvent 投递会被系统丢掉，
   这类机器可切到系统 HID 通道，由 IOHIDEventSystemClient 直接投递触点。 */

static NSInteger gClickMode = 0;   /* 0 = UIKit 注入，1 = 系统 HID */

typedef CFTypeRef (*ACHIDDigitizerFn)(CFAllocatorRef, uint64_t, uint32_t, uint32_t,
                                      uint32_t, uint32_t, uint32_t, double, double,
                                      double, double, double, uint8_t, uint8_t, uint32_t);
typedef CFTypeRef (*ACHIDFingerFn)(CFAllocatorRef, uint64_t, uint32_t, uint32_t,
                                   uint32_t, double, double, double, double,
                                   double, uint8_t, uint8_t, uint32_t);
typedef void (*ACHIDAppendFn)(CFTypeRef, CFTypeRef, uint32_t);
typedef void (*ACHIDDispatchFn)(void *, CFTypeRef);
typedef CFTypeRef (*ACHIDCreateTypeFn)(CFAllocatorRef, int, CFDictionaryRef);
typedef CFTypeRef (*ACHIDCreateFn)(CFAllocatorRef);
typedef void (*ACHIDScheduleFn)(void *, CFRunLoopRef, CFStringRef);

typedef struct {
    ACHIDDigitizerFn  digitizer;
    ACHIDFingerFn     finger;
    ACHIDAppendFn     append;
    ACHIDDispatchFn   dispatch;
    ACHIDCreateTypeFn clientType;
    ACHIDCreateFn     clientPlain;
    ACHIDScheduleFn   schedule;
} ACHIDApi;

static ACHIDApi *ACHIDApiGet(void)
{
    static ACHIDApi api;
    static BOOL tried = NO;
    static BOOL ok = NO;
    void *h;

    if (tried) return ok ? &api : NULL;
    tried = YES;
    memset(&api, 0, sizeof(api));

    h = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
    if (!h) h = dlopen("/System/Library/PrivateFrameworks/IOKit.framework/IOKit", RTLD_LAZY);

    api.digitizer   = (ACHIDDigitizerFn)dlsym(h ? h : RTLD_DEFAULT, "IOHIDEventCreateDigitizerEvent");
    api.finger      = (ACHIDFingerFn)dlsym(h ? h : RTLD_DEFAULT, "IOHIDEventCreateDigitizerFingerEvent");
    api.append      = (ACHIDAppendFn)dlsym(h ? h : RTLD_DEFAULT, "IOHIDEventAppendEvent");
    api.dispatch    = (ACHIDDispatchFn)dlsym(h ? h : RTLD_DEFAULT, "IOHIDEventSystemClientDispatchEvent");
    api.clientType  = (ACHIDCreateTypeFn)dlsym(h ? h : RTLD_DEFAULT, "IOHIDEventSystemClientCreateWithType");
    api.clientPlain = (ACHIDCreateFn)dlsym(h ? h : RTLD_DEFAULT, "IOHIDEventSystemClientCreate");
    api.schedule    = (ACHIDScheduleFn)dlsym(h ? h : RTLD_DEFAULT, "IOHIDEventSystemClientScheduleWithRunLoop");

    ok = (api.digitizer && api.finger && api.append && api.dispatch &&
          (api.clientType || api.clientPlain));
    return ok ? &api : NULL;
}

static void *ACHIDClient(void)
{
    static void *client = NULL;
    static BOOL tried = NO;
    ACHIDApi *api;

    if (tried) return client;
    tried = YES;

    api = ACHIDApiGet();
    if (!api) return NULL;

    if (api->clientType) client = (void *)api->clientType(kCFAllocatorDefault, 1, NULL);
    if (!client && api->clientPlain) client = (void *)api->clientPlain(kCFAllocatorDefault);

    if (client && api->schedule) {
        @try {
            api->schedule(client, CFRunLoopGetMain(), kCFRunLoopDefaultMode);
        } @catch (NSException *e) { }
    }
    return client;
}

static BOOL ACHIDReady(void)
{
    return (ACHIDClient() != NULL);
}

/* 接口建得起来不代表系统允许派发：普通签名缺私有权限，事件会被静默丢掉。
   这里直接读本进程的签名权限，再兜一个越狱路径判断，避免界面上报"可用"误导人。 */
static BOOL ACHIDAllowed(void)
{
    static BOOL checked = NO;
    static BOOL ok = NO;
    void *sec;
    CFTypeRef task = NULL;
    CFTypeRef val;

    if (checked) return ok;
    checked = YES;

    sec = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY);

    {
        typedef CFTypeRef (*ACSecTaskFn)(void *);
        typedef CFTypeRef (*ACSecCopyFn)(CFTypeRef, CFStringRef, CFErrorRef *);
        ACSecTaskFn mk = (ACSecTaskFn)dlsym(sec ? sec : RTLD_DEFAULT, "SecTaskCreateFromSelf");
        ACSecCopyFn cp = (ACSecCopyFn)dlsym(sec ? sec : RTLD_DEFAULT,
                                            "SecTaskCopyValueForEntitlement");

        if (mk && cp) {
            task = mk(NULL);
            if (task) {
                val = cp(task, CFSTR("com.apple.private.hid.client.event-dispatch"), NULL);
                if (val) { ok = YES; CFRelease(val); }

                if (!ok) {
                    val = cp(task, CFSTR("platform-application"), NULL);
                    if (val) { ok = YES; CFRelease(val); }
                }
                CFRelease(task);
            }
        }
    }

    if (!ok) {
        if (access("/var/jb", F_OK) == 0) ok = YES;
        else if (access("/usr/lib/libsubstrate.dylib", F_OK) == 0) ok = YES;
        else if (access("/usr/lib/libhooker.dylib", F_OK) == 0) ok = YES;
    }

    return ok;
}

static void ACHIDSendTouch(void *client, CGPoint p, BOOL down)
{
    ACHIDApi *api = ACHIDApiGet();
    CFTypeRef hand, fin;
    CGSize sz;
    uint64_t ts;
    uint32_t mask;
    double x, y;
    uint8_t on = down ? 1 : 0;

    if (!api || !client) return;

    sz = [UIScreen mainScreen].bounds.size;
    if (sz.width < 1.0 || sz.height < 1.0) return;

    x = p.x / sz.width;
    y = p.y / sz.height;
    if (x < 0.0) x = 0.0;
    if (x > 1.0) x = 1.0;
    if (y < 0.0) y = 0.0;
    if (y > 1.0) y = 1.0;

    mask = 7;                     /* Range | Touch | Position，抬手也要带，否则松手事件会被丢掉 */
    ts = mach_absolute_time();

    fin = api->finger(kCFAllocatorDefault, ts, 1, 1, mask, x, y, 0.0,
                      down ? 0.55 : 0.0, 0.0, on, on, 0);
    hand = api->digitizer(kCFAllocatorDefault, ts, 3, 0, 0, mask, 0, x, y, 0.0,
                          down ? 0.55 : 0.0, 0.0, on, on, 0);

    if (hand && fin) api->append(hand, fin, 0);
    if (hand) api->dispatch(client, hand);
    if (hand) CFRelease(hand);
    if (fin) CFRelease(fin);
}

static void ACHIDTap(CGPoint p, int holdMs, void (^done)(void))
{
    void *client = ACHIDClient();
    int hold = holdMs > 0 ? holdMs : 35;

    if (!done) done = ^{};
    if (!client) {
        done();
        return;
    }
    if (hold > 600) hold = 600;

    ACHIDSendTouch(client, p, YES);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)hold * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
        ACHIDSendTouch(client, p, NO);
        done();
    });
}

static void ACHIDSwipe(CGPoint from, CGPoint to, int durMs, void (^done)(void))
{
    void *client = ACHIDClient();
    int steps = 10;
    int i;
    double gap;

    if (!done) done = ^{};
    if (!client) {
        done();
        return;
    }
    if (durMs < 60) durMs = 60;
    if (durMs > 2000) durMs = 2000;

    gap = (double)durMs / (double)steps;

    ACHIDSendTouch(client, from, YES);

    for (i = 1; i <= steps; i++) {
        CGPoint p = CGPointMake(from.x + (to.x - from.x) * (double)i / (double)steps,
                                from.y + (to.y - from.y) * (double)i / (double)steps);
        BOOL last = (i == steps);

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(gap * (double)i * NSEC_PER_MSEC)),
                       dispatch_get_main_queue(), ^{
            ACHIDSendTouch(client, p, YES);
            if (last) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(30 * NSEC_PER_MSEC)),
                               dispatch_get_main_queue(), ^{
                    ACHIDSendTouch(client, p, NO);
                    done();
                });
            }
        });
    }
}

static void ACInjectTapNow(CGPoint p, int holdMs, void (^done)(void));
static void ACInjectTapAsync(CGPoint p, int holdMs, void (^done)(void));
static void ACInjectTapDefer(CGPoint p, int holdMs, int left, void (^done)(void));

static void ACInjectTapDefer(CGPoint p, int holdMs, int left, void (^done)(void))
{
    if (left <= 0 || !ACUserBusy()) {
        ACInjectTapNow(p, holdMs, done);
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(60 * NSEC_PER_MSEC)),
                   dispatch_get_main_queue(), ^{
        ACInjectTapDefer(p, holdMs, left - 1, done);
    });
}

static void ACInjectTapAsync(CGPoint p, int holdMs, void (^done)(void))
{
    if (!done) done = ^{};
    if (ACUserBusy()) {
        ACInjectTapDefer(p, holdMs, 8, done);
        return;
    }
    ACInjectTapNow(p, holdMs, done);
}

static void ACInjectTapNow(CGPoint p, int holdMs, void (^done)(void))
{
    UIWindow *win = nil;
    UIView *hit;

    /* 这一下是我们自己打的：别让手势回调把它记成用户触摸 */
    gLastInjectTime = CFAbsoluteTimeGetCurrent();
    ACInjectGuardHold(((double)(holdMs > 0 ? holdMs : 30) / 1000.0) + 0.30);
    UIView *v;
    UIControl *ctrl = nil;
    int hold = holdMs > 0 ? holdMs : 35;

    if (!done) done = ^{};
    if (hold > 600) hold = 600;

    gLastInjectTime = CFAbsoluteTimeGetCurrent();

    /* 只走系统 HID 通道 */
    if (gClickMode == 1 && ACHIDReady() && ACHIDAllowed()) {
        gTapLastInfo = @"点击：系统 HID 通道";
        ACHIDTap(p, hold, done);
        return;
    }

    hit = ACHitViewAt(p, &win);
    if (!win || !hit) {
        gTapLastHit = @"未匹配到视图";
        if (ACHIDReady() && ACHIDAllowed()) {
            gTapLastInfo = @"点击：系统 HID 通道";
            ACHIDTap(p, hold, done);
            return;
        }
        gTapLastInfo = @"点击：这条位置没有任何视图";
        done();
        return;
    }

    gTapLastHit = NSStringFromClass([hit class]);

    for (v = hit; v; v = v.superview) {
        if ([v isKindOfClass:[UIControl class]]) {
            ctrl = (UIControl *)v;
            break;
        }
    }

    /* 第一层：合成触摸走系统事件管线（原来能用的机器保持原样，不动） */
    ACUIKitTap(win, hit, p, hold, NO, ^(NSInteger stage) {
        if (stage != 0) {
            done();
            return;
        }

        /* 第二层：命中链上有按钮这类控件，就直接发控件事件，不依赖事件管线 */
        if (ctrl && ctrl.enabled && ctrl.allTargets.count > 0) {
            ACUIKitTap(win, hit, p, hold, YES, ^(NSInteger stage2) {
                (void)stage2;
                done();
            });
            return;
        }

        /* 第三层：SwiftUI / 自绘界面，直接激活这个位置上的无障碍元素 */
        if (ACAXActivateAt(p, win)) {
            ACTapDebugShow(@"点击：无障碍激活");
            done();
            return;
        }

        /* 第四层：系统 HID 通道（要有签名权限才真的能派发） */
        if (gClickMode != 2 && ACHIDReady() && ACHIDAllowed()) {
            gTapLastInfo = @"点击：UIKit 没通，改走 HID";
            ACTapDebugShow(gTapLastInfo);
            ACHIDTap(p, hold, done);
            return;
        }

        /* 第五层：直喂触摸 + 点按手势 + 单元格选中 */
        ACUIKitTap(win, hit, p, hold, YES, ^(NSInteger stage2) {
            (void)stage2;
            done();
        });
    });
}

static void ACInjectTapWait(CGPoint p, int holdMs)
{
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    double limitMs = (double)(holdMs > 0 ? holdMs : 35) + 3000.0;
    double waited = 0.0;

    dispatch_async(dispatch_get_main_queue(), ^{
        ACInjectTapAsync(p, holdMs, ^{ dispatch_semaphore_signal(sem); });
    });

    while (dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW,
                                                     (int64_t)(50 * NSEC_PER_MSEC))) != 0) {
        waited += 50.0;
        if (waited > limitMs) break;
    }
}

/* 识图命中后的点击：不等「用户手有没有离开」，算好坐标立刻点下去，
   否则这几十毫秒里用户一滑，就点到别的东西上了 */
static void ACDoClickNow(CGPoint p)
{
    dispatch_async(dispatch_get_main_queue(), ^{
        ACInjectTapNow(p, 30, ^{ });
    });
}

static BOOL gSwipeBusy = NO;   /* 一次只跑一条滑动，叠着发会互相抢手势，画面就会抖 */

/* 内容偏移兜底：带平滑动画，并把可能卡在“拖动中”的平移手势复位，避免下一次碰屏发抖 */
static void ACSwipeJump(UIScrollView *sv, CGPoint from, CGPoint to)
{
    CGPoint off, target;
    CGSize cs, bs;
    CGFloat maxX, maxY;
    UIPanGestureRecognizer *pan;

    if (!sv) return;

    /* 先停掉还在跑的减速/滚动动画，不然会跟系统滚动互相打架 */
    @try { [sv setContentOffset:sv.contentOffset animated:NO]; } @catch (NSException *e) { }

    off = sv.contentOffset;
    cs = sv.contentSize;
    bs = sv.bounds.size;
    target = CGPointMake(off.x - (to.x - from.x), off.y - (to.y - from.y));
    maxX = MAX(0.0, cs.width - bs.width);
    maxY = MAX(0.0, cs.height - bs.height);

    if (target.x < 0) target.x = 0;
    if (target.y < 0) target.y = 0;
    if (target.x > maxX) target.x = maxX;
    if (target.y > maxY) target.y = maxY;

    @try { [sv setContentOffset:target animated:YES]; } @catch (NSException *e) { }

    pan = sv.panGestureRecognizer;
    if (pan && pan.state != UIGestureRecognizerStatePossible) {
        @try {
            pan.enabled = NO;
            pan.enabled = YES;
        } @catch (NSException *e) { }
    }
}

static void ACInjectSwipeAsync(CGPoint from, CGPoint to, int durMs, void (^done)(void))
{
    /* 滑动也是我们打出来的，整段过程别记成用户触摸 */
    gLastInjectTime = CFAbsoluteTimeGetCurrent();
    ACInjectGuardHold(((double)(durMs > 0 ? durMs : 300) / 1000.0) + 0.30);

    UIWindow *win = nil;
    UIView *hit;
    UIScrollView *sv = nil;
    UITouch *t;
    UIEvent *ev;
    NSSet *set;
    int steps;
    double gapMs;
    CGPoint off0 = CGPointZero;
    __block BOOL finished = NO;
    void (^finish)(void);
    void (^fin)(void);

    if (!done) done = ^{};
    if (gSwipeBusy) {
        done();
        return;
    }
    gSwipeBusy = YES;
    fin = ^{
        gSwipeBusy = NO;
        done();
    };

    hit = ACHitViewAt(from, &win);
    if (!win || !hit) {
        fin();
        return;
    }

    if (durMs < 30) durMs = 30;
    if (durMs > 3000) durMs = 3000;

    for (UIView *v = hit; v; v = v.superview) {
        if ([v isKindOfClass:[UIScrollView class]]) {
            sv = (UIScrollView *)v;
            break;
        }
    }

    if (gClickMode == 1 && ACHIDReady()) {
        ACHIDSwipe(from, to, durMs, fin);
        return;
    }

    if (sv) off0 = sv.contentOffset;

    finish = ^{
        if (finished) return;
        finished = YES;

        if (sv) {
            CGFloat moved = fabs(sv.contentOffset.x - off0.x) + fabs(sv.contentOffset.y - off0.y);

            /* 管线没把内容挪动，才按偏移补一段平滑滚动 */
            if (moved < 2.0) ACSwipeJump(sv, from, to);
        }
        fin();
    };

    steps = durMs / 16;
    if (steps < 6) steps = 6;
    if (steps > 60) steps = 60;
    gapMs = (double)durMs / (double)steps;

    t = ACTouchNew(win, hit, from);
    if (!t) {
        finish();
        return;
    }
    ev = ACTouchEventNew();
    set = [NSSet setWithObject:t];

    /* 走系统事件管线，滚动视图自己的手势才真的跟手，也不会在系统里留下摸不到的“幽灵手指” */
    ACTouchSetPhase(t, UITouchPhaseBegan, from);
    ACTouchEventAdd(ev, t);
    ACTouchDeliver(ev, win, hit, set, YES);

    {
        __block void (^step)(int);

        step = ^(int i) {
            if (i > steps) {
                ACTouchSetPhase(t, UITouchPhaseEnded, to);
                ACTouchEventAdd(ev, t);
                ACTouchDeliver(ev, win, hit, set, NO);

                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(40 * NSEC_PER_MSEC)),
                               dispatch_get_main_queue(), ^{ finish(); });
                return;
            }

            {
                CGPoint q = CGPointMake(from.x + (to.x - from.x) * (double)i / (double)steps,
                                        from.y + (to.y - from.y) * (double)i / (double)steps);

                ACTouchSetPhase(t, UITouchPhaseMoved, q);
                ACTouchEventAdd(ev, t);
                ACTouchDeliver(ev, win, hit, set, NO);
            }

            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(gapMs * NSEC_PER_MSEC)),
                           dispatch_get_main_queue(), ^{ step(i + 1); });
        };

        dispatch_async(dispatch_get_main_queue(), ^{ step(1); });
    }
}

static BOOL ACWait(int ms)
{
    int left = ms;
    while (left > 0) {
        int slice;
        if (!gRunning) return NO;
        slice = left > 40 ? 40 : left;
        usleep((useconds_t)slice * 1000);
        left -= slice;
    }
    return gRunning;
}

#pragma mark - 脚本数据

static NSMutableDictionary *ACNewStep(NSString *type)
{
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    d[@"type"] = type;
    if ([type isEqualToString:@"find"]) {
        d[@"image"]  = @"";
        d[@"thresh"] = @(kDefaultThreshold);
        d[@"click"]  = @YES;
        d[@"ok"]     = [NSMutableArray array];
        d[@"fail"]   = [NSMutableArray array];
        d[@"regional"] = @NO;
        d[@"rx"] = @0;
        d[@"ry"] = @0;
        d[@"rw"] = @0;
        d[@"rh"] = @0;
        d[@"retry"]  = @(0);
        d[@"retryCnt"] = @(0);
        d[@"failOn"] = @YES;
    } else if ([type isEqualToString:@"swipe"]) {
        d[@"x1"] = @0;
        d[@"y1"] = @0;
        d[@"x2"] = @0;
        d[@"y2"] = @0;
        d[@"ms"] = @(300);
        d[@"times"] = @(1);
        d[@"note"] = @"";
    } else if ([type isEqualToString:@"tap"]) {
        d[@"x"] = @0;
        d[@"y"] = @0;
        d[@"note"] = @"";
        d[@"dur"] = @(30);
        d[@"times"] = @(1);
    } else if ([type isEqualToString:@"text"]) {
        d[@"text"] = @"提示";
        d[@"dur"]  = @(2.0);
    } else if ([type isEqualToString:@"read"]) {
        d[@"word"] = @"";
        d[@"mode"] = @(1);
        d[@"click"] = @YES;
        d[@"pick"] = @(1);
        d[@"thresh"] = @(0.85);
        d[@"ok"] = [NSMutableArray array];
        d[@"fail"] = [NSMutableArray array];
        d[@"failOn"] = @YES;
        d[@"regional"] = @NO;
        d[@"rx"] = @0;
        d[@"ry"] = @0;
        d[@"rw"] = @0;
        d[@"rh"] = @0;
        d[@"retry"] = @(0);
        d[@"retryCnt"] = @(0);
        d[@"note"] = @"";
    } else if ([type isEqualToString:@"wait"]) {
        d[@"ms"] = @(300);
    }
    return d;
}

static double ACWaitMS(NSDictionary *step)
{
    id ms = step[@"ms"];
    id dur = step[@"dur"];
    double v;

    if ([ms isKindOfClass:[NSNumber class]]) {
        v = [ms doubleValue];
    } else if ([dur isKindOfClass:[NSNumber class]]) {
        v = [dur doubleValue] * 1000.0;
    } else {
        v = 300.0;
    }

    if (v < 200.0) v = 200.0;
    if (v > 99999.0) v = 99999.0;
    return v;
}

/* 匹配阈值原样显示：输 0.855 就写 0.855，不做四舍五入凑两位 */
static NSString *ACThreshText(double v)
{
    double x = v * 100.0;

    if (fabs(x - floor(x + 0.5)) < 0.02) return [NSString stringWithFormat:@"%.2f", v];
    return [NSString stringWithFormat:@"%.3f", v];
}

static NSString *ACWaitText(double ms)
{
    double sec = ms / 1000.0;

    if (ms < 1000.0) return [NSString stringWithFormat:@"%.0f ms", ms];
    if (fabs(sec - floor(sec)) < 0.05) return [NSString stringWithFormat:@"%.0f 秒", sec];
    return [NSString stringWithFormat:@"%.2f 秒", sec];
}

static void ACMarkOrigin(NSMutableDictionary *step)
{
    CGRect sb = ACScreenBounds();
    step[@"sw"] = @(sb.size.width);
    step[@"sh"] = @(sb.size.height);
    step[@"sscale"] = @(ACScreenScale());
}

static id ACDeepMutable(id obj)
{
    if ([obj isKindOfClass:[NSDictionary class]]) {
        NSMutableDictionary *d = [NSMutableDictionary dictionary];
        for (id k in (NSDictionary *)obj) {
            d[k] = ACDeepMutable([(NSDictionary *)obj objectForKey:k]);
        }
        return d;
    }
    if ([obj isKindOfClass:[NSArray class]]) {
        NSMutableArray *a = [NSMutableArray array];
        for (id v in (NSArray *)obj) {
            [a addObject:ACDeepMutable(v)];
        }
        return a;
    }
    return obj;
}

static void ACSaveScript(void)
{
    if (!gScript) return;

    [gScript writeToFile:ACScriptPath() atomically:YES];
    [[NSUserDefaults standardUserDefaults] setObject:gScript forKey:@"AC_script_backup"];
}

static void ACLoadScript(void)
{
    id raw;
    NSMutableArray *out;

    if (gScript) return;

    raw = ACDeepMutable([NSArray arrayWithContentsOfFile:ACScriptPath()]);
    if (raw == nil) {

        id bk = [[NSUserDefaults standardUserDefaults] objectForKey:@"AC_script_backup"];
        if ([bk isKindOfClass:[NSArray class]]) {
            raw = ACDeepMutable(bk);
        }
    }
    out = [NSMutableArray array];

    if ([raw isKindOfClass:[NSArray class]]) {
        for (id item in (NSArray *)raw) {
            NSMutableDictionary *d;
            NSString *type;

            if (![item isKindOfClass:[NSMutableDictionary class]]) continue;
            d = (NSMutableDictionary *)item;
            type = d[@"type"];
            if (![type isKindOfClass:[NSString class]]) continue;

            if ([type isEqualToString:@"find"]) {
                if (![d[@"ok"] isKindOfClass:[NSMutableArray class]]) {
                    d[@"ok"] = [NSMutableArray array];
                }
                if (![d[@"fail"] isKindOfClass:[NSMutableArray class]]) {
                    d[@"fail"] = [NSMutableArray array];
                }
            }
            [out addObject:d];
        }
    }
    gScript = out;
}

#pragma mark - 执行引擎

static BOOL ACExecSteps(NSArray *steps, int depth);

static void ACExecTap(NSDictionary *step)
{
    CGPoint p = CGPointMake([step[@"x"] doubleValue], [step[@"y"] doubleValue]);
    NSInteger times = [step[@"times"] integerValue];
    double durMs = [step[@"dur"] doubleValue];
    int hold;

    p = ACScalePointForStep(step, p);

    if (times < 1) times = 1;
    if (times > 999) times = 999;
    if (durMs <= 0) durMs = 30;
    hold = (int)durMs;
    if (hold < 1) hold = 1;
    if (hold > 600) hold = 600;

    {
        NSInteger k;

        for (k = 0; k < times; k++) {
            if (!gRunning) return;

            ACInjectTapWait(p, hold);

            if (k + 1 < times && !ACWait(MAX(20, hold))) return;
        }
    }
}

static void ACExecSwipe(NSDictionary *step)
{
    CGPoint a = CGPointMake([step[@"x1"] doubleValue], [step[@"y1"] doubleValue]);
    CGPoint b = CGPointMake([step[@"x2"] doubleValue], [step[@"y2"] doubleValue]);
    double ms = step[@"ms"] ? [step[@"ms"] doubleValue] : 300.0;
    NSInteger times = step[@"times"] ? [step[@"times"] integerValue] : 1;
    NSInteger k;

    a = ACScalePointForStep(step, a);
    b = ACScalePointForStep(step, b);

    if (ms < 30) ms = 30;
    if (ms > 3000) ms = 3000;
    if (times < 1) times = 1;
    if (times > 99) times = 99;

    for (k = 0; k < times; k++) {
        if (!gRunning) return;

        if (times > 1) {
            ACNotify([NSString stringWithFormat:@"滑动 %ld/%ld", (long)(k + 1), (long)times]);
        }

        {
            dispatch_semaphore_t sem = dispatch_semaphore_create(0);
            double limitMs = ms + 3000.0;
            double waited = 0.0;

            dispatch_async(dispatch_get_main_queue(), ^{
                ACInjectSwipeAsync(a, b, (int)(ms + 0.5), ^{
                    dispatch_semaphore_signal(sem);
                });
            });

            while (dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW,
                                                              (int64_t)(50 * NSEC_PER_MSEC))) != 0) {
                waited += 50.0;
                if (waited > limitMs) break;
            }
        }

        if (k + 1 < times && !ACWait(100)) return;
    }

    if (times > 1) ACWait(150);
}

static NSMutableDictionary *gTemplateCache = nil;
static NSLock *gTemplateLock = nil;
static NSMutableDictionary *gTplGrayCache = nil;
static NSLock *gTplGrayLock = nil;

static NSLock *ACTemplateLock(void)
{
    static dispatch_once_t once;

    dispatch_once(&once, ^{ gTemplateLock = [[NSLock alloc] init]; });
    return gTemplateLock;
}

static NSLock *ACTplGrayLock(void)
{
    static dispatch_once_t once;

    dispatch_once(&once, ^{ gTplGrayLock = [[NSLock alloc] init]; });
    return gTplGrayLock;
}

static UIImage *ACTemplateCached(NSString *name)
{
    NSString *path;
    UIImage *img;

    if (![name isKindOfClass:[NSString class]] || name.length == 0) return nil;

    path = [ACDir() stringByAppendingPathComponent:name];

    [ACTemplateLock() lock];
    if (!gTemplateCache) gTemplateCache = [NSMutableDictionary dictionary];

    img = gTemplateCache[path];
    if (!img) {
        img = [UIImage imageWithContentsOfFile:path];
        if (img) {
            if (gTemplateCache.count >= 24) [gTemplateCache removeAllObjects];
            gTemplateCache[path] = img;
        }
    }
    [ACTemplateLock() unlock];

    return img;
}

static void ACClearTemplateCache(void)
{
    [ACTemplateLock() lock];
    [gTemplateCache removeAllObjects];
    [ACTemplateLock() unlock];

    [ACTplGrayLock() lock];
    [gTplGrayCache removeAllObjects];
    [ACTplGrayLock() unlock];
}

static NSArray *ACTemplateGray(NSString *name, CGFloat f)
{
    NSString *key;
    NSArray *hit;
    UIImage *img;
    NSData *data;
    uint8_t *buf;
    int w = 0, h = 0;

    if (![name isKindOfClass:[NSString class]] || name.length == 0) return nil;

    key = [NSString stringWithFormat:@"%@|%.2f", name, (double)f];

    [ACTplGrayLock() lock];
    if (!gTplGrayCache) gTplGrayCache = [NSMutableDictionary dictionary];
    hit = gTplGrayCache[key];
    [ACTplGrayLock() unlock];

    if (hit) return hit;

    img = ACTemplateCached(name);
    if (!img) return nil;
    if (f != 1.0) img = ACScaleImage(img, f);

    buf = ACGrayBuffer(img, &w, &h);
    if (!buf || w <= 2 || h <= 2) return nil;

    data = [NSData dataWithBytes:buf length:(NSUInteger)w * (NSUInteger)h];
    if (!data) return nil;

    hit = @[data, @(w), @(h)];

    [ACTplGrayLock() lock];
    if (gTplGrayCache.count >= 16) [gTplGrayCache removeAllObjects];
    gTplGrayCache[key] = hit;
    [ACTplGrayLock() unlock];

    return hit;
}

static BOOL ACExecFind(NSDictionary *step, int depth)
{
    NSString *image = step[@"image"];
    double thresh = step[@"thresh"] ? [step[@"thresh"] doubleValue] : kDefaultThreshold;
    BOOL clickAfter = step[@"click"] ? [step[@"click"] boolValue] : YES;
    double retrySec = step[@"retry"] ? [step[@"retry"] doubleValue] : 0.0;
    NSInteger retryCnt = step[@"retryCnt"] ? [step[@"retryCnt"] integerValue] : 0;
    BOOL failOn = step[@"failOn"] ? [step[@"failOn"] boolValue] : YES;
    NSInteger attempt = 0;
    NSInteger staleTries = 0;
    BOOL hitOK = NO;

    if (retrySec < 0) retrySec = 0;
    if (retrySec > 60) retrySec = 60;
    if (retryCnt < 0) retryCnt = 0;
    if (retryCnt > 99) retryCnt = 99;

    if (![image isKindOfClass:[NSString class]] || image.length == 0) {
        ACNotify(@"识图：未绑定图片，走失败分支");
    } else {
        for (;;) {
            UIImage *shot = nil;
            uint8_t *sbuf = NULL;
            const uint8_t *tbuf = NULL;
            int sw = 0, sh = 0, tw = 0, th = 0;
            MatchHit hits[8];
            int n = 0;
            CGRect regOff = CGRectZero;
            NSArray *tpl = nil;
            BOOL stale = NO;
            CFAbsoluteTime tSnap = 0.0;

            @autoreleasepool {
            attempt++;
            hitOK = NO;
            tSnap = CFAbsoluteTimeGetCurrent();

            {
                BOOL hasRegion = NO;
                CGRect reg = ACStepRegion(step, &hasRegion);

                if (hasRegion) {
                    CGFloat s2 = ACShotScale();
                    CGFloat ox = floor(reg.origin.x);
                    CGFloat oy = floor(reg.origin.y);
                    UIWindow *kw = ACKeyWindow();
                    CGRect wb = kw ? kw.bounds : [UIScreen mainScreen].bounds;
                    UIImage *full = ACReadShotFull(YES);

                    shot = ACReadShotCrop(full, reg, wb);
                    if (!shot) shot = ACSnapshotRegionSync(reg);
                    regOff = CGRectMake(ox * s2, oy * s2, 0, 0);
                } else {
                    shot = ACReadShotFull(YES);
                }
            }

            tpl = ACTemplateGray(image, ACTemplateScaleForStep(step));
            if (tpl) {
                tbuf = (const uint8_t *)[tpl[0] bytes];
                tw = [tpl[1] intValue];
                th = [tpl[2] intValue];
            }

            if (shot && tbuf) {
                sbuf = ACGrayBuffer(shot, &sw, &sh);
            }

            if (sbuf && tbuf && tw > 2 && th > 2) {
                n = MatchTemplateGray(sbuf, sw, sh, tbuf, tw, th, thresh, hits, 8);
                hitOK = (n > 0);
                if (hitOK && clickAfter) {
                    /* 截图之后用户动过屏幕 → 这一帧已经过时，绝不能照着旧坐标点，
                       直接丢掉重识别，免得点到已经滑走的那个位置 */
                    if (ACFrameStale(tSnap)) {
                        hitOK = NO;
                        stale = YES;
                        ACNotify(@"识图：识别期间屏幕被操作，本次不点，重新识别");
                    } else {
                        CGFloat s2 = ACShotScale();
                        CGPoint cp = CGPointMake((regOff.origin.x + hits[0].x + tw / 2.0) / s2,
                                                 (regOff.origin.y + hits[0].y + th / 2.0) / s2);

                        ACDoClickNow(cp);
                        ACNotify([NSString stringWithFormat:@"识图匹配 %.2f → 点击 (%.0f,%.0f)",
                                  hits[0].score, cp.x, cp.y]);
                        if (!ACWait(90)) return NO;
                    }
                } else if (hitOK) {
                    ACNotify([NSString stringWithFormat:@"识图匹配 %.2f", hits[0].score]);
                } else if (attempt == 1) {
                    ACNotify([NSString stringWithFormat:@"识图未匹配（阈值 %@）", ACThreshText(thresh)]);
                }
            } else {
                ACNotify(@"识图：截图或模板读取失败");
            }

            /* sbuf 归 ACGrayBuffer 的线程池管，这里不要 free */
            }

            if (hitOK) break;
            if (!gRunning) return NO;

            if (stale) {
                if (staleTries < 4) {
                    staleTries++;
                    if (!ACWait(120)) return NO;
                    continue;
                }
                ACNotify(@"识图：屏幕一直在动，先放弃这一步");
                break;
            }

            if (retrySec <= 0.0) {
                ACNotify(@"识图未匹配：间隔设为 0，不再重试");
                break;
            }
            if (!failOn || attempt > retryCnt) break;

            ACNotify([NSString stringWithFormat:@"识图未匹配 → %@后重试（第 %ld 次）",
                      ACDurText(retrySec), (long)attempt]);
            if (!ACWait((int)(retrySec * 1000.0))) return NO;
        }
    }

    if (depth >= kMaxDepth) return gRunning;

    if (hitOK) {
        return ACExecSteps(step[@"ok"], depth + 1);
    }
    if (!failOn) {
        ACNotify(@"识图失败：失败分支已关，跳过");
        return gRunning;
    }
    return ACExecSteps(step[@"fail"], depth + 1);
}

#pragma mark - 识字（屏幕上的文字）

static NSString *ACReadModeName(NSInteger m)
{
    if (m == 2) return @"完全";
    if (m == 3) return @"正则";
    return @"包含";
}

/* 两个字串的相似度：最长公共子序列 / 目标长度，落在 0~1 */
static double ACReadSim(NSString *word, NSString *cand)
{
    NSUInteger n = word.length, m = cand.length;
    NSUInteger i, j;
    unichar *wa, *wb;
    NSUInteger *dp;
    double r;

    if (n == 0 || m == 0) return 0.0;
    wa = (unichar *)malloc(sizeof(unichar) * n);
    wb = (unichar *)malloc(sizeof(unichar) * m);
    dp = (NSUInteger *)calloc(m + 1, sizeof(NSUInteger));
    if (!wa || !wb || !dp) {
        free(wa);
        free(wb);
        free(dp);
        return 0.0;
    }
    [word getCharacters:wa range:NSMakeRange(0, n)];
    [cand getCharacters:wb range:NSMakeRange(0, m)];

    for (i = 1; i <= n; i++) {
        NSUInteger prev = 0;

        for (j = 1; j <= m; j++) {
            NSUInteger keep = dp[j];

            if (wa[i - 1] == wb[j - 1]) {
                dp[j] = prev + 1;
            } else if (dp[j - 1] > dp[j]) {
                dp[j] = dp[j - 1];
            }
            prev = keep;
        }
    }
    r = (double)dp[m] / (double)n;
    free(wa);
    free(wb);
    free(dp);
    return (r > 1.0) ? 1.0 : r;
}

/* 一条候选文字算不算命中，命中时把相似度写回 score */
static BOOL ACReadJudge(NSString *word, NSString *cand, NSInteger mode,
                        double th, double *score)
{
    double sv = 0.0;
    NSString *c = cand ? cand : @"";

    if (mode == 2) {
        sv = [c isEqualToString:word] ? 1.0 : ACReadSim(word, c);
    } else if (mode == 3) {
        NSError *err = nil;
        NSRegularExpression *re = [NSRegularExpression
            regularExpressionWithPattern:word options:NSRegularExpressionCaseInsensitive
                                   error:&err];

        if (re) {
            NSRange rg = [re rangeOfFirstMatchInString:c options:0
                                                 range:NSMakeRange(0, c.length)];

            sv = (rg.location == NSNotFound) ? 0.0 : 1.0;
        }
    } else {
        if ([c rangeOfString:word options:NSCaseInsensitiveSearch].location != NSNotFound) {
            sv = 1.0;
        } else {
            sv = ACReadSim(word, c);
        }
    }
    if (score) *score = sv;
    return (sv >= th);
}

/* 在截图里找文字，回来的每个元素是屏幕坐标里的一个框 */
static NSArray *ACReadFindInImage(UIImage *img, CGPoint off, NSString *word,
                                  NSInteger mode, double th)
{
    NSMutableArray *out = [NSMutableArray array];

    if (!img || word.length == 0) return out;

    if (@available(iOS 13.0, *)) {
        CGImageRef cg = img.CGImage;
        VNImageRequestHandler *handler;
        VNRecognizeTextRequest *req;
        NSError *err = nil;
        CGFloat iw, ih;

        if (!cg) return out;

        req = [[VNRecognizeTextRequest alloc] init];
        req.recognitionLevel = VNRequestTextRecognitionLevelFast;
        req.usesLanguageCorrection = NO;
        req.recognitionLanguages = @[@"zh-Hans", @"en-US"];

        handler = [[VNImageRequestHandler alloc] initWithCGImage:cg options:@{}];
        if (![handler performRequests:@[req] error:&err]) return out;

        iw = img.size.width;
        ih = img.size.height;

        for (VNRecognizedTextObservation *ob in req.results) {
            VNRecognizedText *top = [[ob topCandidates:1] firstObject];
            NSString *cand = top ? top.string : @"";
            double sv = 0.0;
            CGRect bb;
            CGFloat x, y, w, h;

            if (!ACReadJudge(word, cand, mode, th, &sv)) continue;

            bb = ob.boundingBox;
            x = off.x + bb.origin.x * iw;
            y = off.y + (1.0 - bb.origin.y - bb.size.height) * ih;
            w = bb.size.width * iw;
            h = bb.size.height * ih;
            if (w < 2.0 || h < 2.0) continue;

            [out addObject:@{ @"x": @(x), @"y": @(y), @"w": @(w), @"h": @(h),
                              @"s": @(sv), @"t": (cand.length ? cand : @"") }];
        }
    }
    return out;
}

static BOOL ACExecRead(NSDictionary *step, int depth)
{
    NSString *word = step[@"word"];
    NSInteger mode = step[@"mode"] ? [step[@"mode"] integerValue] : 1;
    double th = step[@"thresh"] ? [step[@"thresh"] doubleValue] : 0.85;
    BOOL clickAfter = step[@"click"] ? [step[@"click"] boolValue] : YES;
    NSInteger pick = step[@"pick"] ? [step[@"pick"] integerValue] : 1;
    double retrySec = step[@"retry"] ? [step[@"retry"] doubleValue] : 0.0;
    NSInteger retryCnt = step[@"retryCnt"] ? [step[@"retryCnt"] integerValue] : 0;
    BOOL failOn = step[@"failOn"] ? [step[@"failOn"] boolValue] : YES;
    NSInteger attempt = 0;
    BOOL hitOK = NO;

    if (th < 0.1) th = 0.1;
    if (th > 1.0) th = 1.0;
    if (retrySec < 0) retrySec = 0;
    if (retrySec > 60) retrySec = 60;
    if (retryCnt < 0) retryCnt = 0;
    if (retryCnt > 99) retryCnt = 99;

    if (![word isKindOfClass:[NSString class]] || word.length == 0) {
        ACNotify(@"识字：还没填目标文字，走失败分支");
    } else {
        for (;;) {
            @autoreleasepool {
                UIImage *shot = nil;
                CGPoint off = CGPointZero;
                NSArray *hits = nil;
                CFAbsoluteTime tSnap = 0.0;

                attempt++;
                hitOK = NO;
                tSnap = CFAbsoluteTimeGetCurrent();

                {
                    BOOL hasRegion = NO;
                    CGRect reg = ACStepRegion(step, &hasRegion);
                    UIImage *full = ACReadShotFull(YES);

                    if (hasRegion) {
                        UIWindow *kw = ACKeyWindow();
                        CGRect wb = kw ? kw.bounds : [UIScreen mainScreen].bounds;

                        shot = ACReadShotCrop(full, reg, wb);
                        if (!shot) shot = ACSnapshotRegionSync(reg);
                        off = CGPointMake(floor(reg.origin.x), floor(reg.origin.y));
                    } else {
                        shot = full;
                    }
                }

                hits = ACReadFindInImage(shot, off, word, mode, th);

                if (hits.count > 0) {
                    hitOK = YES;
                    if (clickAfter) {
                        if (ACFrameStale(tSnap)) {
                            /* 这一帧被人碰过就不点，但也别算失败：
                               退回去重新识别，识字是要一直点的 */
                            hitOK = NO;
                            if (attempt > 0) attempt--;
                            ACNotify(@"识字：这一帧被手碰过，跳过重来");
                            if (!ACWait(60)) return NO;
                            continue;
                        } else {
                            NSInteger n = (pick == 0) ? (NSInteger)hits.count : 1;
                            NSInteger k;

                            for (k = 0; k < n; k++) {
                                NSDictionary *h = hits[(NSUInteger)k];
                                CGPoint cp = CGPointMake(
                                    [h[@"x"] doubleValue] + [h[@"w"] doubleValue] / 2.0,
                                    [h[@"y"] doubleValue] + [h[@"h"] doubleValue] / 2.0);

                                ACDoClickNow(cp);
                                ACNotify([NSString stringWithFormat:@"识字匹配「%@」→ 点击 (%.0f,%.0f)",
                                          h[@"t"], cp.x, cp.y]);
                                if (k + 1 < n) ACWait(140);
                            }

                            /* 点完停一下：让界面把这次点击处理完，
                               否则下一轮截到过渡帧，会一直「命中→判定过时」空转 */
                            if (!ACWait(90)) return NO;
                        }
                    } else {
                        NSDictionary *h0 = hits[0];

                        ACNotify([NSString stringWithFormat:@"识字匹配「%@」×%lu",
                                  h0[@"t"], (unsigned long)hits.count]);
                    }
                } else if (attempt == 1) {
                    ACNotify([NSString stringWithFormat:@"识字：没找到「%@」（%@·相似度≥%.0f%%）",
                              word, ACReadModeName(mode), th * 100.0]);
                }

                if (hitOK || !failOn || attempt > retryCnt) break;

                ACNotify([NSString stringWithFormat:@"识字未匹配 → %@后重试（第 %ld 次）",
                          ACDurText(retrySec), (long)attempt]);
                if (!ACWait((int)(retrySec * 1000.0))) return NO;
            }
        }
    }

    if (depth >= kMaxDepth) return gRunning;
    if (hitOK) return ACExecSteps(step[@"ok"], depth + 1);
    if (!failOn) {
        ACNotify(@"识字失败：失败分支已关，跳过");
        return gRunning;
    }
    return ACExecSteps(step[@"fail"], depth + 1);
}

static BOOL ACExecSteps(NSArray *steps, int depth)
{
    NSInteger i;
    if (![steps isKindOfClass:[NSArray class]]) return gRunning;

    for (i = 0; i < (NSInteger)steps.count; i++) {
        NSDictionary *step = steps[(NSUInteger)i];
        NSString *type;
        @autoreleasepool {
            if (!gRunning) return NO;
            if (![step isKindOfClass:[NSDictionary class]]) continue;

            type = step[@"type"];
            if (![type isKindOfClass:[NSString class]]) continue;

            @try {
            if ([type isEqualToString:@"tap"]) {
                ACExecTap(step);
                ACNotify([NSString stringWithFormat:@"点击 (%.0f,%.0f)",
                          [step[@"x"] doubleValue], [step[@"y"] doubleValue]]);
            } else if ([type isEqualToString:@"swipe"]) {
                ACExecSwipe(step);
                ACNotify([NSString stringWithFormat:@"滑动 (%.0f,%.0f)→(%.0f,%.0f)",
                          [step[@"x1"] doubleValue], [step[@"y1"] doubleValue],
                          [step[@"x2"] doubleValue], [step[@"y2"] doubleValue]]);
            } else if ([type isEqualToString:@"find"]) {
                if (!ACExecFind(step, depth)) return NO;
            } else if ([type isEqualToString:@"read"]) {
                if (!ACExecRead(step, depth)) return NO;
            } else if ([type isEqualToString:@"wait"]) {
                double ms = ACWaitMS(step);

                ACNotify([NSString stringWithFormat:@"等待 %@", ACWaitText(ms)]);
                if (!ACWait((int)(ms + 0.5))) return NO;
            } else if ([type isEqualToString:@"text"]) {
                NSString *t = step[@"text"];
                NSNumber *dn = step[@"dur"];
                double dur = dn ? [dn doubleValue] : 2.0;
                if (![t isKindOfClass:[NSString class]] || t.length == 0) t = @"·";
                if (dur < 0) dur = 0;
                ACShowBadgeDur(t, dur);
                ACNotify([NSString stringWithFormat:@"提示：%@（%@，不暂停）", t, ACDurText(dur)]);
            }
            } @catch (NSException *e) {

                ACNotify(@"这一步出错，已跳过");
            }
        }
    }
    return gRunning;
}

#pragma mark - 连续相似度

/* Matcher 给的分数基本只有 0 和 1 两个极端，看不出到底像到几成。
   这里在最像的位置上再算一次灰度零均值归一化互相关（ZNCC），
   结果天然落在 0~1 之间，面板显示的就是这个连续值。 */
static double ACZNCCInPlace(const uint8_t *s, int sw, int sh,
                            const uint8_t *t, int tw, int th, int ox, int oy)
{
    double sa = 0.0, saa = 0.0, sb = 0.0, sbb = 0.0, sab = 0.0;
    double n = 0.0;
    double va, vb, cov, den, r;
    int x, y, step = 1;

    if (!s || !t || tw < 3 || th < 3) return 0.0;
    if (ox < 0) ox = 0;
    if (oy < 0) oy = 0;
    if (ox + tw > sw) ox = sw - tw;
    if (oy + th > sh) oy = sh - th;
    if (ox < 0 || oy < 0) return 0.0;

    /* 模板特别大时抽点算，省时间也不影响判断 */
    if ((long)tw * (long)th > 120000) step = 2;

    for (y = 0; y < th; y += step) {
        const uint8_t *sr = s + (size_t)(oy + y) * (size_t)sw + ox;
        const uint8_t *tr = t + (size_t)y * (size_t)tw;

        for (x = 0; x < tw; x += step) {
            double a = (double)sr[x];
            double b = (double)tr[x];

            sa += a;
            saa += a * a;
            sb += b;
            sbb += b * b;
            sab += a * b;
            n += 1.0;
        }
    }

    if (n < 4.0) return 0.0;

    va = n * saa - sa * sa;
    vb = n * sbb - sb * sb;
    cov = n * sab - sa * sb;
    den = sqrt(va * vb);

    if (!(den > 1e-6)) return 0.0;

    r = cov / den;
    if (r < 0.0) r = 0.0;
    if (r > 1.0) r = 1.0;
    return r;
}

/* 在命中点上下左右各挪一格取最大，避免因为差半个像素把分数压低 */
static double ACBestZNCC(const uint8_t *s, int sw, int sh,
                         const uint8_t *t, int tw, int th, int ox, int oy)
{
    double best = ACZNCCInPlace(s, sw, sh, t, tw, th, ox, oy);
    int dx, dy;

    if ((long)tw * (long)th > 100000) return best;

    for (dy = -1; dy <= 1; dy++) {
        for (dx = -1; dx <= 1; dx++) {
            double v;

            if (dx == 0 && dy == 0) continue;
            v = ACZNCCInPlace(s, sw, sh, t, tw, th, ox + dx, oy + dy);
            if (v > best) best = v;
        }
    }
    return best;
}

#pragma mark - 穿透视图与窗口

@interface ACPassView : UIView
@end

@implementation ACPassView
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event
{
    UIView *v = [super hitTest:point withEvent:event];
    return (v == self) ? nil : v;
}
@end

@interface ACRootVC : UIViewController
@end

@implementation ACRootVC
- (void)loadView
{
    ACPassView *v = [[ACPassView alloc] initWithFrame:ACScreenBounds()];

    v.backgroundColor = [UIColor clearColor];
    v.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.view = v;
}

- (BOOL)shouldAutorotate
{
    return YES;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations
{
    return UIInterfaceOrientationMaskAll;
}
@end

static BOOL gAllowWindowKey = NO;

static BOOL gOverlayMuted = NO;
static NSTimer *gTapNudgeTimer = nil;
static NSTimer *gPickNudgeTimer = nil;
static UIBackgroundTaskIdentifier gACBGTask = 0;
static BOOL gACBGTaskValid = NO;
static NSString *gQQNickCache = nil;
static __weak UILabel *gQQNickLabel = nil;
static NSInteger gACBGRenew = 0;

static UIImage *gRewardQR = nil;

static NSTimer *gTopWatchdogTimer = nil;
static BOOL gBlockBrowserJump = NO;

static CFAbsoluteTime gURLBypassUntil = 0;
static IMP gOrigOpenURL = NULL;
static IMP gOrigOpenURL3 = NULL;
static IMP gOrigCanOpenURL = NULL;

/* ---------------- 加速激励视频广告（AVPlayer 8 倍速） ----------------
   原理和那个越狱 dylib 一样：hook AVPlayer 的 setRate:，把播放速率抬到 50，
   激励视频一秒钟放完，等于跳过。开关关掉时把方法实现还原，绝不影响正常播放。 */
static BOOL gAdSkip = NO;
static IMP gAdOrigSetRate = NULL;
static void (*gAdOrigSetRateFP)(id, SEL, float) = NULL;

static void ACAdSetRateHook(id self, SEL _cmd, float rate)
{
    float r = rate;

    /* 无条件把速率顶到 8.0（0x41000000），连 setRate:0 也一起顶上去，
       广告几秒钟跑到尾巴就算跳过；8 倍比原 dylib 的 50 倍稳，不容易被播放器钳位 */
    if (gAdSkip) r = 8.0f;

    if (gAdOrigSetRateFP) gAdOrigSetRateFP(self, _cmd, r);
}

static BOOL ACAdSkipInstall(void)
{
    Class cls;
    Method m;

    if (gAdOrigSetRate) return YES;

    dlopen("/System/Library/Frameworks/AVFoundation.framework/AVFoundation", RTLD_LAZY);

    cls = (Class)objc_getClass("AVPlayer");
    if (!cls) return NO;

    m = class_getInstanceMethod(cls, sel_registerName("setRate:"));
    if (!m) return NO;

    gAdOrigSetRateFP = (void (*)(id, SEL, float))method_getImplementation(m);
    gAdOrigSetRate = (IMP)gAdOrigSetRateFP;
    method_setImplementation(m, (IMP)ACAdSetRateHook);
    return YES;
}

static void ACAdSkipUninstall(void)
{
    Class cls;
    Method m;

    if (!gAdOrigSetRate) return;

    cls = (Class)objc_getClass("AVPlayer");
    if (cls) {
        m = class_getInstanceMethod(cls, sel_registerName("setRate:"));
        if (m) method_setImplementation(m, gAdOrigSetRate);
    }

    gAdOrigSetRate = NULL;
    gAdOrigSetRateFP = NULL;
}

static void ACAdSkipApply(void)
{
    if (gAdSkip) ACAdSkipInstall();
    else ACAdSkipUninstall();
}

static const char kRewardQRImageB64[] = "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+QK8iCz4nT/gQ/kCeJ0/4EP5AryILPidP+BD+QJ4nT/gQ/kCvIgs+J0/4EP5AnidP+BD+QK8iCz4nT/gQ/kCeJ0/4EP5AryILPidP+BD+QJ4nT/gQ/kCvIgs+J0/4EP5AnidP+BD+QK8iC3HBHESY42Mzz3WgLz3lsrrVVCDPSGM4xz9f6ZXsRBFqkHTzZW2emE2d7d4Z54zw/RXHWa3mfpzRwmTOc7vX7OS9uMKZndAiIoSL4924xzueASvqpm80/3T3IKYJOlhZIRguaHY9oVxWaP0WH4be4K8gIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiCid/RQySAZLWl2PYFUx2+xruWQCrdZ6JN8N3cq4fNM90dyCpERAVM3mn+6e5VKmbzT/dPcgt0fosPw29wV5WaP0WH4be4K8gIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiC1WeiTfDd3KuHzTPdHcqKz0Sb4bu5Vw+aZ7o7kFSIiAqZvNP909yqVM3mn+6e5Bbo/RYfht7grys0fosPw29wV5AREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREFqs9Em+G7uVcPmme6O5UVnok3w3dyrh80z3R3IKkREBUzeaf7p7lUqZvNP909yC3R+iw/Db3BXlZo/RYfht7gryAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiILVZ6JN8N3cq4fNM90dyorPRJvhu7lXD5pnujuQVIiICpm80/wB09yqVM3mn+6e5Bbo/RYfht7grys0fosPw29wV5AREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREFqs9Em+G7uVcPmme6O5UVnok3w3dyrh80z3R3IKkREBUzeaf7p7lUqZvNP8AdPcgt0fosPw29wV5WaP0WH4be4K8gIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiC1WeiTfDd3KuHzTPdHcqKz0Sb4bu5Vw+aZ7o7kFSIiAqZvNP909yqVM3mn+6e5Bbo/RYfht7grys0fosPw29wV5AREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREPJARc9Vm27XsHhCM0THZ4jZTWMpuiNO7pHQkDM/Sdn8XZgYXQo4oC1nW+0rSuzqGml1Ndo6AVTiyFpY57n4xkgNBOBkZPrWzLlHw3rfL45pS4hp6IsqIC7PDeyxwGPZlB1NbrjSXahp6+hqI6mkqY2ywzRnLZGOGQQewhehRr4ONVJV7F9MOkDwWU74hvDGQ2RwGPVgKSkFqsq4KClmq6qZkNPAx0kkjzhrGgZJJ7AFrWidp+ktohqxpm8RV7qMgTMDXMc0HOHYcASDg8Vidv1YaHY5quUEtLqF0WR/XcG/zUB+BJTF2pdT1XVHRwxc/vSE8v7KDrxERARc81+27XtP4QbNEx2iI2U1jKbovF3dI6EgZn6T5l3ZgYXQwQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREFqs9Em+G7uVcPmme6O5UVnok3w3dyrh80z3R3IKkREBUzeaf7p7lUqZvNP909yC3R+iw/Db3BXlZo/RYfht7gryAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgImQiCiaVsEL5X53WNLjgZOAMqEtlvhQWzaNraTTMtmfbDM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CIiAiIgIiICIiAiIgIiILVZ6JN8N3cq4fNM90dyorPRJvhu7lXD5pnujuQVIiICpm80/3T3KpUzeaf7p7kFuj9Fh+G3uCvKzR+iw/Db3BXkBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQFRNBFUNDJomSNBzh7QRnt4qtEBERAVuGnhpwRDFHGHHeIY0DJ7eCuIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgtVnok3w3dyrh80z3R3Kis9Em+G7uVcPmme6O5BUiIgKmbzT/dPcqlTN5p/unuQW6P0WH4be4K8rNH6LD8NvcFeQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERBarPRJvhu7lXD5pnujuVFZ6JN8N3cq4fNM90dyCpERAVM3mn+6e5VKmbzT/dPcgt0fosPw29wV5WaP0WH4be4K8gIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiC1WeiTfDd3KuHzTPdHcqKz0Sb4bu5Vw+aZ7o7kFSIiAqZvNP8AdPcqlTN5p/unuQW6P0WH4be4K8rNH6LD8NvcFeQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERBarPRJvhu7lXD5pnujuVFZ6JN8N3cq4fNM90dyCpERAVM3mn+6e5VKmbzT/AHT3ILdH6LD8NvcFeVmj9Fh+G3uCvICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiICIiAiIgIiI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EREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQO1E7UQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERA7UREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQEREBERAREQf/2Q==";

static UIImage *ACRewardQRImage(void)
{
    NSData *d;
    UIImage *img;

    if (gRewardQR) return gRewardQR;

    d = [[NSData alloc] initWithBase64EncodedString:[NSString stringWithUTF8String:kRewardQRImageB64]
                                            options:NSDataBase64DecodingIgnoreUnknownCharacters];
    img = d.length ? [UIImage imageWithData:d] : nil;
    if (img) gRewardQR = img;
    return gRewardQR;
}


@protocol ACDockKnower <NSObject>
- (BOOL)dockExpanded;
- (BOOL)picking;
- (UIView *)pickTouchView;
@end

@interface ACPassWindow : UIWindow
@end

static BOOL gInPointInside = NO;

/* 框选/取点界面铺开期间置位：这期间窗口一律接手触摸，不做任何穿透判定 */
static BOOL gPickTouchMode = NO;

/* 正在框选区域 / 取点的时候，整窗都得能收触摸 */
static BOOL ACUIPicking(void)
{
    __weak id u = gUI;

    if (gPickTouchMode) return YES;

    if (u && [u respondsToSelector:@selector(picking)]) {
        if ([(id<ACDockKnower>)u picking]) return YES;
    }
    return NO;
}

/* 框选界面里，万一命中的是空容器，就把触摸转交给选区遮罩本身，
   否则拖框的手势根本没机会开始 */
static UIView *ACUIPickTouchView(void)
{
    __weak id u = gUI;

    if (u && [u respondsToSelector:@selector(pickTouchView)]) {
        return [(id<ACDockKnower>)u pickTouchView];
    }
    return nil;
}

@implementation ACPassWindow

/* 关键一层：hitTest 返回 nil 只是“我这一层不接管”，iOS 并不保证会把触摸
   退回给下面 App 的窗口，所以人手点 App 会整个失灵（注入的 HID 点击走的是
   另一条通道，照样能点）。
   在 pointInside 这一步就判定这次触摸跟自己无关，窗口压根不参与，
   触摸才会原样落到下面的 App 上。 */
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event
{
    UIView *v;

    if (![super pointInside:point withEvent:event]) return NO;

    /* 正在框选 / 取点：整窗参与，否则框根本拖不动 */
    if (ACUIPicking()) return YES;

    /* 快捷键展开了：整窗参与，让它那层遮罩能收掉“点空白关掉快捷键” */
    {
        __weak id u = gUI;
        if (u && [u respondsToSelector:@selector(dockExpanded)] &&
            [(id<ACDockKnower>)u dockExpanded]) return YES;
    }

    if (gInPointInside) return YES;

    gInPointInside = YES;
    v = [self hitTest:point withEvent:event];
    gInPointInside = NO;

    return (v != nil);
}

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event
{
    UIView *v = [super hitTest:point withEvent:event];

    /* 纯遮罩：显示着就自己收下这次点击（用来“点空白关闭”），
       万一它还留在屏幕上没隐藏，就绝不许它接管 */
    if (v && (v.tag == 7777 || v.tag == 7778)) {
        return v.hidden ? nil : v;
    }

    /* 框选 / 取点：界面里的每一层都得能接住手指，否则拖不出框。
       命中的若是空容器或根视图，就把触摸直接交给选区遮罩本身 */
    if (ACUIPicking()) {
        if (!v || v == self.rootViewController.view) {
            UIView *mk = ACUIPickTouchView();

            if (mk) return mk;
        }
        return v;
    }

    /* 命中的是窗口自己或它下面那层空画面：这次触摸不归插件，直接放给 App */
    if (!v || v == self || v == self.rootViewController.view) return nil;

    return v;
}
- (BOOL)canBecomeKeyWindow
{
    return gAllowWindowKey;
}
@end

@interface ACPickDelegate : NSObject <UIDocumentPickerDelegate>
@property (nonatomic, copy) void (^handler)(NSURL *url);
@end

@implementation ACPickDelegate
- (void)documentPicker:(UIDocumentPickerViewController *)controller
 didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls
{
    if (self.handler) self.handler(urls.firstObject);
}
- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller
{
    if (self.handler) self.handler(nil);
}
@end

@interface ACMusicDone : NSObject
@property (nonatomic, copy) void (^onDone)(void);
@end

@implementation ACMusicDone
- (void)audioPlayerDidFinishPlaying:(id)player successfully:(BOOL)flag
{
    if (self.onDone) self.onDone();
}
@end

static ACMusicDone *gMusicDone = nil;
static NSInteger gMusicGen = 0;
static NSString *gVipEnrichSig = nil;
static BOOL gVipEnrichRun = NO;
static NSInteger gMusicMiss = 0;
static __weak UIView *gQQPanel = nil;
static __weak UIImageView *gQQAvatar = nil;
static __weak UIView *gQQDrawer = nil;
static __weak UIView *gQQScrim = nil;
static NSMutableArray *gQQDissList = nil;
static NSMutableArray *gQQHistory = nil;
static __weak UIButton *gQQLoginBtn = nil;
static UIView *gQQFavPanel = nil;
static id gQQFavWeb = nil;
static BOOL gQQFavReading = NO;
static NSMutableArray *gQQFavAccum = nil;
static NSInteger gQQFavPage = 0;
static BOOL gQQFavScrolled = NO;
static BOOL gQQFavApiSent = NO;
static NSInteger gQQVip = -1;
static NSInteger gNEVip = -1;
static NSTimeInterval gQQVipAt = 0;
static UILabel *gQQVipPill = nil;
static NSString *gQQVipName = nil;
static NSString *gQQVipRaw = nil;
static NSInteger gMusicSrc = 0;              /* 0 = QQ音乐, 1 = 网易云 */
static NSString *gNECookie = nil;
static NSString *gNEUid = nil;
static NSString *gNENick = nil;
static NSString *gNEAvatar = nil;
static NSString *gNEFavId = nil;
static id gNEPanel = nil;
static NSMutableArray *gNEDiss = nil;
static id gQQHiddenWV = nil;
static BOOL gQQFavWebTried = NO;
static NSInteger gQQCookieCount = 0;
static NSMutableString *gQQFavNotes = nil;
static NSString *gQQFavWhy = nil;

static NSString *ACQQKey(void)
{
    return [[NSUserDefaults standardUserDefaults] stringForKey:@"AC_qq_key"];
}

static NSString *ACQQUin(void)
{
    return [[NSUserDefaults standardUserDefaults] stringForKey:@"AC_qq_uin"];
}

static NSString *ACQQNumUin(void)
{
    NSString *u = ACQQUin();

    if (!u.length) return @"0";
    if ([u hasPrefix:@"o"] && u.length > 1) return [u substringFromIndex:1];
    return u;
}

static NSString *ACQQNick(void)
{
    NSString *v;

    if (gQQNickCache.length) return gQQNickCache;

    v = [[NSUserDefaults standardUserDefaults] stringForKey:@"AC_qq_nick"];
    if (v.length) gQQNickCache = v;

    return gQQNickCache;
}

static BOOL ACQQLogged(void)
{
    return ACQQKey().length > 0 && ACQQUin().length > 0;
}

static NSString *gQQCookieLive = nil;
static NSTimeInterval gQQCookieAt = 0.0;

static NSString *ACQQCookieHeader(void)
{
    if (gQQCookieLive.length && (CFAbsoluteTimeGetCurrent() - gQQCookieAt) < 180.0) {
        return gQQCookieLive;
    }
    if (ACQQLogged()) {

        return [NSString stringWithFormat:@"uin=o%@; p_uin=o%@; qm_keyst=%@; qqmusic_key=%@;",
                ACQQNumUin(), ACQQNumUin(), ACQQKey(), ACQQKey()];
    }
    return nil;
}

static NSMutableURLRequest *ACQQReq(NSString *url, NSString *body)
{
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];

    [req setValue:@"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 "
                   @"(KHTML, like Gecko) Version/16.0 Safari/605.1.15"
        forHTTPHeaderField:@"User-Agent"];
    [req setValue:@"https://y.qq.com/" forHTTPHeaderField:@"Referer"];
    [req setTimeoutInterval:12];

    if (ACQQCookieHeader().length) {
        [req setValue:ACQQCookieHeader() forHTTPHeaderField:@"Cookie"];
    }
    if (body) {
        [req setHTTPMethod:@"POST"];
        [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        [req setHTTPBody:[body dataUsingEncoding:NSUTF8StringEncoding]];
    }
    return req;
}

static UIColor *ACQQGreen(void)
{
    /* HUD 主题下统一用荧光绿，QQ / 网易云靠图标区分 */
    return [UIColor colorWithRed:0.24 green:0.72 blue:1.00 alpha:1.0];
}

static NSInteger ACQQGTK(void)
{
    NSString *k = ACQQKey();
    NSUInteger i;
    NSInteger h = 5381;

    for (i = 0; i < k.length; i++) {
        h += (h << 5) + (NSInteger)[k characterAtIndex:i];
    }
    return h & 0x7fffffff;
}

static NSString *ACQQAvatarURL(void)
{
    return [NSString stringWithFormat:@"https://q1.qlogo.cn/g?b=qq&nk=%@&s=160", ACQQNumUin()];
}

#pragma mark - 主控制器

@protocol ACVolPlayerProto <NSObject>
- (instancetype)initWithData:(NSData *)d error:(NSError **)e;
- (BOOL)prepareToPlay;
- (BOOL)play;
- (void)stop;
- (void)setNumberOfLoops:(NSInteger)n;
- (void)setVolume:(float)v;
- (void)pause;
- (BOOL)isPlaying;
- (void)setDelegate:(id)d;
@end

@interface ACManager : NSObject <UIGestureRecognizerDelegate, UIScrollViewDelegate>
@property (nonatomic, strong) UIWindow *window;
- (void)setup;
- (void)lockDown;
- (void)loadSafetyDefaults;
- (void)reattachOverlay;
- (BOOL)dockExpanded;
- (BOOL)picking;
- (UIView *)pickTouchView;
- (void)stopTopWatchdog;
- (void)prepareForLeave;
- (CGFloat)switchRowC:(UIView *)host y:(CGFloat)y width:(CGFloat)w
                title:(NSString *)title sub:(NSString *)sub on:(BOOL)on rowTag:(NSInteger)tag;
- (void)onSwitchRow:(UIButton *)sender;
- (void)onSwitchRowToggle:(UISwitch *)sw;
- (void)onDeviceOrientationChange:(NSNotification *)n;
- (void)applyOrientationLayout;
- (void)keepBallOnScreen;
- (void)snapBallToEdge:(BOOL)animated;
- (void)onToggleFail:(UIButton *)b;
- (void)onToggleFold:(UIButton *)b;
- (void)hideBallByPress;
- (void)showBallAgain;
- (void)onBallLongPress:(UILongPressGestureRecognizer *)g;
- (void)onThreeFingerReveal:(UITapGestureRecognizer *)g;
- (void)installRevealGestures;
- (void)layoutPanel;
- (void)openPickCard:(NSMutableDictionary *)step;
- (void)buildPickCard:(NSMutableDictionary *)step;
- (CGRect)pickClampRect:(CGRect)r;
- (void)pickApplyRect:(CGRect)r;
- (CGRect)pickScreenRect:(CGRect)r;
- (CGPoint)pickContentPoint:(CGPoint)p;
- (void)pickRefreshLoupe;
- (void)pickRefreshText;
- (void)pickStopTimer;
- (void)onPickPadPan:(UIPanGestureRecognizer *)g;
- (void)onPickPadTap:(UITapGestureRecognizer *)g;
- (void)onPickPadPinch:(UIPinchGestureRecognizer *)g;
- (void)pickNudgeDir;
- (void)onPickTick:(NSTimer *)t;
- (void)onPickDirDown:(UIButton *)b;
- (void)onPickDirUp:(UIButton *)b;
- (void)onPickBandPan:(UIPanGestureRecognizer *)g;
- (void)onPickCornerPan:(UIPanGestureRecognizer *)g;
- (void)onPickCardPan:(UIPanGestureRecognizer *)g;
- (void)onPickBandLong:(UILongPressGestureRecognizer *)g;
- (void)onPickPinch:(UIPinchGestureRecognizer *)g;
- (void)onMaskDoubleTap:(UITapGestureRecognizer *)g;
- (void)onPickTwoPan:(UIPanGestureRecognizer *)g;
- (void)onPickTwoHold:(UILongPressGestureRecognizer *)g;
- (void)pickApplyZoom:(CGFloat)z offset:(CGPoint)o;
- (void)pickSyncLimit;
- (void)pickMoveSizeTag;
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldReceiveTouch:(UITouch *)t;
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)g;
- (void)onPickReload:(UIButton *)b;
- (void)onPickCancel:(UIButton *)b;
- (void)onPickConfirm:(UIButton *)b;
- (void)removeMask;
- (void)closeSheets;
- (CGFloat)switchRowC:(UIView *)host y:(CGFloat)y width:(CGFloat)w
                title:(NSString *)title sub:(NSString *)sub on:(BOOL)on rowTag:(NSInteger)tag
             tapBlock:(void (^)(void))block;
- (CGFloat)switchRowC:(UIView *)host y:(CGFloat)y width:(CGFloat)w height:(CGFloat)h
                title:(NSString *)title sub:(NSString *)sub on:(BOOL)on rowTag:(NSInteger)tag
             tapBlock:(void (^)(void))block;
- (void)onAdRowTap:(UIButton *)sender;
- (void)resumeAfterLeave;
- (void)attachHoldRepeat:(UIButton *)b action:(SEL)sel;
- (void)holdTapBegan:(UILongPressGestureRecognizer *)g;
- (void)holdSwipeBegan:(UILongPressGestureRecognizer *)g;
- (void)stopHoldTimers;
- (void)restoreOverlayAfterPick;
- (UISlider *)acVolumeSliderIn:(UIView *)v;
- (void)normalizeSystemVolume:(CGFloat)v;
- (BOOL)prepareVolumeAudio;
- (void)teardownVolumeAudio;
- (BOOL)volKeysOn;
- (void)volumeKeys:(BOOL)on;
- (void)setVolumeKeys:(BOOL)on;
- (UISlider *)ensureVolumeSlider;
- (BOOL)installSystemVolumeObserver;
- (void)removeSystemVolumeObserver;
- (void)onSystemVolumeChanged:(NSNotification *)n;
- (void)volPoll;
- (void)rearmVolumeAudio;
- (void)onAppBackground:(NSNotification *)n;
- (void)endBackgroundTaskIfNeeded;
- (void)openFirstURL:(NSArray *)urls index:(NSUInteger)i;
- (void)raiseOverlay;
- (void)healOverlayTouch;
- (void)setHUD:(NSString *)text;
- (UIView *)swipeDotWithColor:(UIColor *)c;
- (UILabel *)swipeTag:(NSString *)text color:(UIColor *)c;
- (void)updateSwipeLabels;
- (void)enterSwipePreview;
- (void)exitSwipePreview;
- (void)buildSwipeCard;
- (void)swipeSelect;
- (void)onSwipeSel:(UIButton *)btn;
- (void)nudgeSwipe:(UIButton *)btn;
- (void)onSwipeDoneBtn:(id)sender;
- (void)onSwipeCancelBtn:(id)sender;
- (void)reopenEditorFor:(NSMutableDictionary *)step;
- (void)onPluginFeatures;
static void ACNESync(void);
static BOOL ACNELogged(void);
static NSDictionary *ACNETrack(NSDictionary *s);
- (void)onNELogin;
- (void)neReadCookie;
- (void)closeNEPanel;
- (void)neFetchAccount:(BOOL)openFav;
- (void)neFetchVip;
- (void)neLoadFav;
- (void)neLoadPlaylists;
- (void)neLoadDiss:(NSString *)pid title:(NSString *)title;
- (void)neSearch:(NSString *)kw;
- (void)neLogout;
- (void)onMusicPlayer;
- (void)progTick;
- (void)onLyrics;
- (void)showTapTestResult:(CGPoint)p;
- (void)onTapPick:(UITapGestureRecognizer *)g;
- (void)lyricTick;
- (void)onProgPan:(UIPanGestureRecognizer *)g;
- (void)lyricsShowWithLines:(NSArray *)lines;
- (void)lyricListBuild;
- (void)lyricListMark:(NSInteger)idx;
- (void)lyricListMode:(BOOL)on;
- (void)glowBtn:(UIButton *)b on:(BOOL)on;
- (void)glowLyricBtns:(BOOL)on;
- (void)onLyricShowToggle;
- (void)onLyricColor;
- (void)onLyricSpeedLongPress:(UILongPressGestureRecognizer *)g;
- (void)lyricOffsetStep:(double)d;
- (void)onLyricLater;
- (void)onLyricReset;
- (void)onLyricEarlier;
- (UIView *)lyricSheetCard;
- (void)syncLyricColorBtn;
- (void)lyricFetch:(BOOL)quiet;
- (void)lyricListText:(NSString *)text;
- (void)lyricWarm;
- (void)lyricClearBar;
- (void)lyricOff;
- (void)onQQLogin;
- (void)closeQQPanel;
- (void)qqReadCookie;
- (void)qqFetchNick;
- (void)refreshQQBtn;
- (void)qqSearch:(NSString *)kw;
- (void)qqFetchURLFor:(NSString *)mid at:(NSInteger)i;
- (void)qqLoadChart;
- (void)qqLoadMyDiss:(BOOL)forFav;
- (void)qqLoadDissViaApi:(NSString *)disstid dirid:(NSString *)dirid title:(NSString *)title;
- (void)qqLoadDiss:(NSString *)disstid title:(NSString *)title;
- (void)qqShowCollect;
- (void)qqShowHistory;
- (void)qqLogout;
- (void)toggleQQDrawer;
- (void)closeQQDrawer;
- (void)onQQAvatarTap;
- (void)closeQQDrawerTap:(UITapGestureRecognizer *)g;
- (void)onQQFav;
- (void)onQQGuessLikeRow;
- (void)qqLoadFav;
- (void)qqFavAltWithUin:(NSString *)uin;
- (void)qqFavStage:(NSInteger)stage uin:(NSString *)uin;
- (void)qqWebEval:(NSString *)js done:(void (^)(id r))done;
- (void)qqReadLiveCookies:(void (^)(BOOL ok))done;
- (void)qqFavViaWeb:(NSString *)uin;
- (void)qqFavApplyRows:(NSArray *)rows;
- (void)qqFavGiveUp;
- (void)onFavReadPage;
- (void)onFavPanelCloseTap;
- (void)qqFavPanelClose;
- (void)qqFavTitlePoll:(NSInteger)step uin:(NSString *)uin;
- (void)qqFavDomRead:(NSInteger)step uin:(NSString *)uin;
- (NSMutableArray *)qqFavRowsFromLinks:(NSString *)body uin:(NSString *)uin;
static NSInteger ACQQVipGuess(id o);
static BOOL ACQQPayVip(NSDictionary *o);
- (void)qqVipProbePlay;
- (void)qqFetchVip;
- (void)onQQVipRawCopy;
- (void)onGuessLike;
- (void)qqVipEnrichAll;
- (void)onMusicSrcPick:(UIButton *)b;
- (void)qqGuessLike;
- (void)qqGuessRound:(NSInteger)rid tries:(NSInteger)tries;
- (void)qqGuessFinish;
- (void)neGuessLike;
- (void)neDaily;
- (void)neDailyPost:(BOOL)post;
- (void)qqLayoutVipPill;
- (void)qqFavAuthTry:(void (^)(BOOL ok))done;
- (void)qqFavApiStart:(NSString *)uin;
- (void)qqFavApiPoll:(NSInteger)step uin:(NSString *)uin;
- (NSMutableArray *)qqFavRowsFromJson:(NSString *)text;
- (void)qqFavNextPage:(NSInteger)page uin:(NSString *)uin;
- (void)qqFavFinish;
- (void)qqFavDiagSheet;
- (void)onQQPlaylistSquare;
- (void)qqLoadPlaylistSquare;
- (void)onQQHistory;
- (void)onQQLogout;
- (void)qqRefreshLogin;
- (void)qqSyncLogin:(void (^)(BOOL ok))done;
- (void)onHistoryRow:(UIButton *)b;
- (void)acPushHistory:(NSDictionary *)t;
- (void)reloadMusicRows;
- (void)updateMusicNow:(NSString *)text;
- (void)loadMusicChart;
- (void)askMusicSearch;
- (void)musicSearch:(NSString *)kw;
- (void)onMusicRow:(UIButton *)b;
- (void)playMusicAt:(NSInteger)i;
- (void)musicFetchURLFor:(NSInteger)i;
- (void)musicStartData:(NSData *)data at:(NSInteger)i;
- (void)musicSkip:(NSInteger)i;
- (void)musicSkip:(NSInteger)i why:(NSString *)why;
- (void)musicAdvance;
- (void)musicToggle;
- (void)musicPrev;
- (void)musicNext;
- (void)musicStop;
- (void)onMusicClose;
- (UIView *)subSheetCard:(NSString *)title height:(CGFloat)height;
- (UIView *)sheetCard:(NSString *)title height:(CGFloat)height stacked:(BOOL)stacked;
- (UIView *)acOldCard:(NSString *)title height:(CGFloat)h;
- (UIView *)acOldCard:(NSString *)title height:(CGFloat)h width:(CGFloat)maxW;
- (void)onExportNameCard;
- (void)onExportNameDone;
- (void)onOldDimTap:(UITapGestureRecognizer *)g;
- (void)onOldCardPan:(UIPanGestureRecognizer *)g;
- (UIView *)acOldSheet:(NSString *)title height:(CGFloat)height;
- (UIView *)acOldSheet:(NSString *)title height:(CGFloat)height stacked:(BOOL)stacked;
- (UIView *)acOldSheet:(NSString *)title width:(CGFloat)width height:(CGFloat)height
               stacked:(BOOL)stacked barH:(CGFloat)barH;
- (UIView *)acNewCard:(NSString *)title;
- (void)acPencilFor:(UIView *)card;
- (void)addRead;
- (void)buildReadCard:(NSMutableDictionary *)step;
- (void)readSyncCard:(UIView *)card;
- (void)readStatusReset:(UIView *)card;
- (void)readPaintHits:(NSArray *)hits off:(CGPoint)off shot:(UIImage *)shot card:(UIView *)card;
- (void)readPreview:(UIView *)card;
- (void)dropReadCard;
- (UIView *)readCardHost:(UIView *)v;
- (void)onReadSeg:(UIButton *)b;
- (void)onReadRow:(UITapGestureRecognizer *)g;
- (void)onReadClickToggle:(UIButton *)b;
- (void)onReadRetrySec:(id)sender;
- (void)onReadRetryCnt:(id)sender;
- (void)onReadTest:(id)sender;
- (void)onReadThresh:(UISlider *)sl;
- (void)onReadThreshCommit:(UISlider *)sl;
- (void)onReadPreviewTap:(UITapGestureRecognizer *)g;
- (void)onReadReframe:(UIButton *)b;
- (void)onReadCancel:(UIButton *)b;
- (void)onReadDone:(UIButton *)b;
- (UIView *)sheetCard:(NSString *)title width:(CGFloat)width height:(CGFloat)height
              stacked:(BOOL)stacked barH:(CGFloat)barH;
- (void)onBallTap;
- (void)buildBallDock;
- (void)ballDockLayout;
- (void)ballDockToggle;
- (void)ballDockOpenUp;
- (void)ballDockClose;
- (void)updateBallRunVisual;
- (CAShapeLayer *)ballRippleLayer;
- (CAAnimationGroup *)ballRippleAnim:(CFTimeInterval)delay;
- (void)closeTopSheet;
- (void)closeSheetsFrom:(NSInteger)idx;
- (NSInteger)sheetIndexOfDim:(UIView *)dim;
- (NSInteger)sheetIndexOfCard:(UIView *)v;
- (void)onStackDimTap:(UITapGestureRecognizer *)g;
- (void)onSubSheetRow:(UIButton *)sender;
- (CGFloat)subSheetRow:(UIView *)card y:(CGFloat)y width:(CGFloat)w
                 title:(NSString *)title sub:(NSString *)sub
                 color:(UIColor *)color block:(void (^)(void))block;
- (CGFloat)rowIn:(UIView *)card y:(CGFloat)y width:(CGFloat)w
           title:(NSString *)title sub:(NSString *)sub
           color:(UIColor *)color block:(void (^)(void))block
             sub2:(BOOL)isSub compact:(BOOL)compact;
- (CGFloat)compactSubRow:(UIView *)card y:(CGFloat)y width:(CGFloat)w
                   title:(NSString *)title sub:(NSString *)sub
                   color:(UIColor *)color block:(void (^)(void))block;
- (CGFloat)setSubRowC:(UIView *)card y:(CGFloat)y width:(CGFloat)w
                title:(NSString *)title sub:(NSString *)sub
                color:(UIColor *)color block:(void (^)(void))block;
- (void)fitSheetCard:(UIView *)card bottom:(CGFloat)bottom;
- (void)showShotPreview:(UIImage *)im;
- (void)showShotPreview:(UIImage *)im marks:(NSArray *)marks;
- (void)onShotPreviewTap:(UITapGestureRecognizer *)g;
- (void)findPvTip:(NSString *)txt;
- (void)onShotPreviewDoubleTap:(UITapGestureRecognizer *)g;
- (void)onHelpUpdates;
- (void)onChangelog;
- (CGFloat)updateRowFor:(UIView *)host y:(CGFloat)y width:(CGFloat)w;
@end

/* 统一弹窗玻璃：黑蓝纯色底 + 1pt 冷蓝白细描边，无渐变 */
/* 屏幕上是否已经有一层玻璃弹窗（只看带 9552 标记的容器，主面板不算） */
static BOOL ACGlassScan(UIView *root, UIView *skip, NSInteger depth)
{
    NSArray *subs;
    NSUInteger i, n;

    if (!root) return NO;
    if (depth > 8) return NO;

    subs = root.subviews;
    n = subs.count;

    for (i = 0; i < n; i++) {
        UIView *c = [subs objectAtIndex:i];

        if (c.tag == 9552 && root != skip && !root.hidden && root.alpha > 0.05)
            return YES;
    }
    for (i = 0; i < n; i++) {
        if (ACGlassScan([subs objectAtIndex:i], skip, depth + 1)) return YES;
    }

    return NO;
}

static BOOL ACGlassStacked(UIView *v)
{
    NSArray *wins = [[UIApplication sharedApplication] windows];
    NSUInteger i, n = wins.count;

    for (i = 0; i < n; i++) {
        if (ACGlassScan([wins objectAtIndex:i], v, 0)) return YES;
    }

    return NO;
}

static void ACGlassify(UIView *v, CGFloat r)
{
    UIView *mk;
    BOOL stacked;

    if (!v) return;
    if ([v viewWithTag:9552]) return;

    /* 已经叠了一层弹窗：这一层压暗压实，别让下层内容透上来糊在一起 */
    stacked = ACGlassStacked(v);

    if (stacked) {
        v.backgroundColor = [UIColor colorWithRed:0.098 green:0.104 blue:0.118 alpha:0.92];
    } else {
        v.backgroundColor = [ACGlassTint() colorWithAlphaComponent:0.60];
    }
    v.layer.cornerRadius = r;
    v.layer.borderWidth = 1.0;
    v.layer.borderColor = (stacked ? [UIColor colorWithWhite:1.0 alpha:0.26]
                                   : ACGlassEdge()).CGColor;

    mk = [[UIView alloc] initWithFrame:CGRectZero];
    mk.tag = 9552;
    mk.userInteractionEnabled = NO;
    mk.hidden = YES;
    [v addSubview:mk];
}

/* 底部那行提示：显示卡密的到期时间 */
static NSString *ACCardExpText(void)
{
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    double t = [ud doubleForKey:@"AC_card_exp"];
    NSString *code = [ud stringForKey:@"AC_card"];
    NSDate *d;
    NSDateFormatter *f;
    NSString *txt;

    if (t <= 0.0) return (code.length ? @"限时免费体验中···" : @"卡密未激活");

    d = [NSDate dateWithTimeIntervalSince1970:t];
    if ([d timeIntervalSinceNow] > 86400.0 * 3650.0) return @"卡密长期有效";

    f = [[NSDateFormatter alloc] init];
    f.dateFormat = @"yyyy-MM-dd HH:mm";
    txt = [f stringFromDate:d];

    if ([d timeIntervalSinceNow] < 0.0) {
        return [NSString stringWithFormat:@"卡密已过期 %@", txt];
    }

    return [NSString stringWithFormat:@"卡密到期 %@", txt];
}

@implementation ACManager {
    UIView        *_ball;
    UIImageView   *_ballIcon;
    UIView        *_ballDock;
    UIView        *_ballDim;
    UIView        *_ballPause;
    CAShapeLayer  *_ballRipple1;
    CAShapeLayer  *_ballRipple2;
    CALayer       *_ballGlow;
    BOOL           _ballDockOpen;
    UIView        *_panel;
    UIView        *_panelInner;
    UIView        *_accent;
    UIView        *_bar;
    UIView        *_dock;
    UIView        *_tipDot;
    UIView        *_panelHeader;
    CGFloat        _panelScale;
    CGPoint        _dragStartCenter;
    CGPoint        _pinchHomeCenter;
    CGPoint        _resizeHomeCenter;
    CGFloat        _pinchStartScale;
    CGSize         _resizeStartSize;
    UIButton      *_delBtn;
    UIView        *_badge;
    UILabel       *_badgeLabel;
    NSInteger      _badgeToken;
    BOOL           _deleteMode;
    BOOL           _pickOpening;
    UIScrollView  *_scroll;
    UIView        *_holder;
    UILabel       *_tip;
    UIButton      *_runBtn;
    UIView        *_mask;
    UIView        *_band;
    UIView        *_pickCard;
    UIView        *_tapMark;
    UIView        *_tapCard;
    UILabel       *_tapPos;
    id             _tapDone;
    id             _docPicker;
    CGPoint        _tapPoint;
    double         _tapStep;
    UIImageView   *_pickPreview;
    UILabel       *_pickPos;
    UIImage       *_pickShot;
    id             _pickDone;
    id             _pickNewStep;
    BOOL           _pickRegionOnly;
    BOOL           _regionOnlyPick;
    CGRect         _pickRect;
    CGRect         _pickRect0;
    CGPoint        _dragStart;
    CGPoint        _pickGrab;
    NSInteger      _pickMode;
    NSInteger      _pickCorner;
    NSTimer       *_pickTimer;
    NSInteger      _pickDir;
    CGFloat        _pickZoom;
    CGPoint        _pickZoomOff;
    CGPoint        _findDragHome;
    CGPoint        _findDragPt;
    BOOL           _findDragOn;
    CGFloat        _pickZoom0;
    CGPoint        _pickZoomStart;
    CGPoint        _pickZoomCenter;
    CGPoint        _pickPanBase;
    BOOL           _pickTwoPanOn;
    BOOL           _pickLongOn;
    NSInteger      _pickLongCorner;
    CGPoint        _pickLongPt;
    CGRect         _pickLongRect;
    BOOL           _pickCardDragOn;
    CGPoint        _pickCardHome;
    CGPoint        _pickCardPt;
    BOOL           _pickTwoHoldOn;
    CGFloat        _pickHoldD0;
    CGFloat        _pickHoldZ0;
    CGPoint        _pickHoldO0;
    CGPoint        _pickHoldC0;
    NSInteger      _pickHoldMode;
    CGRect         _pickHoldRect0;
    BOOL           _panelOpen;
    id              _volSession;
    NSTimer        *_volTimer;
    NSInteger       _volArmTick;
    CGFloat         _volLast;
    id              _volView;
    id              _volPlayer;
    BOOL            _volSelfSet;
    UIView         *_openSwipeCard;
    NSMutableArray *_dragArr;
    UIView         *_dragCard;
    UIView         *_dragGhost;
    UIView         *_dragLine;
    NSInteger       _dragFrom;
    NSInteger       _dragTo;
    CGFloat         _dragGrab;
    NSMutableArray *_zones;
    NSMutableArray *_dragTargetArr;
    NSInteger       _dragSlot;
    BOOL            _dragCross;
    NSMutableArray *_hoverArr;
    CFAbsoluteTime  _hoverT;
    CGFloat         _lastY;
    NSInteger       _hoverTok;
    BOOL           _pickingRect;
    BOOL           _findResizeMode;
    CGFloat        _findStartScale;
    NSMutableDictionary *_editingStep;
    NSMutableDictionary *_readStep;
    id              _swipeDone;
    CGPoint         _swA;
    CGPoint         _swB;
    UIView         *_swLine;
    UIView         *_swDotA;
    UIView         *_swDotB;
    UIView         *_swCard;
    UILabel        *_swLabA;
    UILabel        *_swLabB;
    UILabel        *_swPosA;
    UILabel        *_swPosB;
    UIButton       *_swSelA;
    UIButton       *_swSelB;
    BOOL            _swPreview;
    NSInteger       _swWhich;
    NSInteger       _swDrag;
    double          _swStep;
    NSMutableArray *_sheetStack;
}

+ (instancetype)shared
{
    static ACManager *s = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        s = [[ACManager alloc] init];
        gTapHUDBlock = ^(NSString *t) { [s setHUD:t]; };
    });
    return s;
}

- (void)loadSafetyDefaults
{
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];

    gClickMode        = [ud objectForKey:@"AC_click_mode"] ? [ud integerForKey:@"AC_click_mode"] : 0;
    if (gClickMode != 1) gClickMode = 0;
    if (gClickMode == 1 && !ACHIDAllowed()) gClickMode = 0;

    gTapDebug         = [ud boolForKey:@"AC_tap_debug"];
    gBlockBrowserJump = [ud objectForKey:@"AC_block_url"] ? [ud boolForKey:@"AC_block_url"] : NO;
    gScreenGuard      = [ud objectForKey:@"AC_guard"]     ? [ud boolForKey:@"AC_guard"]     : NO;

    if (![ud boolForKey:@"AC_fresh_off_v1"]) {
        gBlockBrowserJump = NO;
        gScreenGuard = NO;

        [ud setBool:YES forKey:@"AC_fresh_off_v1"];
    }

    [ud setBool:gBlockBrowserJump forKey:@"AC_block_url"];
    gAdSkip           = [ud objectForKey:@"AC_ad_skip"]   ? [ud boolForKey:@"AC_ad_skip"]     : NO;

    [ud setBool:gScreenGuard forKey:@"AC_guard"];
    [ud synchronize];

    ACAdSkipApply();
}

- (void)lockDown
{
    gRunning = NO;
    [self stopTopWatchdog];
    [self closeSheets];

    if (_panel) _panel.hidden = YES;
    if (self.window) self.window.hidden = YES;
}

- (void)setup
{
    if (self.window) return;
    if (![self buildWindow]) return;

    gUI = self;
    [self loadSafetyDefaults];
    ACLoadScript();

    {
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserver:self selector:@selector(onAppWantSave:)
                   name:UIApplicationWillTerminateNotification object:nil];
        [nc addObserver:self selector:@selector(onAppWantSave:)
                   name:UIApplicationDidEnterBackgroundNotification object:nil];
        [nc addObserver:self selector:@selector(onAppWantSave:)
                   name:UIApplicationWillResignActiveNotification object:nil];
        [nc addObserver:self selector:@selector(onAppWantSave:)
                   name:UIApplicationDidReceiveMemoryWarningNotification object:nil];

        [nc addObserver:self selector:@selector(onAppBackground:)
                   name:UIApplicationDidEnterBackgroundNotification object:nil];
        [nc addObserver:self selector:@selector(onAppReturn:)
                   name:UIApplicationDidBecomeActiveNotification object:nil];
        [nc addObserver:self selector:@selector(onAppReturn:)
                   name:UIApplicationWillEnterForegroundNotification object:nil];
        if (@available(iOS 13.0, *)) {
            [nc addObserver:self selector:@selector(onAppReturn:)
                       name:UISceneDidActivateNotification object:nil];
        }
    }

    [self buildBall];
    [self buildPanel];
    [self refreshList];

    if ([[NSUserDefaults standardUserDefaults] boolForKey:@"AC_panel_open"] && _panel) {
        _panelOpen = YES;
        _panel.hidden = NO;
    [[_panel viewWithTag:9560] removeFromSuperview];
        _panel.alpha = 1.0;
        [self refreshList];
    }

    gBlockBrowserJump = [[NSUserDefaults standardUserDefaults] objectForKey:@"AC_block_url"]
        ? [[NSUserDefaults standardUserDefaults] boolForKey:@"AC_block_url"] : NO;
    [[NSUserDefaults standardUserDefaults] setBool:gBlockBrowserJump forKey:@"AC_block_url"];
    ACInstallURLBlock();

    gScreenGuard = [[NSUserDefaults standardUserDefaults] objectForKey:@"AC_guard"]
        ? [[NSUserDefaults standardUserDefaults] boolForKey:@"AC_guard"] : NO;
    [[NSUserDefaults standardUserDefaults] setBool:gScreenGuard forKey:@"AC_guard"];

    gClickMode = [[NSUserDefaults standardUserDefaults] objectForKey:@"AC_click_mode"]
        ? [[NSUserDefaults standardUserDefaults] integerForKey:@"AC_click_mode"] : 0;
    if (gClickMode != 1) gClickMode = 0;
    if (gClickMode == 1 && !ACHIDAllowed()) gClickMode = 0;

    if (![[NSUserDefaults standardUserDefaults] boolForKey:@"AC_fresh_off_v1"]) {
        gBlockBrowserJump = NO;
        gScreenGuard = NO;

        [[NSUserDefaults standardUserDefaults] setBool:NO forKey:@"AC_block_url"];
        [[NSUserDefaults standardUserDefaults] setBool:NO forKey:@"AC_guard"];
        [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"AC_fresh_off_v1"];
        [[NSUserDefaults standardUserDefaults] synchronize];
    }

    if (![[NSUserDefaults standardUserDefaults] objectForKey:@"AC_vol_keys"]) {
        [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"AC_vol_keys"];
        [[NSUserDefaults standardUserDefaults] synchronize];
    }
    if ([self volKeysOn]) [self volumeKeys:YES];

    [[UIDevice currentDevice] beginGeneratingDeviceOrientationNotifications];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(onDeviceOrientationChange:)
                                                 name:UIDeviceOrientationDidChangeNotification
                                               object:nil];
    gLastUISize = ACScreenBounds().size;

    [self startTopWatchdog];

    NSLog(@"[AutoClicker] 已加载");
}

- (void)onAppReturn:(NSNotification *)n
{
    gACBGRenew = 0;
    [self endBackgroundTaskIfNeeded];
    [self startTopWatchdog];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [self reattachOverlay];

        if (self->_panelOpen && self->_panel) {
            self->_panel.hidden = NO;
            [[self->_panel viewWithTag:9560] removeFromSuperview];
            self->_panel.alpha = 1.0;
            [self refreshList];
        }

        [self ballDockClose];
        [self raiseOverlay];
    });
}

- (void)onAppBackground:(NSNotification *)n
{
    UIApplication *app = [UIApplication sharedApplication];

    [self stopTopWatchdog];

    if (gACBGTaskValid) return;

    gACBGTask = [app beginBackgroundTaskWithName:@"AutoClickerKeepAlive"
                               expirationHandler:^{
        if (!gACBGTaskValid) return;

        [[UIApplication sharedApplication] endBackgroundTask:gACBGTask];
        gACBGTaskValid = NO;

        if (gACBGRenew < 4) {
            gACBGRenew++;
            dispatch_async(dispatch_get_main_queue(), ^{ [self onAppBackground:nil]; });
        }
    }];
    gACBGTaskValid = (gACBGTask != UIBackgroundTaskInvalid);
}

- (void)endBackgroundTaskIfNeeded
{
    if (!gACBGTaskValid) return;

    [[UIApplication sharedApplication] endBackgroundTask:gACBGTask];
    gACBGTaskValid = NO;
}

- (void)prepareForLeave
{

    [self onAppBackground:nil];

    [self stopTopWatchdog];

    [self stopHoldTimers];

    ACClearTemplateCache();
    if (!_pickingRect) {
        _pickShot = nil;
        _pickPreview.image = nil;
    }
    [[NSURLCache sharedURLCache] removeAllCachedResponses];

    if (_panel) {
        _panel.hidden = YES;
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if ([UIApplication sharedApplication].applicationState != UIApplicationStateActive) return;
        [self resumeAfterLeave];
    });
}

- (void)resumeAfterLeave
{
    [self endBackgroundTaskIfNeeded];
    [self startTopWatchdog];

    if (_panelOpen && _panel) {
        _panel.hidden = NO;
    [[_panel viewWithTag:9560] removeFromSuperview];
        _panel.alpha = 1.0;
        [self refreshList];
    }
    [self raiseOverlay];
}

- (BOOL)dockExpanded
{
    if (!_ballDock) return NO;
    if (_ballDock.window == nil) return NO;
    return !_ballDock.hidden;
}

- (UIView *)pickTouchView
{
    return _mask;
}

- (BOOL)picking
{
    if (_mask) return YES;
    if (_pickCard) return YES;
    if (_tapCard) return YES;
    if (_pickingRect) return YES;
    return NO;
}

- (void)reattachOverlay
{
    if (!self.window || !self.window.rootViewController ||
        !_ball || _ball.superview == nil) {
        BOOL wasOpen = _panelOpen;

        self.window = nil;
        _ball = nil;
        _ballIcon = nil;
        _panel = nil;
        _panelInner = nil;
        _panelHeader = nil;
        _scroll = nil;
        _holder = nil;
        _bar = nil;
        _dock = nil;
        _tip = nil;
        _tipDot = nil;
        _delBtn = nil;
        _runBtn = nil;

        if (![self buildWindow]) return;

        gUI = self;
        [self buildBall];
        [self buildPanel];
        _panelOpen = wasOpen;
        _panel.hidden = !_panelOpen;
        [self refreshList];
        [self volumeKeys:YES];
        [self raiseOverlay];
        return;
    }

    if (@available(iOS 13.0, *)) {
        UIWindowScene *fs = nil;

        for (UIScene *sc in [UIApplication sharedApplication].connectedScenes) {
            if (![sc isKindOfClass:[UIWindowScene class]]) continue;
            if (sc.activationState == UISceneActivationStateForegroundActive) {
                fs = (UIWindowScene *)sc;
                break;
            }
        }
        if (fs && self.window.windowScene != fs) self.window.windowScene = fs;
    }

    gOverlayMuted = NO;
    self.window.hidden = NO;
    self.window.alpha = 1.0;
    if (_panel) _panel.hidden = !_panelOpen;
    [self raiseOverlay];
    [self refreshList];
}

- (void)healOverlayTouch
{
    UIView *root = self.window.rootViewController.view;
    UIView *v;
    CGRect sb;
    BOOL busy, live = NO;

    if (!root) return;

    sb = root.bounds;

    for (NSArray *pair in _sheetStack) {
        if (pair.count == 2 && [(UIView *)pair[1] superview]) {
            live = YES;
            break;
        }
    }

    /* 框选 / 取点界面开着的时候，这些全屏层是正在用的，不是孤儿 */
    busy = (_mask != nil) || (_pickCard != nil) || (_tapCard != nil) ||
           _pickingRect || live || (_panel && !_panel.hidden) || _ballDockOpen;

    for (v in root.subviews) {
        CGRect f = v.frame;
        BOOL keep = NO;

        if (v.hidden) continue;
        if (f.size.width < sb.size.width - 2.0) continue;
        if (f.size.height < sb.size.height - 2.0) continue;
        if (v == _ball) continue;
        if (v == _mask || v == _pickCard || v == _tapCard || v == _band) continue;
        if (v == _ballDim && _ballDockOpen) keep = YES;

        for (NSArray *pair in _sheetStack) {
            if (pair.count == 2 && (UIView *)pair[0] == v && [(UIView *)pair[1] superview]) {
                keep = YES;
                break;
            }
        }
        if (keep) continue;

        /* 孤儿全屏遮罩：没有插件界面在用时一律关掉，否则它会把整个 App 的点击吃掉 */
        if (!busy || v.tag == 7777 || v.tag == 7778) {
            v.hidden = YES;
            v.userInteractionEnabled = NO;
        }
    }

    /* 还有同层的旧浮层窗口（切 scene / 重进 App 会多建一个）：里面的全屏遮罩一样要清 */
    for (UIWindow *w in [UIApplication sharedApplication].windows) {
        UIView *r;

        if (w == self.window) continue;
        if (![w isKindOfClass:[ACPassWindow class]]) continue;

        r = w.rootViewController.view;

        for (v in r.subviews) {
            CGRect f = v.frame;

            if (v.hidden) continue;
            if (f.size.width < r.bounds.size.width - 2.0) continue;
            if (f.size.height < r.bounds.size.height - 2.0) continue;
            v.hidden = YES;
            v.userInteractionEnabled = NO;
        }
    }
}

- (void)raiseOverlay
{
    UIWindow *w = self.window;

    if (!w) return;

    if (w.windowLevel != kACOverlayLevel) w.windowLevel = kACOverlayLevel;
    if (w.hidden) w.hidden = NO;
    if (!gOverlayMuted && w.alpha < 0.99) w.alpha = 1.0;

    if (@available(iOS 13.0, *)) {
        UIWindowScene *fs = nil;

        for (UIScene *sc in [UIApplication sharedApplication].connectedScenes) {
            if (![sc isKindOfClass:[UIWindowScene class]]) continue;
            if (sc.activationState == UISceneActivationStateForegroundActive) {
                fs = (UIWindowScene *)sc;
                break;
            }
            if (!fs) fs = (UIWindowScene *)sc;
        }
        if (fs && w.windowScene != fs) w.windowScene = fs;
    }
}

- (void)hideBallByPress
{
    if (!_ball) return;

    gBallHidden = YES;
    _ball.alpha = 0.0;
    _ball.userInteractionEnabled = NO;
    [self setHUD:@"已隐藏，三指双击屏幕显示"];
}

- (void)showBallAgain
{
    if (!_ball) return;

    gBallHidden = NO;
    _ball.alpha = 1.0;
    _ball.userInteractionEnabled = YES;
    [self keepBallOnScreen];
    [self setHUD:@"悬浮球已显示"];
}

- (void)onBallLongPress:(UILongPressGestureRecognizer *)g
{
    if (g.state != UIGestureRecognizerStateBegan) return;

    if (!gScreenGuard) {
        [self setHUD:@"先在设置里打开「长按隐藏悬浮球」"];
        return;
    }

    {
        UIImpactFeedbackGenerator *hb =
            [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];

        [hb impactOccurred];
    }

    [self hideBallByPress];
}

- (void)onThreeFingerReveal:(UITapGestureRecognizer *)g
{
    if (g.state != UIGestureRecognizerStateEnded) return;
    if (!gScreenGuard || !gBallHidden) return;

    [self showBallAgain];
}

- (void)installRevealGestures
{
    /* 球露着的时候绝不在别人的窗口上挂手势：三指双击会把单指触摸一起拖住 */
    if (!gScreenGuard || !gBallHidden) {
        for (UIWindow *cw in [UIApplication sharedApplication].windows) {
            if (!cw || cw == self.window) continue;
            if (cw.windowLevel > 1000.0) continue;
            if (!objc_getAssociatedObject(cw, "acReveal")) continue;

            for (UIGestureRecognizer *rg in [cw.gestureRecognizers copy]) {
                if (![rg isKindOfClass:[UITapGestureRecognizer class]]) continue;
                if (((UITapGestureRecognizer *)rg).numberOfTouchesRequired != 3) continue;
                [cw removeGestureRecognizer:rg];
            }
            objc_setAssociatedObject(cw, "acReveal", nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        return;
    }

    for (UIWindow *w in [UIApplication sharedApplication].windows) {
        if (!w || w == self.window) continue;
        if (w.windowLevel > 1000) continue;
        if (w.hidden) continue;
        if (objc_getAssociatedObject(w, "acReveal")) continue;

        UITapGestureRecognizer *t =
            [[UITapGestureRecognizer alloc] initWithTarget:self
                                                    action:@selector(onThreeFingerReveal:)];
        t.numberOfTouchesRequired = 3;
        t.numberOfTapsRequired = 2;
        t.cancelsTouchesInView = NO;
        t.delaysTouchesEnded = NO;
        [w addGestureRecognizer:t];
        objc_setAssociatedObject(w, "acReveal", @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

- (void)keepBallOnScreen
{
    CGRect wb;
    CGRect f;

    if (!self.window || !_ball) return;

    wb = ACOverlayVisibleRect(self.window);
    if (wb.size.width < 1.0 || wb.size.height < 1.0) return;

    f = _ball.frame;
    if (f.origin.x >= -1.0 && f.origin.y >= -1.0 &&
        CGRectGetMaxX(f) <= wb.size.width + 1.0 &&
        CGRectGetMaxY(f) <= wb.size.height + 1.0) {
        return;
    }

    if (f.origin.x < 0) f.origin.x = 0;
    if (f.origin.y < 24) f.origin.y = 24;
    if (f.origin.x > wb.size.width - f.size.width) {
        f.origin.x = MAX(0, wb.size.width - f.size.width - 8);
    }
    if (f.origin.y > wb.size.height - 24 - f.size.height) {
        f.origin.y = MAX(24, wb.size.height - 24 - f.size.height);
    }
    _ball.frame = f;
}

- (void)startTopWatchdog
{
    if (gTopWatchdogTimer) return;

    gTopWatchdogTimer = [NSTimer timerWithTimeInterval:1.0
                                               repeats:YES
                                                 block:^(NSTimer *t) {
        static NSInteger tick = 0;

        if ([UIApplication sharedApplication].applicationState != UIApplicationStateActive) return;

        tick++;

        if (!self.window || !_ball || _ball.superview == nil) {
            [self reattachOverlay];
            return;
        }

        [self raiseOverlay];
        [self keepBallOnScreen];
    
        /* 弹窗永远压在面板之上，球永远压在弹窗之上：
           否则面板会盖住弹出的卡片，卡片看着一暗一亮，按钮也点不动。
           层级没乱就直接跳过，避免每秒重排视图 */
        {
            UIView *rt = self.window.rootViewController.view;
            UIView *top = rt ? rt.subviews.lastObject : nil;

            if (rt && top != self->_ball &&
                (self->_ball != nil || self->_sheetStack.count > 0)) {
                for (NSArray *pair in self->_sheetStack) {
                    UIView *d;
                    UIView *c;

                    if (pair.count != 2) continue;
                    d = pair[0];
                    c = pair[1];
                    if (d && d.superview == rt) [rt bringSubviewToFront:d];
                    if (c && c.superview == rt) [rt bringSubviewToFront:c];
                }
                if (self->_ballDock && self->_ballDock.superview == rt)
                    [rt bringSubviewToFront:self->_ballDock];
                if (self->_ball && self->_ball.superview == rt)
                    [rt bringSubviewToFront:self->_ball];
            }
        }
        /* 网页版登录页（9990）：只要它在，就必须压在音乐卡这些弹窗上面，
           球和快捷键还是要留在最前，不然点不到 */
        {
            UIView *rt = self.window.rootViewController.view;
            UIView *lg = rt ? [rt viewWithTag:9990] : nil;

            if (!lg) lg = rt ? [rt viewWithTag:9993] : nil;
            if (lg && lg.superview == rt && lg != rt.subviews.lastObject) {
                [rt bringSubviewToFront:lg];
                if (self->_ballDock && self->_ballDock.superview == rt)
                    [rt bringSubviewToFront:self->_ballDock];
                if (self->_ball && self->_ball.superview == rt)
                    [rt bringSubviewToFront:self->_ball];
            }
        }

        [self healOverlayTouch];

        if (self->_tip && self->_panel && !self->_panel.hidden) {
            NSString *txt = ACCardExpText();

            if (txt && ![self->_tip.text isEqualToString:txt]) self->_tip.text = txt;
        }

        if (tick % 5 == 0) [self installRevealGestures];
    }];
    [[NSRunLoop mainRunLoop] addTimer:gTopWatchdogTimer forMode:NSRunLoopCommonModes];
}

- (void)stopTopWatchdog
{
    if (!gTopWatchdogTimer) return;

    [gTopWatchdogTimer invalidate];
    gTopWatchdogTimer = nil;
}

- (BOOL)buildWindow
{
    UIWindow *w = nil;

    if (@available(iOS 13.0, *)) {
        UIWindowScene *scene = nil;
        for (UIScene *s in [UIApplication sharedApplication].connectedScenes) {
            if (![s isKindOfClass:[UIWindowScene class]]) continue;
            if (s.activationState == UISceneActivationStateForegroundActive) {
                scene = (UIWindowScene *)s;
                break;
            }
            if (!scene) scene = (UIWindowScene *)s;
        }
        if (scene) w = [[ACPassWindow alloc] initWithWindowScene:scene];
    }
    if (!w) w = [[ACPassWindow alloc] initWithFrame:ACScreenBounds()];

    w.rootViewController = [[ACRootVC alloc] init];
    w.windowLevel = kACOverlayLevel;
    w.backgroundColor = [UIColor clearColor];
    w.opaque = NO;
    w.hidden = NO;

    self.window = w;
    gLastUISize = ACScreenBounds().size;
    return YES;
}

#pragma mark 悬浮球

- (void)buildBall
{
    UIView *root = self.window.rootViewController.view;
    CGRect sb = ACScreenBounds();
    UIPanGestureRecognizer *pan;
    UITapGestureRecognizer *tap;
    UILongPressGestureRecognizer *lp;

    /* 重建球时先把挂在旧球上的东西真正摘掉：只置 nil 会让全屏 dim 留在窗口上吞掉所有触摸 */
    if (_ballDim) {
        [_ballDim removeFromSuperview];
        _ballDim = nil;
    }
    if (_ballDock) {
        [_ballDock removeFromSuperview];
        _ballDock = nil;
    }
    _ballPause = nil;
    _ballRipple1 = nil;
    _ballRipple2 = nil;
    _ballGlow = nil;
    _ballDockOpen = NO;

    _ball = [[UIView alloc] initWithFrame:CGRectMake(sb.size.width - 49, sb.size.height * 0.42, 39, 39)];
    _ball.backgroundColor = [UIColor clearColor];
    _ball.layer.cornerRadius = 19.5;
    _ball.layer.borderWidth = 1.0;
    _ball.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.26].CGColor;
    _ball.layer.shadowColor = [UIColor blackColor].CGColor;
    _ball.layer.shadowOpacity = 0.45;
    _ball.layer.shadowRadius = 11;
    _ball.layer.shadowOffset = CGSizeMake(0, 5);
    /* 写死投影形状，别让系统每帧去算模糊蒙版 */
    _ball.layer.shadowPath = [UIBezierPath bezierPathWithOvalInRect:_ball.bounds].CGPath;
    _ball.userInteractionEnabled = YES;

    {
        /* 玻璃底：上亮下暗的半透明，透出后面的画面 */
        CAGradientLayer *glass = [CAGradientLayer layer];

        glass.frame = _ball.bounds;
        glass.cornerRadius = 19.5;
        glass.colors = @[(id)[UIColor colorWithWhite:1.0 alpha:0.24].CGColor,
                         (id)[UIColor colorWithWhite:1.0 alpha:0.09].CGColor,
                         (id)[UIColor colorWithWhite:0.0 alpha:0.38].CGColor];
        glass.locations = @[@0.0, @0.42, @1.0];
        [_ball.layer addSublayer:glass];
    }

    _ballIcon = [[UIImageView alloc] initWithFrame:CGRectInset(_ball.bounds, 3, 3)];
    _ballIcon.image = ACBallIcon();
    _ballIcon.contentMode = UIViewContentModeScaleAspectFill;
    _ballIcon.layer.cornerRadius = 16.5;
    _ballIcon.layer.masksToBounds = YES;
    _ballIcon.userInteractionEnabled = NO;
    [_ball addSubview:_ballIcon];

    {
        /* 图标上面再压一层，让它像隔在玻璃后面 */
        CAGradientLayer *sheen = [CAGradientLayer layer];

        sheen.frame = _ball.bounds;
        sheen.cornerRadius = 19.5;
        sheen.colors = @[(id)[UIColor colorWithWhite:1.0 alpha:0.20].CGColor,
                         (id)[UIColor colorWithWhite:1.0 alpha:0.02].CGColor,
                         (id)[UIColor colorWithWhite:0.0 alpha:0.20].CGColor];
        sheen.locations = @[@0.0, @0.40, @1.0];
        [_ball.layer addSublayer:sheen];
    }

    {
        /* 左上那块球面光斑 */
        CAGradientLayer *spec = [CAGradientLayer layer];

        spec.type = kCAGradientLayerRadial;
        spec.frame = CGRectMake(5.7, 2.4, 13.0, 9.3);
        spec.startPoint = CGPointMake(0.5, 0.5);
        spec.endPoint = CGPointMake(1.0, 1.0);
        spec.colors = @[(id)[UIColor colorWithWhite:1.0 alpha:0.42].CGColor,
                        (id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor];
        spec.locations = @[@0.0, @1.0];
        [_ball.layer addSublayer:spec];
    }

    {
        /* 玻璃边缘：左上亮、右下暗的一圈（替掉原来的彩虹环） */
        CAGradientLayer *rim = [CAGradientLayer layer];
        CAShapeLayer *mask = [CAShapeLayer layer];
        UIBezierPath *path = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(0.6, 0.6, 37.8, 37.8)];

        [path appendPath:[UIBezierPath bezierPathWithOvalInRect:CGRectMake(1.6, 1.6, 35.8, 35.8)]];
        mask.frame = _ball.bounds;
        mask.path = path.CGPath;
        mask.fillRule = kCAFillRuleEvenOdd;
        rim.frame = _ball.bounds;
        rim.colors = @[(id)[UIColor colorWithWhite:1.0 alpha:0.80].CGColor,
                       (id)[UIColor colorWithWhite:1.0 alpha:0.14].CGColor,
                       (id)[UIColor colorWithWhite:1.0 alpha:0.34].CGColor];
        rim.locations = @[@0.0, @0.55, @1.0];
        rim.startPoint = CGPointMake(0.1, 0.0);
        rim.endPoint = CGPointMake(0.9, 1.0);
        rim.mask = mask;
        [_ball.layer addSublayer:rim];
    }

    pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onBallPan:)];
    [_ball addGestureRecognizer:pan];

    tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(onBallTap)];
    [_ball addGestureRecognizer:tap];

    lp = [[UILongPressGestureRecognizer alloc] initWithTarget:self
                                                       action:@selector(onBallLongPress:)];
    lp.minimumPressDuration = 0.6;
    lp.allowableMovement = 12;
    [lp requireGestureRecognizerToFail:pan];
    [_ball addGestureRecognizer:lp];

    [root addSubview:_ball];

    [self buildBallDock];
    [self updateBallRunVisual];
}

#pragma mark 球边快捷按钮与运行态

- (void)onBallTap
{
    /* 跑着的时候点球就是暂停；闲着的时候点球展开/收起两颗快捷键 */
    if (gRunning) {
        [self stopIfRunning];
        return;
    }
    [self ballDockToggle];
}

- (void)onBallDimTap:(UITapGestureRecognizer *)g
{
    [self ballDockClose];
}

- (void)onBallDockStart:(UIButton *)b
{
    [self ballDockClose];
    [self onRun];
}

- (void)onBallDockFunc:(UIButton *)b
{
    [self ballDockClose];

    if (!_panelOpen) [self togglePanel];
}

- (void)buildBallDock
{
    UIView *host = _ball.superview;
    CGRect sb = ACScreenBounds();
    NSArray *names = @[@"启动", @"功能"];
    NSArray *syms  = @[@"play.fill", @"slider.horizontal.3"];
    NSArray *fb    = @[@"\u25B6", @"\u2630"];
    CGFloat bw = 34.0;
    NSInteger i;

    if (!host) return;

    if (_ballDim) { [_ballDim removeFromSuperview]; _ballDim = nil; }
    if (_ballDock) { [_ballDock removeFromSuperview]; _ballDock = nil; }

    _ballDim = [[UIView alloc] initWithFrame:sb];
    _ballDim.tag = 7778;
    _ballDim.backgroundColor = [UIColor clearColor];
    _ballDim.hidden = YES;
    {
        UITapGestureRecognizer *t = [[UITapGestureRecognizer alloc] initWithTarget:self
                                                                          action:@selector(onBallDimTap:)];
        t.cancelsTouchesInView = YES;
        [_ballDim addGestureRecognizer:t];
    }
    [host insertSubview:_ballDim belowSubview:_ball];

    _ballDock = [[UIView alloc] initWithFrame:CGRectZero];
    _ballDock.backgroundColor = [UIColor clearColor];
    _ballDock.hidden = YES;
    [host insertSubview:_ballDock aboveSubview:_ballDim];

    for (i = 0; i < 2; i++) {
        UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
        UIImage *ic = ACSymW(syms[(NSUInteger)i], 15.0, UIImageSymbolWeightSemibold);
        UILabel *t;

        b.tag = 9520 + i;
        b.frame = CGRectMake(0, 0, bw, bw);
        /* 白 80% 的浅灰玻璃，整体 80% 不透明 */
        b.backgroundColor = [UIColor colorWithWhite:0.80 alpha:0.80];
        b.layer.cornerRadius = bw / 2.0;
        b.layer.borderWidth = 1.0;
        b.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.38].CGColor;
        b.layer.shadowColor = [UIColor blackColor].CGColor;
        b.layer.shadowOpacity = 0.34;
        b.layer.shadowRadius = 8;
        b.layer.shadowOffset = CGSizeMake(0, 3);
        if (ic) {
            [b setImage:[ic imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate]
               forState:UIControlStateNormal];
            b.tintColor = [UIColor colorWithWhite:0.10 alpha:0.92];
        } else {
            [b setTitle:fb[(NSUInteger)i] forState:UIControlStateNormal];
            [b setTitleColor:[UIColor colorWithWhite:0.10 alpha:0.92] forState:UIControlStateNormal];
            b.titleLabel.font = ACMon(14.0);
        }
        [b addTarget:self
              action:(i == 0 ? @selector(onBallDockStart:) : @selector(onBallDockFunc:))
    forControlEvents:UIControlEventTouchUpInside];
        [_ballDock addSubview:b];

        t = [self label:names[(NSUInteger)i] size:9.5
                 color:[UIColor colorWithWhite:0.10 alpha:0.92] bold:YES];
        t.tag = 9530 + i;
        t.textAlignment = NSTextAlignmentCenter;
        /* 标签同款玻璃底，跟按钮一起 80% / 80% */
        t.backgroundColor = [UIColor colorWithWhite:0.80 alpha:0.80];
        t.layer.cornerRadius = 4.0;
        t.layer.masksToBounds = YES;
        [_ballDock addSubview:t];
    }
}

- (void)ballDockLayout
{
    CGRect bf = _ball.frame;
    CGRect sb = ACScreenBounds();
    CGFloat bw = 34.0, gap = 13.0, labH = 13.0;
    BOOL toLeft = (CGRectGetMidX(bf) > sb.size.width / 2.0);
    CGFloat w = bw * 2.0 + gap + 7.0;   /* 标签比按钮宽 7，一起算进占用宽 */
    CGFloat h = bw + 2.0 + labH;
    CGFloat x = toLeft ? (bf.origin.x - gap - w) : (CGRectGetMaxX(bf) + gap);
    NSInteger i;

    if (x < 4.0) x = 4.0;
    if (x + w > sb.size.width - 4.0) x = sb.size.width - 4.0 - w;
    _ballDock.frame = CGRectMake(x, CGRectGetMidY(bf) - h / 2.0, w, h);

    for (i = 0; i < 2; i++) {
        UIButton *b = (UIButton *)[_ballDock viewWithTag:9520 + i];
        UILabel *t = (UILabel *)[_ballDock viewWithTag:9530 + i];
        CGFloat bx = toLeft ? (i == 0 ? 0.0 : bw + gap) : (i == 0 ? bw + gap : 0.0);

        b.frame = CGRectMake(bx, 0, bw, bw);
        t.frame = CGRectMake(bx - 3.5, bw + 2.0, bw + 7.0, labH);
    }
}

- (void)ballDockToggle
{
    if (_ballDockOpen) [self ballDockClose];
    else [self ballDockOpenUp];
}

- (void)ballDockOpenUp
{
    BOOL toLeft;
    CGFloat dx;

    if (!_ballDock || !_ball.superview) return;

    [self ballDockLayout];
    _ballDock.hidden = NO;
    _ballDim.hidden = NO;
    _ballDim.userInteractionEnabled = YES;
    [_ball.superview bringSubviewToFront:_ballDock];
    [_ball.superview bringSubviewToFront:_ball];
    _ballDockOpen = YES;

    toLeft = (CGRectGetMidX(_ball.frame) > ACScreenBounds().size.width / 2.0);
    dx = toLeft ? 24.0 : -24.0;
    _ballDock.alpha = 0.0;
    _ballDock.transform = CGAffineTransformMakeTranslation(dx, 0);
    [UIView animateWithDuration:0.20 delay:0.0
                        options:(UIViewAnimationOptionCurveEaseOut |
                                 UIViewAnimationOptionBeginFromCurrentState)
                     animations:^{
        _ballDock.alpha = 1.0;
        _ballDock.transform = CGAffineTransformIdentity;
    } completion:nil];
}

- (void)ballDockClose
{
    BOOL toLeft;
    CGFloat dx;

    if (_ballDim) _ballDim.hidden = YES;

    /* 兜底：重建球会把 dim 引用丢掉，残留在窗口上的那层会一直吞触摸 */
    {
        UIView *host = _ball.superview;
        UIView *v;

        for (v in host.subviews) {
            if (v.tag == 7778) {
                v.hidden = YES;
                v.userInteractionEnabled = NO;
            }
        }
    }

    if (!_ballDock || !_ballDockOpen) return;

    _ballDockOpen = NO;
    toLeft = (CGRectGetMidX(_ball.frame) > ACScreenBounds().size.width / 2.0);
    dx = toLeft ? 18.0 : -18.0;
    [UIView animateWithDuration:0.14 delay:0.0
                        options:(UIViewAnimationOptionCurveEaseIn |
                                 UIViewAnimationOptionBeginFromCurrentState)
                     animations:^{
        _ballDock.alpha = 0.0;
        _ballDock.transform = CGAffineTransformMakeTranslation(dx, 0);
    } completion:^(BOOL fin) {
        if (!_ballDockOpen && _ballDock) {
            _ballDock.hidden = YES;
            _ballDock.transform = CGAffineTransformIdentity;
        }
    }];
}

- (CAShapeLayer *)ballRippleLayer
{
    CAShapeLayer *l = [CAShapeLayer layer];

    l.frame = _ball.bounds;
    l.path = [UIBezierPath bezierPathWithOvalInRect:CGRectInset(_ball.bounds, 0.8, 0.8)].CGPath;
    l.fillColor = [UIColor clearColor].CGColor;
    l.strokeColor = [UIColor colorWithWhite:1.0 alpha:0.92].CGColor;
    l.lineWidth = 1.6;
    l.opacity = 0.0;
    return l;
}

- (CAAnimationGroup *)ballRippleAnim:(CFTimeInterval)delay
{
    CABasicAnimation *sc = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
    CABasicAnimation *op = [CABasicAnimation animationWithKeyPath:@"opacity"];
    CAAnimationGroup *g = [CAAnimationGroup animation];

    sc.fromValue = @1.0;
    sc.toValue = @1.62;
    op.fromValue = @0.90;
    op.toValue = @0.0;
    g.animations = @[sc, op];
    g.duration = 1.8;
    g.repeatCount = HUGE_VALF;
    g.beginTime = CACurrentMediaTime() + delay;
    g.removedOnCompletion = NO;
    return g;
}

- (void)updateBallRunVisual
{
    CGFloat bw;

    if (!_ball) return;
    bw = _ball.bounds.size.width;

    if (!_ballPause) {
        CGFloat d = bw * 0.5;
        CGFloat barW = MAX(2.2, d * 0.155);
        CGFloat barH = d * 0.58;
        CGFloat gap = d * 0.13;
        CGFloat x0 = (d - (barW * 2.0 + gap)) / 2.0;
        NSInteger i;

        _ballPause = [[UIView alloc] initWithFrame:CGRectMake((bw - d) / 2.0,
                                                             (_ball.bounds.size.height - d) / 2.0,
                                                             d, d)];
        _ballPause.backgroundColor = [UIColor clearColor];
        _ballPause.userInteractionEnabled = NO;
        _ballPause.hidden = YES;
        for (i = 0; i < 2; i++) {
            UIView *bar = [[UIView alloc] initWithFrame:CGRectMake(x0 + i * (barW + gap),
                                                                  (d - barH) / 2.0, barW, barH)];

            bar.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.80];
            bar.layer.cornerRadius = barW / 2.0;
            bar.layer.shadowColor = [UIColor blackColor].CGColor;
            bar.layer.shadowOpacity = 0.45;
            bar.layer.shadowRadius = 2.0;
            bar.layer.shadowOffset = CGSizeZero;
            [_ballPause addSubview:bar];
        }
        [_ball addSubview:_ballPause];
    }

    if (!_ballRipple1) {
        _ballRipple1 = [self ballRippleLayer];
        _ballRipple2 = [self ballRippleLayer];
        [_ball.layer addSublayer:_ballRipple1];
        [_ball.layer addSublayer:_ballRipple2];
    }

    if (!_ballGlow) {
        _ballGlow = [CALayer layer];
        _ballGlow.frame = _ball.bounds;
        _ballGlow.cornerRadius = bw / 2.0;
        _ballGlow.backgroundColor = [UIColor colorWithWhite:1.0 alpha:1.0].CGColor;
        _ballGlow.opacity = 0.0;
        [_ball.layer addSublayer:_ballGlow];
    }

    if (gRunning) {
        _ballPause.hidden = NO;
        if (![_ballRipple1 animationForKey:@"ripple"]) {
            [_ballRipple1 addAnimation:[self ballRippleAnim:0.0] forKey:@"ripple"];
            [_ballRipple2 addAnimation:[self ballRippleAnim:0.9] forKey:@"ripple"];
        }
        if (![_ballGlow animationForKey:@"breath"]) {
            CABasicAnimation *b = [CABasicAnimation animationWithKeyPath:@"opacity"];

            b.fromValue = @0.02;
            b.toValue = @0.15;
            b.duration = 1.8;
            b.autoreverses = YES;
            b.repeatCount = HUGE_VALF;
            b.removedOnCompletion = NO;
            [_ballGlow addAnimation:b forKey:@"breath"];
        }
    } else {
        _ballPause.hidden = YES;
        [_ballRipple1 removeAllAnimations];
        [_ballRipple1 setOpacity:0.0];
        [_ballRipple2 removeAllAnimations];
        [_ballRipple2 setOpacity:0.0];
        [_ballGlow removeAllAnimations];
        _ballGlow.opacity = 0.0;
    }
}

- (void)onToggleFail:(UIButton *)b
{
    id step = objc_getAssociatedObject(b, "step");
    BOOL cur;

    if (![step isKindOfClass:[NSDictionary class]]) return;

    cur = ([(NSDictionary *)step objectForKey:@"failOn"] == nil)
        ? YES
        : [[(NSDictionary *)step objectForKey:@"failOn"] boolValue];
    [(NSMutableDictionary *)step setObject:@(!cur) forKey:@"failOn"];
    if (!cur && gEditTarget && (id)gEditTarget == (id)[(NSDictionary *)step objectForKey:@"fail"]) {
        gEditTarget = nil;
        gEditTargetName = nil;
    }
    ACSaveScript();
    [self refreshList];
    [self setHUD:(cur ? @"识图失败：失败分支已关" : @"识图失败：失败分支已开")];
}

- (void)onToggleFold:(UIButton *)b
{
    id step = objc_getAssociatedObject(b, "step");

    if (!step) return;

    ACToggleFold(step);
    [self refreshList];
}

- (void)onBallPan:(UIPanGestureRecognizer *)g
{
    CGPoint d = [g translationInView:self.window];
    CGRect f = _ball.frame;
    CGRect vis = ACOverlayVisibleRect(self.window);

    if (g.state == UIGestureRecognizerStateBegan) [self ballDockClose];

    f.origin.x += d.x;
    f.origin.y += d.y;
    if (f.origin.x < vis.origin.x) f.origin.x = vis.origin.x;
    if (f.origin.y < vis.origin.y + 24) f.origin.y = vis.origin.y + 24;
    if (CGRectGetMaxX(f) > CGRectGetMaxX(vis)) {
        f.origin.x = CGRectGetMaxX(vis) - f.size.width;
    }
    if (CGRectGetMaxY(f) > CGRectGetMaxY(vis) - 24) {
        f.origin.y = CGRectGetMaxY(vis) - 24 - f.size.height;
    }

    _ball.frame = f;
    [g setTranslation:CGPointZero inView:self.window];

    if (g.state == UIGestureRecognizerStateEnded ||
        g.state == UIGestureRecognizerStateCancelled ||
        g.state == UIGestureRecognizerStateFailed) {
        [self snapBallToEdge:YES];
    } else {
        [self layoutPanel];
    }
}

- (void)snapBallToEdge:(BOOL)animated
{
    CGRect vis;
    CGRect f;
    CGFloat x;

    if (!_ball) return;

    vis = ACOverlayVisibleRect(self.window);
    f = _ball.frame;

    if (CGRectGetMidX(f) < CGRectGetMidX(vis)) {
        x = vis.origin.x + 8.0;
    } else {
        x = CGRectGetMaxX(vis) - f.size.width - 8.0;
    }
    if (x < vis.origin.x) x = vis.origin.x;

    f.origin.x = x;
    if (f.origin.y < vis.origin.y + 24) f.origin.y = vis.origin.y + 24;
    if (CGRectGetMaxY(f) > CGRectGetMaxY(vis) - 24) {
        f.origin.y = CGRectGetMaxY(vis) - 24 - f.size.height;
    }

    if (animated) {
        [UIView animateWithDuration:0.18
                              delay:0
                            options:UIViewAnimationOptionCurveEaseOut |
                                    UIViewAnimationOptionBeginFromCurrentState
                         animations:^{
            _ball.frame = f;
        } completion:^(BOOL finished) {
            [self layoutPanel];
        }];
    } else {
        _ball.frame = f;
        [self layoutPanel];
    }
}

/* 悬浮球永远压在面板之上；面板盖到球时，把球挪到面板外最近的一侧 */
- (void)keepBallClearOfPanel:(BOOL)animated
{
    (void)animated;

    /* 球只负责永远画在最上层，不再被面板挤走 */
    if (!_ball || !_ball.superview) return;
    [_ball.superview bringSubviewToFront:_ball];
}

#pragma mark 面板

- (UILabel *)label:(NSString *)text size:(CGFloat)size color:(UIColor *)color bold:(BOOL)bold
{
    UILabel *l = [[UILabel alloc] init];
    l.text = text;
    l.textColor = color;
    l.font = bold ? [UIFont boldSystemFontOfSize:size] : [UIFont systemFontOfSize:size];
    return l;
}

static UIColor *ACBlue(void)   { return [UIColor colorWithRed:0.29 green:0.55 blue:1.00 alpha:1.0]; }
static UIColor *ACOrange(void) { return [UIColor colorWithRed:0.97 green:0.66 blue:0.29 alpha:1.0]; }
static UIColor *ACPurple(void) { return [UIColor colorWithRed:0.60 green:0.47 blue:0.99 alpha:1.0]; }
static UIImage *ACSym(NSString *nm)
{
    if (![nm isKindOfClass:[NSString class]] || !nm.length) return nil;

    if (@available(iOS 13.0, *)) {
        return [UIImage systemImageNamed:nm];
    }
    return nil;
}

static UIImage *ACSymW(NSString *nm, CGFloat pt, UIImageSymbolWeight wt)
{
    if (![nm isKindOfClass:[NSString class]] || !nm.length) return nil;

    if (@available(iOS 13.0, *)) {
        UIImageSymbolConfiguration *cfg =
            [UIImageSymbolConfiguration configurationWithPointSize:pt weight:wt];

        return [UIImage systemImageNamed:nm withConfiguration:cfg];
    }
    return nil;
}

/* 铅笔 + 笔尖画出的那条短横线：提示这里点一下能改名 */
/* ---- 圆键内荧光：按键自己的颜色在圆内铺一层径向渐变，只亮在圆圈里 ---- */
static void ACInnerGlow(UIView *v, UIColor *col, CGFloat corner)
{
    CAGradientLayer *g;
    CGFloat r = 0.0, gg = 0.0, b = 0.0, a = 1.0;
    NSMutableArray *old;

    if (!v || corner <= 0.5) return;
    if (![col isKindOfClass:[UIColor class]]) col = v.backgroundColor;
    if (![col isKindOfClass:[UIColor class]]) return;
    if (![col getRed:&r green:&gg blue:&b alpha:&a]) {
        CGFloat wv = 1.0;

        if (![col getWhite:&wv alpha:&a]) return;
        r = gg = b = wv;
    }
    old = [NSMutableArray array];
    for (CALayer *ly in [v.layer.sublayers copy]) {
        if ([ly.name isEqualToString:@"acInnerGlow"]) [old addObject:ly];
    }
    for (CALayer *ly in old) [ly removeFromSuperlayer];

    g = [CAGradientLayer layer];
    g.name = @"acInnerGlow";
    g.type = kCAGradientLayerRadial;
    g.frame = CGRectMake(0, 0, corner * 2.0, corner * 2.0);
    g.colors = @[(id)[UIColor colorWithRed:MIN(1.0, r + (1.0 - r) * 0.72)
                                     green:MIN(1.0, gg + (1.0 - gg) * 0.72)
                                      blue:MIN(1.0, b + (1.0 - b) * 0.72)
                                     alpha:0.85].CGColor,
                 (id)[UIColor colorWithRed:r green:gg blue:b alpha:0.34].CGColor,
                 (id)[col colorWithAlphaComponent:0.0].CGColor];
    g.locations = @[@0.0, @0.52, @1.0];
    g.startPoint = CGPointMake(0.5, 0.5);
    g.endPoint = CGPointMake(1.0, 1.0);
    g.cornerRadius = corner;
    g.masksToBounds = YES;
    [v.layer insertSublayer:g atIndex:0];
    v.layer.masksToBounds = YES;
}

static UIView *ACPencilMark(CGFloat sz, UIColor *col)
{
    UIView *v;
    UIBezierPath *p;
    CAShapeLayer *sl;
    CGPoint tip, tail, n;
    CGFloat dx, dy, len, ux, uy, h, k, pad;

    if (sz < 4.0) sz = 4.0;

    /* 左边留出一点，横线才能画画长 */
    pad = sz * 0.28;

    v = [[UIView alloc] initWithFrame:CGRectMake(0, 0, sz + pad, sz)];
    v.backgroundColor = [UIColor clearColor];
    v.userInteractionEnabled = NO;

    tip = CGPointMake(sz * 0.26 + pad, sz * 0.78);
    tail = CGPointMake(sz * 0.74 + pad, sz * 0.30);
    dx = tail.x - tip.x;
    dy = tail.y - tip.y;
    len = sqrt(dx * dx + dy * dy);
    if (len < 1.0) len = 1.0;
    ux = dx / len;
    uy = dy / len;
    h = sz * 0.115;
    n = CGPointMake(-uy * h, ux * h);
    k = len * 0.22;

    p = [UIBezierPath bezierPath];
    [p moveToPoint:tip];
    [p addLineToPoint:CGPointMake(tip.x + ux * k + n.x, tip.y + uy * k + n.y)];
    [p addLineToPoint:CGPointMake(tail.x + n.x, tail.y + n.y)];
    [p addLineToPoint:CGPointMake(tail.x - n.x, tail.y - n.y)];
    [p addLineToPoint:CGPointMake(tip.x + ux * k - n.x, tip.y + uy * k - n.y)];
    [p closePath];

    /* 笔尖下方那一笔：线稿风格，也走描边 */
    {
        UIBezierPath *bp = [UIBezierPath bezierPath];

        [bp moveToPoint:CGPointMake(sz * 0.02, tip.y)];
        [bp addLineToPoint:CGPointMake(tip.x + sz * 0.02, tip.y)];
        [p appendPath:bp];
    }

    sl = [CAShapeLayer layer];
    sl.frame = v.bounds;
    sl.path = p.CGPath;
    sl.fillColor = [UIColor clearColor].CGColor;
    sl.strokeColor = col.CGColor;
    sl.lineWidth = MAX(1.0, sz * 0.075);
    sl.lineJoin = kCALineJoinRound;
    sl.lineCap = kCALineCapRound;
    [v.layer addSublayer:sl];

    return v;
}

/* 两个方块居中叠加：窗中窗，放在关闭键左边 */
/* 框选四角的 L 形折角：8 根细条 */
static NSArray *ACCornerRects(CGFloat w, CGFloat h, CGFloat len, CGFloat ins,
                              CGFloat th)
{
    return @[
        [NSValue valueWithCGRect:CGRectMake(ins, ins, len, th)],
        [NSValue valueWithCGRect:CGRectMake(ins, ins, th, len)],
        [NSValue valueWithCGRect:CGRectMake(w - ins - len, ins, len, th)],
        [NSValue valueWithCGRect:CGRectMake(w - ins - th, ins, th, len)],
        [NSValue valueWithCGRect:CGRectMake(ins, h - ins - th, len, th)],
        [NSValue valueWithCGRect:CGRectMake(ins, h - ins - len, th, len)],
        [NSValue valueWithCGRect:CGRectMake(w - ins - len, h - ins - th, len, th)],
        [NSValue valueWithCGRect:CGRectMake(w - ins - th, h - ins - len, th, len)]
    ];
}

static UIView *ACStackBoxMark(CGFloat sz, UIColor *col)
{
    UIView *v;
    CAShapeLayer *sl;
    UIBezierPath *p;
    CGFloat lw, inset, inner, io;

    if (sz < 6.0) sz = 6.0;

    lw = sz * 0.085;
    if (lw < 1.2) lw = 1.2;
    inset = lw / 2.0;

    inner = sz * 0.46;
    io = (sz - inner) / 2.0;

    v = [[UIView alloc] initWithFrame:CGRectMake(0, 0, sz, sz)];
    v.backgroundColor = [UIColor clearColor];
    v.userInteractionEnabled = NO;

    p = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(inset, inset, sz - lw, sz - lw)
                                    cornerRadius:sz * 0.12];
    [p appendPath:[UIBezierPath bezierPathWithRoundedRect:CGRectMake(io, io, inner, inner)
                                              cornerRadius:sz * 0.07]];

    sl = [CAShapeLayer layer];
    sl.frame = v.bounds;
    sl.path = p.CGPath;
    sl.fillColor = [UIColor clearColor].CGColor;
    sl.strokeColor = col.CGColor;
    sl.lineWidth = lw;
    [v.layer addSublayer:sl];

    return v;
}

/* ---- HUD 主题：黑底 + 荧光绿细线 + 等宽字 ---- */
static UIColor *ACInk(void)    { return [UIColor colorWithRed:0.024 green:0.030 blue:0.048 alpha:1.0]; }
static UIColor *ACNeon(void)   { return [UIColor colorWithRed:0.24 green:0.72 blue:1.00 alpha:1.0]; }
static UIColor *ACGreen(void)  { return [UIColor colorWithRed:0.30 green:0.80 blue:1.00 alpha:1.0]; }
static UIColor *ACRedC(void)   { return [UIColor colorWithRed:1.00 green:0.34 blue:0.38 alpha:1.0]; }
static UIColor *ACCyan(void)   { return [UIColor colorWithRed:0.24 green:0.90 blue:0.86 alpha:1.0]; }

/* ---- 黑蓝玻璃主题：深蓝黑底 + 冷蓝白描边，保持半透明 ---- */
static UIColor *ACGlassTint(void) { return [UIColor colorWithRed:0.30 green:0.32 blue:0.37 alpha:1.0]; }
static UIColor *ACGlassEdge(void) { return [UIColor colorWithRed:0.90 green:0.93 blue:0.99 alpha:0.55]; }
/* ---- 主面板专属：深灰玻璃（不掺蓝），弹窗仍走上面的亮蓝 ---- */
static UIColor *ACPanelTint(void) { return [UIColor colorWithRed:0.228 green:0.232 blue:0.242 alpha:1.0]; }
static UIColor *ACPanelEdge(void) { return [UIColor colorWithRed:0.86 green:0.88 blue:0.92 alpha:0.36]; }
static UIColor *ACPanelGrey(void) { return [UIColor colorWithRed:0.62 green:0.65 blue:0.70 alpha:1.0]; }
static UIColor *ACPanelLite(void) { return [UIColor colorWithRed:0.74 green:0.77 blue:0.82 alpha:1.0]; }

/* 等宽字体走 Menlo，避开 iOS 13 才有的 monospacedSystemFontOfSize:weight:
   （部署目标是 iOS 12，用新 API 会被可用性检查拦成 error） */
static UIFont *ACMonFace(CGFloat sz, BOOL bold)
{
    UIFont *f = [UIFont fontWithName:(bold ? @"Menlo-Bold" : @"Menlo") size:sz];

    if (f) return f;
    return [UIFont systemFontOfSize:sz weight:(bold ? UIFontWeightBold : UIFontWeightMedium)];
}

static UIFont *ACMon(CGFloat sz)
{
    return ACMonFace(sz, NO);
}

/* 顶部标题用：等宽 + 略粗，字重比正文重一档 */
static UIFont *ACMonBold(CGFloat sz)
{
    return ACMonFace(sz, YES);
}

static void ACAllowOpenURLFor(double sec)
{
    gURLBypassUntil = CFAbsoluteTimeGetCurrent() + sec;
}

static BOOL ACURLShouldBlock(NSURL *u)
{
    NSString *sc;

    if (!gBlockBrowserJump) return NO;
    if (CFAbsoluteTimeGetCurrent() < gURLBypassUntil) return NO;
    if (![u isKindOfClass:[NSURL class]]) return NO;

    sc = [[u scheme] lowercaseString];
    if (sc.length == 0) return NO;

    if ([sc isEqualToString:@"http"] || [sc isEqualToString:@"https"] ||
        [sc isEqualToString:@"mailto"] ||
        [sc isEqualToString:@"itms"] || [sc isEqualToString:@"itms-apps"] ||
        [sc isEqualToString:@"itms-appss"] || [sc isEqualToString:@"itms-services"] ||
        [sc isEqualToString:@"appstore"] || [sc isEqualToString:@"x-apple-appstore"]) {
        return YES;
    }

    {
        NSString *host = [[u host] lowercaseString];

        if ([host isEqualToString:@"apps.apple.com"] ||
            [host isEqualToString:@"itunes.apple.com"] ||
            [host isEqualToString:@"appsto.re"]) {
            return YES;
        }
    }
    return NO;
}

static BOOL ACBlockActive(void)
{
    if (!gBlockBrowserJump) return NO;
    if (CFAbsoluteTimeGetCurrent() < gURLBypassUntil) return NO;
    return YES;
}

static void ACReportBlocked(NSURL *u)
{
    static CFAbsoluteTime last = 0;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();

    if (now - last < 2.0) return;
    last = now;

    dispatch_async(dispatch_get_main_queue(), ^{
        ACManager *m = (ACManager *)gUI;

        if (m) [m setHUD:@"已拦截跳转（可在设置里关）"];
    });
}

static BOOL acOpenURL1(id self, SEL _cmd, NSURL *u)
{
    if (ACURLShouldBlock(u)) {
        ACReportBlocked(u);
        return NO;
    }
    if (!gOrigOpenURL) return NO;
    return ((BOOL (*)(id, SEL, NSURL *))gOrigOpenURL)(self, _cmd, u);
}

static void acOpenURL3(id self, SEL _cmd, NSURL *u, NSDictionary *opt, void (^completion)(BOOL))
{
    if (ACURLShouldBlock(u)) {
        ACReportBlocked(u);
        if (completion) completion(NO);
        return;
    }
    if (!gOrigOpenURL3) {
        if (completion) completion(NO);
        return;
    }
    ((void (*)(id, SEL, NSURL *, NSDictionary *, void (^)(BOOL)))gOrigOpenURL3)(self, _cmd, u, opt, completion);
}

static BOOL acCanOpenURL1(id self, SEL _cmd, NSURL *u)
{
    if (ACURLShouldBlock(u)) return NO;
    if (!gOrigCanOpenURL) return NO;
    return ((BOOL (*)(id, SEL, NSURL *))gOrigCanOpenURL)(self, _cmd, u);
}

static IMP gOrigLSOpen = NULL;
static IMP gOrigLSOpenSensitive = NULL;

static BOOL acLSOpen(id self, SEL _cmd, NSURL *u, id opt)
{
    if (ACURLShouldBlock(u)) {
        ACReportBlocked(u);
        return NO;
    }
    if (!gOrigLSOpen) return NO;
    return ((BOOL (*)(id, SEL, NSURL *, id))gOrigLSOpen)(self, _cmd, u, opt);
}

static BOOL acLSOpenSensitive(id self, SEL _cmd, NSURL *u, id opt)
{
    if (ACURLShouldBlock(u)) {
        ACReportBlocked(u);
        return NO;
    }
    if (!gOrigLSOpenSensitive) return NO;
    return ((BOOL (*)(id, SEL, NSURL *, id))gOrigLSOpenSensitive)(self, _cmd, u, opt);
}

static void ACInstallLSBlock(void)
{
    Class ls = NSClassFromString(@"LSApplicationWorkspace");
    Method m;

    if (!ls) {
        dlopen("/System/Library/PrivateFrameworks/MobileCoreServices.framework/MobileCoreServices", RTLD_LAZY);
        dlopen("/System/Library/PrivateFrameworks/CoreServices.framework/CoreServices", RTLD_LAZY);
        ls = NSClassFromString(@"LSApplicationWorkspace");
    }
    if (!ls) return;

    m = class_getInstanceMethod(ls, sel_registerName("openURL:withOptions:"));
    if (m) {
        gOrigLSOpen = method_getImplementation(m);
        method_setImplementation(m, (IMP)acLSOpen);
    }

    m = class_getInstanceMethod(ls, sel_registerName("openSensitiveURL:withOptions:"));
    if (m) {
        gOrigLSOpenSensitive = method_getImplementation(m);
        method_setImplementation(m, (IMP)acLSOpenSensitive);
    }
}

static BOOL ACIsBlockedController(id vc)
{
    Class sf = NSClassFromString(@"SFSafariViewController");
    Class sk = NSClassFromString(@"SKStoreProductViewController");

    if (!vc) return NO;
    if (sf && [vc isKindOfClass:sf]) return YES;
    if (sk && [vc isKindOfClass:sk]) return YES;

    return NO;
}

static IMP gOrigPresent = NULL;
static IMP gOrigPush = NULL;

static void acPresentVC(id self, SEL _cmd, UIViewController *vc, BOOL animated, void (^completion)(void))
{
    if (ACBlockActive() && ACIsBlockedController(vc)) {
        ACReportBlocked(nil);
        if (completion) completion();
        return;
    }
    if (!gOrigPresent) return;
    ((void (*)(id, SEL, UIViewController *, BOOL, void (^)(void)))gOrigPresent)(self, _cmd, vc, animated, completion);
}

static void acPushVC(id self, SEL _cmd, UIViewController *vc, BOOL animated)
{
    if (ACBlockActive() && ACIsBlockedController(vc)) {
        ACReportBlocked(nil);
        return;
    }
    if (!gOrigPush) return;
    ((void (*)(id, SEL, UIViewController *, BOOL))gOrigPush)(self, _cmd, vc, animated);
}

static IMP gOrigWKLoad = NULL;
static IMP gOrigUIWebLoad = NULL;

static id acWKLoadRequest(id self, SEL _cmd, NSURLRequest *req)
{
    if (ACBlockActive() && ACURLShouldBlock([req URL])) {
        ACReportBlocked([req URL]);
        return nil;
    }
    if (!gOrigWKLoad) return nil;
    return ((id (*)(id, SEL, NSURLRequest *))gOrigWKLoad)(self, _cmd, req);
}

static void acUIWebLoadRequest(id self, SEL _cmd, NSURLRequest *req)
{
    if (ACBlockActive() && ACURLShouldBlock([req URL])) {
        ACReportBlocked([req URL]);
        return;
    }
    if (!gOrigUIWebLoad) return;
    ((void (*)(id, SEL, NSURLRequest *))gOrigUIWebLoad)(self, _cmd, req);
}

static void ACInstallViewBlock(void)
{
    Class vc = [UIViewController class];
    Class wk = NSClassFromString(@"WKWebView");
    Class uw = NSClassFromString(@"UIWebView");
    Method m;

    m = class_getInstanceMethod(vc, sel_registerName("presentViewController:animated:completion:"));
    if (m) {
        gOrigPresent = method_getImplementation(m);
        method_setImplementation(m, (IMP)acPresentVC);
    }

    m = class_getInstanceMethod([UINavigationController class], sel_registerName("pushViewController:animated:"));
    if (m) {
        gOrigPush = method_getImplementation(m);
        method_setImplementation(m, (IMP)acPushVC);
    }

    if (!wk) {
        dlopen("/System/Library/Frameworks/WebKit.framework/WebKit", RTLD_LAZY);
        wk = NSClassFromString(@"WKWebView");
    }
    if (wk) {
        m = class_getInstanceMethod(wk, sel_registerName("loadRequest:"));
        if (m) {
            gOrigWKLoad = method_getImplementation(m);
            method_setImplementation(m, (IMP)acWKLoadRequest);
        }
    }

    if (uw) {
        m = class_getInstanceMethod(uw, sel_registerName("loadRequest:"));
        if (m) {
            gOrigUIWebLoad = method_getImplementation(m);
            method_setImplementation(m, (IMP)acUIWebLoadRequest);
        }
    }
}

static void ACInstallURLBlock(void)
{
    static BOOL done = NO;
    Class cls;
    Method m;

    if (done) return;
    done = YES;

    cls = [UIApplication class];

    m = class_getInstanceMethod(cls, @selector(openURL:));
    if (m) {
        gOrigOpenURL = method_getImplementation(m);
        method_setImplementation(m, (IMP)acOpenURL1);
    }

    m = class_getInstanceMethod(cls, NSSelectorFromString(@"openURL:options:completionHandler:"));
    if (m) {
        gOrigOpenURL3 = method_getImplementation(m);
        method_setImplementation(m, (IMP)acOpenURL3);
    }

    m = class_getInstanceMethod(cls, @selector(canOpenURL:));
    if (m) {
        gOrigCanOpenURL = method_getImplementation(m);
        method_setImplementation(m, (IMP)acCanOpenURL1);
    }

    ACInstallLSBlock();
    ACInstallViewBlock();
}

static BOOL ACOpenAppByBundleID(NSString *bid)
{
    Class ls;
    id ws;
    SEL sel;
    BOOL (*fn)(id, SEL, NSString *);

    if (![bid isKindOfClass:[NSString class]] || bid.length == 0) return NO;

    ls = NSClassFromString(@"LSApplicationWorkspace");
    if (!ls) return NO;

    ws = [ls performSelector:NSSelectorFromString(@"defaultWorkspace")];
    if (!ws) return NO;

    sel = NSSelectorFromString(@"openApplicationWithBundleID:");
    if (![ws respondsToSelector:sel]) return NO;

    fn = (BOOL (*)(id, SEL, NSString *))[ws methodForSelector:sel];
    if (!fn) return NO;

    return fn(ws, sel, bid);
}

static NSData *ACSilentWAV(void)
{
    NSMutableData *d = [NSMutableData dataWithCapacity:8044];
    uint32_t riffLen = 36 + 8000;
    uint32_t fmtLen = 16;
    uint32_t rate = 8000;
    uint32_t byteRate = 16000;
    uint32_t dataLen = 8000;
    uint16_t fmt = 1, ch = 1, align = 2, bits = 16;
    unsigned char zero[8000];

    memset(zero, 0, sizeof(zero));

    [d appendBytes:"RIFF" length:4];
    [d appendBytes:&riffLen length:4];
    [d appendBytes:"WAVEfmt " length:8];
    [d appendBytes:&fmtLen length:4];
    [d appendBytes:&fmt length:2];
    [d appendBytes:&ch length:2];
    [d appendBytes:&rate length:4];
    [d appendBytes:&byteRate length:4];
    [d appendBytes:&align length:2];
    [d appendBytes:&bits length:2];
    [d appendBytes:"data" length:4];
    [d appendBytes:&dataLen length:4];
    [d appendBytes:zero length:sizeof(zero)];
    return d;
}

static id ACSystemVolumeController(void)
{
    static Class cls = nil;

    if (!cls) {
        cls = NSClassFromString(@"AVSystemController");
        if (!cls) {
            dlopen("/System/Library/PrivateFrameworks/MediaToolbox.framework/MediaToolbox", RTLD_LAZY);
            dlopen("/System/Library/PrivateFrameworks/Celestial.framework/Celestial", RTLD_LAZY);
            cls = NSClassFromString(@"AVSystemController");
        }
    }
    if (!cls) return nil;
    return ((id (*)(id, SEL))objc_msgSend)((id)cls, sel_registerName("sharedAVSystemController"));
}

static BOOL ACSetSystemVolume(CGFloat v)
{
    id ctl = ACSystemVolumeController();

    if (!ctl) return NO;
    if (![ctl respondsToSelector:sel_registerName("setVolumeTo:forCategory:")]) return NO;

    return ((BOOL (*)(id, SEL, float, id))objc_msgSend)(ctl,
        sel_registerName("setVolumeTo:forCategory:"), (float)v, @"Audio/Video");
}

- (UIColor *)lighten:(UIColor *)c
{
    CGFloat r = 0, g = 0, b = 0, a = 1;

    if (![c getRed:&r green:&g blue:&b alpha:&a]) return c;
    return [UIColor colorWithRed:MIN(1.0, r + 0.14)
                           green:MIN(1.0, g + 0.09)
                            blue:MIN(1.0, b + 0.03)
                           alpha:a];
}

- (UIView *)glassCard:(CGRect)f radius:(CGFloat)r tint:(UIColor *)tint
{
    UIView *v = [[UIView alloc] initWithFrame:f];

    v.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.018];
    v.layer.cornerRadius = MIN(r, 12.0);
    v.layer.borderWidth = 1.0;
    v.layer.borderColor = [ACPanelGrey() colorWithAlphaComponent:(tint ? 0.34 : 0.18)].CGColor;
    v.layer.masksToBounds = YES;

    if (tint) {
        CAGradientLayer *g = [CAGradientLayer layer];

        g.frame = CGRectMake(0, 0, f.size.width, f.size.height);
        g.colors = @[(id)[tint colorWithAlphaComponent:0.13].CGColor,
                     (id)[tint colorWithAlphaComponent:0.02].CGColor,
                     (id)[tint colorWithAlphaComponent:0.0].CGColor];
        g.locations = @[@0.0, @0.45, @1.0];
        g.startPoint = CGPointMake(0.0, 0.0);
        g.endPoint = CGPointMake(1.0, 0.95);
        [v.layer insertSublayer:g atIndex:0];
    }
    return v;
}

- (UIView *)gradBadge:(CGRect)f text:(NSString *)txt color:(UIColor *)c
{
    UIView *v = [[UIView alloc] initWithFrame:f];
    CAGradientLayer *g = [CAGradientLayer layer];
    UILabel *l;

    v.layer.cornerRadius = f.size.width / 2.0;
    v.layer.masksToBounds = YES;
    v.layer.borderWidth = 1.0;
    v.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.16].CGColor;
    v.userInteractionEnabled = NO;

    g.frame = CGRectMake(0, 0, f.size.width, f.size.height);
    g.colors = @[(id)[self lighten:c].CGColor, (id)c.CGColor];
    g.startPoint = CGPointMake(0.15, 0.0);
    g.endPoint = CGPointMake(0.85, 1.0);
    [v.layer addSublayer:g];

    l = [self label:txt size:MAX(8.0, f.size.width * 0.33) color:[UIColor whiteColor] bold:YES];
    l.textAlignment = NSTextAlignmentCenter;
    l.frame = CGRectMake(0, 0, f.size.width, f.size.height);
    l.userInteractionEnabled = NO;
    [v addSubview:l];
    return v;
}

- (UIButton *)roundButton:(NSString *)glyph color:(UIColor *)color action:(SEL)sel
{
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    CAGradientLayer *sheen = [CAGradientLayer layer];

    [b setTitle:glyph forState:UIControlStateNormal];
    [b setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.97] forState:UIControlStateNormal];
    b.titleLabel.font = ACMon(18.0);
    b.backgroundColor = [color colorWithAlphaComponent:0.50];
    b.layer.cornerRadius = 23;
    b.layer.masksToBounds = YES;
    b.layer.borderWidth = 1.5;
    b.layer.borderColor = color.CGColor;

    (void)sheen;

    [b addTarget:self action:sel forControlEvents:UIControlEventTouchUpInside];
    ACInnerGlow(b, color, 23.0);
    return b;
}

- (NSString *)dockPos
{
    NSString *p = [[NSUserDefaults standardUserDefaults] stringForKey:@"AC_dock_pos"];

    if (![p isKindOfClass:[NSString class]]) return @"bottom";
    if (![@[@"bottom", @"top", @"left", @"right"] containsObject:p]) return @"bottom";
    return p;
}

- (NSString *)dockDesc
{
    NSString *p = [self dockPos];

    if ([p isEqualToString:@"top"]) return @"当前：顶部横排";
    if ([p isEqualToString:@"left"]) return @"当前：左侧竖排";
    if ([p isEqualToString:@"right"]) return @"当前：右侧竖排";
    return @"当前：底部横排";
}

- (void)buildPanel
{
    CGRect sb = ACScreenBounds();
    CGFloat w, h;
    UIButton *setBtn;
    UIView *shade, *closeRing;
    UILabel *title, *sub;
    int i;

    /* 每次开 App 都按 460×360 / 90% 起面板；位置仍沿用上次的 */
    w = 460.0;
    h = 360.0;

    {
        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];

        if ([ud integerForKey:@"AC_geo_ver"] < 3) {
            [ud setInteger:3 forKey:@"AC_geo_ver"];
            [ud setDouble:460.0 forKey:@"AC_panel_w"];
            [ud setDouble:360.0 forKey:@"AC_panel_h"];
            [ud setDouble:0.90 forKey:@"AC_panel_scale"];
            [ud synchronize];
        }
    }

    _panel = [[UIView alloc] initWithFrame:CGRectMake((sb.size.width - w) / 2,
                                                      (sb.size.height - h) / 2, w, h)];
    _panel.tag = 9760;                 /* 唯一允许接管大面积区域的东西 */
    _panel.backgroundColor = [UIColor clearColor];
    _panel.layer.cornerRadius = 20;
    _panel.layer.shadowColor = [UIColor blackColor].CGColor;
    _panel.layer.shadowOpacity = 0.55;
    _panel.layer.shadowRadius = 26;
    _panel.layer.shadowOffset = CGSizeMake(0, 16);
    _panel.hidden = YES;

    _panelInner = [[UIView alloc] initWithFrame:_panel.bounds];
    _panelInner.layer.cornerRadius = 20;
    _panelInner.layer.masksToBounds = YES;
    _panelInner.layer.borderWidth = 1.0;
    _panelInner.layer.borderColor = ACPanelEdge().CGColor;
    [_panel addSubview:_panelInner];

    shade = [[UIView alloc] initWithFrame:_panelInner.bounds];
    shade.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    shade.backgroundColor = [ACPanelTint() colorWithAlphaComponent:0.74];
    shade.userInteractionEnabled = NO;
    [_panelInner addSubview:shade];

    _accent = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, 3)];
    _accent.userInteractionEnabled = NO;
    {
        CAGradientLayer *g = [CAGradientLayer layer];

        g.frame = CGRectMake(0, 0, w, 3);
        g.colors = @[(id)ACBlue().CGColor, (id)[ACCyan() colorWithAlphaComponent:0.25].CGColor,
                     (id)[ACCyan() colorWithAlphaComponent:0.0].CGColor];
        g.locations = @[@0.0, @0.55, @1.0];
        g.startPoint = CGPointMake(0.0, 0.5);
        g.endPoint = CGPointMake(1.0, 0.5);
        [_accent.layer addSublayer:g];
    }
    [_panelInner addSubview:_accent];
    _accent.hidden = YES;   /* 顶部蓝色高光条去掉，只留玻璃质感 */

    _panelHeader = [[UIView alloc] initWithFrame:CGRectMake(0, 3, w, 40)];
    _panelHeader.backgroundColor = [UIColor clearColor];
    [_panelInner addSubview:_panelHeader];

    {
        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self
                                                                             action:@selector(onPanelPan:)];
        pan.cancelsTouchesInView = NO;
        [_panelHeader addGestureRecognizer:pan];

        UIPinchGestureRecognizer *pinch = [[UIPinchGestureRecognizer alloc] initWithTarget:self
                                                                                   action:@selector(onPanelPinch:)];
        pinch.cancelsTouchesInView = NO;
        [_panel addGestureRecognizer:pinch];
    }

    /* 顶栏：左 齿轮/分享/音乐（白字青底），右 运行/添加/收起（青描边青字），图标走 SF Symbol */
    {
        CGFloat bd = 24.0, gap = 7.0, by = 4.0, gi = 15.0;
        NSArray *lsym = @[@"gearshape.fill", @"square.and.arrow.up", @"music.note"];
        NSArray *lfb  = @[@"\u2699", @"\u21E7", @"\u266B"];
        SEL ls[3] = { @selector(onSettings), @selector(onFunctions), @selector(onMusicPlayer) };
        NSArray *rsym = @[@"play.fill", @"plus", @"minus"];
        NSArray *rfb  = @[@"\u25B6", @"+", @"\u2212"];
        SEL rs[3] = { @selector(onRun), @selector(onAddAction), @selector(togglePanel) };
        NSInteger k;

        for (k = 0; k < 3; k++) {
            UIButton *b = [self roundButton:lfb[(NSUInteger)k]
                                      color:[UIColor colorWithWhite:1.0 alpha:0.97]
                                     action:ls[k]];
            UIImage *ic = ACSymW(lsym[(NSUInteger)k], 15.5, UIImageSymbolWeightSemibold);

            b.frame = CGRectMake(14.0 + k * (bd + gap), by, bd, bd);
            b.layer.cornerRadius = bd / 2.0;
            b.backgroundColor = [UIColor colorWithRed:0.30 green:0.40 blue:0.50 alpha:0.50];
            b.layer.borderColor = [UIColor colorWithRed:0.56 green:0.80 blue:0.94 alpha:1.0].CGColor;
            b.titleLabel.font = ACMon(13.0);
            b.tag = 9110 + k;
            ACInnerGlow(b, [UIColor colorWithRed:0.56 green:0.80 blue:0.94 alpha:1.0], bd / 2.0);
            if (ic) {
                UIImageView *iv = [[UIImageView alloc]
                                   initWithImage:[ic imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate]];

                [b setTitle:@"" forState:UIControlStateNormal];
                iv.frame = CGRectMake((bd - gi) / 2.0, (bd - gi) / 2.0, gi, gi);
                iv.contentMode = UIViewContentModeScaleAspectFit;
                iv.tintColor = [UIColor colorWithWhite:1.0 alpha:0.97];
                iv.userInteractionEnabled = NO;
                iv.tag = 9140 + k;
                [b addSubview:iv];
            }
            [_panelHeader addSubview:b];
        }
        /* 右上三键：绿 / 黄 / 红 玻璃态（半透明同色底 + 同色描边 + 白图标） */
        NSArray *rc = @[[UIColor colorWithRed:0.24 green:0.72 blue:0.42 alpha:1.0],
                        [UIColor colorWithRed:0.98 green:0.75 blue:0.24 alpha:1.0],
                        [UIColor colorWithRed:0.96 green:0.32 blue:0.30 alpha:1.0]];

        for (k = 0; k < 3; k++) {
            UIColor *cc = rc[(NSUInteger)k];
            UIButton *b = [self roundButton:rfb[(NSUInteger)k]
                                      color:[UIColor colorWithWhite:1.0 alpha:0.96]
                                     action:rs[k]];
            UIImage *ic = ACSymW(rsym[(NSUInteger)k], 15.5, UIImageSymbolWeightSemibold);

            b.frame = CGRectMake(w - 14.0 - bd - (2 - k) * (bd + gap), by, bd, bd);
            b.layer.cornerRadius = bd / 2.0;
            b.backgroundColor = [cc colorWithAlphaComponent:0.50];
            b.layer.borderColor = cc.CGColor;
            b.layer.borderWidth = 1.5;
            b.titleLabel.font = ACMon(13.0);
            b.tag = 9120 + k;
            ACInnerGlow(b, cc, bd / 2.0);
            if (ic) {
                UIImageView *iv = [[UIImageView alloc]
                                   initWithImage:[ic imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate]];

                [b setTitle:@"" forState:UIControlStateNormal];
                iv.frame = CGRectMake((bd - gi) / 2.0, (bd - gi) / 2.0, gi, gi);
                iv.contentMode = UIViewContentModeScaleAspectFit;
                iv.tintColor = [UIColor colorWithWhite:1.0 alpha:0.97];
                iv.userInteractionEnabled = NO;
                iv.tag = 9150 + k;
                [b addSubview:iv];
            }
            [_panelHeader addSubview:b];
        }

        {
            UIView *hl = [[UIView alloc] initWithFrame:CGRectMake(14, 33, w - 28, 1.5)];

            hl.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.30];
            hl.userInteractionEnabled = NO;
            hl.tag = 9130;
            [_panelHeader addSubview:hl];
        }
        title = [[UILabel alloc] initWithFrame:CGRectMake(0, 4, w, 24)];
        title.text = [NSString stringWithFormat:@"Susan's lighter %@", kACVersion];
        title.font = ACMon(13.5);
        title.textColor = [UIColor colorWithWhite:1.0 alpha:0.94];
        title.textAlignment = NSTextAlignmentCenter;
        title.adjustsFontSizeToFitWidth = YES;
        title.minimumScaleFactor = 0.62;
        title.attributedText = [[NSAttributedString alloc]
            initWithString:title.text
                attributes:@{NSFontAttributeName: ACMon(13.5),
                             NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.94],
                             NSKernAttributeName: @0.0}];
        title.frame = CGRectMake(0, 3, w, 24);
        title.tag = 9101;
        [_panelHeader addSubview:title];
    }

    _scroll = [[UIScrollView alloc] initWithFrame:CGRectMake(0, 44, w, h - 44 - 26)];
    _scroll.showsVerticalScrollIndicator = NO;
    _scroll.alwaysBounceVertical = YES;
    [_panelInner addSubview:_scroll];

    _holder = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, 1)];
    [_scroll addSubview:_holder];

    _bar = [[UIView alloc] initWithFrame:CGRectMake(0, h - 90, w, 90)];
    [_panelInner addSubview:_bar];

    _tipDot = [[UIView alloc] initWithFrame:CGRectMake(18, 7, 6, 6)];
    _tipDot.backgroundColor = [UIColor colorWithRed:0.30 green:0.85 blue:0.52 alpha:1.0];
    _tipDot.layer.cornerRadius = 3;
    _tipDot.userInteractionEnabled = NO;
    [_bar addSubview:_tipDot];

    _tip = [self label:ACCardExpText() size:10.5
                color:[UIColor colorWithRed:0.30 green:0.85 blue:0.52 alpha:0.92] bold:NO];
    _tip.frame = CGRectMake(30, 2, w - 48, 16);
    _tip.numberOfLines = 2;
    [_bar addSubview:_tip];

    _dock = [[UIView alloc] initWithFrame:CGRectMake(12, 20, w - 24, 62)];
    _dock.backgroundColor = [ACPanelTint() colorWithAlphaComponent:0.90];
    _dock.layer.cornerRadius = 16;
    _dock.layer.borderWidth = 1.0;
    _dock.layer.borderColor = [ACPanelGrey() colorWithAlphaComponent:0.14].CGColor;
    [_bar addSubview:_dock];
    _dock.hidden = YES;

    {
        UIButton *bAdd = [self roundButton:@"+" color:ACBlue() action:@selector(onAddAction)];
        UIButton *bFunc = [self roundButton:@"•••" color:ACPurple() action:@selector(onFunctions)];

        _delBtn = [self roundButton:@"−" color:ACOrange() action:@selector(onDeleteMode)];
        _runBtn = [self roundButton:@"▶" color:ACGreen() action:@selector(onRun)];
        _runBtn.titleLabel.font = ACMon(16.0);
        [_runBtn setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.97] forState:UIControlStateNormal];
        _runBtn.backgroundColor = [[UIColor colorWithRed:0.24 green:0.72 blue:0.42 alpha:1.0] colorWithAlphaComponent:0.50];
        _runBtn.layer.borderColor = [UIColor colorWithRed:0.24 green:0.72 blue:0.42 alpha:1.0].CGColor;
        _runBtn.layer.borderWidth = 1.5;
        ACInnerGlow(_runBtn, [UIColor colorWithRed:0.24 green:0.72 blue:0.42 alpha:1.0], 23.0);

        [_dock addSubview:bAdd];
        [_dock addSubview:_delBtn];
        [_dock addSubview:bFunc];
        [_dock addSubview:_runBtn];
    }

    {
        UIView *hr = [[UIView alloc] initWithFrame:CGRectMake(w - 14, 80, 14, h - 80 - 96)];
        UIView *hb = [[UIView alloc] initWithFrame:CGRectMake(34, h - 14, w - 68, 14)];
        UIView *hc = [[UIView alloc] initWithFrame:CGRectMake(w - 32, h - 32, 32, 32)];
        UIView *bar;

        hr.backgroundColor = [UIColor clearColor];
        hr.autoresizingMask = UIViewAutoresizingFlexibleHeight | UIViewAutoresizingFlexibleLeftMargin;
        {
            UIPanGestureRecognizer *pg = [[UIPanGestureRecognizer alloc]
                                          initWithTarget:self action:@selector(onPanelResize:)];
            [hr addGestureRecognizer:pg];
            objc_setAssociatedObject(hr, "hmode", @1, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        bar = [[UIView alloc] initWithFrame:CGRectMake(8, (hr.bounds.size.height - 44) / 2.0, 3, 44)];
        bar.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.22];
        bar.layer.cornerRadius = 1.5;
        bar.userInteractionEnabled = NO;
        bar.hidden = YES;   /* 只保留右侧拖拽热区，不显示竖条 */
        bar.autoresizingMask = UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
        [hr addSubview:bar];
        [_panel addSubview:hr];

        hb.backgroundColor = [UIColor clearColor];
        hb.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleTopMargin;
        {
            UIPanGestureRecognizer *pg = [[UIPanGestureRecognizer alloc]
                                          initWithTarget:self action:@selector(onPanelResize:)];
            [hb addGestureRecognizer:pg];
            objc_setAssociatedObject(hb, "hmode", @2, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        bar = [[UIView alloc] initWithFrame:CGRectMake((hb.bounds.size.width - 44) / 2.0, 9, 44, 3)];
        bar.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.22];
        bar.layer.cornerRadius = 1.5;
        bar.userInteractionEnabled = NO;
        bar.hidden = YES;   /* 只保留底部拖拽热区，不显示横条 */
        bar.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin;
        [hb addSubview:bar];
        [_panel addSubview:hb];

        hc.backgroundColor = [UIColor clearColor];
        hc.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleTopMargin;
        {
            UIPanGestureRecognizer *pg = [[UIPanGestureRecognizer alloc]
                                          initWithTarget:self action:@selector(onPanelResize:)];
            [hc addGestureRecognizer:pg];
            objc_setAssociatedObject(hc, "hmode", @3, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

            for (i = 0; i < 3; i++) {
                UIView *ln = [[UIView alloc] initWithFrame:CGRectMake(10 + i * 6, 16, 2, 11)];

                ln.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.5];
                ln.layer.cornerRadius = 1.0;
                ln.transform = CGAffineTransformMakeRotation((CGFloat)M_PI / 4.0);
                ln.userInteractionEnabled = NO;
                [hc addSubview:ln];
            }
        }
        [_panel addSubview:hc];

        _tip.text = ACCardExpText();
        [self acTipColorFor:_tip.text];
    }

    [self.window.rootViewController.view addSubview:_panel];
    [self layoutPanel];
}

- (void)layoutPanel
{
    [self layoutPanelContent];
    [self applyPanelGeometry];
}

- (void)onDeviceOrientationChange:(NSNotification *)n
{
    [NSObject cancelPreviousPerformRequestsWithTarget:self
                                             selector:@selector(applyOrientationLayout)
                                               object:nil];
    [self performSelector:@selector(applyOrientationLayout) withObject:nil afterDelay:0.25];
}

- (void)applyOrientationLayout
{
    CGRect nb = ACScreenBounds();
    CGRect wb;
    CGPoint ratio = CGPointMake(0.5, 0.5);

    if (!self.window) return;

    if (gLastUISize.width < 1.0 || gLastUISize.height < 1.0) gLastUISize = nb.size;

    wb = self.window.bounds;

    if (CGSizeEqualToSize(nb.size, gLastUISize) && CGSizeEqualToSize(nb.size, wb.size)) return;

    if (_ball && wb.size.width > 1.0 && wb.size.height > 1.0) {
        ratio = CGPointMake(_ball.center.x / wb.size.width,
                            _ball.center.y / wb.size.height);
    }

    self.window.frame = nb;
    if (self.window.rootViewController.view) {
        self.window.rootViewController.view.frame = nb;
    }

    [self closeSheets];
    if (_mask || _pickCard || _tapCard) [self removeMask];

    if (_ball) {
        CGRect f = _ball.frame;
        CGRect vis = ACOverlayVisibleRect(self.window);

        f.origin.x = ratio.x * vis.size.width - f.size.width / 2.0;
        f.origin.y = ratio.y * vis.size.height - f.size.height / 2.0;
        if (f.origin.x < vis.origin.x) f.origin.x = vis.origin.x;
        if (f.origin.y < vis.origin.y + 24) f.origin.y = vis.origin.y + 24;
        if (CGRectGetMaxX(f) > CGRectGetMaxX(vis)) {
            f.origin.x = CGRectGetMaxX(vis) - f.size.width - 2;
        }
        if (CGRectGetMaxY(f) > CGRectGetMaxY(vis) - 24) {
            f.origin.y = CGRectGetMaxY(vis) - 24 - f.size.height;
        }
        _ball.frame = f;
    }

    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"AC_panel_center"];
    [self snapBallToEdge:NO];
    [self layoutPanel];

    gLastUISize = nb.size;
}

- (void)layoutPanelContent
{
    CGFloat w, h;

    if (!_panel || !_dock || !_scroll) return;
    w = _panel.bounds.size.width;
    h = _panel.bounds.size.height;

    CGFloat headerH = 44.0, strip = 26.0, vstrip = 74.0;
    NSString *pos = @"bottom";
    BOOL horiz = !([pos isEqualToString:@"left"] || [pos isEqualToString:@"right"]);
    NSArray *btns = _dock.subviews;
    NSUInteger i;

    _panelInner.frame = _panel.bounds;
    _accent.frame = CGRectMake(0, 0, w, 3);
    _panelHeader.frame = CGRectMake(0, 3, w, 40);

    /* 顶栏元素跟着面板宽度重排，避免拉伸/缩放后按钮停在旧位置 */
    {
        UIView *t = [_panelHeader viewWithTag:9101];
        UIView *hl = [_panelHeader viewWithTag:9130];
        NSInteger k;

        if ([t isKindOfClass:[UILabel class]]) {
            UILabel *tl = (UILabel *)t;
            NSString *tt = [NSString stringWithFormat:@"Susan's lighter %@", kACVersion];
            CGFloat fs = 13.5 * (w / 340.0);
            CGFloat kern;
            CGFloat avail = w - 200.0;     /* 左右各三枚 24pt 圆钮 + 边距 */
            UIFont *ft;

            fs = MAX(8.5, MIN(26.0, fs));
            kern = 0.0;

            ft = ACMon(fs);
            while (fs > 8.5) {
                CGSize m = [tt sizeWithAttributes:@{NSFontAttributeName: ft,
                                                    NSKernAttributeName: @(kern)}];

                if (m.width <= avail) break;
                fs -= 0.4;
                kern = 0.0;
                ft = ACMon(fs);
            }
            tl.attributedText = [[NSAttributedString alloc]
                initWithString:tt
                    attributes:@{NSFontAttributeName: ft,
                                 NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.94],
                                 NSKernAttributeName: @(kern)}];
            t.frame = CGRectMake(0, 0, w, 34);
        } else if (t) {
            t.frame = CGRectMake(0, 0, w, 34);
        }
        if (hl) hl.frame = CGRectMake(14, 37, w - 28, 1);
        for (k = 0; k < 3; k++) {
            UIView *lb = [_panelHeader viewWithTag:9110 + k];
            UIView *rb = [_panelHeader viewWithTag:9120 + k];

            if (lb) lb.frame = CGRectMake(14.0 + k * 31.0, 4.0, 24.0, 24.0);
            if (rb) rb.frame = CGRectMake(w - 14.0 - 24.0 - (2 - k) * 31.0, 4.0, 24.0, 24.0);
        }
    }
    _panel.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:_panel.bounds
                                                         cornerRadius:28].CGPath;
    _scroll.showsVerticalScrollIndicator = NO;

    if (horiz) {
        BOOL top = [pos isEqualToString:@"top"];
        CGFloat dockW = MIN(w - 24, 4 * 46 + 5 * 15);
        CGFloat gap = (dockW - 4 * 46) / 5.0;

        _bar.frame = CGRectMake(0, top ? headerH : h - strip, w, strip);
        _scroll.frame = CGRectMake(0, top ? headerH + strip : headerH,
                                   w, h - headerH - strip);

        _dock.frame = CGRectMake((w - dockW) / 2.0, top ? 4 : 22, dockW, 62);
        _dock.layer.cornerRadius = 28;

        for (i = 0; i < btns.count && i < 4; i++) {
            UIView *b = btns[i];
            b.frame = CGRectMake(gap + i * (46 + gap), 8, 46, 46);
        }

        _tipDot.hidden = NO;
        _tip.numberOfLines = 1;
        _tip.font = [UIFont systemFontOfSize:11];
        if (top) {
            _tipDot.frame = CGRectMake(18, 72, 6, 6);
            _tip.frame = CGRectMake(30, 67, w - 48, 16);
        } else {
            _tipDot.frame = CGRectMake(18, 7, 6, 6);
            _tip.frame = CGRectMake(30, 2, w - 48, 16);
        }
    } else {
        BOOL left = [pos isEqualToString:@"left"];

        _bar.frame = CGRectMake(left ? 0 : w - vstrip, headerH, vstrip, h - headerH);
        _scroll.frame = CGRectMake(left ? vstrip : 0, headerH, w - vstrip, h - headerH);

        _dock.frame = CGRectMake((vstrip - 62) / 2.0, 12, 62, 4 * 46 + 3 * 12 + 20);
        _dock.layer.cornerRadius = 28;

        for (i = 0; i < btns.count && i < 4; i++) {
            UIView *b = btns[i];
            b.frame = CGRectMake(8, 10 + i * (46 + 12), 46, 46);
        }

        _tipDot.hidden = YES;
        _tip.numberOfLines = 3;
        _tip.font = [UIFont systemFontOfSize:9];
        _tip.frame = CGRectMake(4, CGRectGetMaxY(_dock.frame) + 10, vstrip - 8, 52);
    }

    {
        UIView *v1 = [_panelHeader viewWithTag:9101];
        UIView *v3 = [_panelHeader viewWithTag:9103];
        UIView *v4 = [_panelHeader viewWithTag:9104];
        UIView *v5 = [_panelHeader viewWithTag:9105];
        UIView *v6 = [_panelHeader viewWithTag:9106];

        /* 标题与顶栏按钮同一水平中线（by 4 + bd 24/2 = 16），并整窗水平居中 */
        v1.frame = CGRectMake(0, 0, w, 34);
        v3.frame = CGRectMake(w - 44, 14, 30, 30);
        v4.frame = CGRectMake(w - 44, 14, 30, 30);
        if (v5) v5.frame = CGRectMake(56, 9, 37, 37);
        v6.frame = CGRectMake(56, 9, 37, 37);
    }
}

#pragma mark 面板拖动 / 缩放

- (CGFloat)maxScaleForBounds
{
    CGRect sb = ACScreenBounds();
    CGSize bs = _panel.bounds.size;
    CGFloat limW = sb.size.width - 16.0;
    CGFloat limH = sb.size.height - 80.0;
    CGFloat m = 1.0;

    if (bs.width > 1) m = MIN(m, limW / bs.width);
    if (bs.height > 1) m = MIN(m, limH / bs.height);

    return MAX(0.25, MIN(1.0, m));
}

- (CGPoint)clampPanelCenter:(CGPoint)c
{
    CGRect sb = ACScreenBounds();
    CGSize sz = _panel.bounds.size;
    CGFloat hw = sz.width * _panelScale / 2.0;
    CGFloat hh = sz.height * _panelScale / 2.0;
    CGFloat minX, maxX, minY, maxY;

    minX = 8 + hw;
    maxX = sb.size.width - 8 - hw;
    if (minX > maxX) minX = maxX = sb.size.width / 2.0;

    minY = 30 + hh;
    maxY = sb.size.height - 18 - hh;
    if (minY > maxY) minY = maxY = MAX(30 + hh, sb.size.height / 2.0);

    c.x = MAX(minX, MIN(maxX, c.x));
    c.y = MAX(minY, MIN(maxY, c.y));
    return c;
}

- (void)applyPanelGeometry
{
    CGRect sb = ACScreenBounds();
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    double saved = [ud doubleForKey:@"AC_panel_scale"];
    NSString *c = [ud stringForKey:@"AC_panel_center"];
    CGPoint center = CGPointMake(CGRectGetMidX(sb), CGRectGetMidY(sb));

    (void)saved;
    _panelScale = 0.90;   /* 每次启动固定 90%，会话里可在 80%~90% 微调 */
    if (_panelScale > [self maxScaleForBounds]) _panelScale = [self maxScaleForBounds];
    _panel.transform = CGAffineTransformMakeScale(_panelScale, _panelScale);

    if ([c isKindOfClass:[NSString class]] && c.length > 2) {
        NSArray *p = [c componentsSeparatedByString:@","];
        if (p.count == 2) {
            center = CGPointMake([p[0] doubleValue], [p[1] doubleValue]);
        }
    }
    _panel.center = [self clampPanelCenter:center];
    [self keepBallClearOfPanel:NO];
}

- (void)savePanelGeometry
{
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];

    [ud setDouble:_panelScale forKey:@"AC_panel_scale"];
    [ud setDouble:_panel.bounds.size.width forKey:@"AC_panel_w"];
    [ud setDouble:_panel.bounds.size.height forKey:@"AC_panel_h"];
    [ud setObject:[NSString stringWithFormat:@"%.1f,%.1f", _panel.center.x, _panel.center.y]
           forKey:@"AC_panel_center"];
    [ud synchronize];
}

- (void)onPanelPan:(UIPanGestureRecognizer *)g
{
    if (g.state == UIGestureRecognizerStateBegan) {
        _dragStartCenter = _panel.center;
    } else if (g.state == UIGestureRecognizerStateChanged) {
        CGPoint t = [g translationInView:_panel.superview];
        _panel.center = [self clampPanelCenter:CGPointMake(_dragStartCenter.x + t.x,
                                                           _dragStartCenter.y + t.y)];
    } else if (g.state == UIGestureRecognizerStateEnded ||
               g.state == UIGestureRecognizerStateCancelled) {
        [self savePanelGeometry];
    }
}

- (void)onPanelPinch:(UIPinchGestureRecognizer *)g
{
    if (g.numberOfTouches < 2 && g.state == UIGestureRecognizerStateBegan) return;

    if (g.state == UIGestureRecognizerStateBegan) {
        _pinchStartScale = _panelScale;
        _pinchHomeCenter = _panel.center;
    } else if (g.state == UIGestureRecognizerStateChanged) {
        CGFloat sc = _pinchStartScale * g.scale;
        CGFloat hi = MIN(0.90, [self maxScaleForBounds]);
        CGFloat lo = MIN(0.80, hi);

        sc = MAX(lo, MIN(hi, sc));
        _panelScale = sc;
        _panel.transform = CGAffineTransformMakeScale(sc, sc);
        /* 缩放只改大小，中心始终锁在按下时的位置 */
        _panel.center = [self clampPanelCenter:_pinchHomeCenter];
    } else if (g.state == UIGestureRecognizerStateEnded ||
               g.state == UIGestureRecognizerStateCancelled) {
        _panel.center = [self clampPanelCenter:_pinchHomeCenter];
        [self savePanelGeometry];
        [self setHUD:[NSString stringWithFormat:@"面板缩放 %.0f%%", _panelScale * 100]];
    }
}

- (void)onPanelResize:(UIPanGestureRecognizer *)g
{
    CGRect sb = ACScreenBounds();
    NSInteger mode = [objc_getAssociatedObject(g.view, "hmode") integerValue];
    CGPoint t = [g translationInView:_panel.superview];
    CGFloat base = (_panelScale > 0.1 ? _panelScale : 1.0);
    CGFloat nw, nh;
    CGRect b;

    if (g.state == UIGestureRecognizerStateBegan) {
        _resizeStartSize = _panel.bounds.size;
        _resizeHomeCenter = _panel.center;
        return;
    }

    if (g.state != UIGestureRecognizerStateChanged) {
        if (g.state == UIGestureRecognizerStateEnded ||
            g.state == UIGestureRecognizerStateCancelled) {
            _panel.center = [self clampPanelCenter:_resizeHomeCenter];
            [self savePanelGeometry];
            [self refreshList];
            [self setHUD:[NSString stringWithFormat:@"面板 %.0f × %.0f",
                          _panel.bounds.size.width, _panel.bounds.size.height]];
        }
        return;
    }

    nw = _resizeStartSize.width;
    nh = _resizeStartSize.height;

    if (mode & 1) nw += t.x / base;
    if (mode & 2) nh += t.y / base;

    nw = MAX(300, MIN(nw, MIN(1000, sb.size.width / base - 12)));
    nh = MAX(280, MIN(nh, MIN(1800, sb.size.height / base - 30)));

    b = _panel.bounds;
    b.size = CGSizeMake(nw, nh);
    _panel.bounds = b;

    {
        CGFloat lim = [self maxScaleForBounds];

        if (_panelScale > lim) {
            _panelScale = lim;
            _panel.transform = CGAffineTransformMakeScale(lim, lim);
        }
    }

    [self layoutPanelContent];
    _panel.center = [self clampPanelCenter:_resizeHomeCenter];
    [self setHUD:[NSString stringWithFormat:@"%.0f × %.0f", nw, nh]];
}

- (void)togglePanel
{
    _panelOpen = !_panelOpen;
    _panel.hidden = !_panelOpen;
    [[NSUserDefaults standardUserDefaults] setBool:_panelOpen forKey:@"AC_panel_open"];
    if (_panelOpen) {
        [self ballDockClose];
        [self refreshList];
        [self keepBallClearOfPanel:YES];
    } else {
        _deleteMode = NO;
        [self refreshDeleteButton];
        [self closeSheets];
        ACSaveScript();
    }
}

- (void)onAppWantSave:(NSNotification *)n
{
    ACSaveScript();
    [[NSUserDefaults standardUserDefaults] synchronize];
}

/* 停止态用红色提示，其余状态维持绿色 */
- (void)acTipColorFor:(NSString *)text
{
    if (!_tip) return;
    BOOL red = ([text isKindOfClass:[NSString class]] &&
                [text rangeOfString:@"已停止"].location != NSNotFound);
    UIColor *c = red ? ACRedC()
                     : [UIColor colorWithRed:0.30 green:0.85 blue:0.52 alpha:1.0];
    _tip.textColor = [c colorWithAlphaComponent:0.92];
    _tipDot.backgroundColor = c;
}

- (void)setHUD:(NSString *)text
{
    _tip.text = text;
    [self acTipColorFor:text];
}

- (void)showBadge:(NSString *)text
{
    [self showBadgeDurInfo:@[(text ?: @""), @(-1)]];
}

- (void)showBadgeDurInfo:(NSArray *)info
{
    CGRect sb = ACScreenBounds();
    CGSize fit;
    CGFloat w;
    NSString *text = (info.count > 0) ? info[0] : @"";
    double dur = (info.count > 1) ? [info[1] doubleValue] : 1.5;
    NSInteger token;

    if (dur < 0) dur = 1.5;

    if (![text isKindOfClass:[NSString class]] || text.length == 0) {
        _badgeToken++;
        _badge.hidden = YES;
        return;
    }

    if (!_badge) {
        _badge = [[UIView alloc] init];
        _badge.userInteractionEnabled = NO;
        _badge.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.72];
        _badge.layer.cornerRadius = 14;
        _badge.layer.borderWidth = 1.0;
        _badge.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.20].CGColor;

        _badgeLabel = [[UILabel alloc] init];
        _badgeLabel.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightMedium];
        _badgeLabel.textColor = [UIColor whiteColor];
        _badgeLabel.userInteractionEnabled = NO;
        [_badge addSubview:_badgeLabel];

        [self.window.rootViewController.view addSubview:_badge];
    }

    _badgeLabel.text = text;
    fit = [_badgeLabel sizeThatFits:CGSizeMake(sb.size.width - 80, 18)];
    w = MIN(sb.size.width - 48, fit.width + 30);
    _badgeLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    _badge.frame = CGRectMake((sb.size.width - w) / 2.0, 58, w, 28);
    _badgeLabel.frame = CGRectMake(15, 0, w - 30, 28);
    _badge.hidden = NO;

    _badgeToken++;
    token = _badgeToken;
    if (dur > 0) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(dur * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (token == _badgeToken) _badge.hidden = YES;
        });
    }
}

- (void)updateRunBtn
{
    UIColor *grn = [UIColor colorWithRed:0.24 green:0.72 blue:0.42 alpha:1.0];

    [self updateBallRunVisual];

    /* 底部 dock 的运行键：文字切换 + 底色 */
    [_runBtn setTitle:(gRunning ? @"■" : @"▶") forState:UIControlStateNormal];
    _runBtn.backgroundColor = gRunning ? [ACRedC() colorWithAlphaComponent:0.55]
                                       : [grn colorWithAlphaComponent:0.20];
    _runBtn.layer.borderColor = (gRunning ? ACRedC() : grn).CGColor;
    _runBtn.layer.borderWidth = gRunning ? 2.0 : 1.5;

    /* 顶栏右上那颗绿键（tag 9120）：图标是独立 UIImageView（9150） */
    UIButton *top = (UIButton *)[_panelHeader viewWithTag:9120];
    if (![top isKindOfClass:[UIButton class]]) return;

    UIImageView *riv = (UIImageView *)[top viewWithTag:9150];
    UIImage *pic = ACSymW(gRunning ? @"pause.fill" : @"play.fill", 15.5,
                          UIImageSymbolWeightSemibold);

    if (riv) {
        if (pic) {
            riv.hidden = NO;
            riv.image = [pic imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
            riv.tintColor = [UIColor colorWithWhite:1.0 alpha:0.97];
            [top setTitle:@"" forState:UIControlStateNormal];
        } else {
            riv.hidden = YES;
            [top setTitle:(gRunning ? @"■" : @"▶") forState:UIControlStateNormal];
        }
    }

    top.backgroundColor = gRunning ? [ACRedC() colorWithAlphaComponent:0.50]
                                   : [grn colorWithAlphaComponent:0.50];
    top.layer.borderColor = (gRunning ? ACRedC() : grn).CGColor;
    top.layer.borderWidth = 1.5;
}

#pragma mark 列表渲染

- (UIColor *)colorForType:(NSString *)type
{
    if ([type isEqualToString:@"find"]) return [UIColor colorWithRed:0.56 green:0.36 blue:0.96 alpha:1.0];
    if ([type isEqualToString:@"tap"])  return [UIColor colorWithRed:0.18 green:0.55 blue:0.94 alpha:1.0];
    if ([type isEqualToString:@"text"]) return [UIColor colorWithRed:0.42 green:0.72 blue:1.00 alpha:1.0];
    if ([type isEqualToString:@"swipe"]) return [UIColor colorWithRed:0.91 green:0.35 blue:0.58 alpha:1.0];
    if ([type isEqualToString:@"wait"]) return [UIColor colorWithRed:0.96 green:0.64 blue:0.26 alpha:1.0];
    if ([type isEqualToString:@"read"]) return [UIColor colorWithRed:0.16 green:0.78 blue:0.66 alpha:1.0];
    return [UIColor colorWithRed:0.18 green:0.55 blue:0.94 alpha:1.0];
}

- (NSString *)badgeForType:(NSString *)type
{
    if ([type isEqualToString:@"find"]) return @"识图";
    if ([type isEqualToString:@"tap"])  return @"点击";
    if ([type isEqualToString:@"text"]) return @"提示";
    if ([type isEqualToString:@"swipe"]) return @"滑动";
    if ([type isEqualToString:@"wait"]) return @"等待";
    if ([type isEqualToString:@"read"]) return @"识字";
    return @"点击";
}

- (NSString *)headingForStep:(NSDictionary *)step
{
    NSString *type = step[@"type"];

    if ([type isEqualToString:@"find"]) {
        NSString *note = step[@"note"];
        if ([note isKindOfClass:[NSString class]] && note.length > 0) return note;
        return @"识图动作";
    }
    if ([type isEqualToString:@"tap"]) {
        NSString *note = step[@"note"];
        if ([note isKindOfClass:[NSString class]] && note.length > 0) return note;
        return @"点击动作";
    }
    if ([type isEqualToString:@"swipe"]) {
        NSString *note = step[@"note"];
        if ([note isKindOfClass:[NSString class]] && note.length > 0) return note;
        return @"滑动动作";
    }
    if ([type isEqualToString:@"read"]) {
        NSString *note = step[@"note"];
        NSString *wd = step[@"word"];

        if ([note isKindOfClass:[NSString class]] && note.length > 0) return note;
        if ([wd isKindOfClass:[NSString class]] && wd.length > 0)
            return [NSString stringWithFormat:@"识字：%@", wd];
        return @"识字动作";
    }
    if ([type isEqualToString:@"text"]) return @"提示";
    if ([type isEqualToString:@"wait"]) return @"等待";
    return @"点击动作";
}

- (NSString *)detailForStep:(NSDictionary *)step
{
    NSString *type = step[@"type"];

    if ([type isEqualToString:@"read"]) {
        NSString *w2 = step[@"word"];
        double tv = step[@"thresh"] ? [step[@"thresh"] doubleValue] : 0.85;

        if (![w2 isKindOfClass:[NSString class]] || w2.length == 0) w2 = @"未填文字";
        return [NSString stringWithFormat:@"「%@」· %@ · 相似度 %.0f%% · %@ · %@",
                w2, ACReadModeName([step[@"mode"] integerValue]), tv * 100.0,
                ([step[@"pick"] integerValue] == 0) ? @"每处都点" : @"点第一处",
                [step[@"regional"] boolValue] ? @"区域" : @"全局"];
    }
    if ([type isEqualToString:@"find"]) {
        NSString *img = step[@"image"];
        BOOL has = ([img isKindOfClass:[NSString class]] && img.length > 0);

        return [NSString stringWithFormat:@"%@ · 匹配阈值 %@ · %@ · %@",
                [step[@"regional"] boolValue] ? @"区域" : @"全局",
                ACThreshText([step[@"thresh"] doubleValue]),
                [step[@"click"] boolValue] ? @"匹配后点击" : @"只识别",
                has ? @"已选图" : @"未选图"];
    }
    if ([type isEqualToString:@"tap"]) {
        double dur = step[@"dur"] ? [step[@"dur"] doubleValue] : 30;
        NSInteger times = step[@"times"] ? [step[@"times"] integerValue] : 1;

        if (dur <= 0) dur = 30;
        if (times < 1) times = 1;
        return [NSString stringWithFormat:@"按下 %.0fms · %ld 次 · (%.0f, %.0f)",
                dur, (long)times, [step[@"x"] doubleValue], [step[@"y"] doubleValue]];
    }
    if ([type isEqualToString:@"swipe"]) {
        double ms = step[@"ms"] ? [step[@"ms"] doubleValue] : 300.0;

        NSInteger times = step[@"times"] ? [step[@"times"] integerValue] : 1;

        if (ms < 30) ms = 30;
        if (times < 1) times = 1;
        if (times > 1) {
            return [NSString stringWithFormat:@"(%.0f,%.0f)→(%.0f,%.0f) · %.0fms · %ld 次",
                    [step[@"x1"] doubleValue], [step[@"y1"] doubleValue],
                    [step[@"x2"] doubleValue], [step[@"y2"] doubleValue], ms, (long)times];
        }
        return [NSString stringWithFormat:@"(%.0f,%.0f)→(%.0f,%.0f) · %.0fms",
                [step[@"x1"] doubleValue], [step[@"y1"] doubleValue],
                [step[@"x2"] doubleValue], [step[@"y2"] doubleValue], ms];
    }
    if ([type isEqualToString:@"wait"]) {
        return [NSString stringWithFormat:@"暂停 %@", ACWaitText(ACWaitMS(step))];
    }
    if ([type isEqualToString:@"text"]) {
        NSString *t = step[@"text"];
        NSNumber *dn = step[@"dur"];
        double dur = dn ? [dn doubleValue] : 2.0;
        if (![t isKindOfClass:[NSString class]] || t.length == 0) t = @"（未填写）";
        if (dur <= 0) return [NSString stringWithFormat:@"%@ · 常显", t];
        return [NSString stringWithFormat:@"%@ · 显示 %@", t, ACDurText(dur)];
    }
    return [NSString stringWithFormat:@"%ld 毫秒", (long)[step[@"ms"] integerValue]];
}

- (void)refreshList
{
    CGFloat y = 8;
    CGFloat w = _scroll.bounds.size.width;

    _openSwipeCard = nil;

    for (UIView *v in [_holder.subviews copy]) {
        [v removeFromSuperview];
    }
    _zones = [NSMutableArray array];
    {
        CGFloat y0 = y;

        y = [self renderSteps:gScript depth:0 y:y width:w];
        [self addDropZone:gScript depth:0 top:y0 - 6 bottom:y + 60];
    }

    _holder.frame = CGRectMake(0, 0, w, MAX(y + 8, _scroll.bounds.size.height));
    _scroll.contentSize = CGSizeMake(w, MAX(y + 8, _scroll.bounds.size.height));

    if (_deleteMode) {
        _tip.text = @"删除模式：点哪条删哪条，再按「−」退出";
    } else if (gEditTargetName) {
        _tip.text = [NSString stringWithFormat:@"下一个动作 → %@", gEditTargetName];
    } else {
        _tip.text = gRunning ? @"运行中，循环执行" : ACCardExpText();
    }
    [self acTipColorFor:_tip.text];
}

- (CGFloat)renderSteps:(NSArray *)steps depth:(int)depth y:(CGFloat)y width:(CGFloat)w
{
    NSInteger i;
    NSMutableArray *rects = [NSMutableArray array];

    if (![steps isKindOfClass:[NSArray class]]) return y;
    if (depth > kMaxDepth) return y;

    for (i = 0; i < (NSInteger)steps.count; i++) {
        NSMutableDictionary *step = steps[(NSUInteger)i];
        NSString *type;
        UIView *card;
        UIView *dot;
        UILabel *head;
        UILabel *detail;
        UILabel *arrow;
        CGFloat indent;
        CGFloat cardW;
        CGFloat cardH = (depth > 0) ? 36.0 : 44.0;
        CGFloat bs = (depth > 0) ? 18.0 : 22.0;
        CGFloat tx = (depth > 0) ? 31.0 : 37.0;
        CGFloat fs = (depth > 0) ? 18.0 : 22.0;
        CGFloat yAfter;

        if (![step isKindOfClass:[NSDictionary class]]) continue;

        type = step[@"type"];
        indent = 10 + depth * 22.0;
        cardW = w - indent - 10;

        card = [self glassCard:CGRectMake(indent, y, cardW, cardH) radius:12
                          tint:[self colorForType:type]];
        if (_deleteMode) {
            card.backgroundColor = [UIColor colorWithRed:0.55 green:0.16 blue:0.16 alpha:0.50];
            card.layer.borderColor = ACRedC().CGColor;
        }
        card.tag = (NSInteger)(1000 + i);
        [_holder addSubview:card];
        [rects addObject:[NSValue valueWithCGRect:card.frame]];

        {
            UIButton *del = [UIButton buttonWithType:UIButtonTypeCustom];

            del.frame = CGRectMake(indent + cardW - 70, y, 70, cardH);
            del.backgroundColor = [UIColor colorWithRed:0.80 green:0.21 blue:0.24 alpha:0.96];
            del.layer.cornerRadius = 12;
            [del setTitle:@"删除" forState:UIControlStateNormal];
            [del setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
            del.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
            del.alpha = 0.0;
            objc_setAssociatedObject(del, "arr", steps, OBJC_ASSOCIATION_ASSIGN);
            objc_setAssociatedObject(del, "idx", @(i), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(del, "card", card, OBJC_ASSOCIATION_ASSIGN);
            [del addTarget:self action:@selector(onConfirmDeleteRow:)
                  forControlEvents:UIControlEventTouchUpInside];
            [_holder insertSubview:del belowSubview:card];
            objc_setAssociatedObject(card, "delBtn", del, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }

        dot = [self gradBadge:CGRectMake((depth > 0) ? 6 : 8, (cardH - bs) / 2.0, bs, bs)
                         text:[self badgeForType:type]
                        color:[self colorForType:type]];
        [card addSubview:dot];

        {
            CGFloat headH = (depth > 0) ? 13.0 : 15.0;
            CGFloat detH = (depth > 0) ? 11.0 : 12.0;
            CGFloat textW = cardW - ([type isEqualToString:@"find"] ? ((depth > 0) ? 118 : 132) : 58);
            CGFloat top = (cardH - (headH + 1.0 + detH)) / 2.0;

            head = [self label:[self headingForStep:step] size:((depth > 0) ? 10.5 : 11.5)
                         color:[UIColor whiteColor] bold:YES];
            head.frame = CGRectMake(tx, top, textW, headH);
            head.userInteractionEnabled = NO;
            [card addSubview:head];

            detail = [self label:[self detailForStep:step] size:((depth > 0) ? 8.5 : 9)
                           color:[UIColor colorWithWhite:1.0 alpha:0.42] bold:NO];
            detail.frame = CGRectMake(tx, top + headH + 1.0, textW, detH);
            detail.userInteractionEnabled = NO;
            [card addSubview:detail];
        }

        arrow = [self label:@"›" size:12 color:[UIColor colorWithWhite:1.0 alpha:0.18] bold:NO];
        arrow.frame = CGRectMake(cardW - 15, (cardH - 16) / 2.0, 10, 16);
        arrow.userInteractionEnabled = NO;
        [card addSubview:arrow];

        if ([type isEqualToString:@"find"] && !_deleteMode) {
            BOOL folded = ACFolded(step);
            UIButton *fold = [UIButton buttonWithType:UIButtonTypeCustom];

            arrow.hidden = YES;

            fold.tag = 9401;
            fold.frame = CGRectMake(cardW - fs - 5, (cardH - fs) / 2.0, fs, fs);
            fold.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12];
            fold.layer.cornerRadius = fs / 2.0;
            fold.layer.borderWidth = 0.8;
            fold.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.20].CGColor;
            fold.titleLabel.font = [UIFont systemFontOfSize:((depth > 0) ? 9.5 : 11)
                                                     weight:UIFontWeightBold];
            [fold setTitle:(folded ? @"▸" : @"▾") forState:UIControlStateNormal];
            [fold setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.78]
                       forState:UIControlStateNormal];
            [fold setTitleColor:[UIColor whiteColor] forState:UIControlStateHighlighted];
            objc_setAssociatedObject(fold, "step", step, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [fold addTarget:self action:@selector(onToggleFold:)
                   forControlEvents:UIControlEventTouchUpInside];
            [card addSubview:fold];

            {
                BOOL fOn = step[@"failOn"] ? [step[@"failOn"] boolValue] : YES;
                UIButton *fo = [UIButton buttonWithType:UIButtonTypeCustom];

                fo.tag = 9402;
                fo.frame = CGRectMake(cardW - fs - 5 - 6 - ((depth > 0) ? 46 : 54),
                                      (cardH - fs) / 2.0, (depth > 0) ? 46 : 54, fs);
                /* 开：底色压亮、描边满、字接近纯白；关：整体沉下去，只留个轮廓 */
                fo.backgroundColor = fOn
                    ? [ACPanelLite() colorWithAlphaComponent:0.30]
                    : [UIColor colorWithWhite:1.0 alpha:0.03];
                fo.layer.cornerRadius = fs / 2.0;
                fo.layer.borderWidth = fOn ? 1.0 : 0.8;
                fo.layer.borderColor = fOn
                    ? [ACPanelLite() colorWithAlphaComponent:0.90].CGColor
                    : [UIColor colorWithWhite:1.0 alpha:0.13].CGColor;
                fo.titleLabel.font = [UIFont systemFontOfSize:((depth > 0) ? 9 : 10)
                                                         weight:UIFontWeightBold];
                [fo setTitle:(fOn ? @"失败 开" : @"失败 关") forState:UIControlStateNormal];
                [fo setTitleColor:(fOn ? [UIColor colorWithWhite:1.0 alpha:0.96]
                                       : [UIColor colorWithWhite:1.0 alpha:0.26])
                         forState:UIControlStateNormal];
                objc_setAssociatedObject(fo, "step", step, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                [fo addTarget:self action:@selector(onToggleFail:)
                     forControlEvents:UIControlEventTouchUpInside];
                [card addSubview:fo];
            }

            if (folded) {
                detail.text = [detail.text stringByAppendingString:@" · 已收起"];
            }
        }

        {
            UITapGestureRecognizer *t = [[UITapGestureRecognizer alloc] initWithTarget:self
                                                                               action:@selector(onTapRow:)];
            t.cancelsTouchesInView = NO;
            [card addGestureRecognizer:t];
            objc_setAssociatedObject(card, "arr", steps, OBJC_ASSOCIATION_ASSIGN);
            objc_setAssociatedObject(card, "step", step, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(card, "idx", @(i), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }

        {
            UILongPressGestureRecognizer *lp =
                [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(onCardLongPress:)];
            UISwipeGestureRecognizer *sw =
                [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(onSwipeDelete:)];

            lp.minimumPressDuration = 0.30;
            lp.cancelsTouchesInView = NO;
            [card addGestureRecognizer:lp];

            sw.direction = UISwipeGestureRecognizerDirectionLeft;
            sw.cancelsTouchesInView = NO;
            [card addGestureRecognizer:sw];

            {
                UISwipeGestureRecognizer *sr =
                    [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(onSwipeClose:)];
                sr.direction = UISwipeGestureRecognizerDirectionRight;
                sr.cancelsTouchesInView = NO;
                [card addGestureRecognizer:sr];
            }
        }

        y += cardH + 4;
        yAfter = y - 2;

        if ([type isEqualToString:@"find"] && !ACFolded(step)) {
            UIView *line;
            CGFloat top = yAfter;

            line = [[UIView alloc] initWithFrame:CGRectMake(indent + 8, top, 2, 0)];
            line.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
            line.userInteractionEnabled = NO;
            [_holder addSubview:line];

            y = [self renderBranch:step[@"ok"] name:@"成功" subName:@"成功分支"
                             glyph:@"如果" color:[UIColor colorWithRed:0.22 green:0.60 blue:0.98 alpha:1.0]
                                 y:y width:w depth:depth branchKey:@"ok"];
            if (!step[@"failOn"] || [step[@"failOn"] boolValue]) {
                y = [self renderBranch:step[@"fail"] name:@"失败" subName:@"失败分支"
                                 glyph:@"否则" color:[UIColor colorWithRed:0.58 green:0.40 blue:0.96 alpha:1.0]
                                     y:y width:w depth:depth branchKey:@"fail"];
            }

            line.frame = CGRectMake(indent + 8, top, 2, MAX(0.0, y - top - 8));
        }
    }

    if ([steps isKindOfClass:[NSMutableArray class]]) {
        objc_setAssociatedObject(steps, &kACRectsKey, rects, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return y;
}

- (CGFloat)renderBranch:(NSArray *)branch name:(NSString *)name subName:(NSString *)subName
                  glyph:(NSString *)glyph color:(UIColor *)color
                      y:(CGFloat)y width:(CGFloat)w depth:(int)depth branchKey:(NSString *)key
{
    UIView *row;
    UIView *dot;
    UILabel *head;
    UILabel *cnt;
    UIButton *plus;
    CGFloat indent = 10 + depth * 18.0 + 16.0;
    CGFloat rowW = w - indent - 10;
    CGFloat rowH = 24;
    CGFloat zoneTop = y;
    BOOL targeted = (gEditTarget && (id)gEditTarget == (id)branch);

    row = [[UIView alloc] initWithFrame:CGRectMake(indent, y, rowW, rowH)];
    row.backgroundColor = [UIColor clearColor];
    [_holder addSubview:row];

    head = [self label:name size:11 color:[UIColor whiteColor] bold:YES];
    head.frame = CGRectMake(4, (rowH - 15) / 2.0, rowW - 96, 15);
    head.userInteractionEnabled = NO;
    [row addSubview:head];

    dot = [[UIView alloc] initWithFrame:CGRectMake(-2, (rowH - 5) / 2.0, 3, 5)];
    dot.backgroundColor = color;
    dot.layer.cornerRadius = 1.5;
    dot.userInteractionEnabled = NO;
    [row addSubview:dot];

    cnt = [self label:(branch.count ? [NSString stringWithFormat:@"%lu 步", (unsigned long)branch.count] : @"")
                size:10 color:[UIColor colorWithWhite:1.0 alpha:0.40] bold:NO];
    cnt.textAlignment = NSTextAlignmentRight;
    cnt.frame = CGRectMake(rowW - 82, (rowH - 13) / 2.0, 44, 13);
    cnt.userInteractionEnabled = NO;
    [row addSubview:cnt];

    /* 分支 ＋ 跟主面板右上角加号同款透明黄玻璃 */
    {
        UIColor *yc = [UIColor colorWithRed:0.98 green:0.75 blue:0.24 alpha:1.0];

        plus = [UIButton buttonWithType:UIButtonTypeCustom];
        [plus setTitle:@"+" forState:UIControlStateNormal];
        [plus setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.96] forState:UIControlStateNormal];
        plus.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightHeavy];
        plus.backgroundColor = [yc colorWithAlphaComponent:(targeted ? 0.58 : 0.34)];
        plus.layer.cornerRadius = 9;
        plus.layer.borderWidth = 1.0;
        plus.layer.borderColor = [yc colorWithAlphaComponent:0.70].CGColor;
    }
    plus.frame = CGRectMake(rowW - 26, (rowH - 18) / 2.0, 18, 18);
    plus.titleLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
    [row addSubview:plus];

    /* 分支名只是标题，不可点、不可拖；只有右侧 ＋ 和空槽能选分支 */
    {
        UITapGestureRecognizer *bt = [[UITapGestureRecognizer alloc] initWithTarget:self
                                                                            action:@selector(onBranchTap:)];
        bt.cancelsTouchesInView = NO;
        [plus addGestureRecognizer:bt];

        objc_setAssociatedObject(plus, "branch", branch, OBJC_ASSOCIATION_ASSIGN);
        objc_setAssociatedObject(plus, "branchName", name, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    y += rowH + 2;

    if (branch.count == 0) {
        UILabel *empty = [self label:@"空，拖步骤到这里" size:11
                               color:[UIColor colorWithWhite:1.0 alpha:0.32] bold:NO];

        empty.frame = CGRectMake(indent + 6, y, rowW - 12, 30);
        empty.userInteractionEnabled = YES;
        [empty addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self
                                                                            action:@selector(onBranchTap:)]];
        objc_setAssociatedObject(empty, "branch", branch, OBJC_ASSOCIATION_ASSIGN);
        objc_setAssociatedObject(empty, "branchName", name, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [_holder addSubview:empty];
        y += 32;
    }

    (void)key;
    (void)glyph;
    (void)subName;

    {
        CGFloat endY = [self renderSteps:branch depth:depth + 1 y:y width:w];

        [self addDropZone:branch depth:depth + 1 top:zoneTop bottom:endY + 6];
        return endY;
    }
}

#pragma mark 拖动排序 / 左滑删除

- (void)addDropZone:(NSMutableArray *)arr depth:(int)depth top:(CGFloat)top bottom:(CGFloat)bottom
{
    if (![arr isKindOfClass:[NSMutableArray class]]) return;
    if (!_zones) _zones = [NSMutableArray array];
    [_zones addObject:@{@"arr": arr, @"depth": @(depth),
                        @"top": @(top), @"bottom": @(bottom)}];
}

- (NSDictionary *)dropZoneAtY:(CGFloat)y
{
    NSDictionary *best = nil;

    for (NSDictionary *z in _zones) {
        CGFloat t = [z[@"top"] doubleValue];
        CGFloat b = [z[@"bottom"] doubleValue];

        if (y < t || y > b) continue;
        if (!best || [z[@"depth"] intValue] > [best[@"depth"] intValue]) best = z;
    }
    return best;
}

/* 悬停在别的动作的分支上满 0.3 秒才判定「搬进去」，扫过去只当普通排序 */
- (void)armCrossWithZone:(NSDictionary *)zone arr:(NSMutableArray *)ta y:(CGFloat)y
{
    NSArray *tr = objc_getAssociatedObject(ta, &kACRectsKey);
    NSInteger slot = 0;
    CGFloat lineY = y;
    CGFloat indent = _dragLine.frame.origin.x;
    CGFloat lw = _dragLine.frame.size.width;

    if ([tr isKindOfClass:[NSArray class]] && tr.count > 0) {
        NSUInteger k;

        indent = CGRectGetMinX([(NSValue *)tr[0] CGRectValue]);
        lw = CGRectGetWidth([(NSValue *)tr[0] CGRectValue]);
        for (k = 0; k < tr.count; k++) {
            if (y > CGRectGetMidY([(NSValue *)tr[k] CGRectValue])) slot = (NSInteger)k + 1;
        }
        if (slot <= 0) {
            lineY = CGRectGetMinY([(NSValue *)tr[0] CGRectValue]) - 3;
        } else if (slot >= (NSInteger)tr.count) {
            lineY = CGRectGetMaxY([(NSValue *)tr[(NSUInteger)tr.count - 1] CGRectValue]) - 2;
        } else {
            lineY = CGRectGetMinY([(NSValue *)tr[(NSUInteger)slot] CGRectValue]) - 3;
        }
    } else {
        lineY = [zone[@"top"] doubleValue] + 26;
    }

    _dragCross = YES;
    _dragTargetArr = ta;
    _dragSlot = slot;
    _dragLine.backgroundColor = ACPanelGrey();
    _dragLine.frame = CGRectMake(indent, lineY, lw, 3);
    _dragLine.hidden = NO;
}

- (BOOL)applyCrossAtY:(CGFloat)y
{
    NSDictionary *zone = [self dropZoneAtY:y];
    NSMutableArray *ta = zone[@"arr"];
    id dstep = _dragCard ? objc_getAssociatedObject(_dragCard, "step") : nil;

    if (![ta isKindOfClass:[NSMutableArray class]]) ta = nil;
    if (ta == _dragArr) ta = nil;
    if ([dstep isKindOfClass:[NSDictionary class]] &&
        ((id)[(NSDictionary *)dstep objectForKey:@"ok"] == (id)ta ||
         (id)[(NSDictionary *)dstep objectForKey:@"fail"] == (id)ta)) {
        ta = nil;   /* 别拖进自己的分支 */
    }

    if (ta != _hoverArr) {
        _hoverArr = ta;
        _hoverT = CFAbsoluteTimeGetCurrent();
        _dragCross = NO;
        _dragTargetArr = nil;

        if (ta) {
            NSInteger tok = ++_hoverTok;
            NSMutableArray *want = ta;

            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.30 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                if (tok != self->_hoverTok) return;
                if (!self->_dragCard || !self->_dragGhost) return;
                if (self->_hoverArr != want) return;
                if (CFAbsoluteTimeGetCurrent() - self->_hoverT < 0.26) return;
                [self armCrossWithZone:[self dropZoneAtY:self->_lastY] arr:want y:self->_lastY];
            });
        }
    }

    if (_dragCross && _dragTargetArr) {
        [self armCrossWithZone:zone arr:_dragTargetArr y:y];
        return YES;
    }
    return NO;
}

- (void)dragGhostToY:(CGFloat)py
{
    NSArray *rects = objc_getAssociatedObject(_dragArr, &kACRectsKey);
    CGFloat y = py - _dragGrab;
    CGFloat lineY;
    NSInteger slot = 0;

    _dragGhost.center = CGPointMake(_dragGhost.center.x, y);
    _lastY = y;

    if ([self applyCrossAtY:y]) return;

    _dragLine.backgroundColor = ACCyan();

    if ([rects isKindOfClass:[NSArray class]] && rects.count > 0) {
        NSUInteger k;

        for (k = 0; k < rects.count; k++) {
            CGRect r = [(NSValue *)rects[k] CGRectValue];

            if (y > CGRectGetMidY(r)) slot = (NSInteger)k + 1;
        }

        if (slot <= 0) {
            lineY = CGRectGetMinY([(NSValue *)rects[0] CGRectValue]) - 3;
        } else if (slot >= (NSInteger)rects.count) {
            lineY = CGRectGetMaxY([(NSValue *)rects[rects.count - 1] CGRectValue]) - 2;
        } else {
            lineY = CGRectGetMinY([(NSValue *)rects[(NSUInteger)slot] CGRectValue]) - 3;
        }

        _dragTo = slot;
        _dragLine.frame = CGRectMake(_dragLine.frame.origin.x, lineY,
                                     _dragLine.frame.size.width, 3);
        _dragLine.hidden = NO;
    }
}

- (void)onCardLongPress:(UILongPressGestureRecognizer *)g
{
    UIView *card = g.view;
    NSMutableArray *arr = objc_getAssociatedObject(card, "arr");
    NSNumber *idx = objc_getAssociatedObject(card, "idx");
    CGPoint p = [g locationInView:_holder];

    if (![arr isKindOfClass:[NSMutableArray class]]) return;
    if (![idx isKindOfClass:[NSNumber class]]) return;

    {
        UIView *hit = [card hitTest:[g locationInView:card] withEvent:nil];

        if (hit && [hit isKindOfClass:[UIControl class]]) return;
    }

    if (_openSwipeCard == card) {
        [self closeSwipe];
        return;
    }

    if (g.state == UIGestureRecognizerStateBegan) {
        UIView *snap = [card snapshotViewAfterScreenUpdates:NO];

        _dragArr = arr;
        _dragCard = card;
        _dragFrom = idx.integerValue;
        _dragTo = _dragFrom;
        _dragGrab = p.y - CGRectGetMidY(card.frame);
        _dragTargetArr = nil;
        _dragSlot = 0;
        _dragCross = NO;
        _hoverArr = nil;
        _hoverT = 0;
        _lastY = p.y;
        _hoverTok++;
        _scroll.scrollEnabled = NO;

        _dragGhost = [[UIView alloc] initWithFrame:card.frame];
        _dragGhost.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
        _dragGhost.layer.cornerRadius = 14;
        _dragGhost.layer.masksToBounds = YES;
        _dragGhost.layer.borderWidth = 1.0;
        _dragGhost.layer.borderColor = ACCyan().CGColor;
        _dragGhost.alpha = 0.97;
        _dragGhost.userInteractionEnabled = NO;
        if (snap) {
            snap.frame = _dragGhost.bounds;
            snap.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            [_dragGhost addSubview:snap];
        }
        [_holder addSubview:_dragGhost];

        _dragLine = [[UIView alloc] initWithFrame:CGRectMake(card.frame.origin.x, 0,
                                                             card.frame.size.width, 3)];
        _dragLine.backgroundColor = ACCyan();
        _dragLine.layer.cornerRadius = 1.5;
        _dragLine.hidden = YES;
        _dragLine.userInteractionEnabled = NO;
        [_holder addSubview:_dragLine];

        card.alpha = 0.20;
        [self setHUD:@"拖到位置松手排序；在别的动作分支上停 0.3 秒才搬进去"];
    } else if (g.state == UIGestureRecognizerStateChanged) {
        [self dragGhostToY:p.y];
    } else {
        if (_dragArr && _dragCard && _dragCross && _dragTargetArr) {
            id obj = _dragArr[(NSUInteger)_dragFrom];
            NSInteger ins = MAX(0, MIN(_dragSlot, (NSInteger)_dragTargetArr.count));

            if (![obj isKindOfClass:[NSMutableDictionary class]]) {
                ins = -1;
            } else if ((id)[(NSMutableDictionary *)obj objectForKey:@"ok"] == (id)_dragTargetArr ||
                       (id)[(NSMutableDictionary *)obj objectForKey:@"fail"] == (id)_dragTargetArr) {
                ins = -1;   /* 别把动作塞进它自己的分支 */
            }

            if (ins >= 0) {
                [_dragArr removeObjectAtIndex:(NSUInteger)_dragFrom];
                ins = MAX(0, MIN(ins, (NSInteger)_dragTargetArr.count));
                [_dragTargetArr insertObject:obj atIndex:(NSUInteger)ins];
                ACSaveScript();
                [self setHUD:@"已移到这个分支里"];
            } else {
                [self setHUD:@"不能放进自己的分支"];
            }
            _dragCard.alpha = 1.0;
        } else if (_dragArr && _dragCard) {
            if (_dragTo != _dragFrom) {
                id obj = _dragArr[(NSUInteger)_dragFrom];
                NSInteger ins = (_dragTo > _dragFrom) ? (_dragTo - 1) : _dragTo;

                [_dragArr removeObjectAtIndex:(NSUInteger)_dragFrom];
                ins = MAX(0, MIN(ins, (NSInteger)_dragArr.count));
                [_dragArr insertObject:obj atIndex:(NSUInteger)ins];
                ACSaveScript();
                [self setHUD:@"顺序已调整"];
            } else {
                [self setHUD:@"位置未变"];
            }
            _dragCard.alpha = 1.0;
        }

        [_dragGhost removeFromSuperview];
        [_dragLine removeFromSuperview];
        _dragGhost = nil;
        _dragLine = nil;
        _dragCard = nil;
        _dragArr = nil;
        _scroll.scrollEnabled = YES;
        _dragTargetArr = nil;
        _dragCross = NO;
        _hoverArr = nil;
        _hoverTok++;
        [self refreshList];
    }
}

- (void)closeSwipe
{
    UIView *c = _openSwipeCard;
    UIButton *b;

    if (!c) return;
    b = objc_getAssociatedObject(c, "delBtn");
    _openSwipeCard = nil;

    [UIView animateWithDuration:0.16 animations:^{
        c.transform = CGAffineTransformIdentity;
        b.alpha = 0.0;
    }];
}

- (void)onSwipeDelete:(UISwipeGestureRecognizer *)g
{
    UIView *card = g.view;
    UIButton *b = objc_getAssociatedObject(card, "delBtn");

    if (!b) return;
    if (_openSwipeCard && _openSwipeCard != card) [self closeSwipe];

    _openSwipeCard = card;
    b.alpha = 1.0;
    [UIView animateWithDuration:0.18 animations:^{
        card.transform = CGAffineTransformMakeTranslation(-68, 0);
    }];
    [self setHUD:@"点「删除」才会删，点卡片可取消"];
}

- (void)onSwipeClose:(UISwipeGestureRecognizer *)g
{
    if (g.view == _openSwipeCard) [self closeSwipe];
}

- (void)onConfirmDeleteRow:(UIButton *)sender
{
    NSMutableArray *arr = objc_getAssociatedObject(sender, "arr");
    NSNumber *idx = objc_getAssociatedObject(sender, "idx");
    UIView *card = objc_getAssociatedObject(sender, "card");
    NSInteger i;

    if (![arr isKindOfClass:[NSMutableArray class]]) return;
    if (![idx isKindOfClass:[NSNumber class]]) return;

    i = idx.integerValue;
    if (i < 0 || i >= (NSInteger)arr.count) return;

    _openSwipeCard = nil;
    [UIView animateWithDuration:0.16 animations:^{
        sender.alpha = 0.0;
        if (card) {
            card.alpha = 0.0;
            card.transform = CGAffineTransformMakeTranslation(-40, 0);
        }
    } completion:^(BOOL done) {
        [arr removeObjectAtIndex:(NSUInteger)i];
        ACSaveScript();
        [self refreshList];
        [self setHUD:@"已删除该动作"];
    }];
}

#pragma mark 行的交互

- (void)onTapRow:(UITapGestureRecognizer *)g
{
    NSMutableDictionary *step = objc_getAssociatedObject(g.view, "step");
    NSString *type = step[@"type"];

    if (!step) return;

    {
        UIView *hit = [g.view hitTest:[g locationInView:g.view] withEvent:nil];

        if (hit && ([hit isKindOfClass:[UIControl class]] || hit.tag == 9401 || hit.tag == 9402)) return;
    }

    if (_openSwipeCard == g.view) {
        [self closeSwipe];
        return;
    }

    [self stopIfRunning];

    if (_deleteMode) {
        NSMutableArray *arr = objc_getAssociatedObject(g.view, "arr");
        NSNumber *idx = objc_getAssociatedObject(g.view, "idx");

        if ([arr isKindOfClass:[NSMutableArray class]] && idx) {
            NSInteger n = idx.integerValue;
            if (n >= 0 && n < (NSInteger)arr.count) {
                [arr removeObjectAtIndex:(NSUInteger)n];
                ACSaveScript();
            }
        }
        [self refreshList];
        return;
    }

    if ([type isEqualToString:@"find"]) {
        [self editFind:step];
    } else if ([type isEqualToString:@"read"]) {
        [self buildReadCard:step];
    } else if ([type isEqualToString:@"tap"]) {
        [self editTap:step];
    } else if ([type isEqualToString:@"swipe"]) {
        [self editSwipe:step];
    } else if ([type isEqualToString:@"text"]) {
        [self editText:step];
    } else if ([type isEqualToString:@"wait"]) {
        [self editWait:step];
    }
}

- (void)onBranchTap:(UITapGestureRecognizer *)g
{
    NSMutableArray *branch = objc_getAssociatedObject(g.view, "branch");
    NSString *name = objc_getAssociatedObject(g.view, "branchName");

    if (![branch isKindOfClass:[NSMutableArray class]]) return;

    gEditTarget = branch;
    gEditTargetName = name;
    [self refreshList];
    [self onAddAction];
}

- (NSMutableArray *)addTarget
{
    return gEditTarget ? gEditTarget : gScript;
}

#pragma mark 添加动作

- (void)addFind
{
    NSMutableDictionary *step;

    [self stopIfRunning];

    gPickHasInit = NO;
    gPickHasLimit = NO;

    /* 新建也走取点卡：卡里就能挪能缩放，确认后才正式加进脚本，取消不留空步骤 */
    step = ACNewStep(@"find");
    /* 新建的识图动作默认全局：不预设搜索范围，取点这一步也不改这个标记 */
    step[@"regional"] = @NO;
    step[@"rx"] = @0;
    step[@"ry"] = @0;
    step[@"rw"] = @0;
    step[@"rh"] = @0;
    _pickNewStep = step;

    [self editFind:step];
}

- (void)addTap
{
    [self stopIfRunning];
    [self pickPointThen:^(CGPoint p) {
        NSMutableDictionary *step = ACNewStep(@"tap");
        step[@"x"] = @(p.x);
        step[@"y"] = @(p.y);
        ACMarkOrigin(step);

        [[self addTarget] addObject:step];
        gEditTarget = nil;
        gEditTargetName = nil;
        ACSaveScript();
        [self refreshList];
        [self setHUD:[NSString stringWithFormat:@"已添加点击 (%.0f,%.0f)", p.x, p.y]];
    }];
}

- (void)addText
{
    NSMutableDictionary *step;

    [self stopIfRunning];

    step = ACNewStep(@"text");
    [[self addTarget] addObject:step];

    gEditTarget = nil;
    gEditTargetName = nil;
    ACSaveScript();
    [self refreshList];
    [self setHUD:@"已添加提示，写点字"];
    [self editText:step];
}

- (void)addRead
{
    NSMutableDictionary *step;

    [self stopIfRunning];

    step = ACNewStep(@"read");
    [[self addTarget] addObject:step];

    gEditTarget = nil;
    gEditTargetName = nil;
    ACSaveScript();
    [self refreshList];
    [self setHUD:@"已添加识字，点「文字」填要认的字"];
    [self buildReadCard:step];
}

- (void)addWait
{
    NSMutableDictionary *step;

    [self stopIfRunning];

    step = ACNewStep(@"wait");
    [[self addTarget] addObject:step];

    gEditTarget = nil;
    gEditTargetName = nil;
    ACSaveScript();
    [self refreshList];
    [self setHUD:@"已添加等待 300 ms"];
    [self editWait:step];
}

- (void)editWait:(NSMutableDictionary *)step
{
    UIView *card;
    CGFloat w, iw;
    UILabel *cap;
    UIButton *b;
    double ms = ACWaitMS(step);

    _editingStep = step;

    card = [self acOldCard:@"等待动作" height:206.0];
    w = card.frame.size.width;
    iw = w - 36;

    cap = [self label:@"执行到这一步时暂停，时间到自动继续"
                size:11 color:[UIColor colorWithWhite:1.0 alpha:0.50] bold:NO];
    cap.textAlignment = NSTextAlignmentCenter;
    cap.frame = CGRectMake(18, 50, iw, 15);
    [card addSubview:cap];

    {
        CGFloat bwn = 150.0;

        b = [self mini:[NSString stringWithFormat:@"等待 %@", ACWaitText(ms)]
               action:@selector(onWaitInput:)];
        b.tag = 111;
        b.frame = CGRectMake(18 + (iw - bwn) / 2.0, 74, bwn, 48);
        b.titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
        [b setTitleColor:ACCyan() forState:UIControlStateNormal];
        b.backgroundColor = [ACCyan() colorWithAlphaComponent:0.18];
        b.layer.borderWidth = 1.0;
        b.layer.borderColor = [ACCyan() colorWithAlphaComponent:0.45].CGColor;
        [card addSubview:b];
    }

    cap = [self label:@"可输入 200ms ～ 99999ms，1000ms = 1秒"
                size:9.5 color:[UIColor colorWithWhite:1.0 alpha:0.36] bold:NO];
    cap.textAlignment = NSTextAlignmentCenter;
    cap.frame = CGRectMake(18, 128, iw, 13);
    [card addSubview:cap];

    b = [self mini:@"完成" action:@selector(onDone:)];
    b.frame = CGRectMake(18, 154, iw, 38);
    b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.20];
    [card addSubview:b];
}

- (void)onWaitInput:(id)sender
{
    NSMutableDictionary *step = _editingStep;

    if (!step) return;

    [self askNumber:@"等待时长"
               hint:@"可输入 200ms ～ 99999ms，1000ms = 1 秒"
              value:[NSString stringWithFormat:@"%.0f", ACWaitMS(step)]
            decimal:NO minValue:200 maxValue:99999
              apply:^(double v) {
        step[@"ms"] = @(v);
        [step removeObjectForKey:@"dur"];
        ACSaveScript();
        [self refreshList];

        UIButton *b = (UIButton *)[self.window.rootViewController.view viewWithTag:111];
        if ([b isKindOfClass:[UIButton class]]) {
            [b setTitle:[NSString stringWithFormat:@"等待 %@", ACWaitText(v)]
               forState:UIControlStateNormal];
        }
    }];
}

- (void)addSwipe
{
    __weak ACManager *ws = self;

    [self stopIfRunning];

    [ws pickSwipeThen:^(CGPoint a, CGPoint b) {
        ACManager *ss = ws;
        NSMutableDictionary *step;

        if (!ss) return;

        step = ACNewStep(@"swipe");
        step[@"x1"] = @(a.x);
        step[@"y1"] = @(a.y);
        step[@"x2"] = @(b.x);
        step[@"y2"] = @(b.y);
        ACMarkOrigin(step);

        [[ss addTarget] addObject:step];
        gEditTarget = nil;
        gEditTargetName = nil;
        ACSaveScript();
        [ss refreshList];
        [ss setHUD:[NSString stringWithFormat:@"已添加滑动 (%.0f,%.0f)→(%.0f,%.0f)",
                    a.x, a.y, b.x, b.y]];
        [ss editSwipe:step];
    }];
}

- (void)editSwipe:(NSMutableDictionary *)step
{
    UIView *card;
    CGFloat w, iw;
    UILabel *cap;
    UIButton *b;
    double ms = step[@"ms"] ? [step[@"ms"] doubleValue] : 300.0;

    if (ms < 30) ms = 30;
    if (ms > 3000) ms = 3000;

    _editingStep = step;

    card = [self acOldCard:@"滑动动作" height:318.0];
    w = card.frame.size.width;
    iw = w - 36;

    cap = [self label:@"在屏幕上按住起点拖到终点，松手就设好"
                size:11 color:[UIColor colorWithWhite:1.0 alpha:0.50] bold:NO];
    cap.textAlignment = NSTextAlignmentCenter;
    cap.frame = CGRectMake(18, 50, iw, 15);
    [card addSubview:cap];

    cap = [self label:[NSString stringWithFormat:@"(%.0f, %.0f) → (%.0f, %.0f)",
                       [step[@"x1"] doubleValue], [step[@"y1"] doubleValue],
                       [step[@"x2"] doubleValue], [step[@"y2"] doubleValue]]
                size:13 color:[UIColor colorWithRed:0.93 green:0.45 blue:0.66 alpha:1.0] bold:YES];
    cap.textAlignment = NSTextAlignmentCenter;
    cap.frame = CGRectMake(18, 70, iw, 17);
    [card addSubview:cap];

    {
        NSString *n = step[@"note"];
        BOOL hn = ([n isKindOfClass:[NSString class]] && n.length > 0);
        UIButton *nb = [self mini:@"备注" action:@selector(onSwipeNote:)];

        nb.frame = CGRectMake(18, 92, iw, 30);
        nb.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
        nb.layer.cornerRadius = 10;
        nb.titleLabel.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightRegular];
        [nb setTitle:(hn ? n : @"备注（点这里填写）") forState:UIControlStateNormal];
        [nb setTitleColor:(hn ? [UIColor whiteColor]
                             : [UIColor colorWithWhite:1.0 alpha:0.35])
                forState:UIControlStateNormal];
        [card addSubview:nb];
    }

    b = [self mini:@"拖动重设起点 / 终点" action:@selector(onSwipeRedraw:)];
    b.tag = 131;
    b.frame = CGRectMake(18, 128, iw, 34);
    b.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightSemibold];
    [b setTitleColor:[UIColor colorWithRed:0.93 green:0.45 blue:0.66 alpha:1.0]
            forState:UIControlStateNormal];
    b.backgroundColor = [[UIColor colorWithRed:0.91 green:0.35 blue:0.58 alpha:1.0]
                         colorWithAlphaComponent:0.20];
    b.layer.borderWidth = 1.0;
    b.layer.borderColor = [[UIColor colorWithRed:0.91 green:0.35 blue:0.58 alpha:1.0]
                           colorWithAlphaComponent:0.45].CGColor;
    [card addSubview:b];

    b = [self mini:[NSString stringWithFormat:@"时长 %.0f ms", ms]
           action:@selector(onSwipeDur:)];
    b.tag = 133;
    b.frame = CGRectMake(18, 168, iw, 34);
    [b setTitleColor:ACCyan() forState:UIControlStateNormal];
    b.backgroundColor = [ACCyan() colorWithAlphaComponent:0.18];
    [card addSubview:b];

    {
        NSInteger times = step[@"times"] ? [step[@"times"] integerValue] : 1;

        if (times < 1) times = 1;
        if (times > 99) times = 99;

        b = [self mini:[NSString stringWithFormat:@"执行 %ld 次", (long)times]
               action:@selector(onSwipeTimes:)];
        b.tag = 134;
        b.frame = CGRectMake(18, 208, iw, 34);
        [b setTitleColor:[UIColor colorWithRed:0.36 green:0.74 blue:1.00 alpha:1.0]
                forState:UIControlStateNormal];
        b.backgroundColor = [[UIColor colorWithRed:0.28 green:0.64 blue:1.00 alpha:1.0]
                             colorWithAlphaComponent:0.18];
        [card addSubview:b];
    }

    cap = [self label:@"时长 30 ~ 3000 毫秒；次数 1 ~ 99，两次之间隔 80ms"
                size:9.5 color:[UIColor colorWithWhite:1.0 alpha:0.36] bold:NO];
    cap.textAlignment = NSTextAlignmentCenter;
    cap.frame = CGRectMake(18, 248, iw, 13);
    [card addSubview:cap];

    b = [self mini:@"完成" action:@selector(onDone:)];
    b.frame = CGRectMake(18, 268, iw, 38);
    b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.20];
    [card addSubview:b];
}

- (void)onSwipeNote:(id)sender
{
    if (!_editingStep) return;
    [self askNote:_editingStep isFind:NO];
}

- (void)onSwipeTimes:(id)sender
{
    NSMutableDictionary *step = _editingStep;
    NSInteger cur;

    if (!step) return;

    cur = step[@"times"] ? [step[@"times"] integerValue] : 1;
    if (cur < 1) cur = 1;

    [self askNumber:@"执行次数"
               hint:@"这条滑动连续执行几次，1 ~ 99"
              value:[NSString stringWithFormat:@"%ld", (long)cur]
            decimal:NO minValue:1 maxValue:99
              apply:^(double v) {
        UIButton *btn;

        step[@"times"] = @((NSInteger)v);
        ACSaveScript();
        [self refreshList];

        btn = (UIButton *)[self.window.rootViewController.view viewWithTag:134];
        if ([btn isKindOfClass:[UIButton class]]) {
            [btn setTitle:[NSString stringWithFormat:@"执行 %ld 次", (long)(NSInteger)v]
                 forState:UIControlStateNormal];
        }
    }];
}

- (void)onSwipeRedraw:(id)sender
{
    NSMutableDictionary *step = _editingStep;
    __weak ACManager *ws = self;

    if (!step) return;

    [self closeEditors];

    [ws pickSwipeThen:^(CGPoint a, CGPoint b) {
        ACManager *ss = ws;

        if (!ss) return;

        step[@"x1"] = @(a.x);
        step[@"y1"] = @(a.y);
        step[@"x2"] = @(b.x);
        step[@"y2"] = @(b.y);
        ACMarkOrigin(step);
        ACSaveScript();
        [ss refreshList];
        [ss editSwipe:step];
    }];
}

- (void)onSwipeDur:(id)sender
{
    NSMutableDictionary *step = _editingStep;
    double ms;

    if (!step) return;

    ms = step[@"ms"] ? [step[@"ms"] doubleValue] : 300.0;
    if (ms < 30) ms = 30;
    if (ms > 3000) ms = 3000;

    [self askNumber:@"滑动时长"
               hint:@"多少毫秒滑完，30 ~ 3000"
              value:[NSString stringWithFormat:@"%.0f", ms]
            decimal:NO minValue:30 maxValue:3000
              apply:^(double v) {
        UIButton *btn;

        step[@"ms"] = @(v);
        ACSaveScript();
        [self refreshList];

        btn = (UIButton *)[self.window.rootViewController.view viewWithTag:133];
        while (btn && ![btn isKindOfClass:[UIButton class]]) btn = nil;
        if ([btn isKindOfClass:[UIButton class]]) {
            [btn setTitle:[NSString stringWithFormat:@"时长 %.0f ms", v]
                 forState:UIControlStateNormal];
        }
    }];
}

- (void)editText:(NSMutableDictionary *)step
{
    UIView *card;
    CGFloat w, y;
    NSString *cur = step[@"text"];
    NSNumber *dn = step[@"dur"];
    double dur = dn ? [dn doubleValue] : 2.0;

    _editingStep = step;
    card = [self acOldCard:@"提示" height:232.0];
    w = card.frame.size.width;

    y = 52;
    y = [self sheetRow:card y:y width:w
                 title:(cur.length ? [NSString stringWithFormat:@"提示 · %@", cur] : @"提示")
                   sub:@"编辑文字，可写步骤走到哪一步了"
                 color:[UIColor colorWithWhite:1.0 alpha:0.13]
                 block:^{ [self askText:step]; }];

    y = [self sheetRow:card y:y width:w
                 title:[NSString stringWithFormat:@"显示时长 · %@", ACDurText(dur)]
                   sub:@"点击直接输入秒数，0.5 ~ 600"
                 color:[UIColor colorWithWhite:1.0 alpha:0.13]
                 block:^{ [self askTextDur:step]; }];

    [self sheetRow:card y:y + 2 width:w
             title:@"完成" sub:nil
             color:[UIColor colorWithWhite:1.0 alpha:0.20]
             block:^{ [self closeSheets]; }];
}

- (void)askTextDur:(NSMutableDictionary *)step
{
    double curDur;

    if (!step) return;

    curDur = step[@"dur"] ? [step[@"dur"] doubleValue] : 2.0;

    [self askNumber:@"提示显示时长"
               hint:@"填秒数，0.5 ~ 600，到点自动隐藏"
              value:[NSString stringWithFormat:@"%.1f", curDur]
            decimal:YES minValue:0.5 maxValue:600
              apply:^(double v) {
        step[@"dur"] = @(v);
        ACSaveScript();
        [self refreshList];
        [self closeSheets];
        [self setHUD:[NSString stringWithFormat:@"提示显示 %.1f 秒", v]];
    }];
}

- (UIWindow *)appKeyWindow
{
    UIApplication *app = [UIApplication sharedApplication];
    UIWindow *best = nil;

    for (UIWindow *w in app.windows) {
        if (w == self.window) continue;
        if (w.hidden || w.alpha < 0.01) continue;
        if (w.isKeyWindow) return w;
        if (!best && w.rootViewController) best = w;
    }
    if (best) return best;

    for (UIWindow *w in app.windows) {
        if (w == self.window) continue;
        if (w.rootViewController) return w;
    }
    return nil;
}

- (UIViewController *)topVC:(UIViewController *)vc
{
    while (vc.presentedViewController) {
        vc = vc.presentedViewController;
    }
    return vc;
}

- (void)reopenEditorFor:(NSMutableDictionary *)step
{
    NSString *t = step[@"type"];

    if ([t isEqualToString:@"find"]) {
        [self editFind:step];
    } else if ([t isEqualToString:@"read"]) {
        [self buildReadCard:step];
    } else if ([t isEqualToString:@"swipe"]) {
        [self editSwipe:step];
    } else if ([t isEqualToString:@"text"]) {
        [self editText:step];
    } else if ([t isEqualToString:@"wait"]) {
        [self editWait:step];
    } else {
        [self editTap:step];
    }
}

- (void)askNote:(NSMutableDictionary *)step isFind:(BOOL)isFind
{
    (void)isFind;
    UIAlertController *al;
    UIWindow *appWin;
    UIViewController *host;
    __block UITextField *field = nil;

    if (!self.window) return;

    al = [UIAlertController alertControllerWithTitle:@"备注"
                                             message:@"给这一步起个名字，列表里就直接显示它"
                                      preferredStyle:UIAlertControllerStyleAlert];
    [al addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        NSString *n = step[@"note"];
        tf.text = ([n isKindOfClass:[NSString class]] ? n : @"");
        tf.placeholder = @"例如：点登录";
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
        tf.returnKeyType = UIReturnKeyDone;
        field = tf;
    }];

    [al addAction:[UIAlertAction actionWithTitle:@"取消"
                                          style:UIAlertActionStyleCancel
                                        handler:^(UIAlertAction *a) {
        gAllowWindowKey = NO;
        if (appWin) [appWin makeKeyWindow];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [self reopenEditorFor:step];
        });
    }]];
    [al addAction:[UIAlertAction actionWithTitle:@"确定"
                                          style:UIAlertActionStyleDefault
                                        handler:^(UIAlertAction *a) {
        step[@"note"] = (field.text ?: @"");
        ACSaveScript();
        [self refreshList];

        gAllowWindowKey = NO;
        if (appWin) [appWin makeKeyWindow];

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [self reopenEditorFor:step];
        });
    }]];

    appWin = [self appKeyWindow];

    gAllowWindowKey = YES;
    [self.window makeKeyWindow];

    host = self.window.rootViewController;
    if (host) host = [self topVC:host];

    if (!host) {
        gAllowWindowKey = NO;
        [self setHUD:@"拿不到窗口，键盘无法弹出"];
        return;
    }

    @try {
        [host presentViewController:al animated:YES completion:nil];
    } @catch (NSException *e) {
        gAllowWindowKey = NO;
        [self setHUD:@"键盘不可用"];
    }
}

- (void)askText:(NSMutableDictionary *)step
{
    UIAlertController *al;
    UIWindow *appWin;
    UIViewController *host;
    __block UITextField *field = nil;
    __block BOOL ownKey = NO;

    if (!self.window) return;

    al = [UIAlertController alertControllerWithTitle:@"提示文字"
                                             message:@"执行到这一步时，显示在屏幕顶部"
                                      preferredStyle:UIAlertControllerStyleAlert];
    [al addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.text = step[@"text"];
        tf.placeholder = @"例如：进入第 2 步";
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
        tf.returnKeyType = UIReturnKeyDone;
        field = tf;
    }];

    [al addAction:[UIAlertAction actionWithTitle:@"取消"
                                          style:UIAlertActionStyleCancel
                                        handler:^(UIAlertAction *a) {
        gAllowWindowKey = NO;
        if (appWin) [appWin makeKeyWindow];
    }]];
    [al addAction:[UIAlertAction actionWithTitle:@"确定"
                                          style:UIAlertActionStyleDefault
                                        handler:^(UIAlertAction *a) {
        NSString *val = field.text ?: @"";

        step[@"text"] = val;
        ACSaveScript();
        [self refreshList];

        gAllowWindowKey = NO;
        if (appWin) [appWin makeKeyWindow];

        [self closeSheets];
        [self closeEditors];
    }]];

    appWin = [self appKeyWindow];

    gAllowWindowKey = YES;
    [self.window makeKeyWindow];
    ownKey = YES;

    host = self.window.rootViewController;
    if (host) host = [self topVC:host];

    if (!host) {
        gAllowWindowKey = NO;
        host = [self topVC:appWin.rootViewController];
        ownKey = NO;
    }

    if (!host) {
        gAllowWindowKey = NO;
        [self setHUD:@"拿不到窗口，键盘无法弹出"];
        return;
    }

    @try {
        [host presentViewController:al animated:YES completion:^{

            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                if (field && !field.isFirstResponder && al.presentingViewController) {
                    [field becomeFirstResponder];
                }
            });
        }];
    } @catch (NSException *e) {
        gAllowWindowKey = NO;
        if (appWin) [appWin makeKeyWindow];

        host = appWin.rootViewController ? [self topVC:appWin.rootViewController] : nil;
        if (host) {
            @try {
                [host presentViewController:al animated:YES completion:nil];
            } @catch (NSException *e2) {
                [self setHUD:@"键盘不可用，请直接用下面的预设"];
            }
        } else {
            [self setHUD:@"键盘不可用，请直接用下面的预设"];
        }
        (void)ownKey;
    }
}

#pragma mark 编辑动作

/* 老窗口模板：居中标题，没有右上两键、没有标题横线
 * 以后新建窗口默认走这张；要调整键/关闭键/横线/标题图标时再单独说 */
- (UIView *)acOldCard:(NSString *)title height:(CGFloat)h
{
    return [self acOldCard:title height:h width:0.0];
}

/* 老窗口也能指定宽度：maxW 传 0 是老规矩（最宽 320），
   传具体值就按那个宽度做（保存配置的命名窗口要 380） */
- (UIView *)acOldCard:(NSString *)title height:(CGFloat)h width:(CGFloat)maxW
{
    UIView *root = self.window.rootViewController.view;
    CGRect sb = ACScreenBounds();
    UIView *dim, *card;
    UILabel *t;
    CGFloat w;

    if (!root) return nil;
    if (h <= 0.0) h = 206.0;
    [self closeEditors];

    /* 被 closeEditors 直接摘掉的旧卡，栈里会留空条目，顺手清掉 */
    if (_sheetStack) {
        NSMutableArray *keep = [NSMutableArray array];

        for (NSArray *pair in _sheetStack) {
            if (pair.count == 2 && pair[1] && [(UIView *)pair[1] superview])
                [keep addObject:pair];
        }
        [_sheetStack setArray:keep];
    }

    dim = [[UIView alloc] initWithFrame:sb];
    dim.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.45];
    dim.tag = 7777;
    {
        UITapGestureRecognizer *tg = [[UITapGestureRecognizer alloc]
                                      initWithTarget:self
                                              action:@selector(onOldDimTap:)];
        [dim addGestureRecognizer:tg];
    }
    [root addSubview:dim];

    w = (maxW > 0.0) ? MIN(sb.size.width - 10.0, maxW) : MIN(sb.size.width - 24.0, 320.0);
    card = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, h)];
    card.center = [self sheetCenterForSize:card.frame.size];
    ACGlassify(card, 16);
    card.tag = 8888;
    [root addSubview:card];
    [self shadeLowerWindows];

    /* 也登记进弹窗栈：老窗口里的「完成 / 取消」走的是 closeSheets */
    if (!_sheetStack) _sheetStack = [NSMutableArray array];
    [_sheetStack addObject:@[dim, card]];

    {
        /* 按住窗口空白处就能拖走，按钮 / 滑块 / 输入框上不抢手势 */
        UIPanGestureRecognizer *pg = [[UIPanGestureRecognizer alloc]
                                      initWithTarget:self
                                              action:@selector(onOldCardPan:)];
        pg.cancelsTouchesInView = NO;
        pg.delegate = self;
        [card addGestureRecognizer:pg];
    }

    t = [self label:(title.length ? title : @"窗口") size:15.5
              color:[UIColor whiteColor] bold:YES];
    t.textAlignment = NSTextAlignmentCenter;
    t.frame = CGRectMake(14.0, 18.0, w - 28.0, 22.0);
    t.tag = 7841;
    [card addSubview:t];

    return card;
}

/* 老窗口版的选择卡：居中标题，没有铅笔 / 调整键 / 关闭键，也没有标题下横线；
   其它行为（层级暗度、点暗区关闭、进出栈）和 sheetCard 一致 */
- (UIView *)acOldSheet:(NSString *)title height:(CGFloat)height
{
    return [self acOldSheet:title height:height stacked:NO];
}

- (UIView *)acOldSheet:(NSString *)title height:(CGFloat)height stacked:(BOOL)stacked
{
    return [self acOldSheet:title width:0.0 height:height stacked:stacked barH:49.5];
}

- (UIView *)acOldSheet:(NSString *)title width:(CGFloat)width height:(CGFloat)height
               stacked:(BOOL)stacked barH:(CGFloat)barH
{
    UIView *root = self.window.rootViewController.view;
    CGRect sb = ACScreenBounds();
    UIView *dim, *card;
    UILabel *t;
    CGFloat w;
    SEL dimSel;

    if (!root) return nil;
    if (height <= 0.0) height = 260.0;
    if (!stacked) [self closeSheets];

    dim = [[UIView alloc] initWithFrame:sb];
    dim.backgroundColor = [UIColor colorWithWhite:0.0 alpha:(stacked ? 0.34 : 0.56)];
    dim.tag = stacked ? 9903 : 9901;
    dimSel = @selector(onStackDimTap:);
    {
        UITapGestureRecognizer *g = [[UITapGestureRecognizer alloc] initWithTarget:self
                                                                           action:dimSel];
        g.cancelsTouchesInView = NO;
        [dim addGestureRecognizer:g];
    }
    [root addSubview:dim];

    w = MIN(sb.size.width - 24.0, 320.0);
    if (width > 0.0) w = MIN(w, MIN(sb.size.width - 20.0, width));
    card = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, height)];
    /* 设置 / 分享 / 音乐 / 添加动作这些卡：一律屏幕垂直居中，不跟着主面板跑 */
    {
        CGPoint c = CGPointMake(sb.size.width / 2.0, sb.size.height / 2.0);

        c.y = MAX(height / 2.0 + 20.0, MIN(sb.size.height - height / 2.0 - 20.0, c.y));
        card.center = c;
    }
    ACGlassify(card, 22);
    card.layer.shadowColor = [UIColor blackColor].CGColor;
    card.layer.shadowOpacity = 0.38;
    card.layer.shadowRadius = 28;
    card.layer.shadowOffset = CGSizeMake(0, 16);
    card.tag = (stacked ? 9904 : 9902);
    [root addSubview:card];

    if (!_sheetStack) _sheetStack = [NSMutableArray array];
    [_sheetStack addObject:@[dim, card]];

    t = [self label:(title.length ? title : @"窗口") size:15.5
              color:[UIColor whiteColor] bold:YES];
    t.textAlignment = NSTextAlignmentCenter;
    t.frame = CGRectMake(14.0, 18.0, w - 28.0, 22.0);
    t.tag = 7841;
    [card addSubview:t];

    (void)barH;

    return card;
}

- (UIView *)openEditor:(NSString *)title height:(CGFloat)h
{
    UIView *root = self.window.rootViewController.view;
    CGRect sb = ACScreenBounds();
    UIView *dim;
    UIView *card;
    UILabel *t;
    CGFloat w;

    if (h <= 0.0) h = kACCardH;
    [self closeEditors];

    dim = [[UIView alloc] initWithFrame:sb];
    dim.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.45];
    dim.tag = 7777;
    [root addSubview:dim];

    w = MIN(sb.size.width - 24.0, 320.0);
    card = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, h)];
    card.center = [self sheetCenterForSize:card.frame.size];
    ACGlassify(card, 16);
    card.tag = 8888;
    [root addSubview:card];
    [self shadeLowerWindows];

    [self acDressCard:card title:title headerH:44.0];
    (void)t;

    [self enableDragResize:card stripHeight:44.0];

    return card;
}

/* 多层窗口：除最上层外每层压一层暗，避免半透明互相透字 */
- (void)shadeLowerWindows
{
    UIView *root = self.window.rootViewController.view;
    NSMutableArray *wins = [NSMutableArray array];
    NSUInteger i, n;

    for (UIView *v in root.subviews) {
        if (v.tag == 8888) {
            [wins addObject:v];
        } else if (v == _panel && !_panel.hidden) {
            [wins addObject:v];
        }
    }

    n = wins.count;
    for (i = 0; i < n; i++) {
        UIView *w = wins[i];
        UIView *d = [w viewWithTag:9560];

        if (i + 1 < n) {
            if (!d) {
                d = [[UIView alloc] initWithFrame:w.bounds];
                d.tag = 9560;
                d.userInteractionEnabled = NO;
                d.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.22];
                d.layer.cornerRadius = w.layer.cornerRadius;
                d.layer.masksToBounds = YES;
                d.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
                [w addSubview:d];
            }
            [w bringSubviewToFront:d];
        } else {
            if (d) [d removeFromSuperview];
        }
    }
}

- (void)closeEditors
{
    UIView *root = self.window.rootViewController.view;
    for (UIView *v in [root.subviews copy]) {
        if (v.tag == 7777 || v.tag == 8888 || v.tag == 8889 || v.tag == 8890 ||
            v.tag == 8893 || v.tag == 8894 || v.tag == 8896) {
            [v removeFromSuperview];
        }
    }
    _findResizeMode = NO;
    if (_panel) {
        UIView *d = [_panel viewWithTag:9560];

        if (d) [d removeFromSuperview];
    }
}

- (UIButton *)mini:(NSString *)title action:(SEL)sel
{
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12];
    b.layer.cornerRadius = 9;
    [b addTarget:self action:sel forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (UIButton *)modeChip:(NSString *)title tag:(NSInteger)tag on:(BOOL)on
{
    UIButton *b = [self mini:title action:@selector(onFindMode:)];

    b.tag = tag;
    b.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];

    if (on) {
        b.backgroundColor = [ACCyan() colorWithAlphaComponent:0.26];
        b.layer.borderWidth = 1.0;
        b.layer.borderColor = [ACCyan() colorWithAlphaComponent:0.60].CGColor;
        [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    } else {
        b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.07];
        [b setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.58] forState:UIControlStateNormal];
    }
    return b;
}

#pragma mark 识字动作

- (UIView *)readCardHost:(UIView *)v
{
    UIView *root = self.window.rootViewController.view;
    UIView *outer = nil;

    while (v) {
        if (v.tag == 8888 || v.tag == 9902 || v.tag == 9904) return v;
        if (root && v.superview == root) outer = v;   /* 兜底：最外层那张卡 */
        v = v.superview;
    }
    return outer;
}

- (void)dropReadCard
{
    NSMutableArray *keep = [NSMutableArray array];

    if (![_sheetStack isKindOfClass:[NSMutableArray class]]) return;

    for (NSArray *pair in _sheetStack) {
        UIView *card = ([pair isKindOfClass:[NSArray class]] && pair.count > 1) ? pair[1] : nil;

        if ([card isKindOfClass:[UIView class]] && [card viewWithTag:9210]) {
            [[pair objectAtIndex:0] removeFromSuperview];
            [card removeFromSuperview];
        } else {
            [keep addObject:pair];
        }
    }
    _sheetStack = keep;

    /* 卡片收了就把整屏图放掉，几十兆别常驻 */
    ACReadShotClear();
}

- (void)buildReadCard:(NSMutableDictionary *)step
{
    UIView *card, *pv, *cp;
    UILabel *l;
    UIButton *b;
    UISlider *sl;
    CGFloat w;
    NSString *word;
    BOOL regional;
    NSInteger i;

    if (!step) return;

    word = step[@"word"];
    if (![word isKindOfClass:[NSString class]]) word = @"";
    regional = [step[@"regional"] boolValue];

    _editingStep = step;
    _readStep = step;

    [self dropReadCard];

    card = [self acOldCard:@"识字" height:348.0];
    if (!card) return;
    w = card.frame.size.width;

    {
        /* 老窗口标题居中，往上收一点，别压到下面那行「全屏 / 区域 / 重新框选」 */
        UIView *ttl = [card viewWithTag:7841];

        if (ttl) ttl.frame = CGRectMake(14.0, 5.0, w - 28.0, 22.0);
    }

    /* 顶行：全屏模式 / 区域模式 / 重新框选 */
    for (i = 0; i < 2; i++) {
        BOOL on = (i == 1) ? regional : !regional;
        UIButton *sg = [UIButton buttonWithType:UIButtonTypeCustom];

        sg.frame = CGRectMake(14.0 + i * 68.0, 38.0, 62.0, 20.0);
        sg.tag = 9200 + i;
        sg.titleLabel.font = [UIFont systemFontOfSize:9.5 weight:UIFontWeightSemibold];
        sg.layer.cornerRadius = 10.0;
        sg.backgroundColor = on ? ACBlue() : [UIColor colorWithWhite:1.0 alpha:0.10];
        [sg setTitle:(i == 1 ? @"区域模式" : @"全屏模式") forState:UIControlStateNormal];
        [sg setTitleColor:(on ? [UIColor whiteColor] : [UIColor colorWithWhite:1.0 alpha:0.62])
                 forState:UIControlStateNormal];
        [sg addTarget:self action:@selector(onReadSeg:)
     forControlEvents:UIControlEventTouchUpInside];
        [card addSubview:sg];
    }

    b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.frame = CGRectMake(150.0, 38.0, 66.0, 20.0);
    b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
    b.layer.cornerRadius = 10.0;
    b.titleLabel.font = [UIFont systemFontOfSize:9.5 weight:UIFontWeightSemibold];
    [b setTitle:@"重新框选" forState:UIControlStateNormal];
    [b setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.82] forState:UIControlStateNormal];
    [b addTarget:self action:@selector(onReadReframe:)
 forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:b];

    /* 左边：当前屏幕预览 */
    pv = [[UIView alloc] initWithFrame:CGRectMake(14.0, 62.0, 141.0, 92.0)];
    pv.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.26];
    pv.layer.cornerRadius = 8.0;
    pv.layer.masksToBounds = YES;
    pv.tag = 9210;
    [pv addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self
                                                                   action:@selector(onReadPreviewTap:)]];
    [card addSubview:pv];

    {
        UIImageView *iv = [[UIImageView alloc] initWithFrame:pv.bounds];

        iv.tag = 9211;
        iv.contentMode = UIViewContentModeScaleAspectFill;
        iv.clipsToBounds = YES;
        [pv addSubview:iv];

        l = [self label:@"点这里看当前屏幕" size:9 color:[UIColor colorWithWhite:1.0 alpha:0.42] bold:NO];
        l.frame = CGRectMake(8.0, 74.0, 125.0, 12.0);
        l.textAlignment = NSTextAlignmentCenter;
        l.tag = 9213;
        [pv addSubview:l];
    }

    /* 状态胶囊：只显示匹配结果，点了不做事 */
    cp = [[UIView alloc] initWithFrame:CGRectMake(14.0, 158.0, 141.0, 24.0)];
    cp.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
    cp.layer.cornerRadius = 12.0;
    cp.tag = 9220;
    [card addSubview:cp];

    /* 不放圆点，整条胶囊只装一行字，水平垂直都居中 */
    l = [self label:@"等待测试匹配" size:12 color:[UIColor colorWithWhite:1.0 alpha:0.55] bold:YES];
    l.frame = CGRectMake(0.0, 0.0, 141.0, 24.0);
    l.textAlignment = NSTextAlignmentCenter;
    l.tag = 9221;
    [cp addSubview:l];

    /* 右边空隙放测试按钮 */
    {
        UIButton *tb = [UIButton buttonWithType:UIButtonTypeCustom];

        tb.frame = CGRectMake(165.0, 158.0, w - 179.0, 24.0);
        tb.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.07];
        tb.layer.cornerRadius = 11.0;
        tb.layer.borderWidth = 1.0;
        tb.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.12].CGColor;
        tb.titleLabel.font = [UIFont systemFontOfSize:10 weight:UIFontWeightSemibold];
        tb.titleLabel.adjustsFontSizeToFitWidth = YES;
        tb.titleLabel.minimumScaleFactor = 0.80;
        [tb setTitle:@"测试是否匹配" forState:UIControlStateNormal];
        [tb setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.92] forState:UIControlStateNormal];
        tb.tag = 9223;
        [tb addTarget:self action:@selector(onReadTest:)
     forControlEvents:UIControlEventTouchUpInside];
        [card addSubview:tb];
    }

    /* 右边三行参数 */
    {
        NSArray *names = @[@"文字", @"匹配", @"点击"];

        for (i = 0; i < 3; i++) {
            UIView *row = [[UIView alloc] initWithFrame:CGRectMake(165.0, 62.0 + i * 30.0,
                                                                   w - 179.0, 26.0)];

            row.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.09];
            row.layer.cornerRadius = 8.0;
            row.tag = 9230 + i;
            [row addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self
                                                                           action:@selector(onReadRow:)]];
            [card addSubview:row];

            l = [self label:names[(NSUInteger)i] size:9.5
                      color:[UIColor colorWithWhite:1.0 alpha:0.50] bold:NO];
            l.frame = CGRectMake(9.0, 5.0, 44.0, 16.0);
            [row addSubview:l];

            l = [self label:@"" size:10 color:[UIColor whiteColor] bold:YES];
            l.frame = CGRectMake(50.0, 5.0, w - 179.0 - 58.0, 16.0);
            l.textAlignment = NSTextAlignmentRight;
            l.adjustsFontSizeToFitWidth = YES;
            l.minimumScaleFactor = 0.62;
            l.tag = 9241 + i;
            [row addSubview:l];
        }
    }

    /* 相似度 */
    {
        double th = step[@"thresh"] ? [step[@"thresh"] doubleValue] : 0.85;

        if (th < 0.5) th = 0.5;
        if (th > 1.0) th = 1.0;

        l = [self label:@"相似度" size:9.5 color:[UIColor colorWithWhite:1.0 alpha:0.62] bold:NO];
        l.frame = CGRectMake(14.0, 191.0, 60.0, 14.0);
        [card addSubview:l];

        l = [self label:@"" size:10 color:[UIColor whiteColor] bold:YES];
        l.frame = CGRectMake(w - 60.0, 190.0, 46.0, 16.0);
        l.textAlignment = NSTextAlignmentRight;
        l.tag = 9250;
        [card addSubview:l];

        sl = [[UISlider alloc] initWithFrame:CGRectMake(14.0, 203.0, w - 28.0, 18.0)];
        sl.minimumValue = 0.50;
        sl.maximumValue = 1.0;
        sl.value = th;
        sl.minimumTrackTintColor = ACBlue();
        sl.maximumTrackTintColor = [UIColor colorWithWhite:1.0 alpha:0.14];
        sl.thumbTintColor = [UIColor whiteColor];
        sl.tag = 9251;
        [sl addTarget:self action:@selector(onReadThresh:)
     forControlEvents:UIControlEventValueChanged];
        [sl addTarget:self action:@selector(onReadThreshCommit:)
     forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside];
        [card addSubview:sl];
    }

    /* 命中之后干什么、没命中之后干什么：和执行逻辑里的 click / retry / retryCnt 一一对应 */
    {
        BOOL on = (step[@"click"] ? [step[@"click"] boolValue] : YES);
        UIView *kn;

        l = [self label:@"匹配成功后点击" size:11
                 color:[UIColor colorWithWhite:1.0 alpha:0.78] bold:NO];
        l.frame = CGRectMake(16.0, 230.0, w - 96.0, 22.0);
        [card addSubview:l];

        b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.frame = CGRectMake(w - 62.0, 228.0, 46.0, 26.0);
        b.backgroundColor = on ? ACBlue() : [UIColor colorWithWhite:1.0 alpha:0.18];
        b.layer.cornerRadius = 13.0;
        b.tag = 9260;
        [b addTarget:self action:@selector(onReadClickToggle:)
    forControlEvents:UIControlEventTouchUpInside];
        [card addSubview:b];

        kn = [[UIView alloc] initWithFrame:CGRectMake((on ? 24.0 : 4.0), 3.0, 20.0, 20.0)];
        kn.backgroundColor = [UIColor whiteColor];
        kn.layer.cornerRadius = 10.0;
        kn.userInteractionEnabled = NO;
        kn.tag = 9263;
        [b addSubview:kn];
    }

    {
        double rs = (step[@"retry"] ? [step[@"retry"] doubleValue] : 0.0);

        l = [self label:@"未匹配时 隔几秒再找" size:11
                 color:[UIColor colorWithWhite:1.0 alpha:0.78] bold:NO];
        l.frame = CGRectMake(16.0, 260.0, w - 96.0, 22.0);
        [card addSubview:l];

        b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.frame = CGRectMake(w - 90.0, 258.0, 74.0, 24.0);
        b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
        b.layer.cornerRadius = 12.0;
        b.titleLabel.font = [UIFont systemFontOfSize:10 weight:UIFontWeightSemibold];
        [b setTitle:(rs <= 0.0 ? @"不再找" : ACDurText(rs)) forState:UIControlStateNormal];
        [b setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.9] forState:UIControlStateNormal];
        b.tag = 9261;
        [b addTarget:self action:@selector(onReadRetrySec:)
    forControlEvents:UIControlEventTouchUpInside];
        [card addSubview:b];
    }

    {
        NSInteger rc = (step[@"retryCnt"] ? [step[@"retryCnt"] integerValue] : 0);

        l = [self label:@"最多重试几次" size:11
                 color:[UIColor colorWithWhite:1.0 alpha:0.78] bold:NO];
        l.frame = CGRectMake(16.0, 290.0, w - 96.0, 22.0);
        [card addSubview:l];

        b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.frame = CGRectMake(w - 90.0, 288.0, 74.0, 24.0);
        b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
        b.layer.cornerRadius = 12.0;
        b.titleLabel.font = [UIFont systemFontOfSize:10 weight:UIFontWeightSemibold];
        [b setTitle:(rc <= 0 ? @"不重复" : [NSString stringWithFormat:@"%ld 次", (long)rc])
            forState:UIControlStateNormal];
        [b setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.9] forState:UIControlStateNormal];
        b.tag = 9262;
        [b addTarget:self action:@selector(onReadRetryCnt:)
    forControlEvents:UIControlEventTouchUpInside];
        [card addSubview:b];
    }

    b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.frame = CGRectMake(14.0, 316.0, 141.0, 26.0);
    b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12];
    b.layer.cornerRadius = 13.0;
    b.titleLabel.font = [UIFont systemFontOfSize:11 weight:UIFontWeightSemibold];
    [b setTitle:@"取消" forState:UIControlStateNormal];
    [b setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.86] forState:UIControlStateNormal];
    [b addTarget:self action:@selector(onReadCancel:)
 forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:b];

    b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.frame = CGRectMake(165.0, 316.0, w - 179.0, 26.0);
    b.backgroundColor = ACBlue();
    b.layer.cornerRadius = 13.0;
    b.titleLabel.font = [UIFont systemFontOfSize:11 weight:UIFontWeightBold];
    [b setTitle:@"完成" forState:UIControlStateNormal];
    [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [b addTarget:self action:@selector(onReadDone:)
 forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:b];

    [self readSyncCard:card];
    [self readPreview:card];
}

/* 把命中的位置画到预览缩略图上，同时记下图片像素坐标给大图用 */
- (void)readPaintHits:(NSArray *)hits off:(CGPoint)off shot:(UIImage *)shot card:(UIView *)card
{
    UIView *pv;
    UIImageView *iv;
    NSMutableArray *mk;

    if (!card || !shot) return;

    pv = [card viewWithTag:9210];
    iv = (UIImageView *)[card viewWithTag:9211];

    if ([iv isKindOfClass:[UIImageView class]]) iv.image = shot;

    if (pv) {
        for (UIView *v in [pv.subviews copy]) {
            if (v.tag >= 9270 && v.tag < 9300) [v removeFromSuperview];
        }
    }

    gReadMarks = nil;
    if (hits.count == 0 || !pv) return;

    {
        CGFloat pw = pv.frame.size.width, ph = pv.frame.size.height;
        CGFloat sx = MAX(pw / shot.size.width, ph / shot.size.height);
        CGFloat ox = (pw - shot.size.width * sx) / 2.0;
        CGFloat oy = (ph - shot.size.height * sx) / 2.0;
        NSInteger k, lim = (NSInteger)MIN((NSUInteger)6, hits.count);

        mk = [NSMutableArray array];

        for (k = 0; k < lim; k++) {
            NSDictionary *h = hits[(NSUInteger)k];
            UIView *bx = [[UIView alloc] initWithFrame:
                          CGRectMake((([h[@"x"] doubleValue] - off.x) * sx) + ox,
                                     (([h[@"y"] doubleValue] - off.y) * sx) + oy,
                                     [h[@"w"] doubleValue] * sx,
                                     [h[@"h"] doubleValue] * sx)];

            [mk addObject:@[ @([h[@"x"] doubleValue] - off.x),
                             @([h[@"y"] doubleValue] - off.y),
                             @([h[@"w"] doubleValue]),
                             @([h[@"h"] doubleValue]) ]];

            bx.tag = 9270 + k;
            bx.backgroundColor = [UIColor clearColor];
            bx.layer.borderColor = [UIColor colorWithRed:0.34 green:0.74 blue:1.0
                                                  alpha:0.95].CGColor;
            bx.layer.borderWidth = 1.6;
            bx.userInteractionEnabled = NO;
            [pv addSubview:bx];
        }
        gReadMarks = [mk copy];
    }
}

/* 只把状态胶囊和预览框清回等待态，不截图也不识别 */
- (void)readStatusReset:(UIView *)card
{
    UIView *pv;
    UIView *cp;
    UIView *dot;
    UILabel *st;

    if (!card) return;

    gReadMarks = nil;

    pv = [card viewWithTag:9210];
    if (pv) {
        for (UIView *v in [pv.subviews copy]) {
            if (v.tag >= 9270 && v.tag < 9300) [v removeFromSuperview];
        }
    }

    cp = [card viewWithTag:9220];
    dot = [card viewWithTag:9222];
    st = (UILabel *)[card viewWithTag:9221];

    if ([cp isKindOfClass:[UIView class]])
        cp.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
    if ([dot isKindOfClass:[UIView class]])
        dot.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.35];
    if ([st isKindOfClass:[UILabel class]]) {
        st.text = @"等待测试匹配";
        st.textColor = [UIColor colorWithWhite:1.0 alpha:0.55];
    }
}

- (void)readSyncCard:(UIView *)card
{
    NSMutableDictionary *step = _readStep;
    UILabel *l;
    UISlider *sl;
    NSString *word;
    NSInteger mode, pick, i;
    BOOL regional;
    double th;

    if (!card || !step) return;

    word = step[@"word"];
    if (![word isKindOfClass:[NSString class]]) word = @"";
    mode = step[@"mode"] ? [step[@"mode"] integerValue] : 1;
    pick = step[@"pick"] ? [step[@"pick"] integerValue] : 1;
    regional = [step[@"regional"] boolValue];
    th = step[@"thresh"] ? [step[@"thresh"] doubleValue] : 0.85;

    for (i = 0; i < 2; i++) {
        UIButton *sg = (UIButton *)[card viewWithTag:9200 + i];
        BOOL on = (i == 1) ? regional : !regional;

        if (![sg isKindOfClass:[UIButton class]]) continue;
        sg.backgroundColor = on ? ACBlue() : [UIColor colorWithWhite:1.0 alpha:0.10];
        [sg setTitleColor:(on ? [UIColor whiteColor] : [UIColor colorWithWhite:1.0 alpha:0.62])
                 forState:UIControlStateNormal];
    }

    l = (UILabel *)[card viewWithTag:9241];
    if ([l isKindOfClass:[UILabel class]]) l.text = word.length ? word : @"未填";
    l = (UILabel *)[card viewWithTag:9242];
    if ([l isKindOfClass:[UILabel class]]) l.text = ACReadModeName(mode);
    l = (UILabel *)[card viewWithTag:9243];
    if ([l isKindOfClass:[UILabel class]]) l.text = (pick == 0) ? @"每一处" : @"第一处";

    l = (UILabel *)[card viewWithTag:9250];
    if ([l isKindOfClass:[UILabel class]])
        l.text = [NSString stringWithFormat:@"%.0f%%", th * 100.0];

    sl = (UISlider *)[card viewWithTag:9251];
    if ([sl isKindOfClass:[UISlider class]]) sl.value = th;

    {
        BOOL on = (step[@"click"] ? [step[@"click"] boolValue] : YES);
        UIButton *kb = (UIButton *)[card viewWithTag:9260];
        UIView *kn = [card viewWithTag:9263];

        if ([kb isKindOfClass:[UIButton class]])
            kb.backgroundColor = on ? ACBlue() : [UIColor colorWithWhite:1.0 alpha:0.18];
        if (kn) kn.frame = CGRectMake((on ? 24.0 : 4.0), 3.0, 20.0, 20.0);
    }
    {
        UIButton *rb = (UIButton *)[card viewWithTag:9261];
        double rs = (step[@"retry"] ? [step[@"retry"] doubleValue] : 0.0);

        if ([rb isKindOfClass:[UIButton class]])
            [rb setTitle:(rs <= 0.0 ? @"不再找" : ACDurText(rs)) forState:UIControlStateNormal];
    }
    {
        UIButton *cb = (UIButton *)[card viewWithTag:9262];
        NSInteger rc = (step[@"retryCnt"] ? [step[@"retryCnt"] integerValue] : 0);

        if ([cb isKindOfClass:[UIButton class]])
            [cb setTitle:(rc <= 0 ? @"不重复" : [NSString stringWithFormat:@"%ld 次", (long)rc])
               forState:UIControlStateNormal];
    }
}

- (void)readPreview:(UIView *)card
{
    NSMutableDictionary *step = _readStep;
    NSString *word;
    NSInteger mode;
    double th;
    BOOL regional;
    CGRect reg;
    __weak typeof(self) ws = self;

    if (!card || !step) return;

    word = step[@"word"];
    if (![word isKindOfClass:[NSString class]]) word = @"";
    mode = step[@"mode"] ? [step[@"mode"] integerValue] : 1;
    th = step[@"thresh"] ? [step[@"thresh"] doubleValue] : 0.85;
    regional = [step[@"regional"] boolValue];
    reg = CGRectMake([step[@"rx"] doubleValue], [step[@"ry"] doubleValue],
                     [step[@"rw"] doubleValue], [step[@"rh"] doubleValue]);

    {
        UIView *pv = [card viewWithTag:9210];

        if (pv) {
            for (UIView *v in [pv.subviews copy]) {
                if (v.tag >= 9270 && v.tag < 9300) [v removeFromSuperview];
            }
        }
    }

    /* 每次重认都先回到等待态，别把上一轮的绿/红留在这儿误导 */
    {
        UIView *cp0 = [card viewWithTag:9220];
        UIView *dot0 = [card viewWithTag:9222];
        UILabel *st0 = (UILabel *)[card viewWithTag:9221];

        if ([cp0 isKindOfClass:[UIView class]])
            cp0.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
        if ([dot0 isKindOfClass:[UIView class]])
            dot0.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.35];
        if ([st0 isKindOfClass:[UILabel class]]) {
            st0.text = @"等待测试匹配";
            st0.textColor = [UIColor colorWithWhite:1.0 alpha:0.55];
        }
    }

    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        UIImage *shot = nil;
        __block UIImage *full = nil;
        CGPoint off = CGPointZero;
        NSArray *hits = nil;

        /* 整屏图 3 秒内复用：切全屏 / 区域只是换裁剪范围，重新截屏会让画面闪黑 */
        dispatch_sync(dispatch_get_main_queue(), ^{
            full = ACReadShotFull(NO);
        });

        if (regional && reg.size.width >= 3.0 && reg.size.height >= 3.0) {
            UIWindow *kw = ACKeyWindow();
            CGRect wb = kw ? kw.bounds : [UIScreen mainScreen].bounds;

            shot = ACReadShotCrop(full, reg, wb);
            if (!shot) shot = ACSnapshotRegionSync(reg);
            off = CGPointMake(floor(reg.origin.x), floor(reg.origin.y));
        } else {
            shot = full;
        }
        if (shot && word.length > 0) hits = ACReadFindInImage(shot, off, word, mode, th);

        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(ws) ss = ws;
            UIView *c = nil;
            UIView *pv = nil;
            UIImageView *iv = nil;
            UIView *cp = nil;
            UIView *dot = nil;
            UILabel *st = nil;

            if (!ss) return;
            for (NSArray *pair in ss->_sheetStack) {
                UIView *cd = ([pair isKindOfClass:[NSArray class]] && pair.count > 1)
                    ? pair[1] : nil;

                if ([cd isKindOfClass:[UIView class]] && [cd viewWithTag:9210]) {
                    c = cd;
                    break;
                }
            }
            if (!c) return;

            pv = [c viewWithTag:9210];
            iv = (UIImageView *)[c viewWithTag:9211];
            cp = [c viewWithTag:9220];
            dot = [c viewWithTag:9222];
            st = (UILabel *)[c viewWithTag:9221];

            [ss readPaintHits:hits off:off shot:shot card:c];

            if (word.length == 0) {
                if ([st isKindOfClass:[UILabel class]]) {
                    st.text = @"等待测试匹配";
                    st.textColor = [UIColor colorWithWhite:1.0 alpha:0.55];
                }
                if ([dot isKindOfClass:[UIView class]])
                    dot.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.35];
                if ([cp isKindOfClass:[UIView class]])
                    cp.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
            } else if (hits.count > 0) {
                if ([st isKindOfClass:[UILabel class]]) {
                    st.text = [NSString stringWithFormat:@"已找到 %lu 处",
                               (unsigned long)hits.count];
                    st.textColor = [UIColor colorWithRed:0.30 green:0.85 blue:0.52 alpha:1.0];
                }
                if ([dot isKindOfClass:[UIView class]])
                    dot.backgroundColor = [UIColor colorWithRed:0.28 green:0.84 blue:0.57 alpha:1.0];
                if ([cp isKindOfClass:[UIView class]])
                    cp.backgroundColor = [UIColor colorWithRed:0.10 green:0.42 blue:0.30 alpha:0.46];
            } else {
                if ([st isKindOfClass:[UILabel class]]) {
                    st.text = @"匹配失败";
                    st.textColor = [UIColor colorWithRed:1.00 green:0.34 blue:0.38 alpha:1.0];
                }
                if ([dot isKindOfClass:[UIView class]])
                    dot.backgroundColor = [UIColor colorWithRed:0.95 green:0.40 blue:0.36 alpha:1.0];
                if ([cp isKindOfClass:[UIView class]])
                    cp.backgroundColor = [UIColor colorWithRed:0.42 green:0.15 blue:0.15 alpha:0.44];
            }
        });
    });
}

- (void)onReadSeg:(UIButton *)b
{
    NSMutableDictionary *step = _readStep;
    UIView *card;

    if (!step) return;
    card = [self readCardHost:b];
    if (!card) return;

    if (b.tag == 9201) {
        step[@"regional"] = @YES;
        if ([step[@"rw"] doubleValue] < 3.0 || [step[@"rh"] doubleValue] < 3.0) {
            [self setHUD:@"还没框范围，点「重新框选」圈一块"];
        }
    } else {
        step[@"regional"] = @NO;
    }
    ACSaveScript();
    [self readSyncCard:card];
    [self readPreview:card];
    [self refreshList];
}

- (void)onReadRow:(UITapGestureRecognizer *)g
{
    NSMutableDictionary *step = _readStep;
    NSInteger k = g.view.tag - 9230;
    UIView *card;
    __weak typeof(self) ws = self;

    if (!step) return;
    card = [self readCardHost:g.view];
    if (!card) return;

    if (k == 0) {
        NSString *cur = step[@"word"];

        if (![cur isKindOfClass:[NSString class]]) cur = @"";
        [self askString:@"识字"
                   hint:@"要认哪几个字？屏幕上出现就算匹配（一段话里包含也算）"
                  value:cur
                  apply:^(NSString *t) {
            __strong typeof(ws) ss = ws;

            if (!ss) return;
            step[@"word"] = ([t isKindOfClass:[NSString class]] ? t : @"");
            ACSaveScript();
            [ss readSyncCard:card];
            [ss readStatusReset:card];
            [ss refreshList];
        }];
    } else if (k == 1) {
        NSInteger m = step[@"mode"] ? [step[@"mode"] integerValue] : 1;

        m = (m >= 3) ? 1 : (m + 1);
        step[@"mode"] = @(m);
        ACSaveScript();
        [self readSyncCard:card];
        [self readStatusReset:card];
        [self refreshList];
    } else {
        NSInteger pick = step[@"pick"] ? [step[@"pick"] integerValue] : 1;

        step[@"pick"] = @((pick == 0) ? 1 : 0);
        ACSaveScript();
        [self readSyncCard:card];
        [self refreshList];
    }
}

- (void)onReadClickToggle:(UIButton *)b
{
    NSMutableDictionary *step = _readStep;
    BOOL cur;

    if (!step) return;
    cur = (step[@"click"] ? [step[@"click"] boolValue] : YES);
    step[@"click"] = @(!cur);
    ACSaveScript();
    [self readSyncCard:[self readCardHost:b]];
    [self refreshList];
}

- (void)onReadRetrySec:(id)sender
{
    NSMutableDictionary *step = _readStep;

    if (!step) return;

    [self askNumber:@"未匹配间隔"
               hint:@"没找到文字时等几秒再找，0 ~ 60 秒，0 = 不找"
              value:[NSString stringWithFormat:@"%.0f",
                     (step[@"retry"] ? [step[@"retry"] doubleValue] : 0.0)]
            decimal:NO minValue:0 maxValue:60
              apply:^(double v) {
        step[@"retry"] = @(v);
        ACSaveScript();
        [self buildReadCard:step];
        [self refreshList];
    }];
}

- (void)onReadRetryCnt:(id)sender
{
    NSMutableDictionary *step = _readStep;

    if (!step) return;

    [self askNumber:@"最多重试几次"
               hint:@"没找到后最多再试几次，0 ~ 99，0 = 不重复"
              value:[NSString stringWithFormat:@"%ld",
                     (long)(step[@"retryCnt"] ? [step[@"retryCnt"] integerValue] : 0)]
            decimal:NO minValue:0 maxValue:99
              apply:^(double v) {
        step[@"retryCnt"] = @((NSInteger)v);
        ACSaveScript();
        [self buildReadCard:step];
        [self refreshList];
    }];
}

/* 点左边那颗状态胶囊：截一张、就地识别一次，把结果写回胶囊 */
- (void)onReadTest:(id)sender
{
    NSMutableDictionary *step = _readStep;
    NSString *word;
    NSInteger mode;
    double th;
    __weak typeof(self) ws = self;

    if (!step) return;
    word = step[@"word"];
    if (![word isKindOfClass:[NSString class]] || word.length == 0) {
        [self setHUD:@"先点「文字」填要认的字"];
        return;
    }

    mode = (step[@"mode"] ? [step[@"mode"] integerValue] : 1);
    th = (step[@"thresh"] ? [step[@"thresh"] doubleValue] : 0.85);

    {
        UILabel *lb = (UILabel *)[[self readCardHost:(UIView *)sender] viewWithTag:9221];

        if ([lb isKindOfClass:[UILabel class]]) {
            lb.text = @"正在测试…";
            lb.textColor = [UIColor colorWithWhite:1.0 alpha:0.55];
        }
    }

    gOverlayMuted = YES;
    self.window.alpha = 0.0;

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __strong typeof(ws) ss = ws;
        UIImage *shot = nil;
        NSArray *hits = nil;
        BOOL hasRegion = NO;
        CGRect reg;
        CGPoint off = CGPointZero;
        UILabel *lb;
        double best = 0.0;

        if (!ss) return;

        ss.window.alpha = 1.0;
        gOverlayMuted = NO;

        reg = ACStepRegion(step, &hasRegion);
        if (hasRegion) {
            shot = ACSnapshotRegionSync(reg);
            off = CGPointMake(floor(reg.origin.x), floor(reg.origin.y));
        } else {
            shot = ACSnapshotSync();
        }
        hits = ACReadFindInImage(shot, off, word, mode, th);

        for (NSDictionary *h in hits) best = MAX(best, [h[@"s"] doubleValue]);

        lb = (UILabel *)[[ss readCardHost:ss.window.rootViewController.view] viewWithTag:9221];
        if (![lb isKindOfClass:[UILabel class]])
            lb = (UILabel *)[ss.window.rootViewController.view viewWithTag:9221];
        if (![lb isKindOfClass:[UILabel class]]) return;

        {
            UIView *rc = [ss readCardHost:ss.window.rootViewController.view];

            if ([rc isKindOfClass:[UIView class]]) [ss readPaintHits:hits off:off shot:shot card:rc];
        }

        if (hits.count > 0) {
            lb.text = [NSString stringWithFormat:@"匹配 %lu 处 · %.0f%%",
                       (unsigned long)hits.count, best * 100.0];
            lb.textColor = [UIColor colorWithRed:0.30 green:0.85 blue:0.52 alpha:1.0];
        } else {
            lb.text = @"没找到";
            lb.textColor = [UIColor colorWithRed:1.00 green:0.42 blue:0.45 alpha:1.0];
        }
    });
}

- (void)onReadThresh:(UISlider *)sl
{
    NSMutableDictionary *step = _readStep;
    UIView *card;

    if (!step) return;
    card = [self readCardHost:sl];
    step[@"thresh"] = @(round(sl.value * 100.0) / 100.0);
    if (card) [self readSyncCard:card];
}

- (void)onReadThreshCommit:(UISlider *)sl
{
    UIView *card = [self readCardHost:sl];

    ACSaveScript();
    [self readPreview:card];
    [self refreshList];
}

- (void)onReadPreviewTap:(UITapGestureRecognizer *)g
{
    UIView *card = [self readCardHost:g.view];
    UIImageView *iv;
    UIImage *im;

    if (!card) return;

    iv = (UIImageView *)[card viewWithTag:9211];
    if (![iv isKindOfClass:[UIImageView class]]) return;

    im = iv.image;
    if (!im) {
        /* 还没有图就现场认一次，把图填上 */
        [self readPreview:card];
        return;
    }

    [self showShotPreview:im marks:(gReadMarks.count > 0 ? gReadMarks : nil)];
}

- (void)onReadReframe:(UIButton *)b
{
    NSMutableDictionary *step = _readStep;
    __weak typeof(self) ws = self;

    if (!step) return;
    if (_pickCard || _pickingRect || _pickOpening) {
        [self setHUD:@"先确认或取消当前框选"];
        return;
    }

    _pickRegionOnly = YES;
    _regionOnlyPick = YES;
    gPickHasLimit = NO;
    gPickHasInit = (([step[@"rw"] doubleValue] >= 3.0) && ([step[@"rh"] doubleValue] >= 3.0));
    gPickInitRect = gPickHasInit
        ? CGRectMake([step[@"rx"] doubleValue], [step[@"ry"] doubleValue],
                     [step[@"rw"] doubleValue], [step[@"rh"] doubleValue])
        : CGRectZero;

    [self pickRectThen:^(CGRect rect) {
        __strong typeof(ws) ss = ws;

        if (!ss || !step) return;
        [ss restoreOverlayAfterPick];

        if (rect.size.width < 3.0 || rect.size.height < 3.0) {
            [ss setHUD:@"框选太小，已取消"];
            [ss buildReadCard:step];
            return;
        }
        step[@"regional"] = @YES;
        step[@"rx"] = @(rect.origin.x);
        step[@"ry"] = @(rect.origin.y);
        step[@"rw"] = @(rect.size.width);
        step[@"rh"] = @(rect.size.height);
        ACSaveScript();
        [ss buildReadCard:step];
        [ss refreshList];
    }];
}

- (void)onReadCancel:(UIButton *)b
{
    [self closeSheets];
    [self refreshList];
}

- (void)onReadDone:(UIButton *)b
{
    NSMutableDictionary *step = _readStep;
    NSString *w;

    if (!step) {
        [self closeSheets];
        return;
    }
    w = step[@"word"];
    if (![w isKindOfClass:[NSString class]] || w.length == 0) {
        [self setHUD:@"先点「文字」填要认的字"];
        return;
    }
    ACSaveScript();
    [self closeSheets];
    [self refreshList];
    [self setHUD:@"识字已保存"];
}

- (void)editFind:(NSMutableDictionary *)step
{
    CGRect reg;
    CGRect tb;
    BOOL hasReg;
    BOOL hasTpl;
    NSString *img;

    if (!step) return;

    _editingStep = step;
    _pickRegionOnly = NO;
    _regionOnlyPick = NO;

    reg = CGRectMake([step[@"rx"] doubleValue], [step[@"ry"] doubleValue],
                     [step[@"rw"] doubleValue], [step[@"rh"] doubleValue]);
    tb = CGRectMake([step[@"tx"] doubleValue], [step[@"ty"] doubleValue],
                    [step[@"tw"] doubleValue], [step[@"th"] doubleValue]);
    img = step[@"image"];
    hasReg = ([step[@"regional"] boolValue] &&
              reg.size.width >= 3.0 && reg.size.height >= 3.0);
    hasTpl = ([img isKindOfClass:[NSString class]] && img.length > 0 &&
              tb.size.width >= 3.0 && tb.size.height >= 3.0);

    /* 已经框过范围、或者已经取过目标图：直接弹识图卡，不再重取一次点。
       全局动作只要取过图也走这条，点开就是卡 */
    if (hasReg || hasTpl) {
        gPickHasLimit = hasReg;
        gPickLimitRect = reg;
        gPickInitRect = reg;
        gPickHasInit = hasReg;
        [self rebuildFindCard:step];
        return;
    }

    /* 什么都没有（新建的全局动作）：先进取点卡，确认后自己就落到识图卡 */
    gPickHasLimit = NO;
    gPickInitRect = CGRectZero;
    gPickHasInit = NO;
    [self openPickCard:step];
}

- (void)onFindCardDrag:(UILongPressGestureRecognizer *)g
{
    UIView *card = g.view;
    UIView *root;
    CGRect sb = ACScreenBounds();
    CGPoint p;
    CGSize sz;
    CGPoint c;

    if (!card) return;

    root = self.window.rootViewController.view;
    p = [g locationInView:root];
    sz = card.frame.size;

    if (g.state == UIGestureRecognizerStateBegan) {
        UIView *v = [card hitTest:[g locationInView:card] withEvent:nil];
        BOOL onControl = NO;

        while (v && v != card) {
            if ([v isKindOfClass:[UISlider class]] || [v isKindOfClass:[UISwitch class]]) {
                onControl = YES;
                break;
            }
            v = v.superview;
        }

        _findDragOn = !onControl;
        if (!_findDragOn) return;

        _findDragHome = card.center;
        _findDragPt = p;
        card.alpha = 0.94;
        return;
    }

    if (g.state == UIGestureRecognizerStateChanged) {
        if (!_findDragOn) return;

        c = CGPointMake(_findDragHome.x + (p.x - _findDragPt.x),
                        _findDragHome.y + (p.y - _findDragPt.y));
        c.x = MAX(sz.width / 2.0 + 6.0, MIN(sb.size.width - sz.width / 2.0 - 6.0, c.x));
        c.y = MAX(sz.height / 2.0 + 26.0, MIN(sb.size.height - sz.height / 2.0 - 10.0, c.y));
        card.center = c;
        return;
    }

    if (g.state == UIGestureRecognizerStateEnded ||
        g.state == UIGestureRecognizerStateCancelled ||
        g.state == UIGestureRecognizerStateFailed) {
        if (!_findDragOn) return;
        _findDragOn = NO;
        card.alpha = 1.0;

        gFindCardOff = CGPointMake(card.center.x - gFindCardBase.x,
                                   card.center.y - gFindCardBase.y);
        gFindCardMoved = (fabs(gFindCardOff.x) > 2.0 || fabs(gFindCardOff.y) > 2.0);

        [[NSUserDefaults standardUserDefaults] setObject:
            @{@"x": @(gFindCardOff.x), @"y": @(gFindCardOff.y)}
                                                  forKey:@"acFindCardOff"];
    }
}

- (void)rebuildFindCard:(NSMutableDictionary *)step
{
    if (!step) return;
    _editingStep = step;
    [self closeEditors];
    [self buildFindCard:step];
}

- (void)buildFindCard:(NSMutableDictionary *)step
{
    UIView *root = self.window.rootViewController.view;
    CGRect sb = ACScreenBounds();
    UIView *dim, *card, *pv, *dot;
    UIButton *pill;
    UILabel *l, *lv;
    UIButton *b;
    UISlider *sl;
    UISwitch *sw;
    UIColor *blue;
    CGFloat w, h, x1, cw, x2, y;
    NSString *img;
    BOOL has, regional;
    double thresh;
    UIImage *timg;

    if (!step) return;

    img = step[@"image"];
    has = ([img isKindOfClass:[NSString class]] && img.length > 0);
    regional = [step[@"regional"] boolValue];
    thresh = step[@"thresh"] ? [step[@"thresh"] doubleValue] : kDefaultThreshold;
    timg = has ? [UIImage imageWithContentsOfFile:
                  [ACDir() stringByAppendingPathComponent:img]] : nil;

    _editingStep = step;

    blue = [UIColor colorWithRed:0.32 green:0.64 blue:1.00 alpha:1.0];

    [self closeEditors];

    dim = [[UIView alloc] initWithFrame:sb];
    dim.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.52];
    dim.tag = 7777;
    [root addSubview:dim];

    w = MIN(sb.size.width - 24.0, 320.0);
    h = 260.0;

    if (!gFindCardLoaded) {
        NSDictionary *d = nil;

        gFindCardLoaded = YES;
        d = [[NSUserDefaults standardUserDefaults] objectForKey:@"acFindCardOff"];
        if ([d isKindOfClass:[NSDictionary class]]) {
            gFindCardOff = CGPointMake([d[@"x"] doubleValue], [d[@"y"] doubleValue]);
            gFindCardMoved = YES;
        }
    }

    card = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, h)];
    card.center = [self sheetCenterForSize:card.frame.size];
    gFindCardBase = card.center;

    /* 上次拖到哪就落回哪，重复打开都停在同一处 */
    if (gFindCardMoved) {
        CGPoint c = CGPointMake(gFindCardBase.x + gFindCardOff.x,
                                gFindCardBase.y + gFindCardOff.y);

        c.x = MAX(w / 2.0 + 6.0, MIN(sb.size.width - w / 2.0 - 6.0, c.x));
        c.y = MAX(h / 2.0 + 26.0, MIN(sb.size.height - h / 2.0 - 10.0, c.y));
        card.center = c;
    }
    card.backgroundColor = [UIColor clearColor];
    card.layer.cornerRadius = 22.0;
    card.layer.borderWidth = 1.2;
    card.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.55].CGColor;
    card.layer.shadowColor = [UIColor colorWithWhite:0.0 alpha:1.0].CGColor;
    card.layer.shadowOpacity = 0.40;
    card.layer.shadowRadius = 26.0;
    card.layer.shadowOffset = CGSizeMake(0, 14);
    card.tag = 8888;
    [root addSubview:card];
    [self shadeLowerWindows];

    /* 上次调过的大小，重建后照样生效 */
    if (!gFindCardScaleLoaded) {
        NSNumber *sv = [[NSUserDefaults standardUserDefaults] objectForKey:@"acFindCardScale"];

        gFindCardScaleLoaded = YES;
        if ([sv isKindOfClass:[NSNumber class]])
            gFindCardScale = MAX(0.55, MIN(1.60, [sv doubleValue]));
    }
    if (fabs(gFindCardScale - 1.0) > 0.01) {
        card.transform = CGAffineTransformMakeScale(gFindCardScale, gFindCardScale);
        objc_setAssociatedObject(card, "fscale", @(gFindCardScale),
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    ACGlassify(card, 22.0);

    {
        UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc]
            initWithTarget:self action:@selector(onFindCardDrag:)];

        lp.minimumPressDuration = 0.26;
        lp.allowableMovement = 2000.0;
        lp.cancelsTouchesInView = NO;
        [card addGestureRecognizer:lp];
    }

    cw = (w - 28.0 - 10.0) / 2.0;
    x1 = 14.0;
    x2 = x1 + cw + 10.0;

    /* ---------- 顶栏 ---------- */
    {
        NSString *tt = step[@"note"];
        UIButton *tb;

        if (![tt isKindOfClass:[NSString class]] || tt.length == 0) tt = @"识图框选";

        l = [self label:tt size:15.5 color:[UIColor whiteColor] bold:YES];
        l.frame = CGRectMake(14, 5, w - 28.0, 22);
        ((UILabel *)l).textAlignment = NSTextAlignmentCenter;
        ((UILabel *)l).adjustsFontSizeToFitWidth = YES;
        ((UILabel *)l).minimumScaleFactor = 0.62;
        ((UILabel *)l).lineBreakMode = NSLineBreakByTruncatingTail;
        [card addSubview:l];

    /* 标题不挂铅笔图标了（点标题照样能改名），头部保持干净 */
    (void)tt;

        tb = [UIButton buttonWithType:UIButtonTypeCustom];
        tb.frame = CGRectMake(14, 5, w - 28.0, 22);
        tb.backgroundColor = [UIColor clearColor];
        tb.tag = 1210;
        [tb addTarget:self action:@selector(onFindTitleEdit:)
     forControlEvents:UIControlEventTouchUpInside];
        [card addSubview:tb];
    }

    {
        CGFloat sw2 = 62.0;
        CGFloat segx = 14.0;

        for (NSInteger i = 0; i < 2; i++) {
            BOOL on = (i == 1) ? regional : !regional;
            UIButton *sb2 = [UIButton buttonWithType:UIButtonTypeCustom];

            sb2.frame = CGRectMake(segx + i * (sw2 + 6.0), 32.0, sw2, 20.0);
            sb2.tag = i;
            sb2.titleLabel.font = [UIFont systemFontOfSize:9.5 weight:UIFontWeightSemibold];
            sb2.titleLabel.adjustsFontSizeToFitWidth = YES;
            sb2.titleLabel.minimumScaleFactor = 0.80;
            [sb2 setTitle:(i == 0 ? @"全屏模式" : @"区域模式") forState:UIControlStateNormal];
            sb2.layer.cornerRadius = 10.0;
            sb2.layer.borderWidth = 1.0;
            if (on) {
                sb2.backgroundColor = [blue colorWithAlphaComponent:0.92];
                sb2.layer.borderColor = [blue colorWithAlphaComponent:0.95].CGColor;
                [sb2 setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
            } else {
                sb2.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.05];
                sb2.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.10].CGColor;
                [sb2 setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.55] forState:UIControlStateNormal];
            }
            [sb2 addTarget:self action:@selector(onFindMode:)
          forControlEvents:UIControlEventTouchUpInside];
            [card addSubview:sb2];
        }
    }

    if (regional) {
    b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.frame = CGRectMake(x2, 60.0, 65.0, 22.0);
    b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.07];
    b.layer.cornerRadius = 11.0;
    b.layer.borderWidth = 1.0;
    b.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.12].CGColor;
    b.titleLabel.font = [UIFont systemFontOfSize:10 weight:UIFontWeightSemibold];
    [b setTitle:@"识图区域" forState:UIControlStateNormal];
    [b setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.90] forState:UIControlStateNormal];
    b.tag = 1208;
    [b addTarget:self action:@selector(onFindSetRegion:)
 forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:b];

    b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.frame = CGRectMake(x2 + 75.0, 60.0, 66.0, 22.0);
    b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.07];
    b.layer.cornerRadius = 11.0;
    b.layer.borderWidth = 1.0;
    b.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.12].CGColor;
    b.titleLabel.font = [UIFont systemFontOfSize:10 weight:UIFontWeightSemibold];
    [b setTitle:@"识图目标" forState:UIControlStateNormal];
    [b setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.90] forState:UIControlStateNormal];
    b.tag = 1209;
    [b addTarget:self action:@selector(onFindRepick:)
 forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:b];

    }

    /* ---------- 左栏：实时预览 ---------- */
    pv = [[UIView alloc] initWithFrame:CGRectMake(x1, 54.0, cw, 90.0)];
    pv.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.045];
    pv.layer.cornerRadius = 12.0;
    pv.layer.borderWidth = 1.0;
    pv.layer.borderColor = [blue colorWithAlphaComponent:0.16].CGColor;
    pv.layer.masksToBounds = YES;
    [card addSubview:pv];

    if (timg) {
        UIImageView *iv = [[UIImageView alloc] initWithFrame:CGRectMake(4, 4, cw - 8, 82)];
        iv.image = timg;
        iv.contentMode = UIViewContentModeScaleAspectFit;
        iv.userInteractionEnabled = NO;
        [pv addSubview:iv];
    } else {
        UILabel *ph = [self label:@"点这里选择截图" size:9.5
                            color:[UIColor colorWithWhite:1.0 alpha:0.32] bold:NO];
        ph.textAlignment = NSTextAlignmentCenter;
        ph.frame = CGRectMake(0, 38, cw, 14);
        ph.tag = 1215;
        [pv addSubview:ph];
    }

    b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.frame = CGRectMake(x1, 54.0, cw, 90.0);
    b.backgroundColor = [UIColor clearColor];
    [b addTarget:self action:@selector(onFindPick:) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:b];

    /* 匹配状态胶囊：纯显示，不接点击 */
    pill = [UIButton buttonWithType:UIButtonTypeCustom];
    pill.frame = CGRectMake(x1, 148.0, cw, 26.0);
    pill.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.05];
    pill.layer.cornerRadius = 13.0;
    pill.layer.borderWidth = 1.0;
    pill.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.10].CGColor;
    pill.userInteractionEnabled = NO;
    [card addSubview:pill];

    /* 不再画圆点，整条胶囊只放一行字，水平垂直都居中 */
    dot = [[UIView alloc] initWithFrame:CGRectZero];
    dot.hidden = YES;
    dot.userInteractionEnabled = NO;
    [pill addSubview:dot];

    l = [self label:@"" size:12 color:[UIColor whiteColor] bold:YES];
    l.frame = CGRectMake(0.0, 0.0, cw, 26.0);
    l.textAlignment = NSTextAlignmentCenter;
    l.tag = 1202;
    [pill addSubview:l];

    lv = [self label:@"" size:10 color:[UIColor clearColor] bold:NO];
    lv.frame = CGRectZero;
    lv.hidden = YES;
    [pill addSubview:lv];

    if (gFindTestMsg.length > 0) {
        l.textColor = (gFindTestOK ? [UIColor colorWithRed:0.30 green:0.85 blue:0.52 alpha:1.0]
                                   : [UIColor colorWithRed:1.00 green:0.34 blue:0.38 alpha:1.0]);
        l.text = (gFindTestOK ? @"匹配成功" : @"匹配失败");
    } else {
        l.textColor = [UIColor colorWithWhite:1.0 alpha:0.55];
        /* 还没测过：只留一句等待 */
        l.text = @"等待测试匹配";
    }

    b = [self mini:@"重新框选" action:@selector(onFindReframe:)];
    b.frame = CGRectMake(w - 14.0 - 66.0 - 6.0 - 66.0, 32.0, 66.0, 20.0);
    b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.05];
    b.layer.cornerRadius = 10.0;
    b.layer.borderWidth = 1.0;
    b.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.11].CGColor;
    b.titleLabel.font = [UIFont systemFontOfSize:9.5 weight:UIFontWeightRegular];
    [b setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.66] forState:UIControlStateNormal];
    [card addSubview:b];

    /* 重新截一张当前画面，直接顶掉旧模板 */
    b = [self mini:@"重新加载" action:@selector(onFindReload:)];
    b.frame = CGRectMake(w - 14.0 - 66.0, 32.0, 66.0, 20.0);
    b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.05];
    b.layer.cornerRadius = 10.0;
    b.layer.borderWidth = 1.0;
    b.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.11].CGColor;
    b.titleLabel.font = [UIFont systemFontOfSize:9.5 weight:UIFontWeightRegular];
    [b setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.66] forState:UIControlStateNormal];
    [card addSubview:b];

    /* ---------- 右栏：参数 ---------- */
    y = 185.0;

    l = [self label:@"匹配阈值" size:11 color:[UIColor colorWithWhite:1.0 alpha:0.95] bold:NO];
    l.frame = CGRectMake(x1, y, 56.0, 14.0);
    l.tag = 1204;
    [card addSubview:l];

    b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.frame = CGRectMake(w - 14.0 - 52.0, y - 8.0, 52.0, 22.0);
    b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.07];
    b.layer.cornerRadius = 11.0;
    b.layer.borderWidth = 1.0;
    b.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.12].CGColor;
    b.titleLabel.font = [UIFont systemFontOfSize:10 weight:UIFontWeightSemibold];
    [b setTitle:[NSString stringWithFormat:@"%.0f%%", thresh * 100.0]
       forState:UIControlStateNormal];
    [b setTitleColor:blue forState:UIControlStateNormal];
    b.tag = 1201;
    [b addTarget:self action:@selector(onFindThreshCustom:)
 forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:b];

    b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.frame = CGRectMake(w - 142.0, y - 8.0, 68.0, 22.0);
    b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.07];
    b.layer.cornerRadius = 11.0;
    b.layer.borderWidth = 1.0;
    b.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.12].CGColor;
    b.titleLabel.font = [UIFont systemFontOfSize:9.5 weight:UIFontWeightSemibold];
    b.titleLabel.adjustsFontSizeToFitWidth = YES;
    b.titleLabel.minimumScaleFactor = 0.80;
    [b setTitle:@"测试是否匹配" forState:UIControlStateNormal];
    [b setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.90] forState:UIControlStateNormal];
    b.tag = 1207;
    [b addTarget:self action:@selector(onFindTest:)
 forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:b];

    sl = [[UISlider alloc] initWithFrame:CGRectMake(x1, y + 16.0, w - 28.0, 16.0)];
    sl.minimumValue = 0.20f;
    sl.maximumValue = 1.00f;
    sl.value = (float)thresh;
    sl.minimumTrackTintColor = blue;
    sl.maximumTrackTintColor = [UIColor colorWithWhite:1.0 alpha:0.12];
    sl.thumbTintColor = [UIColor whiteColor];
    [sl addTarget:self action:@selector(onFindThreshSlide:)
        forControlEvents:UIControlEventValueChanged];
    [sl addTarget:self action:@selector(onFindThreshCommit:)
        forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside];
    [card addSubview:sl];

    y = 92.0;

    l = [self label:@"匹配成功后点击" size:11 color:[UIColor colorWithWhite:1.0 alpha:0.75] bold:NO];
    l.frame = CGRectMake(x2, y, cw - 46.0, 24.0);
    [card addSubview:l];

    {
        BOOL on = [step[@"click"] boolValue];
        UIView *kn;

        b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.frame = CGRectMake(x2 + cw - 52.0, y + 1.0, 52.0, 22.0);
        b.backgroundColor = (on ? blue : [UIColor colorWithWhite:1.0 alpha:0.10]);
        b.layer.cornerRadius = 11.0;
        b.layer.borderWidth = 1.0;
        b.layer.borderColor = (on ? [UIColor clearColor]
                                  : [UIColor colorWithWhite:1.0 alpha:0.12]).CGColor;
        b.tag = 1206;
        [b addTarget:self action:@selector(onFindClickToggle:)
     forControlEvents:UIControlEventTouchUpInside];

        kn = [[UIView alloc] initWithFrame:CGRectMake(on ? 32.0 : 4.0, 3.0, 16.0, 16.0)];
        kn.backgroundColor = (on ? [UIColor whiteColor] : [UIColor colorWithWhite:1.0 alpha:0.55]);
        kn.layer.cornerRadius = 8.0;
        kn.userInteractionEnabled = NO;
        kn.tag = 1205;
        [b addSubview:kn];

        [card addSubview:b];
    }

    y = 118.0;

    l = [self label:@"未匹配时 隔几秒再找" size:9 color:[UIColor colorWithWhite:1.0 alpha:0.75] bold:NO];
    l.frame = CGRectMake(x2, y, cw - 56.0, 24.0);
    [card addSubview:l];

    b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.frame = CGRectMake(x2 + cw - 52.0, y + 1.0, 52.0, 22.0);
    b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.07];
    b.layer.cornerRadius = 11.0;
    b.layer.borderWidth = 1.0;
    b.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.12].CGColor;
    b.titleLabel.font = [UIFont systemFontOfSize:10 weight:UIFontWeightSemibold];
    {
        double rs = (step[@"retry"] ? [step[@"retry"] doubleValue] : 0.0);
        [b setTitle:(rs <= 0.0 ? @"不再找" : ACDurText(rs))
           forState:UIControlStateNormal];
    }
    [b setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.9] forState:UIControlStateNormal];
    [b addTarget:self action:@selector(onFindRetrySec:)
 forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:b];

    y = 144.0;

    l = [self label:@"最多重试几次" size:11 color:[UIColor colorWithWhite:1.0 alpha:0.75] bold:NO];
    l.frame = CGRectMake(x2, y, cw - 56.0, 24.0);
    [card addSubview:l];

    {
        NSInteger rc = step[@"retryCnt"] ? [step[@"retryCnt"] integerValue] : 0;

        b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.frame = CGRectMake(x2 + cw - 52.0, y + 1.0, 52.0, 22.0);
        b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.07];
        b.layer.cornerRadius = 11.0;
        b.layer.borderWidth = 1.0;
        b.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.12].CGColor;
        b.titleLabel.font = [UIFont systemFontOfSize:10 weight:UIFontWeightSemibold];
        [b setTitle:(rc <= 0 ? @"不重复" : [NSString stringWithFormat:@"%ld 次", (long)rc])
           forState:UIControlStateNormal];
        [b setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.9] forState:UIControlStateNormal];
        [b addTarget:self action:@selector(onFindRetryCnt:)
     forControlEvents:UIControlEventTouchUpInside];
        [card addSubview:b];
    }

    l = [self label:@"------" size:11.0
             color:[UIColor colorWithWhite:1.0 alpha:0.34] bold:YES];
    l.frame = CGRectMake(x1 + 60.0, 185.0, w - 142.0 - x1 - 64.0, 13.0);
    ((UILabel *)l).textAlignment = NSTextAlignmentLeft;
    l.tag = 1203;
    [card addSubview:l];

    if (gFindTestMsg.length > 0) {
        UIColor *mc = (gFindTestOK ? [UIColor colorWithRed:0.30 green:0.85 blue:0.52 alpha:1.0]
                                   : [UIColor colorWithRed:1.00 green:0.34 blue:0.38 alpha:1.0]);

        /* 阈值标题留着，结果跟在它右边：「成功 相似度最高0.96」 */
        l.frame = CGRectMake(x1 + 60.0, 185.0, w - 142.0 - x1 - 64.0, 13.0);
        ((UILabel *)l).font = [UIFont systemFontOfSize:10.5 weight:UIFontWeightSemibold];
        ((UILabel *)l).adjustsFontSizeToFitWidth = YES;
        ((UILabel *)l).minimumScaleFactor = 0.70;
        l.text = gFindTestMsg;
        l.textColor = mc;
    }

    if (!has) {
        l = [self label:@"先选一张要识别的图"
                    size:9 color:[UIColor colorWithWhite:1.0 alpha:0.34] bold:NO];
        l.frame = CGRectMake(x2, 185.0, cw, 12.0);
        [card addSubview:l];
    }

    /* ---------- 底部 ---------- */
    b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.frame = CGRectMake(14.0, 228.0, 141.0, 26.0);
    b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12];
    b.layer.cornerRadius = 13.0;
    b.layer.borderWidth = 1.0;
    b.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.12].CGColor;
    b.titleLabel.font = [UIFont systemFontOfSize:11 weight:UIFontWeightSemibold];
    [b setTitle:@"取消" forState:UIControlStateNormal];
    [b setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.85] forState:UIControlStateNormal];
    [b addTarget:self action:@selector(onCloseSheetBtn:)
 forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:b];

    b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.frame = CGRectMake(165.0, 228.0, 141.0, 26.0);
    b.backgroundColor = blue;
    b.layer.cornerRadius = 13.0;
    b.titleLabel.font = [UIFont systemFontOfSize:11 weight:UIFontWeightBold];
    [b setTitle:@"完成" forState:UIControlStateNormal];
    [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [b addTarget:self action:@selector(onDone:)
 forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:b];

    [self enableDragResize:card stripHeight:26.0];
}

- (void)onFindMode:(UIButton *)sender
{
    NSMutableDictionary *step = _editingStep;

    if (!step) return;
    step[@"regional"] = @(sender.tag == 1);
    ACSaveScript();
    [self rebuildFindCard:step];
}

- (void)onFindClickToggle:(UIButton *)sender
{
    NSMutableDictionary *step = _editingStep;
    BOOL on;
    UIColor *bl = [UIColor colorWithRed:0.32 green:0.64 blue:1.00 alpha:1.0];
    UIView *kn = [sender viewWithTag:1205];

    if (!step) return;

    on = ![step[@"click"] boolValue];
    step[@"click"] = @(on);
    ACSaveScript();

    sender.backgroundColor = (on ? bl : [UIColor colorWithWhite:1.0 alpha:0.10]);
    sender.layer.borderColor = (on ? [UIColor clearColor]
                                   : [UIColor colorWithWhite:1.0 alpha:0.12]).CGColor;
    kn.backgroundColor = (on ? [UIColor whiteColor] : [UIColor colorWithWhite:1.0 alpha:0.55]);

    [UIView animateWithDuration:0.16
                          delay:0.0
                        options:UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        kn.frame = CGRectMake(on ? 32.0 : 4.0, 3.0, 16.0, 16.0);
    } completion:nil];

    [self setHUD:(on ? @"匹配后点击：开" : @"匹配后点击：关")];
}

- (void)onFindSwitchClick:(UISwitch *)sw
{
    NSMutableDictionary *step = _editingStep;

    if (!step) return;
    step[@"click"] = @(sw.isOn);
    ACSaveScript();
    [self setHUD:(sw.isOn ? @"匹配后点击：开" : @"匹配后点击：关")];
}

- (void)onFindThreshSlide:(UISlider *)sl
{
    UIView *card = sl.superview;
    UIButton *pb = (UIButton *)[card viewWithTag:1201];

    if ([pb isKindOfClass:[UIButton class]]) {
        [pb setTitle:[NSString stringWithFormat:@"%.0f%%", sl.value * 100.0]
            forState:UIControlStateNormal];
    }
}

- (void)onFindThreshCommit:(UISlider *)sl
{
    NSMutableDictionary *step = _editingStep;
    double v;

    if (!step) return;

    v = round(sl.value * 100.0) / 100.0;
    step[@"thresh"] = @(v);
    ACSaveScript();
    [self setHUD:[NSString stringWithFormat:@"匹配阈值 %@", ACThreshText(v)]];
}

- (void)onFindSetRegion:(UIButton *)sender
{
    NSMutableDictionary *step = _editingStep;

    if (!step) return;

    if (_pickCard || _pickingRect || _pickOpening) {
        [self setHUD:@"先确认或取消当前框选"];
        return;
    }

    /* 点识图区域也先进全屏框选，旧范围预置成初始框；
       框完只更新搜索范围，模板图和阈值都不动 */
    _pickRegionOnly = YES;
    _regionOnlyPick = YES;
    gPickHasLimit = NO;
    [self beginRegionPick:step];
}

- (void)onFindRegionLong:(UILongPressGestureRecognizer *)g
{
    if (g.state != UIGestureRecognizerStateBegan) return;
    if (!_editingStep) return;

    _regionOnlyPick = YES;
    [self beginRegionPick:_editingStep];
}

- (void)beginRegionPick:(NSMutableDictionary *)step
{
    if (!step) return;

    if (_pickCard || _pickingRect || _pickOpening) {
        [self setHUD:@"先确认或取消当前框选"];
        return;
    }

    [self closeEditors];
    _pickRegionOnly = _regionOnlyPick;

    {
        CGRect old = CGRectMake([step[@"rx"] doubleValue], [step[@"ry"] doubleValue],
                                [step[@"rw"] doubleValue], [step[@"rh"] doubleValue]);

        gPickHasInit = (old.size.width >= 3 && old.size.height >= 3);
        gPickInitRect = gPickHasInit ? old : CGRectZero;
        gPickHasLimit = NO;
    }

    [self pickRectThen:^(CGRect rect) {
        if (!step) return;

        [self restoreOverlayAfterPick];

        if (rect.size.width < 3 || rect.size.height < 3) {
            [self setHUD:@"框选太小，已取消"];
            [self rebuildFindCard:step];
            return;
        }

        step[@"regional"] = @YES;
        step[@"rx"] = @(rect.origin.x);
        step[@"ry"] = @(rect.origin.y);
        step[@"rw"] = @(rect.size.width);
        step[@"rh"] = @(rect.size.height);
        ACSaveScript();

        {
            CGRect tb = CGRectMake([step[@"tx"] doubleValue], [step[@"ty"] doubleValue],
                                   [step[@"tw"] doubleValue], [step[@"th"] doubleValue]);

            if ((tb.size.width >= 3 || tb.size.height >= 3) &&
                !CGRectIntersectsRect(tb, rect)) {
                [self setHUD:@"范围已保存，原图不在范围内，重新选图"];
                [self rebuildFindCard:step];
                return;
            }
        }
        gPickHasLimit = YES;
        gPickLimitRect = rect;
        gPickInitRect = rect;
        gPickHasInit = YES;
        [self setHUD:@"范围已保存"];
        [self rebuildFindCard:step];
    }];
}

- (void)onFindRetrySec:(id)sender
{
    NSMutableDictionary *step = _editingStep;

    if (!step) return;

    [self askNumber:@"未匹配间隔"
               hint:@"未匹配时等几秒再找，0 ~ 60 秒，0 = 不找"
              value:[NSString stringWithFormat:@"%.0f",
                     (step[@"retry"] ? [step[@"retry"] doubleValue] : 0.0)]
            decimal:NO minValue:0 maxValue:60
              apply:^(double v) {
        step[@"retry"] = @(v);
        ACSaveScript();
        [self rebuildFindCard:step];
    }];
}

- (void)onFindRetryCnt:(id)sender
{
    NSMutableDictionary *step = _editingStep;

    if (!step) return;

    [self askNumber:@"最多重试几次"
               hint:@"未找到后最多再试几次，0 ~ 99，0 = 不重复"
              value:[NSString stringWithFormat:@"%ld",
                     (long)(step[@"retryCnt"] ? [step[@"retryCnt"] integerValue] : 0)]
            decimal:NO minValue:0 maxValue:99
              apply:^(double v) {
        step[@"retryCnt"] = @((NSInteger)v);
        ACSaveScript();
        [self rebuildFindCard:step];
    }];
}

- (void)onFindNote:(UIButton *)sender
{
    if (!_editingStep) return;
    [self askNote:_editingStep isFind:YES];
}

- (void)openPickCard:(NSMutableDictionary *)step
{
    if (!step) return;

    if (_pickCard || _pickingRect || _pickOpening) {
        [self setHUD:@"先确认或取消当前框选"];
        return;
    }

    _pickOpening = YES;
    _editingStep = step;

    [self pickStopTimer];
    [self closeEditors];
    [self hidePanelForPick];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.06 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        _pickOpening = NO;
        if (_editingStep != step) return;
        if (_pickCard || _pickingRect) return;
        _pickShot = ACSnapshot();
        [self buildPickCard:step];
    });
}

- (void)buildPickCard:(NSMutableDictionary *)step
{
    UIView *root = self.window.rootViewController.view;
    CGRect sb = ACScreenBounds();
    UIColor *blue;
    UIView *card, *loupe, *sel, *bar;
    UIImageView *iv;
    UILabel *l, *lv, *hint, *sz;
    UIButton *b;
    UIPanGestureRecognizer *pan;
    CGFloat w, h;
    CGRect r;
    NSInteger i;

    if (!step) return;

    [self pickStopTimer];
    [self closeEditors];

    blue = [UIColor colorWithRed:0.32 green:0.64 blue:1.00 alpha:1.0];

    w = 320.0;
    h = 240.0;
    if (w > sb.size.width - 20.0) w = sb.size.width - 20.0;

    /* 起始选区：改区域就落在原区域上，改模板就落在原模板上，都没有给居中默认框 */
    r = CGRectZero;
    {
        CGRect t = CGRectMake([step[@"tx"] doubleValue], [step[@"ty"] doubleValue],
                              [step[@"tw"] doubleValue], [step[@"th"] doubleValue]);
        CGRect g = CGRectMake([step[@"rx"] doubleValue], [step[@"ry"] doubleValue],
                              [step[@"rw"] doubleValue], [step[@"rh"] doubleValue]);
        BOOL hasT = (t.size.width >= 4.0 && t.size.height >= 4.0);
        BOOL hasG = (g.size.width >= 4.0 && g.size.height >= 4.0);

        if (_pickRegionOnly && hasG) {
            r = g;
        } else if (!_pickRegionOnly && hasT) {
            r = t;
        } else if (hasG) {
            r = g;
        } else if (hasT) {
            r = t;
        }
    }
    /* 既没有区域也没有已存的目标图（新建）：起始留空，画面干净，自己拖一个框 */
    if (r.size.width >= 4.0 && r.size.height >= 4.0) {
        _pickRect = [self pickClampRect:r];
    } else {
        _pickRect = CGRectZero;
    }

    /* ---------- 全屏遮罩 ---------- */
    [_mask removeFromSuperview];
    _mask = nil;
    _band = nil;

    _mask = [[UIView alloc] initWithFrame:sb];
    _mask.backgroundColor = [UIColor clearColor];
    _mask.userInteractionEnabled = YES;
    [root addSubview:_mask];

    _pickZoom = 1.0;
    _pickZoomOff = CGPointZero;

    /* 截图铺底 + 一个跟着一起缩放的画框层：双指捏合时画面放大，框始终贴着同一处内容 */
    {
        UIImageView *zv = [[UIImageView alloc] initWithFrame:sb];

        zv.tag = 9700;
        zv.image = _pickShot;
        zv.contentMode = UIViewContentModeScaleToFill;
        zv.userInteractionEnabled = NO;
        zv.hidden = YES;
        [_mask addSubview:zv];

        UIView *zw = [[UIView alloc] initWithFrame:sb];

        zw.tag = 9701;
        zw.backgroundColor = [UIColor clearColor];
        zw.userInteractionEnabled = YES;
        [_mask addSubview:zw];
    }

    sel = [[UIView alloc] initWithFrame:sb];
    sel.tag = 9600;
    sel.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.50];
    sel.userInteractionEnabled = NO;
    sel.hidden = YES;
    [_mask addSubview:sel];
    [_mask bringSubviewToFront:sel];

    for (i = 0; i < 4; i++) {
        UIView *v = [[UIView alloc] initWithFrame:CGRectZero];

        v.tag = 9601 + i;
        v.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.50];
        v.userInteractionEnabled = NO;
        [_mask addSubview:v];
    }

    /* 区域模式取目标：把区域边界画出来，框出不去也有个参照 */
    if (gPickHasLimit && !_pickRegionOnly) {
        UIView *lim = [[UIView alloc] initWithFrame:gPickLimitRect];
        CAShapeLayer *dash = [CAShapeLayer layer];

        lim.tag = 9710;
        lim.userInteractionEnabled = NO;
        lim.backgroundColor = [UIColor clearColor];
        [_mask addSubview:lim];
        [_mask bringSubviewToFront:lim];

        dash.frame = lim.bounds;
        dash.path = [UIBezierPath bezierPathWithRect:lim.bounds].CGPath;
        dash.fillColor = [UIColor clearColor].CGColor;
        dash.strokeColor = [UIColor colorWithRed:0.32 green:0.86 blue:1.00 alpha:0.70].CGColor;
        dash.lineWidth = 1.5;
        dash.lineDashPattern = @[@6, @4];
        [lim.layer addSublayer:dash];
    }

    bar = [[UIView alloc] initWithFrame:_pickRect];
    bar.tag = 9605;
    bar.backgroundColor = [UIColor clearColor];
    bar.layer.borderWidth = 1.5;
    bar.layer.borderColor = [UIColor colorWithRed:0.72 green:0.92 blue:1.00 alpha:1.00].CGColor;
    bar.userInteractionEnabled = YES;
    {
        /* 两层外扩光晕：近处浓、远处散，纯边框叠加，不走离屏阴影 */
        UIView *ga = [[UIView alloc] initWithFrame:CGRectInset(bar.bounds, -9.0, -9.0)];
        UIView *gb = [[UIView alloc] initWithFrame:CGRectInset(bar.bounds, -4.0, -4.0)];

        ga.tag = 9640;
        ga.backgroundColor = [UIColor clearColor];
        ga.userInteractionEnabled = NO;
        ga.layer.borderWidth = 9.0;
        ga.layer.borderColor = [UIColor colorWithRed:0.30 green:0.66 blue:1.00 alpha:0.14].CGColor;
        ga.layer.cornerRadius = 16.0;
        [bar addSubview:ga];

        gb.tag = 9641;
        gb.backgroundColor = [UIColor clearColor];
        gb.userInteractionEnabled = NO;
        gb.layer.borderWidth = 5.0;
        gb.layer.borderColor = [UIColor colorWithRed:0.40 green:0.76 blue:1.00 alpha:0.30].CGColor;
        gb.layer.cornerRadius = 11.0;
        [bar addSubview:gb];
    }
    {
        /* 内侧一道白细线，边框有厚度不发平 */
        UIView *inner = [[UIView alloc] initWithFrame:CGRectInset(bar.bounds, 1.4, 1.4)];

        inner.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        inner.backgroundColor = [UIColor clearColor];
        inner.layer.borderWidth = 1.0;
        inner.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.20].CGColor;
        inner.userInteractionEnabled = NO;
        [bar addSubview:inner];
    }
    [_mask addSubview:bar];
    _band = bar;

    pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onPickBandPan:)];
    pan.maximumNumberOfTouches = 1;
    [bar addGestureRecognizer:pan];

    {
        /* 长按选框：按在四个角就缩放，按在中间就整体平移 */
        UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc]
            initWithTarget:self action:@selector(onPickBandLong:)];

        lp.minimumPressDuration = 0.18;
        lp.allowableMovement = 2000.0;
        lp.cancelsTouchesInView = NO;
        lp.name = @"acBandLong";
        [bar addGestureRecognizer:lp];
    }

    {
        for (i = 0; i < 4; i++) {
            /* 四个角手柄一开始就按四角摆好，别全堆在左上角等触摸才散开 */
            CGFloat hx = (i % 2 == 0) ? -10.0 : (_pickRect.size.width - 10.0);
            CGFloat hy = (i < 2) ? -10.0 : (_pickRect.size.height - 10.0);
            UIView *hd = [[UIView alloc] initWithFrame:CGRectMake(hx, hy, 20.0, 20.0)];

            hd.tag = 9625 + i;
            hd.backgroundColor = [UIColor clearColor];
            hd.userInteractionEnabled = NO;
            [bar addSubview:hd];

            /* L 形角标：两条白色小臂，比圆点更像取景框 */
            {
                CGFloat arm = 14.0, thk = 2.6;
                CGRect bhf, bvf;
                UIView *bh, *bv;

                if (i == 0) {
                    bhf = CGRectMake(0.0, 0.0, arm, thk);
                    bvf = CGRectMake(0.0, 0.0, thk, arm);
                } else if (i == 1) {
                    bhf = CGRectMake(20.0 - arm, 0.0, arm, thk);
                    bvf = CGRectMake(20.0 - thk, 0.0, thk, arm);
                } else if (i == 2) {
                    bhf = CGRectMake(0.0, 20.0 - thk, arm, thk);
                    bvf = CGRectMake(0.0, 20.0 - arm, thk, arm);
                } else {
                    bhf = CGRectMake(20.0 - arm, 20.0 - thk, arm, thk);
                    bvf = CGRectMake(20.0 - thk, 20.0 - arm, thk, arm);
                }

                /* 角标先垫一层蓝色光，再压白色，看起来是发光的角 */
                {
                    UIView *g1 = [[UIView alloc] initWithFrame:CGRectInset(bhf, -1.6, -1.6)];
                    UIView *g2 = [[UIView alloc] initWithFrame:CGRectInset(bvf, -1.6, -1.6)];

                    g1.backgroundColor = [UIColor colorWithRed:0.35 green:0.72 blue:1.00 alpha:0.32];
                    g1.layer.cornerRadius = 3.0;
                    g1.userInteractionEnabled = NO;
                    [hd addSubview:g1];

                    g2.backgroundColor = [UIColor colorWithRed:0.35 green:0.72 blue:1.00 alpha:0.32];
                    g2.layer.cornerRadius = 3.0;
                    g2.userInteractionEnabled = NO;
                    [hd addSubview:g2];
                }

                bh = [[UIView alloc] initWithFrame:bhf];
                bh.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.98];
                bh.layer.cornerRadius = thk / 2.0;
                bh.userInteractionEnabled = NO;
                [hd addSubview:bh];

                bv = [[UIView alloc] initWithFrame:bvf];
                bv.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.98];
                bv.layer.cornerRadius = thk / 2.0;
                bv.userInteractionEnabled = NO;
                [hd addSubview:bv];
            }

            /* 角标只是画，真正抓手指的是遮罩上 44pt 的大触摸层 */
        }
    }

    {
        /* 四角 44pt 触摸区：盖在角点上，一半在框外也能抓到，好拖 */
        for (i = 0; i < 4; i++) {
            UIView *tw = [[UIView alloc] initWithFrame:CGRectZero];

            tw.tag = 9621 + i;
            tw.backgroundColor = [UIColor clearColor];
            tw.userInteractionEnabled = YES;
            [_mask addSubview:tw];

            pan = [[UIPanGestureRecognizer alloc] initWithTarget:self
                                                          action:@selector(onPickCornerPan:)];
            pan.maximumNumberOfTouches = 1;
            pan.delegate = self;
            [tw addGestureRecognizer:pan];
        }
    }

    sz = [self label:@" " size:10.5 color:[UIColor colorWithWhite:1.0 alpha:0.96] bold:YES];
    sz.tag = 9630;
    sz.textAlignment = NSTextAlignmentCenter;
    sz.frame = CGRectMake(CGRectGetMidX(_pickRect) - 46.0, CGRectGetMaxY(_pickRect) + 7.0,
                          92.0, 20.0);
    sz.backgroundColor = [ACGlassTint() colorWithAlphaComponent:0.78];
    sz.layer.cornerRadius = 9.0;
    sz.layer.masksToBounds = YES;
    sz.layer.borderWidth = 1.0;
    sz.layer.borderColor = [UIColor colorWithRed:0.50 green:0.80 blue:1.00 alpha:0.55].CGColor;
    [_mask addSubview:sz];

    hint = [self label:@"框内双指改框大小 · 空白双指缩放画面" size:10.5
                 color:[UIColor colorWithWhite:1.0 alpha:0.78] bold:NO];
    hint.textAlignment = NSTextAlignmentCenter;
    hint.tag = 999;
    hint.frame = CGRectMake(0, 20.0, sb.size.width, 16.0);
    [_mask addSubview:hint];

    {
        /* 框外拖动 = 重画选区：确认前可以一直框，点确认才生效 */
        UIPanGestureRecognizer *rp = [[UIPanGestureRecognizer alloc] initWithTarget:self
                                                                           action:@selector(onPickMaskPan:)];
        rp.maximumNumberOfTouches = 1;
        rp.delegate = self;
        [_mask addGestureRecognizer:rp];
    }

    {
        /* 双指捏合放大画面：框选时看细节用，框会跟着同一块内容走 */
        UIPinchGestureRecognizer *pz = [[UIPinchGestureRecognizer alloc] initWithTarget:self
                                                                                action:@selector(onPickPinch:)];
        [_mask addGestureRecognizer:pz];

        {
            /* 双指拖动画面：放大之后看别处用，两根手指一起挪 */
            UIPanGestureRecognizer *p2 = [[UIPanGestureRecognizer alloc] initWithTarget:self
                                                                               action:@selector(onPickTwoPan:)];
            p2.minimumNumberOfTouches = 2;
            p2.maximumNumberOfTouches = 2;
            p2.delegate = self;
            [_mask addGestureRecognizer:p2];
        }

        {
            /* 双指按住空白处不放：之后两指分合就是缩放、一起挪就是平移画面，
               一直按着不松手，可以来回调，松手才结束 */
            UILongPressGestureRecognizer *h2 = [[UILongPressGestureRecognizer alloc]
                initWithTarget:self action:@selector(onPickTwoHold:)];

            h2.numberOfTouchesRequired = 2;
            h2.minimumPressDuration = 0.0;
            h2.allowableMovement = 2000.0;
            h2.cancelsTouchesInView = NO;
            h2.delegate = self;
            [_mask addGestureRecognizer:h2];
        }
    }

    /* ---------- 取点面板 ---------- */
    card = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, h)];
    card.center = CGPointMake(sb.size.width / 2.0, sb.size.height - h / 2.0 - 96.0);
    if (card.center.y < h / 2.0 + 20.0) card.center = CGPointMake(sb.size.width / 2.0, h / 2.0 + 20.0);
    ACGlassify(card, 18.0);
    card.layer.shadowColor = [UIColor blackColor].CGColor;
    card.layer.shadowOpacity = 0.50;
    card.layer.shadowRadius = 24.0;
    card.layer.shadowOffset = CGSizeMake(0, 12);
    card.tag = 8888;
    [root addSubview:card];
    [self shadeLowerWindows];
    _pickCard = card;

    {
        /* 按住就能拖，不用先长按；按在按钮/滑块上不会把面板带走 */
        UIPanGestureRecognizer *lp = [[UIPanGestureRecognizer alloc]
            initWithTarget:self action:@selector(onPickCardPan:)];

        lp.minimumNumberOfTouches = 1;
        lp.maximumNumberOfTouches = 1;
        lp.cancelsTouchesInView = NO;
        lp.delegate = self;
        [card addGestureRecognizer:lp];
    }

    /* 老窗口头：居中标题，没有铅笔 / 调整键 / 关闭键 / 标题横线；
       退出走底部「取消 / 确认」，「重新加载」留在右上 */
    l = [self label:@"取点" size:15.5 color:[UIColor whiteColor] bold:YES];
    l.textAlignment = NSTextAlignmentCenter;
    l.frame = CGRectMake(14.0, 5.0, w - 28.0, 22.0);
    l.tag = 7841;
    [card addSubview:l];

    b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.frame = CGRectMake(w - 78.0, 5.0, 66.0, 22.0);
    b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.06];
    b.layer.cornerRadius = 11.0;
    b.layer.borderWidth = 1.0;
    b.layer.borderColor = [blue colorWithAlphaComponent:0.30].CGColor;
    b.titleLabel.font = [UIFont systemFontOfSize:10.5 weight:UIFontWeightMedium];
    [b setTitle:@"重新加载" forState:UIControlStateNormal];
    [b setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.88] forState:UIControlStateNormal];
    [b addTarget:self action:@selector(onPickReload:) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:b];

    loupe = [[UIView alloc] initWithFrame:CGRectMake(16.0, 32.0, 48.0, 48.0)];
    loupe.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.45];
    loupe.layer.cornerRadius = 9.0;
    loupe.layer.borderWidth = 1.2;
    loupe.layer.borderColor = [blue colorWithAlphaComponent:0.55].CGColor;
    loupe.layer.masksToBounds = YES;
    [card addSubview:loupe];

    iv = [[UIImageView alloc] initWithFrame:CGRectMake(3.0, 3.0, 42.0, 42.0)];
    iv.contentMode = UIViewContentModeScaleAspectFill;
    iv.clipsToBounds = YES;
    iv.userInteractionEnabled = NO;
    iv.layer.cornerRadius = 6.0;
    [loupe addSubview:iv];
    _pickPreview = iv;

    lv = [self label:@" " size:9.5 color:[UIColor colorWithWhite:1.0 alpha:0.86] bold:NO];
    lv.tag = 9631;
    lv.frame = CGRectMake(16.0, 84.0, 74.0, 14.0);
    lv.adjustsFontSizeToFitWidth = YES;
    lv.minimumScaleFactor = 0.70;
    [card addSubview:lv];
    _pickPos = lv;

    l = [self label:@" " size:9.5 color:[UIColor colorWithWhite:1.0 alpha:0.60] bold:NO];
    l.tag = 9632;
    l.frame = CGRectMake(16.0, 100.0, 74.0, 14.0);
    l.adjustsFontSizeToFitWidth = YES;
    l.minimumScaleFactor = 0.70;
    [card addSubview:l];

    /* 右上空白区：说明文字 */
    {
        NSArray *ht = @[@"按住拖动", @"单击走格", @"框内双指", @"空白双指",
                        @"拖动移面板", @"重载截图", @"确认采用"];

        for (i = 0; i < 7; i++) {
            l = [self label:ht[i] size:8.5
                     color:[UIColor colorWithWhite:1.0 alpha:0.52] bold:NO];

            l.frame = CGRectMake(232.0, 32.0 + i * 13.0, w - 246.0, 12.0);
            [card addSubview:l];
        }
    }

    /* 触控板：方框内按住拖动＝移动选区 */
    {
        NSArray *dx = @[@43.0, @43.0, @6.0, @80.0];
        NSArray *dy = @[@6.0, @80.0, @43.0, @43.0];
        NSArray *tt = @[@"↑", @"↓", @"←", @"→"];
        CGFloat side = 132.0;
        CGFloat ox = floor((w - side) / 2.0);
        CGFloat oy = 58.0;
        UIView *box = [[UIView alloc] initWithFrame:CGRectMake(ox, oy, side, side)];

        box.tag = 9650;
        box.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.045];
        box.layer.cornerRadius = 20.0;
        box.layer.borderWidth = 1.2;
        box.layer.borderColor = [blue colorWithAlphaComponent:0.34].CGColor;
        [card addSubview:box];

        for (i = 0; i < 4; i++) {
            UILabel *ar = [self label:tt[i] size:20
                                color:[UIColor colorWithWhite:1.0 alpha:0.16] bold:NO];

            ar.textAlignment = NSTextAlignmentCenter;
            ar.frame = CGRectMake([dx[i] doubleValue], [dy[i] doubleValue], 46.0, 46.0);
            ar.userInteractionEnabled = NO;
            [box addSubview:ar];
        }

        UIView *hub = [[UIView alloc] initWithFrame:CGRectMake(46.0, 46.0, 40.0, 40.0)];

        hub.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.03];
        hub.layer.cornerRadius = 12.0;
        hub.layer.borderWidth = 1.0;
        hub.layer.borderColor = [blue colorWithAlphaComponent:0.22].CGColor;
        hub.userInteractionEnabled = NO;
        [box addSubview:hub];

        l = [self label:@"拖动" size:9 color:[UIColor colorWithWhite:1.0 alpha:0.42] bold:NO];
        l.textAlignment = NSTextAlignmentCenter;
        l.frame = CGRectMake(0, 11.0, 40.0, 16.0);
        [hub addSubview:l];

        pan = [[UIPanGestureRecognizer alloc] initWithTarget:self
                                                      action:@selector(onPickPadPan:)];
        pan.maximumNumberOfTouches = 1;
        [box addGestureRecognizer:pan];

        {
            UITapGestureRecognizer *tp = [[UITapGestureRecognizer alloc]
                initWithTarget:self action:@selector(onPickPadTap:)];

            tp.numberOfTapsRequired = 1;
            tp.numberOfTouchesRequired = 1;
            tp.cancelsTouchesInView = NO;
            [box addGestureRecognizer:tp];

            UIPinchGestureRecognizer *pn = [[UIPinchGestureRecognizer alloc]
                initWithTarget:self action:@selector(onPickPadPinch:)];

            [box addGestureRecognizer:pn];
        }
    }

    /* 底部按钮 */
    b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.frame = CGRectMake(14.0, h - 32.0, 141.0, 26.0);
    b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12];
    b.layer.cornerRadius = 13.0;
    b.layer.borderWidth = 1.0;
    b.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.12].CGColor;
    b.titleLabel.font = [UIFont systemFontOfSize:11 weight:UIFontWeightSemibold];
    [b setTitle:@"取消" forState:UIControlStateNormal];
    [b setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.85] forState:UIControlStateNormal];
    [b addTarget:self action:@selector(onPickCancel:) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:b];

    b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.frame = CGRectMake(165.0, h - 32.0, 141.0, 26.0);
    b.backgroundColor = blue;
    b.layer.cornerRadius = 13.0;
    b.titleLabel.font = [UIFont systemFontOfSize:11 weight:UIFontWeightBold];
    [b setTitle:@"确认" forState:UIControlStateNormal];
    [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [b addTarget:self action:@selector(onPickConfirm:) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:b];

    [self pickApplyRect:_pickRect];
}

- (CGRect)pickClampRect:(CGRect)r
{
    CGRect sb = ACScreenBounds();
    CGFloat minS = 3.0;

    if (r.size.width < minS) r.size.width = minS;
    if (r.size.height < minS) r.size.height = minS;
    if (r.origin.x < 0) r.origin.x = 0;
    if (r.origin.y < 0) r.origin.y = 0;
    if (CGRectGetMaxX(r) > sb.size.width) r.origin.x = sb.size.width - r.size.width;
    if (CGRectGetMaxY(r) > sb.size.height) r.origin.y = sb.size.height - r.size.height;
    if (r.origin.x < 0) r.origin.x = 0;
    if (r.origin.y < 0) r.origin.y = 0;

    /* 区域模式下取目标：整框只能在区域里，出不去 */
    if (gPickHasLimit && !_pickRegionOnly) {
        r = ACClampRectToLimit(r, gPickLimitRect, YES);
    }

    return r;
}

/* 框存的是画面内容的坐标（等于原始截图坐标），画面被双指放大平移之后，
   显示时要把框一起映射过去，否则框留在原地、内容跑了，两者对不上 */
- (CGRect)pickScreenRect:(CGRect)r
{
    CGRect sb = ACScreenBounds();
    CGFloat cx = sb.size.width / 2.0;
    CGFloat cy = sb.size.height / 2.0;
    CGFloat z = (_pickZoom > 0.0) ? _pickZoom : 1.0;

    return CGRectMake(cx + (r.origin.x - cx) * z + _pickZoomOff.x,
                      cy + (r.origin.y - cy) * z + _pickZoomOff.y,
                      r.size.width * z,
                      r.size.height * z);
}

- (CGPoint)pickContentPoint:(CGPoint)p
{
    CGRect sb = ACScreenBounds();
    CGFloat cx = sb.size.width / 2.0;
    CGFloat cy = sb.size.height / 2.0;
    CGFloat z = (_pickZoom > 0.0) ? _pickZoom : 1.0;

    if (z < 0.01) z = 1.0;

    return CGPointMake(cx + (p.x - _pickZoomOff.x - cx) / z,
                       cy + (p.y - _pickZoomOff.y - cy) / z);
}

/* 区域虚线：永远按当前倍数和偏移贴回画面内容上，跟框有没有无关 */
- (void)pickSyncLimit
{
    UIView *lim = [_mask viewWithTag:9710];

    if (!lim) return;
    if (!gPickHasLimit ||
        gPickLimitRect.size.width < 2.0 || gPickLimitRect.size.height < 2.0) {
        lim.hidden = YES;
        return;
    }

    lim.hidden = NO;
    lim.frame = [self pickScreenRect:gPickLimitRect];

    /* 缩放后框变大了，里面那层虚线路径也要按新尺寸重画，否则只有位置变、轮廓不变 */
    {
        CALayer *ly;

        for (ly in lim.layer.sublayers) {
            if (![ly isKindOfClass:[CAShapeLayer class]]) continue;

            ly.frame = lim.bounds;
            ((CAShapeLayer *)ly).path =
                [UIBezierPath bezierPathWithRect:lim.bounds].CGPath;
        }
    }
}

- (void)pickApplyRect:(CGRect)r
{
    CGRect sb = ACScreenBounds();
    UIView *band = [_mask viewWithTag:9605];
    UIView *all = [_mask viewWithTag:9600];
    CGRect outs[4];
    int i;

    if (r.size.width < 2.0 || r.size.height < 2.0) {
        CGFloat sz;

        /* 空框状态：不画框、不压暗，只留一句提示让人自己拖 */
        _pickRect = CGRectZero;

        if (all) all.hidden = YES;
        for (sz = 0; sz < 4; sz += 1) {
            UIView *v = [_mask viewWithTag:9601 + (NSInteger)sz];

            if (v) v.hidden = YES;
        }
        if (band) {
            band.hidden = YES;
            band.frame = CGRectZero;
        }
        for (sz = 0; sz < 4; sz += 1) {
            UIView *h = [_mask viewWithTag:9625 + (NSInteger)sz];
            UIView *tw = [_mask viewWithTag:9621 + (NSInteger)sz];

            if (h) h.hidden = YES;
            if (tw) tw.hidden = YES;
        }
        {
            UILabel *lb = (UILabel *)[_mask viewWithTag:9630];
            UILabel *hint = (UILabel *)[_mask viewWithTag:999];

            if ([lb isKindOfClass:[UILabel class]]) lb.hidden = YES;
            if ([hint isKindOfClass:[UILabel class]])
                hint.text = @"拖一个框，框住要识别的地方";
        }
        if (_pickPreview) _pickPreview.image = nil;
        {
            UILabel *a = (UILabel *)[_pickCard viewWithTag:9631];
            UILabel *bb = (UILabel *)[_pickCard viewWithTag:9632];

            if ([a isKindOfClass:[UILabel class]]) a.text = @"X --  Y --";
            if ([bb isKindOfClass:[UILabel class]]) bb.text = @"宽 --  高 --";
        }
        [self pickSyncLimit];
        return;
    }

    r = [self pickClampRect:r];
    _pickRect = r;

    if (all) all.hidden = YES;

    {
        CGRect dr = [self pickScreenRect:r];

        outs[0] = CGRectMake(0, 0, sb.size.width, MAX(0.0, dr.origin.y));
        outs[1] = CGRectMake(0, CGRectGetMaxY(dr), sb.size.width,
                             MAX(0.0, sb.size.height - CGRectGetMaxY(dr)));
        outs[2] = CGRectMake(0, dr.origin.y, MAX(0.0, dr.origin.x), dr.size.height);
        outs[3] = CGRectMake(CGRectGetMaxX(dr), dr.origin.y,
                             MAX(0.0, sb.size.width - CGRectGetMaxX(dr)), dr.size.height);
    }

    for (i = 0; i < 4; i++) {
        UIView *v = [_mask viewWithTag:9601 + i];

        if (!v) continue;
        v.hidden = NO;
        v.frame = outs[i];
    }

    if (band) band.hidden = NO;
    band.frame = [self pickScreenRect:r];

    {
        UILabel *hint = (UILabel *)[_mask viewWithTag:999];

        if ([hint isKindOfClass:[UILabel class]])
            hint.text = @"框内双指改框大小 · 空白双指缩放画面";
    }
    {
        UILabel *lb = (UILabel *)[_mask viewWithTag:9630];

        if ([lb isKindOfClass:[UILabel class]]) lb.hidden = NO;
    }

    {
        UIView *ga = [_mask viewWithTag:9640];
        UIView *gb = [_mask viewWithTag:9641];

        if (ga) ga.frame = CGRectInset(band.bounds, -9.0, -9.0);
        if (gb) gb.frame = CGRectInset(band.bounds, -4.0, -4.0);
    }

    {
        CGRect dr = [self pickScreenRect:r];
        CGFloat bw = dr.size.width;
        CGFloat bh = dr.size.height;

        [[_mask viewWithTag:9625] setFrame:CGRectMake(-10.0, -10.0, 20.0, 20.0)];
        [[_mask viewWithTag:9626] setFrame:CGRectMake(bw - 10.0, -10.0, 20.0, 20.0)];
        [[_mask viewWithTag:9627] setFrame:CGRectMake(-10.0, bh - 10.0, 20.0, 20.0)];
        [[_mask viewWithTag:9628] setFrame:CGRectMake(bw - 10.0, bh - 10.0, 20.0, 20.0)];

        {
            int ci;

            for (ci = 0; ci < 4; ci++) {
                UIView *h = [_mask viewWithTag:9625 + ci];
                UIView *tw = [_mask viewWithTag:9621 + ci];
                CGFloat cx = ((ci % 2 == 0) ? dr.origin.x : CGRectGetMaxX(dr));
                CGFloat cy = ((ci < 2) ? dr.origin.y : CGRectGetMaxY(dr));

                if (h) h.hidden = NO;
                if (tw) {
                    tw.frame = CGRectMake(cx - 22.0, cy - 22.0, 44.0, 44.0);
                    tw.hidden = NO;
                    [_mask bringSubviewToFront:tw];
                }
            }
        }

        /* 区域虚线也跟着画面走，不然放大后和内容错位 */
        [self pickSyncLimit];
    }

    [self pickMoveSizeTag];

    [self pickRefreshLoupe];
    [self pickRefreshText];
}

- (void)pickRefreshLoupe
{
    UIImage *shot = _pickShot;
    CGRect r = _pickRect;
    CGFloat sc = ACShotScale();
    CGImageRef cg;
    CGRect cr;

    if (!shot || !_pickPreview) return;
    if (r.size.width < 3.0 || r.size.height < 3.0) return;

    cr = CGRectMake(r.origin.x * sc, r.origin.y * sc, r.size.width * sc, r.size.height * sc);
    cr.origin.x = MAX(0.0, MIN(cr.origin.x, shot.size.width * shot.scale - 2.0));
    cr.origin.y = MAX(0.0, MIN(cr.origin.y, shot.size.height * shot.scale - 2.0));
    if (CGRectGetMaxX(cr) > shot.size.width * shot.scale)
        cr.size.width = shot.size.width * shot.scale - cr.origin.x;
    if (CGRectGetMaxY(cr) > shot.size.height * shot.scale)
        cr.size.height = shot.size.height * shot.scale - cr.origin.y;
    if (cr.size.width < 2.0 || cr.size.height < 2.0) return;

    cg = CGImageCreateWithImageInRect(shot.CGImage, cr);
    if (!cg) return;

    _pickPreview.image = [UIImage imageWithCGImage:cg scale:1.0
                                       orientation:UIImageOrientationUp];
    CGImageRelease(cg);
}

- (void)pickRefreshText
{
    UILabel *a = (UILabel *)[_pickCard viewWithTag:9631];
    UILabel *b = (UILabel *)[_pickCard viewWithTag:9632];
    CGRect r = _pickRect;

    if ([a isKindOfClass:[UILabel class]])
        a.text = [NSString stringWithFormat:@"X %.0f   Y %.0f", r.origin.x, r.origin.y];
    if ([b isKindOfClass:[UILabel class]])
        b.text = [NSString stringWithFormat:@"宽 %.0f   高 %.0f", r.size.width, r.size.height];
}

- (void)pickStopTimer
{
    if (_pickTimer) {
        [_pickTimer invalidate];
        _pickTimer = nil;
    }
}

- (void)pickNudgeDir
{
    CGRect r = _pickRect;
    CGFloat step = 1.0;

    if (_pickDir == 0) r.origin.y -= step;
    else if (_pickDir == 1) r.origin.y += step;
    else if (_pickDir == 2) r.origin.x -= step;
    else r.origin.x += step;

    [self pickApplyRect:r];
}

- (void)onPickTick:(NSTimer *)t
{
    [self pickNudgeDir];
}

- (void)onPickDirDown:(UIButton *)b
{
    [self pickStopTimer];

    _pickDir = b.tag - 9641;
    [self pickNudgeDir];

    _pickTimer = [NSTimer scheduledTimerWithTimeInterval:0.05
                                                  target:self
                                                selector:@selector(onPickTick:)
                                                userInfo:nil
                                                 repeats:YES];
}

- (void)onPickDirUp:(UIButton *)b
{
    [self pickStopTimer];
}

- (void)onPickMaskPan:(UIPanGestureRecognizer *)g
{
    CGPoint p = [self pickContentPoint:[g locationInView:_mask]];
    CGRect br;

    if (!_mask || !_band) return;

    if (g.state == UIGestureRecognizerStateBegan) {
        /* 框内及边角附近留给移动 / 缩放，只有明确在框外才重画。
           框本身太小（或还没框）的时候不能留这条缓冲带，否则一整个屏幕都算"框内"，
           人就再也拖不出新框了 */
        if (_pickRect.size.width >= 6.0 && _pickRect.size.height >= 6.0 &&
            CGRectContainsPoint(CGRectInset(_pickRect, -26.0, -26.0), p)) {
            _pickMode = 0;
            return;
        }
        _dragStart = p;
        _pickRect0 = _pickRect;
        _pickMode = 4;

        {
            int ci;

            for (ci = 0; ci < 8; ci++) {
                UIView *h = [_mask viewWithTag:9621 + ci];

                if (h) h.hidden = YES;
            }
        }
        return;
    }

    if (g.state == UIGestureRecognizerStateChanged) {
        if (_pickMode != 4) return;

        br = CGRectMake(MIN(_dragStart.x, p.x), MIN(_dragStart.y, p.y),
                        fabs(p.x - _dragStart.x), fabs(p.y - _dragStart.y));
        br = [self pickClampRect:br];
        _band.hidden = NO;
        _band.frame = [self pickScreenRect:br];
        if (_pickPreview) _pickPreview.hidden = YES;
        return;
    }

    if (g.state == UIGestureRecognizerStateEnded ||
        g.state == UIGestureRecognizerStateCancelled) {
        if (_pickMode != 4) return;
        _pickMode = 0;
        if (_pickPreview) _pickPreview.hidden = NO;

        {
            CGRect fr = _band.frame;
            CGPoint p1 = [self pickContentPoint:fr.origin];
            CGPoint p2 = [self pickContentPoint:CGPointMake(CGRectGetMaxX(fr),
                                                           CGRectGetMaxY(fr))];

            br = CGRectMake(p1.x, p1.y, p2.x - p1.x, p2.y - p1.y);
        }
        if (br.size.width < 3.0 || br.size.height < 3.0) {
            CGRect keep = _pickRect0;

            if (keep.size.width < 6.0 || keep.size.height < 6.0) {
                keep = CGRectZero;   /* 原来那个框也是碎的，直接清掉，别卡住 */
            }
            [self pickApplyRect:keep];
            [self setHUD:(keep.size.width < 6.0 ? @"框太小，重新拖一个" : @"框太小，已还原")];
            return;
        }

        [self pickApplyRect:br];
        [self setHUD:@"新框已就位，点确认生效"];
        return;
    }
}

- (void)onPickBandPan:(UIPanGestureRecognizer *)g
{
    CGPoint t = [g translationInView:_mask];
    CGRect r;

    if (g.state == UIGestureRecognizerStateBegan) {
        _pickRect0 = _pickRect;
        return;
    }
    if (g.state != UIGestureRecognizerStateChanged &&
        g.state != UIGestureRecognizerStateEnded) return;
    if (_pickLongOn) return;

    {
        CGFloat z = (_pickZoom > 0.0) ? _pickZoom : 1.0;

        if (z < 0.01) z = 1.0;
        t.x /= z;
        t.y /= z;
    }

    r = _pickRect0;
    r.origin.x += t.x;
    r.origin.y += t.y;

    [self pickApplyRect:r];
}

- (void)onPickCornerPan:(UIPanGestureRecognizer *)g
{
    NSInteger c = g.view.tag - 9621;
    CGPoint p = [self pickContentPoint:[g locationInView:_mask]];
    CGRect r0;
    CGFloat x0, y0, x1, y1, minS = 3.0;
    CGRect r;

    if (g.state == UIGestureRecognizerStateBegan) {
        _pickRect0 = _pickRect;
        return;
    }
    if (g.state != UIGestureRecognizerStateChanged &&
        g.state != UIGestureRecognizerStateEnded) return;
    if (_pickLongOn) return;

    r0 = _pickRect0;
    x0 = r0.origin.x;
    y0 = r0.origin.y;
    x1 = CGRectGetMaxX(r0);
    y1 = CGRectGetMaxY(r0);

    if (c == 0 || c == 2) x0 = p.x;
    else x1 = p.x;
    if (c == 0 || c == 1) y0 = p.y;
    else y1 = p.y;

    if (x1 - x0 < minS) {
        if (c == 0 || c == 2) x0 = x1 - minS;
        else x1 = x0 + minS;
    }
    if (y1 - y0 < minS) {
        if (c == 0 || c == 1) y0 = y1 - minS;
        else y1 = y0 + minS;
    }

    r = CGRectMake(x0, y0, x1 - x0, y1 - y0);

    [self pickApplyRect:r];
}

- (void)onPickPadPan:(UIPanGestureRecognizer *)g
{
    CGPoint t = [g translationInView:_mask];
    CGRect r;

    if (g.state == UIGestureRecognizerStateBegan) {
        _pickRect0 = _pickRect;
        return;
    }
    if (g.state != UIGestureRecognizerStateChanged &&
        g.state != UIGestureRecognizerStateEnded) return;

    r = _pickRect0;
    r.origin.x += t.x;
    r.origin.y += t.y;

    [self pickApplyRect:r];
}

- (void)onPickPadTap:(UITapGestureRecognizer *)g
{
    UIView *box = g.view;
    CGPoint p = [g locationInView:box];
    CGFloat cx = box.bounds.size.width / 2.0;
    CGFloat cy = box.bounds.size.height / 2.0;
    CGFloat dx = p.x - cx;
    CGFloat dy = p.y - cy;
    CGFloat step = 2.0;
    CGRect r = _pickRect;

    if (fabs(dx) < 7.0 && fabs(dy) < 7.0) return;

    if (fabs(dx) > fabs(dy)) {
        r.origin.x += (dx > 0 ? step : -step);
    } else {
        r.origin.y += (dy > 0 ? step : -step);
    }

    [self pickApplyRect:r];
}

- (void)pickApplyZoom:(CGFloat)z offset:(CGPoint)o
{
    UIView *zv = [_mask viewWithTag:9700];
    UIView *zw = [_mask viewWithTag:9701];
    CGAffineTransform t = CGAffineTransformMake(z, 0.0, 0.0, z, o.x, o.y);

    if (zv) {
        /* 只有真放大了才用截图替换实时画面，1x 时跟以前一模一样 */
        zv.hidden = (z <= 1.001);
        zv.transform = t;
    }
    if (zw) zw.transform = t;

    /* 画面一动，区域虚线先无条件贴回去（有没有选目标框都要贴） */
    [self pickSyncLimit];

    /* 有框才需要重排框、四角、尺寸胶囊 */
    if (_pickRect.size.width > 2.0 && _pickRect.size.height > 2.0) {
        [self pickApplyRect:_pickRect];
    }

    /* 框选界面用它自己那四颗角，画面一动也要贴回去 */
    if ([_mask viewWithTag:91]) [self movePickCorners];
}

- (void)pickMoveSizeTag
{
    CGRect sb = ACScreenBounds();
    CGRect r = _pickRect;
    UILabel *lb = (UILabel *)[_mask viewWithTag:9630];
    CGFloat sw = 92.0, sh = 20.0, sy;
    CGRect sr;

    if (_mask && ![lb isKindOfClass:[UILabel class]]) lb = nil;
    if (!lb) return;
    if (r.size.width < 8.0 || r.size.height < 8.0) return;

    sr = [self pickScreenRect:r];   /* 胶囊贴在映射后的框下面，字仍写内容尺寸 */

    /* 尺寸贴在框外的屏幕位置：画面放大时它只跟着框跑，字本身不放大 */
    sy = CGRectGetMaxY(sr) + 7.0;
    if (sy + sh > sb.size.height - 6.0) sy = sr.origin.y - sh - 7.0;
    if (sy < 24.0) sy = CGRectGetMaxY(sr) + 6.0;

    lb.text = [NSString stringWithFormat:@"%.0f × %.0f", r.size.width, r.size.height];
    lb.frame = CGRectMake(CGRectGetMidX(sr) - sw / 2.0, sy, sw, sh);
    [_mask bringSubviewToFront:lb];
}

- (void)onPickPinch:(UIPinchGestureRecognizer *)g
{
    CGRect sb = ACScreenBounds();
    CGFloat z;
    CGPoint c, o;

    if (!_mask) return;
    /* 没截到图就不缩放，免得框在空白上乱跑 */
    if (![_mask viewWithTag:9700]) return;

    if (g.state == UIGestureRecognizerStateBegan) {
        CGFloat cx = sb.size.width / 2.0;
        CGFloat cy = sb.size.height / 2.0;

        _pickTwoPanOn = NO;
        _pickZoom0 = (_pickZoom > 0.0) ? _pickZoom : 1.0;
        /* 捏合锚点钉死在屏幕正中：不管两指从哪儿落下，画面都从中心往外长 */
        _pickZoomCenter = CGPointMake(cx, cy);
        /* 反算中心下面压着的那一点原图坐标：截图的 transform 是以自身中心为基点的，
           所以换算是 (位置 - 中心 - 已有偏移) / 当前倍数 + 中心 */
        _pickZoomStart = CGPointMake(cx - _pickZoomOff.x / _pickZoom0,
                                     cy - _pickZoomOff.y / _pickZoom0);
        return;
    }
    if (g.state == UIGestureRecognizerStateCancelled ||
        g.state == UIGestureRecognizerStateFailed) {
        _pickTwoPanOn = NO;
        return;
    }
    if (g.state != UIGestureRecognizerStateChanged &&
        g.state != UIGestureRecognizerStateEnded) return;

    z = _pickZoom0 * g.scale;
    if (z < 1.0) z = 1.0;
    if (z > 5.0) z = 5.0;

    /* 锚点固定为屏幕中心：换算成以截图中心为基点的偏移，
       这样 z 变化时中心那一点原地不动，四周一起往外涨，不会往右下跑 */
    c = _pickZoomCenter;
    {
        CGFloat cx = sb.size.width / 2.0;
        CGFloat cy = sb.size.height / 2.0;
        CGFloat hx, hy;

        o.x = (c.x - cx) - z * (_pickZoomStart.x - cx);
        o.y = (c.y - cy) - z * (_pickZoomStart.y - cy);

        /* 画面不能露出屏幕外：偏移上限 = 中心 × (倍数 - 1)，左右上下对称 */
        hx = cx * (z - 1.0);
        hy = cy * (z - 1.0);
        if (o.x > hx) o.x = hx;
        if (o.x < -hx) o.x = -hx;
        if (o.y > hy) o.y = hy;
        if (o.y < -hy) o.y = -hy;
    }

    _pickZoom = z;
    _pickZoomOff = o;
    _pickTwoPanOn = (g.state == UIGestureRecognizerStateChanged);

    [self pickApplyZoom:z offset:o];
    [self pickMoveSizeTag];
}

/* 双指拖动：放大后平移画面，框和虚框钉在屏幕上不动 */
- (void)onPickTwoPan:(UIPanGestureRecognizer *)g
{
    CGRect sb = ACScreenBounds();
    CGPoint t, o;
    CGFloat z;

    if (!_mask) return;
    if (![_mask viewWithTag:9700]) return;

    z = (_pickZoom > 0.0) ? _pickZoom : 1.0;

    if (g.state == UIGestureRecognizerStateBegan) {
        _pickPanBase = _pickZoomOff;
        [g setTranslation:CGPointZero inView:_mask];
        return;
    }
    if (g.state != UIGestureRecognizerStateChanged &&
        g.state != UIGestureRecognizerStateEnded) return;

    t = [g translationInView:_mask];
    [g setTranslation:CGPointZero inView:_mask];   /* 每帧只吃增量，捏合期间不会攒位移 */

    /* 捏合中把增量丢掉，免得松手那一下画面跳 */
    if (_pickTwoPanOn || z <= 1.001) return;

    o.x = _pickZoomOff.x + t.x;
    o.y = _pickZoomOff.y + t.y;

    {
        CGFloat hx = sb.size.width / 2.0 * (z - 1.0);
        CGFloat hy = sb.size.height / 2.0 * (z - 1.0);

        if (o.x > hx) o.x = hx;
        if (o.x < -hx) o.x = -hx;
        if (o.y > hy) o.y = hy;
        if (o.y < -hy) o.y = -hy;
    }

    _pickZoomOff = o;
    [self pickApplyZoom:z offset:o];
}

- (void)onPickPadPinch:(UIPinchGestureRecognizer *)g
{
    CGRect sb = ACScreenBounds();
    CGRect r0;
    CGRect r;
    CGFloat k;

    if (g.state == UIGestureRecognizerStateBegan) {
        _pickRect0 = _pickRect;
        return;
    }
    if (g.state != UIGestureRecognizerStateChanged &&
        g.state != UIGestureRecognizerStateEnded) return;

    r0 = _pickRect0;
    if (r0.size.width < 1.0 || r0.size.height < 1.0) return;

    k = g.scale;
    if (k * r0.size.width < 12.0) k = 12.0 / r0.size.width;
    if (k * r0.size.height < 12.0) k = 12.0 / r0.size.height;
    if (k * r0.size.width > sb.size.width) k = sb.size.width / r0.size.width;
    if (k * r0.size.height > sb.size.height) k = sb.size.height / r0.size.height;
    if (k <= 0.0) return;

    r.size.width = r0.size.width * k;
    r.size.height = r0.size.height * k;
    r.origin.x = r0.origin.x + (r0.size.width - r.size.width) / 2.0;
    r.origin.y = r0.origin.y + (r0.size.height - r.size.height) / 2.0;

    [self pickApplyRect:r];
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)g
{
    /* 选框上的长按只在四个角生效：框内按住在中间直接拖动就行，不用等长按 */
    if ([g.name isEqualToString:@"acBandLong"] && _band) {
        CGPoint p = [g locationInView:_band];
        CGRect b = _band.bounds;
        CGFloat grab = 44.0;
        CGPoint cs[4];

        cs[0] = CGPointMake(0, 0);
        cs[1] = CGPointMake(b.size.width, 0);
        cs[2] = CGPointMake(0, b.size.height);
        cs[3] = CGPointMake(b.size.width, b.size.height);

        {
            NSInteger i;

            for (i = 0; i < 4; i++) {
                CGFloat dx = p.x - cs[i].x;
                CGFloat dy = p.y - cs[i].y;

                if (sqrt(dx * dx + dy * dy) <= grab) return YES;
            }
        }
        return NO;
    }

    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldReceiveTouch:(UITouch *)t
{
    UIView *v = t.view;

    /* 遮罩自己的拖动别抢角上的触摸，不然四角拖不动 */
    if (g.view == _mask) {
        UIView *w = v;

        while (w && w != _mask) {
            if (w.tag >= 9621 && w.tag <= 9624) return NO;
            /* 底部两颗按钮不接手势，不然点确认会顺手画出个零尺寸框 */
            if (w.tag == 9915 || w.tag == 9916) return NO;
            w = w.superview;
        }
        return YES;
    }

    if (g.view.tag != 8888) return YES;

    /* 老窗口的拖动：落在按钮 / 滑块 / 开关 / 输入框上就不接，
       否则滑块拖不动、按钮点不灵 */
    if ([g isKindOfClass:[UIPanGestureRecognizer class]]) {
        UIView *w = v;

        while (w) {
            if ([w isKindOfClass:[UIControl class]]) return NO;
            if (w == g.view) break;
            w = w.superview;
        }
        return YES;
    }

    while (v) {
        if (v.tag == 9650) return NO;
        if (v == g.view) break;
        v = v.superview;
    }

    return YES;
}

- (void)onPickBandLong:(UILongPressGestureRecognizer *)g
{
    CGPoint p = [self pickContentPoint:[g locationInView:_mask]];
    CGFloat grab = 36.0;
    CGFloat minS = 3.0;
    CGRect r;
    CGFloat x0, y0, x1, y1;

    if (g.state == UIGestureRecognizerStateBegan) {
        CGRect cur = _pickRect;
        CGFloat best = 1e9;
        NSInteger i, c = -1;

        /* 离哪个角最近就在哪个角缩放，都不近就当整体平移 */
        for (i = 0; i < 4; i++) {
            CGFloat cx = ((i % 2 == 0) ? cur.origin.x : CGRectGetMaxX(cur));
            CGFloat cy = ((i < 2) ? cur.origin.y : CGRectGetMaxY(cur));
            CGFloat dx = p.x - cx;
            CGFloat dy = p.y - cy;
            CGFloat d = sqrt(dx * dx + dy * dy);

            if (d < best) {
                best = d;
                c = i;
            }
        }

        _pickLongOn = YES;
        _pickLongCorner = (best <= grab) ? c : -1;
        _pickLongPt = p;
        _pickLongRect = cur;
        return;
    }

    if (g.state == UIGestureRecognizerStateChanged) {
        if (!_pickLongOn) return;

        if (_pickLongCorner < 0) {
            r = _pickLongRect;
            r.origin.x += (p.x - _pickLongPt.x);
            r.origin.y += (p.y - _pickLongPt.y);
            [self pickApplyRect:r];
            return;
        }

        {
            CGRect r0 = _pickLongRect;

            x0 = r0.origin.x;
            y0 = r0.origin.y;
            x1 = CGRectGetMaxX(r0);
            y1 = CGRectGetMaxY(r0);
        }

        if (_pickLongCorner == 0 || _pickLongCorner == 2) x0 = p.x;
        else x1 = p.x;
        if (_pickLongCorner == 0 || _pickLongCorner == 1) y0 = p.y;
        else y1 = p.y;

        if (x1 - x0 < minS) {
            if (_pickLongCorner == 0 || _pickLongCorner == 2) x0 = x1 - minS;
            else x1 = x0 + minS;
        }
        if (y1 - y0 < minS) {
            if (_pickLongCorner == 0 || _pickLongCorner == 1) y0 = y1 - minS;
            else y1 = y0 + minS;
        }

        [self pickApplyRect:CGRectMake(x0, y0, x1 - x0, y1 - y0)];
        return;
    }

    if (g.state == UIGestureRecognizerStateEnded ||
        g.state == UIGestureRecognizerStateCancelled ||
        g.state == UIGestureRecognizerStateFailed) {
        _pickLongOn = NO;
        _pickLongCorner = -1;
    }
}

- (void)onPickTwoHold:(UILongPressGestureRecognizer *)g
{
    CGRect sb = ACScreenBounds();
    CGPoint p;

    if (!_mask) return;
    if (![_mask viewWithTag:9700]) return;

    p = [g locationInView:_mask];

    if (g.state == UIGestureRecognizerStateBegan) {
        _pickTwoHoldOn = NO;
        _pickHoldMode = 0;

        /* 落在面板上的双指不管 */
        if (_pickCard && CGRectContainsPoint(_pickCard.frame, p)) return;
        if (g.numberOfTouches < 2) return;

        {
            CGPoint a = [g locationOfTouch:0 inView:_mask];
            CGPoint b = [g locationOfTouch:1 inView:_mask];
            CGFloat dx = b.x - a.x;
            CGFloat dy = b.y - a.y;
            CGFloat d = sqrt(dx * dx + dy * dy);

            if (d < 20.0) d = 20.0;
            _pickHoldD0 = d;

            if (_pickRect.size.width > 2.0 && _pickRect.size.height > 2.0 &&
                CGRectContainsPoint(_pickRect, [self pickContentPoint:p])) {
                /* 情况一：框选内双指长按 → 改选框大小 */
                _pickHoldMode = 1;
                _pickHoldRect0 = _pickRect;
            } else {
                /* 情况二：空白处双指长按 → 缩放并移动截图画面 */
                _pickHoldMode = 2;
                _pickHoldZ0 = (_pickZoom > 0.0) ? _pickZoom : 1.0;
                _pickHoldO0 = _pickZoomOff;
                _pickHoldC0 = CGPointMake((a.x + b.x) / 2.0, (a.y + b.y) / 2.0);
                _pickTwoPanOn = NO;
            }

            _pickTwoHoldOn = YES;
        }
        return;
    }

    if (g.state == UIGestureRecognizerStateChanged) {
        if (!_pickTwoHoldOn) return;
        if (g.numberOfTouches < 2) return;

        {
            CGPoint a = [g locationOfTouch:0 inView:_mask];
            CGPoint b = [g locationOfTouch:1 inView:_mask];
            CGFloat dx = b.x - a.x;
            CGFloat dy = b.y - a.y;
            CGFloat d = sqrt(dx * dx + dy * dy);
            CGFloat k = d / _pickHoldD0;

            if (_pickHoldMode == 1) {
                CGRect r0 = _pickHoldRect0;
                CGFloat cx = CGRectGetMidX(r0);
                CGFloat cy = CGRectGetMidY(r0);
                CGFloat nw = r0.size.width * k;
                CGFloat nh = r0.size.height * k;

                /* 中心钉住，只按两指分开的倍数放大缩小选框 */
                if (nw < 3.0) nw = 3.0;
                if (nh < 3.0) nh = 3.0;

                [self pickApplyRect:CGRectMake(cx - nw / 2.0, cy - nh / 2.0, nw, nh)];
                return;
            }

            if (_pickHoldMode == 2) {
                CGFloat cx = sb.size.width / 2.0;
                CGFloat cy = sb.size.height / 2.0;
                CGFloat z = _pickHoldZ0 * k;
                CGFloat kk;
                CGPoint c, o;

                if (z < 1.0) z = 1.0;
                if (z > 5.0) z = 5.0;

                kk = z / _pickHoldZ0;
                c = CGPointMake((a.x + b.x) / 2.0, (a.y + b.y) / 2.0);

                /* 按下时两指中间那一点原地不动，四周跟着倍数涨；
                   两指一起挪，整幅画面跟着走 */
                o.x = (c.x - cx) - kk * (_pickHoldC0.x - cx - _pickHoldO0.x);
                o.y = (c.y - cy) - kk * (_pickHoldC0.y - cy - _pickHoldO0.y);

                {
                    CGFloat hx = cx * (z - 1.0);
                    CGFloat hy = cy * (z - 1.0);

                    if (o.x > hx) o.x = hx;
                    if (o.x < -hx) o.x = -hx;
                    if (o.y > hy) o.y = hy;
                    if (o.y < -hy) o.y = -hy;
                }

                _pickZoom = z;
                _pickZoomOff = o;

                [self pickApplyZoom:z offset:o];
                [self pickMoveSizeTag];
                return;
            }
        }
        return;
    }

    if (g.state == UIGestureRecognizerStateEnded ||
        g.state == UIGestureRecognizerStateCancelled ||
        g.state == UIGestureRecognizerStateFailed) {
        _pickTwoHoldOn = NO;
        _pickHoldMode = 0;
        return;
    }
}

- (void)onPickCardPan:(UIPanGestureRecognizer *)g
{
    UIView *card = g.view;
    CGPoint t = [g translationInView:_mask];
    CGPoint c;
    CGRect sb = ACScreenBounds();
    CGSize s;

    if (!card) return;
    s = card.frame.size;

    /* 按下去就算「要拖」，但落在按钮/滑块上的不算，避免误拖面板 */
    if (g.state == UIGestureRecognizerStateBegan) {
        UIView *v = [card hitTest:[g locationInView:card] withEvent:nil];
        BOOL blocked = NO;

        while (v && v != card) {
            if ([v isKindOfClass:[UIControl class]] || v.tag == 9650) {
                blocked = YES;
                break;
            }
            v = v.superview;
        }
        _pickCardDragOn = !blocked;
        card.alpha = (blocked ? 1.0 : 0.94);
        return;
    }

    if (g.state == UIGestureRecognizerStateChanged) {
        if (!_pickCardDragOn) return;

        c = card.center;
        c.x += t.x;
        c.y += t.y;
        c.x = MAX(s.width / 2.0 + 4.0, MIN(sb.size.width - s.width / 2.0 - 4.0, c.x));
        c.y = MAX(s.height / 2.0 + 24.0, MIN(sb.size.height - s.height / 2.0 - 10.0, c.y));

        card.center = c;
        [g setTranslation:CGPointZero inView:_mask];
        return;
    }

    _pickCardDragOn = NO;
    card.alpha = 1.0;
}

- (void)onPickReload:(UIButton *)b
{
    NSMutableDictionary *step = _editingStep;
    CGRect keep = _pickRect;

    if (!step) return;

    [self pickStopTimer];
    _mask.hidden = YES;
    _pickCard.hidden = YES;

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.09 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (_editingStep != step) return;
        _pickShot = ACSnapshot();
        _mask.hidden = NO;
        _pickCard.hidden = NO;
        [self pickApplyRect:keep];
        [self setHUD:@"已重新截图"];
    });
}

- (void)onPickCancel:(UIButton *)b
{
    [self pickStopTimer];
    _pickRegionOnly = NO;
    _pickNewStep = nil;
    _pickShot = nil;
    [self setHUD:@"已取消取点"];
    [self endFindEditor];
}

- (void)onPickConfirm:(UIButton *)b
{
    NSMutableDictionary *step = _editingStep;
    UIImage *shot = _pickShot;
    CGRect r = _pickRect;
    CGFloat sc = ACShotScale();
    CGImageRef cg;
    UIImage *crop;
    NSData *png;
    NSString *name;

    if (!step) return;

    /* 没框就直接点确认：给一句明确提示，面板再抖一下，别静默什么都不做 */
    if (!shot || r.size.width < 3.0 || r.size.height < 3.0) {
        [self setHUD:@"请先框选区域再确认"];

        if (_pickCard) {
            CGPoint c = _pickCard.center;
            CAKeyframeAnimation *an =
                [CAKeyframeAnimation animationWithKeyPath:@"position.x"];

            an.values = @[@(c.x), @(c.x - 7.0), @(c.x + 7.0), @(c.x - 5.0),
                          @(c.x + 5.0), @(c.x)];
            an.keyTimes = @[@0.0, @0.16, @0.36, @0.56, @0.78, @1.0];
            an.duration = 0.30;
            [_pickCard.layer addAnimation:an forKey:@"pickShake"];
        }
        return;
    }

    [self pickStopTimer];

    /* 从「识图区域」进来的：只改搜索范围，模板图和阈值全都不动 */
    if (_pickRegionOnly) {
        _pickRegionOnly = NO;
        step[@"regional"] = @YES;
        step[@"rx"] = @(r.origin.x);
        step[@"ry"] = @(r.origin.y);
        step[@"rw"] = @(r.size.width);
        step[@"rh"] = @(r.size.height);

        [_mask removeFromSuperview];
        _mask = nil;
        _band = nil;
        _pickPreview = nil;
        _pickShot = nil;
        [_pickCard removeFromSuperview];
        _pickCard = nil;

        ACSaveScript();
        [self refreshList];
        [self setHUD:@"搜索区域已更新"];
        [self rebuildFindCard:step];
        return;
    }

    cg = CGImageCreateWithImageInRect(shot.CGImage,
                                      CGRectMake(r.origin.x * sc, r.origin.y * sc,
                                                 r.size.width * sc, r.size.height * sc));
    if (!cg) {
        [self setHUD:@"裁剪失败，重框一次"];
        return;
    }

    crop = [UIImage imageWithCGImage:cg scale:sc orientation:UIImageOrientationUp];
    CGImageRelease(cg);

    png = UIImagePNGRepresentation(crop);
    name = [NSString stringWithFormat:@"tpl_%ld.png",
            (long)[[NSDate date] timeIntervalSince1970]];

    if (!png || ![png writeToFile:[ACDir() stringByAppendingPathComponent:name]
                       atomically:YES]) {
        [self setHUD:@"保存图片失败"];
        return;
    }

    step[@"image"] = name;
    step[@"tx"] = @(r.origin.x);
    step[@"ty"] = @(r.origin.y);
    step[@"tw"] = @(r.size.width);
    step[@"th"] = @(r.size.height);
    step[@"tscale"] = @(sc);

    [_mask removeFromSuperview];
    _mask = nil;
    _band = nil;
    _pickPreview = nil;
    _pickShot = nil;
    [_pickCard removeFromSuperview];
    _pickCard = nil;

    {
        BOOL isNew = (_pickNewStep == step);

        if (isNew) {
            _pickNewStep = nil;
            [[self addTarget] addObject:step];
            gEditTarget = nil;
            gEditTargetName = nil;
        }

        ACMarkOrigin(step);
        ACSaveScript();
        [self refreshList];
        [self setHUD:(isNew ? @"已添加识图" : @"区域与模板已更新")];
    }

    [self rebuildFindCard:step];
}

- (void)layoutFindResizeBits
{
    UIView *root = self.window.rootViewController.view;
    UIView *card = [root viewWithTag:8888];
    UIView *grip = [root viewWithTag:8889];
    UILabel *tip = (UILabel *)[root viewWithTag:8890];
    UIView *no = [root viewWithTag:8893];
    UIView *ok = [root viewWithTag:8894];
    CGRect sb = ACScreenBounds();
    CGRect f;
    CGFloat by, ty;

    if (!card) return;

    f = card.frame;

    if (grip)
        grip.center = CGPointMake(CGRectGetMaxX(f) - 4.0, CGRectGetMaxY(f) - 4.0);

    ty = f.origin.y - 30.0;
    if (ty < 8.0) ty = f.origin.y + 6.0;
    if (tip) {
        tip.frame = CGRectMake(f.origin.x, ty, f.size.width, 22.0);
        tip.text = [NSString stringWithFormat:@"拖动右下角调整大小 · %.0f × %.0f",
                    f.size.width, f.size.height];
    }

    by = CGRectGetMaxY(f) + 8.0;
    if (by + 26.0 > sb.size.height - 8.0)
        by = CGRectGetMaxY(f) - 34.0;

    {
        /* 取消 + 确认 整组跟着卡片宽度居中 */
        CGFloat gx = f.origin.x + (f.size.width - 132.0) / 2.0;

        if (no) no.frame = CGRectMake(gx, by, 60.0, 26.0);
        if (ok) ok.frame = CGRectMake(gx + 66.0, by, 66.0, 26.0);
    }

    /* 四角荧光折角：整体往外扩 7pt，挂 root 上，越界也能亮出去 */
    {
        CGFloat out = 0.0, len = 16.0, th = 1.9;
        CGRect box = CGRectInset(f, -out, -out);
        UIView *cn = [root viewWithTag:8896];
        NSArray *rects;
        NSInteger i;

        if (!cn) {
            cn = [[UIView alloc] initWithFrame:box];
            cn.tag = 8896;
            cn.backgroundColor = [UIColor clearColor];
            cn.userInteractionEnabled = NO;
            [root addSubview:cn];

            for (i = 0; i < 8; i++) {
                UIView *bar = [[UIView alloc] init];

                bar.backgroundColor = [UIColor colorWithRed:0.93 green:0.99 blue:1.00
                                                     alpha:1.0];
                bar.layer.cornerRadius = th / 2.0;
                bar.layer.shadowColor = [UIColor colorWithRed:0.35 green:0.78 blue:1.00
                                                        alpha:1.0].CGColor;
                bar.layer.shadowOpacity = 1.0;
                bar.layer.shadowRadius = 6.0;
                bar.layer.shadowOffset = CGSizeZero;
                [cn addSubview:bar];
            }
        }
        cn.frame = box;

        rects = ACCornerRects(box.size.width, box.size.height, len, 0.0, th);
        for (i = 0; i < 8 && i < (NSInteger)cn.subviews.count; i++)
            ((UIView *)cn.subviews[(NSUInteger)i]).frame = [rects[(NSUInteger)i] CGRectValue];
    }
}

- (void)beginFindResizeMode
{
    UIView *root = self.window.rootViewController.view;
    UIView *card = [root viewWithTag:8888];
    UIView *grip, *veil, *rb;
    UILabel *tip;
    UIButton *no, *ok;
    UIPanGestureRecognizer *pan;
    UIColor *yl = [UIColor colorWithRed:1.00 green:0.80 blue:0.22 alpha:1.0];

    if (!card) return;

    _findResizeMode = YES;
    _findStartScale = [self floatScaleOf:card];

    [[root viewWithTag:8889] removeFromSuperview];
    [[root viewWithTag:8890] removeFromSuperview];
    [[root viewWithTag:8893] removeFromSuperview];
    [[root viewWithTag:8894] removeFromSuperview];
    [[card viewWithTag:8892] removeFromSuperview];

    /* 卡片里面压暗 + 吃掉所有触摸，只剩外面的把手能动 */
    veil = [[UIView alloc] initWithFrame:card.bounds];
    veil.tag = 8892;
    veil.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.56];
    veil.autoresizingMask = (UIViewAutoresizingFlexibleWidth |
                             UIViewAutoresizingFlexibleHeight);
    rb = [card viewWithTag:8895];
    if (rb)
        [card insertSubview:veil belowSubview:rb];
    else
        [card addSubview:veil];

    /* 蓝色虚线框（折角在 layoutFindResizeBits 里挂到 root 上，能超出卡边发光） */
    card.layer.borderWidth = 0.0;
    {
        CAShapeLayer *dl = [CAShapeLayer layer];
        UIBezierPath *bp = [UIBezierPath bezierPathWithRoundedRect:
                            CGRectInset(card.bounds, 0.75, 0.75)
                                                       cornerRadius:15.25];

        dl.name = @"acDashFrame";
        dl.frame = card.bounds;
        dl.path = bp.CGPath;
        dl.fillColor = [UIColor clearColor].CGColor;
        dl.strokeColor = [UIColor colorWithRed:0.30 green:0.65 blue:0.96
                                         alpha:1.0].CGColor;
        dl.lineWidth = 1.5;
        dl.lineDashPattern = @[@5.0, @3.5];
        dl.lineCap = kCALineCapRound;
        [card.layer addSublayer:dl];
    }

    /* 右下角把手 */
    grip = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 48.0, 48.0)];
    grip.tag = 8889;
    grip.backgroundColor = [UIColor clearColor];
    pan = [[UIPanGestureRecognizer alloc] initWithTarget:self
                                                  action:@selector(onFindGripPan:)];
    [grip addGestureRecognizer:pan];
    [root addSubview:grip];

    /* 上方提示 */
    tip = [self label:@"拖动右下角调整大小" size:10 color:yl bold:NO];
    tip.tag = 8890;
    tip.textAlignment = NSTextAlignmentCenter;
    tip.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.58];
    tip.layer.cornerRadius = 11.0;
    tip.layer.masksToBounds = YES;
    [root addSubview:tip];

    /* 把手边上：取消 / 确认 */
    no = [UIButton buttonWithType:UIButtonTypeCustom];
    no.tag = 8893;
    no.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.14];
    no.layer.cornerRadius = 13.0;
    no.layer.borderWidth = 1.0;
    no.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.34].CGColor;
    no.titleLabel.font = [UIFont systemFontOfSize:11.5
                                           weight:UIFontWeightSemibold];
    [no setTitle:@"取消" forState:UIControlStateNormal];
    [no setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.92]
             forState:UIControlStateNormal];
    [no addTarget:self action:@selector(onFindResizeCancel:)
 forControlEvents:UIControlEventTouchUpInside];
    [root addSubview:no];

    ok = [UIButton buttonWithType:UIButtonTypeCustom];
    ok.tag = 8894;
    ok.backgroundColor = [UIColor colorWithRed:0.30 green:0.65 blue:0.96
                                          alpha:0.92];
    ok.layer.cornerRadius = 13.0;
    ok.layer.borderWidth = 1.0;
    ok.layer.borderColor = [UIColor colorWithRed:0.55 green:0.83 blue:1.00
                                            alpha:0.55].CGColor;
    ok.titleLabel.font = [UIFont systemFontOfSize:11.5
                                           weight:UIFontWeightSemibold];
    [ok setTitle:@"确认" forState:UIControlStateNormal];
    [ok setTitleColor:[UIColor colorWithWhite:1.0 alpha:1.0]
             forState:UIControlStateNormal];
    [ok addTarget:self action:@selector(onFindResizeOK:)
 forControlEvents:UIControlEventTouchUpInside];
    [root addSubview:ok];

    [self layoutFindResizeBits];
}

- (void)endFindResizeModeSave:(BOOL)save
{
    UIView *root = self.window.rootViewController.view;
    UIView *card = [root viewWithTag:8888];
    CGFloat sc = 1.0;

    _findResizeMode = NO;

    [[root viewWithTag:8889] removeFromSuperview];
    [[root viewWithTag:8890] removeFromSuperview];
    [[root viewWithTag:8893] removeFromSuperview];
    [[root viewWithTag:8894] removeFromSuperview];

    if (card) {
        [[card viewWithTag:8892] removeFromSuperview];
        [[root viewWithTag:8896] removeFromSuperview];
        for (CALayer *cl in [card.layer.sublayers copy]) {
            if ([cl.name isEqualToString:@"acDashFrame"])
                [cl removeFromSuperlayer];
        }
        sc = [self floatScaleOf:card];
        card.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.55].CGColor;
        card.layer.borderWidth = 1.2;
    }

    if (!save) {
        [self setHUD:@"已取消调整"];
        return;
    }

    gFindCardScale = MAX(0.55, MIN(1.60, sc));
    gFindCardScaleLoaded = YES;
    [[NSUserDefaults standardUserDefaults] setDouble:gFindCardScale
                                              forKey:@"acFindCardScale"];
    [self setHUD:[NSString stringWithFormat:@"窗口大小 %.0f%%",
                  gFindCardScale * 100.0]];
}

- (void)endFindResizeMode
{
    if (!_findResizeMode) return;
    [self endFindResizeModeSave:YES];
}

- (void)onFindResizeOK:(UIButton *)b
{
    [self endFindResizeMode];
}

- (void)onFindResizeCancel:(UIButton *)b
{
    UIView *root = self.window.rootViewController.view;
    UIView *card = [root viewWithTag:8888];

    if (!_findResizeMode) return;

    if (card) {
        card.transform = CGAffineTransformMakeScale(_findStartScale, _findStartScale);
        objc_setAssociatedObject(card, "fscale", @(_findStartScale),
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [self endFindResizeModeSave:NO];
}

- (void)onFindResizeBtn:(UIButton *)b
{
    if (_findResizeMode) {
        [self endFindResizeMode];
        return;
    }
    [self beginFindResizeMode];
}

- (void)onFindGripPan:(UIPanGestureRecognizer *)g
{
    UIView *root = self.window.rootViewController.view;
    UIView *card = [root viewWithTag:8888];
    CGRect sb = ACScreenBounds();
    CGFloat w0, h0, s;

    if (!card) return;

    w0 = card.bounds.size.width;
    h0 = card.bounds.size.height;
    if (w0 < 1.0 || h0 < 1.0) return;

    if (g.state == UIGestureRecognizerStateBegan) {
        objc_setAssociatedObject(g.view, "f0", [NSValue valueWithCGRect:card.frame],
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }

    if (g.state != UIGestureRecognizerStateChanged) return;

    {
        NSValue *v = objc_getAssociatedObject(g.view, "f0");
        CGRect f0 = v ? [v CGRectValue] : card.frame;
        CGPoint p = [g locationInView:root];

        s = (p.x - f0.origin.x) / w0;
        if (s * h0 + f0.origin.y > sb.size.height - 8.0)
            s = (sb.size.height - 8.0 - f0.origin.y) / h0;
        if (s * w0 + f0.origin.x > sb.size.width - 8.0)
            s = (sb.size.width - 8.0 - f0.origin.x) / w0;
        s = MAX(0.55, MIN(1.60, s));

        card.transform = CGAffineTransformMakeScale(s, s);
        card.center = CGPointMake(f0.origin.x + w0 * s / 2.0,
                                  f0.origin.y + h0 * s / 2.0);
        objc_setAssociatedObject(card, "fscale", @(s), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [self layoutFindResizeBits];
    }
}

- (void)onFindReload:(UIButton *)b
{
    UIView *root = self.window.rootViewController.view;
    NSMutableDictionary *step = _editingStep;

    if (!step) return;

    /* 先把自己藏起来，别把弹窗截进模板 */
    [[root viewWithTag:8888] setHidden:YES];
    [[root viewWithTag:7777] setHidden:YES];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.08 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        UIImage *shot = ACSnapshot();
        UIImage *crop = nil;
        NSData *png = nil;
        NSString *name = nil;
        CGImageRef cg;
        CGRect full, r;
        CGFloat sc = ACShotScale();

        if (!shot) {
            [self rebuildFindCard:step];
            [self setHUD:@"截图失败，再试一次"];
            return;
        }

        full = CGRectMake(0, 0, shot.size.width / sc, shot.size.height / sc);
        r = CGRectMake([step[@"tx"] doubleValue], [step[@"ty"] doubleValue],
                       [step[@"tw"] doubleValue], [step[@"th"] doubleValue]);
        if (r.size.width < 4.0 || r.size.height < 4.0) r = full;
        r = CGRectIntersection(r, full);
        if (r.size.width < 4.0 || r.size.height < 4.0) {
            [self rebuildFindCard:step];
            [self setHUD:@"截图区域无效"];
            return;
        }

        cg = CGImageCreateWithImageInRect(shot.CGImage,
                                          CGRectMake(r.origin.x * sc, r.origin.y * sc,
                                                     r.size.width * sc, r.size.height * sc));
        if (!cg) {
            [self rebuildFindCard:step];
            [self setHUD:@"裁剪失败，再试一次"];
            return;
        }

        crop = [UIImage imageWithCGImage:cg scale:sc orientation:UIImageOrientationUp];
        CGImageRelease(cg);

        png = UIImagePNGRepresentation(crop);
        name = [NSString stringWithFormat:@"tpl_%ld.png",
                (long)[[NSDate date] timeIntervalSince1970]];

        if (!png || ![png writeToFile:[ACDir() stringByAppendingPathComponent:name]
                           atomically:YES]) {
            [self rebuildFindCard:step];
            [self setHUD:@"保存图片失败"];
            return;
        }

        step[@"image"] = name;
        step[@"tscale"] = @(sc);
        ACSaveScript();
        [self rebuildFindCard:step];
        [self setHUD:@"已重新截图"];
    });
}

- (void)onFindReframe:(UIButton *)b
{
    NSMutableDictionary *step = _editingStep;
    CGRect reg;

    _pickRegionOnly = NO;

    if (!step) return;

    reg = CGRectMake([step[@"rx"] doubleValue], [step[@"ry"] doubleValue],
                     [step[@"rw"] doubleValue], [step[@"rh"] doubleValue]);

    gPickHasLimit = ([step[@"regional"] boolValue] &&
                     reg.size.width >= 3 && reg.size.height >= 3);
    gPickLimitRect = reg;

    [self openPickCard:step];
}

- (void)endFindEditor
{
    [self pickStopTimer];
    [_mask removeFromSuperview];
    _mask = nil;
    _band = nil;

    [self closeEditors];
    _editingStep = nil;
    [_pickCard removeFromSuperview];
    _pickCard = nil;
    _pickOpening = NO;
    _pickRegionOnly = NO;
    _pickNewStep = nil;
    /* 关掉识图卡就清掉上一次的测试结果，下次打开从「等待测试匹配」开始 */
    gFindTestMsg = nil;
    gFindTestOK = NO;
    gFindTestScore = 0.0;
    [self restoreOverlayAfterPick];
    [self refreshList];
}

- (void)onFindPick:(UIButton *)sender
{
    NSMutableDictionary *step = _editingStep;
    UIImage *im = nil;

    if (step) {
        id img = step[@"image"];

        if ([img isKindOfClass:[NSString class]] && ((NSString *)img).length > 0) {
            im = [UIImage imageWithContentsOfFile:
                  [ACDir() stringByAppendingPathComponent:img]];
        }
    }

    /* 已经有截图就弹大图看 */
    if (im) {
        [self showShotPreview:im];
        return;
    }

    if (!step) return;

    if (_pickCard || _pickingRect || _pickOpening) {
        [self setHUD:@"先确认或取消当前框选"];
        return;
    }

    {
        BOOL regional = [step[@"regional"] boolValue];
        CGRect reg = CGRectMake([step[@"rx"] doubleValue], [step[@"ry"] doubleValue],
                                [step[@"rw"] doubleValue], [step[@"rh"] doubleValue]);
        BOOL hasReg = (reg.size.width >= 3.0 && reg.size.height >= 3.0);

        /* 区域模式还没框范围：只在缩略图里说一句，什么都不弹 */
        if (regional && !hasReg) {
            [self findPvTip:@"请先框选识别区域"];
            return;
        }
    }

    /* 其余情况照旧走框选，取一张当模板 */
    _pickRegionOnly = NO;
    gPickHasLimit = NO;
    gPickHasInit = NO;
    gPickInitRect = CGRectZero;
    [self openPickCard:step];
}

/* 缩略图里的就地提示：不弹任何窗，只把占位字换掉，2.4 秒后自己变回去 */
- (void)findPvTip:(NSString *)txt
{
    UIView *root = self.window.rootViewController.view;
    UILabel *ph = (UILabel *)[root viewWithTag:1215];

    if (!ph || txt.length == 0) return;

    ph.text = txt;
    ph.textColor = [UIColor colorWithRed:1.00 green:0.78 blue:0.30 alpha:1.0];
    ph.alpha = 0.0;
    [UIView animateWithDuration:0.16 animations:^{ ph.alpha = 1.0; }];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.4 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (![ph.text isEqualToString:txt]) return;

        ph.text = @"点这里选择截图";
        ph.textColor = [UIColor colorWithWhite:1.0 alpha:0.32];
    });
}

/* 截图预览：双指缩放、单指拖动，没有关闭键，点空白处退出 */
- (void)showShotPreview:(UIImage *)im
{
    [self showShotPreview:im marks:nil];
}

- (void)showShotPreview:(UIImage *)im marks:(NSArray *)marks
{
    CGRect sb = ACScreenBounds();
    UIView *root = self.window.rootViewController.view;
    UIView *dim;
    UIScrollView *sv;
    UIImageView *iv;
    UILabel *tip;
    UITapGestureRecognizer *tp;
    CGSize is, box;
    CGFloat k, w, h;

    if (!im) return;

    is = im.size;
    if (is.width < 1.0 || is.height < 1.0) return;

    [[root viewWithTag:7781] removeFromSuperview];

    box = CGSizeMake(sb.size.width - 44.0, sb.size.height - 150.0);
    k = MIN(box.width / is.width, box.height / is.height);
    w = floor(is.width * k);
    h = floor(is.height * k);
    if (w < 40.0) w = 40.0;
    if (h < 40.0) h = 40.0;

    dim = [[UIView alloc] initWithFrame:sb];
    dim.tag = 7781;
    dim.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.88];
    [root addSubview:dim];

    sv = [[UIScrollView alloc] initWithFrame:sb];
    sv.tag = 7782;
    sv.backgroundColor = [UIColor clearColor];
    sv.showsHorizontalScrollIndicator = NO;
    sv.showsVerticalScrollIndicator = NO;
    sv.minimumZoomScale = 1.0;
    sv.maximumZoomScale = 6.0;
    sv.bouncesZoom = YES;
    sv.decelerationRate = UIScrollViewDecelerationRateFast;
    sv.delegate = self;
    [dim addSubview:sv];

    iv = [[UIImageView alloc] initWithFrame:CGRectMake(0.0, 0.0, w, h)];
    iv.image = im;
    iv.contentMode = UIViewContentModeScaleAspectFit;
    iv.clipsToBounds = YES;
    iv.userInteractionEnabled = YES;

    /* 把「找到的地方」直接画在图上，跟着缩放一起走 */
    if ([marks isKindOfClass:[NSArray class]] && marks.count > 0) {
        CGFloat mx = w / is.width, my = h / is.height;
        NSInteger mi;

        for (mi = 0; mi < (NSInteger)marks.count && mi < 12; mi++) {
            NSArray *m = marks[(NSUInteger)mi];
            CGRect rc;
            UIView *bx;

            if (![m isKindOfClass:[NSArray class]] || m.count < 4) continue;
            rc = CGRectMake([m[0] doubleValue] * mx, [m[1] doubleValue] * my,
                            [m[2] doubleValue] * mx, [m[3] doubleValue] * my);
            if (rc.size.width < 1.0 || rc.size.height < 1.0) continue;

            bx = [[UIView alloc] initWithFrame:rc];
            bx.backgroundColor = [UIColor colorWithRed:0.34 green:0.74 blue:1.0 alpha:0.14];
            bx.layer.borderColor = [UIColor colorWithRed:0.34 green:0.74 blue:1.0
                                                  alpha:0.95].CGColor;
            bx.layer.borderWidth = 2.0;
            bx.userInteractionEnabled = NO;
            [iv addSubview:bx];
        }
    }

    iv.layer.cornerRadius = 6.0;
    iv.layer.borderWidth = 1.0;
    iv.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.22].CGColor;
    [sv addSubview:iv];

    sv.contentSize = CGSizeMake(w, h);
    sv.contentInset = UIEdgeInsetsMake((sb.size.height - h) / 2.0,
                                       (sb.size.width - w) / 2.0,
                                       (sb.size.height - h) / 2.0,
                                       (sb.size.width - w) / 2.0);

    tip = [self label:@"双指缩放 · 拖动查看 · 点空白关闭" size:11.0
                color:[UIColor colorWithWhite:1.0 alpha:0.55] bold:NO];
    tip.textAlignment = NSTextAlignmentCenter;
    tip.userInteractionEnabled = NO;
    tip.frame = CGRectMake(0.0, sb.size.height - 46.0, sb.size.width, 16.0);
    [dim addSubview:tip];

    tp = [[UITapGestureRecognizer alloc] initWithTarget:self
                                                action:@selector(onShotPreviewTap:)];
    tp.numberOfTapsRequired = 1;
    tp.delegate = self;
    [sv addGestureRecognizer:tp];

    /* 双击还原：不管放到多大、拖到哪，一下回到原始大小并重新居中 */
    {
        UITapGestureRecognizer *dt = [[UITapGestureRecognizer alloc]
            initWithTarget:self action:@selector(onShotPreviewDoubleTap:)];

        dt.numberOfTapsRequired = 2;
        dt.delegate = self;
        [sv addGestureRecognizer:dt];
        [tp requireGestureRecognizerToFail:dt];
    }
}

- (void)onShotPreviewDoubleTap:(UITapGestureRecognizer *)g
{
    UIScrollView *sv;
    UIImageView *iv = nil;

    if (![g.view isKindOfClass:[UIScrollView class]]) return;

    sv = (UIScrollView *)g.view;
    for (UIView *v in sv.subviews) {
        if ([v isKindOfClass:[UIImageView class]]) { iv = (UIImageView *)v; break; }
    }

    if (!iv) return;

    /* 先硬回 1 倍，再滚回正中：两个动画一起跑会互相打断，之前看着像「没居中」 */
    [sv setZoomScale:1.0 animated:NO];
    [sv setContentOffset:CGPointMake(-sv.contentInset.left, -sv.contentInset.top) animated:NO];

    /* contentSize 更新慢一帧，下一帧再对一次，保证落在正中间 */
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.02 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [sv setContentOffset:CGPointMake(-sv.contentInset.left, -sv.contentInset.top)
                     animated:YES];
    });
}

- (UIView *)viewForZoomingInScrollView:(UIScrollView *)sv
{
    for (UIView *v in sv.subviews) {
        if ([v isKindOfClass:[UIImageView class]]) return v;
    }

    return nil;
}

- (void)onShotPreviewTap:(UITapGestureRecognizer *)g
{
    UIScrollView *sv;
    UIImageView *iv = nil;
    CGPoint p;

    if (![g.view isKindOfClass:[UIScrollView class]]) return;

    sv = (UIScrollView *)g.view;
    for (UIView *v in sv.subviews) {
        if ([v isKindOfClass:[UIImageView class]]) { iv = (UIImageView *)v; break; }
    }

    /* 点在图上不关，点到图外面（空白）才退 */
    p = [g locationInView:sv];
    if (iv && CGRectContainsPoint(iv.frame, p)) return;

    [sv.superview removeFromSuperview];
}

- (void)onDone:(UIButton *)sender
{
    [self endFindEditor];
}

- (void)onCloseSheetBtn:(UIButton *)sender
{
    /* 只看这颗按钮是不是长在某层弹窗卡片里，是就关那一层（原来只认 9904，普通弹窗关不掉） */
    NSInteger idx = [self sheetIndexOfCard:sender.superview];

    if (idx >= 0) {
        [self closeSheetsFrom:idx];
        return;
    }

    [self endFindEditor];
}

- (void)onFindThreshCustom:(id)sender
{
    UIAlertController *al;
    UIWindow *appWin;
    UIViewController *host;
    NSMutableDictionary *step = _editingStep;
    __block UITextField *field = nil;

    if (!self.window || !step) return;

    al = [UIAlertController alertControllerWithTitle:@"匹配阈值"
                                             message:@"填 0.20 ~ 1.00，越大越严格"
                                      preferredStyle:UIAlertControllerStyleAlert];
    [al addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        double cur = step[@"thresh"] ? [step[@"thresh"] doubleValue] : kDefaultThreshold;

        tf.text = ACThreshText(cur);
        tf.keyboardType = UIKeyboardTypeDecimalPad;
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
        tf.textAlignment = NSTextAlignmentCenter;
        field = tf;
    }];

    [al addAction:[UIAlertAction actionWithTitle:@"取消"
                                          style:UIAlertActionStyleCancel
                                        handler:^(UIAlertAction *a) {
        gAllowWindowKey = NO;
        if (appWin) [appWin makeKeyWindow];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ [self rebuildFindCard:step]; });
    }]];

    [al addAction:[UIAlertAction actionWithTitle:@"确定"
                                          style:UIAlertActionStyleDefault
                                        handler:^(UIAlertAction *a) {
        NSString *txt = (field.text ?: @"");
        double v = [txt doubleValue];

        /* 兼容老习惯：填 86 也当 0.86 */
        if (v > 1.0) v = v / 100.0;
        if (v < 0.20) v = 0.20;
        if (v > 1.00) v = 1.00;

        step[@"thresh"] = @(v);
        ACSaveScript();
        [self refreshList];

        gAllowWindowKey = NO;
        if (appWin) [appWin makeKeyWindow];

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ [self rebuildFindCard:step]; });
    }]];

    appWin = [self appKeyWindow];

    gAllowWindowKey = YES;
    [self.window makeKeyWindow];

    host = self.window.rootViewController;
    if (host) host = [self topVC:host];

    if (!host) {
        gAllowWindowKey = NO;
        [self setHUD:@"拿不到窗口，键盘无法弹出"];
        return;
    }

    @try {
        [host presentViewController:al animated:YES completion:nil];
    } @catch (NSException *e) {
        gAllowWindowKey = NO;
        [self setHUD:@"键盘不可用"];
    }
}

- (void)onFindToggleClick:(UIButton *)sender
{
    BOOL on = ![_editingStep[@"click"] boolValue];
    _editingStep[@"click"] = @(on);
    [sender setTitle:(on ? @"匹配后点击" : @"匹配后不点")
            forState:UIControlStateNormal];
    ACSaveScript();
    [self refreshList];
}

- (void)onFindRepick:(UIButton *)sender
{
    NSMutableDictionary *step = _editingStep;

    if (!step) return;

    if (_pickCard || _pickingRect || _pickOpening) {
        [self setHUD:@"先确认或取消当前框选"];
        return;
    }

    [self closeEditors];
    _pickRegionOnly = NO;

    {
        BOOL regional = [step[@"regional"] boolValue];
        CGRect reg = CGRectMake([step[@"rx"] doubleValue], [step[@"ry"] doubleValue],
                                [step[@"rw"] doubleValue], [step[@"rh"] doubleValue]);
        CGRect old = CGRectMake([step[@"tx"] doubleValue], [step[@"ty"] doubleValue],
                                [step[@"tw"] doubleValue], [step[@"th"] doubleValue]);

        if (regional && !(reg.size.width >= 3 && reg.size.height >= 3)) {
            [self setHUD:@"先点识图区域框范围，再点识图目标"];
            gPickHasLimit = NO;
            [self rebuildFindCard:step];
            return;
        }

        /* 区域模式下识图目标只能活在区域里面，先摆好限位再开窗 */
        gPickHasLimit = regional;
        gPickLimitRect = reg;

        if (old.size.width >= 3 && old.size.height >= 3) {
            [self openPickCard:step];
            return;
        }

        if (regional) {
            gPickInitRect = reg;
            gPickHasInit = YES;
        } else {
            gPickHasInit = NO;
            gPickInitRect = CGRectZero;
        }
    }

    [self pickRectThen:^(CGRect rect) {
        UIImage *shot;
        CGFloat s;
        CGImageRef cg;
        UIImage *crop;
        NSData *png;
        NSString *name;

        if (!step) return;
        shot = ACSnapshot();
        s = ACShotScale();
        [self restoreOverlayAfterPick];

        if (!shot || rect.size.width < 3 || rect.size.height < 3) {
            [self setHUD:@"框选太小，已取消"];
            [self rebuildFindCard:step];
            return;
        }

        cg = CGImageCreateWithImageInRect(shot.CGImage,
                                          CGRectMake(rect.origin.x * s, rect.origin.y * s,
                                                     rect.size.width * s, rect.size.height * s));
        if (!cg) {
            [self setHUD:@"裁剪失败，再试一次"];
            [self rebuildFindCard:step];
            return;
        }
        crop = [UIImage imageWithCGImage:cg scale:s orientation:UIImageOrientationUp];
        CGImageRelease(cg);

        png = UIImagePNGRepresentation(crop);
        name = [NSString stringWithFormat:@"tpl_%ld.png", (long)[[NSDate date] timeIntervalSince1970]];
        if (png && [png writeToFile:[ACDir() stringByAppendingPathComponent:name] atomically:YES]) {
            step[@"image"] = name;

            step[@"tx"] = @(rect.origin.x);
            step[@"ty"] = @(rect.origin.y);
            step[@"tw"] = @(rect.size.width);
            step[@"th"] = @(rect.size.height);
            step[@"tscale"] = @(s);

            ACMarkOrigin(step);
            ACSaveScript();
            [self refreshList];
            [self setHUD:@"图片已更新"];
            [self rebuildFindCard:step];
        } else {
            [self setHUD:@"模板保存失败"];
            [self rebuildFindCard:step];
        }
    }];
}

- (void)onFindTest:(UIButton *)sender
{
    NSMutableDictionary *step = _editingStep;
    NSString *image = step[@"image"];
    double thresh = step[@"thresh"] ? [step[@"thresh"] doubleValue] : kDefaultThreshold;
    UIView *root = self.window.rootViewController.view;
    UILabel *res = (UILabel *)[root viewWithTag:104];

    if (![image isKindOfClass:[NSString class]] || image.length == 0) {
        if (res) res.text = @"还没选图，先点「截图选择识别图像」";
        return;
    }

    [self closeSheets];
    [self closeEditors];
    gOverlayMuted = YES;
    self.window.alpha = 0.0;

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        BOOL hasRegion = NO;
        CGRect reg = ACStepRegion(step, &hasRegion);
        UIImage *shot = nil;
        NSArray *tpl = nil;
        const uint8_t *tbuf = NULL;
        uint8_t *sbuf = NULL;
        int sw = 0, sh = 0, tw = 0, th = 0;
        MatchHit hits[8];
        int n = 0;
        double best = 0;
        NSString *msg = nil;
        CGRect regOff = CGRectZero;

        if (hasRegion) {
            CGFloat s2 = ACShotScale();
            CGFloat ox = floor(reg.origin.x);
            CGFloat oy = floor(reg.origin.y);

            shot = ACSnapshotRegionSync(reg);
            regOff = CGRectMake(ox * s2, oy * s2, 0, 0);
        } else {
            shot = ACSnapshotSync();
        }

        tpl = ACTemplateGray(image, ACTemplateScaleForStep(step));
        if (tpl) {
            tbuf = (const uint8_t *)[tpl[0] bytes];
            tw = [tpl[1] intValue];
            th = [tpl[2] intValue];
        }

        if (shot && tbuf) {
            sbuf = ACGrayBuffer(shot, &sw, &sh);
        }

        if (sbuf && tbuf && tw > 2 && th > 2) {
            n = MatchTemplateGray(sbuf, sw, sh, tbuf, tw, th, thresh, hits, 8);
            if (n > 0) {
                (void)regOff;
                /* 显示连续的 ZNCC，而不是 Matcher 那个 1.00 */
                best = ACBestZNCC(sbuf, sw, sh, tbuf, tw, th, (int)hits[0].x, (int)hits[0].y);
                if (best <= 0.0) best = hits[0].score;
                msg = [NSString stringWithFormat:@"成功 相似度最高%.2f", best];
            } else {
                MatchHit probe[8];
                int m = MatchTemplateGray(sbuf, sw, sh, tbuf, tw, th, 0.0, probe, 8);

                if (m > 0) {
                    best = ACBestZNCC(sbuf, sw, sh, tbuf, tw, th, (int)probe[0].x, (int)probe[0].y);
                    if (best <= 0.0) best = probe[0].score;
                }
                msg = [NSString stringWithFormat:@"失败 相似度最高%.2f", best];
            }
        } else {
            msg = @"截图或模板读取失败，再试一次";
        }

        /* sbuf 归 ACGrayBuffer 的线程池管，这里不要 free */

        gFindTestMsg = msg;
        gFindTestOK = (n > 0);
        gFindTestScore = best;

        gOverlayMuted = NO;
        self.window.alpha = 1.0;
        [self raiseOverlay];
        [self rebuildFindCard:step];
    });
}

- (void)editTap:(NSMutableDictionary *)step
{
    UIView *card;
    CGFloat w, iw, colW, cx2;
    UILabel *cap;
    UILabel *val;
    UILabel *pos;
    UIButton *b;
    double dur;
    NSInteger times;

    _editingStep = step;

    card = [self acOldCard:@"点击动作" height:296.0];
    w = card.frame.size.width;
    iw = w - 36;
    colW = (iw - 10) / 2.0;
    cx2 = 18 + colW + 10;

    dur = [step[@"dur"] doubleValue];
    if (dur <= 0) dur = 30;
    times = MAX(1, [step[@"times"] integerValue]);

    {
        UIButton *nb = [self mini:@"备注" action:@selector(onTapNote:)];
        NSString *n = step[@"note"];

        nb.frame = CGRectMake(18, 50, iw, 42);
        nb.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
        nb.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
        [nb setTitle:(([n isKindOfClass:[NSString class]] && n.length > 0) ? n : @"备注（点这里填写）")
            forState:UIControlStateNormal];
        [card addSubview:nb];
    }

    pos = [self label:[NSString stringWithFormat:@"坐标 (%.0f, %.0f)",
                       [step[@"x"] doubleValue], [step[@"y"] doubleValue]]
                 size:10 color:[UIColor colorWithWhite:1.0 alpha:0.45] bold:NO];
    pos.textAlignment = NSTextAlignmentCenter;
    pos.frame = CGRectMake(18, 96, iw, 14);
    [card addSubview:pos];

    b = [self mini:[NSString stringWithFormat:@"%.0f ms", dur]
           action:@selector(onTapDurInput:)];
    b.frame = CGRectMake(18, 118, colW, 40);
    b.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    [b setTitleColor:ACCyan() forState:UIControlStateNormal];
    b.backgroundColor = [ACCyan() colorWithAlphaComponent:0.18];
    b.layer.borderWidth = 1.0;
    b.layer.borderColor = [ACCyan() colorWithAlphaComponent:0.42].CGColor;
    [card addSubview:b];

    b = [self mini:(times == 1 ? @"1 次" : [NSString stringWithFormat:@"%ld 次", (long)times])
           action:@selector(onTapTimesInput:)];
    b.frame = CGRectMake(cx2, 118, colW, 40);
    b.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    [b setTitleColor:ACCyan() forState:UIControlStateNormal];
    b.backgroundColor = [ACCyan() colorWithAlphaComponent:0.18];
    b.layer.borderWidth = 1.0;
    b.layer.borderColor = [ACCyan() colorWithAlphaComponent:0.42].CGColor;
    [card addSubview:b];

    cap = [self label:@"左：按下时长  右：执行次数（点按钮输入）" size:10
                color:[UIColor colorWithWhite:1.0 alpha:0.34] bold:NO];
    cap.textAlignment = NSTextAlignmentCenter;
    cap.frame = CGRectMake(18, 164, iw, 14);
    [card addSubview:cap];

    b = [self mini:@"重新取点（改坐标）" action:@selector(onTapPickAgain:)];
    b.frame = CGRectMake(18, 190, iw, 40);
    [card addSubview:b];

    b = [self mini:@"完成" action:@selector(onDone:)];
    b.frame = CGRectMake(18, 240, iw, 40);
    b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.20];
    [card addSubview:b];
}

- (void)askNumber:(NSString *)title hint:(NSString *)hint value:(NSString *)value
          decimal:(BOOL)decimal minValue:(double)mn maxValue:(double)mx
            apply:(void (^)(double))apply
{
    UIAlertController *al;
    UIWindow *appWin;
    UIViewController *host;
    __block UITextField *field = nil;
    void (^blk)(double) = apply;

    if (!self.window || !blk) return;

    al = [UIAlertController alertControllerWithTitle:title message:hint
                                      preferredStyle:UIAlertControllerStyleAlert];
    [al addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.text = value;
        tf.keyboardType = (decimal ? UIKeyboardTypeDecimalPad : UIKeyboardTypeNumberPad);
        tf.textAlignment = NSTextAlignmentCenter;
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
        field = tf;
    }];

    [al addAction:[UIAlertAction actionWithTitle:@"取消"
                                          style:UIAlertActionStyleCancel
                                        handler:^(UIAlertAction *a) {
        gAllowWindowKey = NO;
        if (appWin) [appWin makeKeyWindow];
    }]];
    [al addAction:[UIAlertAction actionWithTitle:@"确定"
                                          style:UIAlertActionStyleDefault
                                        handler:^(UIAlertAction *a) {
        double v = [(field.text ?: @"") doubleValue];

        if (v < mn) v = mn;
        if (v > mx) v = mx;

        gAllowWindowKey = NO;
        if (appWin) [appWin makeKeyWindow];

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.18 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ blk(v); });
    }]];

    appWin = [self appKeyWindow];

    gAllowWindowKey = YES;
    [self.window makeKeyWindow];

    host = self.window.rootViewController;
    if (host) host = [self topVC:host];

    if (!host) {
        gAllowWindowKey = NO;
        [self setHUD:@"拿不到窗口，键盘无法弹出"];
        return;
    }

    @try {
        [host presentViewController:al animated:YES completion:nil];
    } @catch (NSException *e) {
        gAllowWindowKey = NO;
        [self setHUD:@"键盘不可用"];
    }
}

- (void)askString:(NSString *)title hint:(NSString *)hint value:(NSString *)value
             apply:(void (^)(NSString *))apply
{
    UIAlertController *al;
    UIWindow *appWin;
    UIViewController *host;
    __block UITextField *field = nil;
    void (^blk)(NSString *) = apply;

    if (!self.window || !blk) return;

    al = [UIAlertController alertControllerWithTitle:title message:hint
                                      preferredStyle:UIAlertControllerStyleAlert];
    [al addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.text = value;
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
        field = tf;
    }];

    [al addAction:[UIAlertAction actionWithTitle:@"取消"
                                          style:UIAlertActionStyleCancel
                                        handler:^(UIAlertAction *a) {
        gAllowWindowKey = NO;
        if (appWin) [appWin makeKeyWindow];
    }]];
    [al addAction:[UIAlertAction actionWithTitle:@"确定"
                                          style:UIAlertActionStyleDefault
                                        handler:^(UIAlertAction *a) {
        NSString *t = field.text ?: @"";

        gAllowWindowKey = NO;
        if (appWin) [appWin makeKeyWindow];

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.18 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ blk(t); });
    }]];

    appWin = [self appKeyWindow];

    gAllowWindowKey = YES;
    [self.window makeKeyWindow];

    host = self.window.rootViewController;
    if (host) host = [self topVC:host];
    if (!host) {
        gAllowWindowKey = NO;
        [self setHUD:@"拿不到窗口，键盘无法弹出"];
        return;
    }

    @try {
        [host presentViewController:al animated:YES completion:nil];
    } @catch (NSException *e) {
        gAllowWindowKey = NO;
        [self setHUD:@"键盘不可用"];
    }
}

- (void)onFindTitleEdit:(id)sender
{
    NSMutableDictionary *step = _editingStep;
    NSString *cur;

    if (!step) return;

    cur = step[@"note"];
    if (![cur isKindOfClass:[NSString class]]) cur = @"";

    [self askString:@"步骤名称"
               hint:@"改完会同步显示在主面板的步骤上，留空恢复默认"
              value:cur
              apply:^(NSString *t) {
        NSString *v = [t stringByTrimmingCharactersInSet:
                       [NSCharacterSet whitespaceAndNewlineCharacterSet]];

        if (!step) return;

        if (v.length > 0) step[@"note"] = v;
        else [step removeObjectForKey:@"note"];

        ACSaveScript();
        [self refreshList];
        [self rebuildFindCard:step];
    }];
}

- (void)onTapDurInput:(id)sender
{
    NSMutableDictionary *step = _editingStep;

    if (!step) return;

    [self askNumber:@"按下时长"
               hint:@"单位毫秒，1 ~ 600"
              value:[NSString stringWithFormat:@"%.0f", MAX(1.0, [step[@"dur"] doubleValue])]
            decimal:NO minValue:1 maxValue:600
              apply:^(double v) {
        step[@"dur"] = @(v);
        ACSaveScript();
        [self refreshList];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ [self editTap:step]; });
    }];
}

- (void)onTapTimesInput:(id)sender
{
    NSMutableDictionary *step = _editingStep;

    if (!step) return;

    [self askNumber:@"执行次数"
               hint:@"点几下，1 ~ 999"
              value:[NSString stringWithFormat:@"%ld", (long)MAX(1, [step[@"times"] integerValue])]
            decimal:NO minValue:1 maxValue:999
              apply:^(double v) {
        step[@"times"] = @((NSInteger)v);
        ACSaveScript();
        [self refreshList];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ [self editTap:step]; });
    }];
}

- (void)onTapPickAgain:(UIButton *)sender
{
    NSMutableDictionary *step = _editingStep;

    if (!step) return;
    [self closeEditors];
    _editingStep = nil;

    [self pickPointThen:^(CGPoint p) {
        step[@"x"] = @(p.x);
        step[@"y"] = @(p.y);
        ACMarkOrigin(step);
        ACSaveScript();
        [self refreshList];
        [self setHUD:[NSString stringWithFormat:@"已改为 (%.0f,%.0f)", p.x, p.y]];
    }];
}

- (void)onTapNote:(UIButton *)sender
{
    if (!_editingStep) return;
    [self askNote:_editingStep isFind:NO];
}

#pragma mark 配置文件

static NSString *ACConfigDir(void)
{
    NSString *d = [ACDir() stringByAppendingPathComponent:@"configs"];
    [[NSFileManager defaultManager] createDirectoryAtPath:d
                             withIntermediateDirectories:YES
                                              attributes:nil
                                                   error:NULL];
    return d;
}

static NSString *ACFileStamp(void)
{
    NSDateFormatter *f = [[NSDateFormatter alloc] init];
    f.dateFormat = @"MM-dd HHmmss";
    return [f stringFromDate:[NSDate date]];
}

#pragma mark 导出加密

static const uint8_t kACSecret[32] = {
    0x45, 0x79, 0x53, 0x75, 0x53, 0x61, 0x6E, 0x67,
    0x2D, 0x41, 0x43, 0x2D, 0x32, 0x30, 0x32, 0x36,
    0x2D, 0x39, 0x35, 0x34, 0x36, 0x39, 0x37, 0x36,
    0x35, 0x39, 0x2D, 0x4B, 0x45, 0x59, 0x21, 0x21
};

static void ACRC4(const uint8_t *nonce, const uint8_t *in, size_t n, uint8_t *out)
{
    uint8_t s[256];
    uint8_t k[256];
    int i;
    int j = 0;
    size_t m;

    for (i = 0; i < 256; i++) {
        s[i] = (uint8_t)i;
        k[i] = (uint8_t)(kACSecret[i & 31] ^ nonce[i & 15]);
    }
    for (i = 0; i < 256; i++) {
        uint8_t t;
        j = (j + s[i] + k[i]) & 255;
        t = s[i];
        s[i] = s[j];
        s[j] = t;
    }

    i = 0;
    j = 0;
    for (m = 0; m < n; m++) {
        uint8_t t;
        i = (i + 1) & 255;
        j = (j + s[i]) & 255;
        t = s[i];
        s[i] = s[j];
        s[j] = t;
        out[m] = (uint8_t)(in[m] ^ s[(s[i] + s[j]) & 255]);
    }
}

static uint32_t ACChecksum(const uint8_t *p, size_t n)
{
    uint32_t h = 2166136261u;
    size_t i;

    for (i = 0; i < n; i++) {
        h ^= p[i];
        h *= 16777619u;
    }
    return h;
}

static NSData *ACEncryptData(NSData *plain)
{
    NSMutableData *out;
    NSMutableData *body;
    uint8_t nonce[16];
    uint8_t head[9];
    uint32_t sum;

    if (!plain || plain.length == 0) return nil;

    body = [NSMutableData dataWithLength:plain.length];
    arc4random_buf(nonce, sizeof(nonce));
    ACRC4(nonce, plain.bytes, plain.length, body.mutableBytes);

    sum = ACChecksum(plain.bytes, plain.length);
    memcpy(head, "EYAC1", 5);
    head[5] = (uint8_t)(sum >> 24);
    head[6] = (uint8_t)(sum >> 16);
    head[7] = (uint8_t)(sum >> 8);
    head[8] = (uint8_t)sum;

    out = [NSMutableData dataWithBytes:head length:9];
    [out appendBytes:nonce length:16];
    [out appendData:body];
    return out;
}

static NSData *ACDecryptData(NSData *raw)
{
    const uint8_t *b = raw.bytes;
    size_t n = raw.length;
    size_t clen;
    uint32_t sum;
    NSMutableData *plain;

    if (!b || n < 26) return nil;
    if (memcmp(b, "EYAC1", 5) != 0) return nil;

    sum = ((uint32_t)b[5] << 24) | ((uint32_t)b[6] << 16) |
          ((uint32_t)b[7] << 8) | (uint32_t)b[8];
    clen = n - 25;
    plain = [NSMutableData dataWithLength:clen];
    ACRC4(b + 9, b + 25, clen, plain.mutableBytes);
    if (ACChecksum(plain.bytes, clen) != sum) return nil;
    return plain;
}

static void ACCollectTemplates(NSArray *steps, NSMutableDictionary *out)
{
    if (![steps isKindOfClass:[NSArray class]]) return;

    for (NSDictionary *st in steps) {
        NSString *img;

        if (![st isKindOfClass:[NSDictionary class]]) continue;
        if (![st[@"type"] isEqualToString:@"find"]) continue;

        img = st[@"image"];
        if ([img isKindOfClass:[NSString class]] && img.length > 0 && !out[img]) {
            NSData *d = [NSData dataWithContentsOfFile:
                         [ACDir() stringByAppendingPathComponent:img]];
            if (d) out[img] = d;
        }

        ACCollectTemplates(st[@"ok"], out);
        ACCollectTemplates(st[@"fail"], out);
    }
}

static NSString *ACExportDir(void)
{
    NSString *d = [ACDir() stringByAppendingPathComponent:@"exports"];
    [[NSFileManager defaultManager] createDirectoryAtPath:d
                             withIntermediateDirectories:YES
                                              attributes:nil
                                                   error:NULL];
    return d;
}

/* 文件名里不能有 / 和 \ 这些，统一换掉；太长截断（冒号 iOS 允许，保留） */
static NSString *ACCleanFileName(NSString *s)
{
    NSMutableString *m;

    if (![s isKindOfClass:[NSString class]] || !s.length) return nil;

    m = [NSMutableString stringWithString:s];
    [m replaceOccurrencesOfString:@"/" withString:@"-"
                          options:0 range:NSMakeRange(0, m.length)];
    [m replaceOccurrencesOfString:@"\\" withString:@"-"
                          options:0 range:NSMakeRange(0, m.length)];

    s = [m stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (s.length > 40) s = [s substringToIndex:40];
    return s.length ? s : nil;
}

/* 没填名字就用当前时间：12月15日23:40 */
static NSString *ACDefaultConfigName(void)
{
    NSDateFormatter *f = [[NSDateFormatter alloc] init];

    f.dateFormat = @"MM月dd日HH:mm";
    return [f stringFromDate:[NSDate date]];
}

static NSString *ACWriteExportFileNamed(NSString *name)
{
    NSMutableDictionary *imgs = [NSMutableDictionary dictionary];
    NSArray *script;
    NSDictionary *bundle;
    NSData *plist;
    NSData *blob;
    NSString *p;

    ACSaveScript();
    script = [NSArray arrayWithContentsOfFile:ACScriptPath()];
    if (![script isKindOfClass:[NSArray class]]) script = @[];

    ACCollectTemplates(script, imgs);

    bundle = @{@"app": @"Ey苏桑连点器",
               @"ver": kACVersion,
               @"time": @([[NSDate date] timeIntervalSince1970]),
               @"script": script,
               @"images": imgs};

    plist = [NSPropertyListSerialization dataWithPropertyList:bundle
                                                       format:NSPropertyListBinaryFormat_v1_0
                                                      options:0
                                                        error:NULL];
    blob = ACEncryptData(plist);
    if (!blob) return nil;

    {
        NSString *base = ACCleanFileName(name);

        if (!base) base = ACDefaultConfigName();

        p = [ACExportDir() stringByAppendingPathComponent:
             [NSString stringWithFormat:@"Ey苏桑连点器 %@.eyac", base]];
    }

    if (![blob writeToFile:p atomically:YES]) return nil;
    return p;
}


static NSData *ACDecryptLoose(NSData *raw)
{
    const uint8_t *b = raw.bytes;
    size_t n = raw.length;
    size_t clen;
    NSMutableData *plain;

    if (!b || n < 26) return nil;
    if (memcmp(b, "EYAC1", 5) != 0) return nil;

    clen = n - 25;
    plain = [NSMutableData dataWithLength:clen];
    ACRC4(b + 9, b + 25, clen, plain.mutableBytes);
    return plain.length ? plain : nil;
}

static NSArray *ACStepsFromPlist(id plist, NSDictionary **imgsOut)
{
    NSArray *steps = nil;

    if (imgsOut) *imgsOut = nil;

    if ([plist isKindOfClass:[NSDictionary class]]) {
        id s = ((NSDictionary *)plist)[@"script"];
        id im;

        if (![s isKindOfClass:[NSArray class]]) s = ((NSDictionary *)plist)[@"steps"];
        if ([s isKindOfClass:[NSArray class]]) steps = s;

        im = ((NSDictionary *)plist)[@"images"];
        if (imgsOut && [im isKindOfClass:[NSDictionary class]]) *imgsOut = im;
    } else if ([plist isKindOfClass:[NSArray class]]) {
        steps = plist;
    }
    return steps;
}

static BOOL ACApplySteps(NSArray *steps, NSDictionary *imgs, NSString **why)
{
    NSData *sp;

    if (![steps isKindOfClass:[NSArray class]]) {
        if (why) *why = @"包里没有脚本步骤";
        return NO;
    }

    if ([imgs isKindOfClass:[NSDictionary class]]) {
        for (NSString *name in imgs) {
            NSData *d = imgs[name];

            if (![name isKindOfClass:[NSString class]] || name.length == 0) continue;
            if (![d isKindOfClass:[NSData class]] || d.length == 0) continue;
            [d writeToFile:[ACDir() stringByAppendingPathComponent:name] atomically:YES];
        }
    }

    sp = [NSPropertyListSerialization dataWithPropertyList:steps
                                                    format:NSPropertyListBinaryFormat_v1_0
                                                   options:0
                                                     error:NULL];
    if (!sp || ![sp writeToFile:ACScriptPath() atomically:YES]) {
        if (why) *why = @"写入脚本失败，检查存储空间";
        return NO;
    }

    gScript = nil;
    gEditTarget = nil;
    gEditTargetName = nil;
    ACLoadScript();

    if (!gScript) {
        if (why) *why = @"脚本读回失败";
        return NO;
    }
    return YES;
}

static BOOL ACInstallExportDataWhy(NSData *raw, NSString **why)
{
    NSData *plain;
    id plist = nil;
    NSDictionary *imgs = nil;
    NSArray *steps;
    BOOL magic;

    if (![raw isKindOfClass:[NSData class]] || raw.length == 0) {
        if (why) *why = @"文件是空的";
        return NO;
    }

    magic = (raw.length >= 26 && memcmp(raw.bytes, "EYAC1", 5) == 0);

    if (magic) {
        plain = ACDecryptData(raw);
        if (!plain) plain = ACDecryptLoose(raw);
        if (!plain) {
            if (why) *why = @"文件损坏，解不开";
            return NO;
        }
    } else {
        plain = raw;
    }

    plist = [NSPropertyListSerialization propertyListWithData:plain
                                                      options:NSPropertyListMutableContainers
                                                       format:NULL
                                                        error:NULL];
    if (!plist) {
        @try {
            plist = [NSJSONSerialization JSONObjectWithData:plain
                                                    options:NSJSONReadingMutableContainers
                                                      error:NULL];
        } @catch (NSException *e) {
            plist = nil;
        }
    }

    if (!plist) {
        if (why) *why = (magic ? @"文件内容不完整，可能被聊天软件改过"
                               : @"不是有效的加密脚本");
        return NO;
    }

    steps = ACStepsFromPlist(plist, &imgs);
    return ACApplySteps(steps, imgs, why);
}

static BOOL ACInstallExportData(NSData *raw)
{
    return ACInstallExportDataWhy(raw, NULL);
}

static BOOL ACLoadExportFile(NSString *path)
{
    NSData *raw = [NSData dataWithContentsOfFile:path];

    if (!raw) return NO;
    return ACInstallExportData(raw);
}

static void ACScanConfigDir(NSString *dir, NSString *ext,
                            NSInteger kind, NSMutableArray *out)
{
    NSFileManager *fm = [NSFileManager defaultManager];

    for (NSString *f in [fm contentsOfDirectoryAtPath:dir error:NULL]) {
        NSString *p;
        NSDictionary *attr;

        if (![[f pathExtension] isEqualToString:ext]) continue;
        p = [dir stringByAppendingPathComponent:f];
        attr = [fm attributesOfItemAtPath:p error:NULL];

        [out addObject:@{@"path": p,
                         @"name": [f stringByDeletingPathExtension],
                         @"kind": @(kind),
                         @"time": attr[NSFileModificationDate] ?: [NSDate date]}];
    }
}

static NSArray *ACListConfigs(void)
{
    NSMutableArray *out = [NSMutableArray array];

    ACScanConfigDir(ACConfigDir(), @"plist", 0, out);
    ACScanConfigDir(ACExportDir(), @"eyac", 1, out);

    [out sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [b[@"time"] compare:a[@"time"]];
    }];
    return out;
}

static NSString *ACSaveConfigFile(void)
{
    NSString *name = [NSString stringWithFormat:@"配置 %@", ACFileStamp()];
    NSString *p = [ACConfigDir() stringByAppendingPathComponent:[name stringByAppendingPathExtension:@"plist"]];

    ACSaveScript();
    if (![[NSFileManager defaultManager] copyItemAtPath:ACScriptPath() toPath:p error:NULL]) {
        return nil;
    }
    return p;
}

static BOOL ACLoadConfigFile(NSString *path)
{
    NSData *d;

    if ([[path pathExtension] isEqualToString:@"eyac"]) {
        return ACLoadExportFile(path);
    }

    d = [NSData dataWithContentsOfFile:path];
    if (!d) return NO;
    if (![d writeToFile:ACScriptPath() atomically:YES]) return NO;

    gScript = nil;
    gEditTarget = nil;
    gEditTargetName = nil;
    ACLoadScript();
    return (gScript != nil);
}

#pragma mark 设置 / 功能弹层

- (void)sheetCloseBtn:(UIView *)card
{
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    UIImage *icon;

    /* 和主面板右上那颗收起重键同一副长相：红实心半透 + 满色红描边 + 白色横杠 */
    b.frame = CGRectMake(card.frame.size.width - 44, 10, 30, 30);
    b.backgroundColor = [[UIColor colorWithRed:0.96 green:0.32 blue:0.30 alpha:1.0] colorWithAlphaComponent:0.50];
    b.layer.cornerRadius = 15;
    b.layer.borderWidth = 1.5;
    b.layer.borderColor = [UIColor colorWithRed:0.96 green:0.32 blue:0.30 alpha:1.0].CGColor;
    b.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin;
    ACInnerGlow(b, [UIColor colorWithRed:0.96 green:0.32 blue:0.30 alpha:1.0], 15.0);

    icon = ACSymW(@"minus", 14.0, UIImageSymbolWeightSemibold);
    if (icon) {
        [b setImage:[icon imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate]
           forState:UIControlStateNormal];
        b.tintColor = [UIColor colorWithWhite:1.0 alpha:0.97];
    } else {
        [b setTitle:@"−" forState:UIControlStateNormal];
        [b setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.97] forState:UIControlStateNormal];
        b.titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    }

    [b addTarget:self action:@selector(onCloseSheetBtn:) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:b];
    [card bringSubviewToFront:b];
}

- (CGPoint)sheetCenterForSize:(CGSize)sz
{
    CGRect sb = ACScreenBounds();
    CGPoint c = CGPointMake(sb.size.width / 2.0, sb.size.height / 2.0);

    if (_panel && !_panel.hidden && _panel.alpha > 0.01) {
        CGRect pr = _panel.bounds;

        if (self.window) pr = [_panel convertRect:pr toView:self.window];
        if (pr.size.width > 40 && pr.size.height > 40) {
            c = CGPointMake(CGRectGetMidX(pr), CGRectGetMidY(pr));
        }
    }

    c.x = MAX(sz.width / 2.0 + 8.0, MIN(sb.size.width - sz.width / 2.0 - 8.0, c.x));
    c.y = MAX(sz.height / 2.0 + 30.0, MIN(sb.size.height - sz.height / 2.0 - 22.0, c.y));

    return c;
}

#pragma mark 统一窗口头（标题 + 铅笔 + 关闭 + 调整）

- (void)acDressCard:(UIView *)card title:(NSString *)title headerH:(CGFloat)hh
{
    CGFloat w, by;
    CGFloat pad = 14.0, d = 22.0, gap = 8.0;
    BOOL tiny = NO;
    UILabel *l;
    UIView *ln;
    UIButton *cl, *rz;

    if (!card) return;
    if ([card viewWithTag:7841]) return;
    w = card.frame.size.width;
    if (w < 40.0) w = 320.0;
    if (hh < 34.0) hh = 34.0;

    /* 小窗口（宽 < 190）自动收紧头：边距 8、键 17、标题 10.5
     * 但标题 / 调整键 / 关闭键 / 横线，四件套一个都不少 */
    tiny = (w < 190.0);
    pad = tiny ? 8.0 : 14.0;
    d = tiny ? 17.0 : 22.0;
    gap = tiny ? 4.0 : 8.0;
    by = (hh - d) / 2.0;

    /* 左上标题：靠左，长了自动缩字 */
    l = [self label:(title.length ? title : @"窗口") size:(tiny ? 10.5 : 14.0)
              color:[UIColor whiteColor] bold:YES];
    l.frame = CGRectMake(tiny ? pad : 16.0, by,
                         MAX(tiny ? 22.0 : 60.0,
                             w - (tiny ? (pad * 2.0 + d * 2.0 + gap + 4.0) : 108.0)),
                         d);
    l.tag = 7841;
    l.adjustsFontSizeToFitWidth = YES;
    l.minimumScaleFactor = 0.62;
    l.lineBreakMode = NSLineBreakByTruncatingTail;
    [card addSubview:l];

    /* 标题右边默认不挂铅笔图标：所有 320×260 弹窗头部保持干净，
     * 只有动作步骤窗自己调 acPencilFor: 补一枚 */

    /* 标题下的一条细线 */
    ln = [[UIView alloc] initWithFrame:CGRectMake(pad, hh - 1.0, w - pad * 2.0, 1.0)];
    ln.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.30];
    ln.userInteractionEnabled = NO;
    [card addSubview:ln];

    /* 右上关闭键：红圆 */
    cl = [UIButton buttonWithType:UIButtonTypeCustom];
    cl.frame = CGRectMake(w - pad - d, by, d, d);
    cl.backgroundColor = [[UIColor colorWithRed:0.96 green:0.32 blue:0.30 alpha:1.0]
                          colorWithAlphaComponent:0.50];
    cl.layer.cornerRadius = d / 2.0;
    cl.layer.borderWidth = 1.2;
    cl.layer.borderColor = [UIColor colorWithRed:0.96 green:0.32 blue:0.30 alpha:1.0].CGColor;
    ACInnerGlow(cl, [UIColor colorWithRed:0.96 green:0.32 blue:0.30 alpha:1.0], d / 2.0);
    {
        UIImage *ci = ACSymW(@"xmark", (tiny ? 8.5 : 10.0), UIImageSymbolWeightBold);

        if (ci) {
            [cl setImage:[ci imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate]
                forState:UIControlStateNormal];
            cl.tintColor = [UIColor colorWithWhite:1.0 alpha:0.97];
        } else {
            [cl setTitle:@"×" forState:UIControlStateNormal];
            [cl setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.97] forState:UIControlStateNormal];
            cl.titleLabel.font = [UIFont systemFontOfSize:(tiny ? 9.5 : 11.0)
                                                  weight:UIFontWeightBold];
        }
    }
    cl.tag = 7843;
    [cl addTarget:self action:@selector(onCloseSheetBtn:)
 forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:cl];

    /* 关闭键左边：调整大小键，蓝圈包叠方块 */
    rz = [UIButton buttonWithType:UIButtonTypeCustom];
    rz.frame = CGRectMake(w - pad - d - gap - d, by, d, d);
    rz.backgroundColor = [UIColor colorWithRed:0.30 green:0.65 blue:0.96 alpha:0.50];
    rz.layer.cornerRadius = d / 2.0;
    rz.layer.borderWidth = 1.4;
    rz.layer.borderColor = [UIColor colorWithRed:0.42 green:0.74 blue:1.00 alpha:1.0].CGColor;
    ACInnerGlow(rz, [UIColor colorWithRed:0.42 green:0.74 blue:1.00 alpha:1.0], d / 2.0);
    {
        CGFloat bs = tiny ? 10.5 : 13.5;
        UIView *bx = ACStackBoxMark(bs, [UIColor colorWithWhite:1.0 alpha:0.96]);

        bx.frame = CGRectMake((d - bs) / 2.0, (d - bs) / 2.0, bs, bs);
        bx.userInteractionEnabled = NO;
        [rz addSubview:bx];
    }
    rz.tag = 7844;
    [rz addTarget:self action:@selector(acResizeTap:)
 forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:rz];

    /* 上次在这张卡上调过的大小，开窗自动还原（小卡不还原，免得缩出屏） */
    if (!tiny) {
        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
        NSString *k = [NSString stringWithFormat:@"acSheetScale_%@",
                       (title.length ? title : @"窗口")];
        double sc = [ud doubleForKey:k];

        if (sc >= 0.55 && sc <= 1.60 && fabs(sc - 1.0) > 0.001) {
            card.transform = CGAffineTransformMakeScale(sc, sc);
            objc_setAssociatedObject(card, "fscale", @(sc),
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
}

/* 单独补一枚标题铅笔：默认模板不再自动画，谁要谁调（动作步骤窗用） */
- (void)acPencilFor:(UIView *)card
{
    UILabel *l;
    CGFloat w, tw, ty;
    UIView *pm;

    if (!card) return;
    if ([card viewWithTag:7842]) return;
    l = (UILabel *)[card viewWithTag:7841];
    if (![l isKindOfClass:[UILabel class]]) return;
    w = card.frame.size.width;
    if (w < 120.0) w = 320.0;
    ty = l.frame.origin.y + 5.0;
    tw = [l.text sizeWithAttributes:@{NSFontAttributeName: l.font}].width;
    if (tw > w - 108.0) tw = w - 108.0;
    pm = ACPencilMark(15.0, [UIColor colorWithWhite:1.0 alpha:0.42]);
    pm.frame = CGRectMake(16.0 + tw + 3.0, ty,
                          pm.frame.size.width, pm.frame.size.height);
    pm.tag = 7842;
    pm.userInteractionEnabled = NO;
    [card addSubview:pm];
}

/* 新建弹窗的标准入口：拿到的卡已经是 320×260 + 统一头
 * 左边标题和 45° 铅笔，标题下横线，右上调整键 + 关闭键，四角圆角 16 玻璃底
 * 以后新增任何弹窗都走这里，别再各写一套
 */
- (UIView *)acNewCard:(NSString *)title
{
    UIView *root = self.window.rootViewController.view;
    CGRect sb = ACScreenBounds();
    UIView *dim, *card;
    CGFloat w;

    if (!root) return nil;

    w = MIN(sb.size.width - 24.0, kACCardW);

    dim = [[UIView alloc] initWithFrame:sb];
    dim.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.56];
    dim.tag = 9901;
    {
        UITapGestureRecognizer *tg = [[UITapGestureRecognizer alloc]
                                      initWithTarget:self action:@selector(onStackDimTap:)];

        tg.cancelsTouchesInView = NO;
        [dim addGestureRecognizer:tg];
    }
    [root addSubview:dim];

    card = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, kACCardH)];
    card.center = [self sheetCenterForSize:card.frame.size];
    ACGlassify(card, 16);
    card.layer.shadowColor = [UIColor blackColor].CGColor;
    card.layer.shadowOpacity = 0.38;
    card.layer.shadowRadius = 28;
    card.layer.shadowOffset = CGSizeMake(0, 16);
    card.tag = 9902;
    [root addSubview:card];

    if (!_sheetStack) _sheetStack = [NSMutableArray array];
    [_sheetStack addObject:@[dim, card]];

    [self acDressCard:card title:title headerH:kACCardHead];
    [self enableDragResize:card stripHeight:kACCardHead];

    return card;
}

- (void)acResizeTap:(UIButton *)sender
{
    UIView *card = sender.superview;
    UIView *root = self.window.rootViewController.view;
    UIView *mask, *fr, *grip;
    UILabel *tip;
    UIButton *no, *ok;

    if (!card || !root) return;
    if ([root viewWithTag:7901] || [card viewWithTag:7901]) return;

    objc_setAssociatedObject(card, "acRz0", @([self floatScaleOf:card]),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    /* 卡内压暗：盖住所有内容，只留右上两颗键还能点 */
    mask = [[UIView alloc] initWithFrame:card.bounds];
    mask.tag = 7901;
    mask.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.56];
    mask.layer.cornerRadius = card.layer.cornerRadius;
    mask.layer.masksToBounds = YES;
    mask.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [card insertSubview:mask belowSubview:sender];

    /* 蓝虚线框：独立浮层，压在卡片上面才不会被内容盖住 */
    fr = [[UIView alloc] initWithFrame:card.frame];
    fr.tag = 7907;
    fr.backgroundColor = [UIColor clearColor];
    fr.userInteractionEnabled = NO;
    {
        CAShapeLayer *dsh = [CAShapeLayer layer];

        dsh.frame = fr.bounds;
        dsh.path = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(fr.bounds, 0.75, 0.75)
                                                 cornerRadius:MAX(8.0, card.layer.cornerRadius)].CGPath;
        dsh.fillColor = [UIColor clearColor].CGColor;
        dsh.strokeColor = [UIColor colorWithRed:0.30 green:0.65 blue:0.96 alpha:1.0].CGColor;
        dsh.lineWidth = 1.5;
        dsh.lineDashPattern = @[@5.0, @3.5];
        dsh.lineCap = kCALineCapRound;
        [fr.layer addSublayer:dsh];
    }
    [root addSubview:fr];

    /* 四角荧光折角 */
    {
        UIView *cg = [[UIView alloc] initWithFrame:card.frame];
        NSArray *rs = ACCornerRects(card.frame.size.width, card.frame.size.height, 16.0, 0.0, 1.9);
        NSInteger i;

        cg.tag = 7902;
        cg.backgroundColor = [UIColor clearColor];
        cg.userInteractionEnabled = NO;
        for (i = 0; i < 8; i++) {
            UIView *bar = [[UIView alloc] initWithFrame:[(NSValue *)rs[(NSUInteger)i] CGRectValue]];

            bar.tag = 7830 + i;
            bar.backgroundColor = [UIColor colorWithRed:0.93 green:0.99 blue:1.00 alpha:1.0];
            bar.layer.cornerRadius = 0.95;
            bar.layer.shadowColor = [UIColor colorWithRed:0.35 green:0.78 blue:1.00 alpha:1.0].CGColor;
            bar.layer.shadowOpacity = 1.0;
            bar.layer.shadowRadius = 6.0;
            bar.layer.shadowOffset = CGSizeZero;
            [cg addSubview:bar];
        }
        [root addSubview:cg];
    }

    /* 右下角把手 */
    grip = [[UIView alloc] initWithFrame:CGRectMake(card.frame.origin.x + card.frame.size.width - 26.0,
                                                    card.frame.origin.y + card.frame.size.height - 26.0,
                                                    52.0, 52.0)];
    grip.tag = 7903;
    grip.backgroundColor = [UIColor clearColor];
    grip.userInteractionEnabled = YES;
    {
        UIPanGestureRecognizer *pg = [[UIPanGestureRecognizer alloc]
                                      initWithTarget:self action:@selector(acRzPan:)];
        [grip addGestureRecognizer:pg];
        objc_setAssociatedObject(grip, "acRzCard", card, OBJC_ASSOCIATION_ASSIGN);
    }
    [root addSubview:grip];

    /* 卡片上方提示条 */
    tip = [[UILabel alloc] initWithFrame:CGRectMake(card.frame.origin.x,
                                                    MAX(24.0, card.frame.origin.y - 30.0),
                                                    card.frame.size.width, 22.0)];
    tip.tag = 7906;
    tip.text = @"拖动右下角调整大小";
    tip.textAlignment = NSTextAlignmentCenter;
    tip.font = [UIFont systemFontOfSize:9.5 weight:UIFontWeightSemibold];
    tip.adjustsFontSizeToFitWidth = YES;
    tip.minimumScaleFactor = 0.80;
    tip.textColor = [UIColor colorWithRed:0.62 green:0.86 blue:1.00 alpha:1.0];
    tip.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.58];
    tip.layer.cornerRadius = 11.0;
    tip.layer.masksToBounds = YES;
    tip.userInteractionEnabled = NO;
    [root addSubview:tip];

    /* 取消 / 确认 */
    no = [UIButton buttonWithType:UIButtonTypeCustom];
    no.tag = 7904;
    no.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.14];
    no.layer.cornerRadius = 13.0;
    no.layer.borderWidth = 1.0;
    no.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.34].CGColor;
    no.titleLabel.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightSemibold];
    [no setTitle:@"取消" forState:UIControlStateNormal];
    [no setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.92] forState:UIControlStateNormal];
    [no addTarget:self action:@selector(acRzCancel:)
 forControlEvents:UIControlEventTouchUpInside];
    [root addSubview:no];

    ok = [UIButton buttonWithType:UIButtonTypeCustom];
    ok.tag = 7905;
    ok.backgroundColor = [UIColor colorWithRed:0.30 green:0.65 blue:0.96 alpha:0.92];
    ok.layer.cornerRadius = 13.0;
    ok.layer.borderWidth = 1.0;
    ok.layer.borderColor = [UIColor colorWithRed:0.55 green:0.83 blue:1.00 alpha:0.55].CGColor;
    ok.titleLabel.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightSemibold];
    [ok setTitle:@"确认" forState:UIControlStateNormal];
    [ok setTitleColor:[UIColor colorWithWhite:1.0 alpha:1.0] forState:UIControlStateNormal];
    [ok addTarget:self action:@selector(acRzOK:)
 forControlEvents:UIControlEventTouchUpInside];
    [root addSubview:ok];

    [self acRzLayout];
}

- (void)acRzLayout
{
    UIView *root = self.window.rootViewController.view;
    UIView *fr, *cg, *tip, *grip;
    UIButton *no, *ok;
    UIView *card = nil;
    CGRect f;
    CGFloat gx, cy, bw;
    NSArray *rs;
    NSInteger i;

    for (UIView *v in root.subviews) {
        if ([v viewWithTag:7901]) { card = v; break; }
    }
    if (!card) return;
    f = card.frame;

    fr = [root viewWithTag:7907];
    if (fr) {
        fr.frame = f;
        {
            CAShapeLayer *dsh = (CAShapeLayer *)fr.layer.sublayers.firstObject;

            if ([dsh isKindOfClass:[CAShapeLayer class]]) {
                dsh.frame = fr.bounds;
                dsh.path = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(fr.bounds, 0.75, 0.75)
                                                         cornerRadius:MAX(8.0, card.layer.cornerRadius)].CGPath;
            }
        }
    }

    cg = [root viewWithTag:7902];
    if (cg) {
        cg.frame = f;
        rs = ACCornerRects(f.size.width, f.size.height, 16.0, 0.0, 1.9);
        for (i = 0; i < 8; i++) {
            UIView *bar = [cg viewWithTag:7830 + i];

            if (bar) bar.frame = [(NSValue *)rs[(NSUInteger)i] CGRectValue];
        }
    }

    grip = [root viewWithTag:7903];
    if (grip) {
        grip.frame = CGRectMake(f.origin.x + f.size.width - 26.0,
                                f.origin.y + f.size.height - 26.0, 52.0, 52.0);
    }

    tip = [root viewWithTag:7906];
    if (tip) {
        /* 卡比提示条窄时让它居中溢出一点，别把字挤没 */
        CGFloat tw = MAX(f.size.width, 132.0);

        tip.frame = CGRectMake(f.origin.x + (f.size.width - tw) / 2.0,
                               MAX(20.0, f.origin.y - 30.0), tw, 22.0);
    }

    no = (UIButton *)[root viewWithTag:7904];
    ok = (UIButton *)[root viewWithTag:7905];
    /* 小窗口（100 宽这种）两颗键跟着卡宽走，别溢出到卡外 */
    bw = MIN(132.0, MAX(96.0, f.size.width));
    gx = f.origin.x + (f.size.width - bw) / 2.0;
    cy = f.origin.y + f.size.height + 8.0;
    if (cy + 26.0 > ACScreenBounds().size.height - 8.0) {
        cy = f.origin.y + f.size.height - 34.0;
    }
    if (no) no.frame = CGRectMake(gx, cy, (bw - 6.0) / 2.0, 26.0);
    if (ok) ok.frame = CGRectMake(gx + (bw - 6.0) / 2.0 + 6.0, cy, (bw - 6.0) / 2.0, 26.0);
}

- (void)acRzPan:(UIPanGestureRecognizer *)g
{
    UIView *grip = g.view;
    UIView *card = objc_getAssociatedObject(grip, "acRzCard");
    NSNumber *n0;
    CGFloat s0, base, sc;
    CGPoint t;

    if (!card) return;
    n0 = objc_getAssociatedObject(card, "acRz0");
    s0 = n0 ? n0.doubleValue : 1.0;
    t = [g translationInView:grip.superview];
    base = MAX(140.0, card.bounds.size.width);
    sc = s0 * (1.0 + (t.x + t.y) / (base * 1.5));
    sc = MAX(0.55, MIN(1.60, sc));
    card.transform = CGAffineTransformMakeScale(sc, sc);
    objc_setAssociatedObject(card, "fscale", @(sc), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [self acRzLayout];
}

- (void)acRzFinish:(BOOL)save
{
    UIView *root = self.window.rootViewController.view;
    UIView *card = nil;
    NSInteger tags[6] = {7901, 7902, 7903, 7904, 7905, 7906};
    NSInteger i;

    for (UIView *v in root.subviews) {
        if ([v viewWithTag:7901]) { card = v; break; }
    }
    if (!card && [root viewWithTag:7901]) {
        card = [root viewWithTag:7901].superview;
    }
    if (card && !save) {
        NSNumber *n0 = objc_getAssociatedObject(card, "acRz0");
        CGFloat s0 = n0 ? n0.doubleValue : 1.0;

        card.transform = CGAffineTransformMakeScale(s0, s0);
        objc_setAssociatedObject(card, "fscale", @(s0), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (card && save) {
        /* 记住这张卡这次的缩放：按标题记，下次开同一个窗还这么大小 */
        UILabel *t = (UILabel *)[card viewWithTag:7841];

        if ([t isKindOfClass:[UILabel class]] && t.text.length) {
            NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
            NSString *k = [NSString stringWithFormat:@"acSheetScale_%@", t.text];

            [ud setDouble:[self floatScaleOf:card] forKey:k];
            [ud synchronize];
        }
    }
    if (card) {
        UIView *m = [card viewWithTag:7901];

        if (m) [m removeFromSuperview];
    }
    for (i = 0; i < 6; i++) {
        [[root viewWithTag:tags[i]] removeFromSuperview];
    }
    [[root viewWithTag:7907] removeFromSuperview];
}

- (void)acRzOK:(UIButton *)sender
{
    [self acRzFinish:YES];
}

- (void)acRzCancel:(UIButton *)sender
{
    [self acRzFinish:NO];
}

- (UIView *)sheetCard:(NSString *)title height:(CGFloat)height
{
    return [self sheetCard:title height:height stacked:NO];
}

- (UIView *)subSheetCard:(NSString *)title height:(CGFloat)height
{
    return [self sheetCard:title height:height stacked:YES];
}

- (UIView *)sheetCard:(NSString *)title height:(CGFloat)height stacked:(BOOL)stacked
{
    /* 不给高度就按新建弹窗默认规格：320×260 */
    if (height <= 0.0) height = kACCardH;
    return [self sheetCard:title width:0.0 height:height stacked:stacked barH:49.5];
}

- (UIView *)sheetCard:(NSString *)title width:(CGFloat)width height:(CGFloat)height
              stacked:(BOOL)stacked barH:(CGFloat)barH
{
    UIView *root = self.window.rootViewController.view;
    CGRect sb = ACScreenBounds();
    UIView *dim;
    UIView *card;
    UILabel *t;
    CGFloat w;
    SEL dimSel;

    if (!stacked) [self closeSheets];

    dim = [[UIView alloc] initWithFrame:sb];
    dim.backgroundColor = [UIColor colorWithWhite:0.0 alpha:(stacked ? 0.34 : 0.56)];
    dim.tag = stacked ? 9903 : 9901;
    dimSel = @selector(onStackDimTap:);
    {
        UITapGestureRecognizer *t = [[UITapGestureRecognizer alloc] initWithTarget:self
                                                                           action:dimSel];
        t.cancelsTouchesInView = NO;
        [dim addGestureRecognizer:t];
    }
    [root addSubview:dim];

    w = MIN(sb.size.width - 24.0, 320.0);
    if (width > 0.0) w = MIN(w, MIN(sb.size.width - 20.0, width));
    card = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, height)];
    card.center = [self sheetCenterForSize:card.frame.size];
    ACGlassify(card, 22);
    card.layer.shadowColor = [UIColor blackColor].CGColor;
    card.layer.shadowOpacity = 0.38;
    card.layer.shadowRadius = 28;
    card.layer.shadowOffset = CGSizeMake(0, 16);
    card.tag = (stacked ? 9904 : 9902);
    [root addSubview:card];

    if (!_sheetStack) _sheetStack = [NSMutableArray array];
    [_sheetStack addObject:@[dim, card]];

    (void)t;

    /* 和识图卡同一套头：左标题 + 铅笔，右调整键 + 关闭键 */
    [self acDressCard:card title:title headerH:barH];

    [self enableDragResize:card stripHeight:barH];

    return card;
}

- (CGFloat)floatScaleOf:(UIView *)card
{
    NSNumber *v = objc_getAssociatedObject(card, "fscale");

    return v ? v.doubleValue : 1.0;
}

- (void)onFloatPan:(UIPanGestureRecognizer *)g
{
    UIView *strip = g.view;
    UIView *card = objc_getAssociatedObject(strip, "card");
    CGRect sb = ACScreenBounds();
    CGFloat sc;
    CGPoint t;

    if (!card) return;

    sc = [self floatScaleOf:card];
    t = [g translationInView:card.superview];

    if (g.state == UIGestureRecognizerStateBegan) {
        objc_setAssociatedObject(strip, "c0", [NSValue valueWithCGPoint:card.center],
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }

    if (g.state == UIGestureRecognizerStateChanged) {
        NSValue *v = objc_getAssociatedObject(strip, "c0");
        CGPoint c0 = v ? [v CGPointValue] : card.center;

        card.center = CGPointMake(c0.x + t.x, c0.y + t.y);
        return;
    }

    {
        CGFloat hw = card.bounds.size.width * sc / 2.0;
        CGFloat hh = card.bounds.size.height * sc / 2.0;
        CGPoint c = card.center;
        CGFloat minX = hw - 80.0, maxX = sb.size.width - hw + 80.0;
        CGFloat minY = hh - 80.0, maxY = sb.size.height - hh + 80.0;

        if (minX > maxX) minX = maxX = sb.size.width / 2.0;
        if (minY > maxY) minY = maxY = sb.size.height / 2.0;

        c.x = MAX(minX, MIN(maxX, c.x));
        c.y = MAX(minY, MIN(maxY, c.y));
        card.center = c;
    }
}

- (void)onFloatPinch:(UIPinchGestureRecognizer *)g
{
    UIView *card = g.view;
    CGFloat base, ns;

    if (!card) return;

    if (g.state == UIGestureRecognizerStateBegan) {
        objc_setAssociatedObject(card, "f0", @([self floatScaleOf:card]),
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    if (g.state != UIGestureRecognizerStateChanged) return;

    {
        NSNumber *v = objc_getAssociatedObject(card, "f0");
        base = v ? v.doubleValue : 1.0;
    }

    ns = MAX(0.55, MIN(1.60, base * g.scale));
    card.transform = CGAffineTransformMakeScale(ns, ns);
    objc_setAssociatedObject(card, "fscale", @(ns), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

- (void)enableDragResize:(UIView *)card stripHeight:(CGFloat)sh
{
    UIView *strip;
    UIPanGestureRecognizer *pan;
    UIPinchGestureRecognizer *pinch;

    if (!card) return;

    strip = [[UIView alloc] initWithFrame:CGRectMake(0, 0, card.bounds.size.width, sh)];
    strip.backgroundColor = [UIColor clearColor];
    strip.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [card insertSubview:strip atIndex:0];
    objc_setAssociatedObject(strip, "card", card, OBJC_ASSOCIATION_ASSIGN);

    pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onFloatPan:)];
    pan.cancelsTouchesInView = NO;
    [strip addGestureRecognizer:pan];

    pinch = [[UIPinchGestureRecognizer alloc] initWithTarget:self action:@selector(onFloatPinch:)];
    pinch.cancelsTouchesInView = NO;
    [card addGestureRecognizer:pinch];
}

- (void)closeSheetsFrom:(NSInteger)idx
{
    NSInteger i;

    if (!_sheetStack) {

        UIView *root = self.window.rootViewController.view;

        for (UIView *v in [root.subviews copy]) {
            if (v.tag == 9901 || v.tag == 9902 || v.tag == 9903 || v.tag == 9904) {
                [v removeFromSuperview];
            }
        }
        return;
    }

    if (idx < 0) idx = 0;

    for (i = (NSInteger)_sheetStack.count - 1; i >= idx; i--) {
        NSArray *pair = _sheetStack[(NSUInteger)i];

        if (pair.count == 2) {

            [pair[0] removeFromSuperview];
            [pair[1] removeFromSuperview];
        }
    }

    while ((NSInteger)_sheetStack.count > idx) {
        [_sheetStack removeLastObject];
    }
}

- (void)closeSheets
{
    [self closeSheetsFrom:0];
}

- (void)closeTopSheet
{
    NSInteger n = _sheetStack ? (NSInteger)_sheetStack.count : 0;

    if (n <= 0) {
        [self closeSheetsFrom:0];
        return;
    }

    [self closeSheetsFrom:n - 1];
}

- (NSInteger)sheetIndexOfDim:(UIView *)dim
{
    NSInteger i;

    if (!dim || !_sheetStack) return 0;

    for (i = 0; i < (NSInteger)_sheetStack.count; i++) {
        NSArray *pair = _sheetStack[(NSUInteger)i];

        if (pair.count == 2 && pair[0] == dim) return i;
    }

    return 0;
}

/* 按住老窗口拖走：只改中心点，位置不存，下次打开还是居中 */
- (void)onOldCardPan:(UIPanGestureRecognizer *)g
{
    UIView *card = g.view;
    UIView *root = card.superview;
    CGPoint d, c;
    CGFloat hw, hh, keep = 44.0;

    if (!card || !root) return;
    if (g.state != UIGestureRecognizerStateBegan &&
        g.state != UIGestureRecognizerStateChanged) return;

    d = [g translationInView:root];
    [g setTranslation:CGPointZero inView:root];

    c = card.center;
    c.x += d.x;
    c.y += d.y;

    hw = card.bounds.size.width / 2.0;
    hh = card.bounds.size.height / 2.0;

    /* 别让整张卡被拖出屏幕，至少留一条边能抓回来 */
    c.x = MAX(keep - hw, MIN(root.bounds.size.width - keep + hw, c.x));
    c.y = MAX(keep - hh, MIN(root.bounds.size.height - keep + hh, c.y));

    card.center = c;
}

/* 老窗口点暗区的空白处：收掉键盘，然后关掉这一层 */
- (void)onOldDimTap:(UITapGestureRecognizer *)g
{
    UIView *dim = g.view;
    UIView *card = nil;
    NSInteger i;

    /* 框选 / 取点过程中不要乱关 */
    if (gPickTouchMode || _pickingRect) return;

    for (i = 0; i < (NSInteger)_sheetStack.count; i++) {
        NSArray *pair = _sheetStack[i];

        if (pair.count == 2 && (UIView *)pair[0] == dim) {
            card = (UIView *)pair[1];
            break;
        }
    }

    for (UIView *v in card.subviews) {
        if ([v isKindOfClass:[UITextField class]]) [(UITextField *)v resignFirstResponder];
    }

    [self onStackDimTap:g];
}

- (void)onStackDimTap:(UITapGestureRecognizer *)g
{
    NSInteger idx = [self sheetIndexOfDim:(UIView *)g.view];

    if (idx <= 0) {
        [self closeSheets];
        _editingStep = nil;

        if (gEditTarget || gEditTargetName) {
            gEditTarget = nil;
            gEditTargetName = nil;
            [self refreshList];
        }
        return;
    }

    [self closeSheetsFrom:idx];
}

- (void)onSubSheetRow:(UIButton *)sender
{
    void (^blk)(void) = (void (^)(void))objc_getAssociatedObject(sender, "blk");
    NSInteger idx = [self sheetIndexOfCard:sender];
    NSInteger top = _sheetStack ? (NSInteger)_sheetStack.count - 1 : -1;

    if (blk) blk();

    if (!blk && idx >= 0) {
        if (idx == top) {
            [self closeSheetsFrom:idx];
        }
    }
}

- (NSInteger)sheetIndexOfCard:(UIView *)v
{
    NSInteger i;

    if (!v || !_sheetStack) return -1;

    for (i = 0; i < (NSInteger)_sheetStack.count; i++) {
        NSArray *pair = _sheetStack[(NSUInteger)i];

        if (pair.count == 2 && [v isDescendantOfView:pair[1]]) return i;
    }

    return -1;
}

- (void)onSheetRow:(UIButton *)sender
{
    void (^blk)(void) = (void (^)(void))objc_getAssociatedObject(sender, "blk");
    [self closeSheets];
    if (blk) blk();
}

- (CGFloat)sheetRow:(UIView *)card y:(CGFloat)y width:(CGFloat)w
              title:(NSString *)title sub:(NSString *)sub
              color:(UIColor *)color block:(void (^)(void))block
{
    return [self rowIn:card y:y width:w title:title sub:sub color:color
                   block:block sub2:NO compact:NO];
}

- (CGFloat)subSheetRow:(UIView *)card y:(CGFloat)y width:(CGFloat)w
                 title:(NSString *)title sub:(NSString *)sub
                 color:(UIColor *)color block:(void (^)(void))block
{
    return [self rowIn:card y:y width:w title:title sub:sub color:color
                   block:block sub2:YES compact:NO];
}

- (CGFloat)compactSubRow:(UIView *)card y:(CGFloat)y width:(CGFloat)w
                   title:(NSString *)title sub:(NSString *)sub
                   color:(UIColor *)color block:(void (^)(void))block
{
    return [self rowIn:card y:y width:w title:title sub:sub color:color
                   block:block sub2:YES compact:YES];
}

- (CGFloat)rowIn:(UIView *)card y:(CGFloat)y width:(CGFloat)w
           title:(NSString *)title sub:(NSString *)sub
           color:(UIColor *)color block:(void (^)(void))block
             sub2:(BOOL)isSub compact:(BOOL)compact
{
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];

    b.frame = CGRectMake(12, y, w - 24, compact ? 38.0 : (sub.length ? 56 : 46));
    b.backgroundColor = color ? color : [UIColor colorWithWhite:1.0 alpha:0.045];
    b.layer.cornerRadius = (compact ? 12.0 : 14.0);
    b.layer.borderWidth = 1.0;
    b.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.05].CGColor;
    [b addTarget:self
          action:(isSub ? @selector(onSubSheetRow:) : @selector(onSheetRow:))
 forControlEvents:UIControlEventTouchUpInside];
    if (block) objc_setAssociatedObject(b, "blk", block, OBJC_ASSOCIATION_COPY_NONATOMIC);

    if (sub.length) {
        UILabel *l1 = [self label:title size:(compact ? 13.0 : 14.5)
                             color:[UIColor whiteColor] bold:YES];
        UILabel *l2 = [self label:sub size:(compact ? 9.0 : 11.0)
                             color:[UIColor colorWithWhite:1.0 alpha:(compact ? 0.62 : 0.42)]
                              bold:NO];

        l1.frame = (compact ? CGRectMake(14, 4, w - 54, 18)
                            : CGRectMake(14, 9, w - 52, 20));
        l1.userInteractionEnabled = NO;
        [b addSubview:l1];

        l2.frame = (compact ? CGRectMake(14, 21, w - 54, 13)
                            : CGRectMake(14, 30, w - 52, 16));
        l2.userInteractionEnabled = NO;
        [b addSubview:l2];
    } else {
        [b setTitle:title forState:UIControlStateNormal];
        [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        b.titleLabel.font = [UIFont systemFontOfSize:(compact ? 13.0 : 14.0)
                                              weight:UIFontWeightMedium];
    }

    [card addSubview:b];
    return y + b.frame.size.height + 8;
}

- (void)openAuthor
{
    NSURL *u = [NSURL URLWithString:@"https://qm.qq.com/q/oz1a8J2CwE"];

    ACAllowOpenURLFor(2.0);
    [[UIApplication sharedApplication] openURL:u options:@{} completionHandler:nil];
}

- (CGFloat)setSubRowC:(UIView *)card y:(CGFloat)y width:(CGFloat)w
                title:(NSString *)title sub:(NSString *)sub
                color:(UIColor *)color block:(void (^)(void))block
{
    CGFloat ny = [self setRowC:card y:y width:w title:title sub:sub color:color block:block];
    UIView *last = card.subviews.lastObject;

    if ([last isKindOfClass:[UIControl class]]) {
        UIControl *ctl = (UIControl *)last;

        [ctl removeTarget:self action:@selector(onSheetRow:) forControlEvents:UIControlEventTouchUpInside];
        [ctl addTarget:self action:@selector(onSubSheetRow:) forControlEvents:UIControlEventTouchUpInside];
    }

    return ny;
}

- (void)fitSheetCard:(UIView *)card bottom:(CGFloat)bottom
{
    CGFloat need;
    CGPoint c;
    CGRect f;

    if (!card) return;

    need = bottom + 12.0;
    if (need < 120.0) need = 120.0;

    c = card.center;
    f = card.frame;
    f.size.height = need;
    card.frame = f;
    card.center = c;
}

- (CGFloat)setRowC:(UIView *)card y:(CGFloat)y width:(CGFloat)w
             title:(NSString *)title sub:(NSString *)sub
             color:(UIColor *)color block:(void (^)(void))block
{
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    CGFloat h = sub.length ? 38.0 : 38.0;

    b.frame = CGRectMake(12, y, w - 24, h);
    b.backgroundColor = color ? color : [UIColor colorWithWhite:1.0 alpha:0.05];
    b.layer.cornerRadius = 12;
    b.layer.borderWidth = 1.0;

    b.layer.borderColor = (color ? [color colorWithAlphaComponent:0.75]
                                 : [UIColor colorWithWhite:1.0 alpha:0.05]).CGColor;
    [b addTarget:self action:@selector(onSheetRow:) forControlEvents:UIControlEventTouchUpInside];
    if (block) objc_setAssociatedObject(b, "blk", block, OBJC_ASSOCIATION_COPY_NONATOMIC);

    if (sub.length) {
        UILabel *l1 = [self label:title size:13 color:[UIColor whiteColor] bold:YES];
        UILabel *l2 = [self label:sub size:9
                            color:[UIColor colorWithWhite:1.0 alpha:(color ? 0.80 : 0.45)]
                             bold:NO];

        l1.frame = CGRectMake(14, 4, w - 54, 18);
        l1.userInteractionEnabled = NO;
        [b addSubview:l1];

        l2.frame = CGRectMake(14, 21, w - 54, 13);
        l2.userInteractionEnabled = NO;
        [b addSubview:l2];
    } else {
        [b setTitle:title forState:UIControlStateNormal];
        [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        b.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    }

    [card addSubview:b];
    return y + h + 4;
}

- (CGFloat)switchRowC:(UIView *)host y:(CGFloat)y width:(CGFloat)w
                title:(NSString *)title sub:(NSString *)sub on:(BOOL)on rowTag:(NSInteger)tag
{
    return [self switchRowC:host y:y width:w title:title sub:sub on:on rowTag:tag tapBlock:nil];
}

- (CGFloat)switchRowC:(UIView *)host y:(CGFloat)y width:(CGFloat)w
                title:(NSString *)title sub:(NSString *)sub on:(BOOL)on rowTag:(NSInteger)tag
             tapBlock:(void (^)(void))block
{
    return [self switchRowC:host y:y width:w height:38.0 title:title sub:sub
                          on:on rowTag:tag tapBlock:block];
}

- (CGFloat)switchRowC:(UIView *)host y:(CGFloat)y width:(CGFloat)w height:(CGFloat)h
                title:(NSString *)title sub:(NSString *)sub on:(BOOL)on rowTag:(NSInteger)tag
             tapBlock:(void (^)(void))block
{
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    UILabel *l1, *l2;
    UISwitch *sw;
    /* 紧凑行（34pt）：字缩小一号、间距离收紧；常规行仍是 38pt 的老样子 */
    BOOL tight = (h < 36.0);
    CGFloat t1 = tight ? 12.0 : 12.5;
    CGFloat t2 = tight ? 8.5 : 9.0;
    CGFloat y1 = tight ? 2.0 : 4.0;
    CGFloat y2 = tight ? 18.0 : 21.0;
    CGFloat swS = tight ? 0.69 : 0.80;

    b.frame = CGRectMake(12, y, w - 24, h);
    b.backgroundColor = [ACCyan() colorWithAlphaComponent:0.16];
    b.layer.cornerRadius = 12;
    b.layer.borderWidth = 1.0;
    b.layer.borderColor = [ACCyan() colorWithAlphaComponent:0.45].CGColor;
    b.tag = tag;
    if (block) {
        objc_setAssociatedObject(b, "blk", block, OBJC_ASSOCIATION_COPY_NONATOMIC);
        [b addTarget:self action:@selector(onAdRowTap:) forControlEvents:UIControlEventTouchUpInside];
    } else {
        [b addTarget:self action:@selector(onSwitchRow:) forControlEvents:UIControlEventTouchUpInside];
    }
    [host addSubview:b];

    l1 = [self label:title size:t1 color:[UIColor whiteColor] bold:YES];
    l1.frame = CGRectMake(14, y1, w - 24 - 82, 17);
    l1.userInteractionEnabled = NO;
    [b addSubview:l1];

    l2 = [self label:sub size:t2 color:[UIColor colorWithWhite:1.0 alpha:0.72] bold:NO];
    l2.frame = CGRectMake(14, y2, w - 24 - 82, 13);
    l2.userInteractionEnabled = NO;
    if (block) l2.tag = 307;
    [b addSubview:l2];

    sw = [[UISwitch alloc] initWithFrame:CGRectMake(w - 24 - 60, (h - 31.0) / 2.0, 51, 31)];
    sw.onTintColor = ACGreen();
    sw.on = on;
    sw.tag = 306;
    sw.transform = CGAffineTransformMakeScale(swS, swS);
    /* 白色描边：玻璃底上开关边界更清楚 */
    sw.layer.cornerRadius = 15.5;
    sw.layer.borderWidth = 1.0;
    sw.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.62].CGColor;
    sw.layer.masksToBounds = NO;
    [sw addTarget:self action:@selector(onSwitchRowToggle:) forControlEvents:UIControlEventValueChanged];
    [b addSubview:sw];

    return y + h + (tight ? 2.0 : 4.0);
}

- (void)onAdRowTap:(UIButton *)sender
{
    void (^blk)(void) = (void (^)(void))objc_getAssociatedObject(sender, "blk");

    if (blk) blk();
}

- (void)onSwitchRow:(UIButton *)sender
{
    UISwitch *sw = (UISwitch *)[sender viewWithTag:306];

    if (!sw) return;

    sw.on = !sw.on;
    [self onSwitchRowToggle:sw];
}

- (void)onSwitchRowToggle:(UISwitch *)sw
{
    NSInteger tag = sw.superview.tag;

    if (tag == 404) {
        [self setVolumeKeys:sw.on];
        return;
    }

    if (tag == 403) {
        gScreenGuard = sw.on;
        [[NSUserDefaults standardUserDefaults] setBool:sw.on forKey:@"AC_guard"];

        if (sw.on) {
            [self installRevealGestures];
            [self setHUD:@"长按悬浮球可隐藏，三指双击叫回"];
        } else {
            if (gBallHidden) [self showBallAgain];
            [self setHUD:@"长按隐藏已关闭"];
        }
        return;
    }

    if (tag == 405) {
        if (sw.on && !ACHIDReady()) {
            sw.on = NO;
            gClickMode = 0;
            [[NSUserDefaults standardUserDefaults] setInteger:0 forKey:@"AC_click_mode"];
            [self setHUD:@"这台机器没有这个接口，已保持关闭"];
            return;
        }
        if (sw.on && !ACHIDAllowed()) {
            sw.on = NO;
            gClickMode = 0;
            [[NSUserDefaults standardUserDefaults] setInteger:0 forKey:@"AC_click_mode"];
            [[NSUserDefaults standardUserDefaults] synchronize];
            [self setHUD:@"当前签名没有系统点击权限（需越狱/巨魔）"];
            return;
        }
        gClickMode = sw.on ? 1 : 0;
        [[NSUserDefaults standardUserDefaults] setInteger:gClickMode forKey:@"AC_click_mode"];
        [[NSUserDefaults standardUserDefaults] synchronize];
        [self setHUD:(gClickMode == 1 ? @"系统点击模式：开（仅越狱有效）" : @"系统点击模式：关（自动回落）")];
        return;
    }

    if (tag == 406) {
        gTapDebug = sw.on;
        [[NSUserDefaults standardUserDefaults] setBool:sw.on forKey:@"AC_tap_debug"];
        [self setHUD:(sw.on ? @"点击调试开：每次点击会报匹配到哪一层" : @"点击调试已关")];
        return;
    }

    if (tag == 407) {
        gAdSkip = sw.on;
        [[NSUserDefaults standardUserDefaults] setBool:gAdSkip forKey:@"AC_ad_skip"];
        [[NSUserDefaults standardUserDefaults] synchronize];

        ACAdSkipApply();

        if (gAdSkip && !gAdOrigSetRate) {
            sw.on = NO;
            gAdSkip = NO;
            [[NSUserDefaults standardUserDefaults] setBool:NO forKey:@"AC_ad_skip"];
            [self setHUD:@"这个包里没有 AVPlayer，开不了"];
            return;
        }

        [self setHUD:(gAdSkip ? @"广告加速：开（视频 8 倍速）" : @"广告加速：关（恢复正常播放）")];
        return;
    }

    gBlockBrowserJump = sw.on;
    [[NSUserDefaults standardUserDefaults] setBool:sw.on forKey:@"AC_block_url"];
    [self setHUD:(sw.on ? @"已拦截浏览器跳转" : @"已放行浏览器跳转")];
}

- (void)showTapTestResult:(CGPoint)p
{
    UIView *card;
    UIButton *done;
    CGFloat w, y;
    NSArray *lines;

    card = [self acOldSheet:@"点击测试结果" height:204 stacked:YES];
    if (!card) return;

    w = card.bounds.size.width;
    y = 62.0;

    lines = @[
        [NSString stringWithFormat:@"注入坐标 %.0f, %.0f", p.x, p.y],
        [NSString stringWithFormat:@"HID 通道：%@", ACHIDReady() ? @"可用" : @"不可用"],
        [NSString stringWithFormat:@"匹配视图：%@", gTapLastHit ? gTapLastHit : @"（没跑到）"],
        [NSString stringWithFormat:@"实际通道：%@", gTapLastInfo ? gTapLastInfo : @"（没有回执）"]
    ];

    for (NSString *t in lines) {
        UILabel *l = [self label:t size:11.0
                            color:[UIColor colorWithWhite:1.0 alpha:0.86] bold:NO];
        BOOL last = (t == lines.lastObject);

        l.numberOfLines = last ? 2 : 1;
        l.frame = CGRectMake(16, y, w - 32, last ? 30 : 20);
        l.lineBreakMode = last ? NSLineBreakByCharWrapping : NSLineBreakByTruncatingMiddle;
        [card addSubview:l];
        y += last ? 34.0 : 22.0;
    }

    done = [UIButton buttonWithType:UIButtonTypeCustom];
    done.frame = CGRectMake(0, 148, w, 56);
    [done setTitle:@"完成" forState:UIControlStateNormal];
    [done setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    done.titleLabel.font = [UIFont systemFontOfSize:15.5 weight:UIFontWeightMedium];
    done.backgroundColor = [UIColor clearColor];
    [done addTarget:self action:@selector(closeTopSheet) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:done];
}

- (void)onTapPick:(UITapGestureRecognizer *)g
{
    CGPoint p;

    if (!g) return;

    p = [g locationInView:nil];

    if (gTapPickView) {
        [gTapPickView removeFromSuperview];
        gTapPickView = nil;
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(350 * NSEC_PER_MSEC)),
                   dispatch_get_main_queue(), ^{
        ACInjectTapAsync(p, 40, ^{
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(500 * NSEC_PER_MSEC)),
                           dispatch_get_main_queue(), ^{
                [self showTapTestResult:p];
            });
        });
    });
}

- (void)onSettings
{
    UIView *card, *info;
    UIScrollView *sv;
    UILabel *t, *d, *v;
    CAGradientLayer *g;
    CGFloat w, y, iw, ch;

    card = [self acOldSheet:@"设置" height:380];
    w = card.frame.size.width;
    iw = w - 24;

    sv = [[UIScrollView alloc] initWithFrame:CGRectMake(0, 50, w, 262)];
    sv.backgroundColor = [UIColor clearColor];
    sv.showsVerticalScrollIndicator = YES;
    sv.alwaysBounceVertical = YES;
    sv.contentInset = UIEdgeInsetsMake(6, 0, 6, 0);
    [card addSubview:sv];

    info = [[UIView alloc] initWithFrame:CGRectMake(12, 2, iw, 86)];
    info.backgroundColor = [UIColor clearColor];
    info.layer.cornerRadius = 14;
    info.layer.borderWidth = 1.0;
    info.layer.borderColor = [ACBlue() colorWithAlphaComponent:0.38].CGColor;
    [sv addSubview:info];

    g = [CAGradientLayer layer];
    g.frame = info.bounds;
    g.colors = @[(id)[ACBlue() colorWithAlphaComponent:0.30].CGColor,
                 (id)[ACPurple() colorWithAlphaComponent:0.22].CGColor];
    g.startPoint = CGPointMake(0.0, 0.0);
    g.endPoint = CGPointMake(1.0, 1.0);
    g.cornerRadius = 14;
    [info.layer insertSublayer:g atIndex:0];

    t = [self label:@"欢迎使用" size:13.5 color:[UIColor whiteColor] bold:YES];
    t.textAlignment = NSTextAlignmentCenter;
    t.frame = CGRectMake(0, 9, iw, 18);
    [info addSubview:t];

    d = [self label:@"Ey苏桑连点器 · 免越狱注入版\n识图 / 点击 / 提示 / 等待，识图可挂成功失败分支"
               size:9.5 color:[UIColor colorWithWhite:1.0 alpha:0.70] bold:NO];
    d.numberOfLines = 2;
    d.textAlignment = NSTextAlignmentCenter;
    d.frame = CGRectMake(8, 28, iw - 16, 28);
    [info addSubview:d];

    v = [self label:[NSString stringWithFormat:@"当前版本 v%@", kACVersion]
              size:8.5 color:[UIColor colorWithWhite:1.0 alpha:0.42] bold:NO];
    v.textAlignment = NSTextAlignmentCenter;
    v.frame = CGRectMake(0, 60, iw, 14);
    [info addSubview:v];

    y = 96;

    y = [self setSubRowC:sv y:y width:w
                   title:@"插件功能"
                  sub:@"长按隐藏 · 拦截跳转 · 音量键"
                color:[ACBlue() colorWithAlphaComponent:0.24]
                block:^{ [self onPluginFeatures]; }];

    y = [self setSubRowC:sv y:y width:w
                   title:@"打赏作者"
                  sub:@"请作者喝杯奶茶，微信扫码随意打赏"
                color:[ACGreen() colorWithAlphaComponent:0.24]
                block:^{ [self showReward]; }];

    y = [self setRowC:sv y:y width:w
                title:@"联系作者"
                  sub:@"点击直接跳 QQ，反馈问题"
                color:[ACOrange() colorWithAlphaComponent:0.24]
                block:^{ [self openAuthor]; }];

    y = [self setSubRowC:sv y:y width:w
                   title:@"帮助与更新"
                  sub:@"使用说明 · 更新内容 · 检查新版本"
                color:[ACCyan() colorWithAlphaComponent:0.24]
                block:^{ [self onHelpUpdates]; }];

    ch = y + 2.0;
    if (ch < 262.0) ch = 262.0;
    sv.contentSize = CGSizeMake(w, ch);

    [self setRowC:card y:320 width:w
            title:@"完成" sub:nil
            color:[ACGreen() colorWithAlphaComponent:0.88]
            block:^{ [self closeSheets]; }];
}

- (void)onPluginFeatures
{
    UIView *card;
    CGFloat w, y;

    w = MIN(ACScreenBounds().size.width - 20.0, 320.0);

    card = [self acOldSheet:@"插件功能" width:w height:240.0 stacked:YES barH:40.0];

    y = 46.0;

    y = [self switchRowC:card y:y width:w height:34.0
                  title:@"音量快捷键"
                    sub:@"音量+ 运行脚本 · 音量− 停止"
                     on:[self volKeysOn] rowTag:404 tapBlock:nil];

    y = [self switchRowC:card y:y width:w height:34.0
                  title:@"系统点击模式"
                    sub:@"仅限越狱有效（可防检测封号）"
                     on:(gClickMode == 1) rowTag:405 tapBlock:nil];

    y = [self switchRowC:card y:y width:w height:34.0
                  title:@"长按隐藏悬浮球"
                    sub:@"隐藏后三指显示悬浮球"
                     on:gScreenGuard rowTag:403 tapBlock:nil];

    y = [self switchRowC:card y:y width:w height:34.0
                  title:@"拦截浏览器跳转"
                    sub:@"不跳 Safari / App Store"
                     on:gBlockBrowserJump rowTag:401 tapBlock:nil];

    y = [self switchRowC:card y:y width:w height:34.0
                  title:@"加速激励视频广告"
                    sub:@"广告视频 8 倍速秒播（AVPlayer）"
                     on:gAdSkip rowTag:407 tapBlock:nil];


    y = [self compactSubRow:card y:y width:w
                      title:@"关闭" sub:nil
                      color:[UIColor colorWithWhite:1.0 alpha:0.10] block:nil];
    [self fitSheetCard:card bottom:y - 8.0];
}

static NSMutableArray *gMusicTracks = nil;
static NSMutableArray *gGuessAcc = nil;
static NSMutableSet *gGuessSeen = nil;
static NSInteger gMusicIndex = -1;
static id gMusicPlayer = nil;

/* 播放器方法统一动态调用：AVFoundation 里 play / currentTime / duration 同名方法有多份声明，
   直接写 [p play] 会报 "multiple methods named 'play' found"，走 msgSend 绕开编译期查找 */
static void ACPlayerVoid(id p, NSString *name)
{
    SEL s;

    if (!p) return;
    s = NSSelectorFromString(name);
    if (![p respondsToSelector:s]) return;
    @try { ((void (*)(id, SEL))objc_msgSend)(p, s); } @catch (NSException *e) { }
}

static double ACPlayerNum(id p, NSString *name)
{
    SEL s;

    if (!p) return 0.0;
    s = NSSelectorFromString(name);
    if (![p respondsToSelector:s]) return 0.0;
    @try {
        double (*fp)(id, SEL) = (double (*)(id, SEL))objc_msgSend;
        return fp(p, s);
    } @catch (NSException *e) { return 0.0; }
}

static void ACPlayerSeek(id p, double t)
{
    SEL s;

    if (!p) return;
    s = NSSelectorFromString(@"setCurrentTime:");
    if (![p respondsToSelector:s]) return;
    @try { ((void (*)(id, SEL, double))objc_msgSend)(p, s, t); } @catch (NSException *e) { }
}
static NSString *gMusicListName = nil;
static __weak UILabel *gMusicNow = nil;
static __weak UIButton *gMusicPlayBtn = nil;
static __weak UIScrollView *gMusicScroll = nil;
static __weak UIView *gMusicProgFill = nil;
static __weak UIView *gMusicProgDot = nil;
static __weak UIView *gMusicProgHit = nil;
static NSTimer *gMusicProgTimer = nil;
static NSArray *gLyricLines = nil;
static NSTimer *gLyricTimer = nil;
static NSInteger gLyricHi = -1;
static __weak UIButton *gLyricBtn = nil;
static double gLyricOffset = 0.0;
static BOOL gLyricOffsetLoaded = NO;
static UIView *gLyricSpeedCard = nil;

static void ACLyricOffsetEnsure(void)
{
    double v;

    if (gLyricOffsetLoaded) return;
    gLyricOffsetLoaded = YES;
    v = [[NSUserDefaults standardUserDefaults] doubleForKey:@"AC_lyric_offset"];
    if (v < -3.0 || v > 3.0) v = 0.0;
    gLyricOffset = v;
}

static double ACLyricOffsetVal(void)
{
    ACLyricOffsetEnsure();
    return gLyricOffset;
}

static void ACLyricOffsetSet(double v)
{
    if (v < -3.0) v = -3.0;
    if (v > 3.0) v = 3.0;
    gLyricOffsetLoaded = YES;
    gLyricOffset = v;
    [[NSUserDefaults standardUserDefaults] setDouble:v forKey:@"AC_lyric_offset"];
}

static NSString *ACLyricOffsetTitle(void)
{
    double v = ACLyricOffsetVal();

    if (fabs(v) < 0.05) return @"歌词进度 正常";
    if (v > 0.0) return [NSString stringWithFormat:@"歌词进度 提前 %.1f 秒", v];
    return [NSString stringWithFormat:@"歌词进度 延后 %.1f 秒", -v];
}

static UILabel *ACSheetTitleLabel(UIView *card)
{
    if (!card) return nil;
    for (UIView *v in card.subviews) {
        if ([v isKindOfClass:[UILabel class]] && fabs(v.frame.size.height - 49.5) < 1.0) {
            return (UILabel *)v;
        }
    }
    return nil;
}
static __weak UIView *gLyricBar = nil;
static __weak UIButton *gLyricShowBtn = nil;
static BOOL gLyricVisible = NO;
static BOOL gLyricWant = NO;
static NSInteger gLyricColor = 0;
static __weak UIButton *gLyricColorBtn = nil;
static BOOL gLyricFading = NO;
static __weak UIScrollView *gLyricList = nil;
static NSMutableArray *gLyricListLabels = nil;
static NSInteger gLyricListHi = -99;
static __weak UILabel *gLyricA = nil;
static __weak UILabel *gLyricB = nil;
static __weak UILabel *gLyricA2 = nil;
static __weak UILabel *gLyricB2 = nil;
static __weak CALayer *gLyricMaskA = nil;
static __weak CALayer *gLyricMaskB = nil;
static CGFloat gLyricAw = 0.0;
static CGFloat gLyricBw = 0.0;
static CGFloat gLyricLW = 0.0;
static NSString *gLyricSa = nil;
static NSString *gLyricSb = nil;
static NSInteger gLyricPair = -99;
static BOOL gLyricOn = NO;
static BOOL gLyricListing = NO;   /* 歌词列表正在显示（歌词可能还没回来） */

static Class ACMusicPlayerClass(void)
{
    static Class k;
    static dispatch_once_t once;

    dispatch_once(&once, ^{
        dlopen("/System/Library/Frameworks/AVFoundation.framework/AVFoundation", RTLD_LAZY);
        k = NSClassFromString(@"AVAudioPlayer");
    });
    return k;
}

static NSDictionary *ACJSONDict(NSData *d)
{
    id o;

    if (!d.length) return nil;
    o = [NSJSONSerialization JSONObjectWithData:d options:0 error:NULL];
    return [o isKindOfClass:[NSDictionary class]] ? (NSDictionary *)o : nil;
}

static NSMutableURLRequest *ACMusicReq(NSString *url, NSString *body)
{
    NSMutableURLRequest *req;

    req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];

    [req setValue:@"Mozilla/5.0 (iPhone; CPU iPhone OS 16_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148"
        forHTTPHeaderField:@"User-Agent"];
    [req setValue:@"https://music.163.com/" forHTTPHeaderField:@"Referer"];
    [req setTimeoutInterval:12];

    if (gNECookie.length) [req setValue:gNECookie forHTTPHeaderField:@"Cookie"];

    if (body) {
        [req setHTTPMethod:@"POST"];
        [req setValue:@"application/x-www-form-urlencoded" forHTTPHeaderField:@"Content-Type"];
        [req setHTTPBody:[body dataUsingEncoding:NSUTF8StringEncoding]];
    }
    return req;
}

static NSDictionary *ACTrackFromSong(NSDictionary *s)
{
    NSArray *artists;
    NSMutableArray *names;
    NSString *artist, *name, *sid;

    if (![s isKindOfClass:[NSDictionary class]]) return nil;

    sid = s[@"id"] ? [s[@"id"] description] : nil;
    name = [s[@"name"] isKindOfClass:[NSString class]] ? s[@"name"] : nil;
    if (!sid.length || !name.length) return nil;

    artists = s[@"artists"];
    names = [NSMutableArray array];
    if ([artists isKindOfClass:[NSArray class]]) {
        for (NSDictionary *a in artists) {
            if ([a isKindOfClass:[NSDictionary class]] && [a[@"name"] isKindOfClass:[NSString class]]) {
                [names addObject:a[@"name"]];
            }
        }
    }
    artist = names.count ? [names componentsJoinedByString:@"/"] : @"未知歌手";

    {
        NSInteger fee = [s[@"fee"] integerValue];
        BOOL vip = (fee == 1 || fee == 4);

        return @{@"id": sid, @"name": name, @"artist": artist,
                 @"vip": @(vip),
                 @"dur": s[@"duration"] ? [s[@"duration"] description] : @"0"};
    }
}

static NSString *ACMusicNowText(void)
{
    NSDictionary *t;

    if (gMusicIndex < 0 || gMusicIndex >= (NSInteger)gMusicTracks.count) {
        return gMusicListName.length ? gMusicListName : @"点下面搜歌，或直接放热歌榜";
    }

    t = gMusicTracks[gMusicIndex];
    return [NSString stringWithFormat:@"%@\n%@", t[@"name"], t[@"artist"]];
}

static NSArray *ACLyricLines(NSString *lrc)
{
    NSMutableArray *out = [NSMutableArray array];
    NSCharacterSet *ws = [NSCharacterSet whitespaceAndNewlineCharacterSet];

    if (![lrc isKindOfClass:[NSString class]] || !lrc.length) return out;

    for (NSString *raw in [lrc componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        NSString *line = [raw stringByTrimmingCharactersInSet:ws];
        NSString *tag, *text;
        NSRange close, colon;
        double mm, ss;

        if (![line hasPrefix:@"["]) continue;
        close = [line rangeOfString:@"]"];
        if (close.location == NSNotFound) continue;
        if (close.location < 2) continue;
        tag = [line substringWithRange:NSMakeRange(1, close.location - 1)];
        colon = [tag rangeOfString:@":"];
        if (colon.location == NSNotFound) continue;
        mm = [[tag substringToIndex:colon.location] doubleValue];
        ss = [[tag substringFromIndex:colon.location + 1] doubleValue];
        text = [[line substringFromIndex:close.location + 1] stringByTrimmingCharactersInSet:ws];
        if (!text.length) continue;
        [out addObject:@{@"t": @(mm * 60.0 + ss), @"s": text}];
    }
    return out;
}

/* ---------------- 歌词缓存：内存 + 沙盒，key = 源|歌曲id ---------------- */
static NSMutableDictionary *gLyricTextCache = nil;
static NSMutableSet        *gLyricTextBusy  = nil;
static NSString            *gLyricTextPath  = nil;

static NSString *ACLyricCacheKey(NSInteger src, NSString *sid)
{
    return [NSString stringWithFormat:@"%ld|%@", (long)src, sid ? sid : @""];
}

static void ACLyricCacheInit(void)
{
    NSString *dir;

    if (gLyricTextCache) return;

    dir = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
    if (!dir.length) dir = NSTemporaryDirectory();
    gLyricTextPath = [dir stringByAppendingPathComponent:@"ac_lyric_v2.plist"];

    @try {
        gLyricTextCache = [NSMutableDictionary dictionaryWithContentsOfFile:gLyricTextPath];
    } @catch (NSException *e) { gLyricTextCache = nil; }
    if (![gLyricTextCache isKindOfClass:[NSMutableDictionary class]]) {
        gLyricTextCache = [NSMutableDictionary dictionary];
    }
    if (!gLyricTextBusy) gLyricTextBusy = [NSMutableSet set];
}

static NSArray *ACLyricCacheGet(NSString *key)
{
    id v;

    if (!key.length) return nil;
    ACLyricCacheInit();
    v = gLyricTextCache[key];
    return ([v isKindOfClass:[NSArray class]] && [v count]) ? v : nil;
}

static void ACLyricCachePut(NSString *key, NSArray *lines)
{
    NSDictionary *snap;
    NSString *path;

    if (!key.length || ![lines isKindOfClass:[NSArray class]] || !lines.count) return;

    ACLyricCacheInit();
    if (gLyricTextCache.count > 240) [gLyricTextCache removeAllObjects];
    gLyricTextCache[key] = lines;

    snap = [gLyricTextCache copy];
    path = [gLyricTextPath copy];
    if (!path.length) return;

    /* 写盘放后台，别卡主线程 */
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0), ^{
        @try { [snap writeToFile:path atomically:YES]; } @catch (NSException *e) { }
    });
}

/* 个别接口会回 base64，统一剥一层 */
static NSString *ACLyricPlain(NSString *raw)
{
    NSData *d;
    NSString *s;

    if (![raw isKindOfClass:[NSString class]] || !raw.length) return nil;

    /* 用字符码 0x5B 判断首字符是不是左方括号，源码里不写该字面量，
       否则混淆脚本的括号计数校验会失衡，直接中断打包 */
    if ([raw characterAtIndex:0] == (unichar)0x5B) return raw;

    d = [[NSData alloc] initWithBase64EncodedString:raw options:NSDataBase64DecodingIgnoreUnknownCharacters];
    s = d.length ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : nil;
    return s.length ? s : raw;
}

/* 统一的歌词请求：短超时、只回解析好的行数组 */
static void ACLyricRequest(NSInteger src, NSString *sid, void (^done)(NSArray *ls))
{
    NSString *u;
    NSMutableURLRequest *req;

    if (!done || ![sid isKindOfClass:[NSString class]] || !sid.length) return;

    if (src == 1) {
        u = [NSString stringWithFormat:@"https://music.163.com/api/song/lyric?os=pc&id=%@&lv=-1&kv=-1&tv=-1", sid];
        req = ACMusicReq(u, nil);
    } else {
        u = [NSString stringWithFormat:@"https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg?songmid=%@&format=json&nobase64=1", sid];
        req = ACMusicReq(u, nil);
        [req setValue:@"https://y.qq.com/portal/player.html" forHTTPHeaderField:@"Referer"];
    }
    [req setTimeoutInterval:6.0];

    [[[NSURLSession sharedSession] dataTaskWithRequest:req
        completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        NSDictionary *j = ACJSONDict(d);
        NSString *raw = nil;
        NSArray *ls;

        if (src == 1) {
            NSDictionary *lrc = [j[@"lrc"] isKindOfClass:[NSDictionary class]] ? j[@"lrc"] : nil;
            raw = [lrc[@"lyric"] isKindOfClass:[NSString class]] ? lrc[@"lyric"] : nil;
        } else {
            raw = [j[@"lyric"] isKindOfClass:[NSString class]] ? j[@"lyric"] : nil;
        }

        ls = ACLyricLines(ACLyricPlain(raw));
        done(ls);
    }] resume];
}

static UIColor *ACLyricTint(void)
{
    static NSArray *cols = nil;
    NSInteger i = gLyricColor % 8;

    if (i < 0) i += 8;
    if (!cols) {
        cols = @[[UIColor colorWithRed:0.30 green:0.80 blue:1.00 alpha:1.0],
                 [UIColor colorWithRed:0.20 green:0.95 blue:1.00 alpha:1.0],
                 [UIColor colorWithRed:0.30 green:0.55 blue:1.00 alpha:1.0],
                 [UIColor colorWithRed:0.72 green:0.35 blue:1.00 alpha:1.0],
                 [UIColor colorWithRed:1.00 green:0.30 blue:0.85 alpha:1.0],
                 [UIColor colorWithRed:1.00 green:0.25 blue:0.35 alpha:1.0],
                 [UIColor colorWithRed:1.00 green:0.62 blue:0.15 alpha:1.0],
                 [UIColor colorWithRed:0.95 green:1.00 blue:0.25 alpha:1.0]];
    }
    return cols[i];
}

static NSAttributedString *ACKaraokeText(NSString *s, UIFont *f, UIColor *fill, UIColor *hl,
                                         NSTextAlignment align, NSLineBreakMode brk,
                                         CGFloat stroke, UIColor *neon, double prog)
{
    NSMutableParagraphStyle *ps = [[NSMutableParagraphStyle alloc] init];
    NSMutableDictionary *a = [NSMutableDictionary dictionary];
    NSMutableAttributedString *m;
    NSShadow *sh;
    NSUInteger n, k;

    if (![s isKindOfClass:[NSString class]]) s = @"";
    if (!f) f = [UIFont systemFontOfSize:13.0];
    if (!fill) fill = [UIColor whiteColor];
    if (!neon) neon = ACLyricTint();
    if (!hl) hl = neon;

    ps.alignment = align;
    ps.lineBreakMode = brk;

    sh = [[NSShadow alloc] init];
    sh.shadowColor = [UIColor colorWithWhite:0.0 alpha:0.55];
    sh.shadowBlurRadius = 1.4;
    sh.shadowOffset = CGSizeMake(0, 0.3);

    a[NSFontAttributeName] = f;
    a[NSForegroundColorAttributeName] = fill;
    a[NSStrokeColorAttributeName] = neon;
    a[NSStrokeWidthAttributeName] = @(stroke);
    a[NSParagraphStyleAttributeName] = ps;
    a[NSShadowAttributeName] = sh;

    m = [[NSMutableAttributedString alloc] initWithString:s attributes:a];

    n = s.length;
    if (prog <= 0.0) k = 0;
    else if (prog >= 1.0) k = n;
    else k = (NSUInteger)(prog * (double)n);

    if (k > n) k = n;
    if (k > 0) [m addAttribute:NSForegroundColorAttributeName value:hl range:NSMakeRange(0, k)];

    return m;
}

static void ACMusicFillRows(UIScrollView *host, id target, SEL action)
{
    CGFloat w, y;
    NSInteger i, n;

    if (!host) return;

    for (UIView *v in [host.subviews copy]) [v removeFromSuperview];

    w = host.bounds.size.width;
    n = (NSInteger)gMusicTracks.count;
    if (n > 60) n = 60;

    if (n == 0) {
        UILabel *l = [[UILabel alloc] initWithFrame:CGRectMake(0, 10, w, 20)];

        l.text = @"正在加载…";
        l.textAlignment = NSTextAlignmentCenter;
        l.font = [UIFont systemFontOfSize:10.5];
        l.textColor = [UIColor colorWithWhite:1.0 alpha:0.45];
        [host addSubview:l];
        host.contentSize = CGSizeMake(w, 40);
        return;
    }

    y = 2.0;
    for (i = 0; i < n; i++) {
        NSDictionary *t = gMusicTracks[i];
        UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];

        b.frame = CGRectMake(0, y, w, 26);
        b.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
        b.contentEdgeInsets = UIEdgeInsetsMake(0, 10, 0, 10);
        b.titleLabel.font = [UIFont systemFontOfSize:11];

        if ([t[@"vip"] boolValue]) {

            [b setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.62] forState:UIControlStateNormal];
            [b setTitle:[NSString stringWithFormat:@"%ld. %@ · %@（会员）", (long)(i + 1), t[@"name"], t[@"artist"]]
               forState:UIControlStateNormal];
        } else {
            [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
            [b setTitle:[NSString stringWithFormat:@"%ld. %@ · %@", (long)(i + 1), t[@"name"], t[@"artist"]]
               forState:UIControlStateNormal];
        }
        b.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        if (i == gMusicIndex) {
            b.backgroundColor = [(ACQQLogged() ? ACQQGreen() : ACGreen()) colorWithAlphaComponent:0.22];
            b.layer.cornerRadius = 6;
        }
        b.tag = 9100 + i;
        [b addTarget:target action:action forControlEvents:UIControlEventTouchUpInside];
        [host addSubview:b];

        y += 27.0;
    }

    host.contentSize = CGSizeMake(w, y + 4.0);
}

static UIImage *ACMusicGradIcon(UIImage *sym, CGSize size)
{
    UIImage *out = nil;

    UIGraphicsBeginImageContextWithOptions(size, NO, 0.0);
    {
        CGContextRef ctx = UIGraphicsGetCurrentContext();

        if (ctx && sym.CGImage) {
            CGFloat cols[8] = { 0.36f, 0.86f, 1.00f, 1.0f,
                                0.44f, 0.96f, 0.62f, 1.0f };
            CGFloat locs[2] = { 0.0f, 1.0f };
            CGColorSpaceRef sp = CGColorSpaceCreateDeviceRGB();
            CGGradientRef g;

            CGContextClipToMask(ctx, CGRectMake(0, 0, size.width, size.height), sym.CGImage);
            g = CGGradientCreateWithColorComponents(sp, cols, locs, 2);
            if (g) {
                CGContextDrawLinearGradient(ctx, g, CGPointMake(0, 0),
                                            CGPointMake(size.width, size.height), 0);
                CGGradientRelease(g);
            }
            CGColorSpaceRelease(sp);

            out = UIGraphicsGetImageFromCurrentImageContext();
        }
    }
    UIGraphicsEndImageContext();
    return out;
}

static UIButton *ACMusicCtrlBtn(CGRect x, NSString *title, id target, SEL action)
{
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];

    b.frame = x;
    b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
    b.layer.cornerRadius = 10;
    b.layer.borderWidth = 1.0;
    b.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.16].CGColor;
    b.titleLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [b addTarget:target action:action forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (void)updateMusicNow:(NSString *)text
{
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self updateMusicNow:text]; });
        return;
    }

    if (gMusicNow) gMusicNow.text = text.length ? text : ACMusicNowText();

    if (gMusicPlayBtn) {
        BOOL playing = NO;

        @try { playing = [(id<ACVolPlayerProto>)gMusicPlayer isPlaying]; } @catch (NSException *e) { }
        [gMusicPlayBtn setTitle:(playing ? @"暂停" : @"播放") forState:UIControlStateNormal];
    }
}

- (void)reloadMusicRows
{
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self reloadMusicRows]; });
        return;
    }

    ACMusicFillRows(gMusicScroll, self, @selector(onMusicRow:));

    {
        NSMutableString *sig = [NSMutableString string];
        NSInteger i, n = (NSInteger)gMusicTracks.count;

        if (n > 40) n = 40;
        for (i = 0; i < n; i++) {
            id mid = gMusicTracks[(NSUInteger)i][@"id"];

            if ([mid isKindOfClass:[NSString class]]) [sig appendFormat:@"%@|", mid];
        }
        if (sig.length && ![sig isEqualToString:gVipEnrichSig]) {
            gVipEnrichSig = [sig copy];
            [self qqVipEnrichAll];
        }
    }
}

- (void)qqVipEnrichAll
{
    NSArray *snap;
    NSMutableArray *todo = [NSMutableArray array];

    if (gVipEnrichRun) return;
    if (!gMusicTracks.count) return;

    snap = [gMusicTracks copy];
    for (NSInteger i = 0; i < (NSInteger)snap.count && todo.count < 40; i++) {
        NSDictionary *r = snap[(NSUInteger)i];
        id src, mid;

        if (![r isKindOfClass:[NSDictionary class]]) continue;
        if ([r[@"vip"] boolValue]) continue;

        src = r[@"src"];
        if ([src isKindOfClass:[NSString class]] && [src hasPrefix:@"ne"]) continue;
        if ([src isKindOfClass:[NSString class]] && [src isEqualToString:@"qqdiss"]) continue;

        mid = r[@"id"];
        if (![mid isKindOfClass:[NSString class]] || ![mid length]) continue;
        [todo addObject:@[(id)@(i), mid]];
    }
    if (!todo.count) return;

    gVipEnrichRun = YES;
    {
        __block NSInteger pending = (NSInteger)todo.count;

        for (NSArray *pair in todo) {
            NSInteger idx = [pair[0] integerValue];
            NSString *mid = pair[1];
            NSString *url = [NSString stringWithFormat:
                @"https://c.y.qq.com/v8/fcg-bin/fcg_play_single_song.fcg?songmid=%@&platform=yqq&format=json",
                mid];

            [[[NSURLSession sharedSession] dataTaskWithRequest:ACQQReq(url, nil)
                completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
                BOOL vip = NO;
                NSDictionary *j = ACJSONDict(d);
                NSArray *arr = [j[@"data"] isKindOfClass:[NSArray class]] ? j[@"data"] : nil;

                if (arr.count && [arr[0] isKindOfClass:[NSDictionary class]]) vip = ACQQPayVip(arr[0]);

                dispatch_async(dispatch_get_main_queue(), ^{
                    if (vip && idx >= 0 && idx < (NSInteger)gMusicTracks.count) {
                        NSDictionary *old = gMusicTracks[(NSUInteger)idx];

                        if ([old isKindOfClass:[NSDictionary class]] && [old[@"id"] isEqual:mid]) {
                            NSMutableDictionary *m = [old mutableCopy];

                            m[@"vip"] = @YES;
                            gMusicTracks[(NSUInteger)idx] = m;
                        }
                    }
                    pending--;
                    if (pending <= 0) {
                        gVipEnrichRun = NO;
                        ACMusicFillRows(gMusicScroll, self, @selector(onMusicRow:));
                    }
                });
            }] resume];
        }
    }
}

- (void)onQQAvatarTap
{
    [self toggleQQDrawer];
}

- (void)closeQQDrawerTap:(UITapGestureRecognizer *)g
{
    [self closeQQDrawer];
}

- (void)closeQQDrawer
{
    UIView *dr = gQQDrawer;
    UIView *sc = gQQScrim;

    if (!dr && !sc) return;

    gQQDrawer = nil;
    gQQScrim = nil;

    [UIView animateWithDuration:0.2 animations:^{
        CGRect f = dr.frame;

        f.origin.x = -f.size.width;
        dr.frame = f;
        sc.alpha = 0.0;
    } completion:^(BOOL done) {
        UIView *host = dr.superview;

        [dr removeFromSuperview];
        [sc removeFromSuperview];

        if (host) host.layer.masksToBounds = NO;
    }];
}

- (void)qqFetchNick
{
    NSString *uin = ACQQNumUin();

    if (!uin.length) return;

    {
        NSString *url = [NSString stringWithFormat:
            @"https://c.y.qq.com/rsc/fcgi-bin/fcg_get_profile_homepage.fcg?format=json&inCharset=utf8&outCharset=utf-8&cid=205360838&userid=%@&reqfrom=1&reqtype=0&g_tk=%ld",
            uin, (long)ACQQGTK()];

        [[[NSURLSession sharedSession] dataTaskWithRequest:ACQQReq(url, nil)
                                        completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
            NSDictionary *j = ACJSONDict(d);
            id rawData = j[@"data"];
            NSDictionary *data = [rawData isKindOfClass:[NSDictionary class]] ? rawData : nil;
            NSString *found = nil;

            if (data) {
                id rawCreator = data[@"creator"];

                if ([rawCreator isKindOfClass:[NSDictionary class]]) {
                    NSDictionary *creator = rawCreator;
                    id v = creator[@"nick"];

                    if (![v isKindOfClass:[NSString class]] || ![v length]) v = creator[@"name"];
                    if ([v isKindOfClass:[NSString class]] && [v length]) found = v;
                }
                if (!found.length) {
                    id h = data[@"hostname"];

                    if ([h isKindOfClass:[NSString class]] && [h length]) found = h;
                }
            }
            if (!found.length) return;

            gQQNickCache = found;
            [[NSUserDefaults standardUserDefaults] setObject:found forKey:@"AC_qq_nick"];

            dispatch_async(dispatch_get_main_queue(), ^{
                UILabel *l = gQQNickLabel;

                if (l) l.text = found;
            });
        }] resume];
    }
}

- (void)toggleQQDrawer
{
    UIView *card = gMusicCard;
    UIView *scrim, *panel;
    CGFloat cw, dw, y;
    NSArray *items;

    if (!card) return;
    if (gQQDrawer) {
        [self closeQQDrawer];
        return;
    }

    cw = card.bounds.size.width;
    dw = cw * 0.80;

    scrim = [[UIView alloc] initWithFrame:card.bounds];
    scrim.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.42];
    scrim.alpha = 0.0;
    {
        UITapGestureRecognizer *tp =
            [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(closeQQDrawerTap:)];

        [scrim addGestureRecognizer:tp];
    }

    card.layer.masksToBounds = YES;
    [card addSubview:scrim];
    gQQScrim = scrim;

    panel = [[UIView alloc] initWithFrame:CGRectMake(-dw, 0, dw, card.bounds.size.height)];

    ACGlassify(panel, 22);
    panel.layer.masksToBounds = YES;
    [card addSubview:panel];
    gQQDrawer = panel;

    {
        UIView *head = [[UIView alloc] initWithFrame:CGRectMake(0, 0, dw, 96)];

        head.backgroundColor = ((gMusicSrc == 1)
            ? [UIColor colorWithRed:0.93 green:0.22 blue:0.28 alpha:0.26]
            : [ACQQGreen() colorWithAlphaComponent:0.26]);
        head.userInteractionEnabled = NO;
        head.layer.cornerRadius = 22;
        head.layer.maskedCorners = kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner;
        [panel addSubview:head];
    }

    {
        UIImageView *av = [[UIImageView alloc] initWithFrame:CGRectMake(14, 18, 36, 36)];

        av.contentMode = UIViewContentModeScaleAspectFill;
        av.clipsToBounds = YES;
        av.layer.cornerRadius = 18;
        av.layer.borderWidth = 1.5;
        av.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.88].CGColor;
        av.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
        if (gMusicSrc != 1) av.image = gQQAvatar.image;
        [panel addSubview:av];

        if (!av.image) {
            NSString *us = (gMusicSrc == 1) ? (gNEAvatar ?: @"") : ACQQAvatarURL();
            NSURL *u = us.length ? [NSURL URLWithString:us] : nil;

            if (u) {
                [[[NSURLSession sharedSession] dataTaskWithURL:u
                    completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
                    UIImage *img = d.length ? [UIImage imageWithData:d] : nil;

                    if (!img) return;
                    dispatch_async(dispatch_get_main_queue(), ^{ av.image = img; });
                }] resume];
            }
        }
    }

    {
        NSString *nick = (gMusicSrc == 1) ? gNENick : ACQQNick();
        UILabel *t = [self label:(nick.length ? nick : @"我的音乐")
                            size:14 color:[UIColor whiteColor] bold:YES];
        UILabel *sub;

        t.frame = CGRectMake(60, 19, dw - 104, 18);
        t.lineBreakMode = NSLineBreakByTruncatingTail;
        t.tag = 9131;
        t.userInteractionEnabled = YES;
        [t addGestureRecognizer:[[UILongPressGestureRecognizer alloc] initWithTarget:self
                                                                             action:@selector(onQQVipRawCopy)]];
        [panel addSubview:t];
        gQQNickLabel = t;

        {
            UILabel *pl = [[UILabel alloc] initWithFrame:CGRectMake(60, 22, 34, 14)];

            pl.tag = 9132;
            pl.font = [UIFont systemFontOfSize:8 weight:UIFontWeightBold];
            pl.textAlignment = NSTextAlignmentCenter;
            pl.layer.cornerRadius = 7;
            pl.layer.masksToBounds = YES;
            pl.hidden = YES;
            [panel addSubview:pl];
            gQQVipPill = pl;
            [self qqLayoutVipPill];
        }

        if (ACQQLogged() && gMusicSrc != 1 && !nick.length) [self qqFetchNick];
        if (gMusicSrc == 1 && ACNELogged() && gNEVip < 0) [self neFetchVip];
        if (ACQQLogged() && (gQQVip < 0 ||
            [[NSDate date] timeIntervalSince1970] - gQQVipAt > 600)) [self qqFetchVip];

        if (gMusicSrc == 1) {
            sub = [self label:(ACNELogged() ? @"网易云音乐 · 已登录" : @"网易云音乐 · 未登录") size:9
                        color:[UIColor colorWithWhite:1.0 alpha:0.55] bold:NO];
        } else {
            sub = [self label:[NSString stringWithFormat:@"QQ %@ · 已登录", ACQQNumUin()] size:9
                        color:[UIColor colorWithWhite:1.0 alpha:0.55] bold:NO];
        }
        sub.frame = CGRectMake(60, 38, dw - 104, 14);
        [panel addSubview:sub];
    }

    {
        UIButton *rb = [UIButton buttonWithType:UIButtonTypeCustom];
        UIImage *ic = nil;

        rb.frame = CGRectMake(dw - 40, 22, 26, 26);
        rb.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.14];
        rb.layer.cornerRadius = 13;
        rb.layer.borderWidth = 1.0;
        rb.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.20].CGColor;
        [rb addTarget:self action:@selector(qqRefreshLogin) forControlEvents:UIControlEventTouchUpInside];
        [panel addSubview:rb];

        ic = ACSym(@"arrow.clockwise");
        if (ic) {
            [rb setImage:ic forState:UIControlStateNormal];
            rb.tintColor = [UIColor colorWithWhite:1.0 alpha:0.90];
        } else {
            [rb setTitle:@"↻" forState:UIControlStateNormal];
            [rb setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.9] forState:UIControlStateNormal];
            rb.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
        }
    }

    {
        UIView *line = [[UIView alloc] initWithFrame:CGRectMake(14, 96, dw - 28, 0.5)];

        line.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.09];
        [panel addSubview:line];
    }

    items = @[@[((gMusicSrc == 1) ? @"每日推荐" : @"猜你喜欢"), @"sparkles",
                @"onQQGuessLikeRow", @[@0.62, @0.50, @1.0]],
              @[@"我喜欢", @"heart.fill", @"onQQFav", @[@1.0, @0.36, @0.48]],
              @[@"歌单", @"music.note.list", @"onQQPlaylistSquare", @[@1.0, @0.70, @0.26]],
              @[@"历史播放", @"clock.fill", @"onQQHistory", @[@0.31, @0.66, @1.0]],
              @[@"退出登录", @"rectangle.portrait.and.arrow.right", @"onQQLogout", @[@1.0, @0.43, @0.43]]];

    y = 104;
    for (NSArray *it in items) {
        UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
        NSArray *rgb = it[3];
        UIColor *tint = [UIColor colorWithRed:[rgb[0] floatValue]
                                        green:[rgb[1] floatValue]
                                         blue:[rgb[2] floatValue] alpha:1.0];
        UIImage *im = nil;

        b.frame = CGRectMake(10, y, dw - 20, 42);
        b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.05];
        b.layer.cornerRadius = 12;
        b.layer.borderWidth = 1.0;
        b.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.06].CGColor;
        b.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
        b.contentEdgeInsets = UIEdgeInsetsMake(0, 14, 0, 30);
        b.titleLabel.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightMedium];
        [b setTitle:it[0] forState:UIControlStateNormal];
        [b setTitleColor:([it[0] isEqualToString:@"退出登录"] ? tint : [UIColor colorWithWhite:1.0 alpha:0.94])
               forState:UIControlStateNormal];

        im = ACSym(it[1]);
        if (im) {
            [b setImage:im forState:UIControlStateNormal];
            b.tintColor = tint;
            b.imageEdgeInsets = UIEdgeInsetsMake(0, 0, 0, 12);
        }

        [b addTarget:self action:NSSelectorFromString(it[2]) forControlEvents:UIControlEventTouchUpInside];
        [panel addSubview:b];

        if (@available(iOS 13.0, *)) {
            UIImage *ch = ACSym(@"chevron.right");
            UIImageView *cv;

            if (ch) {
                cv = [[UIImageView alloc] initWithImage:ch];
                cv.tintColor = [UIColor colorWithWhite:1.0 alpha:0.22];
                cv.contentMode = UIViewContentModeScaleAspectFit;
                cv.frame = CGRectMake(dw - 28, y + 14, 9, 14);
                [panel addSubview:cv];
            }
        }

        y += 48;
    }

    {
        UILabel *f = [self label:@"点头像或点右侧空白关闭" size:8.5
                            color:[UIColor colorWithWhite:1.0 alpha:0.28] bold:NO];

        f.frame = CGRectMake(14, card.bounds.size.height - 24, dw - 28, 14);
        [panel addSubview:f];
    }

    [UIView animateWithDuration:0.24 animations:^{
        CGRect f = panel.frame;

        f.origin.x = 0;
        panel.frame = f;
        scrim.alpha = 1.0;
    }];
}

- (void)onQQGuessLikeRow
{
    [self closeQQDrawer];
    [self onGuessLike];
}

- (void)onQQFav
{
    [self closeQQDrawer];
    if (gMusicSrc == 1) { [self neLoadFav]; return; }
    [self qqLoadFav];
}

- (void)qqLoadFav
{
    NSString *uin = ACQQNumUin();

    if (!ACQQLogged() || !uin.length) {
        [self updateMusicNow:@"还没登录 QQ 音乐，先点头像登录"];
        return;
    }

    gQQFavWebTried = NO;
    gQQFavWhy = nil;
    gQQFavNotes = nil;
    [self updateMusicNow:@"正在读登录凭证…"];
    [self qqReadLiveCookies:^(BOOL ok) {

        [self qqFavAuthTry:^(BOOL good) {
            if (good) return;
            [self qqFavStage:1 uin:uin];
        }];
    }];
}
- (void)onQQPlaylistSquare
{
    [self closeQQDrawer];
    if (gMusicSrc == 1) { [self neLoadPlaylists]; return; }
    [self qqLoadPlaylistSquare];
}

static BOOL ACQQPayVip(NSDictionary *o)
{
    id pay, act, fee;

    if (![o isKindOfClass:[NSDictionary class]]) return NO;

    pay = o[@"pay"];
    if ([pay isKindOfClass:[NSDictionary class]]) {
        if ([pay[@"pay_play"] integerValue] > 0) return YES;
        if ([pay[@"pay_month"] integerValue] > 0) return YES;
        if ([pay[@"pay_status"] integerValue] > 0) return YES;
    }
    if ([pay isKindOfClass:[NSString class]] && [pay length] && ![pay isEqualToString:@"0"]) return YES;

    fee = o[@"fee"];
    if ([fee isKindOfClass:[NSNumber class]]) {
        NSInteger f = [fee integerValue];

        if (f == 1 || f == 4) return YES;
    }
    if ([fee isKindOfClass:[NSString class]]) {
        NSInteger f = [fee integerValue];

        if (f == 1 || f == 4) return YES;
    }
    if ([o[@"isvip"] isKindOfClass:[NSNumber class]] && [o[@"isvip"] integerValue] == 1) return YES;
    if ([o[@"vip"] isKindOfClass:[NSNumber class]] && [o[@"vip"] integerValue] == 1) return YES;

    act = o[@"action"];
    if ([act isKindOfClass:[NSDictionary class]] && [act[@"msgpay"] integerValue] > 0 && !pay) return YES;

    if (ACQQVipGuess(o) == 1) return YES;
    return NO;
}

static NSMutableArray *ACQQDissRows(NSDictionary *j)
{
    NSMutableArray *out = [NSMutableArray array];
    NSDictionary *data = [j[@"data"] isKindOfClass:[NSDictionary class]] ? j[@"data"] : nil;
    NSArray *list = nil;

    if ([data[@"disslist"] isKindOfClass:[NSArray class]]) list = data[@"disslist"];
    else if ([data[@"cdlist"] isKindOfClass:[NSArray class]]) list = data[@"cdlist"];
    else if ([data[@"list"] isKindOfClass:[NSArray class]]) list = data[@"list"];
    else if ([j[@"cdlist"] isKindOfClass:[NSArray class]]) list = j[@"cdlist"];

    for (NSDictionary *o in list) {
        NSString *did = nil, *nm = nil, *sn = nil, *sub = nil;
        NSInteger cnt = 0;

        if (![o isKindOfClass:[NSDictionary class]]) continue;

        did = o[@"dissid"] ? [o[@"dissid"] description] : nil;
        if (!did.length && o[@"dirid"] && [o[@"dirid"] integerValue] > 0) {
            did = [NSString stringWithFormat:@"dir:%@", [o[@"dirid"] description]];
        }
        if (!did.length) did = o[@"tid"] ? [o[@"tid"] description] : nil;

        nm = [o[@"dissname"] isKindOfClass:[NSString class]] ? o[@"dissname"] : nil;
        if (!nm.length) nm = [o[@"diss_name"] isKindOfClass:[NSString class]] ? o[@"diss_name"] : nil;
        if (!nm.length) nm = [o[@"title"] isKindOfClass:[NSString class]] ? o[@"title"] : nil;
        if (!nm.length) nm = [o[@"name"] isKindOfClass:[NSString class]] ? o[@"name"] : nil;

        cnt = [o[@"songnum"] integerValue];
        if (!cnt) cnt = [o[@"song_cnt"] integerValue];
        if (!cnt) cnt = [o[@"songcount"] integerValue];

        sn = [o[@"songname"] isKindOfClass:[NSString class]] ? o[@"songname"] : nil;

        if (!did.length || !nm.length) continue;

        nm = [nm stringByReplacingOccurrencesOfString:@"&amp;" withString:@"&"];
        nm = [nm stringByReplacingOccurrencesOfString:@"&quot;" withString:@"\""];

        /* 「我喜欢」是系统歌单（dirid 201），抽屉里已经有单独的入口，这里不再列一遍 */
        if ([did isEqualToString:@"dir:201"] || [did isEqualToString:@"201"]) continue;
        if ([nm isEqualToString:@"我喜欢"]) continue;

        /* 0 首的空壳歌单（比如「QZone背景音乐」）点进去啥也没有，直接不列 */
        if (cnt == 0 && (o[@"song_cnt"] || o[@"songnum"])) continue;

        if (cnt > 0 && sn.length) {
            sub = [NSString stringWithFormat:@"%ld 首 · %@", (long)cnt, sn];
        } else if (cnt > 0) {
            sub = [NSString stringWithFormat:@"%ld 首", (long)cnt];
        } else {
            sub = @"点开看歌单";
        }

        [out addObject:@{@"id": did, @"name": nm, @"artist": sub, @"vip": @NO, @"src": @"qqdiss"}];
    }
    return out;
}

static NSMutableArray *ACQQRadioRows(NSDictionary *j)
{
    NSMutableArray *out = [NSMutableArray array];
    id data = j[@"req_0"][@"data"];

    if (![data isKindOfClass:[NSDictionary class]]) data = j[@"data"];
    if (![data isKindOfClass:[NSDictionary class]]) return out;

    id list = ((NSDictionary *)data)[@"tracks"];

    if (![list isKindOfClass:[NSArray class]]) return out;

    for (id it in (NSArray *)list) {
        NSDictionary *o;
        NSString *mid, *name, *ar = nil;
        BOOL vip = NO;
        id sg, pay, act;

        if (![it isKindOfClass:[NSDictionary class]]) continue;
        o = it;
        mid = o[@"mid"];
        if (![mid isKindOfClass:[NSString class]]) mid = o[@"songmid"];
        if (![mid isKindOfClass:[NSString class]] || !mid.length) continue;

        name = o[@"name"];
        if (![name isKindOfClass:[NSString class]]) name = o[@"title"];
        if (![name isKindOfClass:[NSString class]] || !name.length) name = @"未知歌曲";

        sg = o[@"singer"];
        if ([sg isKindOfClass:[NSArray class]] && [(NSArray *)sg count]) {
            NSMutableArray *ns = [NSMutableArray array];

            for (id one in (NSArray *)sg) {
                if ([one isKindOfClass:[NSDictionary class]] &&
                    [one[@"name"] isKindOfClass:[NSString class]] && [one[@"name"] length]) {
                    [ns addObject:one[@"name"]];
                }
                if (ns.count >= 2) break;
            }
            if (ns.count) ar = [ns componentsJoinedByString:@"/"];
        }
        if (![ar isKindOfClass:[NSString class]] || !ar.length) ar = @"未知歌手";

        vip = ACQQPayVip(o);

        if (name.length > 60) name = [name substringToIndex:60];
        if (ar.length > 24) ar = [ar substringToIndex:24];
        [out addObject:@{@"id": mid, @"name": name, @"artist": ar,
                         @"vip": @(vip), @"src": @"qq"}];
        if (out.count >= 40) break;
    }
    return out;
}

- (void)qqLoadPlaylistSquare
{
    NSString *uin = ACQQNumUin();

    if (!ACQQLogged() || !uin.length) {
        [self updateMusicNow:@"先登录 QQ 音乐，才看得到自己的歌单"];
        return;
    }

    [self updateMusicNow:@"正在拉我创建的歌单…"];

    {
        NSString *url = [NSString stringWithFormat:
            @"https://c.y.qq.com/rsc/fcgi-bin/fcg_user_created_diss?hostuin=%@&sin=0&size=100"
            @"&format=json&inCharset=GB2312&outCharset=utf-8&notice=0&platform=yqq.json&needNewCode=0&uin=%@&g_tk=%ld",
            uin, uin, (long)ACQQGTK()];

        [[[NSURLSession sharedSession] dataTaskWithRequest:ACQQReq(url, nil)
                                        completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
            NSMutableArray *rows = ACQQDissRows(ACJSONDict(d));

            dispatch_async(dispatch_get_main_queue(), ^{
                if (!rows.count) {
                    [self updateMusicNow:@"没拉到你创建的歌单，点右上角刷新登录再试"];
                    return;
                }

                gMusicTracks = rows;
                gMusicIndex = -1;
                gMusicMiss = 0;
                gMusicListName = [NSString stringWithFormat:@"我创建的歌单 · %ld 个", (long)rows.count];
                [self reloadMusicRows];
                [self updateMusicNow:ACMusicNowText()];
            });
        }] resume];
    }
}

- (void)onQQHistory
{
    [self closeQQDrawer];
    [self qqShowHistory];
}

- (void)onQQLogout
{
    [self qqLogout];
}

- (void)onQQLogin
{
    Class wvC = NSClassFromString(@"WKWebView");
    Class cfC = NSClassFromString(@"WKWebViewConfiguration");
    CGRect sb = ACScreenBounds();
    UIView *mask, *card;
    id web;
    CGFloat cw, ch;

    if (gQQPanel) {
        [(UIView *)gQQPanel removeFromSuperview];
        gQQPanel = nil;
        return;
    }

    if (!wvC || !cfC) {
        dlopen("/System/Library/Frameworks/WebKit.framework/WebKit", RTLD_LAZY);
        wvC = NSClassFromString(@"WKWebView");
        cfC = NSClassFromString(@"WKWebViewConfiguration");
    }
    if (!wvC || !cfC || !self.window) {
        [self setHUD:@"这台设备打不开登录页"];
        return;
    }

    cw = MIN(sb.size.width - 24, 430);
    ch = MIN(sb.size.height - 90, 660);

    mask = [[UIView alloc] initWithFrame:sb];
    mask.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.55];
    mask.tag = 9990;

    [self.window.rootViewController.view addSubview:mask];
    /* 登录页是“模态”的：永远压在其他卡片上面，不然音乐卡会盖到它 */
    [self.window.rootViewController.view bringSubviewToFront:mask];
    gQQPanel = mask;

    card = [[UIView alloc] initWithFrame:CGRectMake((sb.size.width - cw) / 2.0,
                                                    (sb.size.height - ch) / 2.0, cw, ch)];
    ACGlassify(card, 22);
    card.layer.masksToBounds = YES;
    [mask addSubview:card];

    {
        UIView *top = [[UIView alloc] initWithFrame:CGRectMake(0, 0, cw, 42)];
        UILabel *tt;

        top.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.05];
        [card addSubview:top];

        tt = [self label:@"QQ音乐登录（网页版）" size:13 color:[UIColor whiteColor] bold:YES];
        tt.frame = CGRectMake(14, 12, cw - 28, 18);
        [top addSubview:tt];
    }

    {
        id cfg = ((id (*)(id, SEL))objc_msgSend)((id)cfC, sel_registerName("alloc"));
        id wvAlloc;

        cfg = ((id (*)(id, SEL))objc_msgSend)(cfg, sel_registerName("init"));

        {
            id ucc = ((id (*)(id, SEL))objc_msgSend)(cfg, sel_registerName("userContentController"));
            Class usC = NSClassFromString(@"WKUserScript");

            if (!usC) usC = NSClassFromString(@"WKUserScript");
            if (ucc && usC && [ucc respondsToSelector:sel_registerName("addUserScript:")]) {
                @try {
                    id us = ((id (*)(id, SEL, id, NSInteger, BOOL))objc_msgSend)(
                        ((id (*)(id, SEL))objc_msgSend)(usC, sel_registerName("alloc")),
                        sel_registerName("initWithSource:injectionTime:forMainFrameOnly:"),
                        @"", (NSInteger)1, YES);

                    if (us) {
                        ((void (*)(id, SEL, id))objc_msgSend)(ucc, sel_registerName("addUserScript:"), us);
                    }
                } @catch (NSException *e) { }
            }
        }

        wvAlloc = ((id (*)(id, SEL))objc_msgSend)((id)wvC, sel_registerName("alloc"));
        web = ((id (*)(id, SEL, CGRect, id))objc_msgSend)(wvAlloc,
                       sel_registerName("initWithFrame:configuration:"),
                       CGRectMake(0, 42, cw, ch - 88), cfg);
    }
    if (!web) {
        [(UIView *)mask removeFromSuperview];
        gQQPanel = nil;
        [self setHUD:@"登录页没创建出来"];
        return;
    }

    @try {
        [(id)web setValue:@"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 "
                          @"(KHTML, like Gecko) Version/16.0 Safari/605.1.15"
                   forKey:@"customUserAgent"];
    } @catch (NSException *e) { }

    ((UIView *)web).backgroundColor = [UIColor whiteColor];
    [card addSubview:(UIView *)web];
    ((void (*)(id, SEL, id))objc_msgSend)(web, sel_registerName("loadRequest:"),
        [NSURLRequest requestWithURL:[NSURL URLWithString:@"https://y.qq.com/"]]);

    [card addSubview:ACMusicCtrlBtn(CGRectMake(12, ch - 40, (cw - 36) / 2.0, 32),
                                    @"读取登录状态", self, @selector(qqReadCookie))];
    [card addSubview:ACMusicCtrlBtn(CGRectMake(cw / 2.0 + 6, ch - 40, (cw - 36) / 2.0, 32),
                                    @"关闭", self, @selector(closeQQPanel))];

    [self setHUD:@"在里面登 QQ，登完点「读取登录状态」"];
}

- (void)closeQQPanel
{
    if (gQQPanel) {
        [(UIView *)gQQPanel removeFromSuperview];
        gQQPanel = nil;
    }
    [self refreshQQBtn];
}

- (void)refreshQQBtn
{
    if (!gQQLoginBtn) return;

    if (gMusicSrc == 1) {
        [gQQLoginBtn setTitle:(ACNELogged() ? @"网易云已登录" : @"网易云登录") forState:UIControlStateNormal];
        return;
    }
    [gQQLoginBtn setTitle:(ACQQLogged() ? @"QQ已登录" : @"QQ登录") forState:UIControlStateNormal];
}

- (void)qqSyncLogin:(void (^)(BOOL ok))done
{
    Class dsC = NSClassFromString(@"WKWebsiteDataStore");
    id store = nil, cs = nil;
    __weak ACManager *ws = self;

    if (!dsC) {
        if (done) done(NO);
        return;
    }
    store = ((id (*)(id, SEL))objc_msgSend)((id)dsC, sel_registerName("defaultDataStore"));
    cs = store ? ((id (*)(id, SEL))objc_msgSend)(store, sel_registerName("httpCookieStore")) : nil;
    if (!cs) {
        if (done) done(NO);
        return;
    }

    {
        void (^cb)(NSArray *) = ^(NSArray *arr) {
            NSString *uin = nil, *key = nil;

            for (id o in arr) {
                NSHTTPCookie *c;

                if (![o isKindOfClass:[NSHTTPCookie class]]) continue;
                c = (NSHTTPCookie *)o;

                if (!uin.length &&
                    ([c.name isEqualToString:@"uin"] || [c.name isEqualToString:@"p_uin"] ||
                     [c.name isEqualToString:@"qqmusic_uin"])) {
                    uin = c.value;
                }
                if ([c.name isEqualToString:@"qm_keyst"] || [c.name isEqualToString:@"qqmusic_key"]) {
                    key = c.value;
                }
            }

            dispatch_async(dispatch_get_main_queue(), ^{
                BOOL ok = (uin.length > 0 && key.length > 0);

                if (ok) {
                    [[NSUserDefaults standardUserDefaults] setObject:uin forKey:@"AC_qq_uin"];
                    [[NSUserDefaults standardUserDefaults] setObject:key forKey:@"AC_qq_key"];
                    [[NSUserDefaults standardUserDefaults] synchronize];
                }
                [ws refreshQQBtn];
                if (done) done(ok);
            });
        };

        ((void (*)(id, SEL, id))objc_msgSend)(cs, sel_registerName("getAllCookies:"), cb);
    }
}

- (void)qqReadCookie
{
    __weak ACManager *ws = self;

    [self qqSyncLogin:^(BOOL ok) {
        if (ok) {
            [ws closeQQPanel];
            [ws setHUD:@"QQ 已登录，搜索会走 QQ 曲库"];

            [ws closeTopSheet];
            [ws onMusicPlayer];
        } else {
            [ws setHUD:@"还没登好，页面里登完再点一次"];
        }
    }];
}

- (void)qqRefreshLogin
{
    __weak ACManager *ws = self;

    [self setHUD:@"正在刷新登录状态…"];

    [self qqSyncLogin:^(BOOL ok) {
        if (ok) {
            [ws setHUD:@"登录状态有效"];
            [ws closeQQDrawer];
            [ws closeTopSheet];
            [ws onMusicPlayer];
        } else {
            [ws qqLogout];
            [ws setHUD:@"登录已失效，请重新登录"];
        }
    }];
}

- (void)qqSearch:(NSString *)kw
{
    NSMutableCharacterSet *allow = [[NSCharacterSet URLQueryAllowedCharacterSet] mutableCopy];
    NSString *enc, *url;

    [allow removeCharactersInString:@"&=?+#%"];
    enc = [kw stringByAddingPercentEncodingWithAllowedCharacters:allow];
    url = [NSString stringWithFormat:
           @"https://c.y.qq.com/soso/fcgi-bin/client_search_cp?ct=24&qqmusic_ver=1298&new_json=1"
           @"&remoteplace=txt.yqq.song&searchid=0&t=0&aggr=1&cr=1&catZhida=1&lossless=0"
           @"&flag_qc=0&p=1&n=30&w=%@&format=json", enc ?: @""];

    [self updateMusicNow:[NSString stringWithFormat:@"QQ音乐正在搜「%@」…", kw]];

    [[[NSURLSession sharedSession] dataTaskWithRequest:ACQQReq(url, nil)
                                    completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        NSDictionary *j = ACJSONDict(d);
        NSDictionary *data = [j[@"data"] isKindOfClass:[NSDictionary class]] ? j[@"data"] : nil;
        NSDictionary *song = [data[@"song"] isKindOfClass:[NSDictionary class]] ? data[@"song"] : nil;
        NSArray *list = [song[@"list"] isKindOfClass:[NSArray class]] ? song[@"list"] : nil;
        NSMutableArray *out = [NSMutableArray array];

        for (NSDictionary *s in list) {
            NSString *mid = nil, *nm = nil;
            NSMutableArray *names = [NSMutableArray array];

            if (![s isKindOfClass:[NSDictionary class]]) continue;

            mid = [s[@"mid"] isKindOfClass:[NSString class]] ? s[@"mid"] : nil;
            if (!mid.length) {
                mid = [s[@"songmid"] isKindOfClass:[NSString class]] ? s[@"songmid"] : nil;
            }
            nm = [s[@"name"] isKindOfClass:[NSString class]] ? s[@"name"] : nil;

            if ([s[@"singer"] isKindOfClass:[NSArray class]]) {
                for (NSDictionary *a in s[@"singer"]) {
                    if ([a isKindOfClass:[NSDictionary class]] &&
                        [a[@"name"] isKindOfClass:[NSString class]]) {
                        [names addObject:a[@"name"]];
                    }
                }
            }
            if (!nm.length) continue;
        if (!mid.length) mid = nm;

            [out addObject:@{@"id": mid, @"name": nm,
                             @"artist": names.count ? [names componentsJoinedByString:@"/"] : @"未知歌手",
                             @"vip": @NO, @"src": @"qq"}];
            if (out.count >= 30) break;
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            if (!out.count) {
                [self updateMusicNow:(ACQQLogged() ? @"QQ 音乐没搜到，换个关键词"
                                                   : @"先登录 QQ 音乐再搜索")];
                return;
            }

            gMusicTracks = out;
            gMusicIndex = -1;
            gMusicMiss = 0;
            gMusicListName = [NSString stringWithFormat:@"QQ音乐：%@ · %ld 首", kw, (long)out.count];
            [self reloadMusicRows];
            [self updateMusicNow:ACMusicNowText()];
        });
    }] resume];
}

- (void)qqFetchURLFor:(NSString *)mid at:(NSInteger)i
{
    NSString *uin = ACQQNumUin();
    NSString *body;
    NSMutableURLRequest *req;

    if (!mid.length) {
        [self musicSkip:i why:nil];
        return;
    }

    body = [NSString stringWithFormat:
            @"{\"req_0\":{\"module\":\"vkey.GetVkeyServer\",\"method\":\"CgiGetVkey\","
            @"\"param\":{\"guid\":\"888888888\",\"songmid\":[\"%@\"],\"songtype\":[0],"
            @"\"uin\":\"%@\",\"loginflag\":1,\"platform\":\"20\"}},"
            @"\"comm\":{\"uin\":%@,\"format\":\"json\",\"ct\":24,\"cv\":0}}",
            mid, uin, uin];
    req = ACQQReq(@"https://u.y.qq.com/cgi-bin/musicu.fcg", body);

    [[[NSURLSession sharedSession] dataTaskWithRequest:req
                                    completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        NSDictionary *j = ACJSONDict(d);
        NSDictionary *r0 = [j[@"req_0"] isKindOfClass:[NSDictionary class]] ? j[@"req_0"] : nil;
        NSDictionary *data = [r0[@"data"] isKindOfClass:[NSDictionary class]] ? r0[@"data"] : nil;
        NSArray *mi = [data[@"midurlinfo"] isKindOfClass:[NSArray class]] ? data[@"midurlinfo"] : nil;
        NSDictionary *one = mi.count ? mi[0] : nil;
        NSString *purl = [one[@"purl"] isKindOfClass:[NSString class]] ? one[@"purl"] : nil;
        NSArray *sip = [data[@"sip"] isKindOfClass:[NSArray class]] ? data[@"sip"] : nil;
        NSString *base = sip.count ? sip[0] : @"https://ws.stream.qqmusic.qq.com/";
        NSString *u;
        NSMutableURLRequest *dr;

        if (!purl.length) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [self musicSkip:i why:@"QQ 这首要会员或没版权"];
            });
            return;
        }

        u = [purl hasPrefix:@"http"] ? purl : [base stringByAppendingString:purl];
        if ([u hasPrefix:@"http://"]) {
            u = [@"https://" stringByAppendingString:[u substringFromIndex:7]];
        }

        dr = ACMusicReq(u, nil);
        [[[NSURLSession sharedSession] dataTaskWithRequest:dr
                                        completionHandler:^(NSData *ad, NSURLResponse *ar, NSError *ae) {
            if (!ad.length) {
                dispatch_async(dispatch_get_main_queue(), ^{ [self musicSkip:i why:nil]; });
                return;
            }
            dispatch_async(dispatch_get_main_queue(), ^{ [self musicStartData:ad at:i]; });
        }] resume];
    }] resume];
}

- (void)qqLoadChart
{
    NSString *body = @"{\"comm\":{\"ct\":24,\"cv\":0},\"detail\":{\"module\":\"musicToplist.ToplistInfoServer\""
                     @",\"method\":\"GetDetail\",\"param\":{\"topId\":26,\"offset\":0,\"num\":60,"
                     @"\"period\":\"\",\"qualify\":0}}}";

    [self updateMusicNow:@"正在拉 QQ 热歌榜…"];

    [[[NSURLSession sharedSession] dataTaskWithRequest:ACQQReq(@"https://u.y.qq.com/cgi-bin/musicu.fcg", body)
                                    completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        NSDictionary *j = ACJSONDict(d);
        NSDictionary *dt = [j[@"detail"] isKindOfClass:[NSDictionary class]] ? j[@"detail"] : nil;
        NSDictionary *data = [dt[@"data"] isKindOfClass:[NSDictionary class]] ? dt[@"data"] : nil;
        NSArray *songs = [data[@"songInfoList"] isKindOfClass:[NSArray class]] ? data[@"songInfoList"] : nil;
        NSMutableArray *out = [NSMutableArray array];

        for (NSDictionary *one in songs) {
            NSString *mid = nil, *nm = nil;
            NSMutableArray *names = [NSMutableArray array];

            if (![one isKindOfClass:[NSDictionary class]]) continue;

            mid = [one[@"mid"] isKindOfClass:[NSString class]] ? one[@"mid"] : nil;
            nm = [one[@"name"] isKindOfClass:[NSString class]] ? one[@"name"] : nil;

            if ([one[@"singer"] isKindOfClass:[NSArray class]]) {
                for (NSDictionary *a in one[@"singer"]) {
                    if ([a isKindOfClass:[NSDictionary class]] &&
                        [a[@"name"] isKindOfClass:[NSString class]]) {
                        [names addObject:a[@"name"]];
                    }
                }
            }
            if (!mid.length || !nm.length) continue;

            [out addObject:@{@"id": mid, @"name": nm,
                             @"artist": names.count ? [names componentsJoinedByString:@"/"] : @"未知歌手",
                             @"vip": @NO, @"src": @"qq"}];
            if (out.count >= 60) break;
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            if (!out.count) {
                [self updateMusicNow:@"QQ 榜单没拉到，点搜索试试"];
                return;
            }

            gMusicTracks = out;
            gMusicIndex = -1;
            gMusicMiss = 0;
            gMusicListName = [NSString stringWithFormat:@"QQ热歌榜 · %ld 首", (long)out.count];
            [self reloadMusicRows];
            [self updateMusicNow:ACMusicNowText()];
        });
    }] resume];
}

- (void)qqLoadMyDiss:(BOOL)forFav
{
    NSString *url = [NSString stringWithFormat:
        @"https://c.y.qq.com/rsc/fcgi-bin/fcg_user_created_diss?hostuin=%@&sin=0&size=100"
        @"&format=json&inCharset=GB2312&outCharset=utf-8&notice=0&platform=yqq.json&needNewCode=0"
        @"&uin=%@&g_tk=%ld", ACQQNumUin(), ACQQNumUin(), (long)ACQQGTK()];

    [self updateMusicNow:@"正在拉我的歌单…"];

    [[[NSURLSession sharedSession] dataTaskWithRequest:ACQQReq(url, nil)
                                    completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        NSDictionary *j = ACJSONDict(d);
        NSDictionary *data = [j[@"data"] isKindOfClass:[NSDictionary class]] ? j[@"data"] : nil;
        NSArray *list = nil;
        NSMutableArray *out = [NSMutableArray array];
        NSString *favId = nil;

        if ([data[@"disslist"] isKindOfClass:[NSArray class]]) list = data[@"disslist"];
        else if ([data[@"list"] isKindOfClass:[NSArray class]]) list = data[@"list"];

        for (NSDictionary *o in list) {
            NSString *did = nil, *nm = nil, *cnt = nil;

            if (![o isKindOfClass:[NSDictionary class]]) continue;

            if ([o[@"dissid"] isKindOfClass:[NSString class]] || [o[@"dissid"] isKindOfClass:[NSNumber class]]) {
                did = [o[@"dissid"] description];
            } else if (o[@"dirid"]) {
                did = [NSString stringWithFormat:@"dir:%@", [o[@"dirid"] description]];
            }
            nm = [o[@"dissname"] isKindOfClass:[NSString class]] ? o[@"dissname"] : nil;
            if (!nm.length) nm = [o[@"diss_name"] isKindOfClass:[NSString class]] ? o[@"diss_name"] : nil;
            if (!nm.length) nm = @"未命名歌单";

            if (o[@"song_cnt"] || o[@"songnum"]) {
                cnt = [NSString stringWithFormat:@"%@", o[@"song_cnt"] ?: o[@"songnum"]];
            }
            if (!did.length) continue;

            [out addObject:@{@"id": did, @"name": nm, @"cnt": cnt ?: @"?"}];
            if (!favId && [nm rangeOfString:@"我喜欢"].location != NSNotFound) favId = did;
        }

        gQQDissList = out;

        dispatch_async(dispatch_get_main_queue(), ^{
            if (!out.count) {
                [self updateMusicNow:@"你这边没有自建歌单，先给你开了「我喜欢」"];
                [self qqLoadFav];
                return;
            }
            if (forFav) {
                if (favId.length) {
                    [self qqLoadDiss:favId title:@"我喜欢"];
                } else {
                    [self updateMusicNow:@"歌单里没有「我喜欢」这一栏"];
                }
            } else {
                [self qqShowCollect];
            }
        });
    }] resume];
}

- (void)qqLoadDissViaApi:(NSString *)disstid dirid:(NSString *)dirid title:(NSString *)title
{
    NSString *uin = ACQQNumUin();
    NSString *key = ACQQKey();
    NSString *body;

    if (!uin.length || !key.length || !disstid.length) {
        [self updateMusicNow:@"这个歌单没拉到歌"];
        return;
    }

    body = [NSString stringWithFormat:
            @"{\"comm\":{\"ct\":24,\"cv\":0,\"format\":\"json\",\"uin\":\"o%@\",\"authst\":\"%@\",\"tmeAppID\":\"qqmusic\"},"
            @"\"req_1\":{\"module\":\"music.srfDissInfo.DissInfo\",\"method\":\"CgiGetDiss\","
            @"\"param\":{\"disstid\":\"%@\",%@\"tag\":0,\"order\":0,"
            @"\"song_begin\":0,\"song_num\":100,\"onlysonglist\":0,\"uin\":\"o%@\"}}}",
            uin, key, disstid,
            (dirid.length ? [NSString stringWithFormat:@"\"dirid\":%@,", dirid] : @""),
            uin];

    [[[NSURLSession sharedSession] dataTaskWithRequest:ACQQReq(@"https://u.y.qq.com/cgi-bin/musicu.fcg", body)
        completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        NSString *t = d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : nil;
        NSMutableArray *out = t.length ? [self qqFavRowsFromJson:t] : nil;

        dispatch_async(dispatch_get_main_queue(), ^{
            if (!out.count) {
                NSString *snip = t.length ? t : @"接口没回内容";

                if (snip.length > 160) snip = [snip substringToIndex:160];
                ACQQFavNote([NSString stringWithFormat:@"歌单接口：%@", snip]);
                [self updateMusicNow:@"这个歌单没拉到歌"];
                return;
            }

            gMusicTracks = out;
            gMusicIndex = -1;
            gMusicMiss = 0;
            gMusicListName = [NSString stringWithFormat:@"%@ · %ld 首", title ?: @"歌单", (long)out.count];
            [self reloadMusicRows];
            [self updateMusicNow:ACMusicNowText()];
        });
    }] resume];
}

- (void)onGuessLike
{
    if (gMusicSrc == 1) {
        [self neDaily];
        return;
    }
    [self qqGuessLike];
}

- (void)qqGuessLike
{
    if (!ACQQLogged()) {
        [self setHUD:@"先在「QQ登录」里登一下，猜你喜欢才是你的口味"];
        [self onQQLogin];
        return;
    }

    [self updateMusicNow:@"正在按你的口味挑歌…"];

    gGuessAcc = [NSMutableArray array];
    gGuessSeen = [NSMutableSet set];

    /* 99 是你的个性化猜你喜欢，后面几个是公共频道，凑不够时轮流用 */
    [self qqGuessRound:99 tries:0];
}

- (void)qqGuessRound:(NSInteger)rid tries:(NSInteger)tries
{
    NSString *uin = ACQQNumUin();
    NSString *key = ACQQKey();
    NSString *body;
    NSInteger before;

    if (!gGuessAcc) gGuessAcc = [NSMutableArray array];
    if (!gGuessSeen) gGuessSeen = [NSMutableSet set];

    before = (NSInteger)gGuessAcc.count;

    if (before >= 30 || tries >= 9) {
        [self qqGuessFinish];
        return;
    }

    body = [NSString stringWithFormat:
            @"{\"comm\":{\"ct\":24,\"cv\":0,\"format\":\"json\",\"guid\":\"888888888\","
            @"\"uin\":\"o%@\",\"authst\":\"%@\",\"tmeAppID\":\"qqmusic\"},"
            @"\"req_0\":{\"module\":\"music.radioProxy.MbTrackRadioSvr\",\"method\":\"get_radio_track\","
            @"\"param\":{\"id\":%ld,\"num\":30,\"tagid\":\"0\",\"is_tag\":0}}}",
            uin, key, (long)rid];

    [[[NSURLSession sharedSession] dataTaskWithRequest:ACQQReq(@"https://u.y.qq.com/cgi-bin/musicu.fcg", body)
        completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        id root = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:NULL] : nil;
        NSMutableArray *rows = [root isKindOfClass:[NSDictionary class]] ? ACQQRadioRows(root) : nil;

        dispatch_async(dispatch_get_main_queue(), ^{
            NSInteger got = 0;

            if (!gGuessAcc) gGuessAcc = [NSMutableArray array];
            if (!gGuessSeen) gGuessSeen = [NSMutableSet set];

            for (NSDictionary *one in rows) {
                NSString *k = one[@"id"];

                if (![k isKindOfClass:[NSString class]] || !k.length) continue;
                if ([gGuessSeen containsObject:k]) continue;
                [gGuessSeen addObject:k];
                [gGuessAcc addObject:one];
                got++;
                if (gGuessAcc.count >= 30) break;
            }

            if (gGuessAcc.count >= 30 || tries + 1 >= 9) {
                [self qqGuessFinish];
                return;
            }

            {
                NSInteger next = rid;

                if (got == 0) {
                    /* 这一路没新歌了，换下一个频道 */
                    if (rid == 99) next = 101;
                    else if (rid == 101) next = 100;
                    else if (rid == 100) next = 103;
                    else next = 99;
                }
                [self updateMusicNow:[NSString stringWithFormat:@"正在按你的口味挑歌… %ld/%d",
                                      (long)gGuessAcc.count, 30]];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                    [self qqGuessRound:next tries:tries + 1];
                });
            }
        });
    }] resume];
}

- (void)qqGuessFinish
{
    NSArray *rows = gGuessAcc;

    if (!rows.count) {
        [self updateMusicNow:@"猜你喜欢暂时拉不到，等下再点一次"];
        return;
    }
    if (rows.count > 30) rows = [rows subarrayWithRange:NSMakeRange(0, 30)];

    gMusicTracks = [rows mutableCopy];
    gMusicIndex = -1;
    gMusicMiss = 0;
    gMusicListName = [NSString stringWithFormat:@"猜你喜欢 · %ld 首", (long)rows.count];
    [self reloadMusicRows];
    [self updateMusicNow:ACMusicNowText()];
}

static NSMutableArray *ACNEDailyRows(NSDictionary *j)
{
    NSMutableArray *out = [NSMutableArray array];
    id d = j[@"data"];
    id arr = nil;

    if ([d isKindOfClass:[NSDictionary class]]) arr = ((NSDictionary *)d)[@"dailySongs"];
    if (![arr isKindOfClass:[NSArray class]]) arr = j[@"recommendations"];
    if (![arr isKindOfClass:[NSArray class]] && [d isKindOfClass:[NSDictionary class]]) {
        arr = ((NSDictionary *)d)[@"recommendations"];
    }
    if (![arr isKindOfClass:[NSArray class]]) return out;

    for (id one in (NSArray *)arr) {
        NSDictionary *t;

        if (![one isKindOfClass:[NSDictionary class]]) continue;
        t = ACNETrack(one);
        if (t) [out addObject:t];
        if (out.count >= 50) break;
    }
    return out;
}

- (void)neDaily
{
    if (!ACNELogged()) {
        [self setHUD:@"每日推荐要登录网易云"];
        [self onNELogin];
        return;
    }
    [self updateMusicNow:@"正在拉网易云每日推荐…"];
    [self neDailyPost:NO];
}

- (void)neDailyPost:(BOOL)post
{
    NSString *url = @"https://music.163.com/api/v3/discovery/recommend/songs";

    [[[NSURLSession sharedSession] dataTaskWithRequest:ACMusicReq(url, post ? @"{}" : nil)
        completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        NSMutableArray *out = ACNEDailyRows(ACJSONDict(d));

        if (!out.count) {
            if (!post) {
                dispatch_async(dispatch_get_main_queue(), ^{ [self neDailyPost:YES]; });
            } else {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self updateMusicNow:@"每日推荐没拉到，先给你猜你喜欢"];
                    [self neGuessLike];
                });
            }
            return;
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            gMusicTracks = out;
            gMusicIndex = -1;
            gMusicMiss = 0;
            gMusicListName = [NSString stringWithFormat:@"每日推荐 · %ld 首", (long)out.count];
            [self reloadMusicRows];
            [self updateMusicNow:ACMusicNowText()];
        });
    }] resume];
}

- (void)neGuessLike
{
    NSString *url = @"https://music.163.com/api/personalized/newsong?limit=30";

    [self updateMusicNow:@"正在按你的口味挑歌…"];
    [[[NSURLSession sharedSession] dataTaskWithRequest:ACMusicReq(url, nil)
        completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        NSDictionary *j = ACJSONDict(d);
        NSArray *res = [j[@"result"] isKindOfClass:[NSArray class]] ? j[@"result"] : nil;
        NSMutableArray *out = [NSMutableArray array];

        for (NSDictionary *one in res) {
            NSDictionary *s = [one[@"song"] isKindOfClass:[NSDictionary class]] ? one[@"song"] : one;
            NSDictionary *t = ACTrackFromSong(s);

            if (t) [out addObject:t];
            if (out.count >= 30) break;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!out.count) {
                [self updateMusicNow:@"猜你喜欢暂时拉不到，等下再点一次"];
                return;
            }
            gMusicTracks = out;
            gMusicIndex = -1;
            gMusicMiss = 0;
            gMusicListName = [NSString stringWithFormat:@"猜你喜欢 · %ld 首", (long)out.count];
            [self reloadMusicRows];
            [self updateMusicNow:ACMusicNowText()];
        });
    }] resume];
}

- (void)qqLoadDiss:(NSString *)disstid title:(NSString *)title
{
    NSString *url;

    if (!disstid.length) return;

    if ([disstid hasPrefix:@"dir:"]) {
        [self updateMusicNow:[NSString stringWithFormat:@"正在打开「%@」…", title ?: @"歌单"]];
        [self qqLoadDissViaApi:ACQQNumUin()
                        dirid:[disstid substringFromIndex:4]
                        title:title];
        return;
    }

    url = [NSString stringWithFormat:
        @"https://c.y.qq.com/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg?type=1&json=1&utf8=1"
        @"&onlysong=0&disstid=%@&format=json&g_tk=%ld&loginUin=%@&hostUin=0&inCharset=utf8"
        @"&outCharset=utf-8&notice=0&platform=yqq.json&needNewCode=0",
        disstid, (long)ACQQGTK(), ACQQNumUin()];

    [self updateMusicNow:[NSString stringWithFormat:@"正在打开「%@」…", title ?: @"歌单"]];

    [[[NSURLSession sharedSession] dataTaskWithRequest:ACQQReq(url, nil)
                                    completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        NSDictionary *j = ACJSONDict(d);
        NSArray *cd = [j[@"cdlist"] isKindOfClass:[NSArray class]] ? j[@"cdlist"] : nil;
        NSDictionary *one = cd.count ? cd[0] : nil;
        NSArray *songs = [one[@"songlist"] isKindOfClass:[NSArray class]] ? one[@"songlist"] : nil;
        NSMutableArray *out = [NSMutableArray array];

        for (NSDictionary *s in songs) {
            NSString *mid = nil, *nm = nil;
            NSMutableArray *names = [NSMutableArray array];

            if (![s isKindOfClass:[NSDictionary class]]) continue;

            mid = [s[@"mid"] isKindOfClass:[NSString class]] ? s[@"mid"] : nil;
            nm = [s[@"name"] isKindOfClass:[NSString class]] ? s[@"name"] : nil;

            if ([s[@"singer"] isKindOfClass:[NSArray class]]) {
                for (NSDictionary *a in s[@"singer"]) {
                    if ([a isKindOfClass:[NSDictionary class]] &&
                        [a[@"name"] isKindOfClass:[NSString class]]) {
                        [names addObject:a[@"name"]];
                    }
                }
            }
            if (!mid.length || !nm.length) continue;

            [out addObject:@{@"id": mid, @"name": nm,
                             @"artist": names.count ? [names componentsJoinedByString:@"/"] : @"未知歌手",
                             @"vip": @NO, @"src": @"qq"}];
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            if (!out.count) {
                if ([title isEqualToString:@"我喜欢"]) {

                    [self qqFavAltWithUin:disstid];
                    return;
                }
                [self qqLoadDissViaApi:disstid dirid:nil title:title];
                return;
            }

            gMusicTracks = out;
            gMusicIndex = -1;
            gMusicMiss = 0;
            gMusicListName = [NSString stringWithFormat:@"%@ · %ld 首", title ?: @"歌单", (long)out.count];
            [self reloadMusicRows];
            [self updateMusicNow:ACMusicNowText()];
        });
    }] resume];
}

static NSArray *ACQQSongArray(NSDictionary *j)
{
    id v;

    if (![j isKindOfClass:[NSDictionary class]]) return nil;

    {
        NSArray *paths = @[@"req_1.data.dirinfo.songlist", @"req_1.data.songlist",
                           @"data.dirinfo.songlist", @"data.songlist", @"data.list",
                           @"songlist", @"data.dissinfo.songlist"];

        for (NSString *p in paths) {
            NSArray *ks = [p componentsSeparatedByString:@"."];
            v = j;

            for (NSString *k in ks) {
                if (![v isKindOfClass:[NSDictionary class]]) { v = nil; break; }
                v = v[k];
            }
            if ([v isKindOfClass:[NSArray class]] && [v count]) return v;
        }
    }

    v = j[@"cdlist"];
    if ([v isKindOfClass:[NSArray class]] && [v count]) {
        id one = v[0];

        if ([one isKindOfClass:[NSDictionary class]] &&
            [one[@"songlist"] isKindOfClass:[NSArray class]] &&
            [one[@"songlist"] count]) {
            return one[@"songlist"];
        }
    }

    return nil;
}

static void ACQQFavNote(NSString *s)
{
    if (!s.length) return;
    if (!gQQFavNotes) gQQFavNotes = [NSMutableString string];

    [gQQFavNotes appendFormat:@"%@\n", s];
}

static NSString *ACQQKeysBrief(id data, NSInteger max)
{
    NSString *ks;

    if (![data isKindOfClass:[NSDictionary class]]) return @"—";
    ks = [[(NSDictionary *)data allKeys] componentsJoinedByString:@","];
    if (ks.length > max) ks = [ks substringToIndex:max];
    return ks.length ? ks : @"空";
}

static NSInteger ACQQSongScore(NSDictionary *o)
{
    NSInteger sc = 0;

    if ([o[@"mid"] isKindOfClass:[NSString class]] || [o[@"songmid"] isKindOfClass:[NSString class]]) sc++;
    if ([o[@"name"] isKindOfClass:[NSString class]] || [o[@"title"] isKindOfClass:[NSString class]] ||
        [o[@"songname"] isKindOfClass:[NSString class]]) sc++;
    if ([o[@"interval"] isKindOfClass:[NSNumber class]] || [o[@"songid"] isKindOfClass:[NSNumber class]]) sc++;
    if ([o[@"album"] isKindOfClass:[NSDictionary class]] || [o[@"albumname"] isKindOfClass:[NSString class]]) sc++;
    if ([o[@"singer"] isKindOfClass:[NSArray class]] || [o[@"singer"] isKindOfClass:[NSString class]]) sc++;
    if ([o[@"file"] isKindOfClass:[NSDictionary class]]) sc++;
    return sc;
}

static NSArray *ACQQDeepSongs(id node, NSInteger depth, NSInteger *best)
{
    if (depth > 7 || !node) return nil;

    if ([node isKindOfClass:[NSArray class]]) {
        NSArray *arr = node;
        id first = [arr firstObject];

        if ([first isKindOfClass:[NSDictionary class]] && arr.count) {
            NSInteger sc = ACQQSongScore(first);

            if (sc >= 3 && sc > *best) {
                *best = sc;
                return arr;
            }
        }
        {
            NSArray *cur = nil;

            for (id x in arr) {
                NSArray *r = ACQQDeepSongs(x, depth + 1, best);

                if (r) cur = r;
            }
            return cur;
        }
    }

    if ([node isKindOfClass:[NSDictionary class]]) {
        NSArray *cur = nil;

        for (id k in [(NSDictionary *)node allKeys]) {
            NSArray *r = ACQQDeepSongs([(NSDictionary *)node objectForKey:k], depth + 1, best);

            if (r) cur = r;
        }
        return cur;
    }
    return nil;
}

static NSArray *ACQQSongsAnywhere(NSDictionary *j)
{
    NSInteger best = 0;
    NSArray *r = ACQQDeepSongs(j, 0, &best);

    return r.count ? r : nil;
}

static NSMutableArray *ACQQSongRows(NSArray *songs)
{
    NSMutableArray *out = [NSMutableArray array];

    for (NSDictionary *o in songs) {
        NSString *mid = nil, *nm = nil;
        NSMutableArray *names = [NSMutableArray array];

        if (![o isKindOfClass:[NSDictionary class]]) continue;

        mid = [o[@"mid"] isKindOfClass:[NSString class]] ? o[@"mid"] : nil;
        if (!mid.length) mid = [o[@"songmid"] isKindOfClass:[NSString class]] ? o[@"songmid"] : nil;
        if (!mid.length && [o[@"songid"] isKindOfClass:[NSNumber class]]) {
            mid = [NSString stringWithFormat:@"%@", o[@"songid"]];
        }
        if (!mid.length && [o[@"strMediaMid"] isKindOfClass:[NSString class]]) {
            mid = o[@"strMediaMid"];
        }

        nm = [o[@"name"] isKindOfClass:[NSString class]] ? o[@"name"] : nil;
        if (!nm.length) nm = [o[@"title"] isKindOfClass:[NSString class]] ? o[@"title"] : nil;
        if (!nm.length) nm = [o[@"songname"] isKindOfClass:[NSString class]] ? o[@"songname"] : nil;

        if ([o[@"singer"] isKindOfClass:[NSArray class]]) {
            for (NSDictionary *a in o[@"singer"]) {
                if ([a isKindOfClass:[NSDictionary class]] &&
                    [a[@"name"] isKindOfClass:[NSString class]]) {
                    [names addObject:a[@"name"]];
                }
            }
        }
        if (!names.count && [o[@"singer"] isKindOfClass:[NSString class]]) {
            if ([o[@"singer"] length]) [names addObject:o[@"singer"]];
        }
        if (!mid.length || !nm.length) continue;

        [out addObject:@{@"id": mid, @"name": nm,
                         @"artist": names.count ? [names componentsJoinedByString:@"/"] : @"未知歌手",
                         @"vip": @NO, @"src": @"qq"}];
        if (out.count >= 100) break;
    }

    return out;
}

- (void)qqFavAltWithUin:(NSString *)uin
{
    [self qqFavStage:1 uin:uin];
}

- (void)qqReadLiveCookies:(void (^)(BOOL ok))done
{
    Class storeC = NSClassFromString(@"WKWebsiteDataStore");
    id store = nil, jar = nil;

    if (!storeC) {
        dlopen("/System/Library/Frameworks/WebKit.framework/WebKit", RTLD_LAZY);
        storeC = NSClassFromString(@"WKWebsiteDataStore");
    }
    if (storeC && [storeC respondsToSelector:sel_registerName("defaultDataStore")]) {
        store = ((id (*)(id, SEL))objc_msgSend)(storeC, sel_registerName("defaultDataStore"));
    }
    if (!store || ![store respondsToSelector:sel_registerName("httpCookieStore")]) {
        if (done) done(NO);
        return;
    }
    jar = ((id (*)(id, SEL))objc_msgSend)(store, sel_registerName("httpCookieStore"));
    if (!jar || ![jar respondsToSelector:sel_registerName("getAllCookies:")]) {
        if (done) done(NO);
        return;
    }

    ((void (*)(id, SEL, id))objc_msgSend)(jar, sel_registerName("getAllCookies:"),
        ^(NSArray *cookies) {
        NSString *uin = nil, *key = nil, *musicKey = nil, *pSkey = nil;
        NSMutableArray *pairs = [NSMutableArray array];
        id c;

        for (c in cookies) {
            if (![c respondsToSelector:sel_registerName("name")]) continue;
            {
                NSString *n = ((id (*)(id, SEL))objc_msgSend)(c, sel_registerName("name"));
                NSString *v = ((id (*)(id, SEL))objc_msgSend)(c, sel_registerName("value"));
                NSString *dom = [c respondsToSelector:sel_registerName("domain")]
                              ? ((id (*)(id, SEL))objc_msgSend)(c, sel_registerName("domain")) : @"";

                if (![n isKindOfClass:[NSString class]] || ![v isKindOfClass:[NSString class]]) continue;
                if ([dom rangeOfString:@"qq.com"].location == NSNotFound) continue;
                if (!v.length) continue;

                if ([n isEqualToString:@"uin"]) uin = v;
                else if ([n isEqualToString:@"qm_keyst"]) key = v;
                else if ([n isEqualToString:@"qqmusic_key"]) musicKey = v;
                else if ([n isEqualToString:@"p_skey"]) pSkey = v;
                [pairs addObject:[NSString stringWithFormat:@"%@=%@", n, v]];
            }
        }

        if (key.length) {
            [[NSUserDefaults standardUserDefaults] setObject:key forKey:@"AC_qq_key"];
        }
        if (uin.length) {
            NSString *num = uin;
            if ([num hasPrefix:@"o"]) num = [num substringFromIndex:1];
            if (num.length) [[NSUserDefaults standardUserDefaults] setObject:num forKey:@"AC_qq_uin"];
        }
        if (pSkey.length) {
            [[NSUserDefaults standardUserDefaults] setObject:pSkey forKey:@"AC_qq_pskey"];
        }

        gQQCookieCount = (NSInteger)pairs.count;

        if (key.length || musicKey.length) {
            gQQCookieLive = [pairs componentsJoinedByString:@"; "];
            gQQCookieAt = CFAbsoluteTimeGetCurrent();
            if (done) done(YES);
            return;
        }

        gQQCookieLive = nil;
        if (done) done(NO);
    });
}

- (void)qqWebEval:(NSString *)js done:(void (^)(id r))done
{
    id wv = gQQFavWeb;

    if (!wv) wv = gQQHiddenWV;
    if (!wv || !js.length) {
        if (done) done(nil);
        return;
    }

    @try {
        ((void (*)(id, SEL, id, id))objc_msgSend)(wv, sel_registerName("evaluateJavaScript:completionHandler:"),
            js, ^(id result, NSError *err) {
            if (done) done(result);
        });
    } @catch (NSException *e) {
        if (done) done(nil);
    }
}

- (void)qqFavViaWeb:(NSString *)uin
{
    Class wvC = NSClassFromString(@"WKWebView");
    Class cfC = NSClassFromString(@"WKWebViewConfiguration");
    CGRect sb = ACScreenBounds();
    UIView *mask, *card, *top;
    id web;
    CGFloat cw, ch;
    UILabel *tt;

    if (gQQFavPanel) {
        [self qqFavPanelClose];
        return;
    }

    if (!wvC || !cfC) {
        dlopen("/System/Library/Frameworks/WebKit.framework/WebKit", RTLD_LAZY);
        wvC = NSClassFromString(@"WKWebView");
        cfC = NSClassFromString(@"WKWebViewConfiguration");
    }
    if (!wvC || !cfC || !self.window) {
        [self qqFavGiveUp];
        return;
    }

    cw = MIN(sb.size.width - 24, 430);
    ch = MIN(sb.size.height - 120, 600);

    mask = [[UIView alloc] initWithFrame:sb];
    mask.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.55];
    mask.tag = 9992;
    [self.window.rootViewController.view addSubview:mask];
    gQQFavPanel = mask;
    gQQFavReading = NO;
    gQQFavAccum = nil;
    gQQFavPage = 0;
    gQQFavScrolled = NO;
    gQQFavApiSent = NO;

    card = [[UIView alloc] initWithFrame:CGRectMake((sb.size.width - cw) / 2.0,
                                                    (sb.size.height - ch) / 2.0, cw, ch)];
    ACGlassify(card, 22);
    card.layer.masksToBounds = YES;
    [mask addSubview:card];

    top = [[UIView alloc] initWithFrame:CGRectMake(0, 0, cw, 42)];
    top.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.05];
    [card addSubview:top];

    tt = [self label:@"从网页读「我喜欢」" size:13 color:[UIColor whiteColor] bold:YES];
    tt.frame = CGRectMake(14, 12, cw - 28, 18);
    [top addSubview:tt];

    {
        id cfg = ((id (*)(id, SEL))objc_msgSend)((id)cfC, sel_registerName("alloc"));
        id wvAlloc;

        cfg = ((id (*)(id, SEL))objc_msgSend)(cfg, sel_registerName("init"));
        wvAlloc = ((id (*)(id, SEL))objc_msgSend)((id)wvC, sel_registerName("alloc"));
        web = ((id (*)(id, SEL, CGRect, id))objc_msgSend)(wvAlloc,
                   sel_registerName("initWithFrame:configuration:"),
                   CGRectMake(0, 42, cw, ch - 88), cfg);
    }
    if (!web) {
        [self qqFavPanelClose];
        [self qqFavGiveUp];
        return;
    }

    @try {
        [(id)web setValue:@"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 "
                          @"(KHTML, like Gecko) Version/16.0 Safari/605.1.15"
                   forKey:@"customUserAgent"];
    } @catch (NSException *e) { }

    ((UIView *)web).backgroundColor = [UIColor whiteColor];
    [card addSubview:(UIView *)web];
    gQQFavWeb = web;

    ((void (*)(id, SEL, id))objc_msgSend)(web, sel_registerName("loadRequest:"),
        [NSURLRequest requestWithURL:[NSURL URLWithString:@"https://y.qq.com/n/ryqq/profile/like/song"]]);

    [card addSubview:ACMusicCtrlBtn(CGRectMake(12, ch - 40, (cw - 36) / 2.0, 32),
                                    @"读这一页", self, @selector(onFavReadPage))];
    [card addSubview:ACMusicCtrlBtn(CGRectMake(cw / 2.0 + 6, ch - 40, (cw - 36) / 2.0, 32),
                                    @"关掉", self, @selector(onFavPanelCloseTap))];

    [self updateMusicNow:@"网页打开中，等它显示列表…"];
    [self qqFavTitlePoll:0 uin:uin];
}

- (void)onFavReadPage
{
    [self qqFavTitlePoll:0 uin:ACQQNumUin()];
}

- (void)onFavPanelCloseTap
{
    [self qqFavPanelClose];
    [self updateMusicNow:@"网页窗已关掉"];
}

- (void)qqFavPanelClose
{
    UIView *p = gQQFavPanel;

    gQQFavReading = NO;
    id web = gQQFavWeb;

    gQQFavPanel = nil;

    @try {
        if (web) ((void (*)(id, SEL))objc_msgSend)(web, sel_registerName("stopLoading"));
    } @catch (NSException *e) { }

    [(UIView *)p removeFromSuperview];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ gQQFavWeb = nil; });
}

- (void)qqFavTitlePoll:(NSInteger)step uin:(NSString *)uin
{
    if (!gQQFavWeb) return;
    if (step >= 22) {
        ACQQFavNote(@"22 次都没读到链接");
        [self qqFavGiveUp];
        return;
    }

    if (step <= 10) {

        if (!gQQFavApiSent) {
            gQQFavApiSent = YES;
            [self qqFavApiStart:uin];
        }
        [self qqFavApiPoll:step uin:uin];
        return;
    }

    [self qqFavDomRead:step uin:uin];
}

- (void)qqFavApiStart:(NSString *)uin
{

    NSString *js =
        @"(function(){"
        @"if(window.__acFav){return 'skip';}"
        @"window.__acFav='';"
        @"var res=[],e,i,n;"
        @"try{e=performance.getEntriesByType('resource');}catch(x){e=[];}"
        @"for(i=0;i<e.length;i++){"
        @"n=e[i].name||'';"
        @"if(n.indexOf('fcg')>=0||n.indexOf('musicu')>=0||n.indexOf('/fav/')>=0||n.indexOf('like')>=0){res.push(n);}"
        @"}"
        @"if(!res.length){"
        @"res.push('https://c.y.qq.com/fav/fcgi-bin/fcg_get_profile_order_asset.fcg"
        @"?ct=20&cid=205360956&userid=UINX&reqtype=3&sin=0&ein=100&format=json');"
        @"}"
        @"var list=res.slice(0,4),out=[],k=0;"
        @"function big(u){return u.replace(/([?&](ein|num|song_num|size|count|n|limit)=)\\d+/g,"
        @"function(a,b,c){return b+'100';});}"
        @"function step(){"
        @"if(k>=list.length){window.__acFav='DONE:'+out.join('@@@');return;}"
        @"var u=big(list[k]);k++;"
        @"fetch(u,{credentials:'include'})"
        @".then(function(r){return r.text()})"
        @".then(function(t){out.push('URL '+u+'\\n'+t.substring(0,1500));step();})"
        @"['catch'](function(x){out.push('ERR '+u);step();});"
        @"}"
        @"step();"
        @"return 'go';"
        @"})()";

    js = [js stringByReplacingOccurrencesOfString:@"UINX" withString:uin];

    [self qqWebEval:js done:^(id r) {}];
}

- (void)qqFavApiPoll:(NSInteger)step uin:(NSString *)uin
{
    [self qqWebEval:@"(function(){try{return window.__acFav||'';}catch(e){return '';}})()"
               done:^(id r) {
        NSString *v = [r isKindOfClass:[NSString class]] ? [(NSString *)r copy] : nil;

        dispatch_async(dispatch_get_main_queue(), ^{
            if (!gQQFavPanel) return;

            if ([v hasPrefix:@"DONE:"]) {
                NSArray *blocks = [[v substringFromIndex:5] componentsSeparatedByString:@"@@@"];
                NSString *b;

                for (b in blocks) {
                    NSMutableArray *rows = [self qqFavRowsFromJson:b];

                    if (rows.count) {
                        [self qqFavApplyRows:rows];
                        [self qqFavPanelClose];
                        return;
                    }
                }

                ACQQFavNote(@"页面调的接口都没给歌，下面是它们各自的原文");
                for (b in blocks) {
                    NSString *snip = b;

                    if (snip.length > 240) snip = [snip substringToIndex:240];
                    ACQQFavNote(snip);
                }
                [self qqFavDomRead:11 uin:uin];
                return;
            }

            if (v.length > 2 && ([v hasPrefix:@"R:"] || [v hasPrefix:@"E:"])) {
                if ([v hasPrefix:@"E:"]) {
                    ACQQFavNote(@"接口没发出去");
                    [self qqFavDomRead:7 uin:uin];
                    return;
                }

                NSMutableArray *rows = [self qqFavRowsFromJson:[v substringFromIndex:2]];

                if (rows.count) {
                    [self qqFavApplyRows:rows];
                    [self qqFavPanelClose];
                    return;
                }

                ACQQFavNote(@"接口没给歌（见下一行原文）");
                {
                    NSString *snip = [v substringFromIndex:2];
                    if (snip.length > 260) snip = [snip substringToIndex:260];
                    ACQQFavNote([NSString stringWithFormat:@"接口原文：%@", snip]);
                }
                [self qqFavDomRead:7 uin:uin];
                return;
            }

            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ [self qqFavTitlePoll:step + 1 uin:uin]; });
        });
    }];
}

- (NSMutableArray *)qqFavRowsFromJson:(NSString *)text
{
    NSMutableArray *rows = [NSMutableArray array];
    {
        NSRange a = [text rangeOfString:@"{"];
        NSRange b = [text rangeOfString:@"}" options:NSBackwardsSearch];

        if (a.location != NSNotFound && b.location != NSNotFound && b.location > a.location) {
            text = [text substringWithRange:NSMakeRange(a.location, b.location - a.location + 1)];
        }
    }

    NSData *d = [text dataUsingEncoding:NSUTF8StringEncoding];
    id root = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:NULL] : nil;

    if (![root isKindOfClass:[NSDictionary class]]) return rows;

    NSMutableArray *bags = [NSMutableArray array];
    id r0 = ((NSDictionary *)root)[@"req_0"];
    id r1 = ((NSDictionary *)root)[@"req_1"];

    if ([((NSDictionary *)root)[@"data"] isKindOfClass:[NSDictionary class]]) [bags addObject:((NSDictionary *)root)[@"data"]];
    if ([r0 isKindOfClass:[NSDictionary class]] && [r0[@"data"] isKindOfClass:[NSDictionary class]]) [bags addObject:r0[@"data"]];
    if ([r1 isKindOfClass:[NSDictionary class]] && [r1[@"data"] isKindOfClass:[NSDictionary class]]) [bags addObject:r1[@"data"]];

    id data = bags.count ? bags[0] : nil;
    id list = nil;

    if ([data isKindOfClass:[NSDictionary class]]) {
        NSString *k;

        for (k in @[@"songlist", @"songList", @"list", @"song_list"]) {
            if ([data[k] isKindOfClass:[NSArray class]]) { list = data[k]; break; }
        }
    }

    if (![list isKindOfClass:[NSArray class]]) {
        id bg;

        for (bg in bags) {
            NSString *k;

            for (k in @[@"songlist", @"songList", @"list", @"song_list"]) {
                if ([bg[k] isKindOfClass:[NSArray class]]) { list = bg[k]; break; }
            }
            if ([list isKindOfClass:[NSArray class]]) break;
        }
    }

    if ([list isKindOfClass:[NSArray class]]) {
        id it;

        for (it in (NSArray *)list) {
            if (![it isKindOfClass:[NSDictionary class]]) continue;

            NSDictionary *o = it;
            NSString *mid = o[@"songmid"];
            NSString *name = o[@"songname"] ?: o[@"name"];
            NSString *ar = o[@"singername"];

            if (![mid isKindOfClass:[NSString class]]) mid = o[@"mid"];
            if (![mid isKindOfClass:[NSString class]] || !mid.length) continue;
            if (![name isKindOfClass:[NSString class]]) name = @"未知歌曲";
            if (![ar isKindOfClass:[NSString class]] || !ar.length) {
                id sg = o[@"singer"];

                if ([sg isKindOfClass:[NSArray class]] && [(NSArray *)sg count]) {
                    id s0 = [(NSArray *)sg firstObject];

                    if ([s0 isKindOfClass:[NSDictionary class]] && [s0[@"name"] isKindOfClass:[NSString class]]) ar = s0[@"name"];
                }
            }
            if (![ar isKindOfClass:[NSString class]] || !ar.length) ar = @"未知歌手";

            BOOL vip = ACQQPayVip(o);

            if ([o[@"action"] isKindOfClass:[NSDictionary class]] &&
                [o[@"action"][@"msg"] integerValue] == 3) vip = YES;

            if (name.length > 60) name = [name substringToIndex:60];
            if (ar.length > 24) ar = [ar substringToIndex:24];
            [rows addObject:@{@"id": mid, @"name": name, @"artist": ar,
                              @"vip": @(vip), @"src": @"qq"}];
            if (rows.count >= 200) break;
        }
    }

    return rows;
}

- (void)qqFavDomRead:(NSInteger)step uin:(NSString *)uin
{
    NSString *js =
        @"(function(){"
        @"var as=document.querySelectorAll('a[href*=\"/song/\"],a[href*=\"songDetail/\"]');"
        @"if(!as.length){return 'TXT:'+((document.body&&document.body.innerText)?document.body.innerText.substring(0,600):'');}"
        @"var o=[],i,a,h,r,t;"
        @"for(i=0;i<as.length&&i<200;i++){"
        @"a=as[i];h=a.getAttribute('href')||'';"
        @"r=(a.closest?a.closest('li,tr'):null);"
        @"t=r?((r.innerText||'').replace(/\\s+/g,' ').trim()):'';"
        @"o.push((a.textContent||'').replace(/\\s+/g,' ').trim()+'@@'+h+'@@'+t);"
        @"}"
        @"return 'LNK:'+o.join('~~');"
        @"})()";

    [self qqWebEval:js done:^(id r) {
        NSString *txt = [r isKindOfClass:[NSString class]] ? [(NSString *)r copy] : nil;

        dispatch_async(dispatch_get_main_queue(), ^{
            if (!gQQFavPanel) return;

            if ([txt hasPrefix:@"LNK:"]) {
                NSMutableArray *rows = [self qqFavRowsFromLinks:[txt substringFromIndex:4] uin:uin];

                if (rows.count) {
                    if (!gQQFavAccum) gQQFavAccum = [NSMutableArray array];
                    {
                        NSMutableSet *have = [NSMutableSet set];
                        NSDictionary *old1;

                        for (old1 in gQQFavAccum) [have addObject:old1[@"id"]];
                        for (old1 in rows) {
                            if ([have containsObject:old1[@"id"]]) continue;
                            [have addObject:old1[@"id"]];
                            [gQQFavAccum addObject:old1];
                        }
                    }

                    [self qqFavNextPage:gQQFavPage + 1 uin:uin];
                    return;
                }
            } else if ([txt hasPrefix:@"TXT:"]) {
                if (step == 6 || step == 14) {
                    NSString *snip = [txt substringFromIndex:4];

                    if (snip.length > 260) snip = [snip substringToIndex:260];
                    ACQQFavNote([NSString stringWithFormat:@"页面正文：%@", snip]);
                }
            }

            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.7 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ [self qqFavTitlePoll:step + 1 uin:uin]; });
        });
    }];
}

- (void)qqFavNextPage:(NSInteger)page uin:(NSString *)uin
{
    NSString *js =
        @"(function(){"
        @"var n=document.querySelector('.js_page_next,.pager_next,.nextPage,.mod_page_nav .next,"
        @"a[title=\"下一页\"],.page_next');"
        @"if(!n){return '0';}"
        @"try{n.click();return '1';}catch(e){return '0';}"
        @"})()";

    if (page > 6) {
        [self qqFavFinish];
        return;
    }

    [self qqWebEval:js done:^(id r) {
        NSString *v = [r isKindOfClass:[NSString class]] ? r : @"";

        dispatch_async(dispatch_get_main_queue(), ^{
            if (!gQQFavPanel) return;

            if (![v isEqualToString:@"1"]) {

                if (!gQQFavScrolled) {
                    gQQFavScrolled = YES;
                    [self qqWebEval:@"(function(){window.scrollTo(0,document.body.scrollHeight);return '1';})()"
                               done:^(id x) {
                        dispatch_async(dispatch_get_main_queue(), ^{
                            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.4 * NSEC_PER_SEC)),
                                           dispatch_get_main_queue(), ^{
                                [self qqFavTitlePoll:0 uin:uin];
                            });
                        });
                    }];
                    return;
                }
                [self qqFavFinish];
                return;
            }
            gQQFavPage = page;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.3 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                [self qqFavTitlePoll:0 uin:uin];
            });
        });
    }];
}

- (void)qqFavFinish
{
    if (gQQFavAccum.count) {
        [self qqFavApplyRows:[gQQFavAccum copy]];
        [self qqFavPanelClose];
        return;
    }
    [self qqFavGiveUp];
}

- (NSMutableArray *)qqFavRowsFromLinks:(NSString *)body uin:(NSString *)uin
{
    NSMutableArray *rows = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    NSArray *items = [body componentsSeparatedByString:@"~~"];
    NSString *it;

    for (it in items) {
        NSArray *f = [it componentsSeparatedByString:@"@@"];
        NSString *nm, *href, *line, *mid = @"", *ar = @"";
        NSRange rg;

        if (f.count < 2) continue;
        nm = [f[0] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        href = f[1];
        line = f.count > 2 ? f[2] : @"";

        if (!nm.length || nm.length > 60) continue;

        rg = [href rangeOfString:@"songDetail/"];
        if (rg.location != NSNotFound) {
            mid = [href substringFromIndex:NSMaxRange(rg)];
        } else {
            rg = [href rangeOfString:@"/song/"];
            if (rg.location != NSNotFound) mid = [href substringFromIndex:NSMaxRange(rg)];
        }
        {
            NSArray *cuts = [mid componentsSeparatedByCharactersInSet:
                             [NSCharacterSet characterSetWithCharactersInString:@".?#"]];

            mid = cuts.count ? cuts[0] : mid;
            cuts = [mid componentsSeparatedByString:@"/"];
            mid = cuts.count ? cuts[0] : mid;
        }
        if (!mid.length || mid.length > 40) mid = nm;

        {
            NSString *rest = line;

            if ([rest hasPrefix:nm]) rest = [rest substringFromIndex:nm.length];
            rest = [rest stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];

            if (!rest.length) {
                NSArray *w = [line componentsSeparatedByString:@" "];

                if (w.count > 1) rest = w[1];
            }
            if (rest.length > 24) rest = [rest substringToIndex:24];
            ar = rest;
        }
        if (!ar.length) ar = @"未知歌手";

        if ([seen containsObject:mid]) continue;
        [seen addObject:mid];
        [rows addObject:@{@"id": mid, @"name": nm, @"artist": ar,
                          @"vip": @([line rangeOfString:@"VIP"].location != NSNotFound), @"src": @"qq"}];
        if (rows.count >= 150) break;
    }

    return rows;
}

- (void)qqFavGiveUp
{
    [self updateMusicNow:@"「我喜欢」没拉到，点下面「诊断」看看卡在哪"];

    if (gQQFavNotes.length) [self qqFavDiagSheet];
}

- (void)qqFavDiagSheet
{
    UIView *card;
    UITextView *tv;
    UIButton *b;
    CGFloat w, h = 380;

    if (ACScreenBounds().size.height - 140 < h) h = ACScreenBounds().size.height - 140;
    card = [self acOldSheet:@"「我喜欢」诊断" height:h stacked:YES];
    w = card.frame.size.width;

    tv = [[UITextView alloc] initWithFrame:CGRectMake(12, 44, w - 24, h - 44 - 52)];
    tv.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.04];
    tv.layer.cornerRadius = 10;
    tv.textColor = [UIColor colorWithWhite:1.0 alpha:0.86];
    tv.font = [UIFont systemFontOfSize:9.5];
    tv.editable = NO;
    tv.selectable = YES;
    tv.text = (gQQFavNotes.length ? [gQQFavNotes copy] : @"接口一条都没回");
    [card addSubview:tv];

    b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.frame = CGRectMake(12, h - 44, w - 24, 32);
    b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
    b.layer.cornerRadius = 10;
    b.layer.borderWidth = 1.0;
    b.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.14].CGColor;
    [b setTitle:@"知道了" forState:UIControlStateNormal];
    [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
    [b addTarget:self action:@selector(closeTopSheet) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:b];
}

- (void)qqFavApplyRows:(NSArray *)rows
{
    if (!rows.count) return;

    gMusicTracks = [rows mutableCopy];
    gMusicIndex = -1;
    gMusicMiss = 0;
    gMusicListName = [NSString stringWithFormat:@"我喜欢 · %ld 首", (long)rows.count];
    [self reloadMusicRows];
    [self updateMusicNow:ACMusicNowText()];
    if (gQQVip < 0) [self qqVipProbePlay];
}

static NSInteger ACQQVipGuess(id o)
{
    static NSString *strong[] = { @"isvip", @"vipflag", @"vipstatus", @"is_vip",
                                  @"vipopen", @"isopenvip", @"vip_open" };
    NSInteger hit = -1;

    if ([o isKindOfClass:[NSDictionary class]]) {
        id k;

        for (k in (NSDictionary *)o) {
            NSString *lk = [(NSString *)k lowercaseString];
            id v = ((NSDictionary *)o)[k];

            if ([v isKindOfClass:[NSNumber class]] || [v isKindOfClass:[NSString class]]) {
                NSString *sv = [v isKindOfClass:[NSNumber class]] ? [(NSNumber *)v stringValue] : v;
                BOOL on = ([sv isEqualToString:@"1"] || [sv hasPrefix:@"1"] || [sv isEqualToString:@"true"]);
                BOOL off = ([sv isEqualToString:@"0"] || [sv isEqualToString:@"false"]);
                NSUInteger x;

                if ([lk rangeOfString:@"vip"].location != NSNotFound) {
                    if (on) return 1;
                    for (x = 0; x < sizeof(strong) / sizeof(strong[0]); x++) {
                        if ([lk isEqualToString:strong[x]]) { if (off) hit = 0; break; }
                    }
                }
            } else if ([v isKindOfClass:[NSDictionary class]] || [v isKindOfClass:[NSArray class]]) {
                NSInteger sub = ACQQVipGuess(v);

                if (sub == 1) return 1;
                if (sub == 0 && hit < 0) hit = 0;
            }
        }
        return hit;
    }

    if ([o isKindOfClass:[NSArray class]]) {
        id v;

        for (v in (NSArray *)o) {
            NSInteger sub = ACQQVipGuess(v);

            if (sub == 1) return 1;
            if (sub == 0 && hit < 0) hit = 0;
        }
    }
    return hit;
}

- (void)qqLayoutVipPill
{
    UILabel *pl = gQQVipPill;
    NSString *nm;
    CGFloat x;

    if (!pl || !gQQNickLabel) return;

    if (gMusicSrc == 1) {
        if (!ACNELogged() || gNEVip < 0) {
            pl.hidden = YES;
            return;
        }
        pl.hidden = NO;
        pl.text = gNEVip ? @"黑胶VIP" : @"非VIP";
        if (gNEVip) {
            pl.backgroundColor = [UIColor colorWithRed:0.12 green:0.12 blue:0.14 alpha:0.95];
            pl.textColor = [UIColor colorWithRed:1.0 green:0.85 blue:0.58 alpha:1.0];
        } else {
            pl.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.14];
            pl.textColor = [UIColor colorWithWhite:1.0 alpha:0.62];
        }
    } else {
        if (gQQVip < 0) {
            pl.hidden = YES;
            return;
        }
        pl.hidden = NO;
        pl.text = gQQVip ? (gQQVipName.length ? gQQVipName : @"VIP") : @"非VIP";
        if (!gQQVip) {
            pl.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.14];
            pl.textColor = [UIColor colorWithWhite:1.0 alpha:0.62];
        } else if ([pl.text rangeOfString:@"超级会员"].location != NSNotFound) {
            pl.backgroundColor = [UIColor colorWithRed:0.98 green:0.72 blue:0.24 alpha:0.95];
            pl.textColor = [UIColor colorWithRed:0.20 green:0.12 blue:0.02 alpha:1.0];
        } else {
            pl.backgroundColor = [ACQQGreen() colorWithAlphaComponent:0.92];
            pl.textColor = [UIColor whiteColor];
        }
    }

    {
        CGSize sz = [pl.text sizeWithAttributes:@{NSFontAttributeName: pl.font}];

        pl.frame = CGRectMake(0, 22, MAX(24, sz.width + 10), 14);
    }

    nm = gQQNickLabel.text ?: @"";
    {
        CGSize ns = [nm sizeWithAttributes:@{NSFontAttributeName: gQQNickLabel.font}];
        CGFloat cap = gQQNickLabel.frame.size.width - 8;

        if (ns.width > cap) ns.width = cap;
        x = gQQNickLabel.frame.origin.x + ns.width + 6;
        if (x + pl.frame.size.width > gQQNickLabel.frame.origin.x + gQQNickLabel.frame.size.width) {
            x = gQQNickLabel.frame.origin.x + gQQNickLabel.frame.size.width - pl.frame.size.width;
        }
        pl.frame = CGRectMake(x, 22, pl.frame.size.width, 14);
    }
}

- (void)qqFetchVip
{
    NSString *uin = ACQQNumUin();
    NSString *key = ACQQKey();
    NSString *body;

    if (!uin.length || !key.length) return;

    body = [NSString stringWithFormat:
            @"{\"comm\":{\"ct\":24,\"cv\":0,\"format\":\"json\",\"uin\":\"o%@\",\"authst\":\"%@\"},"
            @"\"req_1\":{\"module\":\"music.vip.VipInfoServer\",\"method\":\"GetVipInfo\","
            @"\"param\":{\"uin\":\"o%@\"}},"
            @"\"req_2\":{\"module\":\"music.UserInfo.userInfoServer\",\"method\":\"GetLoginUserInfo\","
            @"\"param\":{\"uin\":\"o%@\"}}}",
            uin, key, uin, uin];

    [[[NSURLSession sharedSession] dataTaskWithRequest:ACQQReq(@"https://u.y.qq.com/cgi-bin/musicu.fcg", body)
        completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        NSString *t = d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : nil;
        NSInteger v = -1;

        NSString *nm = nil;

        if (t.length) gQQVipRaw = t;
        if (t.length) {
            id root = [NSJSONSerialization JSONObjectWithData:[t dataUsingEncoding:NSUTF8StringEncoding]
                                                      options:0 error:NULL];
            v = ACQQVipGuess(root);

            if ([t rangeOfString:@"超级会员"].location != NSNotFound) { v = 1; nm = @"超级会员"; }
            else if ([t rangeOfString:@"豪华绿钻"].location != NSNotFound) { v = 1; nm = @"豪华绿钻"; }
            else if ([t rangeOfString:@"绿钻"].location != NSNotFound) { v = 1; nm = @"绿钻"; }
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            if (v >= 0) {
                gQQVip = v;
                if (nm.length) gQQVipName = nm;
                gQQVipAt = [[NSDate date] timeIntervalSince1970];
                [self qqLayoutVipPill];
                return;
            }
            [self qqVipProbePlay];
        });
    }] resume];
}

- (void)qqVipProbePlay
{
    NSString *uin = ACQQNumUin();
    NSString *key = ACQQKey();
    NSString *body;
    NSMutableArray *mids = [NSMutableArray array];
    NSMutableString *arr = [NSMutableString string];

    if (!uin.length || !key.length) return;

    /* 先拿列表里已知的会员曲，再补两首固定会员曲，保证有东西可问 */
    for (NSDictionary *t in gMusicTracks) {
        if ([t[@"vip"] boolValue] && [t[@"id"] isKindOfClass:[NSString class]]
            && [t[@"id"] length] && mids.count < 3 && ![mids containsObject:t[@"id"]]) {
            [mids addObject:t[@"id"]];
        }
    }
    for (NSString *m in @[@"0039MnYb0qxYhV", @"003OUlho2HcRHC", @"001OyHbk2MSIi4"]) {
        if (mids.count >= 3) break;
        if (![mids containsObject:m]) [mids addObject:m];
    }
    if (!mids.count) return;

    for (NSString *m in mids) {
        if (arr.length) [arr appendString:@","];
        [arr appendFormat:@"\"%@\"", m];
    }

    body = [NSString stringWithFormat:
            @"{\"req_0\":{\"module\":\"vkey.GetVkeyServer\",\"method\":\"CgiGetVkey\","
            @"\"param\":{\"guid\":\"888888888\",\"songmid\":[%@],\"songtype\":[0],"
            @"\"uin\":\"%@\",\"loginflag\":1,\"platform\":\"20\"}},"
            @"\"comm\":{\"uin\":\"o%@\",\"format\":\"json\",\"ct\":24,\"cv\":0,\"authst\":\"%@\"}}",
            arr, uin, uin, key];

    [[[NSURLSession sharedSession] dataTaskWithRequest:ACQQReq(@"https://u.y.qq.com/cgi-bin/musicu.fcg", body)
        completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        NSString *t = d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : nil;
        id root = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:NULL] : nil;
        NSInteger v = -1;

        if (t.length && !gQQVipRaw.length) gQQVipRaw = t;

        if ([root isKindOfClass:[NSDictionary class]]) {
            id info = root[@"req_0"][@"data"][@"midurlinfo"];

            if ([info isKindOfClass:[NSArray class]] && [info count]) {
                v = 0;
                for (id one in info) {
                    id p = [one isKindOfClass:[NSDictionary class]] ? one[@"purl"] : nil;

                    if ([p isKindOfClass:[NSString class]] && [p length]) { v = 1; break; }
                }
            }
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            if (v < 0) return;
            gQQVip = v;
            if (!gQQVipName.length && v) gQQVipName = @"绿钻";
            gQQVipAt = [[NSDate date] timeIntervalSince1970];
            [self qqLayoutVipPill];
        });
    }] resume];
}

- (void)onQQVipRawCopy
{
    NSString *t = gQQVipRaw.length ? gQQVipRaw : @"空";

    [UIPasteboard generalPasteboard].string = t;
    [self setHUD:[NSString stringWithFormat:@"会员数据已复制（%lu 字）", (unsigned long)t.length]];
}

- (void)qqFavAuthTry:(void (^)(BOOL ok))done
{
    NSString *uin = ACQQNumUin();
    NSString *key = ACQQKey();
    NSString *body;

    if (!uin.length || !key.length) {
        if (done) done(NO);
        return;
    }

    body = [NSString stringWithFormat:
            @"{\"comm\":{\"ct\":24,\"cv\":0,\"format\":\"json\",\"uin\":\"o%@\",\"authst\":\"%@\",\"tmeAppID\":\"qqmusic\"},"
            @"\"req_1\":{\"module\":\"music.srfDissInfo.DissInfo\",\"method\":\"CgiGetDiss\","
            @"\"param\":{\"disstid\":\"%@\",\"dirid\":201,\"tag\":0,\"order\":0,"
            @"\"song_begin\":0,\"song_num\":100,\"onlysonglist\":0,\"uin\":\"o%@\"}}}",
            uin, key, uin, uin];

    [[[NSURLSession sharedSession] dataTaskWithRequest:ACQQReq(@"https://u.y.qq.com/cgi-bin/musicu.fcg", body)
                                     completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        NSString *t = d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : nil;
        NSMutableArray *rows = t.length ? [self qqFavRowsFromJson:t] : nil;

        if (rows.count) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [self qqFavApplyRows:rows];
                if (done) done(YES);
            });
            return;
        }
        if (t.length) {
            NSString *snip = t;

            if (snip.length > 200) snip = [snip substringToIndex:200];
            ACQQFavNote([NSString stringWithFormat:@"正路：%@", snip]);
        }
        if (done) done(NO);
    }] resume];
}

- (void)qqFavStage:(NSInteger)stage uin:(NSString *)uin
{
    NSString *url = nil, *body = nil;

    if (!uin.length) {
        [self updateMusicNow:@"没拿到 QQ 号，「我喜欢」拉不了"];
        return;
    }
    if (ACQQKey().length == 0 && ACQQCookieHeader().length == 0) {
        [self updateMusicNow:@"登录状态没读到，点右上角刷新登录"];
        return;
    }

    if (stage == 1 || stage == 2) {

        body = [NSString stringWithFormat:
                @"{\"comm\":{\"ct\":24,\"cv\":0,\"uin\":\"%@\"},"
                @"\"req_1\":{\"module\":\"music.srfDissInfo.DissInfo\",\"method\":\"CgiGetDiss\","
                @"\"param\":{\"disstid\":%@,\"dirid\":201,\"tag\":0,\"order\":0,"
                @"\"song_begin\":0,\"song_num\":100,\"onlysonglist\":%ld,\"uin\":\"%@\"}}}",
                uin, uin, (long)(stage - 1), uin];
        url = @"https://u.y.qq.com/cgi-bin/musicu.fcg";
        [self updateMusicNow:(stage == 1 ? @"正在拉「我喜欢」…" : @"第二条路…")];
    } else if (stage == 3) {
        url = [NSString stringWithFormat:
            @"https://c.y.qq.com/v8/fcg-bin/fcg_v8_playlist_cp.fcg?id=%@&format=json&newsong=1"
            @"&platform=yqq&song_begin=0&song_num=100&g_tk=%ld&loginUin=%@&hostUin=0",
            uin, (long)ACQQGTK(), ACQQNumUin()];
        [self updateMusicNow:@"第三条路…"];
    } else if (stage == 5 || stage == 6) {

        body = [NSString stringWithFormat:
                @"{\"comm\":{\"ct\":24,\"cv\":0,\"uin\":\"%@\"},"
                @"\"req_1\":{\"module\":\"%@\",\"method\":\"%@\","
                @"\"param\":{\"uin\":\"%@\",\"offset\":0,\"size\":100}}}",
                uin,
                (stage == 5 ? @"music.musicasset.SongFavRead" : @"music.musicasset.PlaylistFavRead"),
                (stage == 5 ? @"CgiGetSongFavInfo" : @"CgiGetFavoriteSong"),
                uin];
        url = @"https://u.y.qq.com/cgi-bin/musicu.fcg";
        [self updateMusicNow:(stage == 5 ? @"第五种取法…" : @"第六种取法…")];
    } else if (stage == 4) {
        url = [NSString stringWithFormat:
            @"https://c.y.qq.com/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg?type=1&json=1&utf8=1"
            @"&onlysong=0&song_begin=0&song_num=100&new_format=1&disstid=%@&format=json&g_tk=%ld"
            @"&loginUin=%@&hostUin=0&inCharset=utf8&outCharset=utf-8&notice=0&platform=yqq.json&needNewCode=0",
            uin, (long)ACQQGTK(), ACQQNumUin()];
        [self updateMusicNow:@"最后一条路…"];
    } else {
        if (!gQQFavWebTried) {
            gQQFavWebTried = YES;
            [self qqFavViaWeb:uin];
            return;
        }
        [self qqFavGiveUp];
        return;
    }

    [[[NSURLSession sharedSession] dataTaskWithRequest:ACQQReq(url, body)
                                    completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        NSDictionary *j = ACJSONDict(d);
        NSMutableArray *rows = ACQQSongRows(ACQQSongArray(j));

        if (!rows.count) rows = ACQQSongRows(ACQQSongsAnywhere(j));

        dispatch_async(dispatch_get_main_queue(), ^{
            if (!rows.count) {

                NSDictionary *r1 = [j objectForKey:@"req_1"];
                id code = nil, data = j;

                if ([r1 isKindOfClass:[NSDictionary class]]) {
                    code = [r1 objectForKey:@"code"];
                    data = [r1 objectForKey:@"data"];
                }
                if (![code isKindOfClass:[NSNumber class]]) {
                    code = [j objectForKey:@"code"];
                }

                {
                    NSString *line = [NSString stringWithFormat:@"第%ld条 曲%ld · %@",
                                      (long)stage, (long)rows.count, ACQQKeysBrief(data, 30)];

                    if (stage == 4) {
                        id cd = [j isKindOfClass:[NSDictionary class]] ? [j objectForKey:@"cdlist"] : nil;

                        if (![cd isKindOfClass:[NSArray class]]) cd = [data isKindOfClass:[NSDictionary class]] ? [data objectForKey:@"cdlist"] : nil;
                        if ([cd isKindOfClass:[NSArray class]] && [cd count]) {
                            NSDictionary *c0 = [cd firstObject];

                            if ([c0 isKindOfClass:[NSDictionary class]]) {
                                id sl = [c0 objectForKey:@"songlist"];
                                id sn = [c0 objectForKey:@"songnum"];

                                line = [line stringByAppendingFormat:@" · cd%lu 键%@ 曲%@/%@",
                                        (unsigned long)[cd count], ACQQKeysBrief(c0, 16),
                                        ([sl isKindOfClass:[NSArray class]] ? [NSString stringWithFormat:@"%lu", (unsigned long)[sl count]] : @"-"),
                                        ([sn isKindOfClass:[NSNumber class]] ? [NSString stringWithFormat:@"%@", sn] : @"-")];
                            }
                        } else {
                            line = [line stringByAppendingFormat:@" · cdlist 无"];
                        }
                    }
                    ACQQFavNote(line);
                }

                if ([code isKindOfClass:[NSNumber class]]) {
                    gQQFavWhy = [NSString stringWithFormat:@"接口 %ld · 数据%@ · 凭证%ld项",
                                 (long)[code integerValue],
                                 ([data isKindOfClass:[NSDictionary class]] ? @"有" : @"无"),
                                 (long)gQQCookieCount];
                    if ([data isKindOfClass:[NSDictionary class]]) {
                        NSString *ks = [[(NSDictionary *)data allKeys] componentsJoinedByString:@","];

                        if (ks.length > 28) ks = [ks substringToIndex:28];
                        gQQFavWhy = [gQQFavWhy stringByAppendingFormat:@" · 键:%@", ks];
                    }
                } else if (e) {
                    gQQFavWhy = [NSString stringWithFormat:@"网络没通 · 凭证%ld项", (long)gQQCookieCount];
                } else {
                    gQQFavWhy = [NSString stringWithFormat:@"返回空 · 凭证%ld项", (long)gQQCookieCount];
                }
                [self qqFavStage:stage + 1 uin:uin];
                return;
            }

            gMusicTracks = rows;
            gMusicIndex = -1;
            gMusicMiss = 0;
            gMusicListName = [NSString stringWithFormat:@"我喜欢 · %ld 首", (long)rows.count];
            [self reloadMusicRows];
            [self updateMusicNow:ACMusicNowText()];
        });
    }] resume];
}

- (void)qqShowCollect
{
    NSMutableArray *rows = [NSMutableArray array];

    for (NSDictionary *o in gQQDissList) {
        NSString *nm = o[@"name"];

        if (![nm isKindOfClass:[NSString class]]) continue;
        if ([nm rangeOfString:@"我喜欢"].location != NSNotFound) continue;

        [rows addObject:@{@"id": o[@"id"], @"name": nm,
                          @"artist": (o[@"cnt"] ? [NSString stringWithFormat:@"%@ 首", o[@"cnt"]] : @"点开看歌单"),
                          @"vip": @NO, @"src": @"qqdiss"}];
    }

    if (!rows.count) {
        [self updateMusicNow:@"还没有收藏的歌单"];
        return;
    }

    gMusicTracks = rows;
    gMusicIndex = -1;
    gMusicListName = [NSString stringWithFormat:@"我的收藏 · %ld 个歌单", (long)rows.count];
    [self reloadMusicRows];
    [self updateMusicNow:ACMusicNowText()];
}

- (void)qqShowHistory
{
    UIView *card;
    UIScrollView *sv;
    CGFloat w, h;
    NSInteger n;

    if (!gQQHistory.count) {
        [self setHUD:@"还没有播放记录"];
        return;
    }

    gMusicTracks = [gQQHistory mutableCopy];
    gMusicIndex = -1;
    gMusicMiss = 0;
    gMusicListName = [NSString stringWithFormat:@"历史播放 · %ld 首", (long)gQQHistory.count];
    [self reloadMusicRows];
    [self updateMusicNow:ACMusicNowText()];

    n = (NSInteger)gQQHistory.count;
    if (n > 12) n = 12;

    h = 58 + n * 27 + 18;
    if (h > 372) h = 372;

    card = [self acOldSheet:@"历史播放" height:h stacked:YES];
    w = card.frame.size.width;

    sv = [[UIScrollView alloc] initWithFrame:CGRectMake(12, 58, w - 24, h - 58 - 12)];
    sv.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.04];
    sv.layer.cornerRadius = 10;
    sv.alwaysBounceVertical = YES;
    sv.showsVerticalScrollIndicator = YES;
    [card addSubview:sv];

    ACMusicFillRows(sv, self, @selector(onHistoryRow:));
}

- (void)onHistoryRow:(UIButton *)b
{
    NSInteger i = b.tag - 9100;

    [self closeTopSheet];

    if (i < 0 || i >= (NSInteger)gMusicTracks.count) return;

    gMusicMiss = 0;
    [self playMusicAt:i];
}

- (void)acPushHistory:(NSDictionary *)t
{
    NSMutableArray *arr;
    NSMutableDictionary *mt;

    if (![t isKindOfClass:[NSDictionary class]] || !t[@"id"] || !t[@"name"]) return;
    if ([t[@"src"] isEqualToString:@"qqdiss"]) return;

    arr = gQQHistory ? [gQQHistory mutableCopy] : [NSMutableArray array];
    mt = [t mutableCopy];

    for (NSInteger i = (NSInteger)arr.count - 1; i >= 0; i--) {
        if ([arr[(NSUInteger)i][@"id"] isEqual:mt[@"id"]]) {
            [arr removeObjectAtIndex:(NSUInteger)i];
        }
    }
    [arr insertObject:mt atIndex:0];
    while (arr.count > 40) [arr removeLastObject];

    gQQHistory = arr;
    [[NSUserDefaults standardUserDefaults] setObject:arr forKey:@"AC_qq_hist"];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

- (void)qqLogout
{
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];

    if (gMusicSrc == 1) { [self neLogout]; return; }

    [ud removeObjectForKey:@"AC_qq_key"];
    [ud removeObjectForKey:@"AC_qq_uin"];
    [ud removeObjectForKey:@"AC_qq_nick"];
    gQQNickCache = nil;
    [ud synchronize];

    [self closeQQDrawer];
    [self setHUD:@"已退出 QQ 登录"];

    [self closeTopSheet];
    [self onMusicPlayer];
}

static void ACNESync(void)
{
    if (gNECookie.length) return;

    {
        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];

        gNECookie = [ud stringForKey:@"AC_ne_cookie"];
        gNEUid = [ud stringForKey:@"AC_ne_uid"];
        gNENick = [ud stringForKey:@"AC_ne_nick"];
        gNEAvatar = [ud stringForKey:@"AC_ne_avatar"];
    }
}

static BOOL ACNELogged(void)
{
    ACNESync();
    return (gNECookie.length > 0);
}

static NSDictionary *ACNETrack(NSDictionary *s)
{
    NSString *sid, *name, *artist = @"未知歌手";
    NSArray *ars;
    NSMutableArray *names = [NSMutableArray array];

    if (![s isKindOfClass:[NSDictionary class]]) return nil;

    sid = s[@"id"] ? [s[@"id"] description] : nil;
    name = [s[@"name"] isKindOfClass:[NSString class]] ? s[@"name"] : nil;
    if (!sid.length || !name.length) return nil;

    ars = s[@"ar"];
    if (![ars isKindOfClass:[NSArray class]]) ars = s[@"artists"];

    for (NSDictionary *a in ars) {
        if ([a isKindOfClass:[NSDictionary class]] && [a[@"name"] isKindOfClass:[NSString class]]) {
            [names addObject:a[@"name"]];
        }
    }
    if (names.count) artist = [names componentsJoinedByString:@"/"];

    {
        NSInteger fee = [s[@"fee"] integerValue];
        BOOL vip = (fee == 1 || fee == 4);

        return @{@"id": sid, @"name": name, @"artist": artist, @"vip": @(vip), @"src": @"ne"};
    }
}

- (void)onMusicSrcPick:(UIButton *)b
{
    NSInteger src = b.tag;

    if (src < 0 || src > 1 || src == gMusicSrc) return;

    gMusicSrc = src;
    {
        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];

        [ud setInteger:gMusicSrc forKey:@"AC_music_src"];
        [ud synchronize];
    }

    [self setHUD:(src == 1 ? @"已切到网易云音乐" : @"已切回 QQ音乐")];

    {
        NSMutableArray *old = gMusicTracks;

        gMusicTracks = [NSMutableArray array];
        gMusicIndex = -1;
        gMusicMiss = 0;
        gMusicListName = nil;
        [old removeAllObjects];
    }

    gMusicNow = nil;
    gMusicPlayBtn = nil;
    gMusicScroll = nil;
    gLyricList = nil;
    gLyricListLabels = nil;
    gLyricListHi = -99;
    gLyricListing = NO;
    gQQAvatar = nil;
    gQQNickLabel = nil;
    gQQVipPill = nil;

    [self closeTopSheet];
    [self onMusicPlayer];
}

- (void)closeNEPanel
{
    if (gNEPanel) {
        [(UIView *)gNEPanel removeFromSuperview];
        gNEPanel = nil;
    }
}

- (void)onNELogin
{
    Class wvC = NSClassFromString(@"WKWebView");
    Class cfC = NSClassFromString(@"WKWebViewConfiguration");
    CGRect sb = ACScreenBounds();
    UIView *mask, *card;
    id web;
    CGFloat cw, ch;

    if (gNEPanel) {
        [self closeNEPanel];
        return;
    }

    if (!wvC || !cfC) {
        dlopen("/System/Library/Frameworks/WebKit.framework/WebKit", RTLD_LAZY);
        wvC = NSClassFromString(@"WKWebView");
        cfC = NSClassFromString(@"WKWebViewConfiguration");
    }
    if (!wvC || !cfC || !self.window) {
        [self setHUD:@"这台设备打不开登录页"];
        return;
    }

    cw = MIN(sb.size.width - 24, 430);
    ch = MIN(sb.size.height - 120, 600);

    mask = [[UIView alloc] initWithFrame:sb];
    mask.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.55];
    mask.tag = 9993;
    [self.window.rootViewController.view addSubview:mask];
    /* 登录页同样是模态的，压在其它卡片上面 */
    [self.window.rootViewController.view bringSubviewToFront:mask];
    gNEPanel = mask;

    card = [[UIView alloc] initWithFrame:CGRectMake((sb.size.width - cw) / 2.0,
                                                    (sb.size.height - ch) / 2.0, cw, ch)];
    ACGlassify(card, 22);
    card.layer.masksToBounds = YES;
    [mask addSubview:card];

    {
        UILabel *t = [self label:@"登录网易云音乐" size:13 color:[UIColor whiteColor] bold:YES];

        t.textAlignment = NSTextAlignmentCenter;
        t.frame = CGRectMake(14, 12, cw - 28, 18);
        [card addSubview:t];
    }

    {
        id cfg = ((id (*)(id, SEL))objc_msgSend)((id)cfC, sel_registerName("alloc"));
        id wvAlloc;

        cfg = ((id (*)(id, SEL))objc_msgSend)(cfg, sel_registerName("init"));
        wvAlloc = ((id (*)(id, SEL))objc_msgSend)((id)wvC, sel_registerName("alloc"));
        web = ((id (*)(id, SEL, CGRect, id))objc_msgSend)(wvAlloc,
                   sel_registerName("initWithFrame:configuration:"),
                   CGRectMake(0, 42, cw, ch - 88), cfg);
    }
    if (!web) {
        [self closeNEPanel];
        [self setHUD:@"打不开登录页"];
        return;
    }

    @try {
        [(id)web setValue:@"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 "
                          @"(KHTML, like Gecko) Version/16.0 Safari/605.1.15"
                   forKey:@"customUserAgent"];
    } @catch (NSException *e) { }

    ((UIView *)web).backgroundColor = [UIColor whiteColor];
    [card addSubview:(UIView *)web];
    ((void (*)(id, SEL, id))objc_msgSend)(web, sel_registerName("loadRequest:"),
        [NSURLRequest requestWithURL:[NSURL URLWithString:@"https://music.163.com/#/login"]]);

    [card addSubview:ACMusicCtrlBtn(CGRectMake(12, ch - 40, (cw - 36) / 2.0, 32),
                                    @"读取登录状态", self, @selector(neReadCookie))];
    [card addSubview:ACMusicCtrlBtn(CGRectMake(cw / 2.0 + 6, ch - 40, (cw - 36) / 2.0, 32),
                                    @"关闭", self, @selector(closeNEPanel))];

    [self setHUD:@"在里面登网易云，登完点「读取登录状态」"];
}

- (void)neReadCookie
{
    Class dsC = NSClassFromString(@"WKWebsiteDataStore");
    id store, cs;

    if (!dsC) {
        [self setHUD:@"读不到 cookie"];
        return;
    }
    store = ((id (*)(id, SEL))objc_msgSend)((id)dsC, sel_registerName("defaultDataStore"));
    cs = store ? ((id (*)(id, SEL))objc_msgSend)(store, sel_registerName("httpCookieStore")) : nil;
    if (!cs) {
        [self setHUD:@"读不到 cookie"];
        return;
    }

    {
        void (^cb)(NSArray *) = ^(NSArray *arr) {
            NSMutableArray *pairs = [NSMutableArray array];
            NSString *m = nil;

            for (id o in arr) {
                NSHTTPCookie *c;

                if (![o isKindOfClass:[NSHTTPCookie class]]) continue;
                c = o;
                if ([[c.domain lowercaseString] rangeOfString:@"163.com"].location == NSNotFound) continue;
                if (!c.name.length) continue;
                [pairs addObject:[NSString stringWithFormat:@"%@=%@", c.name, c.value ?: @""]];
                if ([c.name isEqualToString:@"MUSIC_U"]) m = c.value;
            }

            if (!m.length) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self setHUD:@"还没登上，先在页面里登录"];
                });
                return;
            }

            gNECookie = [pairs componentsJoinedByString:@"; "];
            {
                NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];

                [ud setObject:gNECookie forKey:@"AC_ne_cookie"];
                [ud synchronize];
            }

            dispatch_async(dispatch_get_main_queue(), ^{
                [self closeNEPanel];
                [self neFetchAccount:YES];
            });
        };

        ((void (*)(id, SEL, id))objc_msgSend)(cs, sel_registerName("getAllCookies:"), cb);
    }
}

- (void)neFetchAccount:(BOOL)openFav
{
    [self updateMusicNow:@"正在读网易云账号…"];

    [[[NSURLSession sharedSession] dataTaskWithRequest:ACMusicReq(@"https://music.163.com/api/nuser/account/get", nil)
        completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        NSDictionary *j = ACJSONDict(d);
        NSDictionary *acc = [j[@"account"] isKindOfClass:[NSDictionary class]] ? j[@"account"] : nil;
        NSDictionary *pf = [j[@"profile"] isKindOfClass:[NSDictionary class]] ? j[@"profile"] : nil;
        NSString *uid = acc[@"id"] ? [acc[@"id"] description] : nil;
        NSString *nick = [pf[@"nickname"] isKindOfClass:[NSString class]] ? pf[@"nickname"] : nil;
        NSString *av = [pf[@"avatarUrl"] isKindOfClass:[NSString class]] ? pf[@"avatarUrl"] : nil;

        if (!uid.length) uid = pf[@"userId"] ? [pf[@"userId"] description] : nil;

        dispatch_async(dispatch_get_main_queue(), ^{
            if (!uid.length) {
                [self updateMusicNow:@"网易云登录没读到，再点一次「读取登录状态」"];
                return;
            }
            gNEUid = uid;
            gNENick = nick;
            gNEAvatar = av;
            if (acc[@"vipType"] || pf[@"vipType"]) {
                NSInteger vt = [acc[@"vipType"] integerValue];

                if (!vt) vt = [pf[@"vipType"] integerValue];
                gNEVip = (vt > 0) ? 1 : 0;
            }
            {
                NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];

                [ud setObject:uid forKey:@"AC_ne_uid"];
                if (nick.length) [ud setObject:nick forKey:@"AC_ne_nick"];
                if (av.length) [ud setObject:av forKey:@"AC_ne_avatar"];
                [ud synchronize];
            }
            [self closeQQDrawer];
            if (openFav) [self neLoadFav];
        });
    }] resume];
}

- (void)neFetchVip
{
    if (!ACNELogged()) {
        gNEVip = -1;
        [self qqLayoutVipPill];
        return;
    }

    [[[NSURLSession sharedSession] dataTaskWithRequest:ACMusicReq(@"https://music.163.com/api/nuser/account/get", nil)
        completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        NSDictionary *j = ACJSONDict(d);
        NSDictionary *acc = [j[@"account"] isKindOfClass:[NSDictionary class]] ? j[@"account"] : nil;
        NSDictionary *pf = [j[@"profile"] isKindOfClass:[NSDictionary class]] ? j[@"profile"] : nil;

        if (!acc && !pf) return;

        {
            NSInteger vt = [acc[@"vipType"] integerValue];

            if (!vt) vt = [pf[@"vipType"] integerValue];
            dispatch_async(dispatch_get_main_queue(), ^{
                gNEVip = (vt > 0) ? 1 : 0;
                [self qqLayoutVipPill];
            });
        }
    }] resume];
}

- (void)neLoadPlaylists
{
    NSString *url;

    if (!ACNELogged()) {
        [self onNELogin];
        return;
    }

    [self updateMusicNow:@"正在拉网易云歌单…"];
    url = [NSString stringWithFormat:
           @"https://music.163.com/api/user/playlist?offset=0&limit=100&uid=%@", gNEUid ?: @""];

    [[[NSURLSession sharedSession] dataTaskWithRequest:ACMusicReq(url, nil)
        completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        NSDictionary *j = ACJSONDict(d);
        NSArray *pl = [j[@"playlist"] isKindOfClass:[NSArray class]] ? j[@"playlist"] : nil;
        NSMutableArray *rows = [NSMutableArray array];

        gNEDiss = [NSMutableArray array];
        for (NSDictionary *o in pl) {
            NSString *pid, *nm;
            NSInteger cnt;

            if (![o isKindOfClass:[NSDictionary class]]) continue;
            pid = o[@"id"] ? [o[@"id"] description] : nil;
            nm = [o[@"name"] isKindOfClass:[NSString class]] ? o[@"name"] : @"未命名歌单";
            cnt = [o[@"trackCount"] integerValue];
            if (!pid.length || cnt <= 0) continue;

            [gNEDiss addObject:@{@"id": pid, @"name": nm}];
            [rows addObject:@{@"id": pid, @"name": nm,
                              @"artist": [NSString stringWithFormat:@"%ld 首", (long)cnt],
                              @"vip": @NO, @"src": @"nediss"}];
            if (!gNEFavId && [o[@"specialType"] integerValue] == 5) gNEFavId = pid;
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            if (!rows.count) {
                [self updateMusicNow:@"网易云没拉到歌单"];
                return;
            }
            gMusicTracks = rows;
            gMusicIndex = -1;
            gMusicMiss = 0;
            gMusicListName = [NSString stringWithFormat:@"我的歌单 · %ld 个", (long)rows.count];
            [self reloadMusicRows];
            [self updateMusicNow:ACMusicNowText()];
        });
    }] resume];
}

- (void)neLoadFav
{
    NSString *url;

    if (!ACNELogged()) {
        [self onNELogin];
        return;
    }
    if (gNEFavId.length) {
        [self neLoadDiss:gNEFavId title:@"我喜欢"];
        return;
    }

    [self updateMusicNow:@"正在拉网易云「我喜欢」…"];
    url = [NSString stringWithFormat:
           @"https://music.163.com/api/user/playlist?offset=0&limit=100&uid=%@", gNEUid ?: @""];

    [[[NSURLSession sharedSession] dataTaskWithRequest:ACMusicReq(url, nil)
        completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        NSDictionary *j = ACJSONDict(d);
        NSArray *pl = [j[@"playlist"] isKindOfClass:[NSArray class]] ? j[@"playlist"] : nil;
        NSString *fav = nil;
        NSInteger i = 0;

        for (NSDictionary *o in pl) {
            if (![o isKindOfClass:[NSDictionary class]]) continue;
            if ([o[@"specialType"] integerValue] == 5) { fav = [o[@"id"] description]; break; }
            if (!fav && i == 0) fav = [o[@"id"] description];
            i++;
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            if (!fav.length) {
                [self updateMusicNow:@"网易云里找不到「我喜欢」"];
                return;
            }
            gNEFavId = fav;
            [self neLoadDiss:fav title:@"我喜欢"];
        });
    }] resume];
}

- (void)neLoadDiss:(NSString *)pid title:(NSString *)title
{
    NSString *url;

    if (!pid.length) return;

    url = [NSString stringWithFormat:@"https://music.163.com/api/v6/playlist/detail?id=%@&n=1000&s=0", pid];
    [self updateMusicNow:[NSString stringWithFormat:@"正在打开「%@」…", title ?: @"歌单"]];

    [[[NSURLSession sharedSession] dataTaskWithRequest:ACMusicReq(url, nil)
        completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        NSDictionary *j = ACJSONDict(d);
        NSDictionary *pl = [j[@"playlist"] isKindOfClass:[NSDictionary class]] ? j[@"playlist"] : nil;
        NSArray *tracks = [pl[@"tracks"] isKindOfClass:[NSArray class]] ? pl[@"tracks"] : nil;
        NSMutableArray *out = [NSMutableArray array];

        for (NSDictionary *s in tracks) {
            NSDictionary *t = ACNETrack(s);

            if (t) [out addObject:t];
            if (out.count >= 300) break;
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            if (!out.count) {
                [self updateMusicNow:@"这个歌单没拉到歌"];
                return;
            }
            gMusicTracks = out;
            gMusicIndex = -1;
            gMusicMiss = 0;
            gMusicListName = [NSString stringWithFormat:@"%@ · %ld 首", title ?: @"歌单", (long)out.count];
            [self reloadMusicRows];
            [self updateMusicNow:ACMusicNowText()];
        });
    }] resume];
}

- (void)neSearch:(NSString *)kw
{
    NSMutableCharacterSet *allow = [[NSCharacterSet URLQueryAllowedCharacterSet] mutableCopy];
    NSString *enc, *url;

    [allow removeCharactersInString:@"&=?+#%"];
    enc = [kw stringByAddingPercentEncodingWithAllowedCharacters:allow];
    url = [NSString stringWithFormat:@"https://music.163.com/api/search/get?s=%@&type=1&limit=30&offset=0", enc ?: @""];

    [self updateMusicNow:[NSString stringWithFormat:@"正在搜「%@」…", kw]];

    [[[NSURLSession sharedSession] dataTaskWithRequest:ACMusicReq(url, nil)
        completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        NSDictionary *j = ACJSONDict(d);
        NSDictionary *res = [j[@"result"] isKindOfClass:[NSDictionary class]] ? j[@"result"] : nil;
        NSArray *songs = [res[@"songs"] isKindOfClass:[NSArray class]] ? res[@"songs"] : nil;
        NSMutableArray *out = [NSMutableArray array];

        for (NSDictionary *s in songs) {
            NSDictionary *t = ACNETrack(s);

            if (t) [out addObject:t];
            if (out.count >= 30) break;
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            if (!out.count) {
                [self updateMusicNow:@"网易云没搜到，换个关键词"];
                return;
            }
            gMusicTracks = out;
            gMusicIndex = -1;
            gMusicListName = [NSString stringWithFormat:@"网易云：%@ · %ld 首", kw, (long)out.count];
            [self reloadMusicRows];
            [self updateMusicNow:ACMusicNowText()];
        });
    }] resume];
}

- (void)neLogout
{
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];

    [ud removeObjectForKey:@"AC_ne_cookie"];
    [ud removeObjectForKey:@"AC_ne_uid"];
    [ud removeObjectForKey:@"AC_ne_nick"];
    [ud removeObjectForKey:@"AC_ne_avatar"];
    [ud synchronize];

    gNECookie = nil;
    gNEUid = nil;
    gNENick = nil;
    gNEAvatar = nil;
    gNEFavId = nil;
    gNEDiss = nil;
    gNEVip = -1;

    [self closeQQDrawer];
    [self setHUD:@"已退出网易云登录"];
    [self closeTopSheet];
    [self onMusicPlayer];
}

static const char kQQLogoB64[] = "iVBORw0KGgoAAAANSUhEUgAAAJAAAACQCAMAAADQmBKKAAABgFBMVEXc0mSysHei1ziurJNtz2TSzYnn5aDGvGfQyWzh3VLns2e+vTeM1FUyw3cow5Pg5SVTvF0NzcNcYKhWuznGw3UcEqH4vTcODunh2IRXwjnPtpb//z////8vrkwFqKMA//9/fwBUXeFVcX++vW+32JYVKn8ytDsNvK10mZ//f38AACokSLYzZv8ptnYTp5wsv6M6wD0FwrJNkjZV/6pl4JWRbba74qj/AADMvz3Hu4PZzA3jygH92wEAAAAJwosHyLAHwHsLvXcKvoz04xL05irS5jHs2k7350wrum7//39vyVGP1U8ttlKq3En//1X//wBQw2p+f3/K5UPx5Wnn2mxxyDiz4kfq22ZXw1AWtlkpu4hLuk/Nx3KqqlXw2y/l1lQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAT6wXuAAAAYHRSTlOjGP4c/1EUTmfkFwb////1//4I/zcFCgOQ/yMEAf8fAgIGBkAbBv+wGwIGBwWfQ/j/tCED/weIAWBAdYT+AP7+/////v7+9P7/Av/+//8DAf8C//nO///v///+/1MD/NRkvSW9AAAL2klEQVR42sWcCV/iOheHQ0EFB9xGR2d7Z7lzt3ffVxvaJm2RXURQQPn+3+I9SVvokrZJi7/JvaMo2j7+z5KTNAnS1duH/Rv++Ut1r44Qms7nd6zN584UvqzvVb/wt2/2PxS4OFL9hdsKp9nfQ2jtOK5LKSHk2muEQnMcZ43Q3jv2U6PK7csCjbg2ADOdu8d0AxJtBLiOXXeK9vaZTsPRiwH9OoQP1T3kgCzXmY1wtVwH1avwK99uXwToCcT5hdOQa8lGGNPema5/+s3OgRjOPpq79FqxUbfxz18UkOSAbjiOMg23nN38+59+BpxPn3YGdAu+s4cUTLV1b3vSGy9w+7T98x91/W+fdwNUAXWu1G3FcAa18aIN7bR9evoXUOnVDoDAWFV056qYyQv9CdC08FE7aKftP/wVEkdZoH39Yu9OUR1K7UGvy0wVbqdHNe2/v80lQnny7DdcomImShu92vgIR2mYQEc9So7f5ImEsr3nxytZeQhjmcwGzVprYbUFzarZzKD/y/EklGmud1P3WUITatuT2awHyrQWCxEM6NMeN7yfP36lDwsBQb4XeQ9XgjegmGjaYAAgNUABKwmV8YFaPRp4/b/5xVWBnvTLq7uEPBA77PZeG48B4+jISviLoB117W2Hgi7h8opAFQj2pLnooNbCGLTgrS3f8HgSCg0XVVh2UwG60b816HWivrBPFu1CrTWIXIpOK/obFaAbXZx8Zp1iPLgZuxp1DvQbeSDGI0w+k3EhnkXNjl/pGYjeyAIxHnG02zVcRJ/xTCC3uxJqhEQ8q7TkTGZHBYDGA9HliFsXESGhPqlZsIhEnZ6dUk+KrIaS6TnNXvwiPWW3XqTwwMXAj4Z5QE96NbP3UpZI4NAhomoiQ6J4f1GdZvamZNZRcqNF184qVNaVeC8SBRoNfz/N6d3trrUzHpYhL2PjNhRz6Ku82pDMxvJG63RtEhSRKUQoFmoo6tCr/GqMyvt1nj5+OhqmAd3o5/Pn/FJsIifREV40J/nFJnErEY3CQMOzqUx5SJstKX2M3oQQCaL12VAMVMl3oMCvJSTCnZ5c8QvlUbio3QIN9f25ZCk/yO9jcWsgW4xfO+chN0LbiJczmGc0K7c/HTxLD1Xo9Os29lGoy2hIXwL8OtNq1nigMpaDbnYYB7r9UL2TH39Bl4Yzw32iNLYkTmV0GwMa6kjlGvZDegeCF7WJ4rwE+PUwCvROfzdX+ptSi1lsnfRs5XkS51A/jADdqAkEf1NKr4873ZkyTrgHQb7B0ouy1NAXEGE87tECPED0gy8RKiYQ82sjGVyd5uT5ulADiUZboCf93FW+xGS8SFqLXhdt9NCr1VBBgdgothPFGQ9scl0cyPcixHkqjvoVSLRUa/XK4LBA83p9xJM0cgtcgQxC2RHXGuV4glyE2IxWdV7E9oT2WiGLDWg5IFbxjzhQRd9zi10jXKrhrl1WogNWhqCCLh1Us1uiTrOsRMhTCEY+86KXsLvmVqKTASlps4r+GYAqet0tfA3m1zg8q1nKZnWwGSphMV7NLjaVkXTRmpmK0G3BGAuItqUaxg/addlUdIuKx5jv1y0c6jvs0nGGboplxbBEocp+Rkra7D0aXU5LWZ4EXRoznTUuJRFtXI6QXnXKGX4SdGmYTwYdl7nWcwWirJQLsT9rduKFPnyEAq2U0egKgK5KJlierzkMm0u3uiVrEFQmCwX5+gFvW6dZEugf07JAPF8HDfx6UpyINM5Q4Y4skq/NDRA2eyUizamglVMeiIYkwrhfojJ6PkB193oXEoWIyuRreoCudgEU8+teYS8iCJUOsm3oB806Ab8m5LsCEfvEaIeNRorGPZruBCgS+rhduOInazQnOwEKhz4ko4eCyYg4aL4bHjahbm01ahUtZ3cHdG03w8loqZGCQHe7AoqGvnFfzK/d3QFFQx/3e98dCEZpRigZPRSSaJdA0dAvOChyd+fUsdDH+KRI6Ds7BSKzZQjILNLJOsghuySKSNRRH+yTxq66jo1EZim/hq4D7RKIP3MoU4dQtGOgqF+by2PyXYDItkU7EOXiEYDKlrBsCZhtTwaaNuix1myFgCzV+hpK2DIDV8YyGTS73eVJv99hzTTDAqlL5PyAKoVHHYStn3xYAoRphSqP6EvFUs2porN1wVLK1poAY+HsppYdyfqs4FCa2INuPyRMOldHpTAqOrYnlOFEb2wJsSxsLW1FoJWyV9NJt98RqSHUSaXXp3UAqt4pW2sZ8WJPnFSjmcuZ0oTV6HJK1Hh6nrUsOYFU/JqwKT3FaWooCztmihYeENPKYm1rNFmJCJv0VJsWJpFpBezfOq1tJKKyeVp/xSbO5UuiCI+V24If7MhNPBI+ca70aMGudTLEwWlIptxY33u0oB+CzSQlCgY6vpfgfCDuUNjsS9WO/sMX9rBDDohoH81Am63vZgAFP4vNB4lAI8/e4ylpmxH7JODB/L8AIyDDIot5SUpGouABnvQjTtp83PzJweet41ohW4Ykw77RHib511/5jzhHcjYj9tIKA238OjUNYKWZUNIIHgJLPiYn9ybGIaL4nTe6xRN24EUkN8aGm4UEVQkg+89GXBSRFMn8zd82cr0otJBAyq3J4NEQ9Vh5PKEejeQmoe1ilP1ciWjXNHCJZi5zgMKLUWQksh9K8YBba1JrYj2gQ/0/eRJp/bJAmY+J3OiCpnyJiNYvx5Pd58eXfAHduZMD1InXPTi/wg+/mdl9OOexRXG5ywY3WcjAhp+UN/FlJXKl12lYQX+HjRyg5LJB/ddRxckiogzIEAd8RCHLNGDk6LGbrMEveR/SgUQLKyFdZ47yGVB4TGr5d2PNe+HJEfoWkAWvTPZWOhAVLD3VR8OvWXNXkIawp9Hmfv69g6+Akb02jM13ty/hX4ZCpHF2+C/R8uWspXosL4LwHCiYG480/iV3Mf9rENR7BbKxL9OjDDqNQ/ECb9TIiDIAsnwY/67RcDKS3wu+wz+nPq5OW+ANGn1JNxrRHrdi4CROClDorbRMTRpfh6mbBDKWMEOmNoTKZACF3sTG8jizl0/bRtFI78vMNG0kmpE6fnUP0rdR8B7ETY37x7D7qjVsGikzstkbTSD2L9LciPDe1XNR04hGeD4QjISEg0XauMjcipO1Wcl+bWJfHlNRIDNtxoGsq/rnvO1clZQlaZS7dRRGnkwYY2zs/FR8w5v91izgPn4qv7dFPBIb3lglcuCkPDboF+XpiAQijtSWQL5pUpiO2MhV3X840OO99DbOlG2lwukHMliaxqY3j/afGTjwv2Dikzgr4UbXlI234n1m4NdmCMiUaeyHBQYjKhtvGdEBlGtJJvu+b4aCa3PPNBjv3Y/JeVi2Nfm9yubtQ8hHxyI38ojCQCGyKJpfuYE+CYOxzZJKm7f97e0iotf9bWHme8gWZFOYhRT6qCVGiBRVUs9JyDgA4AKJHEl73d+66+bmGwcPQDZv9jWaeA6ALtQPAOCnGNQFdT9o9GgE7pFwmJjtgKcXf6hInXqhIxJ4UftuKjCbrf3k3zFW6G+/a/jA/WXCf5j7FDtEwjtmgx0ZkziXQAORjHBgG/FA4/Yy+4kVKeQZzFX4mA1+EMn5tJF0Avv+p8donMUzk2E89l9rcXO560M95SQC2aNahvpFXbCbmw4e+o9+kBmiTMRw7Ji29Ll+kWku+cNsks5Nbe1t/9GMJ6UNDjgPjeNAsOfII3fcD5j8MIlEiK3dLxmT6acAP/YeQZz7BA5x0OFujvvZHIgkUAlkun/d51BcF1Dm4/It0BzHjeWiAzC/zOFa8kdGnSMnkiiJ/5xc07R7aG/fvoWPmnbsew4JxYCDzqFev5G6lfShWlCKV0AlKl5KQG1olK9tSDza58YaPb3IsWNnKzFT6sNi10GrWwUctYPZbvnBbHW5o9CYbA6qsyNihi9zMJs3buNH163Q2uGH6KUvB6HOGq2qL3x0nSfTK36Dbyt2uJ/ren5DtmtkKH1mh/sdVPkf8OqFD/fzjz8cesXe7yordvzhuuH4rQEk6OCg4h1/+H5Y5PjD/wM4FSH2faxF6gAAAABJRU5ErkJggg==";

static const char kNEIconB64[] = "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";

static UIImage *ACQQLogoImage(void)
{
    NSData *d = [[NSData alloc] initWithBase64EncodedString:[NSString stringWithUTF8String:kQQLogoB64] options:0];
    if (!d) return nil;
    return [UIImage imageWithData:d scale:6];
}

static UIImage *ACNELogoImage(void)
{
    NSData *d = [[NSData alloc] initWithBase64EncodedString:[NSString stringWithUTF8String:kNEIconB64] options:0];
    if (!d) return nil;
    return [UIImage imageWithData:d scale:6];
}

/* 音乐卡：按住标题区整卡拖动，位置随手放；列表区不抢手势，照样滚 */
static CGPoint gMusicCardHome = {0.0, 0.0};

- (void)onMusicCardPan:(UIPanGestureRecognizer *)g
{
    UIView *card = g.view.superview;
    UIView *root = self.window.rootViewController.view;
    CGRect sb = ACScreenBounds();
    CGPoint p, c;
    CGSize sz;

    if (!card || !root) return;

    sz = card.frame.size;

    if (g.state == UIGestureRecognizerStateBegan) {
        gMusicCardHome = card.center;
        return;
    }
    if (g.state != UIGestureRecognizerStateChanged) return;

    p = [g translationInView:root];
    c = CGPointMake(gMusicCardHome.x + p.x, gMusicCardHome.y + p.y);
    c.x = MAX(sz.width / 2.0 + 6.0, MIN(sb.size.width - sz.width / 2.0 - 6.0, c.x));
    c.y = MAX(sz.height / 2.0 + 20.0, MIN(sb.size.height - sz.height / 2.0 - 10.0, c.y));
    card.center = c;
}

- (void)onMusicPlayer
{
    UIView *card;
    UIScrollView *sv;
    UILabel *now;
    UIButton *b;
    CGFloat w, cw;

    if (!gQQHistory) {
        gQQHistory = [[[NSUserDefaults standardUserDefaults] arrayForKey:@"AC_qq_hist"] mutableCopy];
        if (!gQQHistory) gQQHistory = [NSMutableArray array];
    }

    card = [self acOldSheet:((gMusicSrc == 1)
                               ? (ACNELogged() ? @"网易云音乐" : @"音乐播放器")
                               : (ACQQLogged() ? @"QQ音乐" : @"音乐播放器"))
                       height:392 stacked:YES];
    w = card.frame.size.width;
    cw = w - 24;
    gMusicCard = card;

    /* 顶部 44pt 空白条当拖动把手：只有这里按住才移卡 */
    {
        UIView *strip = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, 44.0)];
        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc]
            initWithTarget:self action:@selector(onMusicCardPan:)];

        strip.backgroundColor = [UIColor clearColor];
        strip.tag = 7850;
        pan.cancelsTouchesInView = NO;
        [strip addGestureRecognizer:pan];
        [card insertSubview:strip atIndex:0];
    }

    card.layer.cornerRadius = 22;
    card.layer.masksToBounds = NO;
    card.layer.borderWidth = 1.0;
    card.layer.borderColor = ACGlassEdge().CGColor;
    card.layer.shadowColor = [UIColor blackColor].CGColor;
    card.layer.shadowOpacity = 0.38;
    card.layer.shadowRadius = 28;
    card.layer.shadowOffset = CGSizeMake(0, 16);

    now = [self label:@"正在加载…" size:9.5
                color:[UIColor colorWithWhite:1.0 alpha:0.75] bold:NO];
    now.numberOfLines = 2;
    now.textAlignment = NSTextAlignmentLeft;
    now.frame = CGRectMake(12, 224, cw - 134, 28);
    [card addSubview:now];
    gMusicNow = now;

    sv = [[UIScrollView alloc] initWithFrame:CGRectMake(12, 54, cw, 164)];
    sv.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.04];
    sv.layer.cornerRadius = 10;
    sv.alwaysBounceVertical = YES;
    sv.showsVerticalScrollIndicator = YES;
    [card addSubview:sv];
    gMusicScroll = sv;

    {
        UIScrollView *lv = [[UIScrollView alloc] initWithFrame:CGRectMake(12, 54, cw, 164)];
        lv.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.04];
        lv.layer.cornerRadius = 10;
        lv.alwaysBounceVertical = YES;
        lv.showsVerticalScrollIndicator = YES;
        lv.hidden = !(gLyricOn || gLyricListing);
        [card addSubview:lv];
        gLyricList = lv;

        sv.hidden = (gLyricOn || gLyricListing);
        if (gLyricOn || gLyricListing) [self lyricListBuild];
    }

    {
        UIColor *mtint = (gMusicSrc == 1)
            ? ((ACNELogged()) ? [UIColor colorWithRed:0.93 green:0.22 blue:0.28 alpha:1.0] : ACGreen())
            : ((ACQQLogged()) ? ACQQGreen() : ACGreen());
        UIButton *lb = [UIButton buttonWithType:UIButtonTypeCustom];
        UIView *pb, *pf;

        lb.frame = CGRectMake(12 + cw - 80, 226, 38, 24);
        [lb setTitle:@"歌词" forState:UIControlStateNormal];
        [lb setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.85] forState:UIControlStateNormal];
        lb.titleLabel.font = [UIFont systemFontOfSize:9.5 weight:UIFontWeightMedium];
        lb.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
        lb.layer.cornerRadius = 6;
        lb.layer.borderWidth = 1.0;
        lb.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.16].CGColor;
        [lb addTarget:self action:@selector(onLyrics) forControlEvents:UIControlEventTouchUpInside];
        {
            UILongPressGestureRecognizer *lp =
                [[UILongPressGestureRecognizer alloc] initWithTarget:self
                                                              action:@selector(onLyricSpeedLongPress:)];
            lp.minimumPressDuration = 1.0;
            lp.allowableMovement = 20.0;
            [lb addGestureRecognizer:lp];
        }
        [card addSubview:lb];
        gLyricBtn = lb;

        {
            UIButton *sbtn = [UIButton buttonWithType:UIButtonTypeCustom];

            sbtn.frame = CGRectMake(12 + cw - 38, 226, 38, 24);
            [sbtn setTitle:@"显示" forState:UIControlStateNormal];
            [sbtn setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.85] forState:UIControlStateNormal];
            sbtn.titleLabel.font = [UIFont systemFontOfSize:9.5 weight:UIFontWeightMedium];
            sbtn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
            sbtn.layer.cornerRadius = 6;
            sbtn.layer.borderWidth = 1.0;
            sbtn.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.16].CGColor;
            [sbtn addTarget:self action:@selector(onLyricShowToggle) forControlEvents:UIControlEventTouchUpInside];
            [card addSubview:sbtn];
            gLyricShowBtn = sbtn;
        }

        {
            UIButton *cbtn = [UIButton buttonWithType:UIButtonTypeCustom];

            cbtn.frame = CGRectMake(12 + cw - 122, 226, 38, 24);
            [cbtn setTitle:@"颜色" forState:UIControlStateNormal];
            [cbtn setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.85] forState:UIControlStateNormal];
            cbtn.titleLabel.font = [UIFont systemFontOfSize:9.5 weight:UIFontWeightMedium];
            cbtn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
            cbtn.layer.cornerRadius = 6;
            cbtn.layer.borderWidth = 1.0;
            cbtn.layer.borderColor = ACLyricTint().CGColor;
            cbtn.hidden = YES;
            [cbtn addTarget:self action:@selector(onLyricColor) forControlEvents:UIControlEventTouchUpInside];
            [card addSubview:cbtn];
            gLyricColorBtn = cbtn;
        }

        pb = [[UIView alloc] initWithFrame:CGRectMake(12, 258, cw, 4)];
        pb.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.14];
        pb.layer.cornerRadius = 2;
        pb.layer.masksToBounds = YES;
        [card addSubview:pb];

        pf = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 0, 4)];
        pf.backgroundColor = mtint;
        [pb addSubview:pf];
        gMusicProgFill = pf;

        {
            UIView *dot = [[UIView alloc] initWithFrame:CGRectMake(12, 256, 9, 9)];
            dot.backgroundColor = [UIColor whiteColor];
            dot.layer.cornerRadius = 4.5;
            dot.layer.shadowColor = mtint.CGColor;
            dot.layer.shadowOpacity = 0.9;
            dot.layer.shadowRadius = 4;
            dot.layer.shadowOffset = CGSizeZero;
            dot.userInteractionEnabled = NO;
            dot.hidden = YES;
            [card addSubview:dot];
            gMusicProgDot = dot;
        }

        {
            UIView *hit = [[UIView alloc] initWithFrame:CGRectMake(6, 250, cw + 12, 16)];

            hit.backgroundColor = [UIColor clearColor];
            hit.userInteractionEnabled = YES;
            [card addSubview:hit];
            gMusicProgHit = hit;

            {
                UIPanGestureRecognizer *pan =
                    [[UIPanGestureRecognizer alloc] initWithTarget:self
                                                            action:@selector(onProgPan:)];
                pan.minimumNumberOfTouches = 1;
                pan.maximumNumberOfTouches = 1;
                [hit addGestureRecognizer:pan];
            }
        }

        gLyricColor = [[NSUserDefaults standardUserDefaults] integerForKey:@"AC_lyric_color"];
        if (gLyricColor < 0 || gLyricColor > 7) gLyricColor = 0;
        [self glowBtn:gLyricBtn on:gLyricOn];
        [self glowBtn:gLyricShowBtn on:(gLyricOn && gLyricVisible)];
        [self syncLyricColorBtn];

        [gMusicProgTimer invalidate];
        gMusicProgTimer = [NSTimer scheduledTimerWithTimeInterval:0.4
                                                          target:self
                                                        selector:@selector(progTick)
                                                        userInfo:nil
                                                         repeats:YES];
    }

    /* 三键横向平分整条内容区，右边不留空 */
    {
        CGFloat bw3 = (cw - 20.0) / 3.0;

        b = ACMusicCtrlBtn(CGRectMake(12, 268, bw3, 32), @"上一首", self, @selector(musicPrev));
        [card addSubview:b];

        b = ACMusicCtrlBtn(CGRectMake(12 + bw3 + 10.0, 268, bw3, 32), @"播放",
                           self, @selector(musicToggle));
        {
            UIColor *tint = (gMusicSrc == 1)
                ? ((ACNELogged()) ? [UIColor colorWithRed:0.93 green:0.22 blue:0.28 alpha:1.0] : ACGreen())
                : ((ACQQLogged()) ? ACQQGreen() : ACGreen());

            b.backgroundColor = [tint colorWithAlphaComponent:0.26];
            b.layer.borderColor = [tint colorWithAlphaComponent:0.55].CGColor;
        }
        [card addSubview:b];
        gMusicPlayBtn = b;

        [card addSubview:ACMusicCtrlBtn(CGRectMake(12 + (bw3 + 10.0) * 2.0, 268, bw3, 32),
                                        @"下一首", self, @selector(musicNext))];
    }

    [card addSubview:ACMusicCtrlBtn(CGRectMake(12, 310, cw, 32),
                                    ((gMusicSrc == 1) ? @"搜索 网易云" : @"搜索 QQ 音乐"),
                                    self, @selector(askMusicSearch))];

    b = ACMusicCtrlBtn(CGRectMake(12, 350, cw, 30), @"关闭", self, @selector(onMusicClose));
    b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
    [card addSubview:b];

    /* 音乐卡不挂右上角关闭键，底部已有「关闭」 */

    {
        BOOL ne = (gMusicSrc == 1);
        BOOL on = ne ? ACNELogged() : ACQQLogged();
        UIColor *tint = ne
            ? [UIColor colorWithRed:0.93 green:0.22 blue:0.28 alpha:1.0]
            : ACQQGreen();
        if (on) {
            UIButton *ab = [UIButton buttonWithType:UIButtonTypeCustom];
            UIImageView *av;
            UIView *dot;

            ab.frame = CGRectMake(12, 11, 28, 28);
            ab.layer.cornerRadius = 14;
            ab.layer.masksToBounds = YES;
            ab.layer.borderWidth = 1.5;
            ab.layer.borderColor = [tint colorWithAlphaComponent:0.85].CGColor;
            ab.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
            [ab addTarget:self action:@selector(onQQAvatarTap) forControlEvents:UIControlEventTouchUpInside];
            [card addSubview:ab];

            av = [[UIImageView alloc] initWithFrame:CGRectMake(0, 0, 28, 28)];
            av.contentMode = UIViewContentModeScaleAspectFill;
            av.userInteractionEnabled = NO;
            av.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.06];
            [ab addSubview:av];
            if (!ne) gQQAvatar = av;

            dot = [[UIView alloc] initWithFrame:CGRectMake(20, 20, 7, 7)];
            dot.backgroundColor = tint;
            dot.layer.cornerRadius = 3.5;
            dot.layer.borderWidth = 1.0;
            dot.layer.borderColor = [UIColor colorWithWhite:0.09 alpha:1.0].CGColor;
            dot.userInteractionEnabled = NO;
            [ab addSubview:dot];

            {
                NSString *us = ne ? (gNEAvatar ?: @"") : ACQQAvatarURL();
                NSURL *u = us.length ? [NSURL URLWithString:us] : nil;

                if (u) {
                    [[[NSURLSession sharedSession] dataTaskWithURL:u
                        completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
                        UIImage *img = d.length ? [UIImage imageWithData:d] : nil;

                        if (!img) return;
                        dispatch_async(dispatch_get_main_queue(), ^{ av.image = img; });
                    }] resume];
                }
            }

            gQQLoginBtn = nil;
        } else {
            UIButton *ib = [UIButton buttonWithType:UIButtonTypeCustom];
            UIImage *ic = ACSym(@"music.note");

            ib.frame = CGRectMake(12, 11, 28, 28);
            ib.layer.cornerRadius = 14;
            ib.layer.masksToBounds = YES;
            ib.backgroundColor = ne ? [UIColor colorWithRed:0.93 green:0.22 blue:0.28 alpha:0.95] : ACQQGreen();
            [ib addTarget:self action:(ne ? @selector(onNELogin) : @selector(onQQLogin))
                forControlEvents:UIControlEventTouchUpInside];
            if (ne) {
                UIImage *lg = ACNELogoImage();

                if (lg) {
                    [ib setImage:lg forState:UIControlStateNormal];
                    ib.imageView.contentMode = UIViewContentModeScaleAspectFit;
                    ib.backgroundColor = [UIColor clearColor];
                    ib.layer.cornerRadius = 5;
                } else if (ic) {
                    [ib setImage:ic forState:UIControlStateNormal];
                    ib.tintColor = [UIColor whiteColor];
                } else {
                    [ib setTitle:@"♪" forState:UIControlStateNormal];
                    [ib setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
                    ib.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightBold];
                }
            } else {
                UIImage *lg = ACQQLogoImage();

                if (lg) {
                    [ib setImage:lg forState:UIControlStateNormal];
                    ib.imageView.contentMode = UIViewContentModeScaleAspectFit;
                    ib.backgroundColor = [UIColor clearColor];
                } else {
                    [ib setTitle:@"QQ" forState:UIControlStateNormal];
                    [ib setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
                    ib.titleLabel.font = [UIFont systemFontOfSize:9.5 weight:UIFontWeightBold];
                }
            }
            [card addSubview:ib];
            gQQLoginBtn = nil;
        }

        {
            NSInteger slotX = 46;
            NSInteger src;

            for (src = 0; src <= 1; src++) {
                UIButton *ob;
                UIColor *bg;
                UIImage *ic2;

                if (src == gMusicSrc) continue;

                ob = [UIButton buttonWithType:UIButtonTypeCustom];
                ob.frame = CGRectMake(slotX, 13, 24, 24);
                ob.tag = src;
                ob.layer.cornerRadius = 12;
                ob.layer.masksToBounds = YES;
                ob.alpha = 0.62;
                ob.layer.borderWidth = 1.0;
                ob.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.25].CGColor;
                ob.titleLabel.font = [UIFont systemFontOfSize:9 weight:UIFontWeightBold];
                [ob addTarget:self action:@selector(onMusicSrcPick:) forControlEvents:UIControlEventTouchUpInside];

                if (src == 1) {
                    bg = [UIColor colorWithRed:0.93 green:0.22 blue:0.28 alpha:0.95];
                } else {
                    bg = ACQQGreen();
                }
                ob.backgroundColor = bg;

                if (src == 1) {
                    UIImage *lgN = ACNELogoImage();

                    ic2 = ACSym(@"music.note");
                    if (lgN) {
                        [ob setImage:lgN forState:UIControlStateNormal];
                        ob.imageView.contentMode = UIViewContentModeScaleAspectFit;
                        ob.backgroundColor = [UIColor clearColor];
                        ob.layer.cornerRadius = 5;
                        ob.layer.borderWidth = 0;
                    } else if (ic2) {
                        [ob setImage:ic2 forState:UIControlStateNormal];
                        ob.tintColor = [UIColor whiteColor];
                    } else {
                        [ob setTitle:@"♪" forState:UIControlStateNormal];
                        [ob setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
                        ob.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightBold];
                    }
                } else {
                    UIImage *lg = ACQQLogoImage();

                    if (lg) {
                        [ob setImage:lg forState:UIControlStateNormal];
                        ob.imageView.contentMode = UIViewContentModeScaleAspectFit;
                        ob.backgroundColor = [UIColor clearColor];
                        ob.layer.borderWidth = 0;
                    } else {
                        [ob setTitle:@"QQ" forState:UIControlStateNormal];
                        [ob setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
                        ob.titleLabel.font = [UIFont systemFontOfSize:8.5 weight:UIFontWeightBold];
                    }
                }
                [card addSubview:ob];
                slotX += 28;
            }
        }
    }

    [self reloadMusicRows];

    if (gMusicTracks.count) {
        [self updateMusicNow:ACMusicNowText()];
    } else if (gMusicSrc == 1) {
        if (ACNELogged()) {
            [self neDaily];
        } else {
            [self neGuessLike];
        }
    } else if (ACQQLogged()) {
        [self qqLoadChart];
    } else {
        [self loadMusicChart];
    }

    /* 卡打开就把当前歌的歌词预热，点「歌词」直接出 */
    [self lyricWarm];
}

- (void)loadMusicChart
{
    NSMutableURLRequest *req = ACMusicReq(@"https://music.163.com/api/playlist/detail?id=3778678", nil);

    [[[NSURLSession sharedSession] dataTaskWithRequest:req
                                    completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        NSDictionary *j = ACJSONDict(d);
        NSDictionary *res = [j[@"result"] isKindOfClass:[NSDictionary class]] ? j[@"result"] : nil;
        NSArray *tracks = [res[@"tracks"] isKindOfClass:[NSArray class]] ? res[@"tracks"] : nil;
        NSArray *privs = [res[@"privileges"] isKindOfClass:[NSArray class]] ? res[@"privileges"] : nil;
        NSMutableArray *out = [NSMutableArray array];
        NSUInteger k;

        for (k = 0; k < tracks.count; k++) {
            NSDictionary *s = tracks[k];
            NSDictionary *t = ACTrackFromSong(s);

            if (t) {
                NSMutableDictionary *mt = [t mutableCopy];
                NSDictionary *pv = (privs && k < privs.count) ? privs[k] : nil;

                if ([pv isKindOfClass:[NSDictionary class]]) {
                    if ([pv[@"st"] integerValue] < 0 || [pv[@"pl"] integerValue] <= 0) {
                        mt[@"vip"] = @(YES);
                    }
                }
                [out addObject:mt];
            }
            if (out.count >= 60) break;
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            if (!out.count) {
                [self updateMusicNow:@"热歌榜没拉到，点下面搜索试试"];
                return;
            }

            gMusicTracks = out;
            gMusicListName = [NSString stringWithFormat:@"热歌榜 · %ld 首", (long)out.count];
            [self reloadMusicRows];
            [self updateMusicNow:ACMusicNowText()];
        });
    }] resume];
}

- (void)askMusicSearch
{
    UIAlertController *al;
    UIWindow *appWin;
    UIViewController *host;
    __block UITextField *field = nil;

    if (!self.window) return;

    al = [UIAlertController alertControllerWithTitle:((gMusicSrc == 1) ? @"搜索网易云音乐" : @"搜索 QQ 音乐")
                                             message:((gMusicSrc == 1)
                                                      ? @"只在网易云曲库里找，输入歌名或歌手"
                                                      : (ACQQLogged() ? @"只在 QQ 音乐曲库里找，输入歌名或歌手"
                                                                      : @"还没登录 QQ 音乐，先去登录才能搜"))
                                      preferredStyle:UIAlertControllerStyleAlert];
    [al addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"例如：周杰伦 / 孤勇者";
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
        tf.returnKeyType = UIReturnKeySearch;
        field = tf;
    }];

    [al addAction:[UIAlertAction actionWithTitle:@"取消"
                                          style:UIAlertActionStyleCancel
                                        handler:^(UIAlertAction *a) {
        gAllowWindowKey = NO;
        if (appWin) [appWin makeKeyWindow];
    }]];
    [al addAction:[UIAlertAction actionWithTitle:@"搜索"
                                          style:UIAlertActionStyleDefault
                                        handler:^(UIAlertAction *a) {
        NSString *kw = [field.text stringByTrimmingCharactersInSet:
                        [NSCharacterSet whitespaceAndNewlineCharacterSet]];

        gAllowWindowKey = NO;
        if (appWin) [appWin makeKeyWindow];

        if (kw.length) [self musicSearch:kw];
    }]];

    appWin = [self appKeyWindow];

    gAllowWindowKey = YES;
    [self.window makeKeyWindow];

    host = self.window.rootViewController;
    if (host) host = [self topVC:host];

    if (!host) {
        gAllowWindowKey = NO;
        [self setHUD:@"拿不到窗口，键盘弹不出来"];
        return;
    }

    @try {
        [host presentViewController:al animated:YES completion:^{
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                if (field && !field.isFirstResponder && al.presentingViewController) {
                    [field becomeFirstResponder];
                }
            });
        }];
    } @catch (NSException *e) {
        gAllowWindowKey = NO;
        if (appWin) [appWin makeKeyWindow];
        [self setHUD:@"键盘不可用"];
    }
}

- (void)musicSearch:(NSString *)kw
{
    if (![kw isKindOfClass:[NSString class]] || !kw.length) return;

    /* 用哪个播放器就搜哪个平台，绝不跨平台回落 */
    if (gMusicSrc == 1) {
        /* 网易云搜索不需要登录，直接搜 */
        [self neSearch:kw];
        return;
    }
    if (!ACQQLogged()) {
        [self updateMusicNow:@"先登录 QQ 音乐再搜索"];
        [self setHUD:@"先登录 QQ 音乐，不然搜不到"];
        return;
    }
    [self qqSearch:kw];
}

- (void)onMusicRow:(UIButton *)b
{
    NSInteger i = b.tag - 9100;

    if (i < 0 || i >= (NSInteger)gMusicTracks.count) return;
    gMusicMiss = 0;
    [self playMusicAt:i];
}

- (void)playMusicAt:(NSInteger)i
{
    if (i < 0 || i >= (NSInteger)gMusicTracks.count) return;

    if ([gMusicTracks[i][@"src"] isEqualToString:@"qqdiss"]) {
        [self qqLoadDiss:gMusicTracks[i][@"id"] title:gMusicTracks[i][@"name"]];
        return;
    }
    if ([gMusicTracks[i][@"src"] isEqualToString:@"nediss"]) {
        [self neLoadDiss:gMusicTracks[i][@"id"] title:gMusicTracks[i][@"name"]];
        return;
    }

    gMusicIndex = i;
    [self reloadMusicRows];
    [self updateMusicNow:@"加载中…"];
    if (gLyricOn) [self lyricFetch:YES];
    [self musicFetchURLFor:i];

    /* 先把这首和下一首的歌词抓进缓存，点「歌词」就不用等 */
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (gMusicIndex == i) [self lyricWarm];
    });
}

- (void)musicFetchURLFor:(NSInteger)i
{
    NSDictionary *t;
    NSString *body;
    NSMutableURLRequest *req;

    if (i < 0 || i >= (NSInteger)gMusicTracks.count) return;

    t = gMusicTracks[i];

    if ([t[@"src"] isEqualToString:@"qq"]) {
        [self qqFetchURLFor:t[@"id"] at:i];
        return;
    }

    body = [NSString stringWithFormat:@"ids=[%@]&level=standard&encodeType=mp3", t[@"id"]];
    req = ACMusicReq(@"https://music.163.com/api/song/enhance/player/url/v1?encodeType=mp3", body);

    [[[NSURLSession sharedSession] dataTaskWithRequest:req
                                    completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        NSDictionary *j = ACJSONDict(d);
        NSArray *arr = [j[@"data"] isKindOfClass:[NSArray class]] ? j[@"data"] : nil;
        NSDictionary *o = arr.count ? arr[0] : nil;
        NSString *u = [o[@"url"] isKindOfClass:[NSString class]] ? o[@"url"] : nil;
        NSMutableURLRequest *dr;
        NSDictionary *ft = [o[@"freeTrialInfo"] isKindOfClass:[NSDictionary class]] ? o[@"freeTrialInfo"] : nil;
        double size = [o[@"size"] doubleValue];
        double time = [o[@"time"] doubleValue];
        double br = [o[@"br"] doubleValue];
        double need = (br > 0 && time > 0) ? (br * time / 8000.0) : 0.0;
        BOOL trial = (ft != nil) || (need > 0 && size > 0 && size < need * 0.75);

        if (!u.length) {
            dispatch_async(dispatch_get_main_queue(), ^{ [self musicSkip:i why:nil]; });
            return;
        }

        if (trial) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (i >= 0 && i < (NSInteger)gMusicTracks.count) {
                    NSMutableDictionary *mt = [gMusicTracks[i] mutableCopy];
                    mt[@"vip"] = @(YES);
                    gMusicTracks[i] = mt;
                    [self reloadMusicRows];
                }
                [self musicSkip:i why:@"会员专享，只能试听一小段"];
            });
            return;
        }

        if ([u hasPrefix:@"http://"]) {
            u = [@"https://" stringByAppendingString:[u substringFromIndex:7]];
        }

        dr = ACMusicReq(u, nil);
        [[[NSURLSession sharedSession] dataTaskWithRequest:dr
                                        completionHandler:^(NSData *ad, NSURLResponse *ar, NSError *ae) {
            if (!ad.length) {
                dispatch_async(dispatch_get_main_queue(), ^{ [self musicSkip:i why:nil]; });
                return;
            }

            if ((need > 0 && ad.length < need * 0.75) || (size > 0 && ad.length < size * 0.9)) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (i >= 0 && i < (NSInteger)gMusicTracks.count) {
                        NSMutableDictionary *mt = [gMusicTracks[i] mutableCopy];
                        mt[@"vip"] = @(YES);
                        gMusicTracks[i] = mt;
                        [self reloadMusicRows];
                    }
                    [self musicSkip:i why:@"只拿到试听片段"];
                });
                return;
            }

            dispatch_async(dispatch_get_main_queue(), ^{ [self musicStartData:ad at:i]; });
        }] resume];
    }] resume];
}

- (void)musicStartData:(NSData *)data at:(NSInteger)i
{
    id<ACVolPlayerProto> p;

    if (i != gMusicIndex) return;

    if (!ACMusicPlayerClass()) {
        [self updateMusicNow:@"这台设备放不了音乐"];
        return;
    }

    p = (id<ACVolPlayerProto>)[[ACMusicPlayerClass() alloc] initWithData:data error:NULL];
    if (!p) {
        [self musicSkip:i];
        return;
    }

    if (!gMusicDone) gMusicDone = [[ACMusicDone alloc] init];

    {
        __weak ACManager *ws = self;

        gMusicDone.onDone = ^{
            dispatch_async(dispatch_get_main_queue(), ^{ [ws musicAdvance]; });
        };
    }

    @try {
        [gMusicPlayer stop];
        gMusicPlayer = p;
        [p setNumberOfLoops:0];
        [p setVolume:0.9];
        [p setDelegate:gMusicDone];
        ACPlayerVoid(p, @"play");
    } @catch (NSException *ex) {
        [self updateMusicNow:@"播放失败"];
        return;
    }

    gMusicMiss = 0;
    if (i >= 0 && i < (NSInteger)gMusicTracks.count) {
        [self acPushHistory:gMusicTracks[i]];
    }
    [self updateMusicNow:ACMusicNowText()];

}

- (void)musicSkip:(NSInteger)i
{
    [self musicSkip:i why:nil];
}

- (void)musicSkip:(NSInteger)i why:(NSString *)why
{
    NSInteger n = (NSInteger)gMusicTracks.count;

    if (i != gMusicIndex || n <= 1) {
        [self updateMusicNow:@"这首暂时放不了"];
        return;
    }

    gMusicMiss++;
    if (gMusicMiss >= n) {

        gMusicMiss = 0;
        [self updateMusicNow:@"这批歌大多要会员，换个关键词搜个免费的"];
        return;
    }

    if (why.length) {
        [self updateMusicNow:[NSString stringWithFormat:@"%@，自动跳下一首…", why]];
    } else {
        [self updateMusicNow:@"这首放不了，自动跳下一首…"];
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (i != gMusicIndex) return;
        [self playMusicAt:(i + 1) % n];
    });
}

- (void)musicToggle
{
    BOOL playing = NO;

    if (!gMusicPlayer) {
        if (gMusicTracks.count) [self playMusicAt:(gMusicIndex >= 0 ? gMusicIndex : 0)];
        return;
    }

    @try { playing = [(id<ACVolPlayerProto>)gMusicPlayer isPlaying]; } @catch (NSException *e) { }

    @try {
        if (playing) ACPlayerVoid(gMusicPlayer, @"pause");
        else ACPlayerVoid(gMusicPlayer, @"play");
    } @catch (NSException *e) { }

    [self updateMusicNow:ACMusicNowText()];
}

- (void)musicPrev
{
    NSInteger n = (NSInteger)gMusicTracks.count;

    if (!n) return;
    if (gMusicIndex <= 0) [self playMusicAt:n - 1];
    else [self playMusicAt:gMusicIndex - 1];
}

- (void)musicNext
{
    NSInteger n = (NSInteger)gMusicTracks.count;

    if (!n) return;
    [self playMusicAt:(gMusicIndex + 1) % n];
}

- (void)musicStop
{
    id p = gMusicPlayer;

    if (gMusicDone) gMusicDone.onDone = nil;

    gMusicPlayer = nil;
    gMusicIndex = -1;

    @try { [(id<ACVolPlayerProto>)p setVolume:0.0]; } @catch (NSException *e) { }
    @try { [(id<ACVolPlayerProto>)p setDelegate:nil]; } @catch (NSException *e) { }
    ACPlayerVoid(p, @"pause");
    ACPlayerVoid(p, @"stop");

    if (p) {
        NSInteger k;

        for (k = 1; k <= 2; k++) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.12 * k * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                ACPlayerVoid(p, @"pause");
                ACPlayerVoid(p, @"stop");
            });
        }
    }

    gLyricList = nil;
    gLyricListLabels = nil;
    gLyricListHi = -99;
    gLyricListing = NO;

    gMusicCard = nil;
    gMusicGen++;
}

- (void)musicAdvance
{
    NSInteger n = (NSInteger)gMusicTracks.count;

    if (!n || gMusicIndex < 0) return;
    [self playMusicAt:(gMusicIndex + 1) % n];
}

- (void)onProgPan:(UIPanGestureRecognizer *)g
{
    id<ACMusicPlayable> p = (id<ACMusicPlayable>)gMusicPlayer;
    UIView *bg = gMusicProgFill ? gMusicProgFill.superview : nil;
    UIView *dot = gMusicProgDot;
    UIView *host = dot ? dot.superview : nil;
    CGPoint q;
    double dur = 0.0;
    CGFloat r, bw;
    CGRect f;

    if (!p || !bg || !g) return;

    dur = ACPlayerNum(p, @"duration");
    if (!(dur > 0.0)) return;

    bw = bg.bounds.size.width;
    q = [g locationInView:bg];
    r = (bw > 1.0) ? (q.x / bw) : 0.0;
    if (r < 0.0) r = 0.0;
    if (r > 1.0) r = 1.0;

    ACPlayerSeek(p, dur * (double)r);

    f = bg.bounds;
    f.origin = CGPointZero;
    f.size.width = bw * r;
    gMusicProgFill.frame = f;

    if (dot && host) {
        CGRect d = dot.frame;
        CGPoint o = [bg convertPoint:CGPointZero toView:host];

        d.origin.x = o.x + bw * r - d.size.width / 2.0;
        d.origin.y = o.y + (bg.bounds.size.height - d.size.height) / 2.0;
        dot.frame = d;
        dot.hidden = (g.state == UIGestureRecognizerStateEnded ||
                      g.state == UIGestureRecognizerStateCancelled ||
                      g.state == UIGestureRecognizerStateFailed);
    }

    if (gLyricOn && gLyricBar) {
        if (g.state == UIGestureRecognizerStateBegan ||
            g.state == UIGestureRecognizerStateChanged) {
            [self lyricTick];
        }
    }
}

- (void)progTick
{
    id<ACMusicPlayable> p = (id<ACMusicPlayable>)gMusicPlayer;
    UIView *bg = gMusicProgFill ? gMusicProgFill.superview : nil;
    double cur = 0.0, dur = 0.0, r = 0.0;
    CGRect f;

    if (!gMusicCard || !bg) {
        [gMusicProgTimer invalidate];
        gMusicProgTimer = nil;
        return;
    }
    if (!p) return;

    cur = ACPlayerNum(p, @"currentTime");
    dur = ACPlayerNum(p, @"duration");
    if (!(dur > 0.0)) return;

    r = cur / dur;
    if (r < 0.0) r = 0.0;
    if (r > 1.0) r = 1.0;

    f = bg.bounds;
    f.origin = CGPointZero;
    f.size.width = f.size.width * r;
    gMusicProgFill.frame = f;
}

- (void)lyricListMode:(BOOL)on
{
    if (gMusicScroll) gMusicScroll.hidden = on;
    if (!gLyricList) return;

    gLyricList.hidden = !on;
    if (on) {
        [self lyricListBuild];
    } else {
        gLyricListHi = -99;
    }
}

- (void)lyricListBuild
{
    CGFloat w;
    NSInteger i, n;
    UIColor *dim = [UIColor colorWithWhite:1.0 alpha:0.55];

    if (!gLyricList) return;

    {
        NSArray *old = [gLyricList.subviews copy];

        for (UIView *v in old) [v removeFromSuperview];
    }

    gLyricListLabels = [NSMutableArray array];
    gLyricListHi = -99;

    w = gLyricList.bounds.size.width;
    n = (NSInteger)gLyricLines.count;

    if (!n) {
        UILabel *t = [[UILabel alloc] initWithFrame:CGRectMake(0, 10, w, 20)];
        t.text = ((gMusicSrc != 1 && !ACQQLogged()) ? @"请先登录 QQ 音乐" : @"正在获取歌词…");
        t.textColor = dim;
        t.font = [UIFont systemFontOfSize:10];
        t.textAlignment = NSTextAlignmentCenter;
        t.backgroundColor = [UIColor clearColor];
        [gLyricList addSubview:t];
        gLyricList.contentSize = CGSizeMake(w, 40);
        return;
    }

    for (i = 0; i < n; i++) {
        UILabel *r = [[UILabel alloc] initWithFrame:CGRectMake(0, 6 + i * 22.0, w, 22.0)];
        r.text = gLyricLines[i][@"s"];
        r.textColor = dim;
        r.font = [UIFont systemFontOfSize:10.5];
        r.textAlignment = NSTextAlignmentCenter;
        r.backgroundColor = [UIColor clearColor];
        r.lineBreakMode = NSLineBreakByTruncatingTail;
        [gLyricList addSubview:r];
        [gLyricListLabels addObject:r];
    }
    gLyricList.contentSize = CGSizeMake(w, 12 + n * 22.0);
    gLyricList.contentOffset = CGPointZero;
}

- (void)lyricListText:(NSString *)text
{
    CGFloat w;
    NSArray *old;
    UILabel *t;

    if (!gLyricList) return;

    old = [gLyricList.subviews copy];
    for (UIView *v in old) [v removeFromSuperview];

    gLyricListLabels = [NSMutableArray array];
    gLyricListHi = -99;

    w = gLyricList.bounds.size.width;
    t = [[UILabel alloc] initWithFrame:CGRectMake(0, 10, w, 20)];
    t.text = text;
    t.textColor = [UIColor colorWithWhite:1.0 alpha:0.72];
    t.font = [UIFont systemFontOfSize:10.5];
    t.textAlignment = NSTextAlignmentCenter;
    t.backgroundColor = [UIColor clearColor];
    [gLyricList addSubview:t];
    gLyricList.contentSize = CGSizeMake(w, 40);
    gLyricList.contentOffset = CGPointZero;
}

- (void)lyricListMark:(NSInteger)idx
{
    NSInteger i, n;
    UILabel *cur = nil;
    CGFloat top, h;

    if (!gLyricList || gLyricList.hidden) return;
    if (!gLyricListLabels.count) return;
    if (idx == gLyricListHi) return;
    gLyricListHi = idx;

    n = (NSInteger)gLyricListLabels.count;
    for (i = 0; i < n; i++) {
        UILabel *r = gLyricListLabels[i];
        BOOL on = (i == idx);
        r.textColor = on ? ACLyricTint() : [UIColor colorWithWhite:1.0 alpha:0.55];
        r.font = on ? [UIFont boldSystemFontOfSize:11.5] : [UIFont systemFontOfSize:10.5];
        if (on) cur = r;
    }
    if (!cur) return;

    h = gLyricList.bounds.size.height;
    top = cur.center.y - h * 0.5;
    if (top > gLyricList.contentSize.height - h) top = gLyricList.contentSize.height - h;
    if (top < 0.0) top = 0.0;
    [gLyricList setContentOffset:CGPointMake(0, top) animated:YES];
}

- (void)onLyrics
{
    /* QQ 音乐没登录：点歌词只提示登录，不空转一个列表 */
    if (gMusicSrc != 1 && !ACQQLogged()) {
        [self updateMusicNow:@"请先登录 QQ 音乐"];
        return;
    }

    /* 列表已经打开：再点一次就回音乐列表（加载中也能退，不必等歌词回来） */
    if (gLyricListing) {
        if (gLyricOn) {
            [self lyricOff];
        } else {
            gLyricWant = NO;
            gLyricListing = NO;
            [self lyricListMode:NO];
            [self glowBtn:gLyricBtn on:NO];
        }
        return;
    }

    gLyricListing = YES;
    gLyricWant = YES;
    [self lyricListMode:YES];
    [self glowBtn:gLyricBtn on:YES];
    [self lyricFetch:NO];
}

- (void)lyricClearBar
{
    gLyricLines = nil;
    gLyricSa = nil;
    gLyricSb = nil;
    ACLyricCacheClear();
    gLyricHi = -1;
    gLyricVisible = NO;
    gLyricPair = -99;
    gLyricFading = NO;
    gLyricB = nil;
    gLyricA2 = nil;
    gLyricB2 = nil;
    gLyricMaskA = nil;
    gLyricMaskB = nil;
    gLyricAw = 0.0;
    gLyricBw = 0.0;
    gLyricLW = 0.0;

    [gLyricTimer invalidate];
    gLyricTimer = nil;

    [gLyricBar removeFromSuperview];
    gLyricBar = nil;

    [self glowBtn:gLyricShowBtn on:NO];
    [self syncLyricColorBtn];
}

- (void)lyricFetch:(BOOL)quiet
{
    NSDictionary *t;
    NSString *sid;
    NSString *key;
    NSArray *hit;
    BOOL ne = (gMusicSrc == 1);

    /* 没登录就别去要歌词了，直接把话说明白 */
    if (!ne && !ACQQLogged()) {
        if (!quiet) [self updateMusicNow:@"请先登录 QQ 音乐"];
        if (gLyricListing) [self lyricListText:@"请先登录 QQ 音乐"];
        return;
    }

    if (gMusicIndex < 0 || gMusicIndex >= (NSInteger)gMusicTracks.count) {
        if (!quiet) [self updateMusicNow:@"先播一首歌再看歌词"];
        return;
    }
    t = gMusicTracks[gMusicIndex];
    sid = [t[@"id"] description];
    if (![sid isKindOfClass:[NSString class]] || !sid.length) {
        if (!quiet) [self updateMusicNow:@"这首歌没有歌词"];
        return;
    }

    /* 缓存命中：立刻上歌词，不再走网络 */
    key = ACLyricCacheKey(ne ? 1 : 0, sid);
    hit = ACLyricCacheGet(key);
    if (hit.count) {
        if (gLyricListing) [self lyricsShowWithLines:hit];
        return;
    }

    if (!quiet) [self updateMusicNow:@"正在找歌词…"];

    ACLyricCacheInit();
    if ([gLyricTextBusy containsObject:key]) return;   /* 同一首已经在路上 */
    [gLyricTextBusy addObject:key];

    ACLyricRequest(ne ? 1 : 0, sid, ^(NSArray *ls) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [gLyricTextBusy removeObject:key];

            if (ls.count) ACLyricCachePut(key, ls);

            if (ls.count) {
                if (gLyricListing) [self lyricsShowWithLines:ls];
            } else if (quiet) {
                [self lyricClearBar];
            } else {
                [self updateMusicNow:@"这首歌没有歌词"];
            }
        });
    });
}

/* 后台预热：当前这首 + 下一首的歌词先抓进缓存，点「歌词」就是秒开 */
- (void)lyricWarm
{
    NSInteger i, c = 0, n = (NSInteger)gMusicTracks.count;
    NSInteger idx[2];
    BOOL ne = (gMusicSrc == 1);

    if (n <= 0 || gMusicIndex < 0 || gMusicIndex >= n) return;

    idx[c++] = gMusicIndex;
    if (n > 1) idx[c++] = (gMusicIndex + 1) % n;

    ACLyricCacheInit();

    for (i = 0; i < c; i++) {
        NSDictionary *t = gMusicTracks[idx[i]];
        NSString *sid = [t[@"id"] description];
        NSString *key;

        if (![sid isKindOfClass:[NSString class]] || !sid.length) continue;
        key = ACLyricCacheKey(ne ? 1 : 0, sid);
        if (ACLyricCacheGet(key)) continue;
        if ([gLyricTextBusy containsObject:key]) continue;
        [gLyricTextBusy addObject:key];

        ACLyricRequest(ne ? 1 : 0, sid, ^(NSArray *ls) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [gLyricTextBusy removeObject:key];
                if (ls.count) ACLyricCachePut(key, ls);
            });
        });
    }
}

- (void)glowBtn:(UIButton *)b on:(BOOL)on
{
    UIColor *mtint = (gMusicSrc == 1)
        ? [UIColor colorWithRed:0.93 green:0.22 blue:0.28 alpha:1.0]
        : ACQQGreen();

    if (!b) return;

    if (on) {
        b.backgroundColor = [mtint colorWithAlphaComponent:0.55];
        b.layer.borderColor = [mtint colorWithAlphaComponent:0.95].CGColor;
        b.layer.shadowColor = mtint.CGColor;
        b.layer.shadowOpacity = 0.9;
        b.layer.shadowRadius = 8;
        b.layer.shadowOffset = CGSizeZero;
        [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    } else {
        b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
        b.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.16].CGColor;
        b.layer.shadowOpacity = 0.0;
        [b setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.85] forState:UIControlStateNormal];
    }
}

- (void)onLyricShowToggle
{
    if (!gLyricLines.count || !gLyricBar) {
        [self updateMusicNow:@"先点左边的歌词"];
        return;
    }

    gLyricWant = !gLyricWant;
    gLyricVisible = gLyricWant;
    gLyricBar.hidden = !gLyricVisible;
    [self glowBtn:gLyricShowBtn on:gLyricVisible];
    [self syncLyricColorBtn];

    /* 关闭悬浮只是一行字消失，计时不能停：卡片里的整首歌词还要继续跟着走 */
    if (!gLyricTimer) {
        [gLyricTimer invalidate];
        gLyricTimer = [NSTimer scheduledTimerWithTimeInterval:0.033
                                                       target:self
                                                     selector:@selector(lyricTick)
                                                     userInfo:nil
                                                      repeats:YES];
    }
    [self lyricTick];
}

- (void)onLyricColor
{
    gLyricColor = (gLyricColor + 1) % 8;
    [[NSUserDefaults standardUserDefaults] setInteger:gLyricColor forKey:@"AC_lyric_color"];

    if (gLyricA) gLyricA.layer.shadowColor = ACLyricTint().CGColor;
    if (gLyricColorBtn) gLyricColorBtn.layer.borderColor = ACLyricTint().CGColor;

    gLyricHi = -2;
    [self lyricTick];
}

- (UIView *)lyricSheetCard
{
    if (gLyricSpeedCard && gLyricSpeedCard.window) return gLyricSpeedCard;
    return nil;
}

- (void)lyricOffsetStep:(double)d
{
    UIView *card = [self lyricSheetCard];
    UILabel *t;

    ACLyricOffsetSet(ACLyricOffsetVal() + d);

    t = ACSheetTitleLabel(card);
    if (t) t.text = ACLyricOffsetTitle();

    if (gLyricOn && gLyricBar) [self lyricTick];
}

- (void)onLyricLater
{
    [self lyricOffsetStep:-0.1];
}

- (void)onLyricReset
{
    ACLyricOffsetSet(0.0);

    {
        UILabel *t = ACSheetTitleLabel([self lyricSheetCard]);

        if (t) t.text = ACLyricOffsetTitle();
    }
    if (gLyricOn && gLyricBar) [self lyricTick];
}

- (void)onLyricEarlier
{
    [self lyricOffsetStep:0.1];
}

- (void)onLyricSpeedLongPress:(UILongPressGestureRecognizer *)g
{
    UIView *card;
    UIView *line;
    UIButton *done;
    CGFloat w, iw;
    NSInteger i;
    NSArray *caps = @[@"延后0.1秒", @"重置", @"提前0.1秒"];
    NSArray *glyphs = @[@"◁|", @"↺", @"|▷"];

    if (!g || g.state != UIGestureRecognizerStateBegan) return;

    card = [self acOldSheet:ACLyricOffsetTitle() height:200 stacked:YES];
    if (!card) return;
    gLyricSpeedCard = card;

    w = card.bounds.size.width;
    iw = w / 3.0;

    for (i = 0; i < 3; i++) {
        UILabel *gl = [self label:glyphs[(NSUInteger)i]
                             size:27 color:[UIColor whiteColor] bold:NO];
        UILabel *cp = [self label:caps[(NSUInteger)i]
                             size:10.5 color:[UIColor colorWithWhite:1.0 alpha:0.85] bold:NO];
        UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];

        gl.frame = CGRectMake(iw * (CGFloat)i, 62, iw, 36);
        gl.textAlignment = NSTextAlignmentCenter;
        [card addSubview:gl];

        cp.frame = CGRectMake(iw * (CGFloat)i, 100, iw, 15);
        cp.textAlignment = NSTextAlignmentCenter;
        [card addSubview:cp];

        b.frame = CGRectMake(iw * (CGFloat)i, 56, iw, 66);
        b.backgroundColor = [UIColor clearColor];
        if (i == 0) {
            [b addTarget:self action:@selector(onLyricLater) forControlEvents:UIControlEventTouchUpInside];
        } else if (i == 1) {
            [b addTarget:self action:@selector(onLyricReset) forControlEvents:UIControlEventTouchUpInside];
        } else {
            [b addTarget:self action:@selector(onLyricEarlier) forControlEvents:UIControlEventTouchUpInside];
        }
        [card addSubview:b];
    }

    line = [[UIView alloc] initWithFrame:CGRectMake(0, 133, w, 0.5)];
    line.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.07];
    line.userInteractionEnabled = NO;
    [card addSubview:line];

    done = [UIButton buttonWithType:UIButtonTypeCustom];
    done.frame = CGRectMake(0, 133.5, w, 66);
    [done setTitle:@"完成" forState:UIControlStateNormal];
    [done setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    done.titleLabel.font = [UIFont systemFontOfSize:15.5 weight:UIFontWeightMedium];
    done.backgroundColor = [UIColor clearColor];
    [done addTarget:self action:@selector(closeTopSheet) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:done];
}

- (void)syncLyricColorBtn
{
    if (!gLyricColorBtn) return;
    gLyricColorBtn.hidden = !(gLyricOn && gLyricVisible);
    gLyricColorBtn.layer.borderColor = ACLyricTint().CGColor;
}

- (void)glowLyricBtns:(BOOL)on
{
    [self glowBtn:gLyricBtn on:on];
    [self glowBtn:gLyricShowBtn on:on];
}

- (void)lyricOff
{
    gLyricOn = NO;
    gLyricWant = NO;
    gLyricVisible = NO;
    gLyricHi = -1;
    gLyricLines = nil;
    gLyricSa = nil;
    gLyricSb = nil;
    ACLyricCacheClear();
    gLyricPair = -99;
    gLyricFading = NO;
    gLyricB = nil;
    gLyricA2 = nil;
    gLyricB2 = nil;
    gLyricMaskA = nil;
    gLyricMaskB = nil;
    gLyricAw = 0.0;
    gLyricBw = 0.0;
    gLyricLW = 0.0;

    [gLyricTimer invalidate];
    gLyricTimer = nil;

    [gLyricBar removeFromSuperview];
    gLyricBar = nil;

    gLyricListLabels = nil;
    gLyricListing = NO;
    [self lyricListMode:NO];

    [self glowLyricBtns:NO];
    [self syncLyricColorBtn];
}

static NSMutableDictionary *gLyricCache = nil;

static double ACVocalWeight(NSString *ch)
{
    unichar c;

    if (!ch.length) return 1.0;
    c = [ch characterAtIndex:0];

    /* 空白：换气，留一点时间但不算唱 */
    if (c == ' ' || c == '\t' || c == 0x00A0 || c == 0x3000) return 0.45;

    /* 中文标点 / 停顿：整句在这里慢下来 */
    if ((c >= 0x3000 && c <= 0x303F) || (c >= 0xFF01 && c <= 0xFF0F) ||
        (c >= 0xFF1A && c <= 0xFF20) || (c >= 0xFF3B && c <= 0xFF40) ||
        (c >= 0xFF5B && c <= 0xFF65)) return 1.65;

    /* 英文标点：短停 */
    if (c == ',' || c == '.' || c == '!' || c == '?' || c == ';' ||
        c == ':' || c == '\'' || c == '"' || c == '-' || c == '~') return 0.85;

    /* 汉字：正拍 */
    if (c >= 0x4E00 && c <= 0x9FFF) return 1.0;

    /* 假名 / 韩文 */
    if ((c >= 0x3040 && c <= 0x30FF) || (c >= 0xAC00 && c <= 0xD7AF)) return 1.0;

    /* 英文数字：略快 */
    if ((c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')) return 0.72;

    return 0.95;
}

static void ACLyricCacheClear(void)
{
    [gLyricCache removeAllObjects];
}

/* 逐字宽度 + 逐字节拍权重；只算一次，之后每帧查表 */
static void ACLyricMetrics(NSString *s, UIFont *f, double *sumW, double *sumV)
{
    NSArray *ws, *vs;
    NSString *key;
    NSUInteger i, n;
    double sw = 0.0, sv = 0.0;

    if (sumW) *sumW = 0.0;
    if (sumV) *sumV = 0.0;

    if (![s isKindOfClass:[NSString class]] || !s.length || !f) return;

    if (!gLyricCache) gLyricCache = [NSMutableDictionary dictionary];
    key = [NSString stringWithFormat:@"%@|%.1f", s, (double)f.pointSize];
    ws = gLyricCache[key];

    if (![ws isKindOfClass:[NSArray class]] || ws.count != 2) {
        NSMutableArray *aw = [NSMutableArray array];
        NSMutableArray *av = [NSMutableArray array];

        n = s.length;
        i = 0;
        while (i < n) {
            NSRange rg = [s rangeOfComposedCharacterSequenceAtIndex:i];
            NSString *ch = [s substringWithRange:rg];
            CGSize sz = [ch sizeWithAttributes:@{NSFontAttributeName: f}];

            [aw addObject:@(sz.width)];
            [av addObject:@(ACVocalWeight(ch))];
            i = rg.location + rg.length;
        }
        ws = @[aw, av];
        if (gLyricCache.count > 400) [gLyricCache removeAllObjects];
        gLyricCache[key] = ws;
    }

    for (id v in ws[0]) sw += [v doubleValue];
    for (id v in ws[1]) sv += [v doubleValue];

    if (sumW) *sumW = sw;
    if (sumV) *sumV = sv;
}

/* 时间进度 r → 填充像素宽：标点/换气处慢，字密处快，整句仍然准点唱完 */
static CGFloat ACLyricFillWidth(NSString *s, UIFont *f, double r, CGFloat totalW)
{
    NSArray *ws, *vs;
    NSString *key;
    double sumW = 0.0, sumV = 0.0, target, accW = 0.0, accV = 0.0;
    NSUInteger i, n;
    CGFloat out;

    if (totalW <= 0.0 || ![s isKindOfClass:[NSString class]] || !s.length) return 0.0;
    if (r <= 0.0) return 0.0;
    if (r >= 1.0) return totalW;

    ACLyricMetrics(s, f, &sumW, &sumV);
    if (sumW <= 0.0 || sumV <= 0.0) return totalW * (CGFloat)r;

    key = [NSString stringWithFormat:@"%@|%.1f", s, (double)f.pointSize];
    ws = gLyricCache[key];
    if (![ws isKindOfClass:[NSArray class]] || ws.count != 2) return totalW * (CGFloat)r;

    target = r * sumV;
    n = [ws[0] count];

    out = totalW;
    for (i = 0; i < n; i++) {
        double cw = [ws[0][i] doubleValue];
        double cv = [ws[1][i] doubleValue];
        double frac;

        if (cv <= 0.0) cv = 0.001;
        if (accV + cv >= target) {
            frac = (target - accV) / cv;
            if (frac < 0.0) frac = 0.0;
            if (frac > 1.0) frac = 1.0;
            out = (CGFloat)((accW + frac * cw) * (double)totalW / sumW);
            break;
        }
        accW += cw;
        accV += cv;
    }

    if (out < 0.0) out = 0.0;
    if (out > totalW) out = totalW;
    return out;
}

static double ACLyricProg(NSArray *lines, NSInteger i, double cur)
{
    double t0, t1, r;
    NSInteger n = (NSInteger)lines.count;

    if (i < 0 || i >= n) return 0.0;

    t0 = [lines[(NSUInteger)i][@"t"] doubleValue];
    t1 = (i + 1 < n) ? [lines[(NSUInteger)(i + 1)][@"t"] doubleValue] : (t0 + 4.0);
    if (t1 <= t0) t1 = t0 + 0.001;

    /* 人声一般比时间戳稍晚起口：留 0.08 秒起填，再把剩余时间均分，收尾仍准点 */
    t0 += 0.08;
    if (t1 <= t0) t0 = t1 - 0.001;

    r = (cur - t0) / (t1 - t0);

    if (r < 0.0) r = 0.0;
    if (r > 1.0) r = 1.0;
    return r;
}

static CGFloat ACLyricTextW(NSAttributedString *a, CGFloat maxW)
{
    CGRect r;
    CGFloat w;

    if (!a || maxW < 1.0) return 0.0;
    r = [a boundingRectWithSize:CGSizeMake(maxW, 20.0)
                        options:NSStringDrawingUsesLineFragmentOrigin
                        context:nil];
    w = r.size.width;
    if (w > maxW) w = maxW;
    if (w < 1.0) w = 0.0;
    return w;
}

- (void)lyricsShowWithLines:(NSArray *)lines
{
    UIView *root = self.window.rootViewController.view;
    UIView *box;
    UILabel *la, *lb, *fa2, *fb2;
    CALayer *mkA, *mkB;
    CGFloat cw, y;

    if (!root || !lines.count) return;

    [gLyricBar removeFromSuperview];

    cw = root.bounds.size.width - 32.0;
    y = root.bounds.size.height * 0.9 - 11.0;

    gLyricLines = lines;
    gLyricHi = -2;
    gLyricPair = -99;
    gLyricFading = NO;
    gLyricOn = YES;
    gLyricListing = YES;
    gLyricVisible = gLyricWant;
    gLyricAw = 0.0;
    gLyricBw = 0.0;
    gLyricLW = 0.0;
    [self glowBtn:gLyricBtn on:YES];
    [self glowBtn:gLyricShowBtn on:gLyricVisible];
    [self syncLyricColorBtn];

    [self lyricListMode:YES];

    box = [[UIView alloc] initWithFrame:CGRectMake(16.0, y, cw, 22.0)];
    box.backgroundColor = [UIColor clearColor];
    box.userInteractionEnabled = NO;
    box.tag = 9910;
    box.hidden = !gLyricVisible;
    [root addSubview:box];
    [root bringSubviewToFront:box];
    gLyricBar = box;

    la = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, cw / 2.0 - 3.0, 22.0)];
    la.textColor = [UIColor colorWithWhite:1.0 alpha:0.95];
    la.font = [UIFont boldSystemFontOfSize:13.0];
    la.textAlignment = NSTextAlignmentLeft;
    la.lineBreakMode = NSLineBreakByTruncatingTail;
    la.numberOfLines = 1;
    la.backgroundColor = [UIColor clearColor];
    la.userInteractionEnabled = NO;
    la.layer.shadowColor = ACLyricTint().CGColor;
    la.layer.shadowRadius = 6.0;
    la.layer.shadowOpacity = 0.9;
    la.layer.shadowOffset = CGSizeZero;
    la.layer.masksToBounds = NO;
    [box addSubview:la];
    gLyricA = la;

    fa2 = [[UILabel alloc] initWithFrame:la.frame];
    fa2.backgroundColor = [UIColor clearColor];
    fa2.numberOfLines = 1;
    fa2.userInteractionEnabled = NO;
    [box addSubview:fa2];
    gLyricA2 = fa2;

    mkA = [CALayer layer];
    mkA.backgroundColor = [UIColor blackColor].CGColor;
    mkA.frame = CGRectZero;
    fa2.layer.mask = mkA;
    gLyricMaskA = mkA;

    lb = [[UILabel alloc] initWithFrame:CGRectMake(cw / 2.0 + 3.0, 0, cw / 2.0 - 3.0, 22.0)];
    lb.textColor = [UIColor colorWithWhite:1.0 alpha:0.95];
    lb.font = [UIFont boldSystemFontOfSize:13.0];
    lb.textAlignment = NSTextAlignmentLeft;
    lb.lineBreakMode = NSLineBreakByTruncatingTail;
    lb.numberOfLines = 1;
    lb.backgroundColor = [UIColor clearColor];
    lb.userInteractionEnabled = NO;
    lb.layer.shadowColor = ACLyricTint().CGColor;
    lb.layer.shadowRadius = 6.0;
    lb.layer.shadowOpacity = 0.9;
    lb.layer.shadowOffset = CGSizeZero;
    lb.layer.masksToBounds = NO;
    [box addSubview:lb];
    gLyricB = lb;

    fb2 = [[UILabel alloc] initWithFrame:lb.frame];
    fb2.backgroundColor = [UIColor clearColor];
    fb2.numberOfLines = 1;
    fb2.userInteractionEnabled = NO;
    [box addSubview:fb2];
    gLyricB2 = fb2;

    mkB = [CALayer layer];
    mkB.backgroundColor = [UIColor blackColor].CGColor;
    mkB.frame = CGRectZero;
    fb2.layer.mask = mkB;
    gLyricMaskB = mkB;

    [gLyricTimer invalidate];
    gLyricTimer = [NSTimer scheduledTimerWithTimeInterval:0.033
                                                   target:self
                                                 selector:@selector(lyricTick)
                                                 userInfo:nil
                                                  repeats:YES];
    [self lyricTick];
}

- (void)lyricTick
{
    id<ACMusicPlayable> p = (id<ACMusicPlayable>)gMusicPlayer;
    double cur = 0.0, pa = 0.0, pb = 0.0;
    NSInteger i, n, idx = -1, pair;
    UIView *box = gLyricBar;
    UILabel *la = gLyricA, *lb = gLyricB, *fa2 = gLyricA2, *fb2 = gLyricB2;
    CALayer *mkA = gLyricMaskA, *mkB = gLyricMaskB;
    CGFloat cw, h, y, gap, maxSide, wa, wb, x;
    BOOL needText = NO;
    NSAttributedString *ta, *ta2, *tb, *tb2;
    NSString *sa, *sb;
    UIFont *ft;
    UIColor *tint;

    if (!gLyricOn) {
        [gLyricTimer invalidate];
        gLyricTimer = nil;
        return;
    }
    n = (NSInteger)gLyricLines.count;
    if (!n) return;

    if (p) {
        cur = ACPlayerNum(p, @"currentTime");
        cur += ACLyricOffsetVal();
    }

    for (i = 0; i < n; i++) {
        if ([gLyricLines[i][@"t"] doubleValue] <= cur + 0.02) idx = i;
        else break;
    }
    if (box && gLyricVisible) {
        UIView *sup = box.superview;
        if (sup && [sup.subviews lastObject] != box) [sup bringSubviewToFront:box];
    }

    [self lyricListMark:idx];

    if (!box || !gLyricVisible) return;
    if (!la || !lb || !fa2 || !fb2 || !mkA || !mkB) return;

    {
        UIView *rt = box.superview;

        if (rt && rt.bounds.size.width > 1.0 && rt.bounds.size.height > 1.0) {
            CGFloat rw = rt.bounds.size.width;
            CGFloat rh = rt.bounds.size.height;
            CGFloat ny = (rh >= rw) ? (rh * 0.9 - 11.0) : (rh - 34.0);
            CGFloat nw = rw - 32.0;

            if (fabs(box.frame.origin.y - ny) > 0.5 ||
                fabs(box.frame.size.width - nw) > 0.5 ||
                fabs(box.frame.origin.x - 16.0) > 0.5) {
                box.frame = CGRectMake(16.0, ny, nw, 22.0);
            }
        }
    }

    pair = (idx < 0) ? 0 : ((idx / 2) * 2);

    h = box.bounds.size.height;
    y = (h - 20.0) / 2.0;
    cw = box.bounds.size.width;
    gap = 32.0;
    maxSide = (cw - gap) / 2.0;
    if (maxSide < 24.0) maxSide = 24.0;
    ft = [UIFont boldSystemFontOfSize:13.0];
    tint = ACLyricTint();

    la.layer.shadowColor = tint.CGColor;
    lb.layer.shadowColor = tint.CGColor;

    ta = nil;
    ta2 = nil;
    tb = nil;
    tb2 = nil;

    if (pair != gLyricPair || fabs(cw - gLyricLW) > 0.5) {
        sa = ((pair < n) ? gLyricLines[pair][@"s"] : @"");
        sb = ((pair + 1 < n) ? gLyricLines[pair + 1][@"s"] : @"");

        ta = ACKaraokeText(sa, ft, [UIColor whiteColor], [UIColor whiteColor],
                           NSTextAlignmentLeft, NSLineBreakByTruncatingTail, -1.4, tint, 1.0);
        tb = ACKaraokeText(sb, ft, [UIColor whiteColor], [UIColor whiteColor],
                           NSTextAlignmentLeft, NSLineBreakByTruncatingTail, -1.4, tint, 1.0);
        ta2 = ACKaraokeText(sa, ft, tint, tint,
                            NSTextAlignmentLeft, NSLineBreakByTruncatingTail, -1.4, tint, 1.0);
        tb2 = ACKaraokeText(sb, ft, tint, tint,
                            NSTextAlignmentLeft, NSLineBreakByTruncatingTail, -1.4, tint, 1.0);

        gLyricSa = sa;
        gLyricSb = sb;
        la.attributedText = ta;
        lb.attributedText = tb;
        fa2.attributedText = ta2;
        fb2.attributedText = tb2;

        needText = YES;
    }

    if (needText) {
        gLyricLW = cw;
        gLyricAw = ACLyricTextW(ta, maxSide);
        gLyricBw = ACLyricTextW(tb, maxSide);
    }

    wa = gLyricAw;
    wb = gLyricBw;

    x = (cw - (wa + wb + gap)) / 2.0;
    if (x < 0.0) x = 0.0;

    la.frame = CGRectMake(x, y, wa + 1.5, 20.0);
    fa2.frame = la.frame;
    lb.frame = CGRectMake(x + wa + 1.5 + gap, y, wb + 1.5, 20.0);
    fb2.frame = lb.frame;

    pa = ACLyricProg(gLyricLines, pair, cur);
    pb = ACLyricProg(gLyricLines, pair + 1, cur);

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    mkA.frame = CGRectMake(0.0, 0.0, ACLyricFillWidth(gLyricSa, ft, pa, wa), 20.0);
    mkB.frame = CGRectMake(0.0, 0.0, ACLyricFillWidth(gLyricSb, ft, pb, wb), 20.0);
    [CATransaction commit];

    if (pair != gLyricPair) {
        if (gLyricPair == -99) {
            la.alpha = 1.0;
            fa2.alpha = 1.0;
            lb.alpha = 1.0;
            fb2.alpha = 1.0;
        } else {
            la.alpha = 0.0;
            fa2.alpha = 0.0;
            lb.alpha = 0.0;
            fb2.alpha = 0.0;
            [UIView animateWithDuration:0.20 delay:0.0
                                options:UIViewAnimationOptionCurveEaseOut
                             animations:^{
                la.alpha = 1.0;
                fa2.alpha = 1.0;
                lb.alpha = 1.0;
                fb2.alpha = 1.0;
            } completion:nil];
        }
        gLyricPair = pair;
    }
}

- (void)onMusicClose
{
    UIView *card = gMusicCard;

    [gMusicProgTimer invalidate];
    gMusicProgTimer = nil;

    [self closeTopSheet];

    if (card && card.superview) {
        UIView *root = self.window.rootViewController.view;
        UIView *dim = nil;

        for (UIView *v in [root.subviews copy]) {
            if ((v.tag == 9901 || v.tag == 9903) && v.frame.size.height >= root.bounds.size.height - 1) {
                dim = v;
            }
        }
        [card removeFromSuperview];
        if (dim) [dim removeFromSuperview];

        while (_sheetStack.count) {
            NSArray *pair = _sheetStack.lastObject;

            if (pair.count == 2 && (pair[1] == card || pair[0] == dim)) {
                [_sheetStack removeLastObject];
                continue;
            }
            break;
        }
    }

    [self setHUD:@"窗口已收起 · 音乐继续播放"];
}

- (void)onHelpUpdates
{
    UIView *card;
    CGFloat w, y;

    card = [self acOldSheet:@"帮助与更新" height:232 stacked:YES];
    w = card.frame.size.width;

    y = 58;

    y = [self compactSubRow:card y:y width:w
                      title:@"使用说明"
                        sub:@"识图 / 分支 / 运行 怎么用"
                      color:[ACPurple() colorWithAlphaComponent:0.30]
                      block:^{ [self showHelp]; }];

    y = [self compactSubRow:card y:y width:w
                      title:@"更新内容"
                        sub:@"每个版本改了什么，按版本记录"
                      color:[ACGreen() colorWithAlphaComponent:0.24]
                      block:^{ [self onChangelog]; }];

    y = [self updateRowFor:card y:y width:w];

    y = [self compactSubRow:card y:y - 2 width:w
                       title:@"关闭" sub:nil
                       color:[UIColor colorWithWhite:1.0 alpha:0.10] block:nil];
    [self fitSheetCard:card bottom:y];
}

static NSArray *ACChangelog(void)
{
    return @[
        @{@"v": @"2.0.1", @"d": @"2026-12-15",
          @"log": @"增加加速激励视频广告开关：AVPlayer 播放速率顶到 8 倍速，广告视频秒播完（设置 → 插件功能）\n"
                  @"修复 iPad 上人点 App 没反应、只有浮层能点的问题（触摸判定提前到窗口入口）\n"
                  @"修复框选界面 2 秒后自动消失、识字卡所有按钮点不动\n"
                  @"弹窗层级修正：弹窗压在面板之上、悬浮球永远最前、网页版登录页模态置顶\n"
                  @"界面：标题改为 Susan's lighter 并收紧间距、去掉标题铅笔；悬浮球快捷键改 80% 白玻璃；等待动作提示文案加强\n"
                  @"性能：清掉排障用的触摸统计代码，减少每秒重绘，退出框选立即释放整屏截图"},
        @{@"v": @"2.0.0", @"d": @"2026-12-14",
          @"log": @"增加识字功能\n"
                  @"优化面板UI、识图功能：全局 / 区域 / 取点窗口 / 悬浮球展开功能等优化…"},
        @{@"v": @"1.2.0", @"d": @"2026-12-12",
          @"log": @"添加音乐模块功能"},
        @{@"v": @"1.1.1", @"d": @"2026-12-11",
          @"log": @"修复编译报错：UIControl 方法误用在 UIView 上\n"
                  @"清掉已删除方法的残留声明"},
        @{@"v": @"1.0.0", @"d": @"2026-12-11",
          @"log": @"首版：识图 / 点击 / 提示 / 等待 / 滑动五种动作\n"
                  @"滑动拖动设置路径，起点终点带标签与预览微调\n"
                  @"卡密网络验证、脚本导入导出、区域识图"}
    ];
}

- (void)onChangelog
{
    UIView *card;
    UIScrollView *sv;
    UILabel *t, *body, *lv;
    CGFloat w, y, iw;
    NSArray *list = ACChangelog();
    NSDictionary *e;

    card = [self acOldSheet:@"更新内容" height:408 stacked:YES];
    w = card.frame.size.width;
    iw = w - 36;

    sv = [[UIScrollView alloc] initWithFrame:CGRectMake(0, 50, w, 296)];
    sv.backgroundColor = [UIColor clearColor];
    sv.showsVerticalScrollIndicator = YES;
    sv.alwaysBounceVertical = YES;
    [card addSubview:sv];

    y = 8;

    for (e in list) {
        t = [self label:[NSString stringWithFormat:@"v%@", e[@"v"]]
                   size:13 color:ACCyan() bold:YES];
        t.frame = CGRectMake(18, y, iw - 76, 17);
        [sv addSubview:t];

        lv = [self label:e[@"d"] size:9.5
                  color:[UIColor colorWithWhite:1.0 alpha:0.35] bold:NO];
        lv.textAlignment = NSTextAlignmentRight;
        lv.frame = CGRectMake(w - 18 - 76, y + 2, 76, 14);
        [sv addSubview:lv];

        body = [self label:e[@"log"] size:11.5
                    color:[UIColor colorWithWhite:1.0 alpha:0.66] bold:NO];
        body.numberOfLines = 0;
        body.frame = CGRectMake(18, y + 21, iw, 200);
        [body sizeToFit];
        body.frame = CGRectMake(18, y + 21, iw, body.frame.size.height);
        [sv addSubview:body];

        y += 21 + body.frame.size.height + 14;
    }

    sv.contentSize = CGSizeMake(w, MAX(y, 296.0));

    [self subSheetRow:card y:350 width:w
                title:@"关闭" sub:nil
                color:[UIColor colorWithWhite:1.0 alpha:0.10] block:nil];
}

- (CGFloat)updateRowFor:(UIView *)host y:(CGFloat)y width:(CGFloat)w
{
    return [self compactSubRow:host y:y width:w
                         title:@"更新最新版本"
                           sub:@"跳转 QQ 群，拿新版 / 反馈问题"
                         color:[ACBlue() colorWithAlphaComponent:0.85]
                         block:^{ [self onCheckUpdate]; }];
}

- (void)showReward
{
    UIView *card;
    UILabel *t;
    UIImageView *qr;
    UIButton *b;
    CGFloat w, qw;

    card = [self acOldSheet:@"打赏作者" height:436];
    w = card.frame.size.width;

    t = [self label:@"感谢支持-扫码随意打赏"
               size:11.5 color:[UIColor colorWithWhite:1.0 alpha:0.58] bold:NO];
    t.textAlignment = NSTextAlignmentCenter;
    t.frame = CGRectMake(18, 54, w - 36, 22);
    [card addSubview:t];

    qw = 186.0;
    qr = [[UIImageView alloc] initWithFrame:CGRectMake((w - qw) / 2.0, 88, qw, qw)];
    qr.contentMode = UIViewContentModeScaleAspectFit;
    qr.backgroundColor = [UIColor whiteColor];
    qr.layer.cornerRadius = 12;
    qr.layer.masksToBounds = YES;
    qr.image = ACRewardQRImage();
    [card addSubview:qr];

    b = [self mini:@"保存图片到相册" action:@selector(onSaveRewardQR)];
    b.frame = CGRectMake(18, 286, w - 36, 40);
    b.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightSemibold];
    b.backgroundColor = [ACGreen() colorWithAlphaComponent:0.85];
    [card addSubview:b];

    b = [self mini:@"打开微信" action:@selector(onOpenWeChat)];
    b.frame = CGRectMake(18, 332, w - 36, 40);
    b.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightSemibold];
    b.backgroundColor = [ACBlue() colorWithAlphaComponent:0.9];
    [card addSubview:b];

    [self subSheetRow:card y:380 width:w
                 title:@"关闭" sub:nil
                 color:[UIColor colorWithWhite:1.0 alpha:0.13] block:nil];
}

static NSInteger ACPhotoStatus(NSInteger level)
{
    Class ph;
    SEL sel;
    NSInteger (*fn)(id, SEL, NSInteger);

    if (!NSClassFromString(@"PHPhotoLibrary")) {
        dlopen("/System/Library/Frameworks/Photos.framework/Photos", RTLD_LAZY);
    }
    ph = NSClassFromString(@"PHPhotoLibrary");
    if (!ph) return 3;

    sel = NSSelectorFromString(@"authorizationStatusForAccessLevel:");
    if (![ph respondsToSelector:sel]) return 3;
    fn = (NSInteger (*)(id, SEL, NSInteger))[ph methodForSelector:sel];
    if (!fn) return 3;
    return fn(ph, sel, level);
}

static void ACPhotoRequest(NSInteger level, void (^done)(BOOL ok))
{
    Class ph = NSClassFromString(@"PHPhotoLibrary");
    SEL sel = NSSelectorFromString(@"requestAuthorizationForAccessLevel:handler:");
    void (*fn)(id, SEL, NSInteger, void (^)(NSInteger));

    if (!ph || ![ph respondsToSelector:sel]) {
        if (done) done(NO);
        return;
    }

    fn = (void (*)(id, SEL, NSInteger, void (^)(NSInteger)))[ph methodForSelector:sel];
    if (!fn) {
        if (done) done(NO);
        return;
    }

    fn(ph, sel, level, ^(NSInteger st) {
        BOOL ok = (st == 3 || st == 4);

        dispatch_async(dispatch_get_main_queue(), ^{ if (done) done(ok); });
    });
}

static NSInteger ACRewardPhotoKeyLevel(void)
{
    if ([[[NSBundle mainBundle] objectForInfoDictionaryKey:@"NSPhotoLibraryAddUsageDescription"]
         isKindOfClass:[NSString class]]) return 1;
    if ([[[NSBundle mainBundle] objectForInfoDictionaryKey:@"NSPhotoLibraryUsageDescription"]
         isKindOfClass:[NSString class]]) return 2;
    return 0;
}

static void ACSaveToAlbumReport(UIImage *img, void (^done)(BOOL ok, NSString *msg))
{
    Class libCls, reqCls;
    id pl, creation;
    NSData *data;
    SEL addSel, selChanges;
    void (*addFn)(id, SEL, NSInteger, NSData *, id);
    void (^change)(void);
    void (^finish)(BOOL, NSError *);

    if (!img) { if (done) done(NO, @"图还没好"); return; }

    data = UIImageJPEGRepresentation(img, 0.95);
    if (data.length == 0) { if (done) done(NO, @"图片编码失败"); return; }

    if (!NSClassFromString(@"PHPhotoLibrary")) {
        dlopen("/System/Library/Frameworks/Photos.framework/Photos", RTLD_LAZY);
    }
    libCls = NSClassFromString(@"PHPhotoLibrary");
    reqCls = NSClassFromString(@"PHAssetCreationRequest");

    if (!libCls || !reqCls) {
        UIImageWriteToSavedPhotosAlbum(img, nil, nil, NULL);
        if (done) done(YES, nil);
        return;
    }

    pl = [libCls performSelector:NSSelectorFromString(@"sharedPhotoLibrary")];
    creation = [reqCls performSelector:NSSelectorFromString(@"creationRequestForAsset")];
    addSel = NSSelectorFromString(@"addResourceWithType:data:options:");

    if (!pl || !creation || ![creation respondsToSelector:addSel]) {
        UIImageWriteToSavedPhotosAlbum(img, nil, nil, NULL);
        if (done) done(YES, nil);
        return;
    }

    addFn = (void (*)(id, SEL, NSInteger, NSData *, id))[creation methodForSelector:addSel];
    if (!addFn) {
        UIImageWriteToSavedPhotosAlbum(img, nil, nil, NULL);
        if (done) done(YES, nil);
        return;
    }

    change = ^{ addFn(creation, addSel, 1, data, nil); };
    finish = ^(BOOL ok, NSError *err) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!done) return;
            done(ok, ok ? nil : (err.localizedDescription.length ? err.localizedDescription : @"系统拒绝写入"));
        });
    };

    selChanges = NSSelectorFromString(@"performChanges:completionHandler:");
    if ([pl respondsToSelector:selChanges]) {
        void (*run)(id, SEL, void (^)(void), void (^)(BOOL, NSError *));

        run = (void (*)(id, SEL, void (^)(void), void (^)(BOOL, NSError *)))[pl methodForSelector:selChanges];
        if (run) {
            run(pl, selChanges, change, finish);
            return;
        }
    }

    UIImageWriteToSavedPhotosAlbum(img, nil, nil, NULL);
    if (done) done(YES, nil);
}

- (void)shareRewardQR:(UIImage *)img
{
    UIActivityViewController *av;
    UIViewController *host;

    if (!img) return;

    av = [[UIActivityViewController alloc] initWithActivityItems:@[img] applicationActivities:nil];

    av.excludedActivityTypes = @[@"com.apple.UIKit.activity.SaveToCameraRoll"];

    host = self.window.rootViewController;
    if (host) host = [self topVC:host];
    if (!host) {
        [self setHUD:@"拿不到窗口，图已复制到剪贴板"];
        return;
    }

    @try {
        [host presentViewController:av animated:YES completion:nil];
    } @catch (NSException *e) {
        [self setHUD:@"分享面板打不开，图已复制到剪贴板"];
    }
}

- (void)onSaveRewardQR
{
    UIImage *img = ACRewardQRImage();
    NSInteger level, st;
    __weak typeof(self) weakSelf = self;

    if (!img) {
        [self setHUD:@"收款码还没准备好"];
        return;
    }

    level = ACRewardPhotoKeyLevel();

    if (level == 0) {

        [UIPasteboard generalPasteboard].image = img;
        [self setHUD:@"这个 App 没声明相册权限，已改为分享"];
        [self shareRewardQR:img];
        return;
    }

    st = ACPhotoStatus(level);

    if (st == 3 || st == 4) {
        [self setHUD:@"正在写入相册…"];
        ACSaveToAlbumReport(img, ^(BOOL ok, NSString *msg) {
            if (ok) {
                [weakSelf setHUD:@"已保存到相册"];
            } else {
                [UIPasteboard generalPasteboard].image = img;
                [weakSelf setHUD:[NSString stringWithFormat:@"存相册失败：%@（已复制）", msg ?: @"未知原因"]];
            }
        });
        return;
    }

    if (st == 0) {
        [self setHUD:@"申请相册权限…"];
        ACPhotoRequest(level, ^(BOOL granted) {
            if (!granted) {
                [UIPasteboard generalPasteboard].image = img;
                [weakSelf setHUD:@"没给相册权限，已复制图片"];
                [weakSelf shareRewardQR:img];
                return;
            }

            ACSaveToAlbumReport(img, ^(BOOL ok, NSString *msg) {
                if (ok) {
                    [weakSelf setHUD:@"已保存到相册"];
                } else {
                    [UIPasteboard generalPasteboard].image = img;
                    [weakSelf setHUD:[NSString stringWithFormat:@"存相册失败：%@（已复制）", msg ?: @"未知原因"]];
                }
            });
        });
        return;
    }

    [UIPasteboard generalPasteboard].image = img;
    [self setHUD:@"相册权限被关了：设置→隐私→照片（图已复制）"];
    [self shareRewardQR:img];
}

- (void)onOpenWeChat
{
    [self prepareForLeave];

    if (ACOpenAppByBundleID(@"com.tencent.xin")) return;

    [self openFirstURL:@[@"weixin://"] index:0];
}

- (void)openFirstURL:(NSArray *)urls index:(NSUInteger)i
{
    if (i >= urls.count) {
        [self resumeAfterLeave];
        return;
    }

    [self prepareForLeave];

    UIApplication *app = [UIApplication sharedApplication];
    NSURL *u = [NSURL URLWithString:urls[i]];

    [app openURL:u
        options:@{}
completionHandler:^(BOOL ok) {
        if (ok) return;
        [self openFirstURL:urls index:i + 1];
    }];
}

- (void)showHelp
{
    UIView *card;
    UILabel *t;
    CGFloat w;
    NSString *txt =
    @"1  「+」加动作：识图 / 点击 / 提示 / 等待 / 滑动\n"
    @"2  识图＝截屏框住目标，匹配就点它\n"
    @"3  「如果 / 否则」＝匹配、未匹配各走一条\n"
    @"4  「▶」循环跑，「−」进删除模式\n"
    @"5  音量+ 开始、音量− 停止\n"
    @"6  「•••」导出 / 导入加密配置\n"
    @"7  面板可拖动、双指缩放，长按卡片排序\n"
    @"8  识图卡「失败 开/关」＝关掉就不走失败分支";

    card = [self acOldSheet:@"使用说明" height:252 stacked:YES];
    w = card.frame.size.width;

    t = [self label:txt size:12 color:[UIColor colorWithWhite:1.0 alpha:0.85] bold:NO];
    t.numberOfLines = 0;
    t.frame = CGRectMake(18, 54, w - 36, 146);
    [card addSubview:t];

    [self subSheetRow:card y:198 width:w
                title:@"知道了" sub:nil
                color:[UIColor colorWithWhite:1.0 alpha:0.13] block:nil];
}

- (void)onCheckUpdate
{

    NSURL *u = [NSURL URLWithString:@"https://qm.qq.com/q/NErA3OTn2w"];
    UIApplication *app = [UIApplication sharedApplication];

    [self closeSheets];
    ACAllowOpenURLFor(3.0);
    [self prepareForLeave];
    [app openURL:u options:@{} completionHandler:^(BOOL ok) {
        if (!ok) [self resumeAfterLeave];
    }];
}

- (void)actionRow:(UIView *)card rect:(CGRect)f
            title:(NSString *)t sub:(NSString *)sub
            color:(UIColor *)c block:(void (^)(void))b
{
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
    UILabel *l1, *l2;

    btn.frame = f;
    btn.backgroundColor = c;
    btn.layer.cornerRadius = 13;
    btn.layer.borderWidth = 1.0;
    btn.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.10].CGColor;
    [btn addTarget:self action:@selector(onSheetRow:) forControlEvents:UIControlEventTouchUpInside];
    if (b) objc_setAssociatedObject(btn, "blk", b, OBJC_ASSOCIATION_COPY_NONATOMIC);

    l1 = [self label:t size:14 color:[UIColor whiteColor] bold:YES];
    l1.textAlignment = NSTextAlignmentCenter;
    l1.frame = CGRectMake(8, (f.size.height - 34) / 2.0, f.size.width - 16, 20);
    l1.userInteractionEnabled = NO;
    [btn addSubview:l1];

    l2 = [self label:sub size:9.5 color:[UIColor colorWithWhite:1.0 alpha:0.76] bold:NO];
    l2.textAlignment = NSTextAlignmentCenter;
    l2.frame = CGRectMake(8, (f.size.height - 34) / 2.0 + 19, f.size.width - 16, 14);
    l2.userInteractionEnabled = NO;
    [btn addSubview:l2];

    [card addSubview:btn];
}

- (void)onAddAction
{
    UIView *card;
    CGFloat w, iw;

    /* 行宽跟着卡宽走，六行左右对齐不偏 */
    w = MIN(ACScreenBounds().size.width - 24.0, 320.0);
    iw = w - 24.0;

    card = [self acOldSheet:(gEditTargetName.length > 0
                              ? [NSString stringWithFormat:@"添加到 %@", gEditTargetName]
                              : @"添加动作")
                    height:370];
    /* 老窗口：居中标题，没有铅笔 / 调整键 / 关闭键，点空白处关掉 */

    [self actionRow:card rect:CGRectMake(12, 50, iw, 46)
              title:@"识图" sub:@"框选图案识别"
              color:[ACPurple() colorWithAlphaComponent:0.85] block:^{ [self addFind]; }];

    [self actionRow:card rect:CGRectMake(12, 102, iw, 46)
              title:@"识字" sub:@"认屏幕上的文字，认到就点"
              color:[UIColor colorWithRed:0.16 green:0.78 blue:0.66 alpha:0.85]
              block:^{ [self addRead]; }];

    [self actionRow:card rect:CGRectMake(12, 154, iw, 46)
              title:@"点击" sub:@"点一下记坐标"
              color:[ACBlue() colorWithAlphaComponent:0.85] block:^{ [self addTap]; }];

    [self actionRow:card rect:CGRectMake(12, 206, iw, 46)
              title:@"提示" sub:@"顶部显示文字"
              color:[UIColor colorWithRed:0.42 green:0.74 blue:1.00 alpha:0.85]
              block:^{ [self addText]; }];

    [self actionRow:card rect:CGRectMake(12, 258, iw, 46)
              title:@"等待" sub:@"极为重要，没有等待点击太快会失效"
              color:[UIColor colorWithRed:0.96 green:0.64 blue:0.26 alpha:0.85]
              block:^{ [self addWait]; }];

    [self actionRow:card rect:CGRectMake(12, 310, iw, 46)
              title:@"滑动" sub:@"从起点拖到终点"
              color:[UIColor colorWithRed:0.91 green:0.35 blue:0.58 alpha:0.85]
              block:^{ [self addSwipe]; }];
}

- (void)refreshDeleteButton
{
    if (!_delBtn) return;

    _delBtn.backgroundColor = _deleteMode ? ACRedC() : [UIColor colorWithWhite:1.0 alpha:0.07];
    _delBtn.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.09].CGColor;
    ACInnerGlow(_delBtn, _deleteMode ? ACRedC() : [UIColor colorWithWhite:0.55 alpha:1.0], 23.0);
    [_delBtn setTitle:@"−" forState:UIControlStateNormal];
    [_delBtn setTitleColor:(_deleteMode ? [UIColor whiteColor] : ACOrange())
                  forState:UIControlStateNormal];
}

- (void)onDeleteMode
{
    _deleteMode = !_deleteMode;
    [self refreshDeleteButton];
    [self refreshList];
}

- (CGFloat)funcRowS:(UIView *)card y:(CGFloat)y width:(CGFloat)w
              title:(NSString *)title sub:(NSString *)sub
             symbol:(NSString *)sym color:(UIColor *)color block:(void (^)(void))block
{
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    CAGradientLayer *g = [CAGradientLayer layer];
    UILabel *l1, *l2, *arrow;
    CGFloat rowH = 62.0;
    CGFloat iw = w - 22;

    b.frame = CGRectMake(11, y, iw, rowH);
    b.backgroundColor = [color colorWithAlphaComponent:0.16];
    b.layer.cornerRadius = 13;
    b.layer.borderWidth = 1.0;
    b.layer.borderColor = [color colorWithAlphaComponent:0.42].CGColor;
    b.layer.masksToBounds = YES;
    [b addTarget:self action:@selector(onSheetRow:) forControlEvents:UIControlEventTouchUpInside];
    if (block) objc_setAssociatedObject(b, "blk", block, OBJC_ASSOCIATION_COPY_NONATOMIC);

    g.frame = CGRectMake(0, 0, iw, rowH);
    g.colors = @[(id)[color colorWithAlphaComponent:0.30].CGColor,
                 (id)[color colorWithAlphaComponent:0.08].CGColor];
    g.startPoint = CGPointMake(0.5, 0.0);
    g.endPoint = CGPointMake(0.5, 1.0);
    [b.layer insertSublayer:g atIndex:0];

    l1 = [self label:title size:13.5 color:[UIColor whiteColor] bold:YES];
    l1.textAlignment = NSTextAlignmentCenter;
    l1.userInteractionEnabled = NO;
    [b addSubview:l1];

    l2 = [self label:sub size:10 color:[UIColor colorWithWhite:1.0 alpha:0.55] bold:NO];
    l2.textAlignment = NSTextAlignmentCenter;
    l2.userInteractionEnabled = NO;
    [b addSubview:l2];

    {
        CGFloat maxTextW = iw - 76.0;
        CGSize s1 = [l1 sizeThatFits:CGSizeMake(maxTextW, 17)];
        CGSize s2 = [l2 sizeThatFits:CGSizeMake(maxTextW, 14)];
        CGFloat textW = MIN(maxTextW, MAX(s1.width, s2.width) + 4.0);
        CGFloat groupW = 20.0 + 9.0 + textW;
        CGFloat x0 = floorf((iw - groupW) / 2.0);
        CGFloat ty = floorf((rowH - 33.0) / 2.0);

        l1.frame = CGRectMake(x0 + 29.0, ty, textW, 17);
        l2.frame = CGRectMake(x0 + 29.0, ty + 19.0, textW, 14);

        if (@available(iOS 13.0, *)) {
            UIImage *img = ACSym(sym);

            if (img) {
                UIImageView *icon = [[UIImageView alloc] initWithImage:img];

                icon.tintColor = color;
                icon.contentMode = UIViewContentModeScaleAspectFit;
                icon.frame = CGRectMake(x0, floorf((rowH - 20) / 2.0), 20, 20);
                icon.userInteractionEnabled = NO;
                [b addSubview:icon];
            }
        }
    }

    (void)arrow;

    [card addSubview:b];

    return y + rowH + 8;
}

- (void)onFunctions
{
    UIView *card;
    UILabel *sec;
    CGFloat w, y;

    card = [self acOldSheet:@"配置管理" height:278];
    w = card.frame.size.width;

    /* 关闭键已由统一头提供，这里不再重复加 */

    (void)sec;

    y = 56;
    y = [self funcRowS:card y:y width:w
                title:@"配置管理"
                  sub:@"查看、加载或删除配置"
               symbol:@"folder.fill"
                color:[UIColor colorWithRed:0.32 green:0.72 blue:1.00 alpha:1.0]
                block:^{ [self showConfigs:YES]; }];

    y = [self funcRowS:card y:y width:w
                title:@"保存当前配置"
                  sub:@"存成加密配置，可分享"
               symbol:@"square.and.arrow.down.fill"
                color:ACBlue()
                block:^{ [self doExport]; }];

    [self funcRowS:card y:y width:w
            title:@"导入配置"
              sub:@"选 .eyac 文件一键载入"
           symbol:@"square.and.arrow.up.fill"
            color:[UIColor colorWithRed:0.96 green:0.64 blue:0.26 alpha:1.0]
            block:^{ [self onImportFile]; }];
}

#pragma mark 导出 / 导入 / 配置管理

- (void)shareFile:(NSString *)path
{
    UIViewController *vc = self.window.rootViewController;
    UIActivityViewController *act;
    NSURL *u;

    if (!vc || !path) return;
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) return;

    u = [NSURL fileURLWithPath:path];
    act = [[UIActivityViewController alloc] initWithActivityItems:@[u] applicationActivities:nil];
    act.popoverPresentationController.sourceView = vc.view;
    act.popoverPresentationController.sourceRect = CGRectMake(vc.view.bounds.size.width / 2.0,
                                                              vc.view.bounds.size.height / 2.0, 1, 1);

    {
        UIWindow *appWin = [self appKeyWindow];

        act.completionWithItemsHandler = ^(UIActivityType t, BOOL done,
                                           NSArray *items, NSError *err) {
            gAllowWindowKey = NO;
            if (appWin) [appWin makeKeyWindow];
        };
        gAllowWindowKey = YES;
        [self.window makeKeyWindow];
    }

    @try {
        [vc presentViewController:act animated:YES completion:nil];
    } @catch (NSException *e) {
        gAllowWindowKey = NO;
        [self setHUD:[NSString stringWithFormat:@"分享失败：%@", [e reason]]];
    }
}

- (void)onImportFile
{
    UIDocumentPickerViewController *dp;
    ACPickDelegate *dg;
    UIViewController *host;
    UIWindow *appWin;

    [self closeSheets];
    [self stopIfRunning];

    appWin = [self appKeyWindow];

    dg = [[ACPickDelegate alloc] init];
    dg.handler = ^(NSURL *u) {
        NSData *raw = nil;
        NSString *why = nil;
        BOOL scoped = NO;
        BOOL ok = NO;

        gAllowWindowKey = NO;
        if (appWin) [appWin makeKeyWindow];

        if (!u) {
            _docPicker = nil;
            return;
        }

        @try { scoped = [u startAccessingSecurityScopedResource]; } @catch (NSException *e) {}

        @try {
            raw = [NSData dataWithContentsOfURL:u options:NSDataReadingMappedIfSafe error:NULL];
        } @catch (NSException *e) {
            raw = nil;
        }
        if ((!raw || raw.length == 0) && u.path.length) {
            raw = [NSData dataWithContentsOfFile:u.path];
        }
        if (scoped) @try { [u stopAccessingSecurityScopedResource]; } @catch (NSException *e) {}

        if (!raw || raw.length == 0) {
            why = @"读不到文件，云盘里的先下载到本机";
        } else {
            ok = ACInstallExportDataWhy(raw, &why);
        }

        if (ok) {
            [self refreshList];
            [self setHUD:@"已导入加密脚本"];
        } else {
            [self setHUD:[NSString stringWithFormat:@"导入失败：%@",
                          (why.length ? why : @"不是有效的加密脚本")]];
        }
        _docPicker = nil;
    };

    _docPicker = dg;

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    dp = [[UIDocumentPickerViewController alloc] initWithDocumentTypes:@[@"public.data"]
                                                                inMode:UIDocumentPickerModeImport];
#pragma clang diagnostic pop
    dp.delegate = dg;
    dp.allowsMultipleSelection = NO;

    gAllowWindowKey = YES;
    [self.window makeKeyWindow];

    host = [self topVC:self.window.rootViewController];
    if (!host) {
        gAllowWindowKey = NO;
        if (appWin) [appWin makeKeyWindow];
        [self setHUD:@"拿不到窗口，无法选文件"];
        return;
    }

    @try {
        [host presentViewController:dp animated:YES completion:nil];
    } @catch (NSException *e) {
        gAllowWindowKey = NO;
        if (appWin) [appWin makeKeyWindow];
        [self setHUD:@"打不开文件选择器"];
    }
}

- (void)doExport
{
    [self onExportNameCard];
}

/* 保存配置前先问名字：默认窗口 380x280，中间一个输入框，
   不填就直接用当前时间当文件名，点完成再弹系统的保存面板 */
- (void)onExportNameCard
{
    UIView *card;
    UITextField *tf;
    UILabel *cap;
    UIButton *b;
    CGFloat w, iw;

    [self stopIfRunning];

    /* 先收掉「配置管理」，这一层才能是默认窗口的玻璃底，而不是被压成深色 */
    [self closeSheets];

    card = [self acOldCard:@"保存配置" height:280.0 width:380.0];
    if (!card) return;

    w = card.frame.size.width;
    iw = w - 36.0;

    cap = [self label:@"给这份配置起个名字，存成 .eyac 文件"
                size:11 color:[UIColor colorWithWhite:1.0 alpha:0.50] bold:NO];
    cap.textAlignment = NSTextAlignmentCenter;
    cap.frame = CGRectMake(18, 50, iw, 15);
    [card addSubview:cap];

    tf = [[UITextField alloc] initWithFrame:CGRectMake(18, 96, iw, 54)];
    tf.backgroundColor = [ACCyan() colorWithAlphaComponent:0.18];
    tf.layer.cornerRadius = 12.0;
    tf.layer.borderWidth = 1.0;
    tf.layer.borderColor = [ACCyan() colorWithAlphaComponent:0.45].CGColor;
    tf.textColor = [UIColor whiteColor];
    tf.tintColor = ACCyan();
    tf.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    tf.attributedPlaceholder =
        [[NSAttributedString alloc] initWithString:@"脚本名称"
                                        attributes:@{
                                            NSForegroundColorAttributeName:
                                                [ACCyan() colorWithAlphaComponent:0.55]
                                        }];
    tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    tf.returnKeyType = UIReturnKeyDone;
    tf.autocorrectionType = UITextAutocorrectionTypeNo;
    tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
    tf.spellCheckingType = UITextSpellCheckingTypeNo;
    tf.textAlignment = NSTextAlignmentCenter;
    tf.tag = 9180;
    [tf addTarget:self action:@selector(onExportNameDone)
 forControlEvents:UIControlEventEditingDidEndOnExit];
    [card addSubview:tf];

    cap = [self label:@"不填就用当前时间，例如 13月32日25:61"
                size:9.5 color:[UIColor colorWithWhite:1.0 alpha:0.36] bold:NO];
    cap.textAlignment = NSTextAlignmentCenter;
    cap.frame = CGRectMake(18, 158, iw, 13);
    [card addSubview:cap];

    b = [self mini:@"完成" action:@selector(onExportNameDone)];
    b.frame = CGRectMake(18, 228, iw, 38);
    b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.20];
    [card addSubview:b];

    /* 键盘吃掉下半屏，整张卡往上挪，完成键别被盖住 */
    card.center = CGPointMake(card.center.x,
                              MAX(card.bounds.size.height / 2.0 + 26.0,
                                  card.center.y - 80.0));

    /* 浮层窗口默认不让成为 key window，不打开这个开关键盘弹不出来 */
    gAllowWindowKey = YES;
    if (self.window) [self.window makeKeyWindow];
}

- (void)onExportNameDone
{
    UIView *root = self.window.rootViewController.view;
    UITextField *tf = (UITextField *)[root viewWithTag:9180];
    NSString *name = nil;
    NSString *p;

    if ([tf isKindOfClass:[UITextField class]]) {
        name = [tf.text stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        [tf resignFirstResponder];
    }

    p = ACWriteExportFileNamed((name.length ? name : nil));

    if (!p) {
        [self setHUD:@"导出失败"];
        return;
    }

    /* 存完只留主面板：保存卡收掉，分享框关掉就回到面板 */
    [self closeSheets];
    [self shareFile:p];
}

- (void)showConfigs:(BOOL)manage
{
    NSArray *items = ACListConfigs();
    UIView *card;
    UILabel *e;
    CGFloat w, y, hh;

    if (items.count > 5) {
        items = [items subarrayWithRange:NSMakeRange(0, 5)];
    }

    /* 配置管理页不再放大按钮，直接从列表开始；导入页保留「从文件导入」 */
    hh = 52 + (manage ? 0 : 64) + items.count * 64 + 62;
    if (items.count == 0) hh += 44;
    if (hh > ACScreenBounds().size.height - 60) {
        hh = ACScreenBounds().size.height - 60;
    }

    card = [self acOldSheet:(manage ? @"配置管理" : @"导入配置") height:hh];
    w = card.frame.size.width;

    y = 52;
    if (!manage) {
        y = [self sheetRow:card y:y width:w
                     title:@"从文件导入"
                       sub:@"选一个 .eyac 加密脚本（QQ / 微信存到「文件」）"
                     color:[ACBlue() colorWithAlphaComponent:0.85]
                     block:^{ [self onImportFile]; }];
    }

    if (items.count == 0) {
        e = [self label:@"还没有配置，先点「导出」存一份"
                   size:12 color:[UIColor colorWithWhite:1.0 alpha:0.45] bold:NO];
        e.textAlignment = NSTextAlignmentCenter;
        e.frame = CGRectMake(0, y + 12, w, 20);
        [card addSubview:e];
        y += 44;
    }

    for (NSDictionary *it in items) {
        y = [self configRow:card y:y width:w item:it manage:manage];
    }

    [self sheetRow:card y:y + 4 width:w
             title:@"关闭" sub:nil
             color:[UIColor colorWithWhite:1.0 alpha:0.13] block:nil];
}

- (CGFloat)configRow:(UIView *)card y:(CGFloat)y width:(CGFloat)w
                item:(NSDictionary *)item manage:(BOOL)manage
{
    UIButton *row = [UIButton buttonWithType:UIButtonTypeCustom];
    UIButton *del;
    UILabel *n1;
    UILabel *n2;
    NSDateFormatter *f = [[NSDateFormatter alloc] init];
    CGFloat rw = w - 24;

    f.dateFormat = @"MM-dd HH:mm";

    row.frame = CGRectMake(12, y, rw, 56);
    row.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.09];
    row.layer.cornerRadius = 11;
    [row addTarget:self action:@selector(onConfigLoad:) forControlEvents:UIControlEventTouchUpInside];
    objc_setAssociatedObject(row, "cfg", item, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [card addSubview:row];

    n1 = [self label:item[@"name"] size:13 color:[UIColor whiteColor] bold:YES];
    n1.frame = CGRectMake(14, 8, rw - 60, 20);
    n1.userInteractionEnabled = NO;
    [row addSubview:n1];

    n2 = [self label:[NSString stringWithFormat:@"%@ · %@",
                      [f stringFromDate:item[@"time"]],
                      ([item[@"kind"] integerValue] == 1) ? @"加密脚本" : @"点一下加载"]
                size:10.5 color:[UIColor colorWithWhite:1.0 alpha:0.5] bold:NO];
    n2.frame = CGRectMake(14, 30, rw - 60, 16);
    n2.userInteractionEnabled = NO;
    [row addSubview:n2];

    del = [UIButton buttonWithType:UIButtonTypeSystem];
    [del setTitle:@"✕" forState:UIControlStateNormal];
    [del setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.45] forState:UIControlStateNormal];
    del.titleLabel.font = [UIFont systemFontOfSize:14];
    del.frame = CGRectMake(rw - 42, 9, 36, 38);
    [del addTarget:self action:@selector(onConfigDelete:) forControlEvents:UIControlEventTouchUpInside];
    objc_setAssociatedObject(del, "cfg", item, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(del, "manage", @(manage), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [row addSubview:del];

    return y + 64;
}

- (void)onConfigLoad:(UIButton *)sender
{
    NSDictionary *it = objc_getAssociatedObject(sender, "cfg");

    if (!it) return;
    [self closeSheets];
    [self stopIfRunning];

    if (ACLoadConfigFile(it[@"path"])) {
        [self refreshList];
        [self setHUD:[NSString stringWithFormat:@"已加载 %@", it[@"name"]]];
    } else {
        [self setHUD:@"加载失败"];
    }
}

- (void)onConfigDelete:(UIButton *)sender
{
    NSDictionary *it = objc_getAssociatedObject(sender, "cfg");
    NSNumber *manage = objc_getAssociatedObject(sender, "manage");

    if (!it) return;
    [[NSFileManager defaultManager] removeItemAtPath:it[@"path"] error:NULL];

    dispatch_async(dispatch_get_main_queue(), ^{
        [self showConfigs:manage.boolValue];
    });
}

#pragma mark 遮罩取点 / 框选

- (void)removeMask
{
    gPickTouchMode = NO;
    [self pickStopTimer];
    [self stopHoldTimers];
    _swipeDone = nil;

    [_mask removeFromSuperview];
    _mask = nil;
    _band = nil;

    [_pickCard removeFromSuperview];
    _pickCard = nil;
    _pickPreview = nil;
    _pickPos = nil;
    _pickShot = nil;    /* 整屏截图几十兆，退出就放掉 */

    [_tapCard removeFromSuperview];
    _tapCard = nil;
    [_tapMark removeFromSuperview];
    _tapMark = nil;
    _tapPos = nil;

    [_swLine removeFromSuperview];
    _swLine = nil;
    [_swDotA removeFromSuperview];
    _swDotA = nil;
    [_swDotB removeFromSuperview];
    _swDotB = nil;
    [_swLabA removeFromSuperview];
    _swLabA = nil;
    [_swLabB removeFromSuperview];
    _swLabB = nil;
    [_swCard removeFromSuperview];
    _swCard = nil;
    _swPosA = nil;
    _swPosB = nil;
    _swSelA = nil;
    _swSelB = nil;
    _swPreview = NO;
    _swDrag = 0;
}

- (void)makeMask
{
    UIWindow *win = self.window;
    CGRect sb = ACScreenBounds();
    UIView *root = win.rootViewController.view;
    UILabel *hint;

    [self removeMask];
    gPickTouchMode = YES;

    _mask = [[UIView alloc] initWithFrame:sb];
    _mask.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.22];
    _mask.userInteractionEnabled = YES;
    [root addSubview:_mask];


    hint = [self label:@"轻点屏幕取消" size:12 color:[UIColor whiteColor] bold:NO];
    hint.textAlignment = NSTextAlignmentCenter;
    hint.frame = CGRectMake(0, sb.size.height - 70, sb.size.width, 20);
    hint.tag = 999;
    [_mask addSubview:hint];
}

- (void)hidePanelForPick
{
    if (_panelOpen) {
        _panelOpen = NO;
        _panel.hidden = YES;
        [self closeSheets];
    }
}

- (void)restoreOverlayAfterPick
{
    gOverlayMuted = NO;

    if (self.window) {
        self.window.hidden = NO;
        if (self.window.alpha < 0.99) self.window.alpha = 1.0;
    }

    _panelOpen = YES;
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"AC_panel_open"];
    if (_panel) {
        _panel.hidden = NO;
    [[_panel viewWithTag:9560] removeFromSuperview];
        _panel.alpha = 1.0;
    }

    [self raiseOverlay];
}

- (void)pickPointThen:(void (^)(CGPoint))done
{
    gPickHasInit = NO;
    gPickHasLimit = NO;

    UITapGestureRecognizer *tap;

    [self hidePanelForPick];
    [self makeMask];

    tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(onMaskTap:)];
    _tapDone = [done copy];
    _tapPoint = CGPointZero;
    _tapStep = 1.0;
    [_mask addGestureRecognizer:tap];
    [self setHUD:@"点屏幕上要点击的位置"];
}

- (void)pickSwipeThen:(void (^)(CGPoint, CGPoint))done
{
    UIPanGestureRecognizer *pan;
    UITapGestureRecognizer *tap;
    UILabel *hint;

    [self hidePanelForPick];
    [self makeMask];

    _swipeDone = [done copy];
    _swA = CGPointZero;
    _swB = CGPointZero;
    _swPreview = NO;
    _swDrag = 0;
    _swWhich = 1;
    _swStep = 5.0;

    hint = (UILabel *)[_mask viewWithTag:999];
    if ([hint isKindOfClass:[UILabel class]]) {
        hint.text = @"按住起点拖到终点，松手就设好 · 轻点屏幕取消";
    }

    pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onSwipeDraw:)];
    pan.maximumNumberOfTouches = 1;
    [_mask addGestureRecognizer:pan];

    tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(onSwipeCancel:)];
    [tap requireGestureRecognizerToFail:pan];
    [_mask addGestureRecognizer:tap];

    [self setHUD:@"按住起点拖到终点"];
}

- (UIView *)swipeDotWithColor:(UIColor *)c
{
    UIView *d = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 30, 30)];

    d.userInteractionEnabled = NO;
    d.backgroundColor = [c colorWithAlphaComponent:0.26];
    d.layer.cornerRadius = 15;
    d.layer.borderWidth = 2.5;
    d.layer.borderColor = c.CGColor;

    return d;
}

- (UILabel *)swipeTag:(NSString *)text color:(UIColor *)c
{
    UIFont *f = [UIFont systemFontOfSize:10.5 weight:UIFontWeightSemibold];
    CGFloat tw = [text sizeWithAttributes:@{NSFontAttributeName: f}].width + 14.0;
    UILabel *l = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, MAX(tw, 34.0), 18)];

    l.text = text;
    l.font = f;
    l.textAlignment = NSTextAlignmentCenter;
    l.textColor = [UIColor whiteColor];
    l.backgroundColor = c;
    l.userInteractionEnabled = NO;
    l.layer.cornerRadius = 9;
    l.layer.masksToBounds = YES;

    return l;
}

- (void)updateSwipeGuide
{
    CGFloat dx = _swB.x - _swA.x;
    CGFloat dy = _swB.y - _swA.y;
    CGFloat len = sqrt(dx * dx + dy * dy);

    if (!_swLine) {
        _swLine = [[UIView alloc] initWithFrame:CGRectZero];
        _swLine.userInteractionEnabled = NO;
        _swLine.backgroundColor = [UIColor colorWithRed:0.93 green:0.45 blue:0.66 alpha:0.95];
        _swLine.layer.cornerRadius = 1.5;
        [_mask addSubview:_swLine];

        _swDotA = [self swipeDotWithColor:[UIColor colorWithRed:0.34 green:0.74 blue:1.00 alpha:1.0]];
        _swDotB = [self swipeDotWithColor:[UIColor colorWithRed:0.93 green:0.45 blue:0.66 alpha:1.0]];
        [_mask addSubview:_swDotA];
        [_mask addSubview:_swDotB];

        _swLabA = [self swipeTag:@"起点" color:[UIColor colorWithRed:0.26 green:0.60 blue:1.00 alpha:1.0]];
        _swLabB = [self swipeTag:@"终点" color:[UIColor colorWithRed:0.88 green:0.32 blue:0.55 alpha:1.0]];
        [_mask addSubview:_swLabA];
        [_mask addSubview:_swLabB];
    }

    _swLine.transform = CGAffineTransformIdentity;
    _swLine.bounds = CGRectMake(0, 0, MAX(len, 1.0), 3);
    _swLine.center = CGPointMake((_swA.x + _swB.x) / 2.0, (_swA.y + _swB.y) / 2.0);
    _swLine.transform = CGAffineTransformMakeRotation(atan2(dy, dx));

    _swDotA.center = _swA;
    _swDotB.center = _swB;

    [self updateSwipeLabels];
}

- (void)updateSwipeLabels
{
    CGRect sb = ACScreenBounds();
    CGFloat w = sb.size.width;

    if (!_swLabA || !_swLabB) return;

    _swLabA.center = CGPointMake(_swA.x, _swA.y - 26);
    if (_swLabA.center.y < 16) _swLabA.center = CGPointMake(_swA.x, _swA.y + 26);

    _swLabB.center = CGPointMake(_swB.x, _swB.y + 26);
    if (_swLabB.center.y > sb.size.height - 16) {
        _swLabB.center = CGPointMake(_swB.x, _swB.y - 26);
    }

    if (_swLabA.center.x < 20) _swLabA.center = CGPointMake(20, _swLabA.center.y);
    if (_swLabA.center.x > w - 20) _swLabA.center = CGPointMake(w - 20, _swLabA.center.y);
    if (_swLabB.center.x < 20) _swLabB.center = CGPointMake(20, _swLabB.center.y);
    if (_swLabB.center.x > w - 20) _swLabB.center = CGPointMake(w - 20, _swLabB.center.y);

    if (_swPosA) {
        _swPosA.text = [NSString stringWithFormat:@"起点 (%.0f, %.0f)", _swA.x, _swA.y];
    }
    if (_swPosB) {
        _swPosB.text = [NSString stringWithFormat:@"终点 (%.0f, %.0f)", _swB.x, _swB.y];
    }
}

- (void)onSwipeDraw:(UIPanGestureRecognizer *)g
{
    CGPoint p = [g locationInView:_mask];

    if (g.state == UIGestureRecognizerStateBegan) {
        _swDrag = 0;

        if (_swPreview) {
            CGFloat da = sqrt((p.x - _swA.x) * (p.x - _swA.x) + (p.y - _swA.y) * (p.y - _swA.y));
            CGFloat db = sqrt((p.x - _swB.x) * (p.x - _swB.x) + (p.y - _swB.y) * (p.y - _swB.y));

            if (da <= 40.0 || db <= 40.0) {
                _swDrag = (da <= db) ? 1 : 2;
                _swWhich = (_swDrag == 1) ? 0 : 1;
                [self swipeSelect];
                return;
            }

            [self exitSwipePreview];
        }

        _swA = p;
        _swB = p;
        [self updateSwipeGuide];
        return;
    }

    if (g.state == UIGestureRecognizerStateChanged) {
        if (_swDrag == 1) _swA = p; else _swB = p;
        [self updateSwipeGuide];
        return;
    }

    if (g.state == UIGestureRecognizerStateEnded) {
        CGPoint a = _swA;
        CGPoint b = _swB;
        CGFloat len = sqrt((b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y));

        _swDrag = 0;

        if (len < 12.0) {
            if (_swPreview) return;

            _swA = CGPointZero;
            _swB = CGPointZero;
            [_swLine removeFromSuperview];
            [_swDotA removeFromSuperview];
            [_swDotB removeFromSuperview];
            [_swLabA removeFromSuperview];
            [_swLabB removeFromSuperview];
            _swLine = nil;
            _swDotA = nil;
            _swDotB = nil;
            _swLabA = nil;
            _swLabB = nil;
            [self setHUD:@"拖的距离太短，再拖一次"];
            return;
        }

        [self enterSwipePreview];
        return;
    }

    if (g.state == UIGestureRecognizerStateCancelled || g.state == UIGestureRecognizerStateFailed) {
        _swDrag = 0;
        if (_swPreview) return;

        _swipeDone = nil;
        [self removeMask];
        [self restoreOverlayAfterPick];
    }
}

- (void)enterSwipePreview
{
    if (_swWhich != 1) _swWhich = 1;

    [self buildSwipeCard];
    _swPreview = YES;
    [self updateSwipeGuide];
    [self swipeSelect];

    if ([_mask viewWithTag:999]) {
        UILabel *h = (UILabel *)[_mask viewWithTag:999];
        h.text = @"拖圆点可改起终点，或用方向键微调 · 点「确定」保存";
    }

    [self setHUD:[NSString stringWithFormat:@"(%.0f,%.0f)→(%.0f,%.0f) 可微调",
                _swA.x, _swA.y, _swB.x, _swB.y]];
}

- (void)exitSwipePreview
{
    _swPreview = NO;
    [_swCard removeFromSuperview];
    _swCard = nil;
    _swPosA = nil;
    _swPosB = nil;
    _swSelA = nil;
    _swSelB = nil;
}

- (void)buildSwipeCard
{
    CGRect sb = ACScreenBounds();
    UIView *root = self.window.rootViewController.view;
    CGFloat w = MIN(sb.size.width - 40, 286);
    CGFloat h = 300;
    CGFloat y0 = sb.size.height - h - 24;
    CGFloat bw = (w - 24 - 10) / 2.0;
    CGFloat cx = w / 2.0;
    UILabel *t, *hint;
    UIButton *b;

    [_swCard removeFromSuperview];
    _swCard = nil;
    _swPosA = nil;
    _swPosB = nil;
    _swSelA = nil;
    _swSelB = nil;
    if (y0 < 40) y0 = 40;

    _swCard = [[UIView alloc] initWithFrame:CGRectMake((sb.size.width - w) / 2.0, y0, w, h)];
    ACGlassify(_swCard, 20);
    _swCard.layer.shadowColor = [UIColor blackColor].CGColor;
    _swCard.layer.shadowOpacity = 0.38;
    _swCard.layer.shadowRadius = 26;
    _swCard.layer.shadowOffset = CGSizeMake(0, 14);
    [root addSubview:_swCard];

    /* 老窗口头：居中标题，没有铅笔 / 调整键 / 关闭键 / 标题横线；
       退出走下面的「取消 / 确定」 */
    {
        UILabel *tt = [self label:@"滑动路径" size:15.5
                            color:[UIColor whiteColor] bold:YES];

        tt.textAlignment = NSTextAlignmentCenter;
        tt.frame = CGRectMake(14.0, 6.0, w - 28.0, 22.0);
        tt.tag = 7841;
        [_swCard addSubview:tt];
    }
    (void)t;

    hint = [self label:@"拖圆点或点方向键，改完点确定" size:10.5
                color:[UIColor colorWithWhite:1.0 alpha:0.42] bold:NO];
    hint.textAlignment = NSTextAlignmentCenter;
    hint.frame = CGRectMake(0, 36, w, 14);
    [_swCard addSubview:hint];

    _swPosA = [self label:[NSString stringWithFormat:@"起点 (%.0f, %.0f)", _swA.x, _swA.y]
                     size:12.5 color:ACGreen() bold:YES];
    _swPosA.textAlignment = NSTextAlignmentCenter;
    _swPosA.frame = CGRectMake(0, 50, w, 17);
    [_swCard addSubview:_swPosA];

    _swPosB = [self label:[NSString stringWithFormat:@"终点 (%.0f, %.0f)", _swB.x, _swB.y]
                     size:12.5
                    color:[UIColor colorWithRed:0.93 green:0.45 blue:0.66 alpha:1.0]
                     bold:YES];
    _swPosB.textAlignment = NSTextAlignmentCenter;
    _swPosB.frame = CGRectMake(0, 68, w, 17);
    [_swCard addSubview:_swPosB];

    _swSelA = [self padBtn:@"起点" tag:1 action:@selector(onSwipeSel:)];
    _swSelA.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightSemibold];
    _swSelA.frame = CGRectMake(12, 92, bw, 34);
    [_swCard addSubview:_swSelA];

    _swSelB = [self padBtn:@"终点" tag:2 action:@selector(onSwipeSel:)];
    _swSelB.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightSemibold];
    _swSelB.frame = CGRectMake(12 + bw + 10, 92, bw, 34);
    [_swCard addSubview:_swSelB];

    b = [self padBtn:@"↑" tag:1 action:@selector(nudgeSwipe:)];
    b.frame = CGRectMake(cx - 22, 136, 44, 44);
    [self attachHoldRepeat:b action:@selector(holdSwipeBegan:)];
    [_swCard addSubview:b];

    b = [self padBtn:@"←" tag:2 action:@selector(nudgeSwipe:)];
    b.frame = CGRectMake(cx - 22 - 54, 186, 44, 44);
    [self attachHoldRepeat:b action:@selector(holdSwipeBegan:)];
    [_swCard addSubview:b];

    b = [self padBtn:@"↓" tag:3 action:@selector(nudgeSwipe:)];
    b.frame = CGRectMake(cx - 22, 186, 44, 44);
    [self attachHoldRepeat:b action:@selector(holdSwipeBegan:)];
    [_swCard addSubview:b];

    b = [self padBtn:@"→" tag:4 action:@selector(nudgeSwipe:)];
    b.frame = CGRectMake(cx - 22 + 54, 186, 44, 44);
    [self attachHoldRepeat:b action:@selector(holdSwipeBegan:)];
    [_swCard addSubview:b];

    b = [self padBtn:@"取消" tag:0 action:@selector(onSwipeCancelBtn:)];
    b.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    b.frame = CGRectMake(12, 244, bw, 44);
    [_swCard addSubview:b];

    b = [self padBtn:@"确定" tag:0 action:@selector(onSwipeDoneBtn:)];
    b.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightBold];
    b.backgroundColor = ACBlue();
    b.frame = CGRectMake(12 + bw + 10, 244, bw, 44);
    [_swCard addSubview:b];

    [self enableDragResize:_swCard stripHeight:54.0];
}

- (void)swipeSelect
{
    UIColor *onG = [[UIColor colorWithRed:0.26 green:0.60 blue:1.00 alpha:1.0] colorWithAlphaComponent:0.85];
    UIColor *onP = [[UIColor colorWithRed:0.88 green:0.32 blue:0.55 alpha:1.0] colorWithAlphaComponent:0.85];
    UIColor *off = [UIColor colorWithWhite:1.0 alpha:0.10];
    BOOL a = (_swWhich != 1);

    if (_swSelA) {
        _swSelA.backgroundColor = (a ? onG : off);
        [_swSelA setTitleColor:(a ? [UIColor whiteColor]
                                : [UIColor colorWithWhite:1.0 alpha:0.55])
                      forState:UIControlStateNormal];
    }
    if (_swSelB) {
        _swSelB.backgroundColor = (a ? off : onP);
        [_swSelB setTitleColor:(a ? [UIColor colorWithWhite:1.0 alpha:0.55]
                                 : [UIColor whiteColor])
                      forState:UIControlStateNormal];
    }

    if (_swDotA) {
        _swDotA.transform = (a ? CGAffineTransformMakeScale(1.12, 1.12)
                               : CGAffineTransformIdentity);
    }
    if (_swDotB) {
        _swDotB.transform = (a ? CGAffineTransformIdentity
                               : CGAffineTransformMakeScale(1.12, 1.12));
    }

    if (_swPosA) _swPosA.alpha = (a ? 1.0 : 0.45);
    if (_swPosB) _swPosB.alpha = (a ? 0.45 : 1.0);
}

- (void)onSwipeSel:(UIButton *)btn
{
    _swWhich = (btn.tag == 1) ? 0 : 1;
    [self swipeSelect];
    [self setHUD:(_swWhich == 0 ? @"正在调起点" : @"正在调终点")];
}

- (void)nudgeSwipe:(UIButton *)btn
{
    CGRect sb = ACScreenBounds();
    double d = (_swStep > 0) ? _swStep : 5.0;
    NSInteger tag = btn.tag;
    CGPoint *pt = (_swWhich == 0) ? &_swA : &_swB;
    CGPoint p = *pt;

    if (tag == 1) p.y -= d;
    else if (tag == 2) p.x -= d;
    else if (tag == 3) p.y += d;
    else if (tag == 4) p.x += d;

    if (p.x < 2) p.x = 2;
    if (p.y < 2) p.y = 2;
    if (p.x > sb.size.width - 2) p.x = sb.size.width - 2;
    if (p.y > sb.size.height - 2) p.y = sb.size.height - 2;

    *pt = p;
    [self updateSwipeGuide];
}

- (void)onSwipeDoneBtn:(id)sender
{
    CGPoint a = _swA;
    CGPoint b = _swB;
    void (^done)(CGPoint, CGPoint) = _swipeDone;

    _swipeDone = nil;
    _swPreview = NO;
    _swDrag = 0;
    [self removeMask];
    [self restoreOverlayAfterPick];

    if (done) done(a, b);
}

- (void)onSwipeCancelBtn:(id)sender
{
    _swipeDone = nil;
    _swPreview = NO;
    _swDrag = 0;
    [self removeMask];
    [self restoreOverlayAfterPick];
    [self setHUD:@"已取消"];
}

- (void)onSwipeCancel:(UITapGestureRecognizer *)g
{
    if (_swPreview) return;

    _swipeDone = nil;
    [self removeMask];
    [self restoreOverlayAfterPick];
    [self setHUD:@"已取消"];
}
- (void)onMaskTap:(UITapGestureRecognizer *)g
{
    CGPoint p = [g locationInView:_mask];

    [g.view removeGestureRecognizer:g];
    _tapPoint = p;

    if ([_mask viewWithTag:999]) {
        UILabel *h = (UILabel *)[_mask viewWithTag:999];
        h.text = @"方向键可微调位置，确定后生效";
    }

    [self buildTapMark];
    [self buildTapCard];
    [self setHUD:[NSString stringWithFormat:@"落点 (%.0f,%.0f)，可微调", p.x, p.y]];
}

- (void)buildTapMark
{
    UIView *dot;

    [_tapMark removeFromSuperview];

    _tapMark = [[UIView alloc] initWithFrame:CGRectMake(_tapPoint.x - 22, _tapPoint.y - 22, 44, 44)];
    _tapMark.userInteractionEnabled = NO;
    _tapMark.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
    _tapMark.layer.cornerRadius = 22;
    _tapMark.layer.borderWidth = 2.0;
    _tapMark.layer.borderColor = [UIColor colorWithRed:0.25 green:0.65 blue:1.0 alpha:1.0].CGColor;

    dot = [[UIView alloc] initWithFrame:CGRectMake(19, 19, 6, 6)];
    dot.userInteractionEnabled = NO;
    dot.backgroundColor = [UIColor colorWithRed:0.35 green:0.75 blue:1.0 alpha:1.0];
    dot.layer.cornerRadius = 3;
    [_tapMark addSubview:dot];

    [_mask addSubview:_tapMark];
}

- (void)buildTapCard
{
    CGRect sb = ACScreenBounds();
    UIView *root = self.window.rootViewController.view;
    CGFloat w = MIN(sb.size.width - 40, 266);
    CGFloat h = 244;
    CGFloat bcx = w / 2.0;
    CGFloat bw = (w - 24 - 10) / 2.0;
    CGFloat y0 = sb.size.height - h - 24;
    UILabel *t, *hint;
    UIButton *b;

    [_tapCard removeFromSuperview];
    if (y0 < 40) y0 = 40;

    _tapCard = [[UIView alloc] initWithFrame:CGRectMake((sb.size.width - w) / 2.0, y0, w, h)];
    ACGlassify(_tapCard, 20);
    _tapCard.layer.shadowColor = [UIColor blackColor].CGColor;
    _tapCard.layer.shadowOpacity = 0.38;
    _tapCard.layer.shadowRadius = 26;
    _tapCard.layer.shadowOffset = CGSizeMake(0, 14);
    [root addSubview:_tapCard];

    /* 老窗口头：居中标题，没有铅笔 / 调整键 / 关闭键 / 标题横线；
       退出走下面的「取消 / 确定」 */
    {
        UILabel *tt = [self label:@"点击位置" size:15.5
                            color:[UIColor whiteColor] bold:YES];

        tt.textAlignment = NSTextAlignmentCenter;
        tt.frame = CGRectMake(14.0, 6.0, w - 28.0, 22.0);
        tt.tag = 7841;
        [_tapCard addSubview:tt];
    }
    (void)t;

    hint = [self label:@"点方向键微调，蓝圈就是实际落点" size:10.5
                color:[UIColor colorWithWhite:1.0 alpha:0.42] bold:NO];
    hint.textAlignment = NSTextAlignmentCenter;
    hint.frame = CGRectMake(0, 36, w, 14);
    [_tapCard addSubview:hint];

    _tapPos = [self label:[NSString stringWithFormat:@"(%.0f, %.0f)", _tapPoint.x, _tapPoint.y]
                    size:15 color:[UIColor whiteColor] bold:YES];
    _tapPos.textAlignment = NSTextAlignmentCenter;
    _tapPos.frame = CGRectMake(0, 52, w, 20);
    [_tapCard addSubview:_tapPos];

    b = [self padBtn:@"↑" tag:1 action:@selector(nudgeTap:)];
    b.frame = CGRectMake(bcx - 22, 78, 44, 44);
    [self attachHoldRepeat:b action:@selector(holdTapBegan:)];
    [_tapCard addSubview:b];

    b = [self padBtn:@"←" tag:2 action:@selector(nudgeTap:)];
    b.frame = CGRectMake(bcx - 22 - 54, 128, 44, 44);
    [self attachHoldRepeat:b action:@selector(holdTapBegan:)];
    [_tapCard addSubview:b];

    b = [self padBtn:@"↓" tag:3 action:@selector(nudgeTap:)];
    b.frame = CGRectMake(bcx - 22, 128, 44, 44);
    [self attachHoldRepeat:b action:@selector(holdTapBegan:)];
    [_tapCard addSubview:b];

    b = [self padBtn:@"→" tag:4 action:@selector(nudgeTap:)];
    b.frame = CGRectMake(bcx - 22 + 54, 128, 44, 44);
    [self attachHoldRepeat:b action:@selector(holdTapBegan:)];
    [_tapCard addSubview:b];

    b = [self padBtn:@"取消" tag:0 action:@selector(cancelTapPoint:)];
    b.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    b.frame = CGRectMake(12, 186, bw, 44);
    [_tapCard addSubview:b];

    b = [self padBtn:@"确定" tag:0 action:@selector(confirmTapPoint:)];
    b.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightBold];
    b.backgroundColor = ACBlue();
    b.frame = CGRectMake(12 + bw + 10, 186, bw, 44);
    [_tapCard addSubview:b];

    [self enableDragResize:_tapCard stripHeight:54.0];
}

- (void)nudgeTap:(UIButton *)btn
{
    CGRect sb = ACScreenBounds();
    CGPoint p = _tapPoint;
    double d = (_tapStep <= 0) ? 1.0 : _tapStep;
    NSInteger tag = btn.tag;

    if (tag == 1) p.y -= d;
    else if (tag == 2) p.x -= d;
    else if (tag == 3) p.y += d;
    else if (tag == 4) p.x += d;

    if (p.x < 0) p.x = 0;
    if (p.y < 0) p.y = 0;
    if (p.x > sb.size.width - 1) p.x = sb.size.width - 1;
    if (p.y > sb.size.height - 1) p.y = sb.size.height - 1;

    _tapPoint = p;
    _tapMark.frame = CGRectMake(p.x - 22, p.y - 22, 44, 44);
    _tapPos.text = [NSString stringWithFormat:@"(%.0f, %.0f)", p.x, p.y];
}

- (void)attachHoldRepeat:(UIButton *)b action:(SEL)sel
{
    UILongPressGestureRecognizer *g =
        [[UILongPressGestureRecognizer alloc] initWithTarget:self action:sel];

    g.minimumPressDuration = 0.28;
    g.allowableMovement = 40.0;
    g.cancelsTouchesInView = YES;
    [b addGestureRecognizer:g];
}

- (void)stopHoldTimers
{
    if (gTapNudgeTimer) {
        [gTapNudgeTimer invalidate];
        gTapNudgeTimer = nil;
    }
    if (gPickNudgeTimer) {
        [gPickNudgeTimer invalidate];
        gPickNudgeTimer = nil;
    }
}

- (void)holdTapBegan:(UILongPressGestureRecognizer *)g
{
    UIButton *b = (UIButton *)g.view;

    if (g.state == UIGestureRecognizerStateBegan) {
        [self stopHoldTimers];
        [self nudgeTap:b];

        __weak typeof(self) ws = self;
        __weak UIButton *wb = b;
        NSTimer *tm = [NSTimer timerWithTimeInterval:0.055 repeats:YES
                                                block:^(NSTimer *t) {
            __strong typeof(ws) ss = ws;
            UIButton *bb = wb;
            if (!ss || !bb) { [t invalidate]; return; }
            [ss nudgeTap:bb];
        }];
        gTapNudgeTimer = tm;
        [[NSRunLoop mainRunLoop] addTimer:tm forMode:NSRunLoopCommonModes];
    } else if (g.state == UIGestureRecognizerStateEnded ||
               g.state == UIGestureRecognizerStateCancelled ||
               g.state == UIGestureRecognizerStateFailed) {
        [self stopHoldTimers];
    }
}

- (void)holdSwipeBegan:(UILongPressGestureRecognizer *)g
{
    UIButton *b = (UIButton *)g.view;

    if (g.state == UIGestureRecognizerStateBegan) {
        [self stopHoldTimers];
        [self nudgeSwipe:b];

        __weak typeof(self) ws = self;
        __weak UIButton *wb = b;
        NSTimer *tm = [NSTimer timerWithTimeInterval:0.055 repeats:YES
                                                block:^(NSTimer *t) {
            __strong typeof(ws) ss = ws;
            UIButton *bb = wb;
            if (!ss || !bb) { [t invalidate]; return; }
            [ss nudgeSwipe:bb];
        }];
        gTapNudgeTimer = tm;
        [[NSRunLoop mainRunLoop] addTimer:tm forMode:NSRunLoopCommonModes];
    } else if (g.state == UIGestureRecognizerStateEnded ||
               g.state == UIGestureRecognizerStateCancelled ||
               g.state == UIGestureRecognizerStateFailed) {
        [self stopHoldTimers];
    }
}

- (void)cancelTapPoint:(UIButton *)btn
{
    [self removeMask];
    _tapDone = nil;
    [self restoreOverlayAfterPick];
    [self setHUD:@"已取消，坐标没变"];
}

- (void)confirmTapPoint:(UIButton *)btn
{
    void (^done)(CGPoint) = _tapDone;
    CGPoint p = _tapPoint;

    [self removeMask];
    _tapDone = nil;
    [self restoreOverlayAfterPick];

    if (done) done(p);
}

- (void)pickRectThen:(void (^)(CGRect))done
{
    if (_pickCard || _pickingRect || _pickOpening) {
        [self setHUD:@"先完成当前框选"];
        return;
    }

    _pickOpening = YES;
    _pickDone = [done copy];
    _pickShot = nil;
    [self hidePanelForPick];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.08 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        _pickOpening = NO;
        if (_pickCard || _pickingRect) return;
        _pickShot = ACSnapshot();
        [self setupPickMask];
    });

    [self setHUD:@"拖一个框框住要识别的图案"];
}

- (void)setupPickMask
{
    UIPanGestureRecognizer *pan;

    [self makeMask];
    _pickingRect = YES;

    _pickZoom = 1.0;
    _pickZoomOff = CGPointZero;

    /* 识图框选也用截图打底：双指捏合放大画面，框跟着同一处内容 */
    {
        UIImageView *zv = [[UIImageView alloc] initWithFrame:ACScreenBounds()];

        zv.tag = 9700;
        zv.image = _pickShot;
        zv.contentMode = UIViewContentModeScaleToFill;
        zv.userInteractionEnabled = NO;
        zv.hidden = YES;
        [_mask addSubview:zv];

        UIView *zw = [[UIView alloc] initWithFrame:ACScreenBounds()];

        zw.tag = 9701;
        zw.backgroundColor = [UIColor clearColor];
        zw.userInteractionEnabled = YES;
        [_mask addSubview:zw];
    }

    /* 进来先清空旧框，确认前每次拖都是新框，避免误提交上一轮的框 */
    if (!gPickHasInit) {
        _pickRect = CGRectZero;
        _pickMode = 0;
    }

    _band = [[UIView alloc] initWithFrame:CGRectZero];
    _band.tag = 9605;   /* 和取点窗共用一套映射，缩放时框和四角一起跟内容走 */
    _band.backgroundColor = [UIColor colorWithRed:0.20 green:0.55 blue:1.0 alpha:0.28];
    _band.layer.borderWidth = 1.5;
    _band.layer.borderColor = [UIColor colorWithRed:0.40 green:0.75 blue:1.0 alpha:1.0].CGColor;
    _band.userInteractionEnabled = NO;
    [_mask addSubview:_band];

    if ([_mask viewWithTag:999]) {
        UILabel *h = (UILabel *)[_mask viewWithTag:999];
        h.text = @"拖出框后可拖角改大小、拖框内移动";
    }

    _pickMode = 0;
    _pickCorner = 0;

    for (int k = 0; k < 4; k++) {
        UIView *h = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 14, 14)];

        h.tag = 91 + k;
        h.backgroundColor = [UIColor whiteColor];
        h.layer.cornerRadius = 3;
        h.layer.borderWidth = 1.5;
        h.layer.borderColor = [UIColor colorWithRed:0.20 green:0.55 blue:1.0 alpha:1.0].CGColor;
        h.hidden = YES;
        h.userInteractionEnabled = NO;
        [_mask addSubview:h];
    }

    pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onMaskPan:)];
    pan.maximumNumberOfTouches = 1;
    pan.delegate = self;
    [_mask addGestureRecognizer:pan];

    {
        /* 双击空白退出框选，替代原来那排取消键 */
        UITapGestureRecognizer *dt = [[UITapGestureRecognizer alloc]
            initWithTarget:self action:@selector(onMaskDoubleTap:)];

        dt.numberOfTapsRequired = 2;
        dt.delegate = self;
        [_mask addGestureRecognizer:dt];
    }

    {
        UIPinchGestureRecognizer *pz = [[UIPinchGestureRecognizer alloc] initWithTarget:self
                                                                                action:@selector(onPickPinch:)];
        [_mask addGestureRecognizer:pz];

        {
            /* 双指拖动画面：放大之后看别处用，两根手指一起挪 */
            UIPanGestureRecognizer *p2 = [[UIPanGestureRecognizer alloc] initWithTarget:self
                                                                               action:@selector(onPickTwoPan:)];
            p2.minimumNumberOfTouches = 2;
            p2.maximumNumberOfTouches = 2;
            p2.delegate = self;
            [_mask addGestureRecognizer:p2];
        }

        {
            /* 双指按住空白处不放：之后两指分合就是缩放、一起挪就是平移画面，
               一直按着不松手，可以来回调，松手才结束 */
            UILongPressGestureRecognizer *h2 = [[UILongPressGestureRecognizer alloc]
                initWithTarget:self action:@selector(onPickTwoHold:)];

            h2.numberOfTouchesRequired = 2;
            h2.minimumPressDuration = 0.0;
            h2.allowableMovement = 2000.0;
            h2.cancelsTouchesInView = NO;
            h2.delegate = self;
            [_mask addGestureRecognizer:h2];
        }
    }

    if (gPickHasLimit) {
        CGRect lim = gPickLimitRect;
        CGRect sb = ACScreenBounds();
        CGRect outs[4];
        UIView *box = [[UIView alloc] initWithFrame:lim];
        CAShapeLayer *dash;
        UILabel *lb;
        int i;

        box.tag = 9410;
        box.userInteractionEnabled = NO;
        box.backgroundColor = [UIColor clearColor];
        [_mask addSubview:box];

        dash = [CAShapeLayer layer];
        dash.frame = box.bounds;
        dash.path = [UIBezierPath bezierPathWithRect:box.bounds].CGPath;
        dash.fillColor = [UIColor clearColor].CGColor;
        dash.strokeColor = [UIColor colorWithRed:0.32 green:0.86 blue:1.0 alpha:0.95].CGColor;
        dash.lineWidth = 2.0;
        dash.lineDashPattern = @[@7, @5];
        [box.layer addSublayer:dash];

        outs[0] = CGRectMake(0, 0, sb.size.width, MAX(0.0, lim.origin.y));
        outs[1] = CGRectMake(0, CGRectGetMaxY(lim), sb.size.width,
                             MAX(0.0, sb.size.height - CGRectGetMaxY(lim)));
        outs[2] = CGRectMake(0, lim.origin.y, MAX(0.0, lim.origin.x), lim.size.height);
        outs[3] = CGRectMake(CGRectGetMaxX(lim), lim.origin.y,
                             MAX(0.0, sb.size.width - CGRectGetMaxX(lim)), lim.size.height);

        for (i = 0; i < 4; i++) {
            UIView *sh = [[UIView alloc] initWithFrame:outs[i]];

            sh.tag = 9420 + i;
            sh.userInteractionEnabled = NO;
            sh.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.30];
            [_mask addSubview:sh];
        }

        lb = [self label:[NSString stringWithFormat:@"搜索范围 %.0f × %.0f，只能在这里面选",
                          lim.size.width, lim.size.height]
                    size:10.0
                   color:[UIColor colorWithRed:0.45 green:0.90 blue:1.0 alpha:1.0]
                    bold:YES];
        lb.tag = 9411;
        lb.userInteractionEnabled = NO;
        lb.frame = CGRectMake(lim.origin.x, MAX(2.0, lim.origin.y - 16.0),
                              MAX(lim.size.width, 120.0), 14.0);
        [_mask addSubview:lb];
    }

    /* 底部两颗胶囊：左取消右确认，取代原来右下角那颗圆勾 */
    {
        CGRect sb2 = ACScreenBounds();
        CGFloat bw = 131.0, bh = 36.0, gap = 10.0;
        CGFloat x0 = (sb2.size.width - (bw * 2.0 + gap)) / 2.0;
        CGFloat by = sb2.size.height - bh - 132.0;
        UIButton *no = [UIButton buttonWithType:UIButtonTypeCustom];
        UIButton *ok = [UIButton buttonWithType:UIButtonTypeCustom];

        no.frame = CGRectMake(x0, by, bw, bh);
        no.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.16];
        no.layer.cornerRadius = bh / 2.0;
        no.layer.borderWidth = 1.0;
        no.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.34].CGColor;
        no.titleLabel.font = [UIFont systemFontOfSize:15.5 weight:UIFontWeightMedium];
        [no setTitle:@"取消" forState:UIControlStateNormal];
        [no setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.92] forState:UIControlStateNormal];
        no.tag = 9915;
        [no addTarget:self action:@selector(cancelPick:)
     forControlEvents:UIControlEventTouchUpInside];
        [_mask addSubview:no];

        ok.frame = CGRectMake(x0 + bw + gap, by, bw, bh);
        ok.backgroundColor = [UIColor colorWithRed:0.29 green:0.62 blue:1.00 alpha:1.00];
        ok.layer.cornerRadius = bh / 2.0;
        ok.titleLabel.font = [UIFont systemFontOfSize:15.5 weight:UIFontWeightSemibold];
        [ok setTitle:@"确认" forState:UIControlStateNormal];
        [ok setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        ok.tag = 9916;
        [ok addTarget:self action:@selector(confirmPick:)
     forControlEvents:UIControlEventTouchUpInside];
        [_mask addSubview:ok];

        if ([_mask viewWithTag:999]) {
            UILabel *h = (UILabel *)[_mask viewWithTag:999];

            h.frame = CGRectMake(0, 12.0, sb2.size.width, 18.0);
            h.text = @"拖一个框框住要识别的区域 · 确认后保存";
        }
    }

    if (gPickHasInit) {
        gPickHasInit = NO;
        _pickRect = ACClampRectToLimit(gPickInitRect, gPickLimitRect, gPickHasLimit);
        _band.frame = [self pickScreenRect:_pickRect];
        [self movePickCorners];

        if ([_mask viewWithTag:999]) {
            UILabel *h = (UILabel *)[_mask viewWithTag:999];
            h.text = (gPickHasLimit ? @"蓝框内是你的搜索范围，在里面框住要识别的图案"
                                    : @"上次的框还在，拖角改大小 / 拖框内移动");
        }
    }
}

- (void)onMaskDoubleTap:(UITapGestureRecognizer *)g
{
    if (g.state != UIGestureRecognizerStateEnded) return;
    [self cancelPick:nil];
}

- (void)onMaskPan:(UIPanGestureRecognizer *)g
{
    CGRect sb = ACScreenBounds();
    CGPoint p = [self pickContentPoint:[g locationInView:_mask]];
    CGFloat grab = 26.0;
    CGRect r;
    int k;

    if (g.state == UIGestureRecognizerStateBegan) {
        BOOL hasRect = (_pickRect.size.width > 1 || _pickRect.size.height > 1);

        _dragStart = p;
        _pickMode = 0;

        if (hasRect) {
            CGPoint cs[4];

            cs[0] = CGPointMake(CGRectGetMinX(_pickRect), CGRectGetMinY(_pickRect));
            cs[1] = CGPointMake(CGRectGetMaxX(_pickRect), CGRectGetMinY(_pickRect));
            cs[2] = CGPointMake(CGRectGetMinX(_pickRect), CGRectGetMaxY(_pickRect));
            cs[3] = CGPointMake(CGRectGetMaxX(_pickRect), CGRectGetMaxY(_pickRect));

            for (k = 0; k < 4; k++) {
                CGFloat dx = p.x - cs[k].x, dy = p.y - cs[k].y;

                if (dx * dx + dy * dy <= grab * grab) {
                    _pickMode = 2;
                    _pickCorner = k;
                    _pickRect0 = _pickRect;
                    break;
                }
            }
            if (_pickMode == 0 && CGRectContainsPoint(_pickRect, p)) {
                _pickMode = 1;
                _pickGrab = p;
                _pickRect0 = _pickRect;
            }
        }

        if (_pickMode == 0) {
            _band.frame = [self pickScreenRect:CGRectMake(p.x, p.y, 0.0, 0.0)];
        }
        return;
    }

    if (g.state == UIGestureRecognizerStateChanged) {
        if (_pickMode == 0) {
            CGRect br = CGRectMake(MIN(_dragStart.x, p.x), MIN(_dragStart.y, p.y),
                                   fabs(p.x - _dragStart.x), fabs(p.y - _dragStart.y));

            br = ACClampRectToLimit(br, gPickLimitRect, gPickHasLimit);
            _band.frame = [self pickScreenRect:br];
            return;
        }

        if (_pickMode == 1) {
            CGFloat dx = p.x - _pickGrab.x;
            CGFloat dy = p.y - _pickGrab.y;

            r = _pickRect0;
            r.origin.x = MAX(0.0, MIN(sb.size.width - r.size.width, r.origin.x + dx));
            r.origin.y = MAX(0.0, MIN(sb.size.height - r.size.height, r.origin.y + dy));
        } else {
            CGFloat x1 = CGRectGetMinX(_pickRect0), x2 = CGRectGetMaxX(_pickRect0);
            CGFloat y1 = CGRectGetMinY(_pickRect0), y2 = CGRectGetMaxY(_pickRect0);

            p.x = MAX(0.0, MIN(sb.size.width, p.x));
            p.y = MAX(0.0, MIN(sb.size.height, p.y));

            if (_pickCorner == 0) { x1 = MIN(p.x, x2 - 3.0); y1 = MIN(p.y, y2 - 3.0); }
            else if (_pickCorner == 1) { x2 = MAX(p.x, x1 + 3.0); y1 = MIN(p.y, y2 - 3.0); }
            else if (_pickCorner == 2) { x1 = MIN(p.x, x2 - 3.0); y2 = MAX(p.y, y1 + 3.0); }
            else { x2 = MAX(p.x, x1 + 3.0); y2 = MAX(p.y, y1 + 3.0); }

            r = CGRectMake(x1, y1, x2 - x1, y2 - y1);
        }

        r = ACClampRectToLimit(r, gPickLimitRect, gPickHasLimit);
        _pickRect = r;
        _band.frame = [self pickScreenRect:r];
        [self movePickCorners];

        if (_pickPos) {
            _pickPos.text = [NSString stringWithFormat:@"x %.0f   y %.0f   %.0f × %.0f",
                             r.origin.x, r.origin.y, r.size.width, r.size.height];
        }
        return;
    }

    if (g.state == UIGestureRecognizerStateEnded ||
        g.state == UIGestureRecognizerStateCancelled) {
        if (_pickMode == 0) {
            r = CGRectMake(MIN(_dragStart.x, p.x), MIN(_dragStart.y, p.y),
                           fabs(p.x - _dragStart.x), fabs(p.y - _dragStart.y));
            [self beginAdjustRect:r];
        } else {
            [self beginAdjustRect:_pickRect];
        }
    }
}

- (void)movePickCorners
{
    CGPoint cs[4];
    int k;
    CGRect r = _pickRect;

    if (r.size.width < 1 && r.size.height < 1) {
        for (k = 0; k < 4; k++) {
            UIView *h = [_mask viewWithTag:91 + k];
            if (h) h.hidden = YES;
        }
        return;
    }

    r = [self pickScreenRect:r];   /* 画面缩放/平移后，角要贴在映射后的框上 */
    cs[0] = CGPointMake(CGRectGetMinX(r), CGRectGetMinY(r));
    cs[1] = CGPointMake(CGRectGetMaxX(r), CGRectGetMinY(r));
    cs[2] = CGPointMake(CGRectGetMinX(r), CGRectGetMaxY(r));
    cs[3] = CGPointMake(CGRectGetMaxX(r), CGRectGetMaxY(r));

    for (k = 0; k < 4; k++) {
        UIView *h = [_mask viewWithTag:91 + k];

        if (!h) continue;
        h.hidden = NO;
        h.center = cs[k];
    }
}

#pragma mark 搜索区域微调

- (void)beginAdjustRect:(CGRect)r
{
    CGRect sb = ACScreenBounds();

    if (r.size.width < 3 || r.size.height < 3) {
        UILabel *h = (UILabel *)[_mask viewWithTag:999];
        if (h) h.text = @"框太小了，重新拖一个";
        return;
    }

    if (r.origin.x < 0) r.origin.x = 0;
    if (r.origin.y < 0) r.origin.y = 0;
    if (CGRectGetMaxX(r) > sb.size.width) r.origin.x = sb.size.width - r.size.width;
    if (CGRectGetMaxY(r) > sb.size.height) r.origin.y = sb.size.height - r.size.height;

    r = ACClampRectToLimit(r, gPickLimitRect, gPickHasLimit);
    _pickRect = r;
    if (_band) _band.frame = [self pickScreenRect:r];
    [self movePickCorners];

    /* 拖完先不提交：确认前可以继续重画 / 调大小 */
    if ([_mask viewWithTag:999]) {
        UILabel *h = (UILabel *)[_mask viewWithTag:999];

        h.text = @"框好了：拖角改大小，拖框外重画，点确认生效";
    }
}

- (UIButton *)padBtn:(NSString *)glyph tag:(NSInteger)tag action:(SEL)sel
{
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];

    [b setTitle:glyph forState:UIControlStateNormal];
    [b setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.92] forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:19 weight:UIFontWeightSemibold];
    b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.07];
    b.layer.cornerRadius = 12;
    b.layer.borderWidth = 1.0;
    b.layer.borderColor = [[UIColor colorWithRed:0.32 green:0.64 blue:1.00 alpha:1.0]
                            colorWithAlphaComponent:0.22].CGColor;
    b.tag = tag;
    [b addTarget:self action:sel forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (void)cancelPick:(UIButton *)b
{
    _pickRegionOnly = NO;
    _pickNewStep = nil;
    [_pickCard removeFromSuperview];
    [_pickCard removeFromSuperview];
    _pickCard = nil;
    _pickPreview = nil;
    _pickPos = nil;
    _pickShot = nil;
    _pickDone = nil;

    [self removeMask];
    _pickingRect = NO;
    _pickOpening = NO;
    gPickHasLimit = NO;
    [self restoreOverlayAfterPick];
    [self setHUD:@"已取消框选"];
}

- (void)confirmPick:(UIButton *)b
{
    CGRect r = _pickRect;
    void (^done)(CGRect) = (void (^)(CGRect))_pickDone;

    [_pickCard removeFromSuperview];
    [_pickCard removeFromSuperview];
    _pickCard = nil;
    _pickPreview = nil;
    _pickPos = nil;
    _pickShot = nil;
    _pickDone = nil;

    [self removeMask];
    _pickingRect = NO;
    _pickOpening = NO;
    gPickHasLimit = NO;
    [self restoreOverlayAfterPick];

    if (done) done(r);
}

#pragma mark 音量键快捷键

- (BOOL)prepareVolumeAudio
{
    Class ac = NSClassFromString(@"AVAudioSession");
    Class pl = NSClassFromString(@"AVAudioPlayer");
    id session;
    id<ACVolPlayerProto> p;
    NSError *err = nil;

    if (!ac || !pl) {
        dlopen("/System/Library/Frameworks/AVFoundation.framework/AVFoundation", RTLD_LAZY);
        ac = NSClassFromString(@"AVAudioSession");
        pl = NSClassFromString(@"AVAudioPlayer");
    }
    if (!ac || !pl) return NO;

    session = ((id (*)(id, SEL))objc_msgSend)((id)ac, sel_registerName("sharedInstance"));
    if (!session) return NO;

    ((BOOL (*)(id, SEL, id, NSError **))objc_msgSend)(session,
        sel_registerName("setCategory:error:"), @"AVAudioSessionCategoryAmbient", &err);
    ((BOOL (*)(id, SEL, BOOL, NSError **))objc_msgSend)(session,
        sel_registerName("setActive:error:"), YES, &err);

    if (_volPlayer) return YES;

    p = (id<ACVolPlayerProto>)[pl alloc];
    p = [p initWithData:ACSilentWAV() error:&err];
    if (!p) return YES;

    [p setNumberOfLoops:-1];
    [p setVolume:0.0f];
    [p prepareToPlay];
    ACPlayerVoid(p, @"play");
    _volPlayer = (id)p;
    return YES;
}

- (void)teardownVolumeAudio
{
    if (!_volPlayer) return;

    ACPlayerVoid(_volPlayer, @"stop");
    _volPlayer = nil;
}

- (UISlider *)ensureVolumeSlider
{
    Class mv;

    if (!_volView) {
        mv = NSClassFromString(@"MPVolumeView");
        if (!mv) {
            dlopen("/System/Library/Frameworks/MediaPlayer.framework/MediaPlayer", RTLD_LAZY);
            mv = NSClassFromString(@"MPVolumeView");
        }
        if (!mv) return nil;

        _volView = [[mv alloc] initWithFrame:CGRectMake(-320, -320, 40, 40)];
        ((UIView *)_volView).alpha = 0.01;
        [(UIView *)_volView setUserInteractionEnabled:NO];
        [self.window addSubview:(UIView *)_volView];
    }
    return [self acVolumeSliderIn:(UIView *)_volView];
}

- (BOOL)installSystemVolumeObserver
{
    Class cls = NSClassFromString(@"AVSystemController");
    id ctl = nil;

    [[NSNotificationCenter defaultCenter] removeObserver:self
                                                    name:@"AVSystemController_SystemVolumeDidChangeNotification"
                                                  object:nil];

    if (!cls) {
        dlopen("/System/Library/PrivateFrameworks/MediaToolbox.framework/MediaToolbox", RTLD_LAZY);
        dlopen("/System/Library/PrivateFrameworks/AVFCore.framework/AVFCore", RTLD_LAZY);
        dlopen("/System/Library/PrivateFrameworks/Celestial.framework/Celestial", RTLD_LAZY);
        cls = NSClassFromString(@"AVSystemController");
    }
    if (!cls) return NO;

    ctl = ((id (*)(id, SEL))objc_msgSend)((id)cls, sel_registerName("sharedAVSystemController"));
    if (!ctl) return NO;

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(onSystemVolumeChanged:)
                                                 name:@"AVSystemController_SystemVolumeDidChangeNotification"
                                               object:nil];
    return YES;
}

- (void)removeSystemVolumeObserver
{
    [[NSNotificationCenter defaultCenter] removeObserver:self
                                                    name:@"AVSystemController_SystemVolumeDidChangeNotification"
                                                  object:nil];
}

- (void)onSystemVolumeChanged:(NSNotification *)n
{
    NSDictionary *ui = [n userInfo];
    NSString *reason;
    NSNumber *vol;
    CGFloat v;

    if (![self volKeysOn]) return;
    if (_volSelfSet) return;

    reason = [ui objectForKey:@"AVSystemController_AudioVolumeChangeReasonNotificationParameter"];

    if ([reason isKindOfClass:[NSString class]] &&
        ![reason isEqualToString:@"ExplicitVolumeChange"]) {
        return;
    }

    vol = [ui objectForKey:@"AVSystemController_AudioVolumeNotificationParameter"];
    if (![vol isKindOfClass:[NSNumber class]]) return;

    v = vol.floatValue;

    if (v > _volLast + 0.001) {
        _volLast = v;
        dispatch_async(dispatch_get_main_queue(), ^{ [self onVolumeKey:YES]; });
    } else if (v < _volLast - 0.001) {
        _volLast = v;
        dispatch_async(dispatch_get_main_queue(), ^{ [self onVolumeKey:NO]; });
    } else {
        _volLast = v;
    }
}

- (void)volPoll
{
    CGFloat v;

    if (!_volSession) return;

    @try { v = [[_volSession valueForKey:@"outputVolume"] floatValue]; }
    @catch (NSException *e) { return; }

    if (_volSelfSet) {
        _volLast = v;
        return;
    }

    /* 兜底轮询：有些机器 KVO / 通知收不到（宿主 App 抢了音频会话），靠这条也能抓到 */
    if (v > _volLast + 0.02) {
        _volLast = v;
        [self onVolumeKey:YES];
        [self normalizeSystemVolume:v];
    } else if (v < _volLast - 0.02) {
        _volLast = v;
        [self onVolumeKey:NO];
        [self normalizeSystemVolume:v];
    }

    _volArmTick++;
    if (_volArmTick % 40 == 0) [self rearmVolumeAudio];
}

- (void)rearmVolumeAudio
{
    NSError *err = nil;
    id<ACVolPlayerProto> p = (id<ACVolPlayerProto>)_volPlayer;

    if (!_volSession) return;

    @try {
        ((BOOL (*)(id, SEL, BOOL, NSError **))objc_msgSend)(_volSession,
            sel_registerName("setActive:error:"), YES, &err);
    } @catch (NSException *e) { }

    if (p) {
        BOOL playing = NO;

        @try { playing = [p isPlaying]; } @catch (NSException *e) { playing = NO; }
        if (!playing) ACPlayerVoid(p, @"play");
    }
}

- (BOOL)volKeysOn
{
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"AC_vol_keys"];
}

- (void)volumeKeys:(BOOL)on
{
    id session = nil;
    Class cls;

    if (on) {
        if (_volSession) {
            /* 已经开着但定时器没了（比如中途被系统回收），补上再重新激活音频会话 */
            if (!_volTimer) {
                _volArmTick = 0;
                _volTimer = [NSTimer scheduledTimerWithTimeInterval:0.12
                                                              target:self
                                                            selector:@selector(volPoll)
                                                            userInfo:nil
                                                             repeats:YES];
            }
            [self rearmVolumeAudio];
            return;
        }

        cls = NSClassFromString(@"AVAudioSession");
        if (!cls) {
            dlopen("/System/Library/Frameworks/AVFoundation.framework/AVFoundation", RTLD_LAZY);
            cls = NSClassFromString(@"AVAudioSession");
        }
        if (!cls) {
            NSLog(@"[AutoClicker] 没有 AVAudioSession，快捷键不可用");
            return;
        }

        session = ((id (*)(id, SEL))objc_msgSend)((id)cls, sel_registerName("sharedInstance"));
        if (!session) return;

        _volSession = session;
        _volLast = [[session valueForKey:@"outputVolume"] floatValue];
        [session addObserver:self forKeyPath:@"outputVolume"
                     options:NSKeyValueObservingOptionNew context:NULL];

        [self prepareVolumeAudio];

        [self installSystemVolumeObserver];

        if (_volTimer) {
            [_volTimer invalidate];
            _volTimer = nil;
        }
        _volArmTick = 0;
        _volTimer = [NSTimer scheduledTimerWithTimeInterval:0.12
                                                      target:self
                                                    selector:@selector(volPoll)
                                                    userInfo:nil
                                                     repeats:YES];

        if (_volLast >= 0.985 || _volLast <= 0.015) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                [self normalizeSystemVolume:self->_volLast];
            });
        }

        NSLog(@"[AutoClicker] 音量键快捷键已开启");
    } else if (_volSession) {
        if (_volTimer) {
            [_volTimer invalidate];
            _volTimer = nil;
        }
        [self removeSystemVolumeObserver];
        [self teardownVolumeAudio];
        @try {
            [_volSession removeObserver:self forKeyPath:@"outputVolume"];
        } @catch (NSException *e) {
        }
        _volSession = nil;
        if (_volView) {
            [(UIView *)_volView removeFromSuperview];
            _volView = nil;
        }
        NSLog(@"[AutoClicker] 音量键快捷键已关闭");
    }
}

- (void)setVolumeKeys:(BOOL)on
{
    [[NSUserDefaults standardUserDefaults] setBool:on forKey:@"AC_vol_keys"];
    [[NSUserDefaults standardUserDefaults] synchronize];

    [self volumeKeys:on];
    [self setHUD:(on ? @"快捷键已开启：音量+ 运行，音量− 停止"
                     : @"快捷键已关闭")];
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object
                        change:(NSDictionary *)change context:(void *)context
{
    CGFloat v;

    if (![keyPath isEqualToString:@"outputVolume"]) {
        [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
        return;
    }

    v = [[object valueForKey:@"outputVolume"] floatValue];

    if (_volSelfSet) {
        _volLast = v;
        return;
    }

    if (v > _volLast + 0.001) {
        _volLast = v;
        dispatch_async(dispatch_get_main_queue(), ^{ [self onVolumeKey:YES]; });
    } else if (v < _volLast - 0.001) {
        _volLast = v;
        dispatch_async(dispatch_get_main_queue(), ^{ [self onVolumeKey:NO]; });
    }

    [self normalizeSystemVolume:v];
}

- (UISlider *)acVolumeSliderIn:(UIView *)v
{
    if ([v isKindOfClass:[UISlider class]]) return (UISlider *)v;

    for (UIView *sv in v.subviews) {
        UISlider *r = [self acVolumeSliderIn:sv];

        if (r) return r;
    }
    return nil;
}

- (void)normalizeSystemVolume:(CGFloat)v
{
    UISlider *sl;

    if (v < 0.985 && v > 0.015) return;

    _volSelfSet = YES;

    if (!ACSetSystemVolume(0.5)) {
        sl = [self ensureVolumeSlider];
        if (!sl) {
            _volSelfSet = NO;
            return;
        }
        [sl setValue:0.5 animated:NO];
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.30 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        self->_volSelfSet = NO;
        if (self->_volSession) {
            self->_volLast = [[self->_volSession valueForKey:@"outputVolume"] floatValue];
        }
    });
}

- (void)onVolumeKey:(BOOL)up
{
    if (![self volKeysOn]) return;

    /* 只有「开始」需要面板/编辑器让路，停止随时都能用，否则脚本会停不下来 */
    if (up) {
        if (_pickingRect || _mask) {
            [self setHUD:@"先关掉当前编辑窗口"];
            return;
        }
        {
            UIView *root = self.window.rootViewController.view;

            for (UIView *sv in root.subviews) {
                if (sv.tag == 7777 || sv.tag == 8888) {
                    [self setHUD:@"先关掉当前编辑窗口"];
                    return;
                }
            }
        }
    }

    if (up) {
        if (gRunning) {
            [self setHUD:@"音量+：已经在运行了"];
            return;
        }
        [self onRun];
    } else {
        if (!gRunning) {
            [self setHUD:@"音量−：当前没有在运行"];
            return;
        }
        [self stopIfRunning];
    }
}

#pragma mark 运行

- (void)stopIfRunning
{
    if (gRunning) {
        gRunning = NO;
        [self updateRunBtn];
        [self setHUD:@"已停止"];
        [self showBadge:@""];
    }
}

- (void)onRun
{
    if (gRunning) {
        [self stopIfRunning];
        return;
    }
    if (!gScript || gScript.count == 0) {
        [self setHUD:@"脚本是空的，先加动作"];
        return;
    }

    gRunning = YES;
    ACAttachTouchWatchAll();
    [self updateRunBtn];
    [self setHUD:@"运行中，循环执行"];

    _panelOpen = NO;
    _panel.hidden = YES;
    [self closeSheets];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        while (gRunning) {
            CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();

            if (!ACExecSteps(gScript, 0)) break;

            {
                CFAbsoluteTime dt = CFAbsoluteTimeGetCurrent() - t0;

                if (dt < 0.03) usleep((useconds_t)((0.03 - dt) * 1000000.0));
            }
        }
        gRunning = NO;
        dispatch_async(dispatch_get_main_queue(), ^{
            [self updateRunBtn];
            [self setHUD:@"已停止"];
            [self showBadge:@""];
        });
    });
}

@end

#pragma mark - 卡密验证（幺幺零网络验证 v2.1）

static NSString *ACAuthAppKey(void) { return @"40d235d0ec052e3faa4d49ab9b5520f8"; }
static NSString *ACAuthAppSecret(void) { return @"6a3cef9999283c72daa636ea5469a2fba7e22e5cbbd693e71f56d29579a3e31c"; }
static NSString *ACAuthBase(void) { return @"https://yz.1108.top/api"; }
static NSString *ACShopURL(void) { return @"https://110.poyyy.com/shop/1190/696"; }
static NSString *ACContactURL(void) { return @"https://qm.qq.com/q/oz1a8J2CwE"; }
static NSString *ACAuthVer(void) { return @"1.1"; }

static NSString *ACAuthSHA256(NSString *raw)
{
    unsigned char d[CC_SHA256_DIGEST_LENGTH];
    char hex[CC_SHA256_DIGEST_LENGTH * 2 + 1];
    const char *p = [raw UTF8String];
    int i;

    if (!p) return @"";

    CC_SHA256(p, (CC_LONG)strlen(p), d);
    for (i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) {
        sprintf(hex + i * 2, "%02x", d[i]);
    }
    hex[CC_SHA256_DIGEST_LENGTH * 2] = 0;

    return [NSString stringWithUTF8String:hex];
}

static NSString *ACAuthNonce(void)
{
    return [NSString stringWithFormat:@"%08x%08x", arc4random(), arc4random()];
}

static NSString *ACAuthDeviceID(void)
{
    NSString *idfv = nil;
    char model[64] = {0};
    size_t sz = sizeof(model);

    @try {
        idfv = [[[UIDevice currentDevice] identifierForVendor] UUIDString];
    } @catch (NSException *e) {}

    if (sysctlbyname("hw.machine", model, &sz, NULL, 0) != 0) {
        strlcpy(model, "iPhone", sizeof(model));
    }
    if (!idfv.length) idfv = @"nodevice";

    return [NSString stringWithFormat:@"%@|%s", idfv, model];
}

@interface ACAuth : NSObject
@property (nonatomic, copy) void (^onPass)(void);
@property (nonatomic, copy) void (^onRevoke)(NSString *why);
+ (instancetype)shared;
- (void)begin;
- (void)showGateWithTip:(NSString *)tip;
@end

@implementation ACAuth {
    UIView        *_mask;
    NSTimer       *_keepFront;
    UITextField   *_field;
    UILabel       *_tip;
    UIButton      *_goBtn;
    NSString      *_cardCode;
    NSString      *_buyLink;
    NSString      *_contactLink;
    NSTimer       *_replyTimer;
    BOOL           _gotReply;
    NSTimer       *_hb;
    BOOL           _passed;
    BOOL           _busy;
}

+ (instancetype)shared
{
    static ACAuth *s = nil;
    static dispatch_once_t once;

    dispatch_once(&once, ^{ s = [[ACAuth alloc] init]; });
    return s;
}

- (void)post:(NSString *)path body:(NSDictionary *)body
        done:(void (^)(NSDictionary *json, NSError *err))done
{
    NSURL *url = [NSURL URLWithString:[ACAuthBase() stringByAppendingString:path]];
    NSMutableURLRequest *req;
    NSData *data;
    NSURLSessionDataTask *task;

    if (!url) {
        if (done) done(nil, [NSError errorWithDomain:@"ac" code:-1 userInfo:nil]);
        return;
    }

    req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    req.timeoutInterval = 10.0;
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [req setValue:@"application/json" forHTTPHeaderField:@"Accept"];

    data = [NSJSONSerialization dataWithJSONObject:body options:0 error:NULL];
    req.HTTPBody = data;

    task = [[NSURLSession sharedSession]
            dataTaskWithRequest:req
              completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        NSDictionary *json = nil;

        if (d.length) {
            id obj = [NSJSONSerialization JSONObjectWithData:d options:0 error:NULL];

            if ([obj isKindOfClass:[NSDictionary class]]) json = obj;
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            _gotReply = YES;
            [_replyTimer invalidate];
            _replyTimer = nil;

            if (done) done(json, e);
        });
    }];
    [task resume];
}

- (NSMutableDictionary *)authBody
{
    NSString *ts = [NSString stringWithFormat:@"%ld",
                    (long)[[NSDate date] timeIntervalSince1970]];
    NSString *nonce = ACAuthNonce();
    NSString *raw = [NSString stringWithFormat:@"%@%@%@%@",
                     ACAuthAppKey(), ACAuthAppSecret(), ts, nonce];

    return [@{
        @"app_key":   ACAuthAppKey(),
        @"timestamp": ts,
        @"nonce":     nonce,
        @"sign":      ACAuthSHA256(raw),
        @"platform":  @"ios",
        @"device_id": ACAuthDeviceID()
    } mutableCopy];
}

- (BOOL)verifyResponse:(NSDictionary *)json
{
    id sign = json[@"sign"];
    NSDictionary *data = json[@"data"];
    NSString *status = @"";
    NSString *exp = @"";
    NSString *raw;

    if (![sign isKindOfClass:[NSString class]] || [(NSString *)sign length] < 16) return NO;

    if ([data isKindOfClass:[NSDictionary class]]) {
        id st = data[@"status"];
        id et = data[@"expire_time"];

        if ([st isKindOfClass:[NSString class]]) status = st;
        if ([et isKindOfClass:[NSString class]]) exp = et;
    }

    raw = [NSString stringWithFormat:@"%@%@%@%@",
           [NSString stringWithFormat:@"%@", json[@"code"]],
           status, exp,
           [ACAuthAppSecret() stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]]];

    return [[(NSString *)sign lowercaseString] isEqualToString:ACAuthSHA256(raw)];
}

- (void)doInit
{
    NSMutableDictionary *b = [self authBody];

    if (_cardCode.length) b[@"card_code"] = _cardCode;
    b[@"current_version"] = ACAuthVer();
    b[@"is_auto"] = @YES;

    [self armReplyWatchdog:@"服务器没响应，检查网络后点「激活」重试"];

    [self post:@"/init" body:b done:^(NSDictionary *j, NSError *e) {
        NSDictionary *d;
        NSString *st;
        NSString *msg;

        if (e || !j) {
            if ([self offlinePassIfValid]) return;

            [self tip:@"连不上验证服务器，检查网络后重试"];
            return;
        }
        if ([j[@"code"] integerValue] != 0) {
            msg = j[@"msg"];
            [self tip:([msg isKindOfClass:[NSString class]] ? msg : @"验证失败")];
            return;
        }
        if (![self verifyResponse:j]) {
            [self tip:@"服务器响应校验失败，已阻止进入"];
            return;
        }

        d = j[@"data"];
        if (![d isKindOfClass:[NSDictionary class]]) d = @{};

        {
            id bl = d[@"buy_link"];
            id cl = d[@"contact_link"];

            if ([bl isKindOfClass:[NSString class]] && [bl length]) _buyLink = [bl copy];
            if ([cl isKindOfClass:[NSString class]] && [cl length]) _contactLink = [cl copy];
        }

        if ([d[@"is_free"] integerValue] == 1) {
            [self passWithData:d];
            return;
        }

        st = d[@"status"];
        if ([st isKindOfClass:[NSString class]] &&
            ([st isEqualToString:@"active"] || [st isEqualToString:@"trial"])) {
            [self passWithData:d];
            return;
        }

        msg = d[@"msg"];
        if (!_cardCode.length) {
            [self tip:@"输入卡密激活后使用"];
        } else {
            [self tip:([msg isKindOfClass:[NSString class]] && [msg length])
                 ? msg : @"卡密无效或已过期，请重新输入"];
        }
    }];
}

- (void)doActivate:(NSString *)code
{
    NSMutableDictionary *b = [self authBody];

    b[@"code"] = code;

    [self post:@"/activate" body:b done:^(NSDictionary *j, NSError *e) {
        NSDictionary *d;
        NSString *msg;

        _busy = NO;

        if (e || !j) {
            [self tip:@"网络异常，激活失败"];
            return;
        }
        if ([j[@"code"] integerValue] != 0) {
            msg = j[@"msg"];
            [self tip:([msg isKindOfClass:[NSString class]] ? msg : @"激活失败")];
            return;
        }
        if (![self verifyResponse:j]) {
            [self tip:@"服务器响应校验失败，已阻止进入"];
            return;
        }

        d = j[@"data"];
        if (![d isKindOfClass:[NSDictionary class]]) d = @{};

        _cardCode = [code copy];
        [self passWithData:d];
    }];
}

- (void)passWithData:(NSDictionary *)d
{
    NSTimeInterval hb = 60.0;
    id exp = d[@"expire_time"];

    _passed = YES;
    _busy = NO;

    if (_cardCode.length) {
        NSDate *ex = nil;

        if ([exp isKindOfClass:[NSString class]] && [exp length]) {
            NSDateFormatter *f = [[NSDateFormatter alloc] init];

            f.dateFormat = @"yyyy-MM-dd HH:mm:ss";
            f.timeZone = [NSTimeZone timeZoneWithName:@"Asia/Shanghai"];
            ex = [f dateFromString:exp];
        }

        [[NSUserDefaults standardUserDefaults] setObject:_cardCode forKey:@"AC_card"];
        if (ex) {
            [[NSUserDefaults standardUserDefaults] setDouble:[ex timeIntervalSince1970]
                                                      forKey:@"AC_card_exp"];
        }
        [[NSUserDefaults standardUserDefaults] synchronize];
    }

    [self closeGate];

    if (self.onPass) self.onPass();

    if (gUI && [exp isKindOfClass:[NSString class]] && [exp length]) {
        [gUI setHUD:[NSString stringWithFormat:@"授权到 %@", exp]];
    }

    {
        id hv = d[@"heartbeat_interval"];

        if ([hv isKindOfClass:[NSNumber class]] || [hv isKindOfClass:[NSString class]]) {
            double v = [hv doubleValue];

            if (v >= 20.0) hb = v;
        }
    }
    [self startHeartbeat:hb];
}

- (void)startHeartbeat:(NSTimeInterval)sec
{
    [_hb invalidate];
    _hb = [NSTimer timerWithTimeInterval:sec
                                 repeats:YES
                                   block:^(NSTimer *t) {
        [self heartbeatOnce];
    }];
    [[NSRunLoop mainRunLoop] addTimer:_hb forMode:NSRunLoopCommonModes];
}

- (void)heartbeatOnce
{
    NSMutableDictionary *b;

    if (!_passed || !_cardCode.length) return;

    b = [self authBody];
    b[@"code"] = _cardCode;

    [self post:@"/heartbeat" body:b done:^(NSDictionary *j, NSError *e) {
        NSInteger code;
        NSString *msg;

        if (e || !j) return;

        code = [j[@"code"] integerValue];
        if (code != 1 && code != 401 && code != 403) return;

        msg = j[@"msg"];
        [self revokeWith:([msg isKindOfClass:[NSString class]] && [msg length])
                            ? msg : @"授权已失效"];
    }];
}

- (void)revokeWith:(NSString *)why
{
    _passed = NO;
    _busy = NO;
    [_hb invalidate];
    _hb = nil;

    if (self.onRevoke) self.onRevoke(why);
    [self showGateWithTip:why];
}

- (UIWindow *)hostWindow
{
    UIWindow *best = nil;

    for (UIWindow *w in [UIApplication sharedApplication].windows) {
        if (w.hidden || w.alpha < 0.05) continue;
        if (w.windowLevel > 1000.0) continue;
        if (!w.rootViewController) continue;
        if (w.isKeyWindow) return w;
        if (!best) best = w;
    }

    return best;
}

- (void)tip:(NSString *)text
{
    if (!_tip) return;
    _tip.text = text ?: @"";
}

- (void)armReplyWatchdog:(NSString *)fallback
{
    [_replyTimer invalidate];
    _gotReply = NO;

    _replyTimer = [NSTimer scheduledTimerWithTimeInterval:12.0
                                                  repeats:NO
                                                    block:^(NSTimer *t) {
        if (self->_gotReply || self->_passed) return;
        self->_busy = NO;
        [self tip:fallback];
    }];
}

- (void)buildMask
{
    UIView *card;
    UILabel *title, *sub;
    UIButton *buy, *contact, *skip;
    UITapGestureRecognizer *tap;

    _mask = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 320, 568)];
    _mask.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.36];
    _mask.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _mask.tag = 9460;

    card = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 292, 292)];
    card.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin |
                            UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
    card.center = CGPointMake(_mask.bounds.size.width / 2.0, _mask.bounds.size.height / 2.0 - 24.0);
    ACGlassify(card, 16.0);
    [_mask addSubview:card];

    title = [[UILabel alloc] initWithFrame:CGRectMake(16, 16, 260, 24)];
    title.text = @"网络验证";
    title.textAlignment = NSTextAlignmentCenter;
    title.textColor = [UIColor whiteColor];
    title.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
    [card addSubview:title];

    sub = [[UILabel alloc] initWithFrame:CGRectMake(10, 40, 272, 32)];
    sub.text = @"The Ghost鬼魂广告加速+全自动开箱简易脚本v1.0";
    sub.numberOfLines = 2;
    sub.textAlignment = NSTextAlignmentCenter;
    sub.textColor = [UIColor colorWithWhite:1.0 alpha:0.45];
    sub.font = [UIFont systemFontOfSize:11];
    [card addSubview:sub];

    _field = [[UITextField alloc] initWithFrame:CGRectMake(18, 76, 256, 38)];
    _field.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
    _field.layer.cornerRadius = 9.0;
    _field.layer.borderWidth = 1.0;
    _field.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.16].CGColor;
    _field.textColor = [UIColor whiteColor];
    _field.tintColor = [UIColor whiteColor];
    _field.font = [UIFont systemFontOfSize:13];
    _field.textAlignment = NSTextAlignmentCenter;
    _field.clearButtonMode = UITextFieldViewModeWhileEditing;
    _field.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _field.autocorrectionType = UITextAutocorrectionTypeNo;
    _field.attributedPlaceholder =
        [[NSAttributedString alloc] initWithString:@"粘贴或输入卡密"
                                        attributes:@{NSForegroundColorAttributeName:
                                                     [UIColor colorWithWhite:1.0 alpha:0.30]}];
    [card addSubview:_field];

    _tip = [[UILabel alloc] initWithFrame:CGRectMake(16, 120, 260, 40)];
    _tip.numberOfLines = 2;
    _tip.textAlignment = NSTextAlignmentCenter;
    _tip.textColor = [UIColor colorWithRed:0.95 green:0.62 blue:0.35 alpha:1.0];
    _tip.font = [UIFont systemFontOfSize:11];
    _tip.text = @"正在校验…";
    [card addSubview:_tip];

    _goBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    _goBtn.frame = CGRectMake(18, 164, 256, 42);
    _goBtn.backgroundColor = [UIColor colorWithRed:0.20 green:0.55 blue:1.0 alpha:1.0];
    _goBtn.layer.cornerRadius = 10.0;
    [_goBtn setTitle:@"激 活" forState:UIControlStateNormal];
    [_goBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    _goBtn.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    [_goBtn addTarget:self action:@selector(onActivateTap:)
     forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:_goBtn];

    buy = [UIButton buttonWithType:UIButtonTypeCustom];
    buy.frame = CGRectMake(18, 214, 124, 30);
    buy.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
    buy.layer.cornerRadius = 9.0;
    [buy setTitle:@"购买卡密" forState:UIControlStateNormal];
    [buy setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.70] forState:UIControlStateNormal];
    buy.titleLabel.font = [UIFont systemFontOfSize:12];
    [buy addTarget:self action:@selector(onBuyTap:) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:buy];

    contact = [UIButton buttonWithType:UIButtonTypeCustom];
    contact.frame = CGRectMake(150, 214, 124, 30);
    contact.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
    contact.layer.cornerRadius = 9.0;
    [contact setTitle:@"联系作者" forState:UIControlStateNormal];
    [contact setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.70] forState:UIControlStateNormal];
    contact.titleLabel.font = [UIFont systemFontOfSize:12];
    [contact addTarget:self action:@selector(onContactTap:)
      forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:contact];

    skip = [UIButton buttonWithType:UIButtonTypeCustom];
    skip.frame = CGRectMake(18, 250, 256, 30);
    skip.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.04];
    skip.layer.cornerRadius = 9.0;
    [skip setTitle:@"暂不使用" forState:UIControlStateNormal];
    [skip setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.40] forState:UIControlStateNormal];
    skip.titleLabel.font = [UIFont systemFontOfSize:12];
    [skip addTarget:self action:@selector(onSkipTap:) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:skip];

    tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(onGateBgTap:)];
    [_mask addGestureRecognizer:tap];
}

- (void)ensureMask
{
    UIWindow *hw = [self hostWindow];

    if (!hw) return;
    if (!_mask) [self buildMask];

    if (_mask.superview != hw) {
        _mask.frame = hw.bounds;
        [hw addSubview:_mask];
    }
    [hw bringSubviewToFront:_mask];
}

- (void)showGateWithTip:(NSString *)text
{
    if (!_mask) [self buildMask];

    [self tip:text];
    [self ensureMask];

    if (!_keepFront) {
        _keepFront = [NSTimer timerWithTimeInterval:0.7
                                             repeats:YES
                                               block:^(NSTimer *t) {
            if (self->_passed || !self->_mask) { [t invalidate]; return; }
            [self ensureMask];
        }];
        [[NSRunLoop mainRunLoop] addTimer:_keepFront forMode:NSRunLoopCommonModes];
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (self->_field && !self->_passed) [self->_field becomeFirstResponder];
    });
}

- (BOOL)offlinePassIfValid
{
    double exp = [[NSUserDefaults standardUserDefaults] doubleForKey:@"AC_card_exp"];

    if (!_cardCode.length || exp <= [[NSDate date] timeIntervalSince1970]) return NO;

    _passed = YES;
    _busy = NO;

    [self closeGate];

    if (self.onPass) self.onPass();
    if (gUI) [gUI setHUD:@"离线模式：本地卡密未过期"];

    [self startHeartbeat:60.0];

    return YES;
}

- (void)closeGate
{
    [_field resignFirstResponder];

    [_keepFront invalidate];
    _keepFront = nil;

    [_mask removeFromSuperview];
    _mask = nil;
    _field = nil;
    _tip = nil;
    _goBtn = nil;
}

- (void)onGateBgTap:(UITapGestureRecognizer *)g
{
    [_field resignFirstResponder];
}

- (void)onActivateTap:(UIButton *)b
{
    NSString *code;

    if (_busy) return;

    [_field resignFirstResponder];

    code = [_field.text stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!code.length) {
        [self tip:@"先把卡密填进去"];
        return;
    }

    _busy = YES;
    [self tip:@"正在验证…"];
    [self doActivate:code];
}

- (void)onBuyTap:(UIButton *)b
{
    NSURL *u = [NSURL URLWithString:ACShopURL()];

    if (u) [[UIApplication sharedApplication] openURL:u options:@{} completionHandler:nil];
}

- (void)onContactTap:(UIButton *)b
{
    NSURL *u = [NSURL URLWithString:ACContactURL()];

    if (u) [[UIApplication sharedApplication] openURL:u options:@{} completionHandler:nil];
}

- (void)onSkipTap:(UIButton *)b
{
    _passed = YES;
    [self closeGate];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        exit(0);
    });
}

- (void)begin
{
    NSString *saved = [[NSUserDefaults standardUserDefaults] stringForKey:@"AC_card"];

    _cardCode = [saved copy];
    _passed = NO;
    _busy = NO;

    [self showGateWithTip:(_cardCode.length ? @"正在校验已保存的卡密…"
                                           : @"首次使用请输入卡密激活")];

    if (_cardCode.length && _field) _field.text = _cardCode;

    [self doInit];
}

@end

#pragma mark - 入口

static void ACBootOverlay(void)
{
    static int tries = 0;
    ACManager *m = [ACManager shared];

    [m setup];

    if (m.window) {
        m.window.hidden = NO;
        [m raiseOverlay];
        return;
    }

    if (tries++ < 6) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            ACBootOverlay();
        });
    }
}

__attribute__((constructor))
static void AutoClickerInit(void)
{

    ptrace(PT_DENY_ATTACH, 0, 0, 0);

    {
        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];

        gMusicSrc = [ud integerForKey:@"AC_music_src"];
        if (gMusicSrc < 0 || gMusicSrc > 1) gMusicSrc = 0;
        ACNESync();
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        ACAuth *a = [ACAuth shared];

        a.onPass = ^{
            ACBootOverlay();
        };
        a.onRevoke = ^(NSString *why) {
            [[ACManager shared] lockDown];
        };

        [a begin];
    });
}
