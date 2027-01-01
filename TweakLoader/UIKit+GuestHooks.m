@import UIKit;
#import "LCSharedUtils.h"
#import "UIKitPrivate.h"
#import "../LiveContainer/utils.h"
#import <LocalAuthentication/LocalAuthentication.h>
#import "Localization.h"
#include <notify.h>
#include <math.h>

/// Tells LiveContainer a touch began on this app, in its multitasking
/// window, so the window comes to the front. The notification is named for
/// the app's container: the last part of the home folder it was given.
static void LCPostWindowTouched(void) {
    static char name[256];
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const char *home = getenv("HOME");
        NSString *folder = home ? @(home).lastPathComponent : @"";
        snprintf(name, sizeof(name), "%s%s", LC_WINDOW_TOUCHED_NOTIFICATION_PREFIX, folder.UTF8String);
    });
    notify_post(name);
}

#pragma mark - Guest command (host -> guest tap + screenshot)

/// Interface validation, step 1: LiveContainer writes command.json under
/// $HOME/Library/Caches/LCGuestCommand/ and posts
/// LC_GUEST_COMMAND_NOTIFICATION_PREFIX + container folder. The guest
/// runs the one fixed action it knows (a tap at x/y fractions of its key
/// window, optionally followed by a screenshot), writes result.json in
/// the same folder and posts LC_GUEST_COMMAND_RESULT_NOTIFICATION_PREFIX
/// + container folder. No network, no arbitrary code: the command can
/// only name the fixed "tap" action, and every private selector used to
/// synthesize the touch comes from the fixed whitelist below, checked
/// with respondsToSelector: before use -- never built from the JSON.
@interface UITouch (LCGuestCommandPrivate)
- (void)setWindow:(UIWindow *)window;
- (void)setView:(UIView *)view;
- (void)setTapCount:(NSUInteger)tapCount;
- (void)setIsTap:(BOOL)isTap;
- (void)setTimestamp:(NSTimeInterval)timestamp;
- (void)setPhase:(UITouchPhase)phase;
- (void)setGestureView:(UIView *)view;
- (void)_setLocationInWindow:(CGPoint)location resetPrevious:(BOOL)resetPrevious;
- (void)_setIsFirstTouchForView:(BOOL)firstTouchForView;
- (void)_setIsTapToClick:(BOOL)isTapToClick;
@end

@interface UIEvent (LCGuestCommandPrivate)
- (void)_clearTouches;
- (void)_addTouch:(UITouch *)touch forDelayedDelivery:(BOOL)delayed;
- (void)_setTimestamp:(NSTimeInterval)timestamp;
@end

@interface UIApplication (LCGuestCommandPrivate)
- (UIEvent *)_touchesEvent;
@end

/// One command at a time: result.json is a single slot, so a command
/// arriving while another is still running (including its screenshot
/// delay) is dropped instead of overwriting the pending result.
static BOOL LCGuestCommandInFlight = NO;

static NSString *LCGuestContainerFolder(void) {
    const char *home = getenv("HOME");
    if (!home || !home[0]) {
        return nil;
    }
    return @(home).lastPathComponent;
}

static NSString *LCGuestCommandDirectory(void) {
    const char *home = getenv("HOME");
    if (!home || !home[0]) {
        return nil;
    }
    return [@(home) stringByAppendingPathComponent:@"Library/Caches/LCGuestCommand"];
}

static void LCPostGuestCommandResult(void) {
    NSString *folder = LCGuestContainerFolder();
    if (!folder.length) {
        return;
    }
    NSString *name = [NSString stringWithFormat:@"%s%@", LC_GUEST_COMMAND_RESULT_NOTIFICATION_PREFIX, folder];
    notify_post(name.UTF8String);
}

/// The foreground key window if there is one; otherwise the best visible
/// window (foreground scene first, then key, then highest level).
static UIWindow *LCGuestCommandKeyWindow(void) {
    UIWindow *best = nil;
    NSInteger bestRank = -1;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) {
            continue;
        }
        UIWindowScene *windowScene = (UIWindowScene *)scene;
        BOOL foreground = windowScene.activationState == UISceneActivationStateForegroundActive;
        for (UIWindow *window in windowScene.windows) {
            if (window.hidden || window.alpha <= 0.01 || CGRectIsEmpty(window.bounds)) {
                continue;
            }
            NSInteger rank = (foreground ? 2 : 0) + (window.isKeyWindow ? 1 : 0);
            if (rank > bestRank || (rank == bestRank && window.windowLevel > best.windowLevel)) {
                best = window;
                bestRank = rank;
            }
        }
    }
    return best;
}

static NSString *LCGuestCommandHitLabel(UIView *view) {
    if (!view) {
        return @"";
    }
    NSString *label = view.accessibilityLabel;
    if (!label.length && [view isKindOfClass:UILabel.class]) {
        label = ((UILabel *)view).text;
    }
    if (!label.length && [view isKindOfClass:UIButton.class]) {
        label = ((UIButton *)view).currentTitle ?: ((UIButton *)view).titleLabel.text;
    }
    if (!label.length) {
        label = view.accessibilityIdentifier;
    }
    if (label.length > 200) {
        label = [label substringToIndex:200];
    }
    return label ?: @"";
}

/// Deletes any old screenshot first, then captures the window at half
/// scale as JPEG. Returns the byte count, or 0 if nothing was written.
static NSUInteger LCGuestCommandScreenshot(UIWindow *window, NSString *path) {
    [NSFileManager.defaultManager removeItemAtPath:path error:nil];
    if (!window || CGRectIsEmpty(window.bounds)) {
        return 0;
    }
    @try {
        UIGraphicsImageRendererFormat *format = UIGraphicsImageRendererFormat.defaultFormat;
        format.scale = 0.5;
        UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithBounds:window.bounds format:format];
        UIImage *image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
            [window drawViewHierarchyInRect:window.bounds afterScreenUpdates:NO];
        }];
        NSData *jpeg = UIImageJPEGRepresentation(image, 0.7);
        if (!jpeg.length || ![jpeg writeToFile:path options:NSDataWritingAtomic error:nil]) {
            return 0;
        }
        return jpeg.length;
    } @catch (NSException *exception) {
        NSLog(@"[LC] guest command screenshot failed: %@", exception.reason);
        return 0;
    }
}

/// Builds a began-phase touch at a window point, KIF-style. Returns nil
/// (dispatching nothing) if any required private setter is missing.
static UITouch *LCGuestCommandMakeTouch(UIWindow *window, UIView *hitView, CGPoint point) {
    UITouch *touch = [[UITouch alloc] init];
    if (![touch respondsToSelector:@selector(setWindow:)] ||
        ![touch respondsToSelector:@selector(setView:)] ||
        ![touch respondsToSelector:@selector(setPhase:)] ||
        ![touch respondsToSelector:@selector(_setLocationInWindow:resetPrevious:)]) {
        return nil;
    }
    // setWindow: wipes out other values, so it goes first (as in KIF).
    [touch setWindow:window];
    if ([touch respondsToSelector:@selector(setTapCount:)]) {
        [touch setTapCount:1];
    }
    [touch _setLocationInWindow:point resetPrevious:YES];
    [touch setView:hitView];
    [touch setPhase:UITouchPhaseBegan];
    if ([touch respondsToSelector:@selector(_setIsFirstTouchForView:)]) {
        [touch _setIsFirstTouchForView:YES];
    }
    if ([touch respondsToSelector:@selector(setIsTap:)]) {
        [touch setIsTap:YES];
    }
    if ([touch respondsToSelector:@selector(setTimestamp:)]) {
        [touch setTimestamp:NSProcessInfo.processInfo.systemUptime];
    }
    if ([touch respondsToSelector:@selector(setGestureView:)]) {
        [touch setGestureView:hitView];
    }
    if ([touch respondsToSelector:@selector(_setIsTapToClick:)]) {
        [touch _setIsTapToClick:NO];
    }
    if (touch.view != hitView || touch.window != window) {
        return nil;
    }
    return touch;
}

static void LCGuestCommandSetTouchPhase(UITouch *touch, UITouchPhase phase) {
    if ([touch respondsToSelector:@selector(setTimestamp:)]) {
        [touch setTimestamp:NSProcessInfo.processInfo.systemUptime];
    }
    if ([touch respondsToSelector:@selector(setPhase:)]) {
        [touch setPhase:phase];
    }
}

/// KIF-style tap through UIApplication sendEvent:, so gesture
/// recognizers and the responder chain see a real touch sequence.
/// Returns YES once the began event has been dispatched -- even if the
/// ended phase then throws -- so the caller never falls back to a
/// second, duplicate tap. NO means nothing was dispatched.
static BOOL LCGuestCommandKIFTap(UIWindow *window, UIView *hitView, CGPoint point) {
    BOOL beganSent = NO;
    @try {
        UIApplication *app = UIApplication.sharedApplication;
        if (![app respondsToSelector:@selector(_touchesEvent)]) {
            return NO;
        }
        UITouch *touch = LCGuestCommandMakeTouch(window, hitView, point);
        if (!touch) {
            return NO;
        }
        UIEvent *event = [app _touchesEvent];
        if (!event || ![event respondsToSelector:@selector(_addTouch:forDelayedDelivery:)]) {
            return NO;
        }
        if ([event respondsToSelector:@selector(_clearTouches)]) {
            [event _clearTouches];
        }
        [event _addTouch:touch forDelayedDelivery:NO];
        if (![event.allTouches containsObject:touch]) {
            return NO;
        }
        if ([event respondsToSelector:@selector(_setTimestamp:)]) {
            [event _setTimestamp:NSProcessInfo.processInfo.systemUptime];
        }
        [app sendEvent:event];
        beganSent = YES;
        LCGuestCommandSetTouchPhase(touch, UITouchPhaseEnded);
        if ([event respondsToSelector:@selector(_setTimestamp:)]) {
            [event _setTimestamp:NSProcessInfo.processInfo.systemUptime];
        }
        [app sendEvent:event];
        return YES;
    } @catch (NSException *exception) {
        NSLog(@"[LC] guest command KIF tap failed: %@", exception.reason);
        return beganSent;
    }
}

/// Last resort: call touchesBegan:/touchesEnded: on the hit view
/// directly (the default UIView implementation forwards up the
/// responder chain). Gesture recognizers do not fire on this path.
static BOOL LCGuestCommandDirectTap(UIWindow *window, UIView *hitView, CGPoint point) {
    @try {
        UITouch *touch = LCGuestCommandMakeTouch(window, hitView, point);
        NSSet<UITouch *> *touches = touch ? [NSSet setWithObject:touch] : [NSSet set];
        UIEvent *event = nil;
        UIApplication *app = UIApplication.sharedApplication;
        if ([app respondsToSelector:@selector(_touchesEvent)]) {
            event = [app _touchesEvent];
            if (event && touch && [event respondsToSelector:@selector(_addTouch:forDelayedDelivery:)]) {
                if ([event respondsToSelector:@selector(_clearTouches)]) {
                    [event _clearTouches];
                }
                [event _addTouch:touch forDelayedDelivery:NO];
            }
        }
        [hitView touchesBegan:touches withEvent:event];
        if (touch) {
            LCGuestCommandSetTouchPhase(touch, UITouchPhaseEnded);
        }
        [hitView touchesEnded:touches withEvent:event];
        return YES;
    } @catch (NSException *exception) {
        NSLog(@"[LC] guest command direct tap failed: %@", exception.reason);
        return NO;
    }
}

static BOOL LCGuestCommandIsBoolean(id value) {
    return [value isKindOfClass:NSNumber.class] &&
           CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID();
}

static void LCGuestCommandHandle(void) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{
            LCGuestCommandHandle();
        });
        return;
    }
    if (LCGuestCommandInFlight) {
        NSLog(@"[LC] guest command dropped: another command is still running");
        return;
    }
    NSString *directory = LCGuestCommandDirectory();
    if (!directory.length) {
        NSLog(@"[LC] guest command dropped: HOME is not set");
        return;
    }
    LCGuestCommandInFlight = YES;

    NSString *screenshotPath = [directory stringByAppendingPathComponent:@"screenshot.jpg"];
    // A stale screenshot must never be mistaken for this command's.
    [NSFileManager.defaultManager removeItemAtPath:screenshotPath error:nil];

    NSMutableDictionary *result = [@{
        @"id": NSNull.null,
        @"ok": @NO,
        @"method": @"",
        @"hitClass": @"",
        @"hitLabel": @"",
        @"windowWidth": @0,
        @"windowHeight": @0,
        @"screenshotBytes": @0,
        @"error": @"",
    } mutableCopy];
    __block UIWindow *window = nil;
    __block BOOL wantScreenshot = NO;
    __block BOOL finished = NO;
    void (^finish)(BOOL, NSString *, NSString *) = ^(BOOL ok, NSString *method, NSString *error) {
        if (finished) {
            return;
        }
        finished = YES;
        result[@"ok"] = @(ok);
        result[@"method"] = method ?: @"";
        result[@"error"] = error ?: @"";
        dispatch_block_t writeResult = ^{
            @try {
                if (wantScreenshot) {
                    result[@"screenshotBytes"] = @(LCGuestCommandScreenshot(window, screenshotPath));
                }
                [NSFileManager.defaultManager createDirectoryAtPath:directory
                                        withIntermediateDirectories:YES
                                                         attributes:nil
                                                              error:nil];
                NSData *data = [NSJSONSerialization dataWithJSONObject:result options:0 error:nil];
                NSString *resultPath = [directory stringByAppendingPathComponent:@"result.json"];
                if (!data || ![data writeToFile:resultPath options:NSDataWritingAtomic error:nil]) {
                    NSLog(@"[LC] guest command could not write result.json");
                }
            } @catch (NSException *exception) {
                NSLog(@"[LC] guest command result failed: %@", exception.reason);
            } @finally {
                LCGuestCommandInFlight = NO;
                LCPostGuestCommandResult();
            }
        };
        if (ok && wantScreenshot) {
            // Let the tap's UI change settle before capturing it.
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), writeResult);
        } else {
            writeResult();
        }
    };

    @try {
        NSString *commandPath = [directory stringByAppendingPathComponent:@"command.json"];
        NSData *data = [NSData dataWithContentsOfFile:commandPath];
        if (!data.length) {
            finish(NO, @"", @"command.json missing or empty");
            return;
        }
        if (data.length > 65536) {
            finish(NO, @"", @"command.json too large");
            return;
        }
        id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (![parsed isKindOfClass:NSDictionary.class]) {
            finish(NO, @"", @"command.json is not a JSON object");
            return;
        }
        NSDictionary *command = parsed;

        NSString *invalid = nil;
        id commandId = command[@"id"];
        if ([commandId isKindOfClass:NSString.class] && [commandId length] > 0) {
            result[@"id"] = commandId;
        } else if ([commandId isKindOfClass:NSNumber.class] && !LCGuestCommandIsBoolean(commandId)) {
            result[@"id"] = commandId;
        } else {
            invalid = @"missing or invalid id";
        }
        id screenshotValue = command[@"screenshot"];
        if (screenshotValue && screenshotValue != NSNull.null) {
            if ([screenshotValue isKindOfClass:NSNumber.class]) {
                wantScreenshot = [screenshotValue boolValue];
            } else if (!invalid) {
                invalid = @"screenshot must be a boolean";
            }
        }
        if (!invalid && ![command[@"action"] isEqual:@"tap"]) {
            invalid = @"unsupported action";
        }
        double fractionX = 0;
        double fractionY = 0;
        if (!invalid) {
            id xValue = command[@"x"];
            id yValue = command[@"y"];
            if (![xValue isKindOfClass:NSNumber.class] || LCGuestCommandIsBoolean(xValue) ||
                ![yValue isKindOfClass:NSNumber.class] || LCGuestCommandIsBoolean(yValue)) {
                invalid = @"x and y must be numbers";
            } else {
                fractionX = [xValue doubleValue];
                fractionY = [yValue doubleValue];
                if (!isfinite(fractionX) || !isfinite(fractionY) ||
                    fractionX < 0 || fractionX > 1 || fractionY < 0 || fractionY > 1) {
                    invalid = @"x and y must be within 0-1";
                }
            }
        }

        window = LCGuestCommandKeyWindow();
        if (window) {
            result[@"windowWidth"] = @(window.bounds.size.width);
            result[@"windowHeight"] = @(window.bounds.size.height);
        }
        if (invalid) {
            finish(NO, @"", invalid);
            return;
        }
        if (!window) {
            finish(NO, @"", @"no foreground key window");
            return;
        }

        CGRect bounds = window.bounds;
        CGPoint point = CGPointMake(bounds.origin.x + fractionX * bounds.size.width,
                                    bounds.origin.y + fractionY * bounds.size.height);
        // Keep the far edges inside hitTest:'s pointInside: check.
        point.x = MIN(point.x, bounds.origin.x + bounds.size.width - 0.5);
        point.y = MIN(point.y, bounds.origin.y + bounds.size.height - 0.5);
        UIView *hitView = [window hitTest:point withEvent:nil];
        if (!hitView) {
            finish(NO, @"", @"no hit view at point");
            return;
        }
        result[@"hitClass"] = NSStringFromClass(hitView.class) ?: @"";
        result[@"hitLabel"] = LCGuestCommandHitLabel(hitView);

        // Layer 1: a UIControl ancestor fires its actions directly.
        UIControl *control = nil;
        for (UIView *view = hitView; view; view = view.superview) {
            if ([view isKindOfClass:UIControl.class]) {
                control = (UIControl *)view;
                break;
            }
        }
        if (control && control.enabled && control.userInteractionEnabled) {
            [control sendActionsForControlEvents:UIControlEventTouchUpInside];
            finish(YES, @"control", @"");
            return;
        }
        // Layer 2: KIF-style synthetic touch through sendEvent:.
        if (LCGuestCommandKIFTap(window, hitView, point)) {
            finish(YES, @"kif", @"");
            return;
        }
        // Layer 3: touchesBegan:/touchesEnded: on the hit view.
        if (LCGuestCommandDirectTap(window, hitView, point)) {
            finish(YES, @"direct", @"");
            return;
        }
        finish(NO, @"", @"all tap methods failed");
    } @catch (NSException *exception) {
        finish(NO, @"", exception.reason ?: @"exception while handling command");
    }
}

/// Registered once, only in a live process: the host owns the real
/// window there and drives the guest through this channel. The
/// registration lives for the process lifetime and is never cancelled.
static void LCRegisterGuestCommandListener(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *folder = LCGuestContainerFolder();
        if (!folder.length) {
            NSLog(@"[LC] guest command listener not registered: HOME is not set");
            return;
        }
        NSString *name = [NSString stringWithFormat:@"%s%@", LC_GUEST_COMMAND_NOTIFICATION_PREFIX, folder];
        int token = 0;
        uint32_t status = notify_register_dispatch(name.UTF8String, &token, dispatch_get_main_queue(), ^(int receivedToken) {
            LCGuestCommandHandle();
        });
        if (status != NOTIFY_STATUS_OK) {
            NSLog(@"[LC] guest command listener registration failed: %u", status);
        }
    });
}

UIInterfaceOrientation LCOrientationLock = UIInterfaceOrientationUnknown;
NSMutableArray<NSString*>* LCSupportedUrlSchemes = nil;
BOOL launchURLProcessed = NO;

__attribute__((constructor))
static void UIKitGuestHooksInit() {
    if(!NSUserDefaults.lcGuestAppId) return;
    swizzle(UIApplication.class, @selector(_applicationOpenURLAction:payload:origin:), @selector(hook__applicationOpenURLAction:payload:origin:));
    swizzle(UIApplication.class, @selector(_connectUISceneFromFBSScene:transitionContext:), @selector(hook__connectUISceneFromFBSScene:transitionContext:));
    swizzle(UIApplication.class, @selector(openURL:options:completionHandler:), @selector(hook_openURL:options:completionHandler:));
    swizzle(UIApplication.class, @selector(canOpenURL:), @selector(hook_canOpenURL:));
    swizzle(UIApplication.class, @selector(setDelegate:), @selector(hook_setDelegate:));
    swizzle(UIScene.class, @selector(scene:didReceiveActions:fromTransitionContext:), @selector(hook_scene:didReceiveActions:fromTransitionContext:));
    swizzle(UIScene.class, @selector(openURL:options:completionHandler:), @selector(hook_openURL:options:completionHandler:));
    // Only an app in a multitasking window has one to bring forward.
    if (NSUserDefaults.isLiveProcess) {
        // The host can ask this guest to tap/screenshot itself.
        LCRegisterGuestCommandListener();
        swizzle(UIApplication.class, @selector(sendEvent:), @selector(hook_sendEvent:));
        // Video fullscreen asks the guest scene for landscape; tell the
        // host, which owns the real window and can rotate for us.
        if (@available(iOS 16.0, *)) {
            swizzle(UIWindowScene.class, @selector(requestGeometryUpdateWithPreferences:errorHandler:), @selector(hook_requestGeometryUpdateWithPreferences:errorHandler:));
        }
        // guoguo-2: some players rotate via status-bar orientation
        // instead of scene geometry; catch that path too.
        swizzle(UIApplication.class, @selector(setStatusBarOrientation:animated:), @selector(hook_setStatusBarOrientation:animated:));
    }
    NSInteger LCOrientationLockDirection = [NSUserDefaults.guestAppInfo[@"LCOrientationLock"] integerValue];
    if(LCOrientationLockDirection != 0 && [UIDevice.currentDevice userInterfaceIdiom] == UIUserInterfaceIdiomPhone) {
        switch (LCOrientationLockDirection) {
            case 1:
                LCOrientationLock = UIInterfaceOrientationLandscapeRight;
                break;
            case 2:
                LCOrientationLock = UIInterfaceOrientationPortrait;
                break;
            default:
                break;
        }
        if(!NSUserDefaults.isLiveProcess && LCOrientationLock != UIInterfaceOrientationUnknown) {
//            swizzle(UIApplication.class, @selector(_handleDelegateCallbacksWithOptions:isSuspended:restoreState:), @selector(hook__handleDelegateCallbacksWithOptions:isSuspended:restoreState:));
            swizzle(FBSSceneParameters.class, @selector(initWithXPCDictionary:), @selector(hook_initWithXPCDictionary:));
            swizzle(UIViewController.class, @selector(__supportedInterfaceOrientations), @selector(hook___supportedInterfaceOrientations));
            swizzle(UIViewController.class, @selector(shouldAutorotateToInterfaceOrientation:), @selector(hook_shouldAutorotateToInterfaceOrientation:));
            swizzle(UIWindow.class, @selector(setAutorotates:forceUpdateInterfaceOrientation:), @selector(hook_setAutorotates:forceUpdateInterfaceOrientation:));
        }

    }
}

NSString* findDefaultContainerWithBundleId(NSString* bundleId) {
    // find app's default container
    NSString *appGroupPath = [NSUserDefaults lcAppGroupPath];
    NSString* appGroupFolder = [appGroupPath stringByAppendingPathComponent:@"LiveContainer"];
    
    NSString* bundleInfoPath = [NSString stringWithFormat:@"%@/Applications/%@/LCAppInfo.plist", appGroupFolder, bundleId];
    NSDictionary* infoDict = [NSDictionary dictionaryWithContentsOfFile:bundleInfoPath];
    if(!infoDict) {
        NSString* lcDocFolder = [[NSString stringWithUTF8String:getenv("LC_HOME_PATH")] stringByAppendingPathComponent:@"Documents"];
        
        bundleInfoPath = [NSString stringWithFormat:@"%@/Applications/%@/LCAppInfo.plist", lcDocFolder, bundleId];
        infoDict = [NSDictionary dictionaryWithContentsOfFile:bundleInfoPath];
    }
    
    return infoDict[@"LCDataUUID"];
}

void forEachInstalledNotCurrentLC(BOOL isFree, void (^block)(NSString* scheme, BOOL* isBreak)) {
    for(NSString* scheme in [NSClassFromString(@"LCSharedUtils") lcUrlSchemes]) {
        if([scheme isEqualToString:NSUserDefaults.lcAppUrlScheme]) {
            continue;
        }
        BOOL isInstalled = [UIApplication.sharedApplication canOpenURL:[NSURL URLWithString: [NSString stringWithFormat: @"%@://", scheme]]];
        if(!isInstalled) {
            continue;
        }
        BOOL isBreak = false;
        if(isFree && [NSClassFromString(@"LCSharedUtils") isLCSchemeInUse:scheme]) {
            continue;
        }
        block(scheme, &isBreak);
        if(isBreak) {
            return;
        }
    }
}

void LCShowSwitchAppConfirmation(NSURL *url, NSString* bundleId, bool isSharedApp) {
    NSURLComponents* newUrlComp = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    
    // check if there's any free LiveContainer to run the app
    if(isSharedApp) {
        __block BOOL anotherLCLaunched = false;
        forEachInstalledNotCurrentLC(YES, ^(NSString * scheme, BOOL* isBreak) {
            newUrlComp.scheme = scheme;
            [UIApplication.sharedApplication openURL:newUrlComp.URL options:@{} completionHandler:nil];
            *isBreak = YES;
            anotherLCLaunched = YES;
            return;
        });
        if(anotherLCLaunched) {
            return;
        }
    }
    
    // if LCSwitchAppWithoutAsking is enabled we directly open the app in current lc
    if ([NSUserDefaults.lcUserDefaults boolForKey:@"LCSwitchAppWithoutAsking"]) {
        [NSClassFromString(@"LCSharedUtils") launchToGuestAppWithURL:url];
        return;
    }

    NSString *message = [@"lc.guestTweak.appSwitchTip %@" localizeWithFormat:bundleId];
    UIWindow *window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"LiveContainer" message:message preferredStyle:UIAlertControllerStyleAlert];
    UIAlertAction* okAction = [UIAlertAction actionWithTitle:@"lc.common.ok".loc style:UIAlertActionStyleDefault handler:^(UIAlertAction * action) {
        [NSUserDefaults.lcUserDefaults setBool:NO forKey:@"LCOpenSideStore"];
        [NSClassFromString(@"LCSharedUtils") launchToGuestAppWithURL:url];
        window.windowScene = nil;
    }];
    [alert addAction:okAction];
    
    if(isSharedApp) {
        forEachInstalledNotCurrentLC(NO, ^(NSString * scheme, BOOL* isBreak) {
            UIAlertAction* openlcAction = [UIAlertAction actionWithTitle:[@"lc.guestTweak.openInLc %@" localizeWithFormat:scheme] style:UIAlertActionStyleDefault handler:^(UIAlertAction * action) {
                newUrlComp.scheme = scheme;
                [UIApplication.sharedApplication openURL:newUrlComp.URL options:@{} completionHandler:nil];
                window.windowScene = nil;
            }];
            [alert addAction:openlcAction];
        });
    }
    
    UIAlertAction* cancelAction = [UIAlertAction actionWithTitle:@"lc.common.cancel".loc style:UIAlertActionStyleCancel handler:^(UIAlertAction * action) {
        window.windowScene = nil;
    }];
    [alert addAction:cancelAction];
    window.rootViewController = [UIViewController new];
    window.windowLevel = UIApplication.sharedApplication.windows.lastObject.windowLevel + 1;
    window.windowScene = (id)UIApplication.sharedApplication.connectedScenes.anyObject;
    [window makeKeyAndVisible];
    [window.rootViewController presentViewController:alert animated:YES completion:nil];
    objc_setAssociatedObject(alert, @"window", window, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

void LCShowAlert(NSString* message) {
    UIWindow *window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"LiveContainer" message:message preferredStyle:UIAlertControllerStyleAlert];
    UIAlertAction* okAction = [UIAlertAction actionWithTitle:@"lc.common.ok".loc style:UIAlertActionStyleDefault handler:^(UIAlertAction * action) {
        window.windowScene = nil;
    }];
    [alert addAction:okAction];
    window.rootViewController = [UIViewController new];
    window.windowLevel = UIApplication.sharedApplication.windows.lastObject.windowLevel + 1;
    window.windowScene = (id)UIApplication.sharedApplication.connectedScenes.anyObject;
    [window makeKeyAndVisible];
    [window.rootViewController presentViewController:alert animated:YES completion:nil];
    objc_setAssociatedObject(alert, @"window", window, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

void LCShowAppNotFoundAlert(NSString* bundleId) {
    LCShowAlert([@"lc.guestTweak.error.bundleNotFound %@" localizeWithFormat: bundleId]);
}

void openUniversalLink(NSString* decodedUrl) {
    NSURL* urlToOpen = [NSURL URLWithString: decodedUrl];
    if(![urlToOpen.scheme isEqualToString:@"https"] && ![urlToOpen.scheme isEqualToString:@"http"]) {
        NSData *data = [decodedUrl dataUsingEncoding:NSUTF8StringEncoding];
        NSString *encodedUrl = [data base64EncodedStringWithOptions:0];
        
        NSString* finalUrl = [NSString stringWithFormat:@"%@://open-url?url=%@", NSUserDefaults.lcAppUrlScheme, encodedUrl];
        NSURL* url = [NSURL URLWithString: finalUrl];
        
        [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:nil];
        return;
    }
    
    UIActivityContinuationManager* uacm = [[UIApplication sharedApplication] _getActivityContinuationManager];
    NSUserActivity* activity = [[NSUserActivity alloc] initWithActivityType:NSUserActivityTypeBrowsingWeb];
    activity.webpageURL = urlToOpen;
    NSDictionary* dict = @{
        @"UIApplicationLaunchOptionsUserActivityKey": activity,
        @"UICanvasConnectionOptionsUserActivityKey": activity,
        @"UIApplicationLaunchOptionsUserActivityIdentifierKey": NSUUID.UUID.UUIDString,
        @"UINSUserActivitySourceApplicationKey": @"com.apple.mobilesafari",
        @"UIApplicationLaunchOptionsUserActivityTypeKey": NSUserActivityTypeBrowsingWeb,
        @"_UISceneConnectionOptionsUserActivityTypeKey": NSUserActivityTypeBrowsingWeb,
        @"_UISceneConnectionOptionsUserActivityKey": activity,
        @"UICanvasConnectionOptionsUserActivityTypeKey": NSUserActivityTypeBrowsingWeb
    };
    
    [uacm handleActivityContinuation:dict isSuspended:nil];
}

void LCOpenWebPage(NSString* webPageUrlString, NSString* originalUrl) {
    if ([NSUserDefaults.lcUserDefaults boolForKey:@"LCOpenWebPageWithoutAsking"]) {
        openUniversalLink(webPageUrlString);
        return;
    }
    
    NSURLComponents* newUrlComp = [NSURLComponents componentsWithString:originalUrl];
    __block BOOL anotherLCLaunched = false;
    forEachInstalledNotCurrentLC(YES, ^(NSString * scheme, BOOL* isBreak) {
        newUrlComp.scheme = scheme;
        [UIApplication.sharedApplication openURL:newUrlComp.URL options:@{} completionHandler:nil];
        *isBreak = YES;
        anotherLCLaunched = YES;
        return;
    });
    if(anotherLCLaunched) {
        return;
    }
    
    NSString *message = @"lc.guestTweak.openWebPageTip".loc;
    UIWindow *window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"LiveContainer" message:message preferredStyle:UIAlertControllerStyleAlert];
    UIAlertAction* okAction = [UIAlertAction actionWithTitle:@"lc.common.ok".loc style:UIAlertActionStyleDefault handler:^(UIAlertAction * action) {
        [NSClassFromString(@"LCSharedUtils") setWebPageUrlForNextLaunch:webPageUrlString];
        [NSClassFromString(@"LCSharedUtils") launchToGuestAppWithClassicMode:0];
    }];
    [alert addAction:okAction];
    UIAlertAction* openNowAction = [UIAlertAction actionWithTitle:@"lc.guestTweak.openInCurrentApp".loc style:UIAlertActionStyleDefault handler:^(UIAlertAction * action) {
        openUniversalLink(webPageUrlString);
        window.windowScene = nil;
    }];

    forEachInstalledNotCurrentLC(NO, ^(NSString * scheme, BOOL* isBreak) {
        UIAlertAction* openlc2Action = [UIAlertAction actionWithTitle:[@"lc.guestTweak.openInLc %@" localizeWithFormat:scheme] style:UIAlertActionStyleDefault handler:^(UIAlertAction * action) {
            newUrlComp.scheme = scheme;
            [UIApplication.sharedApplication openURL:newUrlComp.URL options:@{} completionHandler:nil];
            window.windowScene = nil;
        }];
        [alert addAction:openlc2Action];
    });
    
    [alert addAction:openNowAction];
    UIAlertAction* cancelAction = [UIAlertAction actionWithTitle:@"lc.common.cancel".loc style:UIAlertActionStyleCancel handler:^(UIAlertAction * action) {
        window.windowScene = nil;
    }];
    [alert addAction:cancelAction];
    window.rootViewController = [UIViewController new];
    window.windowLevel = UIApplication.sharedApplication.windows.lastObject.windowLevel + 1;
    window.windowScene = (id)UIApplication.sharedApplication.connectedScenes.anyObject;
    [window makeKeyAndVisible];
    [window.rootViewController presentViewController:alert animated:YES completion:nil];
    objc_setAssociatedObject(alert, @"window", window, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    

}

void LCOpenSideStoreURL(NSURL* sidestoreUrl) {
    if ([NSUserDefaults.lcUserDefaults boolForKey:@"LCSwitchAppWithoutAsking"]) {
        [NSUserDefaults.lcUserDefaults setObject:sidestoreUrl.absoluteString forKey:@"launchAppUrlScheme"];
        [NSUserDefaults.lcUserDefaults setObject:@"builtinSideStore" forKey:@"selected"];
        [NSClassFromString(@"LCSharedUtils") launchToGuestAppWithClassicMode:0];
    }
    NSString *message = [@"lc.guestTweak.appSwitchTip %@" localizeWithFormat:@"SideStore"];
    UIWindow *window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"LiveContainer" message:message preferredStyle:UIAlertControllerStyleAlert];
    UIAlertAction* okAction = [UIAlertAction actionWithTitle:@"lc.common.ok".loc style:UIAlertActionStyleDefault handler:^(UIAlertAction * action) {
        [NSUserDefaults.lcUserDefaults setObject:sidestoreUrl.absoluteString forKey:@"launchAppUrlScheme"];
        [NSUserDefaults.lcUserDefaults setObject:@"builtinSideStore" forKey:@"selected"];
        [NSClassFromString(@"LCSharedUtils") launchToGuestAppWithClassicMode:0];
    }];
    [alert addAction:okAction];
    
    UIAlertAction* cancelAction = [UIAlertAction actionWithTitle:@"lc.common.cancel".loc style:UIAlertActionStyleCancel handler:^(UIAlertAction * action) {
        window.windowScene = nil;
    }];
    [alert addAction:cancelAction];
    window.rootViewController = [UIViewController new];
    window.windowLevel = UIApplication.sharedApplication.windows.lastObject.windowLevel + 1;
    window.windowScene = (id)UIApplication.sharedApplication.connectedScenes.anyObject;
    [window makeKeyAndVisible];
    [window.rootViewController presentViewController:alert animated:YES completion:nil];
    objc_setAssociatedObject(alert, @"window", window, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    
}

void authenticateUser(void (^completion)(BOOL success, NSError *error)) {
    LAContext *context = [[LAContext alloc] init];
    NSError *error = nil;

    if ([context canEvaluatePolicy:LAPolicyDeviceOwnerAuthentication error:&error]) {
        NSString *reason = @"lc.utils.requireAuthentication".loc;

        // Evaluate the policy for both biometric and passcode authentication
        [context evaluatePolicy:LAPolicyDeviceOwnerAuthentication
                localizedReason:reason
                          reply:^(BOOL success, NSError * _Nullable evaluationError) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (success) {
                    completion(YES, nil);
                } else {
                    completion(NO, evaluationError);
                }
            });
        }];
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            if([error code] == LAErrorPasscodeNotSet) {
                completion(YES, nil);
            } else {
                completion(NO, error);
            }
        });
    }
}

void handleLiveContainerLaunch(NSString* bundleName, NSString* containerFolderName, NSURL* url) {
    // check if there are other LCs is running this app
        NSString* runningLC = [NSClassFromString(@"LCSharedUtils") getContainerUsingLCSchemeWithFolderName:containerFolderName];
        // the app is running in an lc, that lc is not me, also is not my avatar
        if(runningLC) {
            if([runningLC hasSuffix:@"liveprocess"]) {
                runningLC = runningLC.stringByDeletingPathExtension;
            }
            NSString* urlStr = [NSString stringWithFormat:@"%@://livecontainer-launch?bundle-name=%@&container-folder-name=%@", runningLC, bundleName, containerFolderName];
            [UIApplication.sharedApplication openURL:[NSURL URLWithString:urlStr] options:@{} completionHandler:nil];
            return;
        }
        
        bool isSharedApp = false;
        NSBundle* bundle = [NSClassFromString(@"LCSharedUtils") findBundleWithBundleId: bundleName isSharedAppOut:&isSharedApp];
        NSDictionary* lcAppInfo;
        if(bundle) {
            lcAppInfo = [NSDictionary dictionaryWithContentsOfURL:[bundle URLForResource:@"LCAppInfo" withExtension:@"plist"]];
        }
        
        if(!bundle || ([lcAppInfo[@"isHidden"] boolValue] && [NSUserDefaults.lcSharedDefaults boolForKey:@"LCStrictHiding"])) {
            LCShowAppNotFoundAlert(bundleName);
        } else if ([lcAppInfo[@"isLocked"] boolValue]) {
            // need authentication
            authenticateUser(^(BOOL success, NSError *error) {
                if (success) {
                    LCShowSwitchAppConfirmation(url, bundleName, isSharedApp);
                } else {
                    if ([error.domain isEqualToString:LAErrorDomain]) {
                        if (error.code != LAErrorUserCancel) {
                            NSLog(@"[LC] Authentication Error: %@", error.localizedDescription);
                        }
                    } else {
                        NSLog(@"[LC] Authentication Error: %@", error.localizedDescription);
                    }
                }
            });
        } else {
            LCShowSwitchAppConfirmation(url, bundleName, isSharedApp);
        }
    
}

BOOL shouldRedirectOpenURLToHost(NSURL* url) {
    NSUserDefaults *ud = NSUserDefaults.lcSharedDefaults;
    return NSUserDefaults.isLiveProcess &&
    [ud boolForKey:@"LCRedirectURLToHost"] &&
    [[ud arrayForKey:@"LCGuestURLSchemes"] containsObject:url.scheme];
}
BOOL canAppOpenItself(NSURL* url) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSDictionary *infoDictionary = [[NSBundle mainBundle] infoDictionary];
        NSArray *urlTypes = [infoDictionary objectForKey:@"CFBundleURLTypes"];
        LCSupportedUrlSchemes = [[NSMutableArray alloc] init];
        for (NSDictionary *urlType in urlTypes) {
            NSArray *schemes = [urlType objectForKey:@"CFBundleURLSchemes"];
            for(NSString* scheme in schemes) {
                [LCSupportedUrlSchemes addObject:[scheme lowercaseString]];
            }
        }
    });
    return [LCSupportedUrlSchemes containsObject:[url.scheme lowercaseString]];
}

typedef NS_ENUM(NSInteger, LCControlAppURLHandling) {
    LCControlAppURLHandlingPassThrough,
    LCControlAppURLHandlingReplaceURL,
    LCControlAppURLHandlingStop,
};

static NSString* LCDecodedURLStringFromControlURL(NSURL *url) {
    NSURLComponents* lcUrl = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    NSString* realUrlEncoded = nil;
    for(NSURLQueryItem *queryItem in lcUrl.queryItems) {
        if([queryItem.name isEqualToString:@"url"]) {
            realUrlEncoded = queryItem.value;
            break;
        }
    }
    if(!realUrlEncoded) {
        realUrlEncoded = lcUrl.queryItems.firstObject.value;
    }
    if(!realUrlEncoded) {
        return nil;
    }
    NSData *decodedData = [[NSData alloc] initWithBase64EncodedString:realUrlEncoded options:0];
    if(!decodedData) {
        return nil;
    }
    return [[NSString alloc] initWithData:decodedData encoding:NSUTF8StringEncoding];
}

static void resolveLaunchExtensionFileBookmark(void) {
    NSData* bookmarkData = [NSUserDefaults.lcSharedDefaults dataForKey:@"LCLaunchExtensionFileBookmark"];
    if(!bookmarkData) {
        return;
    }
    BOOL isStale = NO;
    NSError* error = nil;
    NSURL* resolvedURL = [NSURL URLByResolvingBookmarkData:bookmarkData
                                                   options:(1UL << 10)
                                             relativeToURL:nil
                                       bookmarkDataIsStale:&isStale
                                                     error:&error];
    if(!resolvedURL) {
        NSLog(@"[LC] Failed to resolve shared file bookmark: %@", error.localizedDescription);
    }
    [NSUserDefaults.lcSharedDefaults removeObjectForKey:@"LCLaunchExtensionFileBookmark"];
    
}

static LCControlAppURLHandling LCHandleControlAppURL(NSURL *url, NSString** modifiedURLStr) {
    if(!url || url.isFileURL) {
        return LCControlAppURLHandlingPassThrough;
    }

    // pass through sidestore urls
    if(NSUserDefaults.isSideStore && ![url.scheme isEqualToString:@"livecontainer"]) {
        return LCControlAppURLHandlingPassThrough;
    }

    if([url.scheme isEqualToString:@"sidestore"]) {
        LCOpenSideStoreURL(url);
        return LCControlAppURLHandlingStop;
    }

    NSString *lcScheme = NSUserDefaults.lcAppUrlScheme;
    // pass through any url that should not be handled by current lc
    if(![url.scheme isEqualToString:lcScheme]) {
        return LCControlAppURLHandlingPassThrough;
    }
    NSString* urlHost = url.host;
    
    if([urlHost isEqualToString:@"livecontainer-relaunch"]) {
        return LCControlAppURLHandlingStop;
    }
    
    if([urlHost isEqualToString:@"livecontainer-launch"]) {
        // If it's not current app, then switch, otherwise check if we need to open the url
        NSString* bundleName = nil;
        NSString* openUrl = nil;
        NSString* containerFolderName = nil;
        NSURLComponents* components = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
        for (NSURLQueryItem* queryItem in components.queryItems) {
            if ([queryItem.name isEqualToString:@"bundle-name"]) {
                bundleName = queryItem.value;
            } else if ([queryItem.name isEqualToString:@"open-url"]) {
                NSData *decodedData = [[NSData alloc] initWithBase64EncodedString:queryItem.value options:0];
                openUrl = [[NSString alloc] initWithData:decodedData encoding:NSUTF8StringEncoding];
            } else if ([queryItem.name isEqualToString:@"container-folder-name"]) {
                containerFolderName = queryItem.value;
            }
        }
        
        // launch to LiveContainerUI
        if([bundleName isEqualToString:@"ui"]) {
            LCShowSwitchAppConfirmation(url, @"LiveContainer", false);
            return LCControlAppURLHandlingStop;
        }
        
        NSString* containerId = [NSString stringWithUTF8String:getenv("HOME")].lastPathComponent;
        if(!containerFolderName) {
            containerFolderName = findDefaultContainerWithBundleId(bundleName);
        }
        // current bundlename and container folder name matches OR sidestore is running and we are launching builtinSideStore
        if (([bundleName isEqualToString:NSBundle.mainBundle.bundlePath.lastPathComponent] && [containerId isEqualToString:containerFolderName]) ||
            (NSUserDefaults.isSideStore && [bundleName isEqualToString:@"builtinSideStore"])) {
            if(openUrl) {
                if([openUrl hasPrefix:@"file:"]) {
                    resolveLaunchExtensionFileBookmark();
                    *modifiedURLStr = openUrl;
                    return LCControlAppURLHandlingReplaceURL;
                } else {
                    openUniversalLink(openUrl);
                }
            }
        } else {
            if([bundleName isEqualToString:@"builtinSideStore"]) {
                LCShowSwitchAppConfirmation(url, @"SideStore", NO);
                return LCControlAppURLHandlingStop;
            }
            handleLiveContainerLaunch(bundleName, containerFolderName, url);
        }
        
        return LCControlAppURLHandlingStop;
    }

    if([urlHost isEqualToString:@"open-web-page"]) {
        NSString *decodedUrl = LCDecodedURLStringFromControlURL(url);
        if(decodedUrl) {
            LCOpenWebPage(decodedUrl, url.absoluteString);
        }
        return LCControlAppURLHandlingStop;
    }

    if([urlHost isEqualToString:@"open-url"]) {
        NSString *decodedUrl = LCDecodedURLStringFromControlURL(url);
        if(!decodedUrl) {
            return LCControlAppURLHandlingStop;
        }
        // it's a Universal link, let's call -[UIActivityContinuationManager handleActivityContinuation:isSuspended:]
        if([decodedUrl hasPrefix:@"https"]) {
            openUniversalLink(decodedUrl);
            return LCControlAppURLHandlingStop;
        }
        *modifiedURLStr = decodedUrl;
        return LCControlAppURLHandlingReplaceURL;
    }

    if([urlHost isEqualToString:@"install"]) {
        LCShowAlert(@"lc.guestTweak.restartToInstall".loc);
        return LCControlAppURLHandlingStop;
    }

    return LCControlAppURLHandlingStop;
}

// Handler for AppDelegate
@implementation UIApplication(LiveContainerHook)
- (void)hook_sendEvent:(UIEvent *)event {
    [self hook_sendEvent:event];
    if (event.type != UIEventTypeTouches) {
        return;
    }
    for (UITouch *touch in event.allTouches) {
        if (touch.phase == UITouchPhaseBegan) {
            LCPostWindowTouched();
            return;
        }
    }
}

- (void)hook__applicationOpenURLAction:(id)action payload:(NSDictionary *)payload origin:(id)origin {
    NSURL *url = [NSURL URLWithString:payload[UIApplicationLaunchOptionsURLKey]];
    NSString* replacementURLString = nil;
    LCControlAppURLHandling decision = LCHandleControlAppURL(url, &replacementURLString);
    if(decision == LCControlAppURLHandlingStop) {
        return;
    }
    if(decision == LCControlAppURLHandlingReplaceURL) {
        NSMutableDictionary* newPayload = [payload mutableCopy];
        newPayload[UIApplicationLaunchOptionsURLKey] = replacementURLString;
        [self hook__applicationOpenURLAction:action payload:newPayload origin:origin];
        return;
    }
    [self hook__applicationOpenURLAction:action payload:payload origin:origin];
}

- (void)hook__connectUISceneFromFBSScene:(id)scene transitionContext:(UIApplicationSceneTransitionContext*)context {
#if !TARGET_OS_MACCATALYST
    NSString* decodedUrlStr = launchURLProcessed ? nil : NSUserDefaults.lcLaunchURL;
    launchURLProcessed = YES;
    NSString* urlStr;
        
    if(!decodedUrlStr && context.payload && (urlStr = context.payload[UIApplicationLaunchOptionsURLKey])) {
        do {
            if([urlStr hasPrefix:[NSString stringWithFormat: @"%@://open-url", NSUserDefaults.lcAppUrlScheme]]) {
                NSURLComponents* lcUrl = [NSURLComponents componentsWithString:urlStr];
                NSString* realUrlEncoded = lcUrl.queryItems[0].value;
                if(!realUrlEncoded) break;
                // Convert the base64 encoded url into String
                NSData *decodedData = [[NSData alloc] initWithBase64EncodedString:realUrlEncoded options:0];
                decodedUrlStr = [[NSString alloc] initWithData:decodedData encoding:NSUTF8StringEncoding];
            } else if([urlStr hasPrefix:NSUserDefaults.lcAppUrlScheme]) {
                context.payload = nil;
                context.actions = nil;
            }
        } while (0);
    }
    
    do {
        if(!decodedUrlStr) break;
        NSURL* decodedUrl = [NSURL URLWithString:decodedUrlStr];
        if(decodedUrl.isFileURL) {
            resolveLaunchExtensionFileBookmark();
        }
        
        NSMutableDictionary* newDict = [context.payload mutableCopy];
        if(!newDict) newDict = [NSMutableDictionary new];
        newDict[UIApplicationLaunchOptionsURLKey] = decodedUrlStr;
        context.payload = newDict;
        
        
        UIOpenURLAction *urlAction = nil;
        for (id obj in context.actions.allObjects) {
            if ([obj isKindOfClass:UIOpenURLAction.class]) {
                urlAction = obj;
                break;
            }
        }
        
        NSMutableSet *newActions = context.actions.mutableCopy;
        if(newActions && urlAction) {
            [newActions removeObject:urlAction];
        }
        if(!newActions) newActions = [NSMutableSet new];
        
        UIOpenURLAction *newUrlAction = [[UIOpenURLAction alloc] initWithURL:decodedUrl];
        [newActions addObject:newUrlAction];
        context.actions = newActions;
        
    } while(0);
    
#endif
    [self hook__connectUISceneFromFBSScene:scene transitionContext:context];
}

-(BOOL)hook__handleDelegateCallbacksWithOptions:(id)arg1 isSuspended:(BOOL)arg2 restoreState:(BOOL)arg3 {
    BOOL ans = [self hook__handleDelegateCallbacksWithOptions:arg1 isSuspended:arg2 restoreState:arg3];
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
//        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            LSApplicationWorkspace* workspace = [objc_lookUpClass("LSApplicationWorkspace") defaultWorkspace];
            [workspace openApplicationWithBundleID:@"com.apple.springboard"];
            [workspace openApplicationWithBundleID:NSUserDefaults.lcMainBundle.bundleIdentifier];
        });

    });


    return ans;
}

- (void)hook_openURL:(NSURL *)url options:(NSDictionary<NSString *,id> *)options completionHandler:(void (^)(_Bool))completion {
    if(NSUserDefaults.isSideStore && ![url.scheme isEqualToString:@"livecontainer"]) {
        [self hook_openURL:url options:options completionHandler:completion];
        return;
    }
    
    BOOL openSelf = canAppOpenItself(url);
    BOOL redirectToHost = shouldRedirectOpenURLToHost(url);;
    if(openSelf || redirectToHost) {
        NSString* schemeToUse = openSelf ? NSUserDefaults.lcAppUrlScheme : @"livecontainer";
        NSData *data = [url.absoluteString dataUsingEncoding:NSUTF8StringEncoding];
        NSString *encodedUrl = [data base64EncodedStringWithOptions:0];
        NSString* finalUrlStr = [NSString stringWithFormat:@"%@://open-url?url=%@", schemeToUse, encodedUrl];
        NSURL* finalUrl = [NSURL URLWithString:finalUrlStr];
        [self hook_openURL:finalUrl options:options completionHandler:completion];
    } else {
        [self hook_openURL:url options:options completionHandler:completion];
    }
}
- (BOOL)hook_canOpenURL:(NSURL *) url {
    return canAppOpenItself(url) || shouldRedirectOpenURLToHost(url) || [self hook_canOpenURL:url];
}

- (void)hook_setDelegate:(id<UIApplicationDelegate>)delegate {
    if(![delegate respondsToSelector:@selector(application:configurationForConnectingSceneSession:options:)]) {
        // Fix old apps black screen when UIApplicationSupportsMultipleScenes is YES
        swizzle(UIWindow.class, @selector(makeKeyAndVisible), @selector(hook_makeKeyAndVisible));
        swizzle(UIWindow.class, @selector(makeKeyWindow), @selector(hook_makeKeyWindow));
        swizzle(UIWindow.class, @selector(setHidden:), @selector(hook_setHidden:));
        // Fix apps that do not support UISceneDelegate getting 0 status bar frame
        swizzle(UIApplication.class, @selector(statusBarFrame), @selector(hook_statusBarFrame));
    }
    [self hook_setDelegate:delegate];
}

+ (BOOL)_wantsApplicationBehaviorAsExtension {
    // Fix LiveProcess: Make _UIApplicationWantsExtensionBehavior return NO so delegate code runs in the run loop
    return YES;
}

- (CGRect)hook_statusBarFrame {
    UIStatusBarManager* manager = [(UIWindowScene*)(UIApplication.sharedApplication.connectedScenes.anyObject) statusBarManager];
    if(manager) {
        return manager.statusBarFrame;
    } else {
        return [self hook_statusBarFrame];
    }
}

@end

// Handler for SceneDelegate
@implementation UIScene(LiveContainerHook)
- (void)hook_scene:(id)scene didReceiveActions:(NSSet *)actions fromTransitionContext:(id)context {
    UIOpenURLAction *urlAction = nil;
    for (id obj in actions.allObjects) {
        if ([obj isKindOfClass:UIOpenURLAction.class]) {
            urlAction = obj;
            break;
        }
    }

    if(!urlAction) {
        [self hook_scene:scene didReceiveActions:actions fromTransitionContext:context];
        return;
    }
    NSString* replacementURLString = nil;
    LCControlAppURLHandling decision = LCHandleControlAppURL(urlAction.url, &replacementURLString);
    if(decision == LCControlAppURLHandlingStop) {
        return;
    }
    if(decision == LCControlAppURLHandlingReplaceURL) {
        NSURL* finalURL = [NSURL URLWithString:replacementURLString];
        if(!finalURL) {
            return;
        }
        NSMutableSet *newActions = actions.mutableCopy;
        [newActions removeObject:urlAction];
        UIOpenURLAction *newUrlAction = [[UIOpenURLAction alloc] initWithURL:finalURL];
        [newActions addObject:newUrlAction];
        [self hook_scene:scene didReceiveActions:newActions fromTransitionContext:context];
        return;
    }
    [self hook_scene:scene didReceiveActions:actions fromTransitionContext:context];
}

- (void)hook_openURL:(NSURL *)url options:(UISceneOpenExternalURLOptions *)options completionHandler:(void (^)(BOOL success))completion {
    BOOL openSelf = canAppOpenItself(url);
    BOOL redirectToHost = shouldRedirectOpenURLToHost(url);
    if(openSelf || redirectToHost) {
        NSString* schemeToUse = openSelf ? NSUserDefaults.lcAppUrlScheme : @"livecontainer";
        NSData *data = [url.absoluteString dataUsingEncoding:NSUTF8StringEncoding];
        NSString *encodedUrl = [data base64EncodedStringWithOptions:0];
        NSString* finalUrlStr = [NSString stringWithFormat:@"%@://open-url?url=%@", schemeToUse, encodedUrl];
        NSURL* finalUrl = [NSURL URLWithString:finalUrlStr];
        [self hook_openURL:finalUrl options:options completionHandler:completion];
    } else {
        [self hook_openURL:url options:options completionHandler:completion];
    }
}
@end

static void LCPostGuestOrientation(BOOL landscape) {
    const char *home = getenv("HOME");
    NSString *folder = home ? @(home).lastPathComponent : @"";
    NSString *name = [NSString stringWithFormat:@"%s%@.%@", LC_GUEST_ORIENTATION_NOTIFICATION_PREFIX, folder, landscape ? @"landscape" : @"portrait"];
    notify_post(name.UTF8String);
}

@implementation UIApplication(LiveContainerOrientationHook)
- (void)hook_setStatusBarOrientation:(UIInterfaceOrientation)orientation animated:(BOOL)animated {
    if (UIInterfaceOrientationIsLandscape(orientation)) LCPostGuestOrientation(YES);
    else if (orientation == UIInterfaceOrientationPortrait) LCPostGuestOrientation(NO);
    [self hook_setStatusBarOrientation:orientation animated:animated];
}
@end

@implementation UIWindowScene(LiveContainerHook)
- (void)hook_requestGeometryUpdateWithPreferences:(UIWindowSceneGeometryPreferences *)preferences errorHandler:(void (^)(NSError *))errorHandler {
    if (@available(iOS 16.0, *)) {
        if ([preferences isKindOfClass:UIWindowSceneGeometryPreferencesIOS.class]) {
            UIInterfaceOrientationMask mask = ((UIWindowSceneGeometryPreferencesIOS *)preferences).interfaceOrientations;
            BOOL landscapeOnly = (mask & UIInterfaceOrientationMaskLandscape) && !(mask & UIInterfaceOrientationMaskPortrait);
            LCPostGuestOrientation(landscapeOnly);
        }
    }
    [self hook_requestGeometryUpdateWithPreferences:preferences errorHandler:errorHandler];
}
@end

@implementation FBSSceneParameters(LiveContainerHook)
- (instancetype)hook_initWithXPCDictionary:(NSDictionary*)dict {

    FBSSceneParameters* ans = [self hook_initWithXPCDictionary:dict];
    UIMutableApplicationSceneSettings* settings = [ans.settings mutableCopy];
    UIMutableApplicationSceneClientSettings* clientSettings = [ans.clientSettings mutableCopy];
    [settings setInterfaceOrientation:LCOrientationLock];
    [clientSettings setInterfaceOrientation:LCOrientationLock];
    ans.settings = settings;
    ans.clientSettings = clientSettings;
    return ans;
}
@end



@implementation UIViewController(LiveContainerHook)

- (UIInterfaceOrientationMask)hook___supportedInterfaceOrientations {
    if(LCOrientationLock == UIInterfaceOrientationLandscapeRight) {
        return UIInterfaceOrientationMaskLandscape;
    } else {
        return UIInterfaceOrientationMaskPortrait;
    }

}

- (BOOL)hook_shouldAutorotateToInterfaceOrientation:(NSInteger)orientation {
    return YES;
}

@end

@implementation UIWindow(hook)
- (void)hook_setAutorotates:(BOOL)autorotates forceUpdateInterfaceOrientation:(BOOL)force {
    [self hook_setAutorotates:YES forceUpdateInterfaceOrientation:YES];
}

- (void)hook_makeKeyAndVisible {
    [self updateWindowScene];
    [self hook_makeKeyAndVisible];
}
- (void)hook_makeKeyWindow {
    [self updateWindowScene];
    [self hook_makeKeyWindow];
}
- (void)hook_resignKeyWindow {
    [self updateWindowScene];
    [self hook_resignKeyWindow];
}
- (void)hook_setHidden:(BOOL)hidden {
    [self updateWindowScene];
    [self hook_setHidden:hidden];
}
- (void)updateWindowScene {
    for(UIWindowScene *windowScene in UIApplication.sharedApplication.connectedScenes) {
        if(!self.windowScene && self.screen == windowScene.screen) {
            self.windowScene = windowScene;
            break;
        }
    }
}
@end
