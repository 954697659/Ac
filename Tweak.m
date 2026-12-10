//
//  Tweak.m
//  AutoClicker —— 免越狱「识图 / 点击 / 提示」脚本式连点器
//
//  动作模型：
//    识图   绑定一张模板图 + 阈值，命中后可选自动点击图像中心；
//           自带「成功分支」与「失败分支」，两条分支里可以继续挂
//           点击 / 提示 / 识图，可无限嵌套。
//    点击   固定屏幕坐标，可设按下时长与连点次数。
//    提示   屏幕顶部显示一行文字，不暂停脚本。
//
//  执行：主流程顺序执行，识图按结果走对应分支，走完继续往下；
//        整条脚本跑完自动从头循环，直到手动停止。
//

#import <UIKit/UIKit.h>
#import <Vision/Vision.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <unistd.h>
#import <stdlib.h>
#import <math.h>
#import <string.h>

/* iOS SDK 里没有 <sys/ptrace.h>，反调试要用到的 ptrace 和 PT_DENY_ATTACH 自己声明 */
#ifndef PT_DENY_ATTACH
#define PT_DENY_ATTACH 31
#endif
extern int ptrace(int _request, int _pid, void *_addr, int _data);

/* 正式包（build.sh 里带 -DAC_RELEASE）不打日志：
   日志里会带类名、动作流程和文件路径，别人接 console 就能顺出来 */
#ifdef AC_RELEASE
#define NSLog(...) do {} while (0)
#endif

#import "Matcher.h"

#pragma mark - 悬浮球图标（内嵌 168x168 PNG，base64）

static const char kBallIconB64[] = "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";

static UIImage *ACBallIcon(void)
{
    static UIImage *img = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *s = [[NSString alloc] initWithUTF8String:kBallIconB64];
        NSData *d = [[NSData alloc] initWithBase64EncodedString:s
                                                        options:NSDataBase64DecodingIgnoreUnknownCharacters];
        img = [UIImage imageWithData:d];
    });
    return img;
}

#pragma mark - 常量与全局状态

static NSString * const kACVersion     = @"1.0";
static NSString *gFindTestMsg = nil;
static BOOL gFindTestOK = NO;
static char kACRectsKey;
static const double kDefaultThreshold = 0.80;
static const int    kMaxDepth         = 10;

static BOOL            gRunning        = NO;   // 脚本是否在跑
static NSMutableArray *gScript         = nil;  // 顶层动作列表
static NSMutableArray *gEditTarget     = nil;  // 下一次「+动作」加到哪里，nil 表示主流程
static NSString       *gEditTargetName = nil;  // 目标的可读名字，用于提示
static __weak id       gUI             = nil;  // ACManager，用于回写界面文字

#pragma mark - 基础工具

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

static CGFloat ACScreenScale(void)
{
    CGFloat s = [UIScreen mainScreen].scale;
    return s > 0 ? s : 2.0;
}

#pragma mark - 换机自动换算

/* 每条动作创建时都记下了当时的屏幕点尺寸与缩放，换手机后按比例换算，
   所以不再需要用户手填「分辨率」 */
static BOOL ACManualBase(CGSize *size, CGFloat *scale)
{
    (void)size;
    (void)scale;
    return NO;
}

/* 返回这条动作「录制时」的屏幕点尺寸；拿不到就返回 root，表示不换算 */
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

/* 这条动作要把点击坐标从旧屏幕搬到当前屏幕的倍率 */
static CGPoint ACScalePointForStep(NSDictionary *step, CGPoint p)
{
    CGRect sb = [UIScreen mainScreen].bounds;
    CGSize base = ACBaseSizeForStep(step, NULL);

    if (base.width < 1.0 || base.height < 1.0) return p;
    if (fabs(base.width - sb.size.width) < 0.5 && fabs(base.height - sb.size.height) < 0.5) return p;

    return CGPointMake(p.x * sb.size.width / base.width,
                       p.y * sb.size.height / base.height);
}

/* 模板在当前屏幕上应该放大/缩小多少倍（像素级） */
static CGFloat ACTemplateScaleForStep(NSDictionary *step)
{
    CGRect sb = [UIScreen mainScreen].bounds;
    CGFloat baseScale = 3.0;
    CGSize base = ACBaseSizeForStep(step, &baseScale);
    CGFloat nowScale = ACScreenScale();
    CGFloat f;

    if (base.width < 1.0) return 1.0;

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

/* 截取目标 App 主窗口画面（不含本工具的悬浮层） */
static UIImage *ACSnapshot(void)
{
    UIWindow *key = ACKeyWindow();
    CGRect r;
    BOOL ok;
    UIImage *img;

    if (!key) return nil;
    r = key.bounds;
    if (r.size.width < 1.0 || r.size.height < 1.0) return nil;

    UIGraphicsBeginImageContextWithOptions(r.size, NO, ACScreenScale());
    ok = [key drawViewHierarchyInRect:r afterScreenUpdates:NO];
    img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return ok ? img : nil;
}

/* 截图必须在主线程调用；后台线程用这个包一层 */
static UIImage *ACSnapshotSync(void)
{
    __block UIImage *img = nil;
    if ([NSThread isMainThread]) {
        return ACSnapshot();
    }
    dispatch_sync(dispatch_get_main_queue(), ^{
        img = ACSnapshot();
    });
    return img;
}

static uint8_t *ACGrayBuffer(UIImage *img, int *outW, int *outH)
{
    CGImageRef cg;
    int w, h;
    uint8_t *buf;
    CGColorSpaceRef cs;
    CGContextRef ctx;

    if (!img) return NULL;
    cg = img.CGImage;
    if (!cg) return NULL;

    w = (int)CGImageGetWidth(cg);
    h = (int)CGImageGetHeight(cg);
    if (w <= 0 || h <= 0) return NULL;

    buf = (uint8_t *)calloc((size_t)w * (size_t)h, 1);
    if (!buf) return NULL;

    cs = CGColorSpaceCreateDeviceGray();
    ctx = CGBitmapContextCreate(buf, (size_t)w, (size_t)h, 8, (size_t)w, cs, kCGImageAlphaNone);
    if (!ctx) {
        free(buf);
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
    __weak id ui = gUI;
    if (!msg) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([ui respondsToSelector:@selector(setHUD:)]) {
            [ui performSelector:@selector(setHUD:) withObject:msg];
        }
    });
}

/* 运行期在屏幕顶部显示一行动态提示，用于监督脚本跑到哪一步 */
static void ACShowBadge(NSString *text)
{
    __weak id ui = gUI;
    if (!text) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([ui respondsToSelector:@selector(showBadge:)]) {
            [ui performSelector:@selector(showBadge:) withObject:text];
        }
    });
}

/* 显示提示并指定停留时长（秒，<=0 表示一直显示），不阻塞脚本 */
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

/* 时长文案 */
static NSString *ACDurText(double d)
{
    if (d <= 0) return @"常显";
    if (d == (double)(long)d) return [NSString stringWithFormat:@"%ld 秒", (long)d];
    return [NSString stringWithFormat:@"%.1f 秒", d];
}

#pragma mark - 点击注入（免越狱可行通道）

/* 依次尝试：
   1) 命中视图或祖先里有 UIControl（按钮/开关/滑块）→ 直接派发 action
   2) 合成触摸直接投递给命中视图
   3) 再往父视图投一次
   返回一句诊断，便于排查。 */
static NSString *ACInjectTapAt(CGPoint p, int holdMs)
{
    UIWindow *win = ACKeyWindow();
    UIView *hit;
    UIView *v;
    UIControl *ctrl = nil;
    UITouch *t;
    UIEvent *ev;
    NSSet *tset;
    NSValue *loc;
    BOOL located = NO;
    NSMutableString *diag;

    if (!win) return @"无窗口";

    hit = [win hitTest:p withEvent:nil];
    if (!hit) return @"未命中视图";

    diag = [NSMutableString stringWithFormat:@"%@", NSStringFromClass([hit class])];

    for (v = hit; v; v = v.superview) {
        if ([v isKindOfClass:[UIControl class]]) {
            ctrl = (UIControl *)v;
            break;
        }
    }
    if (ctrl) {
        @try {
            [ctrl sendActionsForControlEvents:UIControlEventTouchDown];
            if (holdMs > 0) usleep((useconds_t)holdMs * 1000);
            [ctrl sendActionsForControlEvents:UIControlEventTouchUpInside];
        } @catch (NSException *e) { }
        [diag appendFormat:@" → 已派发 %@", NSStringFromClass([ctrl class])];
        return diag;
    }

    loc = [NSValue valueWithCGPoint:p];
    t = [[UITouch alloc] init];
    ACSetKey(t, @"window", win);
    ACSetKey(t, @"view", hit);
    if (ACSetKey(t, @"locationInWindow", loc)) located = YES;
    if (ACSetKey(t, @"previousLocationInWindow", loc)) located = YES;
    if (!located && ACSetKey(t, @"location", loc)) located = YES;
    ACSetKey(t, @"tapCount", @(1));
    ACSetKey(t, @"timestamp", @([NSProcessInfo processInfo].systemUptime));
    ACSetKey(t, @"phase", @(UITouchPhaseBegan));

    ev = [[UIEvent alloc] init];
    tset = [NSSet setWithObject:t];
    ACSetKey(ev, @"touches", tset);
    ACSetKey(ev, @"_touches", tset);
    ACSetKey(ev, @"hitTestWindow", win);

    @try { [hit touchesBegan:tset withEvent:ev]; } @catch (NSException *e) { }

    usleep((useconds_t)(holdMs > 0 ? holdMs : 35) * 1000);

    ACSetKey(t, @"phase", @(UITouchPhaseEnded));
    @try { [hit touchesEnded:tset withEvent:ev]; } @catch (NSException *e) { }

    if (hit.superview) {
        @try {
            [hit.superview touchesBegan:tset withEvent:ev];
            [hit.superview touchesEnded:tset withEvent:ev];
        } @catch (NSException *e) { }
    }

    [diag appendFormat:@" → 投递%@", located ? @"" : @"(无坐标)"];
    return diag;
}

static void ACDoClick(CGPoint p)
{
    dispatch_async(dispatch_get_main_queue(), ^{
        (void)ACInjectTapAt(p, 30);
    });
}

/* 可中断的等待 */
static BOOL ACWait(int ms)
{
    int left = ms;
    while (left > 0) {
        int slice;
        if (!gRunning) return NO;
        slice = left > 25 ? 25 : left;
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
        d[@"regional"] = @NO;     /* NO = 全局识图，YES = 区域识图 */
        d[@"rx"] = @0;
        d[@"ry"] = @0;
        d[@"rw"] = @0;
        d[@"rh"] = @0;
        d[@"retry"]  = @(1);      /* 未找到：隔几秒重试 */
        d[@"retryCnt"] = @(0);    /* 未找到：重复几次，0 = 一直重复 */
    } else if ([type isEqualToString:@"tap"]) {
        d[@"x"] = @0;
        d[@"y"] = @0;
        d[@"note"] = @"";
        d[@"dur"] = @(30);
        d[@"times"] = @(1);
    } else if ([type isEqualToString:@"text"]) {
        d[@"text"] = @"提示";
        d[@"dur"]  = @(2.0);
    } else if ([type isEqualToString:@"wait"]) {
        d[@"dur"] = @(2.0);      /* 等待秒数，默认 2 秒 */
    }
    return d;
}

/* 记下这条动作是在什么屏幕（点尺寸 + 缩放）上录的，换机器时用来换算 */
static void ACMarkOrigin(NSMutableDictionary *step)
{
    CGRect sb = [UIScreen mainScreen].bounds;
    step[@"sw"] = @(sb.size.width);
    step[@"sh"] = @(sb.size.height);
    step[@"sscale"] = @(ACScreenScale());
}

/* 从 plist 读回来的容器全是不可变的，编辑时会崩；这里深拷贝成可变类型 */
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

    /* 双份保存：文件 + NSUserDefaults 备份，
       即使文件被杀进程写坏 / 被清理，下次打开也能把步骤找回来 */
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
        /* 文件读不到就退回备份（首次安装时两边都没有，保持空脚本） */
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

            /* 同步注入，保证多次点击之间顺序不错乱 */
            dispatch_sync(dispatch_get_main_queue(), ^{
                (void)ACInjectTapAt(p, hold);
            });

            if (k + 1 < times && !ACWait(MAX(20, hold))) return;
        }
    }
}

/* 区域识图：把整屏截图裁到搜索范围内，返回裁剪后图像并给出像素偏移。
   不满足条件（非区域模式 / 区域太小 / 越界）时原样返回并保持 outPx 全 0 */
static UIImage *ACCropForStep(UIImage *shot, NSDictionary *step, CGRect *outPx)
{
    BOOL regional = [step[@"regional"] boolValue];
    CGFloat s = ACScreenScale();
    CGRect r, px;

    if (outPx) *outPx = CGRectZero;
    if (!regional || !shot) return shot;

    r = CGRectMake([step[@"rx"] doubleValue], [step[@"ry"] doubleValue],
                   [step[@"rw"] doubleValue], [step[@"rh"] doubleValue]);
    if (r.size.width < 8 || r.size.height < 8) return shot;

    px = CGRectMake(r.origin.x * s, r.origin.y * s, r.size.width * s, r.size.height * s);
    px = CGRectIntersection(px, CGRectMake(0, 0,
                                           CGImageGetWidth(shot.CGImage),
                                           CGImageGetHeight(shot.CGImage)));
    if (px.size.width < 8 || px.size.height < 8) return shot;

    {
        CGImageRef sub = CGImageCreateWithImageInRect(shot.CGImage, px);
        UIImage *crop;

        if (!sub) return shot;
        crop = [UIImage imageWithCGImage:sub scale:shot.scale
                             orientation:shot.imageOrientation];
        CGImageRelease(sub);
        if (outPx) *outPx = px;
        return crop;
    }
}

/* 模板图缓存：识图每次循环都要读一次 PNG，长跑时会一直解码、掉帧、涨内存。
   这里按文件名缓存解码结果，最多留 24 张，超了就清空重来 */
static NSMutableDictionary *gTemplateCache = nil;
static NSLock *gTemplateLock = nil;

static NSLock *ACTemplateLock(void)
{
    static dispatch_once_t once;

    dispatch_once(&once, ^{ gTemplateLock = [[NSLock alloc] init]; });
    return gTemplateLock;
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
}

static BOOL ACExecFind(NSDictionary *step, int depth)
{
    NSString *image = step[@"image"];
    double thresh = step[@"thresh"] ? [step[@"thresh"] doubleValue] : kDefaultThreshold;
    BOOL clickAfter = step[@"click"] ? [step[@"click"] boolValue] : YES;
    double retrySec = step[@"retry"] ? [step[@"retry"] doubleValue] : 1.0;
    NSInteger retryCnt = step[@"retryCnt"] ? [step[@"retryCnt"] integerValue] : 0;
    NSInteger attempt = 0;
    BOOL hitOK = NO;

    if (retrySec < 1) retrySec = 1;
    if (retrySec > 60) retrySec = 60;
    if (retryCnt < 0) retryCnt = 0;
    if (retryCnt > 99) retryCnt = 99;

    if (![image isKindOfClass:[NSString class]] || image.length == 0) {
        ACNotify(@"识图：未绑定图片，走失败分支");
    } else {
        for (;;) {
            UIImage *shot = nil;
            UIImage *timg = nil;
            uint8_t *sbuf = NULL, *tbuf = NULL;
            int sw = 0, sh = 0, tw = 0, th = 0;
            MatchHit hits[8];
            int n = 0;
            CGRect regOff = CGRectZero;

            attempt++;
            hitOK = NO;

            shot = ACSnapshotSync();
            timg = ACTemplateCached(image);

            if (shot) {
                CGRect off = CGRectZero;
                UIImage *work = ACCropForStep(shot, step, &off);

                if (work != shot) {
                    shot = work;
                    regOff = off;
                }
            }

            if (timg) {
                CGFloat f = ACTemplateScaleForStep(step);
                if (f != 1.0) timg = ACScaleImage(timg, f);
            }

            if (shot && timg) {
                sbuf = ACGrayBuffer(shot, &sw, &sh);
                tbuf = ACGrayBuffer(timg, &tw, &th);
            }

            if (sbuf && tbuf && tw > 2 && th > 2) {
                n = MatchTemplateGray(sbuf, sw, sh, tbuf, tw, th, thresh, hits, 8);
                hitOK = (n > 0);
                if (hitOK && clickAfter) {
                    CGFloat s2 = ACScreenScale();
                    CGPoint cp = CGPointMake((regOff.origin.x + hits[0].x + tw / 2.0) / s2,
                                             (regOff.origin.y + hits[0].y + th / 2.0) / s2);
                    ACDoClick(cp);
                    ACNotify([NSString stringWithFormat:@"识图命中 %.2f → 点击 (%.0f,%.0f)",
                              hits[0].score, cp.x, cp.y]);
                } else if (hitOK) {
                    ACNotify([NSString stringWithFormat:@"识图命中 %.2f", hits[0].score]);
                } else if (attempt == 1) {
                    ACNotify([NSString stringWithFormat:@"识图未命中（阈值 %.2f）", thresh]);
                }
            } else {
                ACNotify(@"识图：截图或模板读取失败");
            }

            if (sbuf) free(sbuf);
            if (tbuf) free(tbuf);

            if (hitOK) break;
            if (!gRunning) return NO;
            /* 重复次数 0 = 不重复；N = 未找到时最多再重复 N 次 */
            if (attempt > retryCnt) break;

            ACNotify([NSString stringWithFormat:@"识图未命中 → %@后重试（第 %ld 次）",
                      ACDurText(retrySec), (long)attempt]);
            if (!ACWait((int)(retrySec * 1000.0))) return NO;
        }
    }

    if (depth >= kMaxDepth) return gRunning;

    if (hitOK) {
        return ACExecSteps(step[@"ok"], depth + 1);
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
            } else if ([type isEqualToString:@"find"]) {
                if (!ACExecFind(step, depth)) return NO;
            } else if ([type isEqualToString:@"wait"]) {
                double sec = step[@"dur"] ? [step[@"dur"] doubleValue] : 2.0;

                if (sec < 1) sec = 1;
                if (sec > 999) sec = 999;
                ACNotify([NSString stringWithFormat:@"等待 %.0f 秒", sec]);
                if (!ACWait((int)(sec * 1000.0))) return NO;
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
                /* 单步异常就地吞掉，防止一条坏数据让整个 App 崩掉 */
                ACNotify(@"这一步出错，已跳过");
            }
        }
    }
    return gRunning;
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
    ACPassView *v = [[ACPassView alloc] initWithFrame:[UIScreen mainScreen].bounds];
    v.backgroundColor = [UIColor clearColor];
    self.view = v;
}
@end

/* 默认 NO：悬浮窗不能成为 key window。编辑文字时临时置 YES，否则键盘不会弹出 */
static BOOL gAllowWindowKey = NO;

/* 测一次识图时会临时把悬浮窗 alpha 置 0，这时看门狗不要抢着恢复 */
static BOOL gOverlayMuted = NO;
static NSTimer *gTapNudgeTimer = nil;
static NSTimer *gPickNudgeTimer = nil;
static UIBackgroundTaskIdentifier gACBGTask = 0;
static BOOL gACBGTaskValid = NO;
static NSInteger gACBGRenew = 0;

/* 打赏收款码，下载成功后存这里，打开微信时复制到剪贴板 / 存相册 */
static UIImage *gRewardQR = nil;
static NSTimer *gTopWatchdogTimer = nil;
static BOOL gBlockBrowserJump = NO;

/* 广告加速跳过 */
static BOOL gAdAccel = YES;
static CFAbsoluteTime gAdWindowUntil = 0;   /* 广告窗口内才提速，不误伤正常视频 */
static NSInteger gAdSkipped = 0;
static NSInteger gAdBoosted = 0;
static IMP gOrigSetRate = NULL;
static IMP gOrigTimerSched = NULL;
static IMP gOrigTimerMake = NULL;
static id gAdEndToken = nil;          /* 激励视频播完的通知监听 */
static CFAbsoluteTime gURLBypassUntil = 0;   /* 这个时间点之前的跳转放行（自己要用的一次） */
static IMP gOrigOpenURL = NULL;
static IMP gOrigOpenURL3 = NULL;
static IMP gOrigCanOpenURL = NULL;

/* 打赏收款码图片地址，换码只改这里 */
static NSString * const kACRewardQRURL = @"https://s41.ax1x.com/2026/12/10/pup9C6O.jpg";

/* 从收款码里解出来的链接（wxp:// 微信收款 / https://qr.alipay.com 支付宝） */
static NSString *gRewardQRPayload = nil;
static __weak UILabel *gRewardDbg = nil;

/* 悬浮窗层级：远高于 App 自己的弹窗 / 广告 / 键盘之外的浮层（键盘窗口约 1e7，落在它下面） */
static const CGFloat kACOverlayLevel = 9000000.0;

@interface ACPassWindow : UIWindow
@end

@implementation ACPassWindow
/* 透明悬浮窗若不穿透，会吞掉整屏触摸，目标 App 表现为「卡死」 */
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event
{
    UIView *v = [super hitTest:point withEvent:event];
    if (v == self) return nil;
    if (v == self.rootViewController.view) return nil;
    return v;
}
- (BOOL)canBecomeKeyWindow
{
    return gAllowWindowKey;
}
@end

/* 文件选择器代理：选完文件后回调，同时把 key window 还给 App */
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

#pragma mark - 主控制器

/* AVAudioPlayer 是运行时 dlopen 来的，这里只声明用到的那几个方法 */
@protocol ACVolPlayerProto <NSObject>
- (instancetype)initWithData:(NSData *)d error:(NSError **)e;
- (BOOL)prepareToPlay;
- (BOOL)play;
- (void)stop;
- (void)setNumberOfLoops:(NSInteger)n;
- (void)setVolume:(float)v;
@end

static void ACInstallAdAccel(void);
static void ACAdSweep(void);
static BOOL ACAdAccelActive(void);
static void ACStartAdSession(UIViewController *vc);
static void ACAdScanLoop(UIViewController *vc, NSInteger tick);

@interface ACManager : NSObject
@property (nonatomic, strong) UIWindow *window;
- (void)setup;
- (void)reattachOverlay;
- (void)openWeChatScan;
- (void)stopTopWatchdog;
- (void)prepareForLeave;
- (CGFloat)switchRowC:(UIView *)host y:(CGFloat)y width:(CGFloat)w
                title:(NSString *)title sub:(NSString *)sub on:(BOOL)on rowTag:(NSInteger)tag;
- (void)actionTile:(UIView *)card rect:(CGRect)f title:(NSString *)t sub:(NSString *)sub
             color:(UIColor *)c block:(void (^)(void))b;
- (void)onSwitchRow:(UIButton *)sender;
- (void)onSwitchRowToggle:(UISwitch *)sw;
- (void)resumeAfterLeave;
- (void)attachHoldRepeat:(UIButton *)b action:(SEL)sel;
- (void)holdTapBegan:(UILongPressGestureRecognizer *)g;
- (void)holdPickBegan:(UILongPressGestureRecognizer *)g;
- (void)stopHoldTimers;
- (void)restoreOverlayAfterPick;
- (UISlider *)acVolumeSliderIn:(UIView *)v;
- (void)normalizeSystemVolume:(CGFloat)v;
- (BOOL)prepareVolumeAudio;
- (void)teardownVolumeAudio;
- (UISlider *)ensureVolumeSlider;
- (BOOL)installSystemVolumeObserver;
- (void)removeSystemVolumeObserver;
- (void)onSystemVolumeChanged:(NSNotification *)n;
- (void)onAppBackground:(NSNotification *)n;
- (void)endBackgroundTaskIfNeeded;
- (void)openFirstURL:(NSArray *)urls index:(NSUInteger)i;
- (void)raiseOverlay;
- (void)setHUD:(NSString *)text;
@end

@implementation ACManager {
    UIView        *_ball;
    UIImageView   *_ballIcon;
    UIView        *_panel;
    UIView        *_panelInner;
    UIView        *_accent;
    UIView        *_bar;
    UIView        *_dock;
    UIView        *_tipDot;
    UIView        *_panelHeader;
    CGFloat        _panelScale;
    CGPoint        _dragStartCenter;
    CGFloat        _pinchStartScale;
    CGSize         _resizeStartSize;
    UIButton      *_delBtn;
    UIView        *_badge;
    UILabel       *_badgeLabel;
    NSInteger      _badgeToken;
    BOOL           _deleteMode;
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
    CGRect         _pickRect;
    CGRect         _pickRect0;
    CGPoint        _dragStart;
    CGPoint        _pickGrab;
    NSInteger      _pickMode;
    NSInteger      _pickCorner;
    BOOL           _panelOpen;
    id              _volSession;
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
    BOOL           _pickingRect;
    NSMutableDictionary *_editingStep;
}

+ (instancetype)shared
{
    static ACManager *s = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [[ACManager alloc] init]; });
    return s;
}

- (void)setup
{
    if (self.window) return;
    if (![self buildWindow]) return;

    gUI = self;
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
        /* 回前台：把悬浮窗捞回来 */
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

    /* 上次退出时面板是开着的，就恢复成开着，回来不用再点一次 */
    if ([[NSUserDefaults standardUserDefaults] boolForKey:@"AC_panel_open"] && _panel) {
        _panelOpen = YES;
        _panel.hidden = NO;
        _panel.alpha = 1.0;
        [self refreshList];
    }
    /* 拦截浏览器跳转：默认开，可在设置里关掉 */
    gBlockBrowserJump = [[NSUserDefaults standardUserDefaults] objectForKey:@"AC_block_url"]
        ? [[NSUserDefaults standardUserDefaults] boolForKey:@"AC_block_url"] : YES;
    [[NSUserDefaults standardUserDefaults] setBool:gBlockBrowserJump forKey:@"AC_block_url"];
    ACInstallURLBlock();

    /* 广告加速跳过：默认开，可在设置里关掉 */
    gAdAccel = [[NSUserDefaults standardUserDefaults] objectForKey:@"AC_ad_accel"]
        ? [[NSUserDefaults standardUserDefaults] boolForKey:@"AC_ad_accel"] : YES;
    [[NSUserDefaults standardUserDefaults] setBool:gAdAccel forKey:@"AC_ad_accel"];
    ACInstallAdAccel();

    /* 音量键常开：音量+ 开始运行，音量− 停止运行 */
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"AC_vol_keys"];
    [self volumeKeys:YES];

    /* 看门狗：每秒把悬浮窗重新顶到最上层，防止被 App 弹窗 / 广告 / 浮层盖住 */
    [self startTopWatchdog];

    NSLog(@"[AutoClicker] 已加载");
}

/* 回到前台后把悬浮窗和面板恢复出来 */
- (void)onAppReturn:(NSNotification *)n
{
    gACBGRenew = 0;
    [self endBackgroundTaskIfNeeded];
    [self startTopWatchdog];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [self reattachOverlay];

        /* 回来时把面板按上次的状态摆好，不需要再点一次小球 */
        if (self->_panelOpen && self->_panel) {
            self->_panel.hidden = NO;
            self->_panel.alpha = 1.0;
            [self refreshList];
        }

        [self raiseOverlay];
    });
}

/* 切到别的 App 时申请一段后台时间，让运行中的脚本能继续走一会儿 */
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

        /* 短暂离开（跳微信、看通知）时续一次，回来不会掉线；
           但最多续 4 次，再长就老老实实挂起，避免被系统判定违规回收 */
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

/* 跳去别的 App（微信 / 支付宝）之前先"减负"：
   注入进程没有真后台，微信一起来内存就紧张，后台的宿主 App 很容易被系统直接回收，
   表现就是回来时 App 重开、面板全没。这里把没必要的后台活动停掉、能重建的图释放掉。 */
- (void)prepareForLeave
{
    /* 1. 先要到后台时间，别在微信启动那一刻就被挂起 */
    [self onAppBackground:nil];

    /* 2. 停看门狗：后台每秒顶窗口毫无意义，又会让系统把本进程当成活跃任务优先回收 */
    [self stopTopWatchdog];

    /* 3. 收掉长按连发的定时器 */
    [self stopHoldTimers];

    /* 4. 能重建的大图先放掉（正在框选时不动，避免把框选流程弄断） */
    ACClearTemplateCache();
    if (!_pickingRect) {
        _pickShot = nil;
        _pickPreview.image = nil;
    }
    [[NSURLCache sharedURLCache] removeAllCachedResponses];

    /* 5. 面板先收起来，后台不参与渲染 */
    if (_panel) {
        _panel.hidden = YES;
    }

    /* 6. 兜底：1.5 秒后还在前台说明没跳出去（没装微信之类），把界面放回来 */
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if ([UIApplication sharedApplication].applicationState != UIApplicationStateActive) return;
        [self resumeAfterLeave];
    });
}

/* 从别的 App 回来（或跳转失败）时把界面恢复 */
- (void)resumeAfterLeave
{
    [self endBackgroundTaskIfNeeded];
    [self startTopWatchdog];

    if (_panelOpen && _panel) {
        _panel.hidden = NO;
        _panel.alpha = 1.0;
        [self refreshList];
    }
    [self raiseOverlay];
}

/* 掉后台再回来时窗口／视图可能被系统收走，这里整块重建并恢复状态 */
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

/* 把悬浮窗重新顶到最上层 */
- (void)raiseOverlay
{
    UIWindow *w = self.window;

    if (!w) return;

    if (w.windowLevel != kACOverlayLevel) w.windowLevel = kACOverlayLevel;
    if (w.hidden) w.hidden = NO;
    if (!gOverlayMuted && w.alpha < 0.99) w.alpha = 1.0;

    /* 场景万一被切走（App 换了 scene），重新挂回来 */
    if (@available(iOS 13.0, *)) {
        if (!w.windowScene) {
            for (UIScene *sc in [UIApplication sharedApplication].connectedScenes) {
                if (![sc isKindOfClass:[UIWindowScene class]]) continue;
                w.windowScene = (UIWindowScene *)sc;
                break;
            }
        }
    }
}

- (void)startTopWatchdog
{
    if (gTopWatchdogTimer) return;

    gTopWatchdogTimer = [NSTimer timerWithTimeInterval:1.0
                                               repeats:YES
                                                 block:^(NSTimer *t) {
        if (!self.window || !_ball || _ball.superview == nil) {
            [self reattachOverlay];
        } else {
            [self raiseOverlay];
        }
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
    if (!w) w = [[ACPassWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];

    w.rootViewController = [[ACRootVC alloc] init];
    w.windowLevel = kACOverlayLevel;
    w.backgroundColor = [UIColor clearColor];
    w.opaque = NO;
    w.hidden = NO;

    self.window = w;
    return YES;
}

#pragma mark 悬浮球

- (void)buildBall
{
    UIView *root = self.window.rootViewController.view;
    CGRect sb = [UIScreen mainScreen].bounds;
    UIPanGestureRecognizer *pan;
    UITapGestureRecognizer *tap;

    _ball = [[UIView alloc] initWithFrame:CGRectMake(sb.size.width - 58, sb.size.height * 0.42, 48, 48)];
    _ball.backgroundColor = [UIColor colorWithWhite:0.06 alpha:0.98];
    _ball.layer.cornerRadius = 24;
    _ball.layer.borderWidth = 1.0;
    _ball.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.16].CGColor;
    _ball.layer.shadowColor = [UIColor blackColor].CGColor;
    _ball.layer.shadowOpacity = 0.4;
    _ball.layer.shadowRadius = 9;
    _ball.layer.shadowOffset = CGSizeMake(0, 2);
    _ball.userInteractionEnabled = YES;

    _ballIcon = [[UIImageView alloc] initWithFrame:CGRectInset(_ball.bounds, 3, 3)];
    _ballIcon.image = ACBallIcon();
    _ballIcon.contentMode = UIViewContentModeScaleAspectFill;
    _ballIcon.layer.cornerRadius = 21;
    _ballIcon.layer.masksToBounds = YES;
    _ballIcon.userInteractionEnabled = NO;
    [_ball addSubview:_ballIcon];

    /* 外圈渐变环，比纯色描边更有质感 */
    {
        CAGradientLayer *ring = [CAGradientLayer layer];
        CAShapeLayer *mask = [CAShapeLayer layer];
        UIBezierPath *path = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(0.6, 0.6, 46.8, 46.8)];

        [path appendPath:[UIBezierPath bezierPathWithOvalInRect:CGRectMake(2.6, 2.6, 42.8, 42.8)]];
        mask.frame = _ball.bounds;
        mask.path = path.CGPath;
        mask.fillRule = kCAFillRuleEvenOdd;
        ring.frame = _ball.bounds;
        ring.colors = @[(id)ACCyan().CGColor, (id)ACPurple().CGColor, (id)ACGreen().CGColor];
        ring.locations = @[@0.0, @0.55, @1.0];
        ring.startPoint = CGPointMake(0.0, 0.0);
        ring.endPoint = CGPointMake(1.0, 1.0);
        ring.mask = mask;
        [_ball.layer addSublayer:ring];
    }

    pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onBallPan:)];
    [_ball addGestureRecognizer:pan];

    tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(togglePanel)];
    [_ball addGestureRecognizer:tap];

    [root addSubview:_ball];
}

- (void)onBallPan:(UIPanGestureRecognizer *)g
{
    CGPoint d = [g translationInView:self.window];
    CGRect f = _ball.frame;
    CGRect sb = [UIScreen mainScreen].bounds;

    f.origin.x += d.x;
    f.origin.y += d.y;
    if (f.origin.x < 0) f.origin.x = 0;
    if (f.origin.y < 24) f.origin.y = 24;
    if (CGRectGetMaxX(f) > sb.size.width) f.origin.x = sb.size.width - f.size.width;
    if (CGRectGetMaxY(f) > sb.size.height - 24) f.origin.y = sb.size.height - 24 - f.size.height;

    _ball.frame = f;
    [g setTranslation:CGPointZero inView:self.window];
    [self layoutPanel];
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

- (UIButton *)button:(NSString *)title action:(SEL)sel
{
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
    b.layer.cornerRadius = 9;
    [b addTarget:self action:sel forControlEvents:UIControlEventTouchUpInside];
    return b;
}

static UIColor *ACBlue(void)   { return [UIColor colorWithRed:0.29 green:0.55 blue:1.00 alpha:1.0]; }
static UIColor *ACOrange(void) { return [UIColor colorWithRed:0.97 green:0.66 blue:0.29 alpha:1.0]; }
static UIColor *ACPurple(void) { return [UIColor colorWithRed:0.60 green:0.47 blue:0.99 alpha:1.0]; }
static UIColor *ACGreen(void)  { return [UIColor colorWithRed:0.22 green:0.79 blue:0.55 alpha:1.0]; }
static UIColor *ACRedC(void)   { return [UIColor colorWithRed:0.96 green:0.36 blue:0.38 alpha:1.0]; }
static UIColor *ACCyan(void)   { return [UIColor colorWithRed:0.32 green:0.72 blue:1.00 alpha:1.0]; }

/* ---------- 拦截 App 跳浏览器 ---------- */
/* 开关打开时，把 http/https（以及 App Store、mailto）这类"往外跳"的 openURL 全部吃掉 */
static void ACAllowOpenURLFor(double sec)
{
    gURLBypassUntil = CFAbsoluteTimeGetCurrent() + sec;
}

static BOOL ACURLShouldBlock(NSURL *u)
{
    NSString *sc;

    if (!gBlockBrowserJump) return NO;
    if (CFAbsoluteTimeGetCurrent() < gURLBypassUntil) return NO;   /* 自己放行的一次 */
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

    /* 网页形式的 App Store 链接（没被上面的 https 兜住的写法） */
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

/* 拦到时给个轻提示，最多 2 秒一次，免得广告连续跳时刷屏 */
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

/* 很多 App 跳 App Store / 浏览器不走 UIApplication.openURL，
   而是走私有的 LSApplicationWorkspace，这里一并接管 */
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

/* ---- 内嵌浏览器与内嵌商店页：这是"视图"，openURL 那套拦不到，只能接管视图层 ---- */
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
    /* 广告页一律"照常出现 + 内部加速 + 盯按钮"，绝不在 0.x 秒抢关，不然奖励拿不到 */
    if (ACAdAccelActive() && ACIsAdController(vc)) {
        ACStartAdSession(vc);

        if (gOrigPresent) {
            ((void (*)(id, SEL, UIViewController *, BOOL, void (^)(void)))gOrigPresent)
                (self, _cmd, vc, NO, nil);
        }
        if (completion) completion();
        return;
    }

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

/* ---- 网页加载：App 内网页想打开 http/https 时直接丢掉请求 ---- */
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

/* ---------------- 广告加速跳过 ---------------- */
/* 思路：不碰网络、不碰 SDK 私有类，只做三件事
   ① 广告全屏控制器一 present 就立刻收掉（秒跳过）
   ② 广告窗口期内把播放器倍速拉到 8~32 倍（激励视频几秒放完）
   ③ 启动/回前台扫几遍窗口，清掉开屏广告那种独立 window */

static BOOL ACAdAccelActive(void)
{
    return gAdAccel;
}

/* 类名命中这些词就当广告。故意不用太短的 "ad"，避免误伤 Load... 这类名字 */
static BOOL ACIsAdController(id vc)
{
    static NSArray *keys = nil;
    Class c;
    NSInteger i;
    NSString *n;

    if (!vc) return NO;

    if (!keys) {
        keys = @[@"gdt", @"bunative", @"buad", @"csj", @"pangle", @"ksad", @"mobads",
                 @"wmad", @"admob", @"splash", @"interstitial", @"rewardvideo",
                 @"rewordvideo", @"fullscreenvideo", @"advert", @"adsdk", @"adviewcontroller",
                 @"adfullscreen", @"adwebview", @"adreward", @"skipad", @"adplayer"];
    }

    c = [vc class];
    for (i = 0; i < 6 && c; i++) {
        n = [NSStringFromClass(c) lowercaseString];
        if (n.length) {
            NSUInteger k;

            for (k = 0; k < keys.count; k++) {
                if ([n rangeOfString:keys[k]].location != NSNotFound) return YES;
            }
        }
        c = [c superclass];
    }
    return NO;
}

/* 广告页里如果有「领取奖励 / 确定 / 知道了」这类按钮，替用户点一下再关页面。
   走的是本项目验证过唯一可用的通道：UIControl sendActionsForControlEvents: */
static BOOL ACTryClaimReward(UIView *v, NSInteger depth)
{
    static NSArray *keys = nil;
    NSArray *subs = nil;

    if (!v || depth > 5) return NO;
    if (!keys) keys = @[@"领取奖励", @"立即领取", @"领取", @"开心收下"];

    @try {
        if ([v isKindOfClass:[UIControl class]]) {
            UIControl *c = (UIControl *)v;
            NSString *t = nil;
            NSInteger k;

            if ([v isKindOfClass:[UIButton class]]) {
                t = [(UIButton *)v titleForState:UIControlStateNormal];
                if (!t.length) t = [(UIButton *)v titleLabel].text;
            }
            if (!t.length) {
                /* 自定义控件：看它下面的 UILabel 写了什么 */
                NSArray *kids = v.subviews;
                NSUInteger j;

                for (j = 0; j < kids.count; j++) {
                    UIView *kid = kids[j];

                    if ([kid isKindOfClass:[UILabel class]]) {
                        NSString *s2 = [(UILabel *)kid text];

                        if (s2.length && s2.length <= 8) { t = s2; break; }
                    }
                }
            }

            if (t.length && t.length <= 10) {
                for (k = 0; k < (NSInteger)keys.count; k++) {
                    if ([t rangeOfString:keys[(NSUInteger)k]].location != NSNotFound) {
                        [c sendActionsForControlEvents:UIControlEventTouchUpInside];
                        return YES;
                    }
                }
            }
        }

        subs = v.subviews;
        {
            NSUInteger i;

            for (i = 0; i < subs.count; i++) {
                if (ACTryClaimReward(subs[i], depth + 1)) return YES;
            }
        }
    } @catch (NSException *e) {
        return NO;
    }
    return NO;
}

/* 在广告页里找「跳过 / 关闭」按钮并点一下：只有倒计时走完，这类按钮才会出现，
   所以点到它等于"用户看完并主动跳过"，奖励不会丢 */
static BOOL ACTrySkipAd(UIView *v, NSInteger depth)
{
    static NSArray *keys = nil;
    NSArray *subs = nil;

    if (!v || depth > 5) return NO;
    if (!keys) keys = @[@"跳过", @"关闭广告", @"跳过广告", @"关闭", @"skip", @"close"];

    @try {
        if ([v isKindOfClass:[UIControl class]]) {
            UIControl *c = (UIControl *)v;
            NSString *t = nil;
            NSInteger k;

            if ([v isKindOfClass:[UIButton class]]) {
                t = [(UIButton *)v titleForState:UIControlStateNormal];
                if (!t.length) t = [(UIButton *)v titleLabel].text;
            }
            if (!t.length) {
                NSArray *kids = v.subviews;
                NSUInteger j;

                for (j = 0; j < kids.count; j++) {
                    UIView *kid = kids[j];

                    if ([kid isKindOfClass:[UILabel class]]) {
                        NSString *s2 = [(UILabel *)kid text];

                        if (s2.length && s2.length <= 8) { t = s2; break; }
                    }
                }
            }

            if (t.length && t.length <= 12 && c.enabled && c.userInteractionEnabled && !c.hidden) {
                for (k = 0; k < (NSInteger)keys.count; k++) {
                    if ([t rangeOfString:keys[(NSUInteger)k]].location != NSNotFound) {
                        [c sendActionsForControlEvents:UIControlEventTouchUpInside];
                        return YES;
                    }
                }
            }
        }

        subs = v.subviews;
        {
            NSUInteger i;

            for (i = 0; i < subs.count; i++) {
                if (ACTrySkipAd(subs[i], depth + 1)) return YES;
            }
        }
    } @catch (NSException *e) {
        return NO;
    }
    return NO;
}

static void ACAdScanLoop(UIViewController *vc, NSInteger tick);
static void ACStartAdSession(UIViewController *vc);

/* 每 0.33 秒看一眼广告页：出现「领取」就点领取，出现「跳过」就点跳过，都没有就等下一轮 */
static void ACAdScanLoop(UIViewController *vc, NSInteger tick)
{
    UIView *root = nil;

    if (tick > 200) return;                        /* 最多盯 66 秒 */
    if (!vc) return;
    if (tick > 0 && !vc.presentingViewController) return;   /* 页面已经自己关了 */

    @autoreleasepool {
        @try { root = [vc view]; } @catch (NSException *e) { root = nil; }

        if (root) {
            if (ACTryClaimReward(root, 0)) {
                gAdSkipped++;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.4 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                    @try {
                        if (vc.presentingViewController) [vc dismissViewControllerAnimated:NO completion:nil];
                    } @catch (NSException *e) {}
                });
                return;
            }
            if (ACTrySkipAd(root, 0)) {
                gAdSkipped++;
                /* 页面没关说明这次没点动，1.2 秒后再看一轮，绝不抢关 */
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{ ACAdScanLoop(vc, tick + 1); });
                return;
            }
        }
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.33 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ ACAdScanLoop(vc, tick + 1); });
}

/* 广告页开始：加速 + 盯按钮 + 视频播完就领奖关闭 */
static void ACStartAdSession(UIViewController *vc)
{
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];

    gAdWindowUntil = CFAbsoluteTimeGetCurrent() + 120.0;

    if (gAdEndToken) {
        [nc removeObserver:gAdEndToken];
        gAdEndToken = nil;
    }

    gAdEndToken = [nc addObserverForName:@"AVPlayerItemDidPlayToEndTimeNotification"
                                  object:nil
                                   queue:[NSOperationQueue mainQueue]
                              usingBlock:^(NSNotification *note) {
        if (!gAdEndToken) return;
        [nc removeObserver:gAdEndToken];
        gAdEndToken = nil;

        /* 视频刚播完，先等 0.9 秒让 SDK 结算，再点领取、再收页面 */
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.9 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            ACTryClaimReward([vc view], 0);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.4 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                @try {
                    if (vc.presentingViewController) [vc dismissViewControllerAnimated:NO completion:nil];
                } @catch (NSException *e) {}
            });
        });
    }];

    ACAdScanLoop(vc, 0);

    /* 最后兜底：真碰上没按钮也没结束回调的，66 秒后收掉，绝不让它卡住 */
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(66.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        ACTryClaimReward([vc view], 0);
        @try {
            if (vc.presentingViewController) [vc dismissViewControllerAnimated:NO completion:nil];
        } @catch (NSException *e) {}
    });
}

/* 广告期内把 SDK 自己的倒计时定时器压到 1/8：15 秒的跳过按钮 2 秒就数完 */
static NSTimeInterval ACAdTick(NSTimeInterval ti, id target)
{
    if (!ACAdAccelActive()) return ti;
    if (CFAbsoluteTimeGetCurrent() >= gAdWindowUntil) return ti;
    if (ti <= 0.05) return ti;
    if ([target isKindOfClass:[ACManager class]]) return ti;   /* 自己的看门狗不许加速 */

    ti = ti / 5.0;
    if (ti < 0.02) ti = 0.02;
    return ti;
}

static id acTimerSched(id self, SEL _cmd, NSTimeInterval ti, id target, SEL sel, id userInfo, BOOL repeats)
{
    ti = ACAdTick(ti, target);
    if (!gOrigTimerSched) return nil;
    return ((id (*)(id, SEL, NSTimeInterval, id, SEL, id, BOOL))gOrigTimerSched)
        (self, _cmd, ti, target, sel, userInfo, repeats);
}

static id acTimerMake(id self, SEL _cmd, NSTimeInterval ti, id target, SEL sel, id userInfo, BOOL repeats)
{
    ti = ACAdTick(ti, target);
    if (!gOrigTimerMake) return nil;
    return ((id (*)(id, SEL, NSTimeInterval, id, SEL, id, BOOL))gOrigTimerMake)
        (self, _cmd, ti, target, sel, userInfo, repeats);
}

static void ACAdSweep(void)
{
    UIApplication *app;
    NSArray *wins;
    NSUInteger i;
    NSInteger n = 0;

    if (!ACAdAccelActive()) return;

    app = [UIApplication sharedApplication];
    wins = app.windows;

    for (i = 0; i < wins.count; i++) {
        UIWindow *win = wins[i];
        UIViewController *root = nil;

        @try { root = win.rootViewController; } @catch (NSException *e) { continue; }
        if (!root) continue;

        if ([root isKindOfClass:[ACRootVC class]]) continue;
        if (ACIsAdController(root)) {
            win.hidden = YES;
            n++;
        }
    }
    if (n > 0) gAdSkipped += n;
}

/* 播放器倍速：只在广告窗口内生效 */
static void acSetRate(id self, SEL _cmd, float rate)
{
    if (rate > 0.0f && ACAdAccelActive() && CFAbsoluteTimeGetCurrent() < gAdWindowUntil) {
        float r = rate * 8.0f;

        if (r > 32.0f) r = 32.0f;
        rate = r;
        gAdBoosted++;
    }
    if (gOrigSetRate) ((void (*)(id, SEL, float))gOrigSetRate)(self, _cmd, rate);
}

static void ACInstallAdAccel(void)
{
    static BOOL done = NO;
    Class p;
    Method m;

    if (done) return;
    done = YES;

    if (!NSClassFromString(@"AVPlayer")) {
        dlopen("/System/Library/Frameworks/AVFoundation.framework/AVFoundation", RTLD_LAZY);
    }

    p = NSClassFromString(@"AVPlayer");
    if (p) {
        m = class_getInstanceMethod(p, sel_registerName("setRate:"));
        if (m) {
            gOrigSetRate = method_getImplementation(m);
            method_setImplementation(m, (IMP)acSetRate);
        }
    }

    /* 广告倒计时定时器加速（只压缩广告窗口内的） */
    m = class_getClassMethod([NSTimer class], sel_registerName("scheduledTimerWithTimeInterval:target:selector:userInfo:repeats:"));
    if (m) {
        gOrigTimerSched = method_getImplementation(m);
        method_setImplementation(m, (IMP)acTimerSched);
    }

    m = class_getClassMethod([NSTimer class], sel_registerName("timerWithTimeInterval:target:selector:userInfo:repeats:"));
    if (m) {
        gOrigTimerMake = method_getImplementation(m);
        method_setImplementation(m, (IMP)acTimerMake);
    }

    /* 开屏广告：启动后扫几遍，间隔逐渐拉开，扫完就停，不留计时器 */
    {
        double plan[6] = {1.0, 2.0, 4.0, 7.0, 11.0, 16.0};
        int i;

        for (i = 0; i < 6; i++) {
            double d = plan[i];

            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(d * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ ACAdSweep(); });
        }
    }
}

/* ---------------- 音量键相关 ---------------- */

/* 一段 0.5 秒的静音 WAV（8kHz / 16bit / 单声道），循环播它能把音频会话顶成活跃状态 */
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

/* 直接改系统音量：走私有接口，不依赖 MPVolumeView，
   这样系统音量条该显示还显示（挂了 MPVolumeView 反而会被系统藏起来） */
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

/* 玻璃卡片：半透明底 + 极淡的同色渐变 + 1px 描边 */
- (UIView *)glassCard:(CGRect)f radius:(CGFloat)r tint:(UIColor *)tint
{
    UIView *v = [[UIView alloc] initWithFrame:f];

    v.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.042];
    v.layer.cornerRadius = r;
    v.layer.borderWidth = 1.0;
    v.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.07].CGColor;
    v.layer.masksToBounds = YES;

    if (tint) {
        CAGradientLayer *g = [CAGradientLayer layer];

        g.frame = CGRectMake(0, 0, f.size.width, f.size.height);
        g.colors = @[(id)[tint colorWithAlphaComponent:0.16].CGColor,
                     (id)[tint colorWithAlphaComponent:0.03].CGColor,
                     (id)[tint colorWithAlphaComponent:0.0].CGColor];
        g.locations = @[@0.0, @0.45, @1.0];
        g.startPoint = CGPointMake(0.0, 0.0);
        g.endPoint = CGPointMake(1.0, 0.95);
        [v.layer insertSublayer:g atIndex:0];
    }
    return v;
}

/* 渐变圆标 */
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
    [b setTitleColor:color forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:19 weight:UIFontWeightSemibold];
    b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.07];
    b.layer.cornerRadius = 23;
    b.layer.masksToBounds = YES;
    b.layer.borderWidth = 1.0;
    b.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.09].CGColor;

    (void)sheen;

    [b addTarget:self action:sel forControlEvents:UIControlEventTouchUpInside];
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
    CGRect sb = [UIScreen mainScreen].bounds;
    CGFloat w, h;
    UIButton *setBtn;
    UIView *grid, *shade, *closeRing;
    UILabel *title, *sub;
    UIVisualEffectView *blur;
    int i;

    w = 500;
    h = 500;

    /* 手动拖过边改尺寸就沿用上次的宽高 */
    {
        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
        double sw = [ud doubleForKey:@"AC_panel_w"];
        double sh = [ud doubleForKey:@"AC_panel_h"];

        if (sw >= 300 && sw <= 1000) w = sw;
        if (sh >= 280 && sh <= 1800) h = sh;
    }

    _panel = [[UIView alloc] initWithFrame:CGRectMake((sb.size.width - w) / 2,
                                                      (sb.size.height - h) / 2, w, h)];
    _panel.backgroundColor = [UIColor clearColor];
    _panel.layer.cornerRadius = 22;
    _panel.layer.shadowColor = [UIColor blackColor].CGColor;
    _panel.layer.shadowOpacity = 0.55;
    _panel.layer.shadowRadius = 26;
    _panel.layer.shadowOffset = CGSizeMake(0, 16);
    _panel.hidden = YES;

    _panelInner = [[UIView alloc] initWithFrame:_panel.bounds];
    _panelInner.layer.cornerRadius = 22;
    _panelInner.layer.masksToBounds = YES;
    _panelInner.layer.borderWidth = 1.0;
    _panelInner.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.12].CGColor;
    [_panel addSubview:_panelInner];

    blur = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleDark]];
    blur.frame = _panelInner.bounds;
    blur.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [_panelInner addSubview:blur];

    shade = [[UIView alloc] initWithFrame:_panelInner.bounds];
    shade.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    shade.backgroundColor = [UIColor colorWithRed:0.043 green:0.051 blue:0.063 alpha:0.72];
    shade.userInteractionEnabled = NO;
    [_panelInner addSubview:shade];

    /* 顶部彩色高光条 */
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

    _panelHeader = [[UIView alloc] initWithFrame:CGRectMake(0, 3, w, 58)];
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

    /* 左上角：圆形玻璃按钮 + 网格图标 */
    setBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    setBtn.frame = CGRectMake(13, 9, 37, 37);
    setBtn.backgroundColor = [ACCyan() colorWithAlphaComponent:0.15];
    setBtn.layer.cornerRadius = 18.5;
    setBtn.layer.borderWidth = 1.0;
    setBtn.layer.borderColor = [ACCyan() colorWithAlphaComponent:0.35].CGColor;
    [setBtn addTarget:self action:@selector(onSettings) forControlEvents:UIControlEventTouchUpInside];
    [_panelHeader addSubview:setBtn];

    {
        UIImage *ic = nil;
        NSArray *names = @[@"circle.grid.2x2.fill", @"square.grid.2x2.fill",
                           @"line.3.horizontal", @"square.grid.3x3.fill"];

        for (NSString *nm in names) {
            if (@available(iOS 13.0, *)) {
                ic = [UIImage systemImageNamed:nm];
            }
            if (ic) break;
        }

        if (ic) {
            UIImageView *iv = [[UIImageView alloc] initWithImage:
                               [ic imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate]];

            iv.tintColor = [UIColor colorWithWhite:1.0 alpha:0.95];
            iv.contentMode = UIViewContentModeScaleAspectFit;
            iv.userInteractionEnabled = NO;
            iv.frame = CGRectMake(9.5, 9.5, 18, 18);
            [setBtn addSubview:iv];
        } else {
            /* 没有 SF Symbols 时退回手绘四宫格 */
            grid = [[UIView alloc] initWithFrame:CGRectMake(10, 10, 17, 17)];
            grid.userInteractionEnabled = NO;
            [setBtn addSubview:grid];
            for (i = 0; i < 4; i++) {
                UIView *sq = [[UIView alloc] initWithFrame:
                              CGRectMake((i % 2) * 9.5, (i / 2) * 9.5, 7.5, 7.5)];
                sq.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.92];
                sq.layer.cornerRadius = 2.2;
                [grid addSubview:sq];
            }
        }
    }

    title = [self label:@"Ey苏桑连点器1.0版" size:16.5 color:[UIColor whiteColor] bold:YES];
    title.textAlignment = NSTextAlignmentCenter;
    title.tag = 9101;
    title.adjustsFontSizeToFitWidth = YES;
    title.minimumScaleFactor = 0.72;
    title.frame = CGRectMake(2, 17, w - 56, 24);
    title.attributedText = [[NSAttributedString alloc] initWithString:@"Ey苏桑连点器1.0版"
        attributes:@{NSKernAttributeName: @(0.2),
                     NSForegroundColorAttributeName: [UIColor whiteColor],
                     NSFontAttributeName: [UIFont systemFontOfSize:16.5 weight:UIFontWeightSemibold]}];
    [_panelHeader addSubview:title];

    sub = nil;   /* 副标题不要了，标题整体居中 */

    closeRing = [[UIView alloc] initWithFrame:CGRectMake(w - 44, 14, 30, 30)];
    closeRing.tag = 9103;
    closeRing.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.06];
    closeRing.layer.cornerRadius = 15;
    closeRing.userInteractionEnabled = NO;
    [_panelHeader addSubview:closeRing];

    {
        UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
        [close setTitle:@"✕" forState:UIControlStateNormal];
        [close setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.70] forState:UIControlStateNormal];
        close.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
        close.tag = 9104;
        close.frame = CGRectMake(w - 44, 14, 30, 30);
        [close addTarget:self action:@selector(togglePanel) forControlEvents:UIControlEventTouchUpInside];
        [_panelHeader addSubview:close];
    }

    _scroll = [[UIScrollView alloc] initWithFrame:CGRectMake(0, 61, w, h - 61 - 90)];
    _scroll.showsVerticalScrollIndicator = NO;
    _scroll.alwaysBounceVertical = YES;
    [_panelInner addSubview:_scroll];

    _holder = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, 1)];
    [_scroll addSubview:_holder];

    /* 底部按键条：一条半透明胶囊，里面四个渐变圆钮 */
    _bar = [[UIView alloc] initWithFrame:CGRectMake(0, h - 90, w, 90)];
    [_panelInner addSubview:_bar];

    _tipDot = [[UIView alloc] initWithFrame:CGRectMake(18, 7, 6, 6)];
    _tipDot.backgroundColor = ACCyan();
    _tipDot.layer.cornerRadius = 3;
    _tipDot.userInteractionEnabled = NO;
    [_bar addSubview:_tipDot];

    _tip = [self label:@"点「+」添加动作" size:11 color:[UIColor colorWithWhite:1.0 alpha:0.36] bold:NO];
    _tip.frame = CGRectMake(30, 2, w - 48, 16);
    _tip.numberOfLines = 2;
    [_bar addSubview:_tip];

    _dock = [[UIView alloc] initWithFrame:CGRectMake(12, 20, w - 24, 62)];
    _dock.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.055];
    _dock.layer.cornerRadius = 28;
    _dock.layer.borderWidth = 1.0;
    _dock.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.07].CGColor;
    [_bar addSubview:_dock];

    {
        UIButton *bAdd = [self roundButton:@"+" color:ACBlue() action:@selector(onAddAction)];
        UIButton *bFunc = [self roundButton:@"•••" color:ACPurple() action:@selector(onFunctions)];

        _delBtn = [self roundButton:@"−" color:ACOrange() action:@selector(onDeleteMode)];
        _runBtn = [self roundButton:@"▶" color:ACGreen() action:@selector(onRun)];
        _runBtn.titleLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
        [_runBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        _runBtn.backgroundColor = ACBlue();
        _runBtn.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.18].CGColor;

        [_dock addSubview:bAdd];
        [_dock addSubview:_delBtn];
        [_dock addSubview:bFunc];
        [_dock addSubview:_runBtn];
    }

    /* 边缘拖拽手柄：右边改宽、下边改高、右下角同时改 */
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

        _tip.text = @"点「+」添加动作 · 拖右下角可改大小";
    }

    [self.window.rootViewController.view addSubview:_panel];
    [self layoutPanel];
}

- (void)layoutPanel
{
    [self layoutPanelContent];
    [self applyPanelGeometry];
}

/* 只重排内部控件，不动缩放和位置（拖动改尺寸时用） */
- (void)layoutPanelContent
{
    CGFloat w, h;

    if (!_panel || !_dock || !_scroll) return;
    w = _panel.bounds.size.width;
    h = _panel.bounds.size.height;

    CGFloat headerH = 61.0, strip = 90.0, vstrip = 74.0;
    NSString *pos = [self dockPos];
    BOOL horiz = !([pos isEqualToString:@"left"] || [pos isEqualToString:@"right"]);
    NSArray *btns = _dock.subviews;
    NSUInteger i;

    _panelInner.frame = _panel.bounds;
    _accent.frame = CGRectMake(0, 0, w, 3);
    _panelHeader.frame = CGRectMake(0, 3, w, 58);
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

    /* 头部：标题、副标题、✕ 跟着宽度走 */
    {
        UIView *v1 = [_panelHeader viewWithTag:9101];
        UIView *v3 = [_panelHeader viewWithTag:9103];
        UIView *v4 = [_panelHeader viewWithTag:9104];

        v1.frame = CGRectMake(2, 17, w - 56, 24);
        v3.frame = CGRectMake(w - 44, 14, 30, 30);
        v4.frame = CGRectMake(w - 44, 14, 30, 30);
    }
}

- (void)setDockPos:(NSString *)pos
{
    [[NSUserDefaults standardUserDefaults] setObject:pos forKey:@"AC_dock_pos"];
    [[NSUserDefaults standardUserDefaults] synchronize];

    [self layoutPanel];
    [self refreshList];
    [self setHUD:[NSString stringWithFormat:@"按键位置已切换 · %@", [self dockDesc]]];
}

- (void)showDockPos
{
    UIView *card;
    CGFloat w, y;

    w = MIN([UIScreen mainScreen].bounds.size.width - 56, 264);
    card = [self sheetCard:@"按键位置" height:322];

    y = 52;
    y = [self sheetRow:card y:y width:w
                 title:@"底部横排"
                   sub:@"默认，状态文字在按键上方"
                 color:nil
                 block:^{ [self setDockPos:@"bottom"]; }];

    y = [self sheetRow:card y:y width:w
                 title:@"顶部横排"
                   sub:@"按键条挪到标题下面"
                 color:nil
                 block:^{ [self setDockPos:@"top"]; }];

    y = [self sheetRow:card y:y width:w
                 title:@"左侧竖排"
                   sub:@"四个按键在左边竖着一列"
                 color:nil
                 block:^{ [self setDockPos:@"left"]; }];

    y = [self sheetRow:card y:y width:w
                 title:@"右侧竖排"
                   sub:@"四个按键在右边竖着一列"
                 color:nil
                 block:^{ [self setDockPos:@"right"]; }];

    [self sheetRow:card y:y width:w
             title:@"完成" sub:nil
             color:[UIColor colorWithWhite:1.0 alpha:0.13] block:nil];
}

#pragma mark 面板拖动 / 缩放

/* 当前面板尺寸下允许的最大缩放：保证缩放后面板不超出屏幕 */
- (CGFloat)maxScaleForBounds
{
    CGRect sb = [UIScreen mainScreen].bounds;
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
    CGRect sb = [UIScreen mainScreen].bounds;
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
    CGRect sb = [UIScreen mainScreen].bounds;
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    double saved = [ud doubleForKey:@"AC_panel_scale"];
    NSString *c = [ud stringForKey:@"AC_panel_center"];
    CGPoint center = CGPointMake(CGRectGetMidX(sb), CGRectGetMidY(sb));

    _panelScale = (saved >= 0.25 && saved <= 1.0) ? (CGFloat)saved : 0.70;
    if (_panelScale > [self maxScaleForBounds]) _panelScale = [self maxScaleForBounds];
    _panel.transform = CGAffineTransformMakeScale(_panelScale, _panelScale);

    if ([c isKindOfClass:[NSString class]] && c.length > 2) {
        NSArray *p = [c componentsSeparatedByString:@","];
        if (p.count == 2) {
            center = CGPointMake([p[0] doubleValue], [p[1] doubleValue]);
        }
    }
    _panel.center = [self clampPanelCenter:center];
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

- (void)resetPanelGeometry
{
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];

    [ud removeObjectForKey:@"AC_panel_scale"];
    [ud removeObjectForKey:@"AC_panel_center"];
    [ud removeObjectForKey:@"AC_panel_w"];
    [ud removeObjectForKey:@"AC_panel_h"];
    [ud synchronize];

    {
        CGRect b = _panel.bounds;

        b.size = CGSizeMake(500, 500);
        _panel.bounds = b;
    }

    _panelScale = 0.70;
    _panel.transform = CGAffineTransformMakeScale(_panelScale, _panelScale);
    [self layoutPanelContent];
    _panel.center = [self clampPanelCenter:CGPointMake(CGRectGetMidX([UIScreen mainScreen].bounds),
                                                      CGRectGetMidY([UIScreen mainScreen].bounds))];
    [self refreshList];
    [self setHUD:@"面板已恢复默认大小和位置"];
}

/* 按住标题栏拖动 */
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

/* 双指捏合缩放面板 */
- (void)onPanelPinch:(UIPinchGestureRecognizer *)g
{
    if (g.numberOfTouches < 2 && g.state == UIGestureRecognizerStateBegan) return;

    if (g.state == UIGestureRecognizerStateBegan) {
        _pinchStartScale = _panelScale;
    } else if (g.state == UIGestureRecognizerStateChanged) {
        CGFloat sc = _pinchStartScale * g.scale;
        CGFloat lim = [self maxScaleForBounds];

        sc = MAX(0.25, MIN(lim, sc));
        _panelScale = sc;
        _panel.transform = CGAffineTransformMakeScale(sc, sc);
        _panel.center = [self clampPanelCenter:_panel.center];
    } else if (g.state == UIGestureRecognizerStateEnded ||
               g.state == UIGestureRecognizerStateCancelled) {
        [self savePanelGeometry];
        [self setHUD:[NSString stringWithFormat:@"面板缩放 %.0f%%", _panelScale * 100]];
    }
}

/* 拖右边缘 / 下边缘 / 右下角改面板宽高 */
- (void)onPanelResize:(UIPanGestureRecognizer *)g
{
    CGRect sb = [UIScreen mainScreen].bounds;
    NSInteger mode = [objc_getAssociatedObject(g.view, "hmode") integerValue];
    CGPoint t = [g translationInView:_panel.superview];
    CGFloat base = (_panelScale > 0.1 ? _panelScale : 1.0);
    CGFloat nw, nh;
    CGRect b;

    if (g.state == UIGestureRecognizerStateBegan) {
        _resizeStartSize = _panel.bounds.size;
        return;
    }

    if (g.state != UIGestureRecognizerStateChanged) {
        if (g.state == UIGestureRecognizerStateEnded ||
            g.state == UIGestureRecognizerStateCancelled) {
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
    _panel.center = [self clampPanelCenter:_panel.center];
    [self setHUD:[NSString stringWithFormat:@"%.0f × %.0f", nw, nh]];
}

- (void)togglePanel
{
    _panelOpen = !_panelOpen;
    _panel.hidden = !_panelOpen;
    [[NSUserDefaults standardUserDefaults] setBool:_panelOpen forKey:@"AC_panel_open"];
    if (_panelOpen) {
        [self refreshList];
    } else {
        _deleteMode = NO;
        [self refreshDeleteButton];
        [self closeSheets];
        ACSaveScript();
    }
}

/* 切后台 / 被系统杀掉前，把当前步骤落盘 */
- (void)onAppWantSave:(NSNotification *)n
{
    ACSaveScript();
    [[NSUserDefaults standardUserDefaults] synchronize];
}

- (void)setHUD:(NSString *)text
{
    _tip.text = text;
}

- (void)showBadge:(NSString *)text
{
    [self showBadgeDurInfo:@[(text ?: @""), @(-1)]];
}

- (void)showBadgeDurInfo:(NSArray *)info
{
    CGRect sb = [UIScreen mainScreen].bounds;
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
    [_runBtn setTitle:(gRunning ? @"■" : @"▶") forState:UIControlStateNormal];
    _runBtn.backgroundColor = gRunning ? ACRedC() : ACGreen();
}

#pragma mark 列表渲染

- (UIColor *)colorForType:(NSString *)type
{
    if ([type isEqualToString:@"find"]) return [UIColor colorWithRed:0.56 green:0.36 blue:0.96 alpha:1.0];
    if ([type isEqualToString:@"tap"])  return [UIColor colorWithRed:0.18 green:0.55 blue:0.94 alpha:1.0];
    if ([type isEqualToString:@"text"]) return [UIColor colorWithRed:0.35 green:0.74 blue:0.66 alpha:1.0];
    if ([type isEqualToString:@"wait"]) return [UIColor colorWithRed:0.96 green:0.64 blue:0.26 alpha:1.0];
    return [UIColor colorWithRed:0.18 green:0.55 blue:0.94 alpha:1.0];
}

- (NSString *)badgeForType:(NSString *)type
{
    if ([type isEqualToString:@"find"]) return @"识图";
    if ([type isEqualToString:@"tap"])  return @"点击";
    if ([type isEqualToString:@"text"]) return @"提示";
    if ([type isEqualToString:@"wait"]) return @"等待";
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
    if ([type isEqualToString:@"text"]) return @"提示";
    if ([type isEqualToString:@"wait"]) return @"等待";
    return @"点击动作";
}

- (NSString *)detailForStep:(NSDictionary *)step
{
    NSString *type = step[@"type"];

    if ([type isEqualToString:@"find"]) {
        NSString *img = step[@"image"];
        BOOL has = ([img isKindOfClass:[NSString class]] && img.length > 0);

        return [NSString stringWithFormat:@"%@ · 阈值 %.2f · %@ · %@",
                [step[@"regional"] boolValue] ? @"区域" : @"全局",
                [step[@"thresh"] doubleValue],
                [step[@"click"] boolValue] ? @"命中后点击" : @"只识别",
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
    if ([type isEqualToString:@"wait"]) {
        double sec = step[@"dur"] ? [step[@"dur"] doubleValue] : 2.0;

        if (sec < 1) sec = 1;
        if (sec > 999) sec = 999;
        return [NSString stringWithFormat:@"暂停 %.0f 秒", sec];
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
    y = [self renderSteps:gScript depth:0 y:y width:w];

    _holder.frame = CGRectMake(0, 0, w, MAX(y + 8, _scroll.bounds.size.height));
    _scroll.contentSize = CGSizeMake(w, MAX(y + 8, _scroll.bounds.size.height));

    if (_deleteMode) {
        _tip.text = @"删除模式：点哪条删哪条，再按「−」退出";
    } else if (gEditTargetName) {
        _tip.text = [NSString stringWithFormat:@"下一个动作 → %@", gEditTargetName];
    } else {
        _tip.text = gRunning ? @"运行中，循环执行" : @"点「+」添加动作 · 长按排序 · 左滑删除";
    }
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
        CGFloat cardH = 44;
        CGFloat yAfter;

        if (![step isKindOfClass:[NSDictionary class]]) continue;

        type = step[@"type"];
        indent = 10 + depth * 18.0;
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

        dot = [self gradBadge:CGRectMake(8, (cardH - 22) / 2.0, 22, 22)
                         text:[self badgeForType:type]
                        color:[self colorForType:type]];
        [card addSubview:dot];

        head = [self label:[self headingForStep:step] size:11.5 color:[UIColor whiteColor] bold:YES];
        head.frame = CGRectMake(37, 4, cardW - 58, 15);
        head.userInteractionEnabled = NO;
        [card addSubview:head];

        detail = [self label:[self detailForStep:step] size:9 color:[UIColor colorWithWhite:1.0 alpha:0.42] bold:NO];
        detail.frame = CGRectMake(37, 19, cardW - 58, 12);
        detail.userInteractionEnabled = NO;
        [card addSubview:detail];

        arrow = [self label:@"›" size:12 color:[UIColor colorWithWhite:1.0 alpha:0.18] bold:NO];
        arrow.frame = CGRectMake(cardW - 15, 11, 10, 16);
        arrow.userInteractionEnabled = NO;
        [card addSubview:arrow];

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

        if ([type isEqualToString:@"find"]) {
            UIView *line;
            CGFloat top = yAfter;

            line = [[UIView alloc] initWithFrame:CGRectMake(indent + 8, top, 2, 0)];
            line.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
            line.userInteractionEnabled = NO;
            [_holder addSubview:line];

            y = [self renderBranch:step[@"ok"] name:@"如果识图成功" subName:@"成功分支"
                             glyph:@"如果" color:[UIColor colorWithRed:0.22 green:0.60 blue:0.98 alpha:1.0]
                                 y:y width:w depth:depth branchKey:@"ok"];
            y = [self renderBranch:step[@"fail"] name:@"否则 · 识图失败" subName:@"失败分支"
                             glyph:@"否则" color:[UIColor colorWithRed:0.58 green:0.40 blue:0.96 alpha:1.0]
                                 y:y width:w depth:depth branchKey:@"fail"];

            line.frame = CGRectMake(indent + 8, top, 2, MAX(0.0, y - top - 8));
        }
    }

    if ([steps isKindOfClass:[NSMutableArray class]]) {
        objc_setAssociatedObject(steps, &kACRectsKey, rects, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return y;
}

/* 分支条：细色条 + 圆点 + 标题 + 步数 +圆形＋，比大圆标更清爽 */
- (CGFloat)renderBranch:(NSArray *)branch name:(NSString *)name subName:(NSString *)subName
                  glyph:(NSString *)glyph color:(UIColor *)color
                      y:(CGFloat)y width:(CGFloat)w depth:(int)depth branchKey:(NSString *)key
{
    UIView *row;
    UIView *strip;
    UIView *dot;
    UILabel *head;
    UILabel *cnt;
    UIButton *plus;
    CGFloat indent = 10 + depth * 18.0 + 16.0;
    CGFloat rowW = w - indent - 10;
    CGFloat rowH = 34;
    BOOL targeted = (gEditTarget && (id)gEditTarget == (id)branch);

    row = [self glassCard:CGRectMake(indent, y, rowW, rowH) radius:12
                     tint:[color colorWithAlphaComponent:targeted ? 0.45 : 0.18]];
    if (targeted) {
        row.layer.borderColor = [color colorWithAlphaComponent:0.75].CGColor;
    }
    [_holder addSubview:row];

    strip = [[UIView alloc] initWithFrame:CGRectMake(0, 7, 3, rowH - 14)];
    strip.backgroundColor = color;
    strip.layer.cornerRadius = 1.5;
    strip.userInteractionEnabled = NO;
    [row addSubview:strip];

    dot = [[UIView alloc] initWithFrame:CGRectMake(12, (rowH - 5) / 2.0, 5, 5)];
    dot.backgroundColor = color;
    dot.layer.cornerRadius = 2.5;
    dot.userInteractionEnabled = NO;
    [row addSubview:dot];

    head = [self label:name size:12 color:[UIColor whiteColor] bold:YES];
    head.frame = CGRectMake(24, 9, rowW - 96, 15);
    head.userInteractionEnabled = NO;
    [row addSubview:head];

    cnt = [self label:(branch.count ? [NSString stringWithFormat:@"%lu 步", (unsigned long)branch.count] : @"空")
                size:10 color:[UIColor colorWithWhite:1.0 alpha:0.40] bold:NO];
    cnt.textAlignment = NSTextAlignmentRight;
    cnt.frame = CGRectMake(rowW - 82, 10, 44, 13);
    cnt.userInteractionEnabled = NO;
    [row addSubview:cnt];

    plus = [UIButton buttonWithType:UIButtonTypeSystem];
    [plus setTitle:@"+" forState:UIControlStateNormal];
    [plus setTitleColor:(targeted ? [UIColor whiteColor] : [UIColor colorWithWhite:1.0 alpha:0.75])
               forState:UIControlStateNormal];
    plus.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    plus.backgroundColor = targeted ? color : [UIColor colorWithWhite:1.0 alpha:0.09];
    plus.layer.cornerRadius = 10;
    plus.layer.borderWidth = 1.0;
    plus.layer.borderColor = (targeted ? [UIColor colorWithWhite:1.0 alpha:0.35].CGColor
                                       : [UIColor colorWithWhite:1.0 alpha:0.14].CGColor);
    plus.frame = CGRectMake(rowW - 28, (rowH - 20) / 2.0, 20, 20);
    plus.userInteractionEnabled = NO;
    [row addSubview:plus];

    /* 点整条分支 = 直接弹出「添加动作」 */
    {
        UITapGestureRecognizer *bt = [[UITapGestureRecognizer alloc] initWithTarget:self
                                                                            action:@selector(onBranchTap:)];
        bt.cancelsTouchesInView = NO;
        [row addGestureRecognizer:bt];

        objc_setAssociatedObject(row, "branch", branch, OBJC_ASSOCIATION_ASSIGN);
        objc_setAssociatedObject(row, "branchName", name, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    y += rowH + 4;

    (void)key;
    (void)glyph;
    (void)subName;
    return [self renderSteps:branch depth:depth + 1 y:y width:w];
}

#pragma mark 拖动排序 / 左滑删除

- (void)dragGhostToY:(CGFloat)py
{
    NSArray *rects = objc_getAssociatedObject(_dragArr, &kACRectsKey);
    CGFloat y = py - _dragGrab;
    CGFloat lineY;
    NSInteger slot = 0;

    _dragGhost.center = CGPointMake(_dragGhost.center.x, y);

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

    /* 卡片已经左滑露出删除按钮时，长按先收回去，不进入拖动 */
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
        [self setHUD:@"拖到目标位置松手，即可调整顺序"];
    } else if (g.state == UIGestureRecognizerStateChanged) {
        [self dragGhostToY:p.y];
    } else {
        if (_dragArr && _dragCard) {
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
        [self refreshList];
    }
}

/* 收回已经滑开的卡片 */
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

/* 左滑：露出「删除」按钮，不直接删 */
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

/* 确认删除 */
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

- (void)onDeleteRow:(UIButton *)sender
{
    NSMutableArray *arr = objc_getAssociatedObject(sender, "arr");
    NSInteger idx = sender.tag - 5000;

    if (![arr isKindOfClass:[NSMutableArray class]]) return;
    if (idx < 0 || idx >= (NSInteger)arr.count) return;

    [self stopIfRunning];
    [arr removeObjectAtIndex:(NSUInteger)idx];
    ACSaveScript();
    [self refreshList];
}

- (void)onTapRow:(UITapGestureRecognizer *)g
{
    NSMutableDictionary *step = objc_getAssociatedObject(g.view, "step");
    NSString *type = step[@"type"];

    if (!step) return;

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
    } else if ([type isEqualToString:@"tap"]) {
        [self editTap:step];
    } else if ([type isEqualToString:@"text"]) {
        [self editText:step];
    } else if ([type isEqualToString:@"wait"]) {
        [self editWait:step];
    }
}

/* 点分支条：选中这条分支并立刻弹出添加动作 */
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

- (void)onTargetBranch:(UIButton *)sender
{
    NSMutableArray *branch = objc_getAssociatedObject(sender, "branch");
    NSString *name = objc_getAssociatedObject(sender, "branchName");

    if (![branch isKindOfClass:[NSMutableArray class]]) return;

    if (gEditTarget == branch) {
        gEditTarget = nil;
        gEditTargetName = nil;
    } else {
        gEditTarget = branch;
        gEditTargetName = name;
    }
    [self refreshList];
}

- (NSMutableArray *)addTarget
{
    return gEditTarget ? gEditTarget : gScript;
}

#pragma mark 添加动作

- (void)addFind
{
    [self stopIfRunning];
    [self pickRectThen:^(CGRect rect) {
        UIImage *shot = ACSnapshot();
        CGFloat s = ACScreenScale();
        CGRect px;
        CGImageRef cg;
        UIImage *crop;
        NSData *png;
        NSString *name;
        NSMutableDictionary *step;

        if (!shot || rect.size.width < 8 || rect.size.height < 8) {
            [self setHUD:@"框选太小，取消"];
            return;
        }

        px = CGRectMake(rect.origin.x * s, rect.origin.y * s, rect.size.width * s, rect.size.height * s);
        cg = CGImageCreateWithImageInRect(shot.CGImage, px);
        if (!cg) {
            [self setHUD:@"裁剪失败"];
            return;
        }
        crop = [UIImage imageWithCGImage:cg scale:s orientation:UIImageOrientationUp];
        CGImageRelease(cg);

        png = UIImagePNGRepresentation(crop);
        name = [NSString stringWithFormat:@"tpl_%ld.png", (long)[[NSDate date] timeIntervalSince1970]];

        if (!png || ![png writeToFile:[ACDir() stringByAppendingPathComponent:name] atomically:YES]) {
            [self setHUD:@"模板保存失败"];
            return;
        }

        step = ACNewStep(@"find");
        step[@"image"] = name;
        ACMarkOrigin(step);

        [[self addTarget] addObject:step];
        gEditTarget = nil;
        gEditTargetName = nil;
        ACSaveScript();
        [self refreshList];
        [self setHUD:[NSString stringWithFormat:@"已添加识图 · %@", @"阈值 0.80"]];
    }];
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
    [self setHUD:@"已添加等待 2 秒"];
    [self editWait:step];
}

- (void)editWait:(NSMutableDictionary *)step
{
    UIView *card;
    CGFloat w, iw;
    UILabel *cap;
    UIButton *b;
    double sec = step[@"dur"] ? [step[@"dur"] doubleValue] : 2.0;

    if (sec < 1) sec = 1;
    if (sec > 999) sec = 999;

    _editingStep = step;

    card = [self openEditor:@"等待动作" height:206];
    w = card.frame.size.width;
    iw = w - 36;

    cap = [self label:@"执行到这一步时暂停，时间到自动继续"
                size:11 color:[UIColor colorWithWhite:1.0 alpha:0.50] bold:NO];
    cap.textAlignment = NSTextAlignmentCenter;
    cap.frame = CGRectMake(18, 50, iw, 15);
    [card addSubview:cap];

    {
        CGFloat bwn = 150.0;

        b = [self mini:[NSString stringWithFormat:@"等待 %.0f 秒", sec]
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

    cap = [self label:@"点上面按钮输入自定义，1 ~ 999 秒"
                size:9.5 color:[UIColor colorWithWhite:1.0 alpha:0.36] bold:NO];
    cap.textAlignment = NSTextAlignmentCenter;
    cap.frame = CGRectMake(18, 128, iw, 13);
    [card addSubview:cap];

    b = [self mini:@"完成" action:@selector(onDone:)];
    b.frame = CGRectMake(18, 154, iw, 38);
    b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.20];
    [card addSubview:b];
}

/* 等待秒数：1 ~ 999 */
- (void)onWaitInput:(id)sender
{
    NSMutableDictionary *step = _editingStep;

    if (!step) return;

    [self askNumber:@"等待时长"
               hint:@"暂停多少秒，1 ~ 999"
              value:[NSString stringWithFormat:@"%.0f",
                     (step[@"dur"] ? [step[@"dur"] doubleValue] : 2.0)]
            decimal:NO minValue:1 maxValue:999
              apply:^(double v) {
        step[@"dur"] = @(v);
        ACSaveScript();
        [self refreshList];

        /* 面板还在就直接改按钮文字，不再整块重建 */
        UIButton *b = (UIButton *)[self.window.rootViewController.view viewWithTag:111];
        if ([b isKindOfClass:[UIButton class]]) {
            [b setTitle:[NSString stringWithFormat:@"等待 %.0f 秒", v]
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
    w = MIN([UIScreen mainScreen].bounds.size.width - 56, 264);
    card = [self sheetCard:@"提示" height:232];

    y = 52;
    y = [self sheetRow:card y:y width:w
                 title:(cur.length ? [NSString stringWithFormat:@"提示 · %@", cur] : @"提示")
                   sub:@"编辑文字，可写步骤走到哪一步了"
                 color:[UIColor colorWithWhite:1.0 alpha:0.13]
                 block:^{ [self askText:step]; }];

    y = [self sheetRow:card y:y width:w
                 title:[NSString stringWithFormat:@"显示时长 · %@", ACDurText(dur)]
                   sub:@"到点自动隐藏，不暂停脚本"
                 color:[UIColor colorWithWhite:1.0 alpha:0.13]
                 block:^{ [self showTextDur:step]; }];

    [self sheetRow:card y:y + 2 width:w
             title:@"完成" sub:nil
             color:[UIColor colorWithWhite:1.0 alpha:0.20]
             block:^{ [self closeSheets]; }];
}

- (void)showTextDur:(NSMutableDictionary *)step
{
    UIView *card;
    CGFloat w;
    double curDur = step[@"dur"] ? [step[@"dur"] doubleValue] : 2.0;

    w = MIN([UIScreen mainScreen].bounds.size.width - 56, 264);
    card = [self sheetCard:@"提示显示时长" height:232];

    /* 只留一个「当前时长」按钮，点它弹键盘输入自定义 */
    [self sheetRow:card
                 y:52
             width:w
             title:[NSString stringWithFormat:@"%@（点此输入）", ACDurText(curDur)]
               sub:@"1 秒以下会一闪而过，最长 600 秒"
             color:[ACCyan() colorWithAlphaComponent:0.22]
             block:^{
        [self askNumber:@"提示显示时长"
                   hint:@"填秒数，0.5 ~ 600"
                  value:[NSString stringWithFormat:@"%.1f", curDur]
                decimal:YES minValue:0.5 maxValue:600
                  apply:^(double v) {
            step[@"dur"] = @(v);
            ACSaveScript();
            [self refreshList];
            [self editText:step];
        }];
    }];

    [self sheetRow:card
                 y:116
             width:w
             title:@"返回"
               sub:nil
             color:[UIColor colorWithWhite:1.0 alpha:0.13]
             block:^{ [self editText:step]; }];
}

/* 找 App 自己的窗口（不是我们这个悬浮窗），用来兜底接收键盘 */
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

- (void)askNote:(NSMutableDictionary *)step isFind:(BOOL)isFind
{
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
            if (isFind) [self editFind:step]; else [self editTap:step];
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
            if (isFind) [self editFind:step]; else [self editTap:step];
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

        /* 改完文字直接收面板，不再自动弹回编辑窗口 */
        [self closeSheets];
        [self closeEditors];
    }]];

    appWin = [self appKeyWindow];

    /* 我们的悬浮窗默认 canBecomeKeyWindow = NO，键盘永远不会弹；
       这里临时允许并抢成 key window，让弹窗和键盘都在最上层 */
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
            /* 保险：稍后主动抢一次输入焦点 */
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

- (UIView *)openEditor:(NSString *)title height:(CGFloat)h
{
    UIView *root = self.window.rootViewController.view;
    CGRect sb = [UIScreen mainScreen].bounds;
    UIView *dim;
    UIView *card;
    UILabel *t;
    CGFloat w;

    [self closeEditors];

    dim = [[UIView alloc] initWithFrame:sb];
    dim.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.45];
    dim.tag = 7777;
    [root addSubview:dim];

    w = MIN(sb.size.width - 76, 236);
    card = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, h)];
    card.center = [self sheetCenterForSize:card.frame.size];
    card.backgroundColor = [UIColor colorWithWhite:0.12 alpha:1.0];
    card.layer.cornerRadius = 16;
    card.layer.borderWidth = 1.0;
    card.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.16].CGColor;
    card.tag = 8888;
    [root addSubview:card];

    t = [self label:title size:14 color:[UIColor whiteColor] bold:YES];
    t.textAlignment = NSTextAlignmentCenter;
    t.frame = CGRectMake(0, 0, w, 44);
    [card addSubview:t];

    /* 按住标题条拖动，双指可缩放 */
    [self enableDragResize:card stripHeight:44.0];

    return card;
}

- (void)closeEditors
{
    UIView *root = self.window.rootViewController.view;
    for (UIView *v in [root.subviews copy]) {
        if (v.tag == 7777 || v.tag == 8888) {
            [v removeFromSuperview];
        }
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

- (void)editFind:(NSMutableDictionary *)step
{
    UIView *card;
    CGFloat w, iw, half, y;
    UILabel *cap;
    UIButton *b, *close;
    NSString *img = step[@"image"];
    BOOL has = ([img isKindOfClass:[NSString class]] && img.length > 0);
    BOOL regional = [step[@"regional"] boolValue];
    double thresh = step[@"thresh"] ? [step[@"thresh"] doubleValue] : kDefaultThreshold;
    UIImage *timg = has ? [UIImage imageWithContentsOfFile:
                           [ACDir() stringByAppendingPathComponent:img]] : nil;

    _editingStep = step;

    /* 4:3 版式：宽 236 → 全局 315，区域多一行搜索范围 351 */
    card = [self openEditor:@"" height:(regional ? 351.0 : 315.0)];
    w = card.frame.size.width;
    iw = w - 36;
    half = (iw - 8) / 2.0;

    /* 标题 + 关闭 */
    cap = [self label:@"识图动作" size:15 color:[UIColor whiteColor] bold:YES];
    cap.frame = CGRectMake(18, 0, w - 60, 42);
    [card addSubview:cap];

    close = [UIButton buttonWithType:UIButtonTypeSystem];
    [close setTitle:@"✕" forState:UIControlStateNormal];
    [close setTitleColor:[UIColor colorWithWhite:0.10 alpha:1.0] forState:UIControlStateNormal];
    close.titleLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightBold];
    close.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.92];
    close.layer.cornerRadius = 13;
    close.frame = CGRectMake(w - 40, 7, 26, 26);
    [close addTarget:self action:@selector(onCloseSheetBtn:) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:close];

    /* 备注 */
    {
        NSString *n = step[@"note"];
        BOOL hn = ([n isKindOfClass:[NSString class]] && n.length > 0);
        UIButton *nb = [self mini:@"备注" action:@selector(onFindNote:)];

        nb.frame = CGRectMake(18, 44, iw, 30);
        nb.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
        nb.layer.cornerRadius = 10;
        nb.titleLabel.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightRegular];
        [nb setTitle:(hn ? n : @"备注（点这里填写）") forState:UIControlStateNormal];
        [nb setTitleColor:(hn ? [UIColor whiteColor]
                             : [UIColor colorWithWhite:1.0 alpha:0.35])
                forState:UIControlStateNormal];
        [card addSubview:nb];
    }

    /* 识别模式：全局 / 区域 */
    b = [self modeChip:@"全局识图" tag:0 on:!regional];
    b.frame = CGRectMake(18, 78, half, 26);
    b.titleLabel.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightSemibold];
    [card addSubview:b];

    b = [self modeChip:@"区域识图" tag:1 on:regional];
    b.frame = CGRectMake(26 + half, 78, half, 26);
    b.titleLabel.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightSemibold];
    [card addSubview:b];

    y = 108;

    if (regional) {
        CGRect r = CGRectMake([step[@"rx"] doubleValue], [step[@"ry"] doubleValue],
                              [step[@"rw"] doubleValue], [step[@"rh"] doubleValue]);
        NSString *t = (r.size.width >= 8 && r.size.height >= 8)
            ? [NSString stringWithFormat:@"范围 %.0f×%.0f @%.0f,%.0f · 点此重设",
               r.size.width, r.size.height, r.origin.x, r.origin.y]
            : @"未框选搜索范围 · 点此框选";

        b = [self mini:t action:@selector(onFindSetRegion:)];
        b.frame = CGRectMake(18, y, iw, 26);
        b.titleLabel.font = [UIFont systemFontOfSize:10.5 weight:UIFontWeightMedium];
        b.backgroundColor = [ACCyan() colorWithAlphaComponent:0.14];
        b.layer.borderWidth = 1.0;
        b.layer.borderColor = [ACCyan() colorWithAlphaComponent:0.38].CGColor;
        [b setTitleColor:ACCyan() forState:UIControlStateNormal];
        [card addSubview:b];
        y += 30;
    }

    /* 识别图像：左缩略图，右侧「截图选择图像」+「测一次」上下排 */
    {
        UIView *box = [[UIView alloc] initWithFrame:CGRectMake(18, y, 56, 56)];
        CGFloat rx = 86.0, rw2 = iw - 68.0;

        box.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.05];
        box.layer.cornerRadius = 9;
        box.layer.borderWidth = 1.0;
        box.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.10].CGColor;
        box.layer.masksToBounds = YES;
        [card addSubview:box];

        if (timg) {
            UIImageView *iv = [[UIImageView alloc] initWithFrame:CGRectMake(3, 3, 50, 50)];
            iv.image = timg;
            iv.contentMode = UIViewContentModeScaleAspectFit;
            [box addSubview:iv];
        }

        b = [self mini:@"截图选择图像" action:@selector(onFindPick:)];
        b.frame = CGRectMake(rx, y, rw2, 27);
        b.backgroundColor = [UIColor colorWithRed:0.62 green:0.22 blue:0.80 alpha:0.22];
        b.layer.cornerRadius = 9;
        b.layer.borderWidth = 1.0;
        b.layer.borderColor = [UIColor colorWithRed:0.78 green:0.42 blue:0.98 alpha:0.85].CGColor;
        b.titleLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
        [b setTitleColor:[UIColor colorWithRed:0.85 green:0.58 blue:1.0 alpha:1.0]
                forState:UIControlStateNormal];
        [card addSubview:b];

        b = [self mini:@"测一次" action:@selector(onFindTest:)];
        b.frame = CGRectMake(rx, y + 29, rw2, 27);
        b.titleLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
        b.backgroundColor = [UIColor colorWithRed:0.24 green:0.62 blue:0.52 alpha:0.9];
        [card addSubview:b];

        y += 58;

        cap = [self label:(timg ? [NSString stringWithFormat:@"已选 · %.0f×%.0f",
                                   timg.size.width, timg.size.height]
                               : @"未选择图像")
                    size:9 color:[UIColor colorWithWhite:1.0 alpha:0.42] bold:NO];
        cap.textAlignment = NSTextAlignmentCenter;
        cap.frame = CGRectMake(18, y, iw, 12);
        [card addSubview:cap];
        y += 16;
    }

    /* 第一行：阈值 + 命中后是否点击 */
    b = [self mini:[NSString stringWithFormat:@"阈值 %.2f", thresh]
           action:@selector(onFindThreshCustom:)];
    b.frame = CGRectMake(18, y, half, 30);
    b.titleLabel.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightSemibold];
    [b setTitleColor:ACCyan() forState:UIControlStateNormal];
    b.backgroundColor = [ACCyan() colorWithAlphaComponent:0.18];
    b.layer.borderWidth = 1.0;
    b.layer.borderColor = [ACCyan() colorWithAlphaComponent:0.45].CGColor;
    [card addSubview:b];

    b = [self mini:([step[@"click"] boolValue] ? @"命中后点击" : @"命中后不点")
           action:@selector(onFindToggleClick:)];
    b.frame = CGRectMake(26 + half, y, half, 30);
    b.tag = 102;
    b.titleLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
    [b setTitleColor:ACCyan() forState:UIControlStateNormal];
    b.backgroundColor = [ACCyan() colorWithAlphaComponent:0.15];
    b.layer.borderWidth = 1.0;
    b.layer.borderColor = [ACCyan() colorWithAlphaComponent:0.40].CGColor;
    [card addSubview:b];
    y += 34;

    /* 第二行：未找到时的间隔与重复次数 */
    {
        double rSec = step[@"retry"] ? [step[@"retry"] doubleValue] : 1.0;
        NSInteger rCnt = step[@"retryCnt"] ? [step[@"retryCnt"] integerValue] : 0;

        b = [self mini:[NSString stringWithFormat:@"隔 %@", ACDurText(rSec)]
               action:@selector(onFindRetrySec:)];
        b.frame = CGRectMake(18, y, half, 30);
        b.titleLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
        [b setTitleColor:ACCyan() forState:UIControlStateNormal];
        b.backgroundColor = [ACCyan() colorWithAlphaComponent:0.15];
        b.layer.borderWidth = 1.0;
        b.layer.borderColor = [ACCyan() colorWithAlphaComponent:0.40].CGColor;
        [card addSubview:b];

        b = [self mini:(rCnt <= 0 ? @"不重复" : [NSString stringWithFormat:@"重复 %ld 次", (long)rCnt])
               action:@selector(onFindRetryCnt:)];
        b.frame = CGRectMake(26 + half, y, half, 30);
        b.titleLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
        [b setTitleColor:ACCyan() forState:UIControlStateNormal];
        b.backgroundColor = [ACCyan() colorWithAlphaComponent:0.15];
        b.layer.borderWidth = 1.0;
        b.layer.borderColor = [ACCyan() colorWithAlphaComponent:0.40].CGColor;
        [card addSubview:b];
        y += 34;
    }

    /* 完成（整行） */
    b = [self mini:@"完成" action:@selector(onDone:)];
    b.frame = CGRectMake(18, y, iw, 32);
    b.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    b.backgroundColor = [UIColor colorWithRed:0.24 green:0.62 blue:0.52 alpha:0.9];
    [card addSubview:b];
    y += 36;

    /* 测试结果 / 参数提示 */
    {
        BOOL hs = (gFindTestMsg.length > 0);
        UIColor *rc = hs
            ? (gFindTestOK ? [UIColor colorWithRed:0.30 green:0.82 blue:0.60 alpha:1.0]
                           : [UIColor colorWithRed:0.96 green:0.55 blue:0.32 alpha:1.0])
            : [UIColor colorWithWhite:1.0 alpha:0.38];

        cap = [self label:(hs ? gFindTestMsg : @"隔 1~60 秒 · 重复 0~99 次 · 0 为不重复")
                    size:9 color:rc bold:hs];
        cap.textAlignment = NSTextAlignmentCenter;
        cap.frame = CGRectMake(12, y, w - 24, 14);
        cap.tag = 104;
        [card addSubview:cap];
    }
}

/* 全局 / 区域模式切换 */
- (void)onFindMode:(UIButton *)sender
{
    NSMutableDictionary *step = _editingStep;

    if (!step) return;
    step[@"regional"] = @(sender.tag == 1);
    ACSaveScript();
    [self editFind:step];
}

/* 框选区域识图的搜索范围 */
- (void)onFindSetRegion:(UIButton *)sender
{
    NSMutableDictionary *step = _editingStep;

    if (!step) return;

    [self closeEditors];
    [self pickRectThen:^(CGRect rect) {
        if (!step) return;

        [self restoreOverlayAfterPick];

        if (rect.size.width < 8 || rect.size.height < 8) {
            [self setHUD:@"框选太小，已取消"];
            [self editFind:step];
            return;
        }

        step[@"regional"] = @YES;
        step[@"rx"] = @(rect.origin.x);
        step[@"ry"] = @(rect.origin.y);
        step[@"rw"] = @(rect.size.width);
        step[@"rh"] = @(rect.size.height);
        ACSaveScript();
        [self setHUD:@"搜索范围已保存"];
        [self editFind:step];
    }];
}

/* 未找到：重试间隔（秒） */
- (void)onFindRetrySec:(id)sender
{
    NSMutableDictionary *step = _editingStep;

    if (!step) return;

    [self askNumber:@"重复间隔"
               hint:@"未找到后等几秒再试，1 ~ 60"
              value:[NSString stringWithFormat:@"%.0f",
                     (step[@"retry"] ? [step[@"retry"] doubleValue] : 1.0)]
            decimal:NO minValue:1 maxValue:60
              apply:^(double v) {
        step[@"retry"] = @(v);
        ACSaveScript();
        [self editFind:step];
    }];
}

/* 未找到：重复次数，0 = 不重复 */
- (void)onFindRetryCnt:(id)sender
{
    NSMutableDictionary *step = _editingStep;

    if (!step) return;

    [self askNumber:@"重复次数"
               hint:@"未找到后最多再试几次，0 ~ 99，0 = 不重复"
              value:[NSString stringWithFormat:@"%ld",
                     (long)(step[@"retryCnt"] ? [step[@"retryCnt"] integerValue] : 0)]
            decimal:NO minValue:0 maxValue:99
              apply:^(double v) {
        step[@"retryCnt"] = @((NSInteger)v);
        ACSaveScript();
        [self editFind:step];
    }];
}

- (void)onFindNote:(UIButton *)sender
{
    if (!_editingStep) return;
    [self askNote:_editingStep isFind:YES];
}

- (void)onFindPick:(UIButton *)sender
{
    [self onFindRepick:sender];
}

- (void)onDone:(UIButton *)sender
{
    [self closeEditors];
    [self closeSheets];
    _editingStep = nil;
}

/* 弹层右上角 ✕：弹层与编辑器一起清掉 */
- (void)onCloseSheetBtn:(UIButton *)sender
{
    [self closeSheets];
    [self closeEditors];
    _editingStep = nil;
}

- (void)onFindThreshCustom:(id)sender
{
    UIAlertController *al;
    UIWindow *appWin;
    UIViewController *host;
    NSMutableDictionary *step = _editingStep;
    __block UITextField *field = nil;

    if (!self.window || !step) return;

    al = [UIAlertController alertControllerWithTitle:@"自定义阈值"
                                             message:@"填 0.50 ~ 1.00，越大越严格"
                                      preferredStyle:UIAlertControllerStyleAlert];
    [al addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.text = [NSString stringWithFormat:@"%.2f", [step[@"thresh"] doubleValue]];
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
                       dispatch_get_main_queue(), ^{ [self editFind:step]; });
    }]];

    [al addAction:[UIAlertAction actionWithTitle:@"确定"
                                          style:UIAlertActionStyleDefault
                                        handler:^(UIAlertAction *a) {
        NSString *txt = (field.text ?: @"");
        double v = [txt doubleValue];

        if (v > 1.0) v = v / 100.0;      /* 顺手兼容填 80 的情况 */
        if (v < 0.50) v = 0.50;
        if (v > 1.00) v = 1.00;

        step[@"thresh"] = @(v);
        ACSaveScript();
        [self refreshList];

        gAllowWindowKey = NO;
        if (appWin) [appWin makeKeyWindow];

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ [self editFind:step]; });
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
    [sender setTitle:(on ? @"命中后点击" : @"命中后不点")
            forState:UIControlStateNormal];
    ACSaveScript();
    [self refreshList];
}

- (void)onFindRepick:(UIButton *)sender
{
    NSMutableDictionary *step = _editingStep;

    [self closeEditors];
    [self pickRectThen:^(CGRect rect) {
        UIImage *shot;
        CGFloat s;
        CGImageRef cg;
        UIImage *crop;
        NSData *png;
        NSString *name;

        if (!step) return;
        shot = ACSnapshot();
        s = ACScreenScale();
        [self restoreOverlayAfterPick];

        if (!shot || rect.size.width < 8 || rect.size.height < 8) {
            [self setHUD:@"框选太小，已取消"];
            [self editFind:step];
            return;
        }

        cg = CGImageCreateWithImageInRect(shot.CGImage,
                                          CGRectMake(rect.origin.x * s, rect.origin.y * s,
                                                     rect.size.width * s, rect.size.height * s));
        if (!cg) {
            [self setHUD:@"裁剪失败，再试一次"];
            [self editFind:step];
            return;
        }
        crop = [UIImage imageWithCGImage:cg scale:s orientation:UIImageOrientationUp];
        CGImageRelease(cg);

        png = UIImagePNGRepresentation(crop);
        name = [NSString stringWithFormat:@"tpl_%ld.png", (long)[[NSDate date] timeIntervalSince1970]];
        if (png && [png writeToFile:[ACDir() stringByAppendingPathComponent:name] atomically:YES]) {
            step[@"image"] = name;
            ACMarkOrigin(step);
            ACSaveScript();
            [self refreshList];
            [self setHUD:@"图片已更新"];
            [self editFind:step];
        } else {
            [self setHUD:@"模板保存失败"];
            [self editFind:step];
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

    /* 收起连点器所有弹层与主面板，让出干净画面 */
    [self closeSheets];
    [self closeEditors];
    gOverlayMuted = YES;
    self.window.alpha = 0.0;

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        UIImage *shot = ACSnapshotSync();
        UIImage *timg = [UIImage imageWithContentsOfFile:
                         [ACDir() stringByAppendingPathComponent:image]];
        uint8_t *sbuf = NULL;
        uint8_t *tbuf = NULL;
        int sw = 0, sh = 0, tw = 0, th = 0;
        MatchHit hits[8];
        int n = 0;
        double best = 0;
        NSString *msg = nil;
        CGRect regOff = CGRectZero;

        if (shot) {
            CGRect off = CGRectZero;
            UIImage *work = ACCropForStep(shot, step, &off);

            if (work != shot) {
                shot = work;
                regOff = off;
            }
        }

        if (timg) {
            CGFloat f = ACTemplateScaleForStep(step);
            if (f != 1.0) timg = ACScaleImage(timg, f);
        }

        if (shot && timg) {
            sbuf = ACGrayBuffer(shot, &sw, &sh);
            tbuf = ACGrayBuffer(timg, &tw, &th);
        }

        if (sbuf && tbuf && tw > 2 && th > 2) {
            n = MatchTemplateGray(sbuf, sw, sh, tbuf, tw, th, thresh, hits, 8);
            if (n > 0) {
                CGFloat sc = ACScreenScale();
                best = hits[0].score;
                msg = [NSString stringWithFormat:@"命中 ✓ %.2f  (%.0f,%.0f)",
                       best,
                       (regOff.origin.x + hits[0].x + tw / 2.0) / sc,
                       (regOff.origin.y + hits[0].y + th / 2.0) / sc];
            } else {
                MatchHit probe[8];
                int m = MatchTemplateGray(sbuf, sw, sh, tbuf, tw, th, 0.0, probe, 8);
                if (m > 0) best = probe[0].score;
                msg = [NSString stringWithFormat:@"未命中 ✗ 最高 %.2f / 阈值 %.2f", best, thresh];
            }
        } else {
            msg = @"截图或模板读取失败，再试一次";
        }

        if (sbuf) free(sbuf);
        if (tbuf) free(tbuf);

        gFindTestMsg = msg;
        gFindTestOK = (n > 0);

        /* 恢复面板，结果直接显示在识图编辑面板底部 */
        gOverlayMuted = NO;
        self.window.alpha = 1.0;
        [self raiseOverlay];
        [self editFind:step];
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

    card = [self openEditor:@"点击动作" height:296];
    w = card.frame.size.width;
    iw = w - 36;
    colW = (iw - 10) / 2.0;
    cx2 = 18 + colW + 10;

    dur = [step[@"dur"] doubleValue];
    if (dur <= 0) dur = 30;
    times = MAX(1, [step[@"times"] integerValue]);

    /* 备注 */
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

    /* 两个参数按钮：点一下弹键盘输入 */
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

/* 通用数字输入器：弹一个带数字键盘的输入框，确定后夹到 [mn, mx] 再回调 */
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

/* 导出文件加密：RC4 流 + 校验和，密钥固定在程序里。
   目的很简单——别人拿到 .eyac 用文本编辑器打不开、也改不了配置。
   结构： "EYAC1"(5) + 校验(4) + nonce(16) + 密文 */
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

/* 把脚本里用到的模板图一起打包，换机器也不会丢图 */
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

static NSString *ACWriteExportFile(void)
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

    p = [ACExportDir() stringByAppendingPathComponent:
         [NSString stringWithFormat:@"Ey苏桑连点器 %@.eyac", ACFileStamp()]];

    if (![blob writeToFile:p atomically:YES]) return nil;
    return p;
}

static BOOL ACInstallExportData(NSData *raw)
{
    NSData *plain;
    id plist;
    NSDictionary *dict;
    NSArray *script;
    NSDictionary *imgs;
    NSData *sp;

    plain = ACDecryptData(raw);
    if (!plain) return NO;

    plist = [NSPropertyListSerialization propertyListWithData:plain
                                                      options:NSPropertyListMutableContainers
                                                       format:NULL
                                                        error:NULL];
    if (![plist isKindOfClass:[NSDictionary class]]) return NO;

    dict = plist;
    script = dict[@"script"];
    if (![script isKindOfClass:[NSArray class]]) return NO;

    imgs = dict[@"images"];
    if ([imgs isKindOfClass:[NSDictionary class]]) {
        for (NSString *name in imgs) {
            NSData *d = imgs[name];

            if (![name isKindOfClass:[NSString class]] || name.length == 0) continue;
            if (![d isKindOfClass:[NSData class]]) continue;
            [d writeToFile:[ACDir() stringByAppendingPathComponent:name] atomically:YES];
        }
    }

    sp = [NSPropertyListSerialization dataWithPropertyList:script
                                                    format:NSPropertyListBinaryFormat_v1_0
                                                   options:0
                                                     error:NULL];
    if (!sp || ![sp writeToFile:ACScriptPath() atomically:YES]) return NO;

    gScript = nil;
    gEditTarget = nil;
    gEditTargetName = nil;
    ACLoadScript();
    return (gScript != nil);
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

/* 给弹层右上角挂一个圆形 ✕ */
- (void)sheetCloseBtn:(UIView *)card
{
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    UIImage *icon;

    b.frame = CGRectMake(card.frame.size.width - 44, 10, 30, 30);
    b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
    b.layer.cornerRadius = 15;
    b.layer.borderWidth = 1.0;
    b.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.14].CGColor;
    b.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin;

    icon = [UIImage systemImageNamed:@"xmark"];
    if (icon) {
        [b setImage:icon forState:UIControlStateNormal];
        b.tintColor = [UIColor colorWithWhite:1.0 alpha:0.85];
    } else {
        [b setTitle:@"✕" forState:UIControlStateNormal];
        [b setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.85] forState:UIControlStateNormal];
        b.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    }

    [b addTarget:self action:@selector(onCloseSheetBtn:) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:b];
    [card bringSubviewToFront:b];
}

/* 弹层默认位置：连点器面板中心；面板关着时退回屏幕中心，并夹在屏幕内 */
- (CGPoint)sheetCenterForSize:(CGSize)sz
{
    CGRect sb = [UIScreen mainScreen].bounds;
    CGPoint c = CGPointMake(sb.size.width / 2.0, sb.size.height / 2.0);

    /* 有主面板时，居中到面板「真实可见区域」的中间（考虑拖动与缩放） */
    if (_panel && !_panel.hidden && _panel.alpha > 0.01) {
        CGRect pr = _panel.bounds;

        if (self.window) pr = [_panel convertRect:pr toView:self.window];
        if (pr.size.width > 40 && pr.size.height > 40) {
            c = CGPointMake(CGRectGetMidX(pr), CGRectGetMidY(pr));
        }
    }

    /* 保证整块不出屏，滚动条也不压边 */
    c.x = MAX(sz.width / 2.0 + 8.0, MIN(sb.size.width - sz.width / 2.0 - 8.0, c.x));
    c.y = MAX(sz.height / 2.0 + 30.0, MIN(sb.size.height - sz.height / 2.0 - 22.0, c.y));

    return c;
}

- (UIView *)sheetCard:(NSString *)title height:(CGFloat)height
{
    UIView *root = self.window.rootViewController.view;
    CGRect sb = [UIScreen mainScreen].bounds;
    UIView *dim;
    UIView *card;
    UILabel *t;
    CGFloat w;

    [self closeSheets];

    dim = [[UIView alloc] initWithFrame:sb];
    dim.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.62];
    dim.tag = 9901;
    {
        UITapGestureRecognizer *t = [[UITapGestureRecognizer alloc] initWithTarget:self
                                                                           action:@selector(onDimTap:)];
        t.cancelsTouchesInView = NO;
        [dim addGestureRecognizer:t];
    }
    [root addSubview:dim];

    w = MIN(sb.size.width - 56, 264);
    card = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, height)];
    card.center = [self sheetCenterForSize:card.frame.size];
    card.backgroundColor = [UIColor colorWithRed:0.086 green:0.098 blue:0.118 alpha:0.985];
    card.layer.cornerRadius = 22;
    card.layer.borderWidth = 1.0;
    card.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.08].CGColor;
    card.layer.shadowColor = [UIColor blackColor].CGColor;
    card.layer.shadowOpacity = 0.38;
    card.layer.shadowRadius = 28;
    card.layer.shadowOffset = CGSizeMake(0, 16);
    card.tag = 9902;
    [root addSubview:card];

    t = [self label:title size:15.5 color:[UIColor whiteColor] bold:YES];
    t.textAlignment = NSTextAlignmentLeft;
    t.frame = CGRectMake(18, 0, w - 56, 50);
    [card addSubview:t];

    {
        UIView *line = [[UIView alloc] initWithFrame:CGRectMake(0, 49.5, w, 0.5)];

        line.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.07];
        line.userInteractionEnabled = NO;
        [card addSubview:line];
    }

    [self enableDragResize:card stripHeight:50.0];

    return card;
}

/* 给浮层加上「拖顶部移动 + 双指缩放」，缩放 55% ~ 160% */
- (CGFloat)floatScaleOf:(UIView *)card
{
    NSNumber *v = objc_getAssociatedObject(card, "fscale");

    return v ? v.doubleValue : 1.0;
}

- (void)onFloatPan:(UIPanGestureRecognizer *)g
{
    UIView *strip = g.view;
    UIView *card = objc_getAssociatedObject(strip, "card");
    CGRect sb = [UIScreen mainScreen].bounds;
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

/* 点弹层以外的遮罩 = 关闭，不用非得按按钮 */
- (void)onDimTap:(UITapGestureRecognizer *)g
{
    [self closeSheets];
    _editingStep = nil;

    /* 点空白关掉「添加动作」= 这一次不加，顺便取消分支选中 */
    if (gEditTarget || gEditTargetName) {
        gEditTarget = nil;
        gEditTargetName = nil;
        [self refreshList];
    }
}

- (void)closeSheets
{
    UIView *root = self.window.rootViewController.view;
    for (UIView *v in [root.subviews copy]) {
        if (v.tag == 9901 || v.tag == 9902) {
            [v removeFromSuperview];
        }
    }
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
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];

    b.frame = CGRectMake(12, y, w - 24, sub.length ? 56 : 46);
    b.backgroundColor = color ? color : [UIColor colorWithWhite:1.0 alpha:0.045];
    b.layer.cornerRadius = 14;
    b.layer.borderWidth = 1.0;
    b.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.05].CGColor;
    [b addTarget:self action:@selector(onSheetRow:) forControlEvents:UIControlEventTouchUpInside];
    if (block) objc_setAssociatedObject(b, "blk", block, OBJC_ASSOCIATION_COPY_NONATOMIC);

    if (sub.length) {
        UILabel *l1 = [self label:title size:14.5 color:[UIColor whiteColor] bold:YES];
        UILabel *l2 = [self label:sub size:11 color:[UIColor colorWithWhite:1.0 alpha:0.42] bold:NO];

        l1.frame = CGRectMake(14, 9, w - 52, 20);
        l1.userInteractionEnabled = NO;
        [b addSubview:l1];

        l2.frame = CGRectMake(14, 30, w - 52, 16);
        l2.userInteractionEnabled = NO;
        [b addSubview:l2];
    } else {
        [b setTitle:title forState:UIControlStateNormal];
        [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        b.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    }

    [card addSubview:b];
    return y + b.frame.size.height + 8;
}

- (void)openAuthor
{
    NSURL *u = [NSURL URLWithString:@"https://qm.qq.com/q/oz1a8J2CwE"];

    /* 这条链接是自家按钮要用的，临时放行，拦截开着也能跳 */
    ACAllowOpenURLFor(2.0);
    [[UIApplication sharedApplication] openURL:u options:@{} completionHandler:nil];
}

/* 设置页专用紧凑行：38 高，标题 13 + 小字 9 */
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
    /* 有底色时描边跟着同色走，整行看起来才是一块色板而不是灰条套色 */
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

/* 设置页专用开关行：标题 + 小字 + 右侧 UISwitch，整行点也能切 */
- (CGFloat)switchRowC:(UIView *)host y:(CGFloat)y width:(CGFloat)w
                title:(NSString *)title sub:(NSString *)sub on:(BOOL)on rowTag:(NSInteger)tag
{
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    UILabel *l1, *l2;
    UISwitch *sw;
    CGFloat h = 38.0;

    b.frame = CGRectMake(12, y, w - 24, h);
    b.backgroundColor = [ACCyan() colorWithAlphaComponent:0.16];
    b.layer.cornerRadius = 12;
    b.layer.borderWidth = 1.0;
    b.layer.borderColor = [ACCyan() colorWithAlphaComponent:0.45].CGColor;
    b.tag = tag;
    [b addTarget:self action:@selector(onSwitchRow:) forControlEvents:UIControlEventTouchUpInside];
    [host addSubview:b];

    l1 = [self label:title size:12.5 color:[UIColor whiteColor] bold:YES];
    l1.frame = CGRectMake(14, 4, w - 24 - 82, 17);
    l1.userInteractionEnabled = NO;
    [b addSubview:l1];

    l2 = [self label:sub size:9 color:[UIColor colorWithWhite:1.0 alpha:0.72] bold:NO];
    l2.frame = CGRectMake(14, 21, w - 24 - 82, 13);
    l2.userInteractionEnabled = NO;
    [b addSubview:l2];

    sw = [[UISwitch alloc] initWithFrame:CGRectMake(w - 24 - 60, 4, 51, 31)];
    sw.onTintColor = ACGreen();
    sw.on = on;
    sw.tag = 306;
    sw.transform = CGAffineTransformMakeScale(0.80, 0.80);
    [sw addTarget:self action:@selector(onSwitchRowToggle:) forControlEvents:UIControlEventValueChanged];
    [b addSubview:sw];

    return y + h + 4;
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

    /* 402 = 广告加速；其它都当拦截跳转 */
    if (tag == 402) {
        gAdAccel = sw.on;
        [[NSUserDefaults standardUserDefaults] setBool:sw.on forKey:@"AC_ad_accel"];
        if (sw.on) {
            ACAdSweep();
            [self setHUD:@"广告加速已开，弹广告直接跳过"];
        } else {
            [self setHUD:@"广告加速已关"];
        }
        return;
    }

    gBlockBrowserJump = sw.on;
    [[NSUserDefaults standardUserDefaults] setBool:sw.on forKey:@"AC_block_url"];
    [self setHUD:(sw.on ? @"已拦截浏览器跳转" : @"已放行浏览器跳转")];
}

/* 设置页：标题 + 可上下滑的内容区 + 底部固定「完成」 */
- (void)onSettings
{
    UIView *card, *info;
    UIScrollView *sv;
    UILabel *t, *d, *v;
    CAGradientLayer *g;
    CGFloat w, y, iw, ch;

    w = MIN([UIScreen mainScreen].bounds.size.width - 56, 264);
    card = [self sheetCard:@"设置" height:368];
    iw = w - 24;

    /* 行多了就靠这块滚，不再靠加高卡片 */
    sv = [[UIScrollView alloc] initWithFrame:CGRectMake(0, 50, w, 256)];
    sv.backgroundColor = [UIColor clearColor];
    sv.showsVerticalScrollIndicator = YES;
    sv.alwaysBounceVertical = YES;
    sv.contentInset = UIEdgeInsetsMake(6, 0, 6, 0);
    [card addSubview:sv];

    /* 欢迎卡：压到 86 高 */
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
    y = [self setRowC:sv y:y width:w
                title:@"使用说明"
                  sub:@"识图 / 分支 / 运行 怎么用"
                color:[ACPurple() colorWithAlphaComponent:0.26]
                block:^{ [self showHelp]; }];

    y = [self setRowC:sv y:y width:w
                title:@"联系作者"
                  sub:@"点击直接跳 QQ，反馈问题"
                color:[ACOrange() colorWithAlphaComponent:0.24]
                block:^{ [self openAuthor]; }];

    y = [self setRowC:sv y:y width:w
                title:@"打赏作者"
                  sub:@"请作者喝杯奶茶，微信扫码随意打赏"
                color:[UIColor colorWithRed:1.00 green:0.42 blue:0.52 alpha:0.88]
                block:^{ [self showReward]; }];

    y = [self setRowC:sv y:y width:w
                title:@"更新最新版本"
                  sub:@"暂未开通此功能"
                color:[ACBlue() colorWithAlphaComponent:0.9]
                block:^{ [self onCheckUpdate]; }];

    /* 广告加速跳过开关 */
    y = [self switchRowC:sv y:y width:w
                  title:@"广告加速跳过"
                    sub:@"开屏插屏秒跳，激励视频加速领奖"
                     on:gAdAccel rowTag:402];

    /* 拦截浏览器跳转开关 */
    y = [self switchRowC:sv y:y width:w
                  title:@"拦截浏览器跳转"
                    sub:@"不跳 Safari / App Store"
                     on:gBlockBrowserJump rowTag:401];

    ch = y + 2.0;
    if (ch < 256.0) ch = 256.0;
    sv.contentSize = CGSizeMake(w, ch);

    /* 完成固定贴在卡片底部，不用滚到底才点得到 */
    [self setRowC:card y:314 width:w
            title:@"完成" sub:nil
            color:[ACGreen() colorWithAlphaComponent:0.88]
            block:^{ [self closeSheets]; }];
}

- (void)showReward
{
    UIView *card;
    UILabel *t;
    UIImageView *qr;
    UIButton *b;
    CGFloat w, qw;

    w = MIN([UIScreen mainScreen].bounds.size.width - 56, 264);
    card = [self sheetCard:@"打赏作者" height:452];

    t = [self label:@"感谢支持，扫码随意打赏\n（微信 / 支付宝都能扫）"
               size:11 color:[UIColor colorWithWhite:1.0 alpha:0.55] bold:NO];
    t.numberOfLines = 2;
    t.textAlignment = NSTextAlignmentCenter;
    t.frame = CGRectMake(18, 52, w - 36, 32);
    [card addSubview:t];

    qw = 186.0;
    qr = [[UIImageView alloc] initWithFrame:CGRectMake((w - qw) / 2.0, 88, qw, qw)];
    qr.contentMode = UIViewContentModeScaleAspectFit;
    qr.backgroundColor = [UIColor whiteColor];
    qr.layer.cornerRadius = 12;
    qr.layer.masksToBounds = YES;
    qr.image = gRewardQR;
    [card addSubview:qr];

    t = [self label:(gRewardQR ? @"先「保存图片」，再「打开微信扫一扫」" : @"收款码加载中…")
               size:10 color:[UIColor colorWithWhite:1.0 alpha:0.44] bold:NO];
    t.textAlignment = NSTextAlignmentCenter;
    t.frame = CGRectMake(18, 276, w - 36, 20);
    [card addSubview:t];

    if (!gRewardQR) {
        NSURL *u = [NSURL URLWithString:kACRewardQRURL];
        __weak UIImageView *wQR = qr;
        __weak UILabel *wHint = t;
        __weak typeof(self) weakSelf = self;

        [[[NSURLSession sharedSession] dataTaskWithURL:u
                                     completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
            UIImage *img = (data.length > 512) ? [UIImage imageWithData:data] : nil;

            dispatch_async(dispatch_get_main_queue(), ^{
                if (img) {
                    gRewardQR = img;
                    wQR.image = img;
                    if (weakSelf) wHint.text = @"先「保存图片」，再「打开微信扫一扫」";
                } else {
                    wHint.text = @"收款码链接已失效，把新的二维码图片发给作者更换";
                }
            });
        }] resume];
    }

    b = [self mini:@"保存图片到相册" action:@selector(onSaveRewardQR)];
    b.frame = CGRectMake(18, 302, w - 36, 40);
    b.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightSemibold];
    b.backgroundColor = [ACGreen() colorWithAlphaComponent:0.85];
    [card addSubview:b];

    b = [self mini:@"打开微信扫一扫" action:@selector(onOpenWeChat)];
    b.frame = CGRectMake(18, 348, w - 36, 40);
    b.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightSemibold];
    b.backgroundColor = [ACBlue() colorWithAlphaComponent:0.9];
    [card addSubview:b];

    [self sheetRow:card y:396 width:w
             title:@"关闭" sub:nil
             color:[UIColor colorWithWhite:1.0 alpha:0.13] block:nil];
}

- (void)onSaveRewardQR
{
    NSString *addKey, *roKey;

    if (!gRewardQR) {
        [self setHUD:@"收款码还没加载好，稍等一下"];
        return;
    }

    /* 宿主 App 的 Info.plist 没写相册用途说明的话，直接写相册会被系统判违规闪退，
       所以先看一眼，没有就退到剪贴板 */
    addKey = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"NSPhotoLibraryAddUsageDescription"];
    roKey = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"NSPhotoLibraryUsageDescription"];
    if (![addKey isKindOfClass:[NSString class]] && ![roKey isKindOfClass:[NSString class]]) {
        [UIPasteboard generalPasteboard].image = gRewardQR;
        [self setHUD:@"这个 App 没给相册权限，已复制到剪贴板"];
        return;
    }

    /* 不带回调，避免用多段 selector；顺手再复制一份到剪贴板兜底 */
    [UIPasteboard generalPasteboard].image = gRewardQR;
    UIImageWriteToSavedPhotosAlbum(gRewardQR, nil, nil, NULL);
    [self setHUD:@"已保存到相册，同时复制了一份"];
}

/* 用 Vision 把收款码里的链接解出来（wxp:// 或 https://qr.alipay.com/...） */
- (void)decodeQR:(UIImage *)img done:(void (^)(NSString *payload))done
{
    if (!img.CGImage || !done) return;

    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        NSString *out = nil;
        VNDetectBarcodesRequest *req = [[VNDetectBarcodesRequest alloc] init];
        VNImageRequestHandler *h = [[VNImageRequestHandler alloc] initWithCGImage:img.CGImage
                                                                         options:@{}];
        NSError *err = nil;

        if ([h performRequests:@[req] error:&err]) {
            for (VNObservation *o in req.results) {
                if (![o isKindOfClass:[VNBarcodeObservation class]]) continue;

                NSString *p = [(VNBarcodeObservation *)o payloadStringValue];
                if (p.length > 4) {
                    out = p;
                    break;
                }
            }
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            if (out) gRewardQRPayload = out;
            done(out);
        });
    });
}

/* 打开微信：优先用解出来的收款链接直达，兜底才拉微信首页 */
- (void)onOpenWeChat
{
    /* 只做一件事：跳到微信扫一扫，不再硬解收款码、也不自动存相册 */
    [self openWeChatScan];
}

/* 打开微信并跳到「扫一扫」界面：按可用 scheme 逐个回退 */
- (void)openWeChatScan
{
    NSArray *urls = @[@"weixin://dl/scan", @"weixin://scanqrcode", @"weixin://"];

    [self openFirstURL:urls index:0];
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

- (void)onCheckUpdate
{
    UIView *card;
    UILabel *t;
    CGFloat w;

    w = MIN([UIScreen mainScreen].bounds.size.width - 56, 254);
    card = [self sheetCard:@"更新最新版本" height:186];

    t = [self label:@"暂未开通此功能"
               size:16 color:[UIColor whiteColor] bold:YES];
    t.textAlignment = NSTextAlignmentCenter;
    t.frame = CGRectMake(0, 54, w, 24);
    [card addSubview:t];

    [self sheetRow:card y:100 width:w
             title:@"知道了" sub:nil
             color:[UIColor colorWithWhite:1.0 alpha:0.13] block:nil];
}

- (void)showHelp
{
    UIView *card;
    UILabel *t;
    CGFloat w;
    NSString *txt =
    @"1  「+」加动作：识图 / 点击 / 提示 / 等待\n"
    @"2  识图＝截屏框住目标，命中就点它\n"
    @"3  「如果 / 否则」＝命中、未命中各走一条\n"
    @"4  「▶」循环跑，「−」进删除模式\n"
    @"5  音量+ 开始、音量− 停止\n"
    @"6  「•••」导出 / 导入加密配置\n"
    @"7  面板可拖动、双指缩放，长按卡片排序";

    w = MIN([UIScreen mainScreen].bounds.size.width - 56, 264);
    card = [self sheetCard:@"使用说明" height:252];

    t = [self label:txt size:12 color:[UIColor colorWithWhite:1.0 alpha:0.85] bold:NO];
    t.numberOfLines = 0;
    t.frame = CGRectMake(18, 54, w - 36, 146);
    [card addSubview:t];

    [self sheetRow:card y:198 width:w
             title:@"知道了" sub:nil
             color:[UIColor colorWithWhite:1.0 alpha:0.13] block:nil];
}

/* 添加动作里的小格子：宽 116 / 高 54，两列两行，比原来四行竖排省一半高度 */
- (void)actionTile:(UIView *)card rect:(CGRect)f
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

    l1 = [self label:t size:14.5 color:[UIColor whiteColor] bold:YES];
    l1.textAlignment = NSTextAlignmentCenter;
    l1.frame = CGRectMake(4, 9, f.size.width - 8, 19);
    l1.userInteractionEnabled = NO;
    [btn addSubview:l1];

    l2 = [self label:sub size:9 color:[UIColor colorWithWhite:1.0 alpha:0.74] bold:NO];
    l2.textAlignment = NSTextAlignmentCenter;
    l2.frame = CGRectMake(4, 29, f.size.width - 8, 14);
    l2.userInteractionEnabled = NO;
    [btn addSubview:l2];

    [card addSubview:btn];
}

- (void)onAddAction
{
    UIView *card;
    CGFloat w, iw, tw;

    w = MIN([UIScreen mainScreen].bounds.size.width - 56, 264);
    iw = w - 24;
    tw = (iw - 8) / 2;

    card = [self sheetCard:(gEditTargetName.length > 0
                            ? [NSString stringWithFormat:@"添加到 %@", gEditTargetName]
                            : @"添加动作")
                    height:178];
    [self sheetCloseBtn:card];

    [self actionTile:card rect:CGRectMake(12, 50, tw, 54)
               title:@"识图" sub:@"框选图案识别"
               color:[ACPurple() colorWithAlphaComponent:0.85] block:^{ [self addFind]; }];

    [self actionTile:card rect:CGRectMake(12 + tw + 8, 50, tw, 54)
               title:@"点击" sub:@"点一下记坐标"
               color:[ACBlue() colorWithAlphaComponent:0.85] block:^{ [self addTap]; }];

    [self actionTile:card rect:CGRectMake(12, 112, tw, 54)
               title:@"提示" sub:@"顶部显示文字"
               color:[UIColor colorWithRed:0.28 green:0.66 blue:0.58 alpha:0.85]
               block:^{ [self addText]; }];

    [self actionTile:card rect:CGRectMake(12 + tw + 8, 112, tw, 54)
               title:@"等待" sub:@"暂停 N 秒"
               color:[UIColor colorWithRed:0.96 green:0.64 blue:0.26 alpha:0.85]
               block:^{ [self addWait]; }];
}

- (void)refreshDeleteButton
{
    if (!_delBtn) return;

    _delBtn.backgroundColor = _deleteMode ? ACRedC() : [UIColor colorWithWhite:1.0 alpha:0.07];
    _delBtn.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.09].CGColor;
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

/* 功能页用的彩色渐变行 */
/* 紧凑版彩色行：功能页缩小后使用 */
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

    /* 图标 + 文字整体水平、垂直居中：先量出文字块宽度，再把整组摆到行正中 */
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
            UIImage *img = [UIImage systemImageNamed:sym];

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

- (CGFloat)funcRow:(UIView *)card y:(CGFloat)y width:(CGFloat)w
             title:(NSString *)title sub:(NSString *)sub
            symbol:(NSString *)sym color:(UIColor *)color block:(void (^)(void))block
{
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    CAGradientLayer *g = [CAGradientLayer layer];
    UIImageView *icon = nil;
    UILabel *l1, *l2, *arrow;
    CGFloat rowH = 78.0;

    b.frame = CGRectMake(12, y, w - 24, rowH);
    b.backgroundColor = [color colorWithAlphaComponent:0.16];
    b.layer.cornerRadius = 14;
    b.layer.borderWidth = 1.0;
    b.layer.borderColor = [color colorWithAlphaComponent:0.42].CGColor;
    b.layer.masksToBounds = YES;
    [b addTarget:self action:@selector(onSheetRow:) forControlEvents:UIControlEventTouchUpInside];
    if (block) objc_setAssociatedObject(b, "blk", block, OBJC_ASSOCIATION_COPY_NONATOMIC);

    g.frame = CGRectMake(0, 0, w - 24, rowH);
    g.colors = @[(id)[color colorWithAlphaComponent:0.30].CGColor,
                 (id)[color colorWithAlphaComponent:0.08].CGColor];
    g.startPoint = CGPointMake(0.5, 0.0);
    g.endPoint = CGPointMake(0.5, 1.0);
    [b.layer insertSublayer:g atIndex:0];

    if (@available(iOS 13.0, *)) {
        UIImage *img = [UIImage systemImageNamed:sym];

        if (img) {
            icon = [[UIImageView alloc] initWithImage:img];
            icon.tintColor = color;
            icon.contentMode = UIViewContentModeScaleAspectFit;
            icon.frame = CGRectMake(16, (rowH - 24) / 2.0, 24, 24);
            icon.userInteractionEnabled = NO;
            [b addSubview:icon];
        }
    }

    l1 = [self label:title size:15 color:[UIColor whiteColor] bold:YES];
    l1.frame = CGRectMake(52, 18, w - 24 - 52 - 30, 20);
    l1.userInteractionEnabled = NO;
    [b addSubview:l1];

    l2 = [self label:sub size:11 color:[UIColor colorWithWhite:1.0 alpha:0.55] bold:NO];
    l2.frame = CGRectMake(52, 42, w - 24 - 52 - 30, 16);
    l2.userInteractionEnabled = NO;
    [b addSubview:l2];

    arrow = [self label:@"›" size:17 color:[UIColor colorWithWhite:1.0 alpha:0.35] bold:NO];
    arrow.textAlignment = NSTextAlignmentRight;
    arrow.frame = CGRectMake(w - 24 - 30, 26, 18, 22);
    arrow.userInteractionEnabled = NO;
    [b addSubview:arrow];

    [card addSubview:b];

    (void)icon;
    return y + rowH + 10;
}

- (void)onFunctions
{
    UIView *card;
    UILabel *sec;
    CGFloat w, y;

    w = MIN([UIScreen mainScreen].bounds.size.width - 96, 242);
    card = [self sheetCard:@"配置管理" height:278];

    /* sheetCard 自己按 264 建卡，这里统一压到 w，并把卡重新居中 */
    {
        CGRect cf = card.frame;
        CGRect sb = [UIScreen mainScreen].bounds;

        cf.size.width = w;
        card.frame = cf;
        card.center = [self sheetCenterForSize:cf.size];

        for (UIView *v in card.subviews) {
            CGRect vf = v.frame;

            if (vf.size.height <= 1.0 && vf.size.width > w - 1.0) {
                vf.size.width = w;          /* 顶部那条分隔线跟着改宽 */
                v.frame = vf;
            } else if (vf.size.width > w - 1.0) {
                vf.size.width = w - 40.0;   /* 标题之类按新宽度收一下 */
                v.frame = vf;
            }
        }
    }

    {
        UIButton *x = [UIButton buttonWithType:UIButtonTypeCustom];

        [x setTitle:@"✕" forState:UIControlStateNormal];
        [x setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.90] forState:UIControlStateNormal];
        x.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
        x.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.12];
        x.layer.cornerRadius = 15;
        x.frame = CGRectMake(w - 46, 11, 30, 30);
        [x addTarget:self action:@selector(onCloseSheetBtn:) forControlEvents:UIControlEventTouchUpInside];
        [card addSubview:x];
        [card bringSubviewToFront:x];
    }

    (void)sec;

    y = 56;
    y = [self funcRowS:card y:y width:w
                title:@"配置管理"
                  sub:@"查看、加载或删除配置"
               symbol:@"folder.fill"
                color:[UIColor colorWithRed:0.32 green:0.78 blue:0.45 alpha:1.0]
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
            block:^{ [self showConfigs:NO]; }];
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

        /* 分享面板要挂在能成为 key 的窗口上才正常显示 */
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
        BOOL ok = NO;

        gAllowWindowKey = NO;
        if (appWin) [appWin makeKeyWindow];

        if (u && [u startAccessingSecurityScopedResource]) {
            raw = [NSData dataWithContentsOfURL:u];
            [u stopAccessingSecurityScopedResource];
            ok = raw ? ACInstallExportData(raw) : NO;
        }

        if (ok) {
            [self refreshList];
            [self setHUD:@"已导入加密脚本"];
        } else if (u) {
            [self setHUD:@"导入失败：不是有效的加密脚本"];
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

    /* 悬浮窗默认不是 key window，文件选择器弹不出来，临时抢一下 */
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
    NSString *p;

    [self stopIfRunning];
    p = ACWriteExportFile();

    if (!p) {
        [self setHUD:@"导出失败"];
        return;
    }

    /* 分享面板在 App 自己的窗口里，位置比我们的悬浮窗低；
       先把面板收起来，免得挡住分享界面 */
    _panelOpen = NO;
    _panel.hidden = YES;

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

    w = MIN([UIScreen mainScreen].bounds.size.width - 56, 264);
    hh = 52 + (manage ? 64 : 0) + 64 + items.count * 64 + 62;
    if (items.count == 0) hh += 44;
    if (hh > [UIScreen mainScreen].bounds.size.height - 60) {
        hh = [UIScreen mainScreen].bounds.size.height - 60;
    }

    card = [self sheetCard:(manage ? @"配置管理" : @"导入配置") height:hh];

    y = 52;
    if (manage) {
        y = [self sheetRow:card y:y width:w
                     title:@"保存当前为新配置"
                       sub:@"相当于先导出一份留档"
                     color:[ACGreen() colorWithAlphaComponent:0.85]
                     block:^{
            NSString *p = ACSaveConfigFile();
            [self setHUD:p ? @"已保存新配置" : @"保存失败"];
            [self showConfigs:YES];
        }];
    }

    y = [self sheetRow:card y:y width:w
                 title:@"从文件导入"
                   sub:@"选一个 .eyac 加密脚本（QQ / 微信存到「文件」）"
                 color:[ACBlue() colorWithAlphaComponent:0.85]
                 block:^{ [self onImportFile]; }];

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
    [self stopHoldTimers];

    [_mask removeFromSuperview];
    _mask = nil;
    _band = nil;

    [_pickCard removeFromSuperview];
    _pickCard = nil;
    _pickPreview = nil;
    _pickPos = nil;

    [_tapCard removeFromSuperview];
    _tapCard = nil;
    [_tapMark removeFromSuperview];
    _tapMark = nil;
    _tapPos = nil;
}

- (void)makeMask
{
    UIWindow *win = self.window;
    CGRect sb = [UIScreen mainScreen].bounds;
    UIView *root = win.rootViewController.view;
    UILabel *hint;

    [self removeMask];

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

/* 框选/取点结束后把面板与悬浮窗恢复回来，避免停在“没有面板”的状态 */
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
        _panel.alpha = 1.0;
    }

    [self raiseOverlay];
}

- (void)pickPointThen:(void (^)(CGPoint))done
{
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

- (void)onMaskTap:(UITapGestureRecognizer *)g
{
    CGPoint p = [g locationInView:_mask];

    /* 记住落点，先不移交，进入方向键微调 */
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
    CGRect sb = [UIScreen mainScreen].bounds;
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
    _tapCard.backgroundColor = [UIColor colorWithRed:0.086 green:0.098 blue:0.118 alpha:0.985];
    _tapCard.layer.cornerRadius = 20;
    _tapCard.layer.borderWidth = 1.0;
    _tapCard.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.08].CGColor;
    _tapCard.layer.shadowColor = [UIColor blackColor].CGColor;
    _tapCard.layer.shadowOpacity = 0.38;
    _tapCard.layer.shadowRadius = 26;
    _tapCard.layer.shadowOffset = CGSizeMake(0, 14);
    [root addSubview:_tapCard];

    t = [self label:@"点击位置" size:16 color:[UIColor whiteColor] bold:YES];
    t.textAlignment = NSTextAlignmentLeft;
    t.frame = CGRectMake(20, 12, w - 40, 22);
    [_tapCard addSubview:t];

    hint = [self label:@"点方向键微调，蓝圈就是实际落点" size:10.5
                color:[UIColor colorWithWhite:1.0 alpha:0.42] bold:NO];
    hint.textAlignment = NSTextAlignmentLeft;
    hint.frame = CGRectMake(20, 36, w - 40, 14);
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
    CGRect sb = [UIScreen mainScreen].bounds;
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

- (void)holdPickBegan:(UILongPressGestureRecognizer *)g
{
    UIButton *b = (UIButton *)g.view;

    if (g.state == UIGestureRecognizerStateBegan) {
        [self stopHoldTimers];
        [self nudgePick:b];

        __weak typeof(self) ws = self;
        __weak UIButton *wb = b;
        NSTimer *tm = [NSTimer timerWithTimeInterval:0.05 repeats:YES
                                                block:^(NSTimer *t) {
            __strong typeof(ws) ss = ws;
            UIButton *bb = wb;
            if (!ss || !bb) { [t invalidate]; return; }
            [ss nudgePick:bb];
        }];
        gPickNudgeTimer = tm;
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
    [self setHUD:@"已取消，坐标没变"];
}

- (void)confirmTapPoint:(UIButton *)btn
{
    void (^done)(CGPoint) = _tapDone;
    CGPoint p = _tapPoint;

    [self removeMask];
    _tapDone = nil;

    if (done) done(p);
}

- (void)pickRectThen:(void (^)(CGRect))done
{
    _pickDone = [done copy];
    _pickShot = nil;
    [self hidePanelForPick];

    /* 等面板真的收下去，再截图，否则模板里会混进我们自己的界面 */
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.08 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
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

    _band = [[UIView alloc] initWithFrame:CGRectZero];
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
    [_mask addGestureRecognizer:pan];
}

- (void)onMaskPan:(UIPanGestureRecognizer *)g
{
    CGRect sb = [UIScreen mainScreen].bounds;
    CGPoint p = [g locationInView:_mask];
    CGFloat grab = 26.0;
    CGRect r;
    int k;

    if (g.state == UIGestureRecognizerStateBegan) {
        _dragStart = p;
        _pickMode = 0;

        if (_pickRect.size.width > 1 || _pickRect.size.height > 1) {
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
            _band.frame = CGRectMake(p.x, p.y, 0, 0);
        }
        return;
    }

    if (g.state == UIGestureRecognizerStateChanged) {
        if (_pickMode == 0) {
            _band.frame = CGRectMake(MIN(_dragStart.x, p.x), MIN(_dragStart.y, p.y),
                                     fabs(p.x - _dragStart.x), fabs(p.y - _dragStart.y));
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

            if (_pickCorner == 0) { x1 = MIN(p.x, x2 - 8.0); y1 = MIN(p.y, y2 - 8.0); }
            else if (_pickCorner == 1) { x2 = MAX(p.x, x1 + 8.0); y1 = MIN(p.y, y2 - 8.0); }
            else if (_pickCorner == 2) { x1 = MIN(p.x, x2 - 8.0); y2 = MAX(p.y, y1 + 8.0); }
            else { x2 = MAX(p.x, x1 + 8.0); y2 = MAX(p.y, y1 + 8.0); }

            r = CGRectMake(x1, y1, x2 - x1, y2 - y1);
        }

        _pickRect = r;
        _band.frame = r;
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

/* 四个角点跟着当前框走 */
- (void)movePickCorners
{
    CGPoint cs[4];
    int k;

    if (_pickRect.size.width < 1 && _pickRect.size.height < 1) {
        for (k = 0; k < 4; k++) {
            UIView *h = [_mask viewWithTag:91 + k];
            if (h) h.hidden = YES;
        }
        return;
    }

    cs[0] = CGPointMake(CGRectGetMinX(_pickRect), CGRectGetMinY(_pickRect));
    cs[1] = CGPointMake(CGRectGetMaxX(_pickRect), CGRectGetMinY(_pickRect));
    cs[2] = CGPointMake(CGRectGetMinX(_pickRect), CGRectGetMaxY(_pickRect));
    cs[3] = CGPointMake(CGRectGetMaxX(_pickRect), CGRectGetMaxY(_pickRect));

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
    CGRect sb = [UIScreen mainScreen].bounds;

    if (r.size.width < 8 || r.size.height < 8) {
        UILabel *h = (UILabel *)[_mask viewWithTag:999];
        if (h) h.text = @"框太小了，重新拖一个";
        return;
    }

    if (r.origin.x < 0) r.origin.x = 0;
    if (r.origin.y < 0) r.origin.y = 0;
    if (CGRectGetMaxX(r) > sb.size.width) r.origin.x = sb.size.width - r.size.width;
    if (CGRectGetMaxY(r) > sb.size.height) r.origin.y = sb.size.height - r.size.height;

    _pickRect = r;
    if (!_pickCard) [self buildPickCard];
    [self refreshPickPreview];
}

- (UIButton *)padBtn:(NSString *)glyph tag:(NSInteger)tag action:(SEL)sel
{
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];

    [b setTitle:glyph forState:UIControlStateNormal];
    [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:19 weight:UIFontWeightMedium];
    b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.14];
    b.layer.cornerRadius = 10;
    b.tag = tag;
    [b addTarget:self action:sel forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (void)buildPickCard
{
    CGRect sb = [UIScreen mainScreen].bounds;
    UIView *root = self.window.rootViewController.view;
    CGFloat w = MIN(sb.size.width - 40, 268);
    CGFloat h = 346;
    CGFloat cx = sb.size.width / 2.0;
    CGFloat y0 = sb.size.height - h - 26;
    UIView *card, *pvBox;
    UILabel *t, *hint, *pos;
    UIImageView *pv;
    UIButton *up, *left, *down, *right, *cancel, *ok;
    CGFloat bw = (w - 24 - 10) / 2.0;

    [_pickCard removeFromSuperview];

    if (y0 < 40) y0 = 40;

    card = [[UIView alloc] initWithFrame:CGRectMake((sb.size.width - w) / 2.0, y0, w, h)];
    card.backgroundColor = [UIColor colorWithRed:0.086 green:0.098 blue:0.118 alpha:0.985];
    card.layer.cornerRadius = 20;
    card.layer.borderWidth = 1.0;
    card.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.08].CGColor;
    card.layer.shadowColor = [UIColor blackColor].CGColor;
    card.layer.shadowOpacity = 0.38;
    card.layer.shadowRadius = 26;
    card.layer.shadowOffset = CGSizeMake(0, 14);
    _pickCard = card;
    [root addSubview:card];

    t = [self label:@"搜索区域" size:16 color:[UIColor whiteColor] bold:YES];
    t.textAlignment = NSTextAlignmentLeft;
    t.frame = CGRectMake(20, 12, w - 40, 22);
    [card addSubview:t];

    hint = [self label:@"点方向键微调，拖标题可移窗、双指可缩放"
                 size:10.5 color:[UIColor colorWithWhite:1.0 alpha:0.42] bold:NO];
    hint.textAlignment = NSTextAlignmentLeft;
    hint.frame = CGRectMake(20, 36, w - 40, 14);
    [card addSubview:hint];

    [self enableDragResize:card stripHeight:54.0];

    pvBox = [[UIView alloc] initWithFrame:CGRectMake((w - 108) / 2.0, 58, 108, 108)];
    pvBox.backgroundColor = [UIColor whiteColor];
    pvBox.layer.cornerRadius = 6;
    pvBox.layer.masksToBounds = YES;
    pvBox.layer.borderWidth = 2.0;
    pvBox.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.85].CGColor;
    [card addSubview:pvBox];

    pv = [[UIImageView alloc] initWithFrame:CGRectMake(2, 2, 104, 104)];
    pv.contentMode = UIViewContentModeScaleAspectFit;
    pv.backgroundColor = [UIColor whiteColor];
    _pickPreview = pv;
    [pvBox addSubview:pv];

    pos = [self label:@"" size:10.5 color:[UIColor colorWithWhite:1.0 alpha:0.55] bold:NO];
    pos.textAlignment = NSTextAlignmentCenter;
    pos.frame = CGRectMake(0, 170, w, 14);
    _pickPos = pos;
    [card addSubview:pos];

    /* 方向键按卡片自身中心居中，不用屏幕中心 */
    {
        CGFloat mid = w / 2.0 - 22.0;

        up = [self padBtn:@"↑" tag:1 action:@selector(nudgePick:)];
        up.frame = CGRectMake(mid, 192, 44, 44);
        [self attachHoldRepeat:up action:@selector(holdPickBegan:)];
        [card addSubview:up];

        left = [self padBtn:@"←" tag:2 action:@selector(nudgePick:)];
        left.frame = CGRectMake(mid - 54, 242, 44, 44);
        [self attachHoldRepeat:left action:@selector(holdPickBegan:)];
        [card addSubview:left];

        down = [self padBtn:@"↓" tag:3 action:@selector(nudgePick:)];
        down.frame = CGRectMake(mid, 242, 44, 44);
        [self attachHoldRepeat:down action:@selector(holdPickBegan:)];
        [card addSubview:down];

        right = [self padBtn:@"→" tag:4 action:@selector(nudgePick:)];
        right.frame = CGRectMake(mid + 54, 242, 44, 44);
        [self attachHoldRepeat:right action:@selector(holdPickBegan:)];
        [card addSubview:right];
    }

    cancel = [self padBtn:@"取消" tag:0 action:@selector(cancelPick:)];
    cancel.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    cancel.frame = CGRectMake(12, 296, bw, 42);
    [card addSubview:cancel];

    ok = [self padBtn:@"确定" tag:0 action:@selector(confirmPick:)];
    ok.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightBold];
    ok.backgroundColor = ACBlue();
    ok.frame = CGRectMake(12 + bw + 10, 296, bw, 42);
    [card addSubview:ok];
}

- (void)refreshPickPreview
{
    CGRect sb = [UIScreen mainScreen].bounds;
    CGFloat s = ACScreenScale();
    CGRect px;
    CGImageRef cg;
    UIImage *crop;

    (void)sb;
    _band.frame = _pickRect;
    [self movePickCorners];

    if (_pickPos) {
        _pickPos.text = [NSString stringWithFormat:@"x %.0f   y %.0f   %.0f × %.0f",
                         _pickRect.origin.x, _pickRect.origin.y,
                         _pickRect.size.width, _pickRect.size.height];
    }

    if (!_pickShot || !_pickPreview) return;

    px = CGRectMake(_pickRect.origin.x * s, _pickRect.origin.y * s,
                    _pickRect.size.width * s, _pickRect.size.height * s);
    cg = CGImageCreateWithImageInRect(_pickShot.CGImage, px);
    if (!cg) return;
    crop = [UIImage imageWithCGImage:cg scale:1.0 orientation:UIImageOrientationUp];
    CGImageRelease(cg);
    _pickPreview.image = crop;
}

- (void)nudgePick:(UIButton *)b
{
    CGRect sb = [UIScreen mainScreen].bounds;
    CGRect r = _pickRect;
    CGFloat step = 2.0;

    if (b.tag == 1) r.origin.y -= step;
    else if (b.tag == 2) r.origin.x -= step;
    else if (b.tag == 3) r.origin.y += step;
    else if (b.tag == 4) r.origin.x += step;

    if (r.origin.x < 0) r.origin.x = 0;
    if (r.origin.y < 0) r.origin.y = 0;
    if (CGRectGetMaxX(r) > sb.size.width) r.origin.x = sb.size.width - r.size.width;
    if (CGRectGetMaxY(r) > sb.size.height) r.origin.y = sb.size.height - r.size.height;

    _pickRect = r;
    [self refreshPickPreview];
}

- (void)cancelPick:(UIButton *)b
{
    [_pickCard removeFromSuperview];
    _pickCard = nil;
    _pickPreview = nil;
    _pickPos = nil;
    _pickShot = nil;
    _pickDone = nil;

    [self removeMask];
    _pickingRect = NO;
    [self restoreOverlayAfterPick];
    [self setHUD:@"已取消框选"];
}

- (void)confirmPick:(UIButton *)b
{
    CGRect r = _pickRect;
    void (^done)(CGRect) = (void (^)(CGRect))_pickDone;

    [_pickCard removeFromSuperview];
    _pickCard = nil;
    _pickPreview = nil;
    _pickPos = nil;
    _pickShot = nil;
    _pickDone = nil;

    [self removeMask];
    _pickingRect = NO;

    if (done) done(r);
}

#pragma mark 音量键快捷键

/* 激活音频会话 + 静音循环播放，让 outputVolume 的 KVO 能收到硬件按键 */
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

    /* Ambient：可与别的 App 的音频混音，不会把用户正在听的歌掐掉 */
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
    [p play];
    _volPlayer = (id)p;
    return YES;
}

- (void)teardownVolumeAudio
{
    if (!_volPlayer) return;

    [(id<ACVolPlayerProto>)_volPlayer stop];
    _volPlayer = nil;
}

/* 兜底：私有接口改不了系统音量时，才退到 MPVolumeView 的滑块 */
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

/* 系统音量通知：走 AVSystemController 的私有通知中心，
   这是唯一不依赖音频会话、按下就有回调的通道 */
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
    if (_volSelfSet) return;              /* 自己刚拉过音量，忽略这次回调 */

    reason = [ui objectForKey:@"AVSystemController_AudioVolumeChangeReasonNotificationParameter"];
    /* 只认硬件按键造成的音量变化；切歌、插拔耳机、系统自己调的都跳过 */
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

- (BOOL)volKeysOn
{
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"AC_vol_keys"];
}

/* 用 KVO 监听 AVAudioSession.outputVolume：不碰私有 API，
   音量键按下时系统音量变化会推过来，用变大/变小判断是「+」还是「−」 */
- (void)volumeKeys:(BOOL)on
{
    id session = nil;
    Class cls;

    if (on) {
        if (_volSession) return;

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

        /* 关键：音频会话必须真的激活、并且有音频在播，outputVolume 的 KVO 才会跟着硬件键变化。
           这里放一段音量 0 的静音循环，会话保持活跃但不出声 */
        [self prepareVolumeAudio];

        /* 主通道：AVSystemController 的私有通知 */
        [self installSystemVolumeObserver];

        /* 音量正好在顶格或底格时，再按同方向的键系统音量不会变，
           回调自然就收不到（表现就是"按了没反应"），先把音量拉到中间 */
        if (_volLast >= 0.985 || _volLast <= 0.015) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                [self normalizeSystemVolume:self->_volLast];
            });
        }

        NSLog(@"[AutoClicker] 音量键快捷键已开启");
    } else if (_volSession) {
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

/* 音量贴到顶/底时把系统音量拉回 0.5，保证下一次按键仍能触发 */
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
    if (_pickingRect || _mask) return;   /* 正在框选就别抢按键 */
    {
        /* 只有「编辑小窗」开着时才拦，免得拖滑块时误触发运行；
           常规弹层（设置 / 功能 / 打赏 / 配置）不再拦，按了就有反应 */
        UIView *root = self.window.rootViewController.view;
        for (UIView *sv in root.subviews) {
            if (sv.tag == 7777 || sv.tag == 8888) {
                [self setHUD:@"先关掉当前编辑窗口"];
                return;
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
    [self updateRunBtn];
    [self setHUD:@"运行中，循环执行"];

    /* 跑起来就把面板收起来，免得挡住要点的界面；
       点悬浮球可再次打开，按「■」停止 */
    _panelOpen = NO;
    _panel.hidden = YES;
    [self closeSheets];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        while (gRunning) {
            CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();

            if (!ACExecSteps(gScript, 0)) break;

            /* 整条脚本跑得比 30ms 还快，说明几乎没有耗时动作，
               这里补一点间隔，避免空转 100% CPU 导致发烫、掉帧、被系统回收 */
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

#pragma mark - 入口

__attribute__((constructor))
static void AutoClickerInit(void)
{
    static int tries = 0;

    /* 反调试：有调试器 attach 上来就让进程自己退出，挡掉动态分析 */
    ptrace(PT_DENY_ATTACH, 0, 0, 0);

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        ACManager *m = [ACManager shared];
        [m setup];
        if (!m.window && tries++ < 6) {
            AutoClickerInit();
        }
    });
}