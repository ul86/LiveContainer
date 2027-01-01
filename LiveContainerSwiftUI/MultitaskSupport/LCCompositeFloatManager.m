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
//  The toolbar shows no app names (the guests themselves are right
//  there). When the keyboard rises the float shifts up above it and
//  only shrinks if shifting is not enough; the exact pre-keyboard
//  frame comes back when the keyboard goes away.
//  Their snap slots stay set underneath; LCWindowSnapManager's
//  compositeFloatActive flag stops layout/visibility from snapping
//  them back or dissolving the split until restore.
//

#import "LCCompositeFloatManager.h"
#import "DecoratedAppSceneViewController.h"
#import "LCWindowSnapManager.h"
#import "UIKitPrivate.h" // UIView._viewDelegate

static const CGFloat LCFloatToolbarHeight = 44.0; // roomier touch targets (UX)
static const CGFloat LCFloatDividerHeight = 28.0; // wide touch target for ratio drag
static const CGFloat LCFloatCornerRadius = 18.0;
static const CGFloat LCFloatEdgeMargin = 8.0;
static const CGSize LCFloatMinimumSize = {220.0, 340.0};
/// Neither half may shrink below this, however far the ratio is
/// dragged or however small the float gets (UX: secondary stayed
/// usable instead of a 50pt sliver).
static const CGFloat LCFloatMinimumHalfHeight = 120.0;
/// Floor while the keyboard is up: below the normal minimum rather
/// than letting the keyboard cover the lower guest's input field.
static const CGFloat LCFloatKeyboardMinimumHeight = 240.0;

API_AVAILABLE(ios(16.0))
@interface LCCompositeFloatChromeView : UIView
@property(nonatomic) UIView *toolbar;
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

API_AVAILABLE(ios(16.0))
@interface LCCompositeFloatManager ()
@property(nonatomic, weak) DecoratedAppSceneViewController *mainWindow;
@property(nonatomic, weak) DecoratedAppSceneViewController *secondaryWindow;
@property(nonatomic, weak) UIView *hostView;
@property(nonatomic) LCCompositeFloatChromeView *chrome;
@property(nonatomic) CGRect floatFrame;
@property(nonatomic) CGFloat mainRatio;
@property(nonatomic) BOOL raising;
/// Keyboard avoidance: the frame to restore verbatim on hide, the
/// keyboard's top edge in host coordinates (CGFLOAT_MAX = no
/// keyboard), and whether the user moved/resized the float while
/// avoiding (then hide keeps their place, only height is restored).
@property(nonatomic) CGRect frameBeforeKeyboard;
@property(nonatomic) CGFloat keyboardTopInHost;
@property(nonatomic) BOOL userMovedDuringKeyboard;
/// Last keyboard end frame in screen coordinates, tracked even
/// while not floating so entering the float with the keyboard
/// already up (typing in split, then float) still avoids it.
@property(nonatomic) CGRect lastKeyboardFrame;
@property(nonatomic) BOOL keyboardVisible;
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
    if (self) {
        _mainRatio = 0.62;
        _keyboardTopInHost = CGFLOAT_MAX;
        _lastKeyboardFrame = CGRectNull;
        // Singleton, never deallocated: no observer removal needed.
        // WillChangeFrame covers show, hide (frame off-screen),
        // accessory/emoji height changes and floating-keyboard moves
        // in one path; WillHide is the belt-and-braces restore.
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        [center addObserver:self selector:@selector(keyboardWillChangeFrame:)
                       name:UIKeyboardWillChangeFrameNotification object:nil];
        [center addObserver:self selector:@selector(keyboardWillHide:)
                       name:UIKeyboardWillHideNotification object:nil];
    }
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
    if (!window) return NO;
    // Restore any existing (or half-dead residual) float first so a
    // second chrome can never stack on top of the first. Toggling
    // one of the floating pair just restores; toggling a different
    // split restores the old float, then enters the new one below.
    if (self.chrome) {
        BOOL wasFloatingPair = window == self.mainWindow || window == self.secondaryWindow;
        [self restoreFloatAnimated:wasFloatingPair];
        if (wasFloatingPair) return YES;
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
    if (self.keyboardVisible && !CGRectIsNull(self.lastKeyboardFrame)) {
        [self avoidKeyboardFrame:self.lastKeyboardFrame duration:0.3
                           curve:UIViewAnimationCurveEaseInOut];
    }
    [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
    return YES;
}

/// Where a guest goes on restore. frameForWindow: is CGRectNull for
/// an unsnapped / detached window; never hand that (or an empty /
/// infinite rect) to didLeaveCompositeFloatFrame:, it would set the
/// guest view's frame to null and lose it. Fall back to the host
/// bounds, then to the guest's current frame.
- (CGRect)restoreFrameForWindow:(DecoratedAppSceneViewController *)window hostView:(UIView *)hostView {
    CGRect frame = [LCWindowSnapManager.shared frameForWindow:window];
    if (CGRectIsNull(frame) || CGRectIsEmpty(frame) || CGRectIsInfinite(frame)) {
        frame = hostView ? hostView.bounds : window.view.frame;
    }
    if (CGRectIsNull(frame) || CGRectIsEmpty(frame) || CGRectIsInfinite(frame)) {
        frame = window.view.frame;
    }
    return frame;
}

- (void)restoreFloatAnimated:(BOOL)animated {
    if (!self.chrome) {
        // No float, but never leave the snap manager believing one
        // is active (a guest dying mid-float can strand the flag).
        LCWindowSnapManager.shared.compositeFloatActive = NO;
        self.mainWindow = nil;
        self.secondaryWindow = nil;
        self.hostView = nil;
        return;
    }
    DecoratedAppSceneViewController *main = self.mainWindow;
    DecoratedAppSceneViewController *secondary = self.secondaryWindow;
    // hostView is weak and may already be gone; the chrome's own
    // superview is the same host and survives as long as it does.
    UIView *hostView = self.hostView ?: self.chrome.superview
        ?: main.view.superview ?: secondary.view.superview;
    LCCompositeFloatChromeView *chrome = self.chrome;
    self.keyboardTopInHost = CGFLOAT_MAX;
    self.userMovedDuringKeyboard = NO;
    self.chrome = nil;
    self.mainWindow = nil;
    self.secondaryWindow = nil;
    self.hostView = nil;
    // Clear the flag first so snap layout owns the halves again, then
    // put each guest back in its own half (slots never changed).
    // Guests are told to leave even when hostView is nil, otherwise
    // isCompositeFloat / hidden capsule / float frame stick forever.
    LCWindowSnapManager.shared.compositeFloatActive = NO;
    if (main) {
        [main didLeaveCompositeFloatFrame:[self restoreFrameForWindow:main hostView:hostView] animated:animated];
    }
    if (secondary) {
        [secondary didLeaveCompositeFloatFrame:[self restoreFrameForWindow:secondary hostView:hostView] animated:animated];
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
    CGFloat topLimit = hostView.safeAreaInsets.top + 4.0;
    frame.size.width = MAX(LCFloatMinimumSize.width, MIN(frame.size.width, bounds.size.width - LCFloatEdgeMargin * 2));
    frame.origin.x = MAX(LCFloatEdgeMargin, MIN(frame.origin.x, bounds.size.width - frame.size.width - LCFloatEdgeMargin));
    if (self.keyboardTopInHost != CGFLOAT_MAX) {
        // Keyboard up: the float's bottom stays above the keyboard.
        // Height may dip below the normal minimum (never below the
        // keyboard floor) instead of sliding under the keyboard;
        // in landscape the keyboard can leave less room than the
        // floor, then the top stays visible and the rest is covered
        // until the keyboard goes away -- best effort, no jump.
        CGFloat available = self.keyboardTopInHost - LCFloatEdgeMargin - topLimit;
        CGFloat maxHeight = MAX(LCFloatKeyboardMinimumHeight, available);
        frame.size.height = MAX(MIN(LCFloatKeyboardMinimumHeight, maxHeight),
                                MIN(frame.size.height, maxHeight));
        CGFloat maxY = self.keyboardTopInHost - LCFloatEdgeMargin - frame.size.height;
        frame.origin.y = MAX(topLimit, MIN(frame.origin.y, MAX(topLimit, maxY)));
        return frame;
    }
    frame.size.height = MAX(LCFloatMinimumSize.height, MIN(frame.size.height, bounds.size.height - LCFloatEdgeMargin * 2));
    frame.origin.y = MAX(topLimit,
                         MIN(frame.origin.y, bounds.size.height - frame.size.height - LCFloatEdgeMargin));
    return frame;
}

#pragma mark - Keyboard avoidance

- (void)keyboardWillChangeFrame:(NSNotification *)note {
    CGRect endFrame = [note.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    NSTimeInterval duration = [note.userInfo[UIKeyboardAnimationDurationUserInfoKey] doubleValue];
    UIViewAnimationCurve curve = (UIViewAnimationCurve)[note.userInfo[UIKeyboardAnimationCurveUserInfoKey] integerValue];
    // Off-screen end frame = hiding; a frame that no longer
    // intersects the float (floating keyboard dragged away) also
    // counts as gone. Tracked either way for float entry.
    BOOL onScreen = endFrame.origin.y < UIScreen.mainScreen.bounds.size.height;
    self.keyboardVisible = onScreen;
    self.lastKeyboardFrame = onScreen ? endFrame : CGRectNull;
    if (!self.isFloating || !self.hostView) return;
    if (!onScreen) {
        [self endKeyboardAvoidanceDuration:duration curve:curve];
        return;
    }
    [self avoidKeyboardFrame:endFrame duration:duration curve:curve];
}

- (void)keyboardWillHide:(NSNotification *)note {
    self.keyboardVisible = NO;
    self.lastKeyboardFrame = CGRectNull;
    if (!self.isFloating) return;
    NSTimeInterval duration = [note.userInfo[UIKeyboardAnimationDurationUserInfoKey] doubleValue];
    UIViewAnimationCurve curve = (UIViewAnimationCurve)[note.userInfo[UIKeyboardAnimationCurveUserInfoKey] integerValue];
    [self endKeyboardAvoidanceDuration:duration curve:curve];
}

/// Shifts the float above the keyboard, shrinking it only as much
/// as shifting cannot cover. Recomputed from the pre-keyboard
/// frame every time, so accessory-bar height changes and repeated
/// notifications never accumulate drift.
- (void)avoidKeyboardFrame:(CGRect)keyboardFrame
                  duration:(NSTimeInterval)duration
                     curve:(UIViewAnimationCurve)curve {
    if (!self.isFloating || !self.hostView) return;
    CGRect keyboardInHost = [self.hostView convertRect:keyboardFrame fromView:nil];
    BOOL avoiding = self.keyboardTopInHost != CGFLOAT_MAX;
    // Once the user has moved the float themselves, their frame is
    // the reference -- a later keyboard height change must not
    // snap it back to the pre-keyboard spot.
    CGRect reference = (avoiding && !self.userMovedDuringKeyboard)
        ? self.frameBeforeKeyboard : self.floatFrame;
    if (!CGRectIntersectsRect(reference, keyboardInHost)) {
        // Keyboard does not cover where the float belongs (already
        // above it, or a floating keyboard elsewhere): nothing to
        // do, and if we were avoiding, the way back is clear.
        if (avoiding) [self endKeyboardAvoidanceDuration:duration curve:curve];
        return;
    }
    if (!avoiding) {
        self.frameBeforeKeyboard = self.floatFrame;
        self.userMovedDuringKeyboard = NO;
    }
    self.keyboardTopInHost = CGRectGetMinY(keyboardInHost);
    // Prefer moving up at full height; clampedFloatFrame: shrinks
    // only if the space above the keyboard cannot hold the float.
    CGRect target = reference;
    target.origin.y = MIN(target.origin.y,
                          self.keyboardTopInHost - LCFloatEdgeMargin - target.size.height);
    [self animateFloatToFrame:target duration:duration curve:curve];
}

/// Keyboard gone: back to the exact pre-keyboard frame. If the
/// user dragged/resized while avoiding, their position wins and
/// only the temporarily shrunk height is given back.
- (void)endKeyboardAvoidanceDuration:(NSTimeInterval)duration
                               curve:(UIViewAnimationCurve)curve {
    if (self.keyboardTopInHost == CGFLOAT_MAX) return;
    CGRect target = self.frameBeforeKeyboard;
    if (self.userMovedDuringKeyboard) {
        target = self.floatFrame;
        target.size.height = MAX(target.size.height,
                                 self.frameBeforeKeyboard.size.height);
    }
    self.keyboardTopInHost = CGFLOAT_MAX;
    self.userMovedDuringKeyboard = NO;
    [self animateFloatToFrame:target duration:duration curve:curve];
}

/// Frame changes inside the keyboard's own animation, so the float
/// rides with the keyboard instead of jumping before/after it.
- (void)animateFloatToFrame:(CGRect)frame
                   duration:(NSTimeInterval)duration
                      curve:(UIViewAnimationCurve)curve {
    self.floatFrame = frame;
    if (duration <= 0) {
        [self layoutFloatAnimated:NO entering:NO];
        return;
    }
    [UIView animateWithDuration:duration delay:0
                        options:((NSUInteger)curve << 16)
                            | UIViewAnimationOptionBeginFromCurrentState
                            | UIViewAnimationOptionAllowUserInteraction
                     animations:^{ [self layoutFloatAnimated:NO entering:NO]; }
                     completion:nil];
}

- (void)layoutFloatAnimated:(BOOL)animated entering:(BOOL)entering {
    if (!self.chrome || !self.hostView) return;
    self.floatFrame = [self clampedFloatFrame:self.floatFrame inView:self.hostView];
    CGRect frame = self.floatFrame;
    CGFloat contentY = CGRectGetMinY(frame) + LCFloatToolbarHeight;
    CGFloat contentHeight = frame.size.height - LCFloatToolbarHeight - LCFloatDividerHeight;
    CGFloat mainHeight = round(contentHeight * self.mainRatio);
    if (contentHeight > LCFloatMinimumHalfHeight * 2) {
        mainHeight = MAX(LCFloatMinimumHalfHeight,
                         MIN(mainHeight, contentHeight - LCFloatMinimumHalfHeight));
    }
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
    configuration.image = [UIImage systemImageNamed:symbol
        withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightSemibold]];
    configuration.contentInsets = NSDirectionalEdgeInsetsMake(10, 12, 10, 12);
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

    // No app names in the toolbar: the guests are visible in the
    // float itself, a title would only repeat what is on screen.
    chrome.swapButton = [self chromeButton:@"arrow.up.arrow.down" action:@selector(swapMainAndSecondary) label:@"交换主副"];
    chrome.restoreButton = [self chromeButton:@"rectangle.split.2x1"
                                       action:@selector(restoreButtonTapped) label:@"还原分屏"];
    [toolbar.contentView addSubview:chrome.swapButton];
    [toolbar.contentView addSubview:chrome.restoreButton];
    chrome.swapButton.translatesAutoresizingMaskIntoConstraints = NO;
    chrome.restoreButton.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[
        [chrome.swapButton.trailingAnchor constraintEqualToAnchor:chrome.restoreButton.leadingAnchor],
        [chrome.swapButton.centerYAnchor constraintEqualToAnchor:toolbar.contentView.centerYAnchor constant:4],
        [chrome.restoreButton.trailingAnchor constraintEqualToAnchor:toolbar.contentView.trailingAnchor constant:-4],
        [chrome.restoreButton.centerYAnchor constraintEqualToAnchor:toolbar.contentView.centerYAnchor constant:4],
    ]];

    UIView *divider = [[UIView alloc] init];
    divider.backgroundColor = [UIColor colorWithWhite:0.5 alpha:0.35];
    UIView *pill = [[UIView alloc] initWithFrame:CGRectMake(0, 12, 44, 4)];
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
}

- (void)restoreButtonTapped {
    [self restoreFloatAnimated:YES];
}

#pragma mark - Gestures

- (void)toolbarDragged:(UIPanGestureRecognizer *)pan {
    if (!self.isFloating) return;
    if (self.keyboardTopInHost != CGFLOAT_MAX) self.userMovedDuringKeyboard = YES;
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
    if (self.keyboardTopInHost != CGFLOAT_MAX) self.userMovedDuringKeyboard = YES;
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
    CGFloat minRatio = MIN(0.5, LCFloatMinimumHalfHeight / contentHeight);
    self.mainRatio = MAX(minRatio, MIN(1 - minRatio, self.mainRatio + translation.y / contentHeight));
    [self layoutFloatAnimated:NO entering:NO];
}

- (void)cornerDragged:(UIPanGestureRecognizer *)pan {
    if (!self.isFloating) return;
    if (self.keyboardTopInHost != CGFLOAT_MAX) self.userMovedDuringKeyboard = YES;
    CGPoint translation = [pan translationInView:self.hostView];
    [pan setTranslation:CGPointZero inView:self.hostView];
    CGRect frame = self.floatFrame;
    frame.size.width += translation.x;
    frame.size.height += translation.y;
    self.floatFrame = [self clampedFloatFrame:frame inView:self.hostView];
    [self layoutFloatAnimated:NO entering:NO];
}

@end
