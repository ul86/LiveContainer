//
//  LCCompositeFloatManager.m
//  LiveContainer
//
//  guoguo-3 composite float. The guests are NOT reparented: both
//  Decorated windows stay in the virtual-windows host view and only
//  their frames shrink into the float, so scene hosting, touch
//  delivery and keep-alive keep working exactly as in split screen.
//  A chrome view above them carries the toolbar / divider / resize
//  corner and passes every other touch through to the guests, which
//  is what makes the float operable where system PiP is watch-only.
//  Their snap slots stay set underneath; LCWindowSnapManager's
//  compositeFloatActive flag stops layout/visibility from snapping
//  them back or dissolving the split until restore.
//

#import "LCCompositeFloatManager.h"
#import "DecoratedAppSceneViewController.h"
#import "LCWindowSnapManager.h"
#import "UIKitPrivate.h" // UIView._viewDelegate

static const CGFloat LCFloatToolbarHeight = 38.0;
static const CGFloat LCFloatDividerHeight = 10.0;
static const CGFloat LCFloatCornerRadius = 18.0;
static const CGFloat LCFloatEdgeMargin = 8.0;
static const CGSize LCFloatMinimumSize = {220.0, 300.0};

@interface LCCompositeFloatChromeView : UIView
@property(nonatomic) UIView *toolbar;
@property(nonatomic) UILabel *titleLabel;
@property(nonatomic) UIButton *swapButton;
@property(nonatomic) UIButton *restoreButton;
@property(nonatomic) UIView *dividerStrip;
@property(nonatomic) UIView *resizeCorner;
@end

@implementation LCCompositeFloatChromeView
/// Only the toolbar, the ratio divider and the resize corner take
/// touches; everything else falls through to the live guests below.
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    for (UIView *part in @[self.resizeCorner, self.dividerStrip, self.toolbar]) {
        if (!part.hidden && CGRectContainsPoint(part.frame, point)) {
            return [part hitTest:[self convertPoint:point toView:part] withEvent:event] ?: part;
        }
    }
    return nil;
}
@end

@interface LCCompositeFloatManager ()
@property(nonatomic, weak) DecoratedAppSceneViewController *mainWindow;
@property(nonatomic, weak) DecoratedAppSceneViewController *secondaryWindow;
@property(nonatomic, weak) UIView *hostView;
@property(nonatomic) LCCompositeFloatChromeView *chrome;
@property(nonatomic) CGRect floatFrame;
@property(nonatomic) CGFloat mainRatio;
@property(nonatomic) BOOL raising;
@end

@implementation LCCompositeFloatManager

+ (instancetype)shared {
    static LCCompositeFloatManager *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [LCCompositeFloatManager new]; });
    return shared;
}

- (instancetype)init {
    self = [super init];
    _mainRatio = 0.62;
    return self;
}

- (BOOL)isFloating {
    return self.chrome != nil && self.mainWindow && self.secondaryWindow;
}

- (BOOL)isWindowFloating:(DecoratedAppSceneViewController *)window {
    return self.isFloating && (window == self.mainWindow || window == self.secondaryWindow);
}

- (BOOL)isFloatChromeView:(UIView *)view {
    return view != nil && view == self.chrome;
}

#pragma mark - Enter / restore / swap

- (BOOL)toggleFloatForWindow:(DecoratedAppSceneViewController *)window {
    if (self.isFloating) {
        [self restoreFloatAnimated:YES];
        return YES;
    }
    DecoratedAppSceneViewController *partner = [LCWindowSnapManager.shared splitPartnerForWindow:window];
    UIView *hostView = window.view.superview;
    if (!partner || !hostView || partner.view.superview != hostView
        || window.view.hidden || partner.view.hidden) {
        return NO;
    }
    // First half is main, whichever half asked.
    self.mainWindow = window.snapSlot == LCWindowSnapSlotSecond ? partner : window;
    self.secondaryWindow = self.mainWindow == window ? partner : window;
    self.hostView = hostView;
    self.floatFrame = [self defaultFloatFrameInView:hostView];
    [self buildChromeInView:hostView];
    self.chrome.alpha = 0;
    [UIView animateWithDuration:0.3 animations:^{ self.chrome.alpha = 1; }];
    LCWindowSnapManager.shared.compositeFloatActive = YES;
    [self layoutFloatAnimated:YES entering:YES];
    [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
    return YES;
}

- (void)restoreFloatAnimated:(BOOL)animated {
    if (!self.chrome) return;
    DecoratedAppSceneViewController *main = self.mainWindow;
    DecoratedAppSceneViewController *secondary = self.secondaryWindow;
    UIView *hostView = self.hostView ?: main.view.superview ?: secondary.view.superview;
    LCCompositeFloatChromeView *chrome = self.chrome;
    self.chrome = nil;
    self.mainWindow = nil;
    self.secondaryWindow = nil;
    self.hostView = nil;
    // Clear the flag first so snap layout owns the halves again, then
    // put each guest back in its own half (slots never changed).
    LCWindowSnapManager.shared.compositeFloatActive = NO;
    if (hostView && main) {
        [main didLeaveCompositeFloatFrame:[LCWindowSnapManager.shared frameForWindow:main] animated:animated];
    }
    if (hostView && secondary) {
        [secondary didLeaveCompositeFloatFrame:[LCWindowSnapManager.shared frameForWindow:secondary] animated:animated];
    }
    if (animated) {
        [UIView animateWithDuration:0.3 animations:^{ chrome.alpha = 0; }
                         completion:^(BOOL finished) { [chrome removeFromSuperview]; }];
    } else {
        [chrome removeFromSuperview];
    }
    if (hostView) {
        [LCWindowSnapManager.shared layoutInView:hostView];
        [LCWindowSnapManager.shared windowVisibilityDidChange];
    }
}

- (void)swapMainAndSecondary {
    if (!self.isFloating) return;
    DecoratedAppSceneViewController *main = self.mainWindow;
    self.mainWindow = self.secondaryWindow;
    self.secondaryWindow = main;
    [self updateTitle];
    [self layoutFloatAnimated:YES entering:NO];
    [[[UISelectionFeedbackGenerator alloc] init] selectionChanged];
}

#pragma mark - Geometry

- (CGRect)defaultFloatFrameInView:(UIView *)hostView {
    CGRect bounds = hostView.bounds;
    CGFloat width = MIN(300.0, bounds.size.width - LCFloatEdgeMargin * 2);
    CGFloat height = MIN(480.0, bounds.size.height * 0.62);
    return CGRectMake(bounds.size.width - width - LCFloatEdgeMargin,
                      MAX(hostView.safeAreaInsets.top + 12.0, bounds.size.height * 0.14),
                      width, height);
}

- (CGRect)clampedFloatFrame:(CGRect)frame inView:(UIView *)hostView {
    CGRect bounds = hostView.bounds;
    frame.size.width = MAX(LCFloatMinimumSize.width, MIN(frame.size.width, bounds.size.width - LCFloatEdgeMargin * 2));
    frame.size.height = MAX(LCFloatMinimumSize.height, MIN(frame.size.height, bounds.size.height - LCFloatEdgeMargin * 2));
    frame.origin.x = MAX(LCFloatEdgeMargin, MIN(frame.origin.x, bounds.size.width - frame.size.width - LCFloatEdgeMargin));
    frame.origin.y = MAX(hostView.safeAreaInsets.top + 4.0,
                         MIN(frame.origin.y, bounds.size.height - frame.size.height - LCFloatEdgeMargin));
    return frame;
}

- (void)layoutFloatAnimated:(BOOL)animated entering:(BOOL)entering {
    if (!self.chrome || !self.hostView) return;
    self.floatFrame = [self clampedFloatFrame:self.floatFrame inView:self.hostView];
    CGRect frame = self.floatFrame;
    CGFloat contentY = CGRectGetMinY(frame) + LCFloatToolbarHeight;
    CGFloat contentHeight = frame.size.height - LCFloatToolbarHeight - LCFloatDividerHeight;
    CGFloat mainHeight = round(contentHeight * self.mainRatio);
    CGRect mainFrame = CGRectMake(frame.origin.x, contentY, frame.size.width, mainHeight);
    CGRect secondaryFrame = CGRectMake(frame.origin.x, contentY + mainHeight + LCFloatDividerHeight,
                                       frame.size.width, contentHeight - mainHeight);
    void (^place)(void) = ^{
        self.chrome.frame = frame;
        [self layoutChrome];
        if (entering) {
            [self.mainWindow didEnterCompositeFloatFrame:mainFrame];
            [self.secondaryWindow didEnterCompositeFloatFrame:secondaryFrame];
        } else {
            self.mainWindow.view.frame = mainFrame;
            self.secondaryWindow.view.frame = secondaryFrame;
            [self.mainWindow.view layoutIfNeeded];
            [self.secondaryWindow.view layoutIfNeeded];
        }
    };
    if (animated && !entering) {
        [UIView animateWithDuration:0.35 delay:0 usingSpringWithDamping:0.86 initialSpringVelocity:0
                            options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                         animations:place completion:nil];
    } else {
        place();
    }
    [self.mainWindow syncGuestFrameForCompositeFloat];
    [self.secondaryWindow syncGuestFrameForCompositeFloat];
    [self raiseFloat];
}

- (void)layoutChrome {
    LCCompositeFloatChromeView *chrome = self.chrome;
    CGRect bounds = chrome.bounds;
    chrome.toolbar.frame = CGRectMake(0, 0, bounds.size.width, LCFloatToolbarHeight);
    CGFloat contentHeight = bounds.size.height - LCFloatToolbarHeight - LCFloatDividerHeight;
    CGFloat dividerY = LCFloatToolbarHeight + round(contentHeight * self.mainRatio);
    chrome.dividerStrip.frame = CGRectMake(0, dividerY, bounds.size.width, LCFloatDividerHeight);
    UIView *pill = chrome.dividerStrip.subviews.firstObject;
    pill.center = CGPointMake(bounds.size.width / 2, LCFloatDividerHeight / 2);
    chrome.resizeCorner.frame = CGRectMake(bounds.size.width - 36, bounds.size.height - 36, 36, 36);
    chrome.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:bounds cornerRadius:LCFloatCornerRadius].CGPath;
}

- (void)layoutFloatInView:(UIView *)hostView {
    if (!self.isFloating || hostView != self.hostView) return;
    [self layoutFloatAnimated:NO entering:NO];
}

- (void)raiseFloat {
    if (!self.isFloating || self.raising) return;
    self.raising = YES;
    UIView *hostView = self.hostView;
    [hostView bringSubviewToFront:self.secondaryWindow.view];
    [hostView bringSubviewToFront:self.mainWindow.view];
    [hostView bringSubviewToFront:self.chrome];
    self.raising = NO;
}

#pragma mark - Chrome

- (UIButton *)chromeButton:(NSString *)symbol action:(SEL)action label:(NSString *)label {
    UIButtonConfiguration *configuration = [UIButtonConfiguration plainButtonConfiguration];
    configuration.image = [UIImage systemImageNamed:symbol];
    configuration.contentInsets = NSDirectionalEdgeInsetsMake(6, 8, 6, 8);
    UIButton *button = [UIButton buttonWithConfiguration:configuration primaryAction:nil];
    button.tintColor = UIColor.labelColor;
    button.accessibilityLabel = label;
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return button;
}

- (void)buildChromeInView:(UIView *)hostView {
    LCCompositeFloatChromeView *chrome = [[LCCompositeFloatChromeView alloc] initWithFrame:self.floatFrame];
    chrome.backgroundColor = UIColor.clearColor;
    chrome.layer.cornerRadius = LCFloatCornerRadius;
    chrome.layer.cornerCurve = kCACornerCurveContinuous;
    chrome.layer.borderWidth = 1.0;
    chrome.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.35].CGColor;
    chrome.layer.shadowColor = UIColor.blackColor.CGColor;
    chrome.layer.shadowOpacity = 0.35;
    chrome.layer.shadowRadius = 24;
    chrome.layer.shadowOffset = CGSizeMake(0, 8);

    UIVisualEffectView *toolbar = [[UIVisualEffectView alloc]
        initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterial]];
    toolbar.clipsToBounds = YES;
    toolbar.layer.cornerRadius = LCFloatCornerRadius;
    toolbar.layer.cornerCurve = kCACornerCurveContinuous;
    toolbar.layer.maskedCorners = kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner;
    chrome.toolbar = toolbar;
    [chrome addSubview:toolbar];

    UIView *grip = [[UIView alloc] initWithFrame:CGRectMake(0, 5, 36, 5)];
    grip.backgroundColor = [UIColor colorWithWhite:0.5 alpha:0.5];
    grip.layer.cornerRadius = 2.5;
    grip.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin;
    grip.center = CGPointMake(chrome.bounds.size.width / 2, 7.5);
    [toolbar.contentView addSubview:grip];

    UILabel *title = [[UILabel alloc] init];
    title.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
    title.textColor = UIColor.secondaryLabelColor;
    title.lineBreakMode = NSLineBreakByTruncatingTail;
    chrome.titleLabel = title;
    [toolbar.contentView addSubview:title];

    chrome.swapButton = [self chromeButton:@"arrow.up.arrow.down" action:@selector(swapMainAndSecondary) label:@"交换主副"];
    chrome.restoreButton = [self chromeButton:@"arrow.up.left.and.arrow.down.right"
                                       action:@selector(restoreButtonTapped) label:@"还原分屏"];
    [toolbar.contentView addSubview:chrome.swapButton];
    [toolbar.contentView addSubview:chrome.restoreButton];
    title.translatesAutoresizingMaskIntoConstraints = NO;
    chrome.swapButton.translatesAutoresizingMaskIntoConstraints = NO;
    chrome.restoreButton.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[
        [title.leadingAnchor constraintEqualToAnchor:toolbar.contentView.leadingAnchor constant:12],
        [title.centerYAnchor constraintEqualToAnchor:toolbar.contentView.centerYAnchor constant:4],
        [title.trailingAnchor constraintLessThanOrEqualToAnchor:chrome.swapButton.leadingAnchor constant:-4],
        [chrome.swapButton.trailingAnchor constraintEqualToAnchor:chrome.restoreButton.leadingAnchor],
        [chrome.swapButton.centerYAnchor constraintEqualToAnchor:toolbar.contentView.centerYAnchor constant:4],
        [chrome.restoreButton.trailingAnchor constraintEqualToAnchor:toolbar.contentView.trailingAnchor constant:-4],
        [chrome.restoreButton.centerYAnchor constraintEqualToAnchor:toolbar.contentView.centerYAnchor constant:4],
    ]];

    UIView *divider = [[UIView alloc] init];
    divider.backgroundColor = [UIColor colorWithWhite:0.5 alpha:0.35];
    UIView *pill = [[UIView alloc] initWithFrame:CGRectMake(0, 3, 44, 4)];
    pill.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.85];
    pill.layer.cornerRadius = 2;
    pill.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin;
    [divider addSubview:pill];
    chrome.dividerStrip = divider;
    [chrome addSubview:divider];

    UIView *corner = [[UIView alloc] init];
    corner.backgroundColor = UIColor.clearColor;
    UIImageView *glyph = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"arrow.down.right"]];
    glyph.tintColor = [UIColor colorWithWhite:1.0 alpha:0.8];
    glyph.frame = CGRectMake(14, 14, 16, 16);
    [corner addSubview:glyph];
    chrome.resizeCorner = corner;
    [chrome addSubview:corner];

    UIPanGestureRecognizer *drag = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(toolbarDragged:)];
    drag.maximumNumberOfTouches = 1;
    [toolbar addGestureRecognizer:drag];
    UIPinchGestureRecognizer *pinch = [[UIPinchGestureRecognizer alloc] initWithTarget:self action:@selector(toolbarPinched:)];
    [toolbar addGestureRecognizer:pinch];
    UITapGestureRecognizer *doubleTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(swapMainAndSecondary)];
    doubleTap.numberOfTapsRequired = 2;
    [divider addGestureRecognizer:doubleTap];
    UIPanGestureRecognizer *ratioPan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dividerDragged:)];
    ratioPan.maximumNumberOfTouches = 1;
    [divider addGestureRecognizer:ratioPan];
    UIPanGestureRecognizer *resize = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(cornerDragged:)];
    resize.maximumNumberOfTouches = 1;
    [corner addGestureRecognizer:resize];

    self.chrome = chrome;
    [hostView addSubview:chrome];
    [self updateTitle];
}

- (void)updateTitle {
    self.chrome.titleLabel.text = [NSString stringWithFormat:@"%@ ⇄ %@",
        self.mainWindow.title ?: @"", self.secondaryWindow.title ?: @""];
}

- (void)restoreButtonTapped {
    [self restoreFloatAnimated:YES];
}

#pragma mark - Gestures

- (void)toolbarDragged:(UIPanGestureRecognizer *)pan {
    if (!self.isFloating) return;
    CGPoint translation = [pan translationInView:self.hostView];
    [pan setTranslation:CGPointZero inView:self.hostView];
    CGRect frame = self.floatFrame;
    frame.origin.x += translation.x;
    frame.origin.y += translation.y;
    if (pan.state == UIGestureRecognizerStateEnded) {
        // Edge snap: settle against the nearer side, as PiP does.
        CGFloat midX = CGRectGetMidX(frame);
        frame.origin.x = midX < self.hostView.bounds.size.width / 2
            ? LCFloatEdgeMargin
            : self.hostView.bounds.size.width - frame.size.width - LCFloatEdgeMargin;
        self.floatFrame = frame;
        [self layoutFloatAnimated:YES entering:NO];
        return;
    }
    self.floatFrame = [self clampedFloatFrame:frame inView:self.hostView];
    [self layoutFloatAnimated:NO entering:NO];
}

- (void)toolbarPinched:(UIPinchGestureRecognizer *)pinch {
    if (!self.isFloating || pinch.state != UIGestureRecognizerStateChanged) return;
    CGRect frame = self.floatFrame;
    CGPoint center = CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame));
    frame.size.width *= pinch.scale;
    frame.size.height *= pinch.scale;
    frame.origin = CGPointMake(center.x - frame.size.width / 2, center.y - frame.size.height / 2);
    pinch.scale = 1.0;
    self.floatFrame = [self clampedFloatFrame:frame inView:self.hostView];
    [self layoutFloatAnimated:NO entering:NO];
}

- (void)dividerDragged:(UIPanGestureRecognizer *)pan {
    if (!self.isFloating) return;
    CGFloat contentHeight = self.floatFrame.size.height - LCFloatToolbarHeight - LCFloatDividerHeight;
    if (contentHeight <= 0) return;
    CGPoint translation = [pan translationInView:self.hostView];
    [pan setTranslation:CGPointZero inView:self.hostView];
    self.mainRatio = MAX(0.35, MIN(0.8, self.mainRatio + translation.y / contentHeight));
    [self layoutFloatAnimated:NO entering:NO];
}

- (void)cornerDragged:(UIPanGestureRecognizer *)pan {
    if (!self.isFloating) return;
    CGPoint translation = [pan translationInView:self.hostView];
    [pan setTranslation:CGPointZero inView:self.hostView];
    CGRect frame = self.floatFrame;
    frame.size.width += translation.x;
    frame.size.height += translation.y;
    self.floatFrame = [self clampedFloatFrame:frame inView:self.hostView];
    [self layoutFloatAnimated:NO entering:NO];
}

@end
