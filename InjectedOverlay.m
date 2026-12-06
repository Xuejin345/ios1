#import "InjectedOverlay.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

#pragma mark - 穿透窗口：空白区域不拦截触摸

@interface PassThroughWindow : UIWindow
@end
@implementation PassThroughWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *v = [super hitTest:point withEvent:event];
    if (v == self || v == self.rootViewController.view) {
        return nil;
    }
    return v;
}
@end

#pragma mark - 数据模型

typedef NS_ENUM(NSInteger, MCSettingType) {
    MCSettingToggle = 0,
    MCSettingSlider = 1,
    MCSettingMode   = 2,
};

@interface MCSetting : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, assign) MCSettingType type;
@property (nonatomic, assign) BOOL boolValue;
@property (nonatomic, assign) float floatValue;
@property (nonatomic, assign) float minValue;
@property (nonatomic, assign) float maxValue;
@property (nonatomic, strong) NSArray<NSString *> *modes;
@property (nonatomic, assign) NSInteger modeIndex;
@end
@implementation MCSetting @end

@interface MCModule : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, assign) BOOL enabled;
@property (nonatomic, assign) BOOL expanded;
@property (nonatomic, assign) BOOL shortcutActive;
@property (nonatomic, strong) NSArray<MCSetting *> *settings;
@end
@implementation MCModule @end

@interface MCCategory : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, strong) NSArray<MCModule *> *modules;
@end
@implementation MCCategory @end

static MCSetting *ToggleS(NSString *n, BOOL v) {
    MCSetting *s = [MCSetting new]; s.name = n; s.type = MCSettingToggle; s.boolValue = v; return s;
}
static MCSetting *SliderS(NSString *n, float v, float mn, float mx) {
    MCSetting *s = [MCSetting new]; s.name = n; s.type = MCSettingSlider;
    s.floatValue = v; s.minValue = mn; s.maxValue = mx; return s;
}
static MCSetting *ModeS(NSString *n, NSArray<NSString *> *modes, NSInteger idx) {
    MCSetting *s = [MCSetting new]; s.name = n; s.type = MCSettingMode;
    s.modes = modes; s.modeIndex = idx; return s;
}
static MCModule *Module(NSString *n, BOOL on, NSArray<MCSetting *> *settings) {
    MCModule *m = [MCModule new]; m.name = n; m.enabled = on; m.settings = settings ?: @[]; return m;
}
static MCCategory *MakeCategory(NSString *n, NSArray<MCModule *> *mods) {
    MCCategory *c = [MCCategory new]; c.name = n; c.modules = mods; return c;
}

static UIColor *Accent(void)  { return [UIColor colorWithRed:0.58 green:0.30 blue:0.93 alpha:1.0]; }
static UIColor *HeaderBg(void){ return [UIColor colorWithWhite:0.13 alpha:1.0]; }
static UIColor *SideBg(void)  { return [UIColor colorWithWhite:0.02 alpha:0.65]; }
static UIColor *RowBg(void)   { return [UIColor colorWithWhite:1.0 alpha:0.05]; }
static UIColor *SetBg(void)   { return [UIColor colorWithWhite:1.0 alpha:0.03]; }
static UIColor *DimText(void) { return [UIColor colorWithWhite:1.0 alpha:0.55]; }

static const void *kModuleKey     = &kModuleKey;
static const void *kSettingKey    = &kSettingKey;
static const void *kValueKey      = &kValueKey;
static const void *kIsShortcutKey = &kIsShortcutKey;

#pragma mark - 主类

@interface InjectedOverlay ()
@property (nonatomic, strong) UIWindow *window;
@property (nonatomic, strong) UIButton *spriteButton;
@property (nonatomic, strong) UIView *panel;
@property (nonatomic, strong) UIView *backdrop;
@property (nonatomic, strong) UIView *sidebar;
@property (nonatomic, strong) UIScrollView *contentScroll;
@property (nonatomic, strong) NSMutableArray<UIButton *> *categoryButtons;
@property (nonatomic, strong) NSMutableDictionary<NSString *, UIButton *> *shortcutButtons;
@property (nonatomic, strong) NSMutableArray<UILabel *> *toasts;
@property (nonatomic, strong) UIView *statusHUD;
@property (nonatomic, strong) NSMutableDictionary<NSString *, UILabel *> *statusLabels;
@property (nonatomic, strong) NSArray<MCCategory *> *categories;
@property (nonatomic, assign) NSInteger selectedCategory;
@property (nonatomic, assign) BOOL panelVisible;
@property (nonatomic, assign) CGPoint dragStart;
@property (nonatomic, assign) CGPoint dragOffset;
- (void)addTapAndDragTo:(UIView *)view tap:(SEL)tapSel;
- (void)addPanTo:(UIView *)view;
@end

@implementation InjectedOverlay

+ (instancetype)shared {
    static InjectedOverlay *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ instance = [[InjectedOverlay alloc] init]; });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _categories = [self buildModel];
        _selectedCategory = 0;
        _shortcutButtons = [NSMutableDictionary dictionary];
        _toasts = [NSMutableArray array];
        _statusLabels = [NSMutableDictionary dictionary];
    }
    return self;
}

- (NSArray<MCCategory *> *)buildModel {
    MCModule *killAura = Module(@"KillAura", NO, @[
        SliderS(@"范围", 4.2, 3.0, 6.0),
        ModeS(@"锁定目标", @[@"最近", @"最低血量", @"随机"], 0),
        ToggleS(@"静默模式", NO),
    ]);
    MCModule *reach = Module(@"Hitbox", NO, @[ SliderS(@"距离", 4.0, 3.0, 6.0) ]);
    MCModule *velocity = Module(@"Velocity", NO, @[
        SliderS(@"水平抵消", 90, 0, 100),
        SliderS(@"垂直抵消", 100, 0, 100),
    ]);
    MCModule *autoClicker = Module(@"AutoClicker", NO, @[ SliderS(@"CPS", 12, 1, 20) ]);

    MCModule *fly = Module(@"Fly", NO, @[
        SliderS(@"速度", 1.0, 0.1, 3.0),
        ModeS(@"模式", @[@"正常", @"垂直"], 0),
    ]);
    MCModule *speed = Module(@"Speed", NO, @[ SliderS(@"速度倍率", 1.2, 1.0, 2.0) ]);
    MCModule *noFall = Module(@"NoFall", NO, @[]);
    MCModule *longJump = Module(@"LongJump", NO, @[ SliderS(@"力度", 1.5, 1.0, 3.0) ]);

    MCModule *autoArmor = Module(@"AutoArmor", NO, @[]);
    MCModule *fastPlace = Module(@"FastPlace", NO, @[ SliderS(@"延迟", 0, 0, 4) ]);
    MCModule *noSlow = Module(@"NoSlow", NO, @[]);

    MCModule *esp = Module(@"ESP", NO, @[
        ToggleS(@"方框", NO),
        ToggleS(@"射线", NO),
        ModeS(@"颜色", @[@"红", @"绿", @"蓝"], 0),
    ]);
    MCModule *tracers = Module(@"Tracers", NO, @[ SliderS(@"线宽", 1.0, 0.5, 3.0) ]);
    MCModule *nameTags = Module(@"Nametags", NO, @[ ToggleS(@"显示血量", NO) ]);
    MCModule *fullBright = Module(@"FullBright", NO, @[]);

    MCModule *xRay = Module(@"XRay", NO, @[ ModeS(@"矿石", @[@"钻石", @"铁", @"金", @"全部"], 0) ]);
    MCModule *fastBreak = Module(@"FastBreak", NO, @[ SliderS(@"倍率", 1.5, 1.0, 3.0) ]);

    MCModule *autoRespawn = Module(@"AutoRespawn", NO, @[]);
    MCModule *antiAFK = Module(@"AntiAFK", NO, @[ ToggleS(@"自动跳跃", NO) ]);

    return @[
        MakeCategory(@"战斗", @[ killAura, reach, velocity, autoClicker ]),
        MakeCategory(@"移动", @[ fly, speed, noFall, longJump ]),
        MakeCategory(@"玩家", @[ autoArmor, fastPlace, noSlow ]),
        MakeCategory(@"渲染", @[ esp, tracers, nameTags, fullBright ]),
        MakeCategory(@"世界", @[ xRay, fastBreak ]),
        MakeCategory(@"其他", @[ autoRespawn, antiAFK ]),
    ];
}

#pragma mark - 窗口 & 悬浮球

- (UIWindowScene *)activeWindowScene {
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]]) {
            UIWindowScene *ws = (UIWindowScene *)scene;
            if (ws.activationState == UISceneActivationStateForegroundActive) return ws;
        }
    }
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]]) return (UIWindowScene *)scene;
    }
    return nil;
}

- (void)show {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.window != nil) return;

        UIWindow *win = nil;
        if (@available(iOS 13.0, *)) {
            UIWindowScene *scene = [self activeWindowScene];
            if (scene) win = [[PassThroughWindow alloc] initWithWindowScene:scene];
            else       win = [[PassThroughWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
        } else {
            win = [[PassThroughWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
        }
        win.windowLevel = UIWindowLevelAlert + 100;
        win.backgroundColor = [UIColor clearColor];
        win.opaque = NO;
        win.rootViewController = [[UIViewController alloc] init];
        win.rootViewController.view.backgroundColor = [UIColor clearColor];
        win.rootViewController.view.opaque = NO;
        win.hidden = NO;
        self.window = win;

        [self buildSprite];
        [self refreshStatusHUD];
    });
}

- (void)hide {
    dispatch_async(dispatch_get_main_queue(), ^{
        for (UIButton *b in self.shortcutButtons.allValues) [b removeFromSuperview];
        [self.shortcutButtons removeAllObjects];
        for (UILabel *t in self.toasts) [t removeFromSuperview];
        [self.toasts removeAllObjects];
        [self.statusHUD removeFromSuperview];
        self.statusHUD = nil;
        [self.statusLabels removeAllObjects];
        [self.backdrop removeFromSuperview];
        self.backdrop = nil;
        self.window.hidden = YES;
        self.window = nil;
        self.panel = nil;
        self.spriteButton = nil;
        self.sidebar = nil;
        self.contentScroll = nil;
        self.categoryButtons = nil;
        self.panelVisible = NO;
    });
}

- (void)buildSprite {
    CGSize ss = [UIScreen mainScreen].bounds.size;
    CGFloat d = 52;

    UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
    btn.frame = CGRectMake(ss.width - d - 12, ss.height * 0.42, d, d);
    btn.layer.cornerRadius = d / 2;
    btn.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.7];
    btn.layer.borderColor = Accent().CGColor;
    btn.layer.borderWidth = 2;
    btn.layer.shadowColor = Accent().CGColor;
    btn.layer.shadowOpacity = 0.6;
    btn.layer.shadowRadius = 4;
    btn.layer.shadowOffset = CGSizeZero;
    btn.layer.shouldRasterize = YES;
    btn.layer.rasterizationScale = [UIScreen mainScreen].scale;

    [btn setTitle:@"S" forState:UIControlStateNormal];
    btn.titleLabel.font = [UIFont systemFontOfSize:24 weight:UIFontWeightBold];
    [btn setTitleColor:Accent() forState:UIControlStateNormal];

    [self addTapAndDragTo:btn tap:@selector(onSpriteTapGesture:)];
    [self.window.rootViewController.view addSubview:btn];
    self.spriteButton = btn;
}

- (void)onSpriteTapGesture:(UITapGestureRecognizer *)g {
    if (self.panelVisible) [self closePanel];
    else [self openPanel];
}

#pragma mark - 面板

- (void)buildPanel {
    CGSize ss = [UIScreen mainScreen].bounds.size;
    CGFloat w = 320, h = 440;

    UIView *panel = [[UIView alloc] initWithFrame:CGRectMake((ss.width - w) / 2,
                                                             (ss.height - h) / 2, w, h)];
    panel.backgroundColor = [UIColor clearColor];
    panel.layer.cornerRadius = 14;
    panel.layer.borderWidth = 1;
    panel.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.12].CGColor;
    panel.clipsToBounds = YES;

    CAGradientLayer *grad = [CAGradientLayer layer];
    grad.frame = panel.bounds;
    grad.colors = @[
        (id)[UIColor colorWithRed:0.13 green:0.08 blue:0.20 alpha:0.97].CGColor,
        (id)[UIColor colorWithRed:0.04 green:0.02 blue:0.08 alpha:0.97].CGColor,
    ];
    grad.startPoint = CGPointMake(0, 0);
    grad.endPoint = CGPointMake(0, 1);
    [panel.layer insertSublayer:grad atIndex:0];

    self.panel = panel;

    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, 42)];
    header.backgroundColor = HeaderBg();

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(14, 0, w - 110, 42)];
    title.text = @"☰ Sick";
    title.textColor = [UIColor whiteColor];
    title.font = [UIFont boldSystemFontOfSize:15];
    [header addSubview:title];

    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
    close.frame = CGRectMake(w - 44, 5, 30, 30);
    [close setTitle:@"✕" forState:UIControlStateNormal];
    [close setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    close.titleLabel.font = [UIFont boldSystemFontOfSize:15];
    [close addTarget:self action:@selector(closePanel) forControlEvents:UIControlEventTouchUpInside];
    [header addSubview:close];

    [panel addSubview:header];
    [self addPanTo:header];

    CGFloat sideW = 96;
    UIView *side = [[UIView alloc] initWithFrame:CGRectMake(0, 42, sideW, h - 42)];
    side.backgroundColor = SideBg();
    [panel addSubview:side];
    self.sidebar = side;

    UIScrollView *scroll = [[UIScrollView alloc] initWithFrame:CGRectMake(sideW, 42, w - sideW, h - 42)];
    scroll.alwaysBounceVertical = YES;
    scroll.showsVerticalScrollIndicator = YES;
    scroll.indicatorStyle = UIScrollViewIndicatorStyleWhite;
    [panel addSubview:scroll];
    self.contentScroll = scroll;

    [self buildSidebar];
    [self reloadContent];
}

- (void)buildSidebar {
    CGFloat sideW = self.sidebar.bounds.size.width;
    self.categoryButtons = [NSMutableArray array];

    CGFloat y = 6;
    for (NSInteger i = 0; i < self.categories.count; i++) {
        UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.frame = CGRectMake(6, y, sideW - 12, 34);
        b.tag = i;
        b.layer.cornerRadius = 6;
        b.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
        [b setTitle:self.categories[i].name forState:UIControlStateNormal];
        b.titleLabel.font = [UIFont systemFontOfSize:13];
        [b addTarget:self action:@selector(onCategoryTap:) forControlEvents:UIControlEventTouchUpInside];
        [self.sidebar addSubview:b];
        [self.categoryButtons addObject:b];
        y += 40;
    }
    [self refreshSidebar];
}

- (void)refreshSidebar {
    for (UIButton *b in self.categoryButtons) {
        BOOL sel = (b.tag == self.selectedCategory);
        b.selected = sel;
        b.backgroundColor = sel ? Accent() : [UIColor clearColor];
        [b setTitleColor:sel ? [UIColor whiteColor] : DimText() forState:UIControlStateNormal];
    }
}

- (void)onCategoryTap:(UIButton *)sender {
    self.selectedCategory = sender.tag;
    [self refreshSidebar];
    [self reloadContent];
}

#pragma mark - 模块列表

- (CGFloat)optionsHeight:(MCModule *)mod {
    CGFloat h = 32;
    for (MCSetting *s in mod.settings) {
        h += (s.type == MCSettingSlider) ? 54 : 32;
    }
    return h + 8;
}

- (void)reloadContent {
    for (UIView *v in self.contentScroll.subviews) [v removeFromSuperview];

    MCCategory *cat = self.categories[self.selectedCategory];
    CGFloat w = self.contentScroll.bounds.size.width;
    CGFloat y = 8;
    for (MCModule *mod in cat.modules) {
        UIView *block = [self moduleBlock:mod width:w - 16];
        block.frame = CGRectMake(8, y, w - 16, block.bounds.size.height);
        [self.contentScroll addSubview:block];
        y += block.bounds.size.height + 6;
    }
    self.contentScroll.contentSize = CGSizeMake(w, y + 8);
}

- (UIView *)moduleBlock:(MCModule *)mod width:(CGFloat)w {
    CGFloat optH = mod.expanded ? [self optionsHeight:mod] : 0;
    UIView *block = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, 40 + optH)];
    block.backgroundColor = RowBg();
    block.layer.cornerRadius = 6;
    block.clipsToBounds = YES;

    UILabel *name = [[UILabel alloc] initWithFrame:CGRectMake(12, 0, w - 78, 40)];
    name.text = mod.name;
    name.textColor = [UIColor whiteColor];
    name.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    name.lineBreakMode = NSLineBreakByTruncatingTail;
    [block addSubview:name];

    UILabel *dot = [[UILabel alloc] initWithFrame:CGRectMake(w - 62, 0, 20, 40)];
    dot.text = mod.enabled ? @"●" : @"○";
    dot.textColor = mod.enabled ? Accent() : DimText();
    dot.font = [UIFont systemFontOfSize:13];
    [block addSubview:dot];

    UIButton *barTap = [UIButton buttonWithType:UIButtonTypeCustom];
    barTap.frame = CGRectMake(0, 0, w - 40, 40);
    barTap.backgroundColor = [UIColor clearColor];
    [barTap addTarget:self action:@selector(onModuleBarTap:) forControlEvents:UIControlEventTouchUpInside];
    objc_setAssociatedObject(barTap, kModuleKey, mod, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [block addSubview:barTap];

    UIButton *plus = [UIButton buttonWithType:UIButtonTypeCustom];
    plus.frame = CGRectMake(w - 40, 6, 32, 28);
    plus.layer.cornerRadius = 5;
    [plus setTitle:@"+" forState:UIControlStateNormal];
    plus.titleLabel.font = [UIFont boldSystemFontOfSize:18];
    if (mod.expanded) {
        plus.backgroundColor = Accent();
        [plus setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    } else {
        plus.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
        [plus setTitleColor:DimText() forState:UIControlStateNormal];
    }
    [plus addTarget:self action:@selector(onModuleOptionsTap:) forControlEvents:UIControlEventTouchUpInside];
    objc_setAssociatedObject(plus, kModuleKey, mod, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [block addSubview:plus];

    if (mod.expanded) {
        [self addOptions:mod toBlock:block width:w];
    }
    return block;
}

- (void)addOptions:(MCModule *)mod toBlock:(UIView *)block width:(CGFloat)w {
    CGFloat h = block.bounds.size.height - 40;
    UIView *bg = [[UIView alloc] initWithFrame:CGRectMake(0, 40, w, h)];
    bg.backgroundColor = SetBg();
    [block addSubview:bg];

    CGFloat y = 4;

    UIView *scRow = [[UIView alloc] initWithFrame:CGRectMake(12, y, w - 24, 32)];
    UILabel *lbl = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, w - 24 - 60, 32)];
    lbl.text = @"悬浮快捷键";
    lbl.textColor = [UIColor whiteColor];
    lbl.font = [UIFont systemFontOfSize:12];
    [scRow addSubview:lbl];

    UISwitch *sw = [[UISwitch alloc] initWithFrame:CGRectMake(w - 24 - 52, 1, 51, 31)];
    sw.on = mod.shortcutActive;
    sw.onTintColor = Accent();
    [sw addTarget:self action:@selector(onShortcutSwitch:) forControlEvents:UIControlEventValueChanged];
    objc_setAssociatedObject(sw, kModuleKey, mod, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [scRow addSubview:sw];
    [bg addSubview:scRow];
    y += 36;

    for (MCSetting *s in mod.settings) {
        UIView *row = [self settingRow:s width:w - 24];
        row.frame = CGRectMake(12, y, w - 24, row.bounds.size.height);
        [bg addSubview:row];
        y += row.bounds.size.height + 2;
    }
}

- (UIView *)settingRow:(MCSetting *)s width:(CGFloat)w {
    if (s.type == MCSettingSlider) {
        UIView *row = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, 54)];

        UILabel *n = [[UILabel alloc] initWithFrame:CGRectMake(0, 4, w - 56, 16)];
        n.text = s.name; n.textColor = [UIColor whiteColor];
        n.font = [UIFont systemFontOfSize:12]; [row addSubview:n];

        UILabel *val = [[UILabel alloc] initWithFrame:CGRectMake(w - 56, 4, 56, 16)];
        val.text = [NSString stringWithFormat:@"%.1f", s.floatValue];
        val.textColor = Accent(); val.textAlignment = NSTextAlignmentRight;
        val.font = [UIFont systemFontOfSize:12]; [row addSubview:val];

        UISlider *sl = [[UISlider alloc] initWithFrame:CGRectMake(0, 26, w, 20)];
        sl.minimumValue = s.minValue; sl.maximumValue = s.maxValue; sl.value = s.floatValue;
        sl.minimumTrackTintColor = Accent();
        sl.maximumTrackTintColor = [UIColor colorWithWhite:1.0 alpha:0.15];
        objc_setAssociatedObject(sl, kSettingKey, s, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(sl, kValueKey, val, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [sl addTarget:self action:@selector(onSettingSlider:) forControlEvents:UIControlEventValueChanged];
        [row addSubview:sl];

        return row;
    }

    if (s.type == MCSettingMode) {
        UIView *row = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, 32)];

        UILabel *n = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, w - 90, 32)];
        n.text = s.name; n.textColor = [UIColor whiteColor];
        n.font = [UIFont systemFontOfSize:12]; [row addSubview:n];

        UIButton *val = [UIButton buttonWithType:UIButtonTypeSystem];
        val.frame = CGRectMake(w - 90, 4, 90, 24);
        val.titleLabel.font = [UIFont systemFontOfSize:12];
        [val setTitle:s.modes[s.modeIndex] forState:UIControlStateNormal];
        [val setTitleColor:Accent() forState:UIControlStateNormal];
        [val addTarget:self action:@selector(onSettingMode:) forControlEvents:UIControlEventTouchUpInside];
        objc_setAssociatedObject(val, kSettingKey, s, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [row addSubview:val];

        return row;
    }

    UIView *row = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, 32)];

    UILabel *n = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, w - 56, 32)];
    n.text = s.name; n.textColor = [UIColor whiteColor];
    n.font = [UIFont systemFontOfSize:12]; [row addSubview:n];

    UISwitch *sw = [[UISwitch alloc] initWithFrame:CGRectMake(w - 52, 1, 51, 31)];
    sw.on = s.boolValue;
    sw.onTintColor = Accent();
    [sw addTarget:self action:@selector(onSettingSwitch:) forControlEvents:UIControlEventValueChanged];
    objc_setAssociatedObject(sw, kSettingKey, s, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [row addSubview:sw];

    return row;
}

#pragma mark - 回调

- (void)onModuleBarTap:(UIButton *)btn {
    MCModule *m = objc_getAssociatedObject(btn, kModuleKey);
    m.enabled = !m.enabled;
    [self refreshShortcut:m];
    [self reloadContent];
    [self showToast:[NSString stringWithFormat:@"%@ %@", m.enabled ? @"已开启" : @"已关闭", m.name]];
    [self refreshStatusHUD];
    NSLog(@"[Overlay] %@ -> %@", m.name, m.enabled ? @"ON" : @"OFF");
}

- (void)onModuleOptionsTap:(UIButton *)btn {
    MCModule *m = objc_getAssociatedObject(btn, kModuleKey);
    m.expanded = !m.expanded;
    [self reloadContent];
}

- (void)onShortcutSwitch:(UISwitch *)sw {
    MCModule *m = objc_getAssociatedObject(sw, kModuleKey);
    [self setShortcut:sw.isOn forModule:m];
    [self reloadContent];
}

- (void)onSettingSwitch:(UISwitch *)sw {
    MCSetting *s = objc_getAssociatedObject(sw, kSettingKey);
    s.boolValue = sw.isOn;
}

- (void)onSettingSlider:(UISlider *)sl {
    MCSetting *s = objc_getAssociatedObject(sl, kSettingKey);
    UILabel *val = objc_getAssociatedObject(sl, kValueKey);
    s.floatValue = sl.value;
    val.text = [NSString stringWithFormat:@"%.1f", sl.value];
}

- (void)onSettingMode:(UIButton *)btn {
    MCSetting *s = objc_getAssociatedObject(btn, kSettingKey);
    s.modeIndex = (s.modeIndex + 1) % s.modes.count;
    [btn setTitle:s.modes[s.modeIndex] forState:UIControlStateNormal];
}

#pragma mark - 独立快捷键

- (void)setShortcut:(BOOL)on forModule:(MCModule *)mod {
    mod.shortcutActive = on;
    if (on) {
        UIButton *btn = self.shortcutButtons[mod.name];
        if (!btn) {
            btn = [self makeShortcutButton:mod];
            self.shortcutButtons[mod.name] = btn;
            [self.window.rootViewController.view addSubview:btn];
        }
    } else {
        UIButton *btn = self.shortcutButtons[mod.name];
        if (btn) {
            [btn removeFromSuperview];
            [self.shortcutButtons removeObjectForKey:mod.name];
        }
    }
    [self refreshShortcut:mod];
}

- (UIButton *)makeShortcutButton:(MCModule *)mod {
    CGSize ss = [UIScreen mainScreen].bounds.size;
    NSInteger count = self.shortcutButtons.count;
    CGFloat bw = 76, bh = 28;

    UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
    btn.frame = CGRectMake(ss.width - bw - 8, ss.height * 0.3 + count * (bh + 8), bw, bh);
    btn.layer.cornerRadius = 7;
    btn.layer.borderWidth = 1;
    btn.layer.shouldRasterize = YES;
    btn.layer.rasterizationScale = [UIScreen mainScreen].scale;
    btn.titleLabel.font = [UIFont systemFontOfSize:11 weight:UIFontWeightMedium];
    btn.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self addTapAndDragTo:btn tap:@selector(onShortcutTapGesture:)];
    objc_setAssociatedObject(btn, kModuleKey, mod, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(btn, kIsShortcutKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [self styleShortcut:btn forModule:mod];
    return btn;
}

- (void)styleShortcut:(UIButton *)btn forModule:(MCModule *)mod {
    if (mod.enabled) {
        btn.backgroundColor = Accent();
        btn.layer.borderColor = Accent().CGColor;
        [btn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        [btn setTitle:[NSString stringWithFormat:@"● %@", mod.name] forState:UIControlStateNormal];
    } else {
        btn.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.7];
        btn.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.3].CGColor;
        [btn setTitleColor:DimText() forState:UIControlStateNormal];
        [btn setTitle:[NSString stringWithFormat:@"○ %@", mod.name] forState:UIControlStateNormal];
    }
}

- (void)refreshShortcut:(MCModule *)mod {
    UIButton *btn = self.shortcutButtons[mod.name];
    if (btn) [self styleShortcut:btn forModule:mod];
}

- (void)onShortcutTapGesture:(UITapGestureRecognizer *)g {
    UIButton *btn = (UIButton *)g.view;
    MCModule *m = objc_getAssociatedObject(btn, kModuleKey);
    m.enabled = !m.enabled;
    [self styleShortcut:btn forModule:m];
    [self showToast:[NSString stringWithFormat:@"%@ %@", m.enabled ? @"已开启" : @"已关闭", m.name]];
    [self refreshStatusHUD];
    NSLog(@"[Overlay] 快捷键触发 %@ -> %@", m.name, m.enabled ? @"ON" : @"OFF");
}

#pragma mark - 右下角提示

- (void)showToast:(NSString *)text {
    if (!self.window) return;

    CGFloat h = 30;
    CGSize ss = [UIScreen mainScreen].bounds.size;
    CGFloat bottomInset = 0;
    if (@available(iOS 11.0, *)) bottomInset = self.window.safeAreaInsets.bottom;
    CGFloat baseY = ss.height - bottomInset - 70;

    UILabel *t = [[UILabel alloc] init];
    t.textAlignment = NSTextAlignmentCenter;
    t.textColor = [UIColor whiteColor];
    t.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    t.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.8];
    t.layer.cornerRadius = 15;
    t.clipsToBounds = YES;
    t.userInteractionEnabled = NO;
    t.layer.shouldRasterize = YES;
    t.layer.rasterizationScale = [UIScreen mainScreen].scale;
    t.text = text;
    CGSize size = [text sizeWithAttributes:@{NSFontAttributeName: t.font}];
    CGFloat w = size.width + 28;

    t.frame = CGRectMake(ss.width - w - 16, baseY, w, h);
    t.alpha = 0;
    [self.window.rootViewController.view addSubview:t];

    [self.toasts addObject:t];
    [self layoutToasts];

    [UIView animateWithDuration:0.2 animations:^{
        t.alpha = 1;
    }];

    __weak UILabel *wt = t;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self dismissToast:wt];
    });
}

- (void)layoutToasts {
    CGFloat h = 30, gap = 6;
    CGSize ss = [UIScreen mainScreen].bounds.size;
    CGFloat bottomInset = 0;
    if (@available(iOS 11.0, *)) bottomInset = self.window.safeAreaInsets.bottom;
    CGFloat baseY = ss.height - bottomInset - 70;

    NSInteger idx = 0;
    for (UILabel *t in [self.toasts reverseObjectEnumerator]) {
        CGFloat w = t.frame.size.width;
        CGFloat y = baseY - idx * (h + gap);
        [UIView animateWithDuration:0.2 delay:0 options:UIViewAnimationOptionCurveLinear animations:^{
            t.frame = CGRectMake(ss.width - w - 16, y, w, h);
        } completion:nil];
        idx++;
    }
}

- (void)dismissToast:(UILabel *)t {
    if (!t) return;
    if (![self.toasts containsObject:t]) return;
    [UIView animateWithDuration:0.25 animations:^{
        t.alpha = 0;
    } completion:^(BOOL finished) {
        [t removeFromSuperview];
        [self.toasts removeObject:t];
        [self layoutToasts];
    }];
}

#pragma mark - 右上角状态列表（发光）

- (NSArray<MCModule *> *)enabledModulesSorted {
    NSMutableArray *arr = [NSMutableArray array];
    for (MCCategory *cat in self.categories) {
        for (MCModule *m in cat.modules) {
            if (m.enabled) [arr addObject:m];
        }
    }
    [arr sortUsingComparator:^NSComparisonResult(MCModule *a, MCModule *b) {
        if (a.name.length != b.name.length) {
            return a.name.length > b.name.length ? NSOrderedAscending : NSOrderedDescending;
        }
        return [a.name compare:b.name];
    }];
    return arr;
}

- (UILabel *)makeStatusLabel:(NSString *)name {
    UILabel *l = [[UILabel alloc] init];
    l.text = name;
    l.textColor = Accent();
    l.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    l.textAlignment = NSTextAlignmentRight;
    // 光污染发光效果（同色阴影，缓存渲染省性能）
    l.layer.shadowColor = Accent().CGColor;
    l.layer.shadowOpacity = 1.0;
    l.layer.shadowRadius = 4.0;
    l.layer.shadowOffset = CGSizeZero;
    l.layer.shouldRasterize = YES;
    l.layer.rasterizationScale = [UIScreen mainScreen].scale;
    [l sizeToFit];
    return l;
}

- (void)refreshStatusHUD {
    if (!self.window) return;
    if (!self.statusHUD) {
        self.statusHUD = [[UIView alloc] init];
        self.statusHUD.userInteractionEnabled = NO;
        [self.window.rootViewController.view addSubview:self.statusHUD];
    }

    NSArray *enabled = [self enabledModulesSorted];
    NSSet *enabledNames = [NSSet setWithArray:[enabled valueForKey:@"name"]];

    for (NSString *name in [self.statusLabels allKeys]) {
        if (![enabledNames containsObject:name]) {
            UILabel *l = self.statusLabels[name];
            [self.statusLabels removeObjectForKey:name];
            [UIView animateWithDuration:0.28
                                  delay:0
                                options:UIViewAnimationOptionCurveEaseOut
                             animations:^{
                l.alpha = 0;
                l.transform = CGAffineTransformMakeTranslation(24, 0);
            } completion:^(BOOL finished) {
                [l removeFromSuperview];
            }];
        }
    }

    for (MCModule *m in enabled) {
        if (!self.statusLabels[m.name]) {
            UILabel *l = [self makeStatusLabel:m.name];
            self.statusLabels[m.name] = l;
            [self.statusHUD addSubview:l];
            l.alpha = 0;
            l.transform = CGAffineTransformMakeTranslation(24, 0);
            [UIView animateWithDuration:0.32
                                  delay:0
                                options:UIViewAnimationOptionCurveEaseOut
                             animations:^{
                l.alpha = 1;
                l.transform = CGAffineTransformIdentity;
            } completion:nil];
        }
    }

    [self layoutStatusHUD];
}

- (void)layoutStatusHUD {
    NSArray *enabled = [self enabledModulesSorted];
    CGFloat rowH = 20, gap = 5;

    CGFloat maxW = 60;
    for (MCModule *m in enabled) {
        UILabel *l = self.statusLabels[m.name];
        if (!l) continue;
        [l sizeToFit];
        maxW = MAX(maxW, l.bounds.size.width);
    }

    CGFloat w = maxW;
    CGFloat totalH = enabled.count * (rowH + gap) - gap;
    CGSize ss = [UIScreen mainScreen].bounds.size;
    CGFloat topInset = 0;
    if (@available(iOS 11.0, *)) topInset = self.window.safeAreaInsets.top;
    self.statusHUD.frame = CGRectMake(ss.width - w - 12, topInset + 12, w, MAX(totalH, 0));

    CGFloat y = 0;
    for (MCModule *m in enabled) {
        UILabel *l = self.statusLabels[m.name];
        if (!l) continue;
        [UIView animateWithDuration:0.32
                              delay:0
                            options:UIViewAnimationOptionCurveEaseInOut
                         animations:^{
            l.frame = CGRectMake(0, y, w, rowH);
        } completion:nil];
        y += rowH + gap;
    }
    self.statusHUD.hidden = (enabled.count == 0);
}

#pragma mark - 面板开关动画

- (void)openPanel {
    if (!self.panel) [self buildPanel];

    if (!self.backdrop) {
        self.backdrop = [[UIView alloc] initWithFrame:self.window.bounds];
        self.backdrop.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.35];
        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(closePanel)];
        [self.backdrop addGestureRecognizer:tap];
    }
    [self.window.rootViewController.view addSubview:self.backdrop];
    [self.window.rootViewController.view addSubview:self.panel];

    self.panel.transform = CGAffineTransformMakeScale(0.82, 0.82);
    self.panel.alpha = 0;
    [UIView animateWithDuration:0.22
                          delay:0
         usingSpringWithDamping:0.85
          initialSpringVelocity:0.5
                        options:UIViewAnimationOptionCurveEaseOut
                     animations:^{
        self.panel.transform = CGAffineTransformIdentity;
        self.panel.alpha = 1;
    } completion:nil];

    self.panelVisible = YES;
    self.spriteButton.hidden = YES;
}

- (void)closePanel {
    [UIView animateWithDuration:0.18 animations:^{
        self.panel.transform = CGAffineTransformMakeScale(0.82, 0.82);
        self.panel.alpha = 0;
        self.backdrop.alpha = 0;
    } completion:^(BOOL finished) {
        [self.panel removeFromSuperview];
        [self.backdrop removeFromSuperview];
        self.backdrop.alpha = 1;
        self.panel.transform = CGAffineTransformIdentity;
        self.panel.alpha = 1;
    }];
    self.panelVisible = NO;
    self.spriteButton.hidden = NO;
}

#pragma mark - 拖动

- (void)addTapAndDragTo:(UIView *)view tap:(SEL)tapSel {
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:tapSel];
    UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(onLongPressDrag:)];
    lp.minimumPressDuration = 0.2;
    [tap requireGestureRecognizerToFail:lp];
    [view addGestureRecognizer:tap];
    [view addGestureRecognizer:lp];
}

- (void)addPanTo:(UIView *)view {
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onPanelPan:)];
    [view addGestureRecognizer:pan];
}

- (void)onLongPressDrag:(UILongPressGestureRecognizer *)g {
    UIView *v = g.view;
    if (g.state == UIGestureRecognizerStateBegan) {
        self.dragStart = v.center;
        self.dragOffset = [g locationInView:v.superview];
        [v.superview bringSubviewToFront:v];
    } else if (g.state == UIGestureRecognizerStateChanged) {
        CGPoint p = [g locationInView:v.superview];
        CGSize ss = [UIScreen mainScreen].bounds.size;
        CGPoint c = CGPointMake(self.dragStart.x + (p.x - self.dragOffset.x),
                                self.dragStart.y + (p.y - self.dragOffset.y));
        c.x = MIN(MAX(c.x, v.bounds.size.width / 2), ss.width - v.bounds.size.width / 2);
        c.y = MIN(MAX(c.y, v.bounds.size.height / 2), ss.height - v.bounds.size.height / 2);
        v.center = c;
    }
}

- (void)onPanelPan:(UIPanGestureRecognizer *)pan {
    CGPoint t = [pan translationInView:self.panel.superview];
    if (pan.state == UIGestureRecognizerStateBegan) {
        self.dragStart = self.panel.center;
    }
    CGSize ss = [UIScreen mainScreen].bounds.size;
    CGPoint c = CGPointMake(self.dragStart.x + t.x, self.dragStart.y + t.y);
    c.x = MIN(MAX(c.x, self.panel.bounds.size.width / 2), ss.width - self.panel.bounds.size.width / 2);
    c.y = MIN(MAX(c.y, self.panel.bounds.size.height / 2), ss.height - self.panel.bounds.size.height / 2);
    self.panel.center = c;
}

@end
