#import "OTAViewController.h"
#import "OTAHTTPServer.h"
#import "OTARootHelper.h"
#import "OTALicense.h"
#import "OTAAssets.h"
#import <QuartzCore/QuartzCore.h>

#pragma mark - 配色

static UIColor *XWBlue(void)   { return [UIColor colorWithRed:0.10 green:0.32 blue:0.72 alpha:1]; }
static UIColor *XWGreen(void)  { return [UIColor colorWithRed:0.13 green:0.59 blue:0.33 alpha:1]; }
static UIColor *XWRed(void)    { return [UIColor colorWithRed:0.85 green:0.22 blue:0.16 alpha:1]; }
static UIColor *XWGray(void)   { return [UIColor colorWithRed:0.53 green:0.56 blue:0.60 alpha:1]; }
static UIColor *XWCardBG(void) { return [UIColor colorWithRed:0.96 green:0.97 blue:0.98 alpha:1]; }

#pragma mark - 步骤卡片

@interface XWStepCard : UIView
@property (nonatomic, assign) NSInteger index;
@property (nonatomic, strong) UILabel *numLabel;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *descLabel;
@property (nonatomic, strong) UILabel *stateLabel;
@property (nonatomic, strong) UIButton *actionButton;
@property (nonatomic, assign) BOOL locked;
- (void)setBusy:(BOOL)busy;
- (instancetype)initWithIndex:(NSInteger)index
                        title:(NSString *)title
                         desc:(NSString *)desc
                  buttonTitle:(NSString *)buttonTitle;
// state: 0 未做  1 进行中  2 已完成  3 失败
- (void)setState:(NSInteger)state status:(NSString *)status;
@end

@implementation XWStepCard

- (instancetype)initWithIndex:(NSInteger)index
                        title:(NSString *)title
                         desc:(NSString *)desc
                  buttonTitle:(NSString *)buttonTitle {
    self = [super initWithFrame:CGRectZero];
    if (!self) return nil;
    self.index = index;
    self.backgroundColor = XWCardBG();
    self.layer.cornerRadius = 12;
    self.clipsToBounds = YES;

    _numLabel = [[UILabel alloc] init];
    _numLabel.text = [NSString stringWithFormat:@"%ld", (long)index];
    _numLabel.font = [UIFont boldSystemFontOfSize:15];
    _numLabel.textColor = [UIColor whiteColor];
    _numLabel.textAlignment = NSTextAlignmentCenter;
    _numLabel.backgroundColor = [UIColor colorWithWhite:0.75 alpha:1];
    _numLabel.layer.cornerRadius = 15;
    _numLabel.clipsToBounds = YES;
    [self addSubview:_numLabel];

    _titleLabel = [[UILabel alloc] init];
    _titleLabel.text = title;
    _titleLabel.font = [UIFont boldSystemFontOfSize:15];
    _titleLabel.textColor = [UIColor colorWithWhite:0.10 alpha:1];
    [self addSubview:_titleLabel];

    _descLabel = [[UILabel alloc] init];
    _descLabel.text = desc;
    _descLabel.numberOfLines = 2;
    _descLabel.font = [UIFont systemFontOfSize:11];
    _descLabel.textColor = XWGray();
    [self addSubview:_descLabel];

    _stateLabel = [[UILabel alloc] init];
    _stateLabel.font = [UIFont systemFontOfSize:11];
    _stateLabel.textColor = XWGray();
    _stateLabel.text = @"未执行";
    [self addSubview:_stateLabel];

    _actionButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_actionButton setTitle:buttonTitle forState:UIControlStateNormal];
    [_actionButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    _actionButton.titleLabel.font = [UIFont boldSystemFontOfSize:13];
    _actionButton.backgroundColor = XWBlue();
    _actionButton.layer.cornerRadius = 8;
    [self addSubview:_actionButton];

    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat W = self.bounds.size.width;
    CGFloat H = self.bounds.size.height;
    _numLabel.frame = CGRectMake(14, (H - 30) / 2 - 12, 30, 30);

    CGFloat left = 56;
    CGFloat btnW = 78;
    _actionButton.frame = CGRectMake(W - btnW - 14, H - 44, btnW, 32);
    CGFloat textW = W - left - btnW - 28;

    _titleLabel.frame = CGRectMake(left, 14, textW, 20);
    _descLabel.frame = CGRectMake(left, 35, W - left - 28, 30);
    _stateLabel.frame = CGRectMake(left, H - 28, W - left - 28, 18);
}

- (void)setBusy:(BOOL)busy {
    _actionButton.enabled = (!busy && !self.locked);
    _actionButton.alpha = busy ? 0.55 : (self.locked ? 0.45 : 1.0);
}

- (void)setLocked:(BOOL)locked {
    _locked = locked;
    _actionButton.enabled = !locked;
    _actionButton.alpha = locked ? 0.45 : 1.0;
}

- (void)setState:(NSInteger)state status:(NSString *)status {
    UIColor *c = [UIColor colorWithWhite:0.75 alpha:1];
    if (state == 1) c = XWBlue();
    if (state == 2) c = XWGreen();
    if (state == 3) c = XWRed();
    _numLabel.backgroundColor = c;
    _stateLabel.textColor = (state == 2) ? XWGreen() : ((state == 3) ? XWRed() : XWGray());
    if (status.length) _stateLabel.text = status;
    if (state != 1) [self setBusy:NO];
}

@end

#pragma mark - 主控制器

@interface OTAViewController () <UITextFieldDelegate, UIAlertViewDelegate>
@property (nonatomic, strong) OTAHTTPServer *server;
@property (nonatomic, strong) UIScrollView *scroll;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UILabel *tipLabel;
@property (nonatomic, strong) UITextView *logView;
@property (nonatomic, strong) UIView *activationView;
@property (nonatomic, strong) UILabel *activationHint;
@property (nonatomic, strong) UITextField *codeField;

@property (nonatomic, strong) XWStepCard *card1;
@property (nonatomic, strong) XWStepCard *card2;
@property (nonatomic, strong) XWStepCard *card3;
@property (nonatomic, strong) XWStepCard *card4;

@property (nonatomic, assign) BOOL mainStarted;
@property (nonatomic, assign) BOOL serverOK;
@property (nonatomic, strong) NSString *serverError;
@property (nonatomic, assign) BOOL rootOK;

@property (nonatomic, strong) NSTimer *watcher;
@property (nonatomic, assign) BOOL autoOff;
@property (nonatomic, assign) unsigned long long lastBytes;
@property (nonatomic, assign) NSInteger idleTicks;
@property (nonatomic, assign) BOOL step4Done;
@end

@implementation OTAViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"小旺数码";
    self.view.backgroundColor = [UIColor whiteColor];

    [self startServer];

    if ([OTALicense isActivated]) {
        [self startMain];
        [self probeRoot];
    } else {
        [self showActivationUI];
    }
}

- (void)startServer {
    self.server = [[OTAHTTPServer alloc] init];
    __unsafe_unretained typeof(self) wf = self;
    self.server.onLog = ^(NSString *line) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [wf appendLog:line];
        });
    };
    NSError *err = nil;
    self.serverOK = [self.server startOnPort:9488 error:&err];
    self.serverError = err.localizedDescription ?: @"未知错误";
}

#pragma mark - 激活页

- (void)showActivationUI {
    CGFloat W = self.view.bounds.size.width;
    CGFloat H = self.view.bounds.size.height;

    UIView *root = [[UIView alloc] initWithFrame:self.view.bounds];
    root.backgroundColor = [UIColor whiteColor];
    root.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:root];
    self.activationView = root;

    UIScrollView *scroll = [[UIScrollView alloc] initWithFrame:root.bounds];
    scroll.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    scroll.contentSize = CGSizeMake(W, MAX(H, 600));
    scroll.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    [root addSubview:scroll];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismissKeyboard)];
    [scroll addGestureRecognizer:tap];

    CGFloat y = 40;

    UILabel *brand = [[UILabel alloc] initWithFrame:CGRectMake(20, y, W - 40, 36)];
    brand.text = @"小旺数码";
    brand.font = [UIFont boldSystemFontOfSize:28];
    brand.textColor = XWBlue();
    brand.textAlignment = NSTextAlignmentCenter;
    [scroll addSubview:brand];
    y += 40;

    UILabel *sub = [[UILabel alloc] initWithFrame:CGRectMake(20, y, W - 40, 20)];
    sub.text = @"iOS 18.7.8 · 四步延迟升级";
    sub.font = [UIFont systemFontOfSize:13];
    sub.textColor = XWGray();
    sub.textAlignment = NSTextAlignmentCenter;
    [scroll addSubview:sub];
    y += 34;

    UIView *card = [[UIView alloc] initWithFrame:CGRectMake(18, y, W - 36, 268)];
    card.backgroundColor = XWCardBG();
    card.layer.cornerRadius = 12;
    card.clipsToBounds = YES;
    [scroll addSubview:card];

    CGFloat cw = W - 36;
    CGFloat cy = 16;

    UILabel *tip = [[UILabel alloc] initWithFrame:CGRectMake(14, cy, cw - 28, 34)];
    tip.text = @"首次使用需凭本机机器码获取激活码\n一机一码，激活后本机永久可用";
    tip.numberOfLines = 2;
    tip.font = [UIFont systemFontOfSize:12];
    tip.textColor = [UIColor darkGrayColor];
    tip.textAlignment = NSTextAlignmentCenter;
    [card addSubview:tip];
    cy += 42;

    UILabel *mcTitle = [[UILabel alloc] initWithFrame:CGRectMake(14, cy, cw - 28, 16)];
    mcTitle.text = @"本机机器码";
    mcTitle.font = [UIFont systemFontOfSize:11];
    mcTitle.textColor = XWGray();
    mcTitle.textAlignment = NSTextAlignmentCenter;
    [card addSubview:mcTitle];
    cy += 18;

    UILabel *mc = [[UILabel alloc] initWithFrame:CGRectMake(14, cy, cw - 28, 28)];
    mc.text = [OTALicense machineCode];
    mc.font = [UIFont fontWithName:@"Courier-Bold" size:21] ?: [UIFont boldSystemFontOfSize:21];
    mc.textAlignment = NSTextAlignmentCenter;
    mc.textColor = XWBlue();
    [card addSubview:mc];
    cy += 30;

    UIButton *copyBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    copyBtn.frame = CGRectMake(cw / 2 - 70, cy, 140, 28);
    [copyBtn setTitle:@"复制机器码" forState:UIControlStateNormal];
    copyBtn.titleLabel.font = [UIFont systemFontOfSize:12];
    [copyBtn addTarget:self action:@selector(copyMachine) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:copyBtn];
    cy += 34;

    self.codeField = [[UITextField alloc] initWithFrame:CGRectMake(14, cy, cw - 28, 40)];
    self.codeField.placeholder = @"激活码 XW-XXXX-XXXX-XXXX";
    self.codeField.font = [UIFont systemFontOfSize:13];
    self.codeField.textAlignment = NSTextAlignmentCenter;
    self.codeField.borderStyle = UITextBorderStyleRoundedRect;
    self.codeField.autocapitalizationType = UITextAutocapitalizationTypeAllCharacters;
    self.codeField.autocorrectionType = UITextAutocorrectionTypeNo;
    self.codeField.returnKeyType = UIReturnKeyDone;
    self.codeField.delegate = self;
    [card addSubview:self.codeField];
    cy += 48;

    UIButton *activateBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    activateBtn.frame = CGRectMake(14, cy, cw - 28, 42);
    [activateBtn setTitle:@"立即激活" forState:UIControlStateNormal];
    activateBtn.titleLabel.font = [UIFont boldSystemFontOfSize:15];
    activateBtn.backgroundColor = XWGreen();
    [activateBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    activateBtn.layer.cornerRadius = 8;
    [activateBtn addTarget:self action:@selector(doActivate) forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:activateBtn];
    cy += 50;

    self.activationHint = [[UILabel alloc] initWithFrame:CGRectMake(14, cy, cw - 28, 30)];
    self.activationHint.numberOfLines = 2;
    self.activationHint.font = [UIFont systemFontOfSize:11];
    self.activationHint.textColor = XWRed();
    self.activationHint.textAlignment = NSTextAlignmentCenter;
    self.activationHint.text = @"把机器码发给库克远房老表获取激活码";
    [card addSubview:self.activationHint];

    y += 284;

    UILabel *contact = [[UILabel alloc] initWithFrame:CGRectMake(18, y, W - 36, 18)];
    contact.text = @"获取激活码 / 售后";
    contact.font = [UIFont systemFontOfSize:12];
    contact.textColor = XWGray();
    contact.textAlignment = NSTextAlignmentCenter;
    [scroll addSubview:contact];
    y += 22;

    UILabel *who = [[UILabel alloc] initWithFrame:CGRectMake(18, y, W - 36, 28)];
    who.text = @"库克远房老表";
    who.font = [UIFont boldSystemFontOfSize:19];
    who.textColor = XWBlue();
    who.textAlignment = NSTextAlignmentCenter;
    [scroll addSubview:who];
    y += 32;

    UILabel *wx = [[UILabel alloc] initWithFrame:CGRectMake(18, y, W - 36, 22)];
    wx.text = @"微信号 13319551049";
    wx.font = [UIFont systemFontOfSize:16];
    wx.textAlignment = NSTextAlignmentCenter;
    [scroll addSubview:wx];
    y += 26;

    UIButton *wxBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    wxBtn.frame = CGRectMake(W / 2 - 70, y, 140, 30);
    [wxBtn setTitle:@"复制微信号" forState:UIControlStateNormal];
    wxBtn.titleLabel.font = [UIFont systemFontOfSize:12];
    [wxBtn addTarget:self action:@selector(copyWechat) forControlEvents:UIControlEventTouchUpInside];
    [scroll addSubview:wxBtn];
}

- (void)dismissKeyboard {
    [self.codeField resignFirstResponder];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    [self doActivate];
    return YES;
}

- (void)copyMachine {
    [UIPasteboard generalPasteboard].string = [OTALicense machineCode];
    self.activationHint.textColor = XWGreen();
    self.activationHint.text = @"已复制机器码，发给库克远房老表";
}

- (void)copyWechat {
    [UIPasteboard generalPasteboard].string = @"13319551049";
    self.activationHint.textColor = XWGreen();
    self.activationHint.text = @"微信号已复制：13319551049";
}

- (void)doActivate {
    [self.codeField resignFirstResponder];
    NSString *code = self.codeField.text ?: @"";
    if ([OTALicense activateWithCode:code]) {
        self.activationHint.textColor = XWGreen();
        self.activationHint.text = @"激活成功，正在进入主界面…";
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [self.activationView removeFromSuperview];
            self.activationView = nil;
            [self startMain];
            [self probeRoot];
        });
    } else {
        self.activationHint.textColor = XWRed();
        self.activationHint.text = @"激活码不对：核对机器码后重新联系";
        self.codeField.text = @"";
    }
}

#pragma mark - 主界面

- (void)startMain {
    if (self.mainStarted) return;
    self.mainStarted = YES;

    CGFloat W = self.view.bounds.size.width;
    CGFloat H = self.view.bounds.size.height;

    UIScrollView *scroll = [[UIScrollView alloc] initWithFrame:CGRectMake(0, 0, W, H)];
    scroll.alwaysBounceVertical = YES;
    scroll.contentSize = CGSizeMake(W, 800);
    [self.view addSubview:scroll];
    self.scroll = scroll;

    CGFloat y = 14;

    UILabel *brand = [[UILabel alloc] initWithFrame:CGRectMake(18, y, W - 36, 32)];
    brand.text = @"小旺数码 · 四步延迟升级";
    brand.font = [UIFont boldSystemFontOfSize:20];
    brand.textColor = XWBlue();
    [scroll addSubview:brand];
    y += 34;

    UILabel *sub = [[UILabel alloc] initWithFrame:CGRectMake(18, y, W - 36, 18)];
    sub.text = @"目标版本 iOS / iPadOS 18.7.8 (22H352) · 延迟 90 天";
    sub.font = [UIFont systemFontOfSize:11];
    sub.textColor = XWGray();
    [scroll addSubview:sub];
    y += 24;

    // 状态条
    UIView *statusBar = [[UIView alloc] initWithFrame:CGRectMake(14, y, W - 28, 56)];
    statusBar.backgroundColor = XWCardBG();
    statusBar.layer.cornerRadius = 10;
    [scroll addSubview:statusBar];

    self.statusLabel = [[UILabel alloc] initWithFrame:CGRectMake(12, 8, W - 28 - 24, 40)];
    self.statusLabel.numberOfLines = 2;
    self.statusLabel.font = [UIFont systemFontOfSize:12];
    self.statusLabel.textColor = [UIColor darkGrayColor];
    self.statusLabel.text = @"读取中…";
    [statusBar addSubview:self.statusLabel];

    self.tipLabel = [[UILabel alloc] initWithFrame:CGRectMake(18, y + 62, W - 36, 16)];
    self.tipLabel.font = [UIFont systemFontOfSize:11];
    self.tipLabel.textColor = XWRed();
    self.tipLabel.text = @"";
    [scroll addSubview:self.tipLabel];

    y += 86;

    CGFloat cardW = W - 28;
    CGFloat cardH = 104;

    self.card1 = [[XWStepCard alloc] initWithIndex:1
                                            title:@"开启监管"
                                             desc:@"写入监督标记，系统才会接受 90 天延迟策略"
                                      buttonTitle:@"开启"];
    self.card1.frame = CGRectMake(14, y, cardW, cardH);
    [self.card1.actionButton addTarget:self action:@selector(doStep1) forControlEvents:UIControlEventTouchUpInside];
    [scroll addSubview:self.card1];
    y += cardH + 10;

    self.card2 = [[XWStepCard alloc] initWithIndex:2
                                            title:@"装描述文件"
                                             desc:@"内置 iPhone / iPad 两个版本的 18.7.8 延迟描述文件"
                                      buttonTitle:@"去安装"];
    self.card2.frame = CGRectMake(14, y, cardW, cardH);
    [self.card2.actionButton addTarget:self action:@selector(doStep2) forControlEvents:UIControlEventTouchUpInside];
    [scroll addSubview:self.card2];
    y += cardH + 10;

    self.card3 = [[XWStepCard alloc] initWithIndex:3
                                            title:@"无感安装 MobileAsset"
                                             desc:@"静默写入 com.apple.MobileAsset.plist 并刷新缓存"
                                      buttonTitle:@"安装"];
    self.card3.frame = CGRectMake(14, y, cardW, cardH);
    [self.card3.actionButton addTarget:self action:@selector(doStep3) forControlEvents:UIControlEventTouchUpInside];
    [scroll addSubview:self.card3];
    y += cardH + 10;

    self.card4 = [[XWStepCard alloc] initWithIndex:4
                                            title:@"关闭监管"
                                             desc:@"下载到最后一格 / 正在安装时点，让更新能装完"
                                      buttonTitle:@"关闭"];
    self.card4.frame = CGRectMake(14, y, cardW, cardH);
    self.card4.actionButton.backgroundColor = XWRed();
    [self.card4.actionButton addTarget:self action:@selector(doStep4) forControlEvents:UIControlEventTouchUpInside];
    [scroll addSubview:self.card4];
    y += cardH + 12;

    // 自动模式 + 进度
    UILabel *autoLabel = [[UILabel alloc] initWithFrame:CGRectMake(18, y, W - 140, 20)];
    autoLabel.text = @"下载完成后自动关监管";
    autoLabel.font = [UIFont systemFontOfSize:12];
    autoLabel.textColor = XWGray();
    [scroll addSubview:autoLabel];

    UISwitch *sw = [[UISwitch alloc] initWithFrame:CGRectMake(W - 70, y - 6, 51, 31)];
    sw.on = NO;
    [sw addTarget:self action:@selector(autoSwitchChanged:) forControlEvents:UIControlEventValueChanged];
    [scroll addSubview:sw];
    y += 30;

    UILabel *prog = [[UILabel alloc] initWithFrame:CGRectMake(18, y, W - 36, 18)];
    prog.tag = 9901;
    prog.font = [UIFont systemFontOfSize:11];
    prog.textColor = XWGray();
    prog.text = @"进度：待检测";
    [scroll addSubview:prog];
    y += 22;

    CGFloat halfW = (W - 46) / 2;
    UIButton *refresh = [UIButton buttonWithType:UIButtonTypeSystem];
    refresh.frame = CGRectMake(18, y, halfW, 36);
    [refresh setTitle:@"刷新状态" forState:UIControlStateNormal];
    refresh.titleLabel.font = [UIFont systemFontOfSize:13];
    refresh.layer.borderColor = [UIColor colorWithWhite:0.86 alpha:1].CGColor;
    refresh.layer.borderWidth = 1;
    refresh.layer.cornerRadius = 8;
    [refresh addTarget:self action:@selector(refreshStatus) forControlEvents:UIControlEventTouchUpInside];
    [scroll addSubview:refresh];

    UIButton *clean = [UIButton buttonWithType:UIButtonTypeSystem];
    clean.frame = CGRectMake(28 + halfW, y, halfW, 36);
    [clean setTitle:@"升级完成后清理" forState:UIControlStateNormal];
    clean.titleLabel.font = [UIFont systemFontOfSize:13];
    clean.layer.borderColor = [UIColor colorWithWhite:0.86 alpha:1].CGColor;
    clean.layer.borderWidth = 1;
    clean.layer.cornerRadius = 8;
    [clean addTarget:self action:@selector(doCleanup) forControlEvents:UIControlEventTouchUpInside];
    [scroll addSubview:clean];
    y += 44;

    // 日志
    UILabel *logTitle = [[UILabel alloc] initWithFrame:CGRectMake(18, y, W - 36, 16)];
    logTitle.text = @"运行日志";
    logTitle.font = [UIFont systemFontOfSize:11];
    logTitle.textColor = XWGray();
    [scroll addSubview:logTitle];
    y += 18;

    CGFloat logH = H - y - 46;
    if (logH < 150) logH = 150;
    self.logView = [[UITextView alloc] initWithFrame:CGRectMake(14, y, W - 28, logH)];
    self.logView.editable = NO;
    self.logView.font = [UIFont systemFontOfSize:11];
    self.logView.backgroundColor = XWCardBG();
    self.logView.layer.cornerRadius = 10;
    self.logView.textContainerInset = UIEdgeInsetsMake(8, 8, 8, 8);
    [scroll addSubview:self.logView];
    y += logH + 6;

    UILabel *footer = [[UILabel alloc] initWithFrame:CGRectMake(18, y, W - 36, 18)];
    footer.text = @"小旺数码 · 库克远房老表 · 微信号 13319551049";
    footer.font = [UIFont systemFontOfSize:10];
    footer.textColor = XWGray();
    footer.textAlignment = NSTextAlignmentCenter;
    [scroll addSubview:footer];

    scroll.contentSize = CGSizeMake(W, y + 30);

    if (self.serverOK) {
        [self appendLog:[NSString stringWithFormat:@"服务 %@:%d（电脑端可连）",
                         [self.server localIP], [self.server boundPort]]];
    } else {
        [self appendLog:[NSString stringWithFormat:@"服务启动失败：%@", self.serverError]];
    }
    [self appendLog:@"四步做完之前不要重启手机，按顺序来"];
    [self refreshStatus];
}

- (void)probeRoot {
    __unsafe_unretained typeof(self) wf = self;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        BOOL ok = [OTARootHelper isRootCapable];
        NSString *txt = [OTARootHelper probeText];
        dispatch_async(dispatch_get_main_queue(), ^{
            wf.rootOK = ok;
            if (ok) {
                [wf appendLog:[NSString stringWithFormat:@"提权正常（%@）", txt]];
                wf.tipLabel.text = @"";
            } else {
                [wf appendLog:[NSString stringWithFormat:@"提权失败：%@", txt]];
                wf.tipLabel.text = @"⚠️ 拿不到 root：本 App 必须用 TrollStore 安装";
                for (XWStepCard *c in @[wf.card1, wf.card2, wf.card3, wf.card4]) {
                    c.locked = YES;
                }
            }
        });
    });
}

- (void)appendLog:(NSString *)line {
    if (!line.length) return;
    NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
    fmt.dateFormat = @"HH:mm:ss";
    NSString *ts = [fmt stringFromDate:[NSDate date]];
    NSString *all = [NSString stringWithFormat:@"[%@] %@\n%@", ts, line, self.logView.text ?: @""];
    if (all.length > 6000) all = [all substringToIndex:6000];
    self.logView.text = all;
    [self.logView scrollRangeToVisible:NSMakeRange(0, 0)];
}

- (BOOL)ensureActivated {
    if ([OTALicense isActivated]) return YES;
    [self appendLog:@"未激活：重启 App 输入激活码"];
    return NO;
}

- (void)setBusy:(BOOL)busy on:(XWStepCard *)card {
    [card setBusy:busy];
    if (busy) {
        [card setState:1 status:@"执行中…"];
        [card setBusy:YES];
    }
}

- (void)refreshStatus {
    if (!self.statusLabel) return;
    self.statusLabel.text = @"读取中…";
    __unsafe_unretained typeof(self) wf = self;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        NSString *summary = [OTARootHelper statusSummary];
        BOOL sup = [OTARootHelper isSupervised];
        NSInteger cnt = [OTARootHelper installedProfileCount];
        NSString *delay = (cnt >= 0) ? [OTARootHelper delayValueText] : @"";
        BOOL asset = [OTARootHelper assetInstalled];
        NSString *progText = [OTARootHelper updateProgressText];

        dispatch_async(dispatch_get_main_queue(), ^{
            wf.statusLabel.text = summary;
            [wf.card1 setState:sup ? 2 : 0 status:sup ? @"已开启监管 ✔" : @"未开启"];

            if (cnt >= 0) {
                [wf.card2 setState:cnt > 0 ? 2 : 0
                            status:[NSString stringWithFormat:@"检测到 %ld 个描述文件 · 延迟 %@",
                                    (long)cnt, delay]];
            } else {
                [wf.card2 setState:0 status:@"描述文件目录读取失败"];
            }

            [wf.card3 setState:asset ? 2 : 0 status:asset ? @"MobileAsset 已就位 ✔" : @"未安装"];

            if (sup) {
                [wf.card4 setState:0 status:@"监管还开着，等下载到最后再点"];
            } else if (wf.step4Done) {
                [wf.card4 setState:2 status:@"已解除监管 ✔"];
            } else {
                [wf.card4 setState:0 status:@"前三步做完、下载快结束时再点"];
            }

            UILabel *prog = (UILabel *)[wf.scroll viewWithTag:9901];
            if (prog) prog.text = [NSString stringWithFormat:@"进度：%@", progText];
        });
    });
}

#pragma mark - ①

- (void)doStep1 {
    if (![self ensureActivated]) return;
    [self setBusy:YES on:self.card1];
    [self appendLog:@"① 开始开启监管…"];
    __unsafe_unretained typeof(self) wf = self;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        BOOL ok = NO;
        [OTARootHelper step1EnableSupervision:&ok log:nil];
        dispatch_async(dispatch_get_main_queue(), ^{
            [wf.card1 setState:ok ? 2 : 3 status:ok ? @"已开启监管 ✔" : @"失败，看日志"];
            [wf appendLog:ok ? @"① 监管已开启 ✔" : @"① 开启监管失败"];
            [wf refreshStatus];
        });
    });
}

#pragma mark - ②

- (void)doStep2 {
    if (![self ensureActivated]) return;
    [self setBusy:YES on:self.card2];
    [self appendLog:@"② 准备描述文件…"];
    __unsafe_unretained typeof(self) wf = self;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        BOOL ok = NO;
        NSString *detail = [OTARootHelper step2PrepareProfile:&ok log:nil];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!ok) {
                [wf.card2 setState:3 status:@"描述文件写入失败"];
                [wf appendLog:detail];
                return;
            }
            [wf appendLog:detail];
            [wf.card2 setState:1 status:@"请在 Safari / 设置里完成安装"];

            if (!wf.serverOK) {
                [wf.card2 setState:3 status:@"本机服务没起来，无法跳转"];
                return;
            }
            NSString *url = [NSString stringWithFormat:@"http://127.0.0.1:%d/profile.mobileconfig",
                             [wf.server boundPort]];
            [wf openURLString:url];
            [wf showStep2Guide];
        });
    });
}

- (void)openURLString:(NSString *)s {
    NSURL *u = [NSURL URLWithString:s];
    UIApplication *app = [UIApplication sharedApplication];
    if ([app respondsToSelector:@selector(openURL:options:completionHandler:)]) {
        [app openURL:u options:@{} completionHandler:nil];
    } else {
        [app performSelector:@selector(openURL:) withObject:u];
    }
}

- (void)showStep2Guide {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"安装描述文件"
        message:@"1. Safari 会提示「此网站正尝试下载一个配置描述文件」→ 点「允许」\n"
                @"2. 回桌面打开「设置」，最上面会出现「已下载描述文件」→ 点进去\n"
                @"3. 右上角「安装」→ 输入锁屏密码 → 再点「安装」\n"
                @"4. 装完回到本 App，点「刷新状态」，描述文件应显示 ≥1 个"
        preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"知道了" style:UIAlertActionStyleDefault handler:nil]];
    __unsafe_unretained typeof(self) wf = self;
    [a addAction:[UIAlertAction actionWithTitle:@"本机地址打不开？用官网链接"
                                          style:UIAlertActionStyleDefault
                                        handler:^(UIAlertAction *x) {
        BOOL pad = ([[UIDevice currentDevice] userInterfaceIdiom] == UIUserInterfaceIdiomPad);
        [wf openURLString:[OTAAssets remoteProfileURLForPad:pad]];
    }]];
    [self presentViewController:a animated:YES completion:nil];
}

#pragma mark - ③

- (void)doStep3 {
    if (![self ensureActivated]) return;
    [self setBusy:YES on:self.card3];
    [self appendLog:@"③ 开始无感安装 MobileAsset…"];
    __unsafe_unretained typeof(self) wf = self;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        BOOL ok = NO;
        NSString *detail = [OTARootHelper step3InstallAsset:&ok log:nil];
        dispatch_async(dispatch_get_main_queue(), ^{
            [wf appendLog:detail];
            [wf.card3 setState:ok ? 2 : 3 status:ok ? @"MobileAsset 已就位 ✔" : @"失败，看日志"];
            [wf appendLog:ok ? @"③ 无感安装完成 ✔" : @"③ 无感安装有失败项"];
            [wf refreshStatus];
        });
    });
}

#pragma mark - ④

- (void)doStep4 {
    if (![self ensureActivated]) return;
    NSString *prog = [OTARootHelper updateProgressText];

    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"现在关监管？"
        message:[NSString stringWithFormat:
                 @"当前下载进度：%@\n\n"
                 @"只有「下载到最后一格」或「正在准备更新」时才点。\n"
                 @"太早点会让更新直接消失，要重新下载。\n\n"
                 @"关闭后：设置→通用→软件更新 会继续把 18.7.8 装完。", prog]
        preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [a addAction:[UIAlertAction actionWithTitle:@"确认关闭" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x) {
        [self runStep4];
    }]];
    [self presentViewController:a animated:YES completion:nil];
}

- (void)runStep4 {
    [self setBusy:YES on:self.card4];
    [self appendLog:@"④ 关闭监管…"];
    __unsafe_unretained typeof(self) wf = self;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        BOOL ok = NO;
        NSString *detail = [OTARootHelper step4RemoveSupervision:&ok log:nil];
        dispatch_async(dispatch_get_main_queue(), ^{
            [wf appendLog:detail];
            wf.step4Done = ok;
            [wf.card4 setState:ok ? 2 : 3 status:ok ? @"已解除监管 ✔" : @"还没关掉，看日志"];
            [wf refreshStatus];
        });
    });
}

- (void)autoSwitchChanged:(UISwitch *)sw {
    self.autoOff = sw.on;
    self.idleTicks = 0;
    self.lastBytes = 0;
    if (sw.on) {
        [self appendLog:@"已开启自动模式：下载完成后自动关监管（每 3 秒查一次）"];
        [self startWatcher];
    } else {
        [self appendLog:@"自动模式已关闭"];
        [self stopWatcher];
    }
}

- (void)startWatcher {
    [self stopWatcher];
    self.watcher = [NSTimer scheduledTimerWithTimeInterval:3.0
                                                    target:self
                                                  selector:@selector(tickWatcher)
                                                  userInfo:nil
                                                   repeats:YES];
}

- (void)stopWatcher {
    if (self.watcher) {
        [self.watcher invalidate];
        self.watcher = nil;
    }
}

- (void)tickWatcher {
    if (!self.autoOff || self.step4Done) return;
    __unsafe_unretained typeof(self) wf = self;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        unsigned long long b = [OTARootHelper updateDownloadedBytes];
        dispatch_async(dispatch_get_main_queue(), ^{
            UILabel *prog = (UILabel *)[wf.scroll viewWithTag:9901];
            if (prog) prog.text = [NSString stringWithFormat:@"进度：%@", [OTARootHelper updateProgressText]];

            if (b > 200ULL * 1024ULL * 1024ULL && b == wf.lastBytes) {
                wf.idleTicks++;
            } else {
                wf.idleTicks = 0;
            }
            wf.lastBytes = b;

            // 大小 60 秒不再变化（20 个 tick）就认为下载完成
            if (wf.idleTicks >= 20) {
                [wf appendLog:@"检测到下载已停止增长，自动执行第 4 步"];
                [wf stopWatcher];
                [wf runStep4];
            }
        });
    });
}

#pragma mark - 收尾

- (void)doCleanup {
    if (![self ensureActivated]) return;
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"升级完成后清理"
        message:@"升级并激活完新系统后点这里：删除无感文件、清掉残留设置。\n"
                @"描述文件请到「设置→通用→VPN与设备管理」手动删除（删完软件更新恢复正常）。"
        preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [a addAction:[UIAlertAction actionWithTitle:@"开始清理" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x) {
        [self appendLog:@"清理残留…"];
        __unsafe_unretained typeof(self) wf = self;
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            BOOL ok = NO;
            NSString *d = [OTARootHelper cleanupAfterUpdate:&ok log:nil];
            dispatch_async(dispatch_get_main_queue(), ^{
                [wf appendLog:d];
                [wf refreshStatus];
            });
        });
    }]];
    [self presentViewController:a animated:YES completion:nil];
}

@end
