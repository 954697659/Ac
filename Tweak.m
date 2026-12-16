/* SusanLAP 广告加速 · 独立版
   把主插件里的「加速激励视频广告」单独抽出来的 dylib：
   · AVPlayer 顶速 + 跳尾
   · H5/WKWebView/UIWebView 页面视频加速、倒计时加速、自动点关闭/跳过
   · 原生跳过/关闭按钮自动点击
   · App Store 商品页自动关闭
   注入即生效，不需要开关。注意：不要和主插件的同一开关同时开，二选一。
   编译：
   clang -target arm64-apple-ios12.0 -dynamiclib -O2 -fobjc-arc -fobjc-weak \
     -isysroot <SDK> -framework UIKit -framework Foundation -framework QuartzCore \
     -weak_framework AVFoundation -Wl,-undefined,dynamic_lookup -Wl,-fixup_chains \
     -Wl,-no_encryption -Wl,-no_adhoc_codesign -fuse-ld=lld \
     -install_name "@loader_path/SusanLAP_AdBoost.dylib" -o SusanLAP_AdBoost.dylib AdBoostStandalone.m
*/
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#include <CoreMedia/CoreMedia.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#include <stdlib.h>
#include <math.h>

/* ---------------- 加速激励视频广告：顶速 + 卡住自动跳尾 ----------------
   把 AVPlayer 这一路全部接管，不管哪家 SDK 的激励视频：
   · setRate:  r>0 时把速率顶到 16 倍；r==0（暂停）原样放行，不破坏 SDK 的状态机
   · play / playImmediatelyAtRate: / setDefaultRate: 一并接管，play 之后补一脚顶速
   · AVPlayer 的子类（各家自己封装的播放器）也一起扫出来挂上，KVO 动态子类顺父类链找原实现
   · 兜底驱动：每 0.25 秒看一遍在播的播放器——速率被 SDK 压回去就再顶一次；
     速率顶着但进度还是跑不动（播放器不认高倍速），直接跳到片尾前 0.2 秒，
     让播放器自己自然播完，照常触发「播完」回调
   开关关掉时全部还原，不影响正常视频播放。 */
static BOOL gAdSkip = YES;
static BOOL gAdSkipInstalled = NO;

#define kACAdBoostRate   16.0f
#define kACAdHookMax     32

typedef struct { Class cls; IMP orig; } ACAdSlot;

static ACAdSlot gAdRateSlots[kACAdHookMax];    static int gAdRateN = 0;
static ACAdSlot gAdPlaySlots[kACAdHookMax];    static int gAdPlayN = 0;
static ACAdSlot gAdPlayAtSlots[kACAdHookMax];  static int gAdPlayAtN = 0;
static ACAdSlot gAdDefRateSlots[kACAdHookMax]; static int gAdDefRateN = 0;

static NSHashTable *gAdPlayers = nil;      /* 弱引用：见过的 AVPlayer */
static dispatch_source_t gAdDriver = nil;  /* 0.25s 兜底驱动 */
static CFAbsoluteTime gAdLastScan = 0.0;
static CFAbsoluteTime gAdSeenAt = 0.0;
static CFAbsoluteTime gAdWebAdAt = 0.0;
static char kACAdTrackKey;

static void ACAdSetRateHook(id self, SEL _cmd, float rate);
static void ACAdPlayHook(id self, SEL _cmd);
static void ACAdPlayAtHook(id self, SEL _cmd, float rate);
static void ACAdDefRateHook(id self, SEL _cmd, float rate);
static void ACAdTrackAdd(id player);
static void ACAdDriverTick(void);

/* 取某个对象的原实现：从它的类顺着父类链找我们挂过的槽（KVO 动态子类也能落到 AVPlayer 那条） */
static IMP ACAdOrigFor(ACAdSlot *tab, int cnt, id obj)
{
    Class c = object_getClass(obj);

    while (c) {
        int i;

        for (i = 0; i < cnt; i++) if (tab[i].cls == c) return tab[i].orig;
        c = class_getSuperclass(c);
    }
    return NULL;
}

static void ACAdSetRateHook(id self, SEL _cmd, float rate)
{
    IMP o = ACAdOrigFor(gAdRateSlots, gAdRateN, self);
    float r = rate;

    if (gAdSkip && rate > 0.0f) {
        r = kACAdBoostRate;
        ACAdTrackAdd(self);
    }
    if (o) ((void (*)(id, SEL, float))o)(self, _cmd, r);
}

static void ACAdPlayHook(id self, SEL _cmd)
{
    IMP o = ACAdOrigFor(gAdPlaySlots, gAdPlayN, self);

    if (o) ((void (*)(id, SEL))o)(self, _cmd);

    if (gAdSkip) {
        IMP so = ACAdOrigFor(gAdRateSlots, gAdRateN, self);

        if (so) ((void (*)(id, SEL, float))so)(self, sel_registerName("setRate:"), kACAdBoostRate);
        ACAdTrackAdd(self);
    }
}

static void ACAdPlayAtHook(id self, SEL _cmd, float rate)
{
    IMP o = ACAdOrigFor(gAdPlayAtSlots, gAdPlayAtN, self);
    float r = rate;

    if (gAdSkip && rate > 0.0f) r = kACAdBoostRate;
    if (o) ((void (*)(id, SEL, float))o)(self, _cmd, r);

    if (gAdSkip) ACAdTrackAdd(self);
}

static void ACAdDefRateHook(id self, SEL _cmd, float rate)
{
    IMP o = ACAdOrigFor(gAdDefRateSlots, gAdDefRateN, self);
    float r = rate;

    if (gAdSkip && rate > 0.0f) r = kACAdBoostRate;
    if (o) ((void (*)(id, SEL, float))o)(self, _cmd, r);
}

/* 把 cls 自己定义的这个方法换成 hook，原实现记进槽里（幂等） */
static void ACAdHookOwn(Class cls, SEL sel, IMP hook, ACAdSlot *tab, int *cnt)
{
    unsigned int n = 0, i;
    Method *ms;

    if (!cls || !sel || !hook) return;
    for (i = 0; i < (unsigned)*cnt; i++) if (tab[i].cls == cls) return;

    ms = class_copyMethodList(cls, &n);
    if (!ms) return;
    for (i = 0; i < n; i++) {
        if (method_getName(ms[i]) == sel) {
            IMP cur = method_getImplementation(ms[i]);

            if (cur != hook && *cnt < kACAdHookMax) {
                tab[*cnt].cls = cls;
                tab[*cnt].orig = cur;
                (*cnt)++;
                method_setImplementation(ms[i], hook);
            }
            break;
        }
    }
    free(ms);
}

static BOOL ACAdIsAVPlayerClass(Class c, Class base)
{
    while (c) {
        if (c == base) return YES;
        c = class_getSuperclass(c);
    }
    return NO;
}

/* 把 AVPlayer 和它所有已加载的子类里的这几个方法全挂上（可反复调） */
static void ACAdScan(void)
{
    Class base = (Class)objc_getClass("AVPlayer");
    int n, i;
    Class *buf;

    if (!base) return;
    n = objc_getClassList(NULL, 0);
    if (n <= 0) return;
    buf = (Class *)malloc(sizeof(Class) * (size_t)n);
    if (!buf) return;
    n = objc_getClassList(buf, n);
    for (i = 0; i < n; i++) {
        Class c = buf[i];

        if (!ACAdIsAVPlayerClass(c, base)) continue;
        ACAdHookOwn(c, sel_registerName("setRate:"), (IMP)ACAdSetRateHook, gAdRateSlots, &gAdRateN);
        ACAdHookOwn(c, sel_registerName("play"), (IMP)ACAdPlayHook, gAdPlaySlots, &gAdPlayN);
        ACAdHookOwn(c, sel_registerName("playImmediatelyAtRate:"), (IMP)ACAdPlayAtHook, gAdPlayAtSlots, &gAdPlayAtN);
        ACAdHookOwn(c, sel_registerName("setDefaultRate:"), (IMP)ACAdDefRateHook, gAdDefRateSlots, &gAdDefRateN);
    }
    free(buf);
}

static void ACAdDriverStop(void)
{
    if (gAdDriver) {
        dispatch_source_cancel(gAdDriver);
        gAdDriver = nil;
    }
    if (gAdPlayers) [gAdPlayers removeAllObjects];
}

static void ACAdDriverStart(void)
{
    if (gAdDriver) return;
    gAdDriver = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    if (!gAdDriver) return;
    dispatch_source_set_timer(gAdDriver,
                              dispatch_time(DISPATCH_TIME_NOW, (int64_t)(250 * NSEC_PER_MSEC)),
                              (uint64_t)(250 * NSEC_PER_MSEC), 30 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(gAdDriver, ^{ ACAdDriverTick(); });
    dispatch_resume(gAdDriver);
}

static void ACAdTrackAdd(id player)
{
    if (!gAdSkip || !player) return;

    dispatch_async(dispatch_get_main_queue(), ^{
        CFAbsoluteTime now;

        if (!gAdSkip) return;

        now = CFAbsoluteTimeGetCurrent();
        if (now - gAdLastScan > 1.0) {   /* 各家播放器子类可能是后加载的，一秒扫一次补挂 */
            gAdLastScan = now;
            ACAdScan();
        }
        if (!gAdPlayers) gAdPlayers = [NSHashTable weakObjectsHashTable];
        [gAdPlayers addObject:player];
        ACAdDriverStart();
    });
}

/* ---------------- 兜底二层：H5 视频 / 原生跳过按钮 / App Store 商品页 ---------------- */
static char kACWkSeenKey;

static NSString *ACAdWebJS(void)
{
    return @"(function(){try{"
    "var win=window,doc=document,out=[],body=doc.body||doc.documentElement;"
    "var txt=(body&&(body.innerText||body.textContent))||'';"
    "var adPage=/广告|跳过|激励|奖励|观看完整|App\\s*Store|App内购买|获取/.test(txt);"
    "var vs=doc.getElementsByTagName('video');"
    "for(var i=0;i<vs.length;i++){var v=vs[i];try{"
    "var d=v.duration,fin=isFinite(d)&&d>0;"
    "if(fin&&d>300)continue;"
    "try{v.muted=true;}catch(e){}"
    "try{if(v.playbackRate<16)v.playbackRate=16;}catch(e){}"
    "if(fin&&v.currentTime<d-0.45)v.currentTime=Math.max(v.currentTime,d-0.30);"
    "if(v.paused){try{v.play();}catch(e){}}"
    "}catch(e){}}"
    "try{for(var fi=0;fi<win.frames.length;fi++){var fd=win.frames[fi].document;var fv=fd.getElementsByTagName('video');"
    "for(var fj=0;fj<fv.length;fj++){var v2=fv[fj];try{var dd=v2.duration;if(isFinite(dd)&&dd>300)continue;"
    "try{v2.muted=true;}catch(e){}try{v2.playbackRate=16;}catch(e){}"
    "if(isFinite(dd)&&dd>0&&v2.currentTime<dd-0.45)v2.currentTime=dd-0.30;"
    "if(v2.paused)try{v2.play();}catch(e){}}catch(e){}}}}catch(e){}"
    "var clicked=0;"
    "if(adPage){"
    "try{if(!win.__acFast){win.__acFast=1;var _st=win.setTimeout,_si=win.setInterval,_now=Date.now,_base=_now();"
    "var sp=function(ms){ms=+ms||0;if(ms>=120)ms=Math.max(8,ms/20);return ms;};"
    "win.setTimeout=function(f,ms){var a=[].slice.call(arguments,2);return _st.apply(win,[f,sp(ms)].concat(a));};"
    "win.setInterval=function(f,ms){var a=[].slice.call(arguments,2);return _si.apply(win,[f,sp(ms)].concat(a));};"
    "Date.now=function(){return _base+(_now()-_base)*20;};}}catch(e){}"
    "try{var all=doc.querySelectorAll('*');"
    "var re=/^(×|✕|✖|x|X|关闭|跳过|跳过广告|关闭广告|关闭视频|Close|Skip|SkipAd|SkipAd|Gotit|知道了|领取奖励|领取|继续观看|Continue)(\\s*\\d+\\s*(s|秒)?)?$/i;"
    "for(var j=0;j<all.length&&j<4000;j++){var el=all[j];"
    "if(el.offsetParent===null)continue;"
    "var tn=el.tagName;if(tn=='SCRIPT'||tn=='STYLE'||tn=='LINK'||tn=='META'||tn=='HTML'||tn=='HEAD')continue;"
    "if(el.children&&el.children.length>2)continue;"
    "var xx=(el.innerText||el.textContent||'').replace(/\\s+/g,'');"
    "var al='';try{al=(el.getAttribute&&(el.getAttribute('aria-label')||el.getAttribute('title')||el.getAttribute('alt')||''))||'';}catch(e){}"
    "var cn='';try{cn=(el.className&&el.className.toString)?el.className.toString():'';}catch(e){}"
    "var cid='';try{cid=el.id||'';}catch(e){}"
    "var src='';try{if(tn=='IMG')src=(el.getAttribute('src')||el.src||'').slice(-160);}catch(e){}"
    "if(el.querySelector&&el.querySelector('img')){try{var qi=el.querySelector('img');al+=' '+(qi.getAttribute('alt')||'');src+=' '+(qi.getAttribute('src')||qi.src||'');}catch(e){}}"
    "var m=re.test(xx)||/close|skip|跳过|关闭|领取奖励|领取/i.test(al)||/close|skip/i.test(cn)||/close|skip/i.test(cid)||/close|skip|bonus|reward|拿到|领取|xx|\\u00d7|\\u2715/i.test(src)||/(^|[\\s_-])(xx|x|close|skip)([\\s_-]|$)/i.test(cn)||/(^|[\\s_-])(xx|x|close|skip)([\\s_-]|$)/i.test(cid);"
    "if(m){try{el.click();clicked++;}catch(e){}}"
    "}}catch(e){}}"
    "out.push('v'+vs.length);out.push('f'+win.frames.length);out.push('ap'+(adPage?1:0));out.push('ck'+clicked);"
    "if(vs.length){var v0=vs[0];out.push('d'+v0.duration);out.push('c'+v0.currentTime);out.push('p'+(v0.paused?1:0));out.push('r'+v0.playbackRate);out.push('e'+(v0.ended?1:0));}"
    "out.push('tt'+((doc.title||'').slice(0,16)));"
    "out.push('tx'+txt.replace(/\\s+/g,'').slice(0,24));"
    "return out.join('|');"
    "}catch(e){return 'ERR '+e;}})()";
}

static BOOL ACAdTextIsAd(NSString *t)
{
    if (!t.length) return NO;
    return [t containsString:@"广告"] || [t containsString:@"激励"] ||
           [t containsString:@"观看完整"] || [t containsString:@"领取奖励"] ||
           [t containsString:@"跳过广告"];
}

static BOOL ACAdTextIsSkip(NSString *t)
{
    NSString *x;

    if (!t.length || t.length > 10) return NO;
    x = [t stringByReplacingOccurrencesOfString:@" " withString:@""];
    if ([x containsString:@"跳过"] || [x containsString:@"关闭广告"] || [x containsString:@"关闭视频"] || [x isEqualToString:@"关闭"]) return YES;
    if ([x isEqualToString:@"×"] || [x isEqualToString:@"✕"] || [x isEqualToString:@"✖"] || [x isEqualToString:@"x"] || [x isEqualToString:@"X"]) return YES;
    x = x.lowercaseString;
    return [x isEqualToString:@"skip"] || [x isEqualToString:@"close"] || [x containsString:@"skipad"];
}

static NSArray *ACAdAllWindows(void)
{
    NSMutableArray *a = [NSMutableArray array];

    for (UIScene *sc in UIApplication.sharedApplication.connectedScenes) {
        if (![sc isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)sc).windows) if (![a containsObject:w]) [a addObject:w];
    }
    for (UIWindow *w in UIApplication.sharedApplication.windows) if (![a containsObject:w]) [a addObject:w];
    if (UIApplication.sharedApplication.keyWindow && ![a containsObject:UIApplication.sharedApplication.keyWindow])
        [a addObject:UIApplication.sharedApplication.keyWindow];
    return a;
}

static BOOL ACAdNameIsClose(NSString *s)
{
    NSString *x;

    if (!s.length) return NO;
    if ([s containsString:@"×"] || [s containsString:@"✕"] || [s containsString:@"✖"] ||
        [s containsString:@"关闭"] || [s containsString:@"跳过"] || [s containsString:@"领取"]) return YES;
    x = s.lowercaseString;
    if ([x isEqualToString:@"x"] || [x isEqualToString:@"xx"]) return YES;
    if ([x containsString:@"close"] || [x containsString:@"skip"] || [x containsString:@"cancel"]) return YES;
    if ([x containsString:@"btn_x"] || [x containsString:@"_x_"] || [x containsString:@"icon_x"] ||
        [x containsString:@"xx_"] || [x containsString:@"_xx"] || [x containsString:@"guanbi"]) return YES;
    return NO;
}

static void ACAdTapClose(UIView *v)
{
    UIView *p;
    UIControl *c;
    UIGestureRecognizer *g;

    if (!v) return;
    c = [v isKindOfClass:[UIControl class]] ? (UIControl *)v : nil;
    p = v;
    while (!c && p.superview && p.superview != p) {
        p = p.superview;
        if ([p isKindOfClass:[UIControl class]]) c = (UIControl *)p;
    }
    if (c) {
        @try { [c sendActionsForControlEvents:UIControlEventTouchUpInside]; } @catch (NSException *e) { }
        return;
    }
    @try { if ([v accessibilityActivate]) return; } @catch (NSException *e) { }
    for (g in v.gestureRecognizers) {
        if (![g isKindOfClass:[UITapGestureRecognizer class]]) continue;
        @try {
            for (id tg in [g valueForKey:@"_targets"]) {
                id tgt = [tg valueForKey:@"_target"];
                SEL act = NSSelectorFromString(@"_action");

                if (tgt && act) ((void (*)(id, SEL, id))objc_msgSend)(tgt, act, g);
            }
        } @catch (NSException *e) { }
    }
}

static void ACAdWalkView(UIView *v, UIControl *ctrl, int depth, NSMutableArray *wvs, NSMutableArray *uws, BOOL *adWord, NSMutableArray *skips)
{
    Class wk = NSClassFromString(@"WKWebView");
    Class uw = NSClassFromString(@"UIWebView");
    NSString *t = nil;
    UIControl *c = ctrl;
    NSUInteger i, n;

    if (!v || depth > 24) return;
    {
        const char *cn = object_getClassName(v);
        if (cn && cn[0] == 'A' && cn[1] == 'C') return;   /* 跳过插件自己的界面 */
    }

    if ([v isKindOfClass:[UIControl class]]) c = (UIControl *)v;
    if (wk && [v isKindOfClass:wk]) [wvs addObject:v];
    else if (uw && [v isKindOfClass:uw]) [uws addObject:v];
    if ([v isKindOfClass:[UILabel class]]) t = ((UILabel *)v).text;

    if (!t.length && v.accessibilityLabel.length) t = v.accessibilityLabel;

    if (t.length) {
        if (ACAdTextIsAd(t)) *adWord = YES;
        if ((ACAdTextIsSkip(t) || ACAdNameIsClose(t) || ACAdNameIsClose(v.accessibilityIdentifier)) && ![skips containsObject:v])
            [skips addObject:v];
    } else if (ACAdNameIsClose(v.accessibilityLabel) || ACAdNameIsClose(v.accessibilityIdentifier)) {
        if (![skips containsObject:v]) [skips addObject:v];
    }
    if ([v isKindOfClass:[UIImageView class]]) {
        UIImageView *iv = (UIImageView *)v;
        NSString *in = nil;

        @try { in = [iv.image valueForKey:@"_name"] ?: iv.image.accessibilityIdentifier; } @catch (NSException *e) { }
        if (ACAdNameIsClose(in) || ACAdNameIsClose(NSStringFromClass([iv.image class])) || ACAdNameIsClose(v.accessibilityLabel)) {
            if (![skips containsObject:v]) [skips addObject:v];
        }
    }

    n = v.subviews.count;
    for (i = 0; i < n; i++) ACAdWalkView(v.subviews[i], c, depth + 1, wvs, uws, adWord, skips);
}

static void ACAdBoostWebView(id wv)
{
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    NSNumber *last = objc_getAssociatedObject(wv, &kACWkSeenKey);

    if (last && now - last.doubleValue < 0.4) return;
    objc_setAssociatedObject(wv, &kACWkSeenKey, @(now), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    @try {
        id cb = [^(id res, NSError *err) {
            if ([res isKindOfClass:[NSString class]] && [((NSString *)res) containsString:@"|ap1"]) gAdWebAdAt = CFAbsoluteTimeGetCurrent();
        } copy];

        ((void (*)(id, SEL, id, id))objc_msgSend)(wv, sel_registerName("evaluateJavaScript:completionHandler:"), ACAdWebJS(), cb);
    } @catch (NSException *e) { }
}

/* 弹出来的 App Store 商品页（SKStoreProductViewController）是系统进程画的，点不到也加速不了，
   挂 0.8 秒就替用户关掉，回到 App 里让广告流程继续走完 */
static void ACAdDismissStorePage(void)
{
    static CFAbsoluteTime seenAt = 0;
    UIViewController *hitVC = nil;
    UIWindow *hitW = nil;
    BOOL found = NO;
    CFAbsoluteTime now;

    for (UIWindow *w in ACAdAllWindows()) {
        UIViewController *cur = w.rootViewController;

        while (cur) {
            NSString *cn = NSStringFromClass([cur class]);

            if ([cn containsString:@"SKStoreProduct"] || [cn containsString:@"StoreProductViewController"]) {
                found = YES;
                hitVC = cur;
                hitW = w;
                break;
            }
            cur = cur.presentedViewController;
        }
        if (found) break;
    }
    if (!found) { seenAt = 0; return; }

    now = CFAbsoluteTimeGetCurrent();
    if (seenAt <= 0) { seenAt = now; return; }
    if (now - seenAt < 0.8) return;
    seenAt = now;

    @try {
        if (hitVC && hitVC.presentingViewController) [hitVC dismissViewControllerAnimated:NO completion:nil];
        else if (hitW && hitW != UIApplication.sharedApplication.keyWindow) hitW.hidden = YES;
    } @catch (NSException *e) { }
}

static void ACAdScanUI(void)
{
    NSMutableArray *wvs;
    NSMutableArray *skips;
    BOOL adWord = NO;
    static CFAbsoluteTime lastClick = 0;

    if (!gAdSkip) return;
    if (NSThread.isMainThread == NO) return;

    wvs = [NSMutableArray array];
    {
        NSMutableArray *uws = [NSMutableArray array];
        NSArray *allw = ACAdAllWindows();

        skips = [NSMutableArray array];

        for (UIWindow *w in allw) {
            if (w.hidden || w.alpha < 0.01) continue;
            ACAdWalkView(w, nil, 0, wvs, uws, &adWord, skips);
        }
        for (id wv in wvs) ACAdBoostWebView(wv);
        for (id uw in uws) {
            CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
            NSNumber *last = objc_getAssociatedObject(uw, &kACWkSeenKey);
            if (last && now - last.doubleValue < 0.4) continue;
            objc_setAssociatedObject(uw, &kACWkSeenKey, @(now), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            @try { ((id (*)(id, SEL, id))objc_msgSend)(uw, sel_registerName("stringByEvaluatingJavaScriptFromString:"), ACAdWebJS()); } @catch (NSException *e) { }
        }
        uws = nil;
    }

    {
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        BOOL recent = (gAdSeenAt > 0 && now - gAdSeenAt < 30.0) ||
                      (gAdWebAdAt > 0 && now - gAdWebAdAt < 30.0);

        if (skips.count && (adWord || recent)) {
            if (now - lastClick > 0.6) {
                lastClick = now;
                for (UIView *c in skips) ACAdTapClose(c);
            }
        }
    }


    ACAdDismissStorePage();
}

/* 0.25s 兜底：盯住每个在播的 AVPlayer */
static void ACAdDriverTick(void)
{
    NSArray *ps;
    NSUInteger i, n;

    if (!gAdSkip) { ACAdDriverStop(); return; }

    static unsigned int uiTick = 0;

    ps = gAdPlayers ? [gAdPlayers allObjects] : nil;
    n = ps ? ps.count : 0;

    for (i = 0; i < n; i++) {
        id p = ps[i];
        id item;
        double dur = 0.0, pos = 0.0;
        float rate;
        CFAbsoluteTime now;
        double el, adv, p0, t0;
        NSMutableDictionary *tr;
        SEL sSetRate = sel_registerName("setRate:");

        @try {
            item = ((id (*)(id, SEL))objc_msgSend)(p, sel_registerName("currentItem"));
            if (!item) continue;

            {
                CMTime d = ((CMTime (*)(id, SEL))objc_msgSend)(item, sel_registerName("duration"));

                if (!CMTIME_IS_NUMERIC(d)) continue;
                dur = CMTimeGetSeconds(d);
            }
            if (dur <= 300.0 && dur >= 1.0) gAdSeenAt = CFAbsoluteTimeGetCurrent();
            if (isnan(dur) || dur < 1.0) {
                continue;
            }

            rate = ((float (*)(id, SEL))objc_msgSend)(p, sel_registerName("rate"));
            if (!(rate > 0.0f)) {
                objc_setAssociatedObject(p, &kACAdTrackKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                continue;
            }

            {
                CMTime ct = ((CMTime (*)(id, SEL))objc_msgSend)(p, sel_registerName("currentTime"));

                if (!CMTIME_IS_NUMERIC(ct)) continue;
                pos = CMTimeGetSeconds(ct);
            }
            if (isnan(pos)) continue;
            if (dur - pos <= 0.6) continue;   /* 已经在片尾，等它自己播完 */

            now = CFAbsoluteTimeGetCurrent();
            tr = objc_getAssociatedObject(p, &kACAdTrackKey);
            if (![tr isKindOfClass:[NSMutableDictionary class]]) {
                tr = [NSMutableDictionary dictionary];
                objc_setAssociatedObject(p, &kACAdTrackKey, tr, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                tr[@"t"] = @(now);
                tr[@"p"] = @(pos);
                continue;
            }

            t0 = [tr[@"t"] doubleValue];
            p0 = [tr[@"p"] doubleValue];
            el = now - t0;
            adv = pos - p0;
            if (el < 0.35) continue;

            /* 刚跳过尾：给播放器时间自己播完最后这几百毫秒，中途别再打断它 */
            if (tr[@"seekAt"]) {
                if (now - [tr[@"seekAt"] doubleValue] < 2.0) continue;
                [tr removeObjectForKey:@"seekAt"];
            }

            /* 换广告 / 从头重播：进度回跳，重新起算 */
            if (adv < -0.5) {
                [tr removeObjectForKey:@"seekAt"];
                tr[@"t"] = @(now);
                tr[@"p"] = @(pos);
                continue;
            }

            if (rate < kACAdBoostRate * 0.6f) {
                /* 速率被 SDK 压回去了：再顶一次，给它一个周期跑，下一轮再看进度 */
                IMP so = ACAdOrigFor(gAdRateSlots, gAdRateN, p);

                if (so) { ((void (*)(id, SEL, float))so)(p, sSetRate, kACAdBoostRate); }
            } else if (adv < el * 4.0) {
                /* 速率顶着、进度却跑不动：播放器不认高倍速，直接跳到片尾前 0.35s，
                   同时把速率放回 1 倍，让它正常播完最后一点，「播完」回调才不会被高倍速搅坏；
                   跳完冷却 2 秒，别重复 seek 把上一次 seek 冲掉 */
                double target = dur - 0.35;
                CMTime tt;
                IMP so;

                if (target < 0.0) target = 0.0;
                tt = CMTimeMakeWithSeconds(target, 1000);
                ((void (*)(id, SEL, CMTime))objc_msgSend)(p, sel_registerName("seekToTime:"), tt);
                so = ACAdOrigFor(gAdRateSlots, gAdRateN, p);
                if (so) ((void (*)(id, SEL, float))so)(p, sSetRate, 1.0f);
                tr[@"seekAt"] = @(now);
            }

            tr[@"t"] = @(now);
            tr[@"p"] = @(pos);
        } @catch (NSException *e) { }
    }

    if ((++uiTick & 1) == 0) ACAdScanUI();
}

static void ACAdRestore(ACAdSlot *tab, int *cnt, const char *name)
{
    SEL s = sel_registerName(name);
    int i;

    for (i = 0; i < *cnt; i++) {
        Method m = class_getInstanceMethod(tab[i].cls, s);

        if (m) method_setImplementation(m, tab[i].orig);
    }
    *cnt = 0;
}

static BOOL ACAdSkipInstall(void)
{
    if (gAdSkipInstalled) return YES;

    dlopen("/System/Library/Frameworks/AVFoundation.framework/AVFoundation", RTLD_LAZY);
    if (!objc_getClass("AVPlayer")) return NO;

    gAdLastScan = CFAbsoluteTimeGetCurrent();
    ACAdScan();
    gAdSkipInstalled = (gAdRateN > 0);
    if (gAdSkipInstalled) ACAdDriverStart();
    return gAdSkipInstalled;
}

static void ACAdSkipUninstall(void)
{
    NSArray *ps;
    SEL sr = sel_registerName("setRate:");
    NSUInteger i;

    if (!gAdSkipInstalled) return;

    gAdSkipInstalled = NO;
    ps = gAdPlayers ? [gAdPlayers allObjects] : nil;
    ACAdDriverStop();

    ACAdRestore(gAdRateSlots, &gAdRateN, "setRate:");
    ACAdRestore(gAdPlaySlots, &gAdPlayN, "play");
    ACAdRestore(gAdPlayAtSlots, &gAdPlayAtN, "playImmediatelyAtRate:");
    ACAdRestore(gAdDefRateSlots, &gAdDefRateN, "setDefaultRate:");

    /* 正在被顶速的视频放回正常速度 */
    for (i = 0; i < ps.count; i++) {
        id p = ps[i];

        @try {
            float r = ((float (*)(id, SEL))objc_msgSend)(p, sel_registerName("rate"));

            if (r > 1.01f) ((void (*)(id, SEL, float))objc_msgSend)(p, sr, 1.0f);
        } @catch (NSException *e) { }
    }
}

static void ACAdSkipApply(void)
{
    if (gAdSkip) ACAdSkipInstall();
    else ACAdSkipUninstall();
}


/* 独立版：库一加载就装上 */
__attribute__((constructor))
static void ACAdStandaloneBoot(void)
{
    dispatch_async(dispatch_get_main_queue(), ^{
        ACAdSkipInstall();
    });
}
