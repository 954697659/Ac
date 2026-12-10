//
//  Tweak.m
//  AutoClicker —— 免越狱「识图 / 点击 / 等待」脚本式连点器
//
//  动作模型：
//    识图   绑定一张模板图 + 阈值，命中后可选自动点击图像中心；
//           自带「成功分支」与「失败分支」，两条分支里可以继续挂
//           点击 / 等待 / 识图，可无限嵌套。
//    点击   固定屏幕坐标。
//    等待   毫秒数。
//
//  执行：主流程顺序执行，识图按结果走对应分支，走完继续往下；
//        整条脚本跑完自动从头循环，直到手动停止。
//

#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <unistd.h>
#import <stdlib.h>
#import <math.h>

#import "Matcher.h"

#pragma mark - 常量与全局状态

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

#pragma mark - 点击注入（免越狱可行通道）

/* 依次尝试：
   1) 命中视图或祖先里有 UIControl（按钮/开关/滑块）→ 直接派发 action
   2) 合成触摸直接投递给命中视图
   3) 再往父视图投一次
   返回一句诊断，便于排查。 */
static NSString *ACInjectTapAt(CGPoint p)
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

    usleep(35 * 1000);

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
        (void)ACInjectTapAt(p);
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
    } else if ([type isEqualToString:@"tap"]) {
        d[@"x"] = @0;
        d[@"y"] = @0;
    } else if ([type isEqualToString:@"wait"]) {
        d[@"ms"] = @500;
    }
    return d;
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
    [gScript writeToFile:ACScriptPath() atomically:YES];
}

static void ACLoadScript(void)
{
    id raw;
    NSMutableArray *out;

    if (gScript) return;
    raw = ACDeepMutable([NSArray arrayWithContentsOfFile:ACScriptPath()]);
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
    ACDoClick(p);
}

static BOOL ACExecFind(NSDictionary *step, int depth)
{
    NSString *image = step[@"image"];
    double thresh = step[@"thresh"] ? [step[@"thresh"] doubleValue] : kDefaultThreshold;
    BOOL clickAfter = step[@"click"] ? [step[@"click"] boolValue] : YES;
    UIImage *shot;
    UIImage *timg;
    uint8_t *sbuf = NULL, *tbuf = NULL;
    int sw = 0, sh = 0, tw = 0, th = 0;
    MatchHit hits[8];
    int n = 0;
    BOOL hitOK = NO;

    if (![image isKindOfClass:[NSString class]] || image.length == 0) {
        ACNotify(@"识图：未绑定图片，走失败分支");
    } else {
        shot = ACSnapshotSync();
        timg = [UIImage imageWithContentsOfFile:[ACDir() stringByAppendingPathComponent:image]];

        if (shot && timg) {
            sbuf = ACGrayBuffer(shot, &sw, &sh);
            tbuf = ACGrayBuffer(timg, &tw, &th);
        }
        if (sbuf && tbuf && tw > 2 && th > 2) {
            n = MatchTemplateGray(sbuf, sw, sh, tbuf, tw, th, thresh, hits, 8);
            hitOK = (n > 0);
            if (hitOK && clickAfter) {
                CGFloat s = ACScreenScale();
                CGPoint p = CGPointMake((hits[0].x + tw / 2.0) / s,
                                        (hits[0].y + th / 2.0) / s);
                ACDoClick(p);
                ACNotify([NSString stringWithFormat:@"识图命中 %.2f → 点击 (%.0f,%.0f)",
                          hits[0].score, p.x, p.y]);
            } else if (hitOK) {
                ACNotify([NSString stringWithFormat:@"识图命中 %.2f", hits[0].score]);
            } else {
                ACNotify([NSString stringWithFormat:@"识图未命中（阈值 %.2f）", thresh]);
            }
        } else {
            ACNotify(@"识图：截图或模板读取失败");
        }
        if (sbuf) free(sbuf);
        if (tbuf) free(tbuf);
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

            if ([type isEqualToString:@"tap"]) {
                ACExecTap(step);
                ACNotify([NSString stringWithFormat:@"点击 (%.0f,%.0f)",
                          [step[@"x"] doubleValue], [step[@"y"] doubleValue]]);
            } else if ([type isEqualToString:@"wait"]) {
                int ms = (int)[step[@"ms"] integerValue];
                if (ms < 0) ms = 0;
                ACNotify([NSString stringWithFormat:@"等待 %d ms", ms]);
                if (!ACWait(ms)) return NO;
            } else if ([type isEqualToString:@"find"]) {
                if (!ACExecFind(step, depth)) return NO;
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
    return NO;
}
@end

#pragma mark - 主控制器

@interface ACManager : NSObject
@property (nonatomic, strong) UIWindow *window;
- (void)setup;
- (void)setHUD:(NSString *)text;
@end

@implementation ACManager {
    UIView        *_ball;
    UIView        *_panel;
    UIScrollView  *_scroll;
    UIView        *_holder;
    UILabel       *_tip;
    UIButton      *_runBtn;
    UIView        *_mask;
    UIView        *_band;
    CGPoint        _dragStart;
    BOOL           _panelOpen;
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

    [self buildBall];
    [self buildPanel];
    [self refreshList];

    NSLog(@"[AutoClicker] 已加载");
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
    w.windowLevel = UIWindowLevelAlert + 50;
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
    UILabel *icon;
    UIPanGestureRecognizer *pan;
    UITapGestureRecognizer *tap;

    _ball = [[UIView alloc] initWithFrame:CGRectMake(sb.size.width - 58, sb.size.height * 0.42, 48, 48)];
    _ball.backgroundColor = [UIColor colorWithWhite:0.06 alpha:0.92];
    _ball.layer.cornerRadius = 24;
    _ball.layer.borderWidth = 1.0;
    _ball.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.22].CGColor;
    _ball.layer.shadowColor = [UIColor blackColor].CGColor;
    _ball.layer.shadowOpacity = 0.35;
    _ball.layer.shadowRadius = 8;
    _ball.layer.shadowOffset = CGSizeMake(0, 2);
    _ball.userInteractionEnabled = YES;

    icon = [[UILabel alloc] initWithFrame:_ball.bounds];
    icon.text = @"点";
    icon.textColor = [UIColor colorWithRed:0.42 green:0.62 blue:1.0 alpha:1.0];
    icon.font = [UIFont boldSystemFontOfSize:17];
    icon.textAlignment = NSTextAlignmentCenter;
    icon.userInteractionEnabled = NO;
    [_ball addSubview:icon];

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

- (void)buildPanel
{
    CGRect sb = [UIScreen mainScreen].bounds;
    CGFloat w, h;
    UIVisualEffectView *blur;
    UIView *header;
    UILabel *title;
    UIButton *close;
    UIView *bar;
    UIButton *b1, *b2, *b3;
    CGFloat barY;

    w = MIN(sb.size.width - 28, 400);
    h = MIN(sb.size.height * 0.66, 560);

    _panel = [[UIView alloc] initWithFrame:CGRectMake((sb.size.width - w) / 2, (sb.size.height - h) / 2, w, h)];
    _panel.layer.cornerRadius = 18;
    _panel.layer.masksToBounds = YES;
    _panel.layer.borderWidth = 1.0;
    _panel.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.14].CGColor;
    _panel.hidden = YES;

    blur = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleDark]];
    blur.frame = _panel.bounds;
    blur.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [_panel addSubview:blur];

    header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, 46)];
    [_panel addSubview:header];

    title = [self label:@"连点脚本" size:15 color:[UIColor whiteColor] bold:YES];
    title.frame = CGRectMake(16, 0, 180, 46);
    [header addSubview:title];

    close = [UIButton buttonWithType:UIButtonTypeSystem];
    [close setTitle:@"✕" forState:UIControlStateNormal];
    [close setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.6] forState:UIControlStateNormal];
    close.titleLabel.font = [UIFont systemFontOfSize:16];
    close.frame = CGRectMake(w - 46, 4, 38, 38);
    [close addTarget:self action:@selector(togglePanel) forControlEvents:UIControlEventTouchUpInside];
    [header addSubview:close];

    _scroll = [[UIScrollView alloc] initWithFrame:CGRectMake(0, 46, w, h - 46 - 78)];
    _scroll.showsVerticalScrollIndicator = YES;
    _scroll.alwaysBounceVertical = YES;
    [_panel addSubview:_scroll];

    _holder = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, 1)];
    [_scroll addSubview:_holder];

    barY = h - 78;
    bar = [[UIView alloc] initWithFrame:CGRectMake(0, barY, w, 78)];
    [_panel addSubview:bar];

    _tip = [self label:@"点「+」添加动作" size:11 color:[UIColor colorWithWhite:1.0 alpha:0.55] bold:NO];
    _tip.frame = CGRectMake(16, 0, w - 32, 16);
    _tip.numberOfLines = 1;
    [bar addSubview:_tip];

    b1 = [self button:@"+ 识图" action:@selector(addFind)];
    b2 = [self button:@"+ 点击" action:@selector(addTap)];
    b3 = [self button:@"+ 等待" action:@selector(addWait)];

    _runBtn = [self button:@"▶  运行" action:@selector(onRun)];
    _runBtn.backgroundColor = [UIColor colorWithRed:0.18 green:0.52 blue:0.96 alpha:1.0];

    b1.frame = CGRectMake(16, 22, (w - 56) / 4.0, 40);
    b2.frame = CGRectMake(16 + (w - 56) / 4.0 + 8, 22, (w - 56) / 4.0, 40);
    b3.frame = CGRectMake(16 + ((w - 56) / 4.0 + 8) * 2, 22, (w - 56) / 4.0, 40);
    _runBtn.frame = CGRectMake(w - 16 - (w - 56) / 4.0 - 30, 22, (w - 56) / 4.0 + 30, 40);

    [bar addSubview:b1];
    [bar addSubview:b2];
    [bar addSubview:b3];
    [bar addSubview:_runBtn];

    [self.window.rootViewController.view addSubview:_panel];
    [self layoutPanel];
}

- (void)layoutPanel
{
    CGRect sb = [UIScreen mainScreen].bounds;
    CGRect f = _panel.frame;
    f.origin.x = (sb.size.width - f.size.width) / 2;
    f.origin.y = (sb.size.height - f.size.height) / 2;
    _panel.frame = f;
}

- (void)togglePanel
{
    _panelOpen = !_panelOpen;
    _panel.hidden = !_panelOpen;
    if (_panelOpen) [self refreshList];
}

- (void)setHUD:(NSString *)text
{
    _tip.text = text;
}

- (void)updateRunBtn
{
    [_runBtn setTitle:(gRunning ? @"■  停止" : @"▶  运行") forState:UIControlStateNormal];
    _runBtn.backgroundColor = gRunning
        ? [UIColor colorWithRed:0.80 green:0.24 blue:0.24 alpha:1.0]
        : [UIColor colorWithRed:0.18 green:0.52 blue:0.96 alpha:1.0];
}

#pragma mark 列表渲染

- (UIColor *)colorForType:(NSString *)type
{
    if ([type isEqualToString:@"find"]) return [UIColor colorWithRed:0.56 green:0.36 blue:0.96 alpha:1.0];
    if ([type isEqualToString:@"tap"])  return [UIColor colorWithRed:0.18 green:0.55 blue:0.94 alpha:1.0];
    return [UIColor colorWithRed:0.94 green:0.63 blue:0.13 alpha:1.0];
}

- (NSString *)titleForStep:(NSDictionary *)step
{
    NSString *type = step[@"type"];

    if ([type isEqualToString:@"find"]) {
        NSString *img = step[@"image"];
        NSString *imgName = (img && [img isKindOfClass:[NSString class]] && img.length > 0) ? @"已选图" : @"未选图";
        return [NSString stringWithFormat:@"识图 · %.2f · %@",
                [step[@"thresh"] doubleValue], imgName];
    }
    if ([type isEqualToString:@"tap"]) {
        return [NSString stringWithFormat:@"点击 · (%.0f, %.0f)",
                [step[@"x"] doubleValue], [step[@"y"] doubleValue]];
    }
    return [NSString stringWithFormat:@"等待 · %ld ms", (long)[step[@"ms"] integerValue]];
}

- (void)refreshList
{
    CGFloat y = 8;
    CGFloat w = _scroll.bounds.size.width;

    for (UIView *v in [_holder.subviews copy]) {
        [v removeFromSuperview];
    }
    y = [self renderSteps:gScript depth:0 y:y width:w];

    _holder.frame = CGRectMake(0, 0, w, MAX(y + 8, _scroll.bounds.size.height));
    _scroll.contentSize = CGSizeMake(w, MAX(y + 8, _scroll.bounds.size.height));

    if (gEditTargetName) {
        _tip.text = [NSString stringWithFormat:@"下一个动作 → %@", gEditTargetName];
    } else {
        _tip.text = gRunning ? @"运行中，循环执行" : @"点「+」添加动作";
    }
}

- (CGFloat)renderSteps:(NSArray *)steps depth:(int)depth y:(CGFloat)y width:(CGFloat)w
{
    NSInteger i;

    if (![steps isKindOfClass:[NSArray class]]) return y;
    if (depth > kMaxDepth) return y;

    for (i = 0; i < (NSInteger)steps.count; i++) {
        NSMutableDictionary *step = steps[(NSUInteger)i];
        NSString *type;
        UIView *card;
        UIView *dot;
        UILabel *lab;
        UIButton *del;
        CGFloat indent;
        CGFloat cardW;

        if (![step isKindOfClass:[NSDictionary class]]) continue;

        type = step[@"type"];
        indent = 12 + depth * 14.0;
        cardW = w - indent - 12;

        card = [[UIView alloc] initWithFrame:CGRectMake(indent, y, cardW, 44)];
        card.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.07];
        card.layer.cornerRadius = 11;
        card.tag = (NSInteger)(1000 + i);
        [_holder addSubview:card];

        dot = [[UIView alloc] initWithFrame:CGRectMake(10, 15, 14, 14)];
        dot.backgroundColor = [self colorForType:type];
        dot.layer.cornerRadius = 7;
        dot.userInteractionEnabled = NO;
        [card addSubview:dot];

        lab = [self label:[self titleForStep:step] size:12.5 color:[UIColor whiteColor] bold:NO];
        lab.frame = CGRectMake(32, 0, cardW - 76, 44);
        lab.userInteractionEnabled = NO;
        [card addSubview:lab];

        del = [UIButton buttonWithType:UIButtonTypeSystem];
        [del setTitle:@"✕" forState:UIControlStateNormal];
        [del setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.4] forState:UIControlStateNormal];
        del.titleLabel.font = [UIFont systemFontOfSize:13];
        del.frame = CGRectMake(cardW - 40, 2, 38, 40);
        del.tag = (NSInteger)(5000 + i);
        [del addTarget:self action:@selector(onDeleteRow:) forControlEvents:UIControlEventTouchUpInside];
        [card addSubview:del];

        {
            UITapGestureRecognizer *t = [[UITapGestureRecognizer alloc] initWithTarget:self
                                                                               action:@selector(onTapRow:)];
            t.cancelsTouchesInView = NO;
            [card addGestureRecognizer:t];
            card.tag = (NSInteger)(1000 + i);
            objc_setAssociatedObject(card, "arr", steps, OBJC_ASSOCIATION_ASSIGN);
            objc_setAssociatedObject(del, "arr", steps, OBJC_ASSOCIATION_ASSIGN);
            objc_setAssociatedObject(card, "step", step, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }

        y += 44 + 6;

        if ([type isEqualToString:@"find"]) {
            y = [self renderBranch:step[@"ok"] name:@"成功分支" key:@"ok" y:y width:w depth:depth parent:step];
            y = [self renderBranch:step[@"fail"] name:@"失败分支" key:@"fail" y:y width:w depth:depth parent:step];
        }
    }
    return y;
}

- (CGFloat)renderBranch:(NSArray *)branch name:(NSString *)name key:(NSString *)key
                      y:(CGFloat)y width:(CGFloat)w depth:(int)depth parent:(NSMutableDictionary *)parent
{
    UIView *bar;
    UILabel *lab;
    UIButton *add;
    CGFloat indent = 12 + depth * 14.0 + 14.0;
    CGFloat barW = w - indent - 12;
    BOOL targeted = (gEditTarget && (id)gEditTarget == (id)branch);

    bar = [[UIView alloc] initWithFrame:CGRectMake(indent, y, barW, 26)];
    [_holder addSubview:bar];

    lab = [self label:[NSString stringWithFormat:@"%@ · %lu 个动作",
                       name, (unsigned long)[branch count]]
                size:11
               color:[UIColor colorWithWhite:1.0 alpha:0.5]
                bold:NO];
    lab.frame = CGRectMake(2, 0, barW - 44, 26);
    [bar addSubview:lab];

    add = [UIButton buttonWithType:UIButtonTypeSystem];
    [add setTitle:@"+ 加到这条分支" forState:UIControlStateNormal];
    add.titleLabel.font = [UIFont systemFontOfSize:10.5];
    [add setTitleColor:(targeted ? [UIColor colorWithRed:0.40 green:0.78 blue:1.0 alpha:1.0]
                                 : [UIColor colorWithWhite:1.0 alpha:0.45])
              forState:UIControlStateNormal];
    add.frame = CGRectMake(barW - 108, 0, 108, 26);
    add.contentHorizontalAlignment = UIControlContentHorizontalAlignmentRight;
    objc_setAssociatedObject(add, "branch", branch, OBJC_ASSOCIATION_ASSIGN);
    objc_setAssociatedObject(add, "branchName", name, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [add addTarget:self action:@selector(onTargetBranch:) forControlEvents:UIControlEventTouchUpInside];
    [bar addSubview:add];

    y += 26;

    return [self renderSteps:branch depth:depth + 1 y:y width:w];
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
    [self stopIfRunning];

    if ([type isEqualToString:@"find"]) {
        [self editFind:step];
    } else if ([type isEqualToString:@"tap"]) {
        [self editTap:step];
    } else {
        [self editWait:step];
    }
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

        [[self addTarget] addObject:step];
        gEditTarget = nil;
        gEditTargetName = nil;
        ACSaveScript();
        [self refreshList];
        [self setHUD:[NSString stringWithFormat:@"已添加点击 (%.0f,%.0f)", p.x, p.y]];
    }];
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
    [self setHUD:@"已添加等待，可调时长"];
    [self editWait:step];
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

    w = MIN(sb.size.width - 76, 306);
    card = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, h)];
    card.center = CGPointMake(sb.size.width / 2.0, sb.size.height / 2.0);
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

- (UILabel *)editorValueLabel
{
    return (UILabel *)[self.window.rootViewController.view viewWithTag:101];
}

- (void)editFind:(NSMutableDictionary *)step
{
    UIView *card;
    CGFloat w;
    UILabel *val;
    UILabel *cap;
    UIButton *minus;
    UIButton *plus;
    UIButton *clickBtn;
    UIButton *reimg;
    UIButton *done;

    _editingStep = step;
    card = [self openEditor:@"识图动作" height:282];
    w = card.frame.size.width;

    val = [self label:[NSString stringWithFormat:@"%.2f", [step[@"thresh"] doubleValue]]
                size:24 color:[UIColor whiteColor] bold:YES];
    val.textAlignment = NSTextAlignmentCenter;
    val.frame = CGRectMake((w - 120) / 2, 46, 120, 32);
    val.tag = 101;
    [card addSubview:val];

    cap = [self label:@"匹配阈值 · 越高越严格" size:10.5 color:[UIColor colorWithWhite:1.0 alpha:0.5] bold:NO];
    cap.textAlignment = NSTextAlignmentCenter;
    cap.frame = CGRectMake(0, 80, w, 14);
    [card addSubview:cap];

    minus = [self mini:@"− 0.01" action:@selector(onFindMinus:)];
    minus.frame = CGRectMake(18, 100, 76, 34);
    [card addSubview:minus];

    plus = [self mini:@"+ 0.01" action:@selector(onFindPlus:)];
    plus.frame = CGRectMake(w - 94, 100, 76, 34);
    [card addSubview:plus];

    clickBtn = [self mini:([step[@"click"] boolValue] ? @"命中后：点击图像 ✓" : @"命中后：只识别不点击")
                  action:@selector(onFindToggleClick:)];
    clickBtn.frame = CGRectMake(18, 146, w - 36, 36);
    clickBtn.tag = 102;
    [card addSubview:clickBtn];

    reimg = [self mini:@"重新框选图片" action:@selector(onFindRepick:)];
    reimg.frame = CGRectMake(18, 190, w - 36, 36);
    [card addSubview:reimg];

    done = [self mini:@"完成" action:@selector(onDone:)];
    done.frame = CGRectMake(18, 234, w - 36, 34);
    done.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.20];
    [card addSubview:done];
}

- (void)onDone:(UIButton *)sender
{
    [self closeEditors];
    _editingStep = nil;
}

- (void)onFindMinus:(UIButton *)sender
{
    double v = [_editingStep[@"thresh"] doubleValue] - 0.01;
    if (v < 0.50) v = 0.50;
    _editingStep[@"thresh"] = @(v);
    [self editorValueLabel].text = [NSString stringWithFormat:@"%.2f", v];
    ACSaveScript();
    [self refreshList];
}

- (void)onFindPlus:(UIButton *)sender
{
    double v = [_editingStep[@"thresh"] doubleValue] + 0.01;
    if (v > 1.00) v = 1.00;
    _editingStep[@"thresh"] = @(v);
    [self editorValueLabel].text = [NSString stringWithFormat:@"%.2f", v];
    ACSaveScript();
    [self refreshList];
}

- (void)onFindToggleClick:(UIButton *)sender
{
    BOOL on = ![_editingStep[@"click"] boolValue];
    _editingStep[@"click"] = @(on);
    [sender setTitle:(on ? @"命中后：点击图像 ✓" : @"命中后：只识别不点击")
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
        if (!shot || rect.size.width < 8 || rect.size.height < 8) {
            [self setHUD:@"框选太小，已取消"];
            return;
        }

        cg = CGImageCreateWithImageInRect(shot.CGImage,
                                          CGRectMake(rect.origin.x * s, rect.origin.y * s,
                                                     rect.size.width * s, rect.size.height * s));
        if (!cg) return;
        crop = [UIImage imageWithCGImage:cg scale:s orientation:UIImageOrientationUp];
        CGImageRelease(cg);

        png = UIImagePNGRepresentation(crop);
        name = [NSString stringWithFormat:@"tpl_%ld.png", (long)[[NSDate date] timeIntervalSince1970]];
        if (png && [png writeToFile:[ACDir() stringByAppendingPathComponent:name] atomically:YES]) {
            step[@"image"] = name;
            ACSaveScript();
            [self refreshList];
            [self setHUD:@"图片已更新"];
        } else {
            [self setHUD:@"模板保存失败"];
        }
    }];
}

- (void)editTap:(NSMutableDictionary *)step
{
    [self closeEditors];
    [self pickPointThen:^(CGPoint p) {
        step[@"x"] = @(p.x);
        step[@"y"] = @(p.y);
        ACSaveScript();
        [self refreshList];
        [self setHUD:[NSString stringWithFormat:@"已改为 (%.0f,%.0f)", p.x, p.y]];
    }];
}

- (void)editWait:(NSMutableDictionary *)step
{
    UIView *card;
    CGFloat w;
    UILabel *val;
    UILabel *cap;
    UIButton *minus;
    UIButton *plus;
    UIButton *done;
    NSArray *presets;
    CGFloat pw;
    NSUInteger i;

    _editingStep = step;
    card = [self openEditor:@"等待动作" height:248];
    w = card.frame.size.width;

    val = [self label:[NSString stringWithFormat:@"%ld ms", (long)[step[@"ms"] integerValue]]
                size:24 color:[UIColor whiteColor] bold:YES];
    val.textAlignment = NSTextAlignmentCenter;
    val.frame = CGRectMake(0, 46, w, 32);
    val.tag = 101;
    [card addSubview:val];

    cap = [self label:@"每步之间的停顿" size:10.5 color:[UIColor colorWithWhite:1.0 alpha:0.5] bold:NO];
    cap.textAlignment = NSTextAlignmentCenter;
    cap.frame = CGRectMake(0, 80, w, 14);
    [card addSubview:cap];

    minus = [self mini:@"− 100" action:@selector(onWaitMinus:)];
    minus.frame = CGRectMake(18, 100, 76, 34);
    [card addSubview:minus];

    plus = [self mini:@"+ 100" action:@selector(onWaitPlus:)];
    plus.frame = CGRectMake(w - 94, 100, 76, 34);
    [card addSubview:plus];

    presets = @[@300, @500, @1000, @2000];
    pw = (w - 36 - 3 * 6) / 4.0;
    for (i = 0; i < presets.count; i++) {
        UIButton *p = [self mini:[NSString stringWithFormat:@"%@", presets[i]]
                          action:@selector(onWaitPreset:)];
        p.tag = [presets[i] integerValue];
        p.frame = CGRectMake(18 + i * (pw + 6), 146, pw, 34);
        [card addSubview:p];
    }

    done = [self mini:@"完成" action:@selector(onDone:)];
    done.frame = CGRectMake(18, 190, w - 36, 34);
    done.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.20];
    [card addSubview:done];
}

- (void)onWaitMinus:(UIButton *)sender
{
    NSInteger ms = [_editingStep[@"ms"] integerValue] - 100;
    if (ms < 0) ms = 0;
    _editingStep[@"ms"] = @(ms);
    [self editorValueLabel].text = [NSString stringWithFormat:@"%ld ms", (long)ms];
    ACSaveScript();
    [self refreshList];
}

- (void)onWaitPlus:(UIButton *)sender
{
    NSInteger ms = [_editingStep[@"ms"] integerValue] + 100;
    if (ms > 60000) ms = 60000;
    _editingStep[@"ms"] = @(ms);
    [self editorValueLabel].text = [NSString stringWithFormat:@"%ld ms", (long)ms];
    ACSaveScript();
    [self refreshList];
}

- (void)onWaitPreset:(UIButton *)sender
{
    NSInteger ms = sender.tag;
    _editingStep[@"ms"] = @(ms);
    [self editorValueLabel].text = [NSString stringWithFormat:@"%ld ms", (long)ms];
    ACSaveScript();
    [self refreshList];
}

#pragma mark 遮罩取点 / 框选

- (void)removeMask
{
    [_mask removeFromSuperview];
    _mask = nil;
    _band = nil;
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

- (void)pickPointThen:(void (^)(CGPoint))done
{
    UITapGestureRecognizer *tap;

    [self makeMask];
    tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(onMaskTap:)];
    objc_setAssociatedObject(_mask, "done", done, OBJC_ASSOCIATION_COPY_NONATOMIC);
    [_mask addGestureRecognizer:tap];
    [self setHUD:@"点屏幕上要点击的位置"];
}

- (void)onMaskTap:(UITapGestureRecognizer *)g
{
    void (^done)(CGPoint) = objc_getAssociatedObject(_mask, "done");
    CGPoint p = [g locationInView:_mask];

    [self removeMask];
    if (done) done(p);
}

- (void)pickRectThen:(void (^)(CGRect))done
{
    UIPanGestureRecognizer *pan;
    CGRect sb = [UIScreen mainScreen].bounds;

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
        h.text = @"在要识别的图案上拖出一个框";
    }

    pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onMaskPan:)];
    objc_setAssociatedObject(_mask, "done", done, OBJC_ASSOCIATION_COPY_NONATOMIC);
    [_mask addGestureRecognizer:pan];
    (void)sb;
    [self setHUD:@"拖一个框框住要识别的图案"];
}

- (void)onMaskPan:(UIPanGestureRecognizer *)g
{
    CGPoint p = [g locationInView:_mask];
    CGRect r;

    if (g.state == UIGestureRecognizerStateBegan) {
        _dragStart = p;
        _band.frame = CGRectMake(p.x, p.y, 0, 0);
        return;
    }
    if (g.state == UIGestureRecognizerStateChanged) {
        r = CGRectMake(MIN(_dragStart.x, p.x), MIN(_dragStart.y, p.y),
                       fabs(p.x - _dragStart.x), fabs(p.y - _dragStart.y));
        _band.frame = r;
        return;
    }
    if (g.state == UIGestureRecognizerStateEnded ||
        g.state == UIGestureRecognizerStateCancelled) {
        void (^done)(CGRect) = objc_getAssociatedObject(_mask, "done");
        r = CGRectMake(MIN(_dragStart.x, p.x), MIN(_dragStart.y, p.y),
                       fabs(p.x - _dragStart.x), fabs(p.y - _dragStart.y));
        [self removeMask];
        _pickingRect = NO;
        if (done) done(r);
    }
}

#pragma mark 运行

- (void)stopIfRunning
{
    if (gRunning) {
        gRunning = NO;
        [self updateRunBtn];
        [self setHUD:@"已停止"];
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

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        while (gRunning) {
            if (!ACExecSteps(gScript, 0)) break;
        }
        gRunning = NO;
        dispatch_async(dispatch_get_main_queue(), ^{
            [self updateRunBtn];
            [self setHUD:@"已停止"];
        });
    });
}

@end

#pragma mark - 入口

__attribute__((constructor))
static void AutoClickerInit(void)
{
    static int tries = 0;

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        ACManager *m = [ACManager shared];
        [m setup];
        if (!m.window && tries++ < 6) {
            AutoClickerInit();
        }
    });
}