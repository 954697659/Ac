//
//  Tweak.m
//  AutoClicker —— 免越狱连点器 / 识图点击 dylib
//
//  用法：编译成 AutoClicker.dylib，用「全能签 → 注入第三方库」注入到目标 App。
//        注入后 App 内出现悬浮球，点开即可配置连点与找图点击。
//
//  说明：本 dylib 运行在目标 App 自己的进程里，因此只能在该 App 内点击。
//

#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <mach/mach_time.h>
#import <mach/mach.h>
#import <unistd.h>
#import <stdlib.h>
#import <math.h>

#import "Matcher.h"

#pragma mark - 可调参数

static const NSTimeInterval kDefaultInterval = 0.60;   // 每步默认间隔（秒）
static const double         kDefaultThreshold = 0.86;  // 识图默认相似度阈值

#pragma mark - 全局状态

static BOOL        gRunning   = NO;   // 是否正在跑
static int         gMode      = 0;    // 0=坐标连点  1=识图点击
static int         gBackend   = 1;    // 0=IOHIDEvent  1=UIKit 合成触摸
static double      gInterval  = kDefaultInterval;
static int         gJitter    = 0;    // 点击随机抖动半径（点）

static NSMutableArray *gPoints    = nil;  // NSValue(CGPoint)
static NSMutableArray *gTemplates = nil;  // NSDictionary {path, thr, ox, oy, name}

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
    return [UIScreen mainScreen].scale > 0 ? [UIScreen mainScreen].scale : 2.0;
}

/* 截取 App 主窗口画面（不含本工具的悬浮层） */
static UIImage *ACSnapshot(void)
{
    UIWindow *key = ACKeyWindow();
    if (!key) return nil;
    CGRect r = key.bounds;
    if (r.size.width < 1.0 || r.size.height < 1.0) return nil;

    UIGraphicsBeginImageContextWithOptions(r.size, NO, ACScreenScale());
    BOOL ok = [key drawViewHierarchyInRect:r afterScreenUpdates:NO];
    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return ok ? img : nil;
}

/* UIImage -> 单通道灰度缓冲（caller 负责 free） */
static uint8_t *ACGrayBuffer(UIImage *img, int *outW, int *outH)
{
    CGImageRef cg = img.CGImage;
    int w, h;
    uint8_t *buf;
    CGColorSpaceRef cs;
    CGContextRef ctx;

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
    /* 先铺白底，避免带透明通道的模板被当成纯黑 */
    CGContextSetGrayFillColor(ctx, 1.0, 1.0);
    CGContextFillRect(ctx, CGRectMake(0, 0, w, h));
    CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), cg);
    CGContextRelease(ctx);
    CGColorSpaceRelease(cs);

    *outW = w;
    *outH = h;
    return buf;
}

static NSString *ACTemplateDir(void)
{
    NSString *docs = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    NSString *dir = [docs stringByAppendingPathComponent:@"AutoClicker"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:NULL];
    return dir;
}

#pragma mark - 点击注入 A：IOHIDEvent（系统级 HID 事件）

typedef struct __IOHIDEvent         *IOHIDEventRef;
typedef struct __IOHIDEventSystemClient *IOHIDEventSystemClientRef;
typedef double IOHIDFloat;

static IOHIDEventSystemClientRef gHIDClient = NULL;
static IOHIDEventRef (*pCreateFinger)(CFAllocatorRef, uint64_t, uint32_t, uint32_t, uint32_t,
                                      IOHIDFloat, IOHIDFloat, IOHIDFloat,
                                      IOHIDFloat, IOHIDFloat,
                                      boolean_t, boolean_t, uint32_t) = NULL;
static void (*pSetInt)(IOHIDEventRef, uint32_t, CFIndex) = NULL;
static IOHIDEventSystemClientRef (*pClientCreate)(CFAllocatorRef) = NULL;
static void (*pClientSchedule)(IOHIDEventSystemClientRef, CFRunLoopRef, CFStringRef) = NULL;
static void (*pClientDispatch)(IOHIDEventSystemClientRef, IOHIDEventRef) = NULL;

static void ACHIDLoad(void)
{
    static BOOL loaded = NO;
    void *ikit;

    if (loaded) return;
    loaded = YES;

    ikit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW);
    if (!ikit) {
        NSLog(@"[AutoClicker] IOKit 载入失败，HID 注入不可用");
        return;
    }
    pCreateFinger  = (void *)dlsym(ikit, "IOHIDEventCreateDigitizerFingerEvent");
    pSetInt        = (void *)dlsym(ikit, "IOHIDEventSetIntegerValue");
    pClientCreate  = (void *)dlsym(ikit, "IOHIDEventSystemClientCreate");
    pClientSchedule= (void *)dlsym(ikit, "IOHIDEventSystemClientScheduleWithRunLoop");
    pClientDispatch= (void *)dlsym(ikit, "IOHIDEventSystemClientDispatchEvent");

    NSLog(@"[AutoClicker] HID 符号: finger=%p dispatch=%p", pCreateFinger, pClientDispatch);
}

static BOOL ACHIDReady(void)
{
    ACHIDLoad();
    return (pCreateFinger && pClientDispatch && pClientCreate && pClientSchedule);
}

static void ACHIDEnsureClient(void)
{
    if (gHIDClient) return;
    if (!pClientCreate || !pClientSchedule) return;
    gHIDClient = pClientCreate(kCFAllocatorDefault);
    if (gHIDClient) {
        pClientSchedule(gHIDClient, CFRunLoopGetMain(), kCFRunLoopDefaultMode);
    }
}

static void ACHIDTapAt(CGPoint pt)
{
    uint64_t now;
    IOHIDEventRef ev;

    if (!ACHIDReady()) return;
    ACHIDEnsureClient();
    if (!gHIDClient) return;

    now = mach_absolute_time();

    /* 手指按下 */
    ev = pCreateFinger(kCFAllocatorDefault, now, 0, 1,
                       0x3 /*Range|Touch*/, pt.x, pt.y, 0.0, 0.0, 0.0, 1, 1, 0);
    if (ev) {
        if (pSetInt) pSetInt(ev, 0x000B0016 /*IsDisplayIntegrated*/, 1);
        pClientDispatch(gHIDClient, ev);
        CFRelease(ev);
    }

    usleep(35 * 1000);

    /* 手指抬起 */
    ev = pCreateFinger(kCFAllocatorDefault, mach_absolute_time(), 0, 1,
                       0x0, pt.x, pt.y, 0.0, 0.0, 0.0, 0, 0, 0);
    if (ev) {
        if (pSetInt) pSetInt(ev, 0x000B0016, 1);
        pClientDispatch(gHIDClient, ev);
        CFRelease(ev);
    }
}

#pragma mark - 点击注入 B：UIKit 合成触摸（进程内，兼容性最好）

/* 单键 KVC 赋值：某个 key 在当前系统不存在时只跳过它，不中断整个过程 */
static BOOL ACSetKey(id obj, NSString *key, id value)
{
    @try {
        [obj setValue:value forKey:key];
        return YES;
    } @catch (NSException *e) {
        return NO;
    }
}

/* 打一次点击，并返回一句诊断，用来看清是哪一环断的。
   依次尝试三条通道：
   1) 命中视图或祖先里有 UIControl（按钮/开关/滑块）→ 直接派发 action，最可靠
   2) 直接把 touchesBegan / touchesEnded 投给命中视图
   3) 命中视图是容器时，往父视图再投一次 */
static NSString *ACInjectTapAt(CGPoint p)
{
    UIWindow *win = ACKeyWindow();
    UIView *hit;
    UIView *v;
    UIControl *ctrl = nil;
    UITouch *t;
    UIEvent *ev;
    NSSet *tset;
    NSValue *loc = [NSValue valueWithCGPoint:p];
    BOOL located = NO;
    NSMutableString *diag = [NSMutableString string];

    if (!win) return @"诊断：拿不到 App 窗口";

    hit = [win hitTest:p withEvent:nil];
    if (!hit) return @"诊断：坐标处没有视图";

    [diag appendFormat:@"命中 %@", NSStringFromClass([hit class])];

    for (v = hit; v; v = v.superview) {
        if ([v isKindOfClass:[UIControl class]]) { ctrl = (UIControl *)v; break; }
    }
    if (ctrl) {
        @try {
            [ctrl sendActionsForControlEvents:UIControlEventTouchDown];
            [ctrl sendActionsForControlEvents:UIControlEventTouchUpInside];
        } @catch (NSException *e) { }
        [diag appendFormat:@" → 已派发 %@", NSStringFromClass([ctrl class])];
        return diag;
    }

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

    {
        UIView *up = hit.superview;
        if (up) {
            @try {
                [up touchesBegan:tset withEvent:ev];
                [up touchesEnded:tset withEvent:ev];
            } @catch (NSException *e) { }
        }
    }

    [diag appendFormat:@" → 投递%@", located ? @"(有坐标)" : @"(坐标未写入)"];
    return diag;
}

static void ACUIKitTapAt(CGPoint p)
{
    (void)ACInjectTapAt(p);
}

#pragma mark - 统一点击入口

static void ACDoClick(CGPoint p)
{
    if (gBackend == 0) {
        dispatch_async(dispatch_get_main_queue(), ^{
            ACHIDTapAt(p);
        });
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            ACUIKitTapAt(p);
        });
    }
}

#pragma mark - 穿透视图（不遮挡目标 App 的触摸）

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

#pragma mark - 穿透窗口

@interface ACPassWindow : UIWindow
@end

@implementation ACPassWindow

/* 关键修复：透明悬浮窗若把「自己」当成命中目标，就会吞掉整屏触摸，
   下面的 App 窗口收不到任何点击，表现就是 App 卡死。
   这里让窗口自身不参与命中，触摸会继续下发给 App 的窗口。 */
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event
{
    UIView *v = [super hitTest:point withEvent:event];
    if (v == self) return nil;
    if (v == self.rootViewController.view) return nil;
    return v;
}

/* 不抢 key window，保证 App 的输入框、键盘照常工作 */
- (BOOL)canBecomeKeyWindow
{
    return NO;
}

@end

#pragma mark - 主控制器

@interface ACManager : NSObject
@property (nonatomic, strong) UIWindow *overlayWindow;
@end

@implementation ACManager {
    UIWindow *_window;
    UIView   *_ball;
    UIView   *_panel;
    UILabel  *_title;
    UILabel  *_hud;
    UIButton *_runBtn;
    UIButton *_modeBtn;
    UIButton *_backendBtn;
    UIButton *_intervalBtn;
    UIView   *_mask;          // 取点 / 框选用的全屏遮罩
    UIView   *_rubberBand;    // 框选时的选框
    CGPoint   _dragStart;
    BOOL      _panelOpen;
}

+ (instancetype)shared
{
    static ACManager *s = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [[ACManager alloc] init]; });
    return s;
}

#pragma mark 初始化

- (void)setup
{
    if (_window) return;
    if (![self buildWindow]) return;

    [self loadConfig];
    [self buildBall];
    [self buildPanel];
    [self updateUI];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(onBackground)
                                                 name:UIApplicationDidEnterBackgroundNotification
                                               object:nil];
    NSLog(@"[AutoClicker] 已加载，悬浮球就位");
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

    _window = w;
    self.overlayWindow = w;
    return YES;
}

- (void)onBackground
{
    if (gRunning) [self stop];
}

#pragma mark 悬浮球

- (void)buildBall
{
    UIView *root = _window.rootViewController.view;
    CGRect sb = [UIScreen mainScreen].bounds;

    _ball = [[UIView alloc] initWithFrame:CGRectMake(sb.size.width - 58, sb.size.height * 0.42, 46, 46)];
    _ball.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.55];
    _ball.layer.cornerRadius = 23;
    _ball.layer.borderWidth = 1.0;
    _ball.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.35].CGColor;
    _ball.userInteractionEnabled = YES;

    UILabel *icon = [[UILabel alloc] initWithFrame:_ball.bounds];
    icon.text = @"点";
    icon.textColor = [UIColor whiteColor];
    icon.font = [UIFont boldSystemFontOfSize:17];
    icon.textAlignment = NSTextAlignmentCenter;
    icon.userInteractionEnabled = NO;
    [_ball addSubview:icon];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onBallPan:)];
    [_ball addGestureRecognizer:pan];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(togglePanel)];
    [_ball addGestureRecognizer:tap];

    [root addSubview:_ball];
}

- (void)onBallPan:(UIPanGestureRecognizer *)g
{
    CGPoint d = [g translationInView:_window];
    CGRect f = _ball.frame;
    f.origin.x += d.x;
    f.origin.y += d.y;

    CGRect sb = [UIScreen mainScreen].bounds;
    if (f.origin.x < 0) f.origin.x = 0;
    if (f.origin.y < 24) f.origin.y = 24;
    if (CGRectGetMaxX(f) > sb.size.width) f.origin.x = sb.size.width - f.size.width;
    if (CGRectGetMaxY(f) > sb.size.height - 24) f.origin.y = sb.size.height - 24 - f.size.height;

    _ball.frame = f;
    [g setTranslation:CGPointZero inView:_window];
    [self layoutPanel];
}

#pragma mark 控制面板

- (UIButton *)makeButton:(NSString *)title action:(SEL)sel
{
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    b.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
    b.layer.cornerRadius = 6;
    b.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [b setTitle:title forState:UIControlStateNormal];
    b.contentEdgeInsets = UIEdgeInsetsMake(6, 8, 6, 8);
    [b addTarget:self action:sel forControlEvents:UIControlEventTouchUpInside];
    b.translatesAutoresizingMaskIntoConstraints = NO;
    [b.heightAnchor constraintEqualToConstant:30].active = YES;
    return b;
}

- (void)buildPanel
{
    UIView *root = _window.rootViewController.view;

    _panel = [[UIView alloc] initWithFrame:CGRectZero];
    _panel.backgroundColor = [UIColor colorWithWhite:0.06 alpha:0.94];
    _panel.layer.cornerRadius = 12;
    _panel.layer.borderWidth = 1.0;
    _panel.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.15].CGColor;
    _panel.hidden = YES;

    _title = [[UILabel alloc] init];
    _title.text = @"连点器";
    _title.textColor = [UIColor whiteColor];
    _title.font = [UIFont boldSystemFontOfSize:14];

    _hud = [[UILabel alloc] init];
    _hud.textColor = [UIColor colorWithWhite:0.75 alpha:1.0];
    _hud.font = [UIFont systemFontOfSize:11];
    _hud.numberOfLines = 0;

    _runBtn      = [self makeButton:@"开始" action:@selector(onRun)];
    _modeBtn     = [self makeButton:@"坐标" action:@selector(onMode)];
    _backendBtn  = [self makeButton:@"UIKit" action:@selector(onBackend)];
    _intervalBtn = [self makeButton:@"0.60s" action:@selector(onInterval)];

    UIButton *pick  = [self makeButton:@"+ 取点" action:@selector(onPickPoint)];
    UIButton *tpl   = [self makeButton:@"框选模板" action:@selector(onPickTemplate)];
    UIButton *clear = [self makeButton:@"清空" action:@selector(onClear)];
    UIButton *test  = [self makeButton:@"测试点击" action:@selector(onTestTap)];

    UIStackView *row1 = [[UIStackView alloc] initWithArrangedSubviews:@[_runBtn, _modeBtn]];
    UIStackView *row2 = [[UIStackView alloc] initWithArrangedSubviews:@[_intervalBtn, _backendBtn]];
    UIStackView *row3 = [[UIStackView alloc] initWithArrangedSubviews:@[pick, tpl]];
    UIStackView *row4 = [[UIStackView alloc] initWithArrangedSubviews:@[clear, test]];
    for (UIStackView *s in @[row1, row2, row3, row4]) {
        s.axis = UILayoutConstraintAxisHorizontal;
        s.distribution = UIStackViewDistributionFillEqually;
        s.spacing = 6;
    }

    UIStackView *col = [[UIStackView alloc] initWithArrangedSubviews:@[_title, _hud, row1, row2, row3, row4]];
    col.axis = UILayoutConstraintAxisVertical;
    col.spacing = 6;
    col.translatesAutoresizingMaskIntoConstraints = NO;
    [_panel addSubview:col];

    [NSLayoutConstraint activateConstraints:@[
        [col.topAnchor constraintEqualToAnchor:_panel.topAnchor constant:10],
        [col.bottomAnchor constraintEqualToAnchor:_panel.bottomAnchor constant:-10],
        [col.leadingAnchor constraintEqualToAnchor:_panel.leadingAnchor constant:10],
        [col.trailingAnchor constraintEqualToAnchor:_panel.trailingAnchor constant:-10],
        [_panel.widthAnchor constraintEqualToConstant:184],
    ]];

    [root addSubview:_panel];
    [self layoutPanel];
}

- (void)layoutPanel
{
    if (!_panel) return;
    CGRect sb = [UIScreen mainScreen].bounds;
    CGSize fit = [_panel systemLayoutSizeFittingSize:CGSizeMake(184, UILayoutFittingCompressedSize.height)];

    CGFloat w = 184;
    CGFloat h = fit.height > 0 ? fit.height : 240;
    CGFloat x = CGRectGetMinX(_ball.frame) - w - 8;
    CGFloat y = CGRectGetMidY(_ball.frame) - h / 2;

    if (x < 8) x = CGRectGetMaxX(_ball.frame) + 8;
    if (x + w > sb.size.width - 8) x = sb.size.width - 8 - w;
    if (y < 40) y = 40;
    if (y + h > sb.size.height - 40) y = sb.size.height - 40 - h;

    _panel.frame = CGRectMake(x, y, w, h);
}

- (void)togglePanel
{
    _panelOpen = !_panelOpen;
    _panel.hidden = !_panelOpen;
    if (_panelOpen) {
        [self layoutPanel];
        [self updateUI];
    }
}

- (void)updateUI
{
    dispatch_async(dispatch_get_main_queue(), ^{
        [_runBtn setTitle:(gRunning ? @"停止" : @"开始") forState:UIControlStateNormal];
        _runBtn.backgroundColor = gRunning
            ? [UIColor colorWithRed:0.75 green:0.20 blue:0.20 alpha:1.0]
            : [UIColor colorWithWhite:1.0 alpha:0.10];

        [_modeBtn setTitle:(gMode == 0 ? @"坐标" : @"识图") forState:UIControlStateNormal];
        [_backendBtn setTitle:(gBackend == 0 ? @"HID" : @"UIKit") forState:UIControlStateNormal];
        [_intervalBtn setTitle:[NSString stringWithFormat:@"%.2fs", gInterval] forState:UIControlStateNormal];

        NSString *state = gRunning ? @"运行中" : @"已停止";
        _hud.text = [NSString stringWithFormat:@"%@ · 点 %lu · 图 %lu\n抖动 ±%d",
                     state,
                     (unsigned long)gPoints.count,
                     (unsigned long)gTemplates.count,
                     gJitter];
    });
}

#pragma mark 按钮动作

- (void)onRun
{
    if (gRunning) {
        [self stop];
    } else {
        [self start];
    }
}

- (void)onMode
{
    gMode = (gMode == 0) ? 1 : 0;
    [self saveConfig];
    [self updateUI];
}

- (void)onBackend
{
    gBackend = (gBackend == 0) ? 1 : 0;
    [self saveConfig];
    [self updateUI];
}

- (void)onInterval
{
    gInterval += 0.2;
    if (gInterval > 2.01) gInterval = 0.2;
    [self saveConfig];
    [self updateUI];
}

- (void)onClear
{
    [gPoints removeAllObjects];
    [gTemplates removeAllObjects];
    [self saveConfig];
    [self updateUI];
}

- (void)onTestTap
{
    CGPoint p;
    NSString *diag;

    if (gPoints.count > 0) {
        p = [(NSValue *)gPoints[0] CGPointValue];
    } else {
        CGRect sb = [UIScreen mainScreen].bounds;
        p = CGPointMake(sb.size.width / 2, sb.size.height / 2);
    }

    diag = ACInjectTapAt(p);
    self->_hud.text = [NSString stringWithFormat:@"%.0f,%.0f\n%@", p.x, p.y, diag];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ [self updateUI]; });
}

#pragma mark 取点

- (void)onPickPoint
{
    [self showMaskWithPrompt:@"点一下要连点的位置"];
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(onMaskTap:)];
    [_mask addGestureRecognizer:tap];
    [self hidePanelTemporarily];
}

- (void)onMaskTap:(UITapGestureRecognizer *)g
{
    CGPoint p = [g locationInView:_mask];
    [gPoints addObject:[NSValue valueWithCGPoint:p]];
    [self removeMask];
    [self saveConfig];
    [self updateUI];
    [self restorePanel];
}

#pragma mark 框选模板

- (void)onPickTemplate
{
    [self showMaskWithPrompt:@"按住拖动，框出要识别的图标/按钮"];
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onMaskPan:)];
    [_mask addGestureRecognizer:pan];

    _rubberBand = [[UIView alloc] initWithFrame:CGRectZero];
    _rubberBand.backgroundColor = [UIColor colorWithRed:0.2 green:0.7 blue:1.0 alpha:0.25];
    _rubberBand.layer.borderWidth = 1.0;
    _rubberBand.layer.borderColor = [UIColor colorWithRed:0.3 green:0.8 blue:1.0 alpha:1.0].CGColor;
    _rubberBand.userInteractionEnabled = NO;
    [_mask addSubview:_rubberBand];

    [self hidePanelTemporarily];
}

- (void)onMaskPan:(UIPanGestureRecognizer *)g
{
    CGPoint p = [g locationInView:_mask];

    if (g.state == UIGestureRecognizerStateBegan) {
        _dragStart = p;
    } else if (g.state == UIGestureRecognizerStateChanged) {
        CGRect r = CGRectMake(MIN(_dragStart.x, p.x), MIN(_dragStart.y, p.y),
                              fabs(p.x - _dragStart.x), fabs(p.y - _dragStart.y));
        _rubberBand.frame = r;
    } else if (g.state == UIGestureRecognizerStateEnded) {
        CGRect r = CGRectMake(MIN(_dragStart.x, p.x), MIN(_dragStart.y, p.y),
                              fabs(p.x - _dragStart.x), fabs(p.y - _dragStart.y));
        [self removeMask];
        [self cropTemplateInRect:r];
        [self restorePanel];
    }
}

- (void)cropTemplateInRect:(CGRect)rect
{
    if (rect.size.width < 12 || rect.size.height < 12) {
        NSLog(@"[AutoClicker] 框选太小，已忽略");
        return;
    }

    UIImage *shot = ACSnapshot();
    if (!shot) return;

    CGFloat s = shot.scale > 0 ? shot.scale : 1.0;
    CGRect px = CGRectMake(rect.origin.x * s, rect.origin.y * s, rect.size.width * s, rect.size.height * s);
    CGRect bounds = CGRectMake(0, 0, CGImageGetWidth(shot.CGImage), CGImageGetHeight(shot.CGImage));
    px = CGRectIntersection(px, bounds);
    px = CGRectIntegral(px);
    if (px.size.width < 4 || px.size.height < 4) return;

    CGImageRef sub = CGImageCreateWithImageInRect(shot.CGImage, px);
    if (!sub) return;

    UIImage *tpl = [UIImage imageWithCGImage:sub scale:s orientation:UIImageOrientationUp];
    CGImageRelease(sub);

    NSString *name = [NSString stringWithFormat:@"tpl_%lu.png", (unsigned long)(gTemplates.count + 1)];
    NSString *path = [ACTemplateDir() stringByAppendingPathComponent:name];
    NSData *png = UIImagePNGRepresentation(tpl);
    if (!png || ![png writeToFile:path atomically:YES]) {
        NSLog(@"[AutoClicker] 模板保存失败");
        return;
    }

    [gTemplates addObject:@{
        @"path": path,
        @"thr":  @(kDefaultThreshold),
        @"ox":   @(0),
        @"oy":   @(0),
        @"name": name,
    }];
    [self saveConfig];
    [self updateUI];
    NSLog(@"[AutoClicker] 已添加模板 %@ (%.0fx%.0f)", name, rect.size.width, rect.size.height);
}

#pragma mark 遮罩

- (void)showMaskWithPrompt:(NSString *)text
{
    CGRect sb = [UIScreen mainScreen].bounds;
    _mask = [[UIView alloc] initWithFrame:sb];
    _mask.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.35];
    _mask.userInteractionEnabled = YES;

    UILabel *tip = [[UILabel alloc] initWithFrame:CGRectMake(16, sb.size.height - 110, sb.size.width - 32, 60)];
    tip.text = text;
    tip.textColor = [UIColor whiteColor];
    tip.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    tip.textAlignment = NSTextAlignmentCenter;
    tip.numberOfLines = 2;
    tip.userInteractionEnabled = NO;
    [_mask addSubview:tip];

    [_window.rootViewController.view addSubview:_mask];
}

- (void)removeMask
{
    [_mask removeFromSuperview];
    _mask = nil;
    _rubberBand = nil;
}

- (void)hidePanelTemporarily
{
    _panel.hidden = YES;
    _ball.hidden = YES;
}

- (void)restorePanel
{
    _ball.hidden = NO;
    _panel.hidden = !_panelOpen;
    [self layoutPanel];
}

#pragma mark 运行引擎

- (void)start
{
    if (gRunning) return;
    if (gMode == 0 && gPoints.count == 0) {
        NSLog(@"[AutoClicker] 坐标模式没有点，先「+ 取点」");
        [self flashHud:@"先取点"];
        return;
    }
    if (gMode == 1 && gTemplates.count == 0) {
        NSLog(@"[AutoClicker] 识图模式没有模板，先「框选模板」");
        [self flashHud:@"先框选模板"];
        return;
    }

    gRunning = YES;
    [self updateUI];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [self runLoop];
    });
}

- (void)stop
{
    gRunning = NO;
    [self updateUI];
}

- (void)flashHud:(NSString *)msg
{
    dispatch_async(dispatch_get_main_queue(), ^{
        self->_hud.text = msg;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ [self updateUI]; });
    });
}

- (void)sleepInterval
{
    NSTimeInterval t = gInterval;
    if (t < 0.05) t = 0.05;
    usleep((useconds_t)(t * 1000000.0));
}

- (void)runLoop
{
    while (gRunning) {
        @autoreleasepool {
            if (gMode == 0) {
                [self stepPoints];
            } else {
                [self stepTemplates];
            }
        }
    }
}

- (void)stepPoints
{
    NSArray *pts = [gPoints copy];
    if (pts.count == 0) {
        usleep(200 * 1000);
        return;
    }
    for (NSValue *v in pts) {
        if (!gRunning) return;
        CGPoint p = [v CGPointValue];
        int j = gJitter;
        if (j > 0) {
            p.x += (CGFloat)((int)arc4random_uniform((uint32_t)(j * 2 + 1)) - j);
            p.y += (CGFloat)((int)arc4random_uniform((uint32_t)(j * 2 + 1)) - j);
        }
        ACDoClick(p);
        [self sleepInterval];
    }
}

- (void)stepTemplates
{
    __block UIImage *shot = nil;
    dispatch_sync(dispatch_get_main_queue(), ^{
        shot = ACSnapshot();
    });
    if (!shot) {
        usleep(200 * 1000);
        return;
    }

    int sw = 0, sh = 0;
    uint8_t *screen = ACGrayBuffer(shot, &sw, &sh);
    if (!screen) {
        usleep(200 * 1000);
        return;
    }

    BOOL clicked = NO;
    NSArray *snapshotTpls = [gTemplates copy];

    for (NSDictionary *item in snapshotTpls) {
        if (!gRunning) break;

        UIImage *ti = [UIImage imageWithContentsOfFile:item[@"path"]];
        if (!ti) continue;

        int tw = 0, th = 0;
        uint8_t *tb = ACGrayBuffer(ti, &tw, &th);
        if (!tb) continue;

        double thr = item[@"thr"] ? [item[@"thr"] doubleValue] : kDefaultThreshold;
        if (thr <= 0.0) thr = kDefaultThreshold;

        MatchHit hits[4];
        int n = MatchTemplateGray(screen, sw, sh, tb, tw, th, thr, hits, 4);
        free(tb);

        if (n > 0) {
            CGFloat s = shot.scale > 0 ? shot.scale : ACScreenScale();
            CGPoint p = CGPointMake((hits[0].x + tw / 2.0) / s, (hits[0].y + th / 2.0) / s);
            p.x += [item[@"ox"] doubleValue];
            p.y += [item[@"oy"] doubleValue];
            ACDoClick(p);
            clicked = YES;
            break;
        }
    }

    free(screen);

    if (clicked) {
        [self sleepInterval];
    } else {
        usleep(120 * 1000);   // 没找到就快速重试
    }
}

#pragma mark 配置持久化

- (void)loadConfig
{
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];

    if (!gPoints) gPoints = [NSMutableArray array];
    if (!gTemplates) gTemplates = [NSMutableArray array];

    gInterval = [ud doubleForKey:@"AC_interval"];
    if (gInterval < 0.05) gInterval = kDefaultInterval;

    gMode = (int)[ud integerForKey:@"AC_mode"];
    /* 老配置里 AC_backend 默认是 0(HID)，免越狱下不具备 HID 派发权限会静默失效，
       这里做一次性迁移，强制切到 UIKit 注入 */
    if (![ud boolForKey:@"AC_mig_v2"]) {
        [ud setBool:YES forKey:@"AC_mig_v2"];
        [ud setInteger:1 forKey:@"AC_backend"];
    }
    gBackend = (int)[ud integerForKey:@"AC_backend"];
    if (gBackend != 0 && gBackend != 1) gBackend = 1;
    gJitter = (int)[ud integerForKey:@"AC_jitter"];

    NSArray *savedPts = [ud arrayForKey:@"AC_points"];
    if (savedPts) {
        for (NSDictionary *d in savedPts) {
            [gPoints addObject:[NSValue valueWithCGPoint:CGPointMake([d[@"x"] doubleValue], [d[@"y"] doubleValue])]];
        }
    }

    NSArray *savedTpls = [ud arrayForKey:@"AC_templates"];
    if (savedTpls) {
        for (NSDictionary *d in savedTpls) {
            if (d[@"path"] && [[NSFileManager defaultManager] fileExistsAtPath:d[@"path"]]) {
                [gTemplates addObject:[d mutableCopy]];
            }
        }
    }
}

- (void)saveConfig
{
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    NSMutableArray *pts = [NSMutableArray array];
    for (NSValue *v in gPoints) {
        CGPoint p = [v CGPointValue];
        [pts addObject:@{@"x": @(p.x), @"y": @(p.y)}];
    }
    [ud setObject:pts forKey:@"AC_points"];
    [ud setObject:[gTemplates copy] forKey:@"AC_templates"];
    [ud setDouble:gInterval forKey:@"AC_interval"];
    [ud setInteger:gMode forKey:@"AC_mode"];
    [ud setInteger:gBackend forKey:@"AC_backend"];
    [ud setInteger:gJitter forKey:@"AC_jitter"];
    [ud synchronize];
}

@end

#pragma mark - 入口

__attribute__((constructor))
static void AutoClickerInit(void)
{
    /* App 冷启动时 UI 还没就绪，延迟挂载；场景未连上则重试 */
    static int tries = 0;

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        ACManager *m = [ACManager shared];
        [m setup];
        if (!m.overlayWindow && tries++ < 6) {
            AutoClickerInit();
        }
    });
}