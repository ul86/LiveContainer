//
//  LCHomeButton.m
//  TweakLoader
//
//  Transplant wiring (zContainer guest Home button, adapted): a draggable
//  floating button over a classic-mode guest app that takes the person
//  back to LiveContainer, as pressing Home would. zContainer splits this
//  across TweakLoader/HomeButton/ (controller, departure, placement,
//  view); here it is one self-contained file so the graft stays portable.
//  Off unless LCShowHomeButtonInApps is turned on in Settings, and out of
//  multitask (LiveProcess) guests, whose windows already frame them, and
//  out of guests whose app info hides it (hideHomeButton).
//

#import <UIKit/UIKit.h>
#import <objc/message.h>
#import "../LiveContainer/utils.h"
#import "../LiveContainer/LCSharedUtils.h"

/// Transplanted from zContainer's LCHomeButtonWindow: covers the screen so
/// it turns with it, but touches outside its content pass through to the
/// guest below, it never becomes key (guest keeps keyboard), and it
/// leaves the status bar to the guest.
@interface LCHomeButtonWindow : UIWindow
@end

@implementation LCHomeButtonWindow

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (hit == self || hit == self.rootViewController.view) {
        return nil;
    }
    return hit;
}

- (BOOL)canBecomeKeyWindow {
    return NO;
}

- (BOOL)_canAffectStatusBarAppearance {
    return NO;
}

@end

@interface LCHomeButtonController : NSObject
@property (class, nonatomic, readonly) LCHomeButtonController *sharedController;
- (void)start;
@end

@interface LCHomeButtonController ()
@property (nonatomic, strong, nullable) LCHomeButtonWindow *window;
@property (nonatomic, strong, nullable) UIButton *button;
@property (nonatomic) BOOL isLeaving;
@end

@implementation LCHomeButtonController

+ (LCHomeButtonController *)sharedController {
    static LCHomeButtonController *controller;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        controller = [[LCHomeButtonController alloc] init];
    });
    return controller;
}

- (void)start {
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserver:self selector:@selector(sceneDidActivate:) name:UISceneDidActivateNotification object:nil];
    [center addObserver:self selector:@selector(windowDidBecomeVisible:) name:UIWindowDidBecomeVisibleNotification object:nil];
}

- (void)sceneDidActivate:(NSNotification *)notification {
    if ([notification.object isKindOfClass:UIWindowScene.class] &&
        [((UIWindowScene *)notification.object).session.role isEqualToString:UIWindowSceneSessionRoleApplication]) {
        [self showSoonInScene:notification.object];
    }
}

- (void)windowDidBecomeVisible:(NSNotification *)notification {
    UIWindow *window = notification.object;
    if (![window isKindOfClass:UIWindow.class] || window == self.window || self.window.windowScene) {
        return;
    }
    UIWindowScene *scene = window.windowScene;
    if (scene && [scene.session.role isEqualToString:UIWindowSceneSessionRoleApplication] &&
        (scene.activationState == UISceneActivationStateForegroundActive ||
         scene.activationState == UISceneActivationStateForegroundInactive)) {
        [self showSoonInScene:scene];
    }
}

- (void)showSoonInScene:(UIWindowScene *)scene {
    __weak typeof(self) weakSelf = self;
    __weak UIWindowScene *weakScene = scene;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (weakScene) {
            [weakSelf showInScene:weakScene];
        }
    });
}

- (BOOL)appHasWindowInScene:(UIWindowScene *)scene {
    for (UIWindow *window in scene.windows) {
        if (window != self.window && !window.hidden && window.rootViewController &&
            window.windowLevel < UIWindowLevelStatusBar) {
            return YES;
        }
    }
    return NO;
}

- (void)showInScene:(UIWindowScene *)scene {
    @try {
        if (self.window.windowScene == scene || ![self appHasWindowInScene:scene]) {
            return;
        }
        if (self.window) {
            self.window.windowScene = scene;
            self.window.hidden = NO;
            return;
        }
        UIViewController *root = [[UIViewController alloc] init];
        root.view.backgroundColor = UIColor.clearColor;
        UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
        button.frame = CGRectMake(16, 120, 48, 48);
        button.backgroundColor = [UIColor.blackColor colorWithAlphaComponent:0.45];
        button.layer.cornerRadius = 24;
        button.layer.borderColor = [UIColor.whiteColor colorWithAlphaComponent:0.35].CGColor;
        button.layer.borderWidth = 0.5;
        [button setImage:[UIImage systemImageNamed:@"house.fill"] forState:UIControlStateNormal];
        button.tintColor = UIColor.whiteColor;
        button.accessibilityLabel = @"Home";
        [button addTarget:self action:@selector(goBackToLiveContainer) forControlEvents:UIControlEventTouchUpInside];
        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragButton:)];
        [button addGestureRecognizer:pan];
        [root.view addSubview:button];
        self.button = button;

        LCHomeButtonWindow *window = [[LCHomeButtonWindow alloc] initWithWindowScene:scene];
        window.windowLevel = UIWindowLevelAlert + 1;
        window.backgroundColor = UIColor.clearColor;
        window.rootViewController = root;
        self.window = window;
        window.hidden = NO;
    } @catch (NSException *exception) {
        NSLog(@"[LC] The Home button couldn't show: %@", exception);
    }
}

- (void)dragButton:(UIPanGestureRecognizer *)pan {
    UIView *view = pan.view;
    CGPoint move = [pan translationInView:view.superview];
    view.center = CGPointMake(view.center.x + move.x, view.center.y + move.y);
    [pan setTranslation:CGPointZero inView:view.superview];
    if (pan.state == UIGestureRecognizerStateEnded) {
        // Snap to the nearer side edge, as a floating button should.
        CGRect bounds = view.superview.bounds;
        CGFloat x = view.center.x < bounds.size.width / 2 ? 40 : bounds.size.width - 40;
        CGFloat y = MIN(MAX(view.center.y, 80), bounds.size.height - 80);
        [UIView animateWithDuration:0.25 animations:^{
            view.center = CGPointMake(x, y);
        }];
    }
}

/// Tells the guest it is resigning active and entering the background, as
/// pressing Home does, so it can save before its process ends. Scenes
/// first (delegate + notifications), then the app itself.
- (void)announceDeparture {
    UIApplication *app = UIApplication.sharedApplication;
    for (UIScene *scene in app.connectedScenes) {
        id<UISceneDelegate> delegate = scene.delegate;
        if ([delegate respondsToSelector:@selector(sceneWillResignActive:)]) {
            [delegate sceneWillResignActive:scene];
        }
        [NSNotificationCenter.defaultCenter postNotificationName:UISceneWillDeactivateNotification object:scene];
        if ([delegate respondsToSelector:@selector(sceneDidEnterBackground:)]) {
            [delegate sceneDidEnterBackground:scene];
        }
        [NSNotificationCenter.defaultCenter postNotificationName:UISceneDidEnterBackgroundNotification object:scene];
    }
    id<UIApplicationDelegate> appDelegate = app.delegate;
    if ([appDelegate respondsToSelector:@selector(applicationWillResignActive:)]) {
        [appDelegate applicationWillResignActive:app];
    }
    [NSNotificationCenter.defaultCenter postNotificationName:UIApplicationWillResignActiveNotification object:app];
    if ([appDelegate respondsToSelector:@selector(applicationDidEnterBackground:)]) {
        [appDelegate applicationDidEnterBackground:app];
    }
    [NSNotificationCenter.defaultCenter postNotificationName:UIApplicationDidEnterBackgroundNotification object:app];
}

/// Undoes announceDeparture when LiveContainer didn't open after all.
- (void)announceReturn {
    UIApplication *app = UIApplication.sharedApplication;
    id<UIApplicationDelegate> appDelegate = app.delegate;
    if ([appDelegate respondsToSelector:@selector(applicationWillEnterForeground:)]) {
        [appDelegate applicationWillEnterForeground:app];
    }
    [NSNotificationCenter.defaultCenter postNotificationName:UIApplicationWillEnterForegroundNotification object:app];
    for (UIScene *scene in app.connectedScenes) {
        id<UISceneDelegate> delegate = scene.delegate;
        if ([delegate respondsToSelector:@selector(sceneWillEnterForeground:)]) {
            [delegate sceneWillEnterForeground:scene];
        }
        [NSNotificationCenter.defaultCenter postNotificationName:UISceneWillEnterForegroundNotification object:scene];
        if ([delegate respondsToSelector:@selector(sceneDidBecomeActive:)]) {
            [delegate sceneDidBecomeActive:scene];
        }
        [NSNotificationCenter.defaultCenter postNotificationName:UISceneDidBecomeActiveNotification object:scene];
    }
    if ([appDelegate respondsToSelector:@selector(applicationDidBecomeActive:)]) {
        [appDelegate applicationDidBecomeActive:app];
    }
    [NSNotificationCenter.defaultCenter postNotificationName:UIApplicationDidBecomeActiveNotification object:app];
}

/// Opens LiveContainer again with no app chosen. Its launch ends this
/// process; if still here a few seconds later, opening didn't work and
/// the guest comes back to the foreground.
- (void)goBackToLiveContainer {
    Class sharedUtilsClass = NSClassFromString(@"LCSharedUtils");
    if (self.isLeaving || ![sharedUtilsClass respondsToSelector:@selector(launchToGuestAppWithClassicMode:)]) {
        return;
    }
    self.isLeaving = YES;
    [UIView animateWithDuration:0.2 animations:^{
        self.button.alpha = 0;
    } completion:^(BOOL finished) {
        NSUserDefaults *defaults = NSUserDefaults.lcUserDefaults;
        [defaults removeObjectForKey:@"selected"];
        [defaults removeObjectForKey:@"selectedContainer"];
        [defaults synchronize];
        [self announceDeparture];
        // Give the guest's background work a turn before reopening.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            @try {
                [(id)sharedUtilsClass launchToGuestAppWithClassicMode:0];
            } @catch (NSException *exception) {
                NSLog(@"[LC] LiveContainer couldn't open: %@", exception);
            }
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                self.isLeaving = NO;
                [self announceReturn];
                [UIView animateWithDuration:0.2 animations:^{
                    self.button.alpha = 1;
                }];
            });
        });
    }];
}

@end

__attribute__((constructor))
static void LCHomeButtonInit(void) {
    if (!NSUserDefaults.lcGuestAppId || NSUserDefaults.isLiveProcess) {
        return;
    }
    if (![NSUserDefaults.lcUserDefaults boolForKey:@"LCShowHomeButtonInApps"]) {
        return;
    }
    if ([NSUserDefaults.guestAppInfo[@"hideHomeButton"] boolValue]) {
        return;
    }
    [LCHomeButtonController.sharedController start];
}
