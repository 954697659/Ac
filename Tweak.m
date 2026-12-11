//
//  Tweak.m
//  版本：v1.0.0
//  更新记录：
//    v1.0.0  初始版本：新增音乐播放器弹窗功能，点击功能按钮弹出网页播放器，
//            内置热门歌单 / 歌曲搜索，支持多线路自动切换。
//

#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>

// ========== 版本号 ==========
#define APP_VERSION @"1.0.0"

// ========== 音乐源地址（主站失败自动依次切换）==========
static NSArray<NSString *> *kMusicSourceURLs(void) {
    return @[
        @"https://listen1.github.io/listen1/",
        @"https://listen1-gh.web.app/listen1/",
        @"https://listen1-cdn.pages.dev/listen1/"
    ];
}

#pragma mark - 音乐播放器弹窗控制器
@interface MusicPlayerViewController : UIViewController <WKNavigationDelegate>
@property (nonatomic, strong) WKWebView *webView;
@property (nonatomic, strong) UIActivityIndicatorView *loadingIndicator;
@property (nonatomic, assign) NSInteger urlIndex;
@end

@implementation MusicPlayerViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor blackColor];
    self.urlIndex = 0;
    [self setupWebView];
    [self setupTopBar];
    [self loadCurrentURL];
}

- (void)setupWebView {
    WKWebViewConfiguration *cfg = [[WKWebViewConfiguration alloc] init];
    cfg.allowsInlineMediaPlayback = YES;
    cfg.mediaPlaybackRequiresUserAction = YES;
    cfg.preferences.javaScriptEnabled = YES;
    cfg.preferences.javaScriptCanOpenWindowsAutomatically = YES;

    self.webView = [[WKWebView alloc] initWithFrame:self.view.bounds configuration:cfg];
    self.webView.navigationDelegate = self;
    self.webView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:self.webView];

    self.loadingIndicator = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleWhiteLarge];
    self.loadingIndicator.center = self.view.center;
    [self.view addSubview:self.loadingIndicator];
}

- (void)setupTopBar {
    CGFloat barH = 56;
    CGFloat topSafe = 44;
    UIView *bar = [[UIView alloc] initWithFrame:CGRectMake(0, 0, self.view.bounds.size.width, topSafe + barH)];
    bar.backgroundColor = [UIColor colorWithWhite:0.12 alpha:1.0];
    bar.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [self.view addSubview:bar];

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(0, topSafe, bar.bounds.size.width, barH)];
    title.text = [NSString stringWithFormat:@"🎵 音乐播放器 v%@", APP_VERSION];
    title.textColor = [UIColor whiteColor];
    title.font = [UIFont systemFontOfSize:16 weight:UIFontWeightMedium];
    title.textAlignment = NSTextAlignmentCenter;
    [bar addSubview:title];

    UIButton *closeBtn = [UIButton buttonWithType:UIButtonTypeCustom];
    closeBtn.frame = CGRectMake(12, topSafe + 12, 32, 32);
    [closeBtn setTitle:@"✕" forState:UIControlStateNormal];
    [closeBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    closeBtn.titleLabel.font = [UIFont systemFontOfSize:18 weight:UIFontWeightBold];
    [closeBtn addTarget:self action:@selector(closeTapped) forControlEvents:UIControlEventTouchUpInside];
    [bar addSubview:closeBtn];

    // 播放器整体下移，避开顶栏
    self.webView.frame = CGRectMake(0, topSafe + barH,
                                    self.view.bounds.size.width,
                                    self.view.bounds.size.height - topSafe - barH);
}

- (void)loadCurrentURL {
    NSArray *urls = kMusicSourceURLs();
    if (self.urlIndex >= urls.count) {
        [self.loadingIndicator stopAnimating];
        [self showLoadError];
        return;
    }
    NSString *urlStr = urls[self.urlIndex];
    NSURL *url = [NSURL URLWithString:urlStr];
    NSURLRequest *req = [NSURLRequest requestWithURL:url
                                         cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                     timeoutInterval:15.0];
    [self.loadingIndicator startAnimating];
    [self.webView loadRequest:req];
}

- (void)showLoadError {
    UILabel *err = [[UILabel alloc] initWithFrame:CGRectMake(20, 0, self.view.bounds.size.width - 40, 100)];
    err.center = self.view.center;
    err.text = @"音乐源加载失败\n请检查网络后重试";
    err.textColor = [UIColor lightGrayColor];
    err.textAlignment = NSTextAlignmentCenter;
    err.numberOfLines = 2;
    [self.view addSubview:err];
}

- (void)closeTapped {
    [self.webView stopLoading];
    [self dismissViewControllerAnimated:YES completion:nil];
}

#pragma mark - WKNavigationDelegate
- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation {
    [self.loadingIndicator stopAnimating];
}

- (void)webView:(WKWebView *)webView didFailNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    // 失败自动切下一条线路
    self.urlIndex += 1;
    [self loadCurrentURL];
}

- (void)webView:(WKWebView *)webView didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    self.urlIndex += 1;
    [self loadCurrentURL];
}

@end

#pragma mark - 对外入口（功能按钮点击调用）
/**
 * 弹出音乐播放器窗口
 * 在你现有插件功能按钮的点击事件里调用本方法即可
 */
static void presentMusicPlayer(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        MusicPlayerViewController *vc = [[MusicPlayerViewController alloc] init];
        vc.modalPresentationStyle = UIModalPresentationFullScreen;

        UIViewController *top = [UIApplication sharedApplication].keyWindow.rootViewController;
        while (top.presentedViewController) {
            top = top.presentedViewController;
        }
        [top presentViewController:vc animated:YES completion:nil];
    });
}

// ========== 现有插件集成示例 ==========
// 在你原来功能按钮的点击事件里：
//   [btn addTarget:[self class] action:@selector(onMusicButton) ...]
//   - (void)onMusicButton { presentMusicPlayer(); }

// ========== Tweak 入口（按需对接你的注入框架）==========
// %ctor
// {
//     // 插件加载完成后，功能按钮挂接到现有菜单
// }
