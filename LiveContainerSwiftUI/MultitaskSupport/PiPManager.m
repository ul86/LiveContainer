//
//  PiPManager.m
//  LiveContainer
//
//  Created by s s on 2025/6/3.
//
//  Composite PiP (direction 4, option 1): when the app starting PiP is one
//  half of a two-app split screen, both guests' content views are composed
//  into one canvas at their split positions, so the single system PiP
//  window shows both apps at once. The system window still takes no
//  touches; this only widens what can be watched. With no split partner
//  the original single-app path runs unchanged.
//
#include "PiPManager.h"
#include "AppSceneViewController.h"
#include "DecoratedAppSceneViewController.h"
#include "LCWindowSnapManager.h"
#include "LCCompositeFloatManager.h"
#include "../../LiveContainer/utils.h"

API_AVAILABLE(ios(16.0))
@interface PiPManager()
@property(nonatomic, strong) UIView *pipVideoCallContentView;
@property(nonatomic, strong) AVPictureInPictureVideoCallViewController *pipVideoCallViewController;
@property(nonatomic, strong) AVPictureInPictureController *pipController;
/// The guest PiP was started from; the split partner, when there is one,
/// rides along in `displayingVCs`.
@property(nonatomic) AppSceneViewController* displayingVC;
/// Every guest shown in the PiP window: one normally, both split halves
/// for composite PiP. Order matches the split (first half, second half).
@property(nonatomic, strong) NSArray<AppSceneViewController*> *displayingVCs;
/// Where each guest's content sits inside the composite canvas, keyed by
/// the guest's pointer. Empty on the single-app path.
@property(nonatomic, strong) NSDictionary<NSValue*, NSValue*> *compositeFrames;
@property(nonatomic) CGSize compositeSize;
@property(nonatomic) BOOL audioSessionActivated;
/// Composite only: both halves were already put back at their split
/// positions in willStop, so didStop only clears state.
@property(nonatomic) BOOL compositeGuestsRestoredEarly;
@end


@implementation PiPManager
API_AVAILABLE(ios(16.0))
static PiPManager* sharedInstance = nil;

+ (instancetype)shared {
    if(!sharedInstance)
        sharedInstance = [[self alloc] init];
    return sharedInstance;
}

- (DecoratedAppSceneViewController *)displayingDecoratedVC {
    return (id)self.displayingVC.delegate;
}

- (BOOL)isComposite {
    return self.displayingVCs.count > 1;
}

- (BOOL)isPiP {
    return self.pipController.isPictureInPictureActive;
}

- (BOOL)isPiPWithVC:(AppSceneViewController*)vc {
    return self.pipController.isPictureInPictureActive && [self.displayingVCs containsObject:vc];
}

- (BOOL)isPiPWithDecoratedVC:(UIViewController*)vc {
    if (!self.pipController.isPictureInPictureActive) return NO;
    for (AppSceneViewController *guest in self.displayingVCs) {
        if ((UIViewController *)guest.delegate == vc) return YES;
    }
    return NO;
}

/// The guests to show for `vc`: itself plus its split partner when the
/// two share a split screen, in split order. The partner is found through
/// the snap manager, which owns the halves; PiPManager only reads it.
- (NSArray<AppSceneViewController*> *)guestsForPiPWithVC:(AppSceneViewController*)vc {
    DecoratedAppSceneViewController *window = (id)vc.delegate;
    DecoratedAppSceneViewController *partner = [LCWindowSnapManager.shared splitPartnerForWindow:window];
    if (!partner || !partner.appSceneVC || !partner.appSceneVC.contentView || partner.view.hidden) {
        return @[vc];
    }
    // First half first, whichever half PiP was started from.
    if (window.snapSlot == LCWindowSnapSlotSecond) {
        return @[partner.appSceneVC, vc];
    }
    return @[vc, partner.appSceneVC];
}

- (void)startPiPWithVC:(AppSceneViewController*)vc {
    // System PiP composes from the split halves; restore the float
    // first so the canvas gets them at their split positions.
    if (LCCompositeFloatManager.shared.isFloating) {
        [LCCompositeFloatManager.shared restoreFloatAnimated:NO];
    }
    // PiP needs the playback audio session, and activating it stops other apps' audio,
    // so it is set up when PiP first starts rather than when PiPManager.shared is first used
    if(!self.audioSessionActivated) {
        self.audioSessionActivated = YES;
        NSError* error = nil;
        [[AVAudioSession sharedInstance] setCategory:AVAudioSessionCategoryPlayback error:&error];
        [[AVAudioSession sharedInstance] setActive:YES withOptions:1 error:&error];
    }
    [self.pipController stopPictureInPicture];
    if(self.displayingVC) {
        for (AppSceneViewController *guest in self.displayingVCs) {
            [(DecoratedAppSceneViewController *)guest.delegate unminimizeWindowPiP];
        }
        [self pictureInPictureControllerDidStopPictureInPicture:self.pipController];
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)([self.pipController isPictureInPictureActive] * 0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        self.displayingVC = vc;
        self.compositeGuestsRestoredEarly = NO;
        self.displayingVCs = [self guestsForPiPWithVC:vc];
        self.pipVideoCallViewController = [AVPictureInPictureVideoCallViewController new];
        if (self.isComposite) {
            [self prepareCompositeCanvas];
        } else {
            self.compositeFrames = nil;
            self.pipVideoCallViewController.preferredContentSize = vc.view.bounds.size;
            if(vc.usesHostingControllerAPI) {
                self.pipVideoCallContentView = [[UIView alloc] initWithFrame:self.pipVideoCallViewController.view.bounds];
                self.pipVideoCallContentView.layer.anchorPoint = CGPointMake(0, 0);
                self.pipVideoCallContentView.layer.position = CGPointMake(0, 0);
                [self.pipVideoCallViewController.view addSubview:self.pipVideoCallContentView];
            } else {
                self.pipVideoCallContentView = vc.contentView;
            }
        }
        AVPictureInPictureControllerContentSource* contentSource =  [[AVPictureInPictureControllerContentSource alloc] initWithActiveVideoCallSourceView:vc.view contentViewController:self.pipVideoCallViewController];
        self.pipController = [[AVPictureInPictureController alloc] initWithContentSource:contentSource];
        self.pipController.canStartPictureInPictureAutomaticallyFromInline = YES;
        self.pipController.delegate = self;
        [self.pipController setValue:@1 forKey:@"controlsStyle"];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self.pipController startPictureInPicture];
        });
    });

}

/// Lays the two split guests out on one canvas at the positions they hold
/// on screen, so the PiP window looks like the split screen shrunk down.
/// Guest content views move onto the canvas in willStart, like the
/// single-app path moves its one content view.
- (void)prepareCompositeCanvas {
    CGRect unionFrame = CGRectNull;
    for (AppSceneViewController *guest in self.displayingVCs) {
        DecoratedAppSceneViewController *window = (id)guest.delegate;
        unionFrame = CGRectUnion(unionFrame, window.view.frame);
    }
    NSMutableDictionary<NSValue*, NSValue*> *frames = [NSMutableDictionary dictionary];
    for (AppSceneViewController *guest in self.displayingVCs) {
        DecoratedAppSceneViewController *window = (id)guest.delegate;
        CGRect frame = CGRectOffset(window.view.frame, -unionFrame.origin.x, -unionFrame.origin.y);
        frames[[NSValue valueWithPointer:(__bridge void *)guest]] = [NSValue valueWithCGRect:frame];
    }
    self.compositeFrames = frames;
    self.compositeSize = unionFrame.size;
    self.pipVideoCallViewController.preferredContentSize = unionFrame.size;
    self.pipVideoCallContentView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, unionFrame.size.width, unionFrame.size.height)];
    self.pipVideoCallContentView.backgroundColor = UIColor.blackColor;
    self.pipVideoCallContentView.layer.anchorPoint = CGPointMake(0, 0);
    self.pipVideoCallContentView.layer.position = CGPointMake(0, 0);
    [self.pipVideoCallViewController.view addSubview:self.pipVideoCallContentView];
}

- (void)stopPiP {
    [self.pipController stopPictureInPicture];
}

// PIP delegate
- (void)pictureInPictureControllerWillStartPictureInPicture:(AVPictureInPictureController *)pictureInPictureController {
    if (pictureInPictureController != self.pipController) return;
    if (self.isComposite) {
        // Hiding both halves would normally dissolve the split screen;
        // hold it together until PiP stops and both windows return.
        LCWindowSnapManager.shared.compositePiPActive = YES;
        for (AppSceneViewController *guest in self.displayingVCs) {
            [(DecoratedAppSceneViewController *)guest.delegate minimizeWindowPiP];
            CGRect frame = [self.compositeFrames[[NSValue valueWithPointer:(__bridge void *)guest]] CGRectValue];
            if (guest.contentView) {
                guest.contentView.frame = frame;
                [self.pipVideoCallContentView addSubview:guest.contentView];
            }
            [guest setBackgroundNotificationEnabled:false];
            guest.shouldIgnoreSceneUpdates = YES;
        }
        self.pipVideoCallViewController.preferredContentSize = self.compositeSize;
    } else {
        [self.displayingDecoratedVC minimizeWindowPiP];
        if(self.displayingVC.usesHostingControllerAPI) {
            self.pipVideoCallContentView.frame = CGRectMake(0, 0, self.displayingVC.view.bounds.size.width, self.displayingVC.view.bounds.size.height);
            self.pipVideoCallViewController.additionalSafeAreaInsets = self.displayingVC.view.safeAreaInsets;
            [self.pipVideoCallContentView addSubview:self.displayingVC.contentView];
        } else {
            self.displayingVC.contentView.frame = CGRectMake(0, 0, self.displayingVC.view.bounds.size.width, self.displayingVC.view.bounds.size.height);
        }
        self.pipVideoCallViewController.preferredContentSize = self.displayingVC.view.bounds.size;
        [self.displayingVC setBackgroundNotificationEnabled:false];
        self.displayingVC.shouldIgnoreSceneUpdates = YES;
    }
    [self.pipVideoCallViewController.view addSubview:self.pipVideoCallContentView];
    [self.pipVideoCallViewController.view.layer addObserver:self
                                forKeyPath:@"bounds"
                                   options:NSKeyValueObservingOptionNew
                                   context:NULL];
}



- (void)pictureInPictureControllerDidStartPictureInPicture:(AVPictureInPictureController *)pictureInPictureController {

}

- (void)pictureInPictureControllerWillStopPictureInPicture:(AVPictureInPictureController *)pictureInPictureController {
    if (pictureInPictureController != self.pipController) return;
    if (self.isComposite) {
        // Put both halves back now, at their final split positions, in
        // one transaction with animations off, then fade them in together.
        // Leaving the content views on the composite canvas until didStop
        // made the system restore animation stretch the canvas toward the
        // source half while the empty windows faded in underneath: the
        // halves overlapped mid-animation, black showed on the side the
        // canvas had not reached, and everything jumped on landing.
        // Keep compositePiPActive set until BOTH halves are unhidden:
        // unhiding the first half fires windowVisibilityDidChange, and
        // with the flag already cleared it sees the second half still
        // hidden and dissolves the split, leaving one app full screen
        // (2027-01-01 recording: PiP tap returned to a single app).
        // The backdrop/divider come back with the flag, right after.
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        for (AppSceneViewController *guest in self.displayingVCs) {
            guest.shouldIgnoreSceneUpdates = NO;
            DecoratedAppSceneViewController *window = (id)guest.delegate;
            if (guest.contentView) {
                [guest.view insertSubview:guest.contentView atIndex:0];
                guest.contentView.frame = guest.view.bounds;
                // Never flexible here: that mask is the native-window
                // live-resize signal, and AppSceneViewController stops
                // syncing the guest scene's frame/orientation while it
                // is set. Restoring with it left both halves stuck at
                // their old scene size, so the next split laid the
                // first app out landscape/double-width and overflowing.
                guest.contentView.autoresizingMask = UIViewAutoresizingNone;
            }
            window.view.hidden = NO;
            window.view.alpha = 0;
            [window updateVerticalConstraints];
            [window.view layoutIfNeeded];
        }
        [CATransaction commit];
        LCWindowSnapManager.shared.compositePiPActive = NO;
        self.compositeGuestsRestoredEarly = YES;
        NSArray<AppSceneViewController*> *guests = self.displayingVCs;
        [UIView animateWithDuration:0.3 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
            for (AppSceneViewController *guest in guests) {
                ((DecoratedAppSceneViewController *)guest.delegate).view.alpha = 1;
            }
        } completion:nil];
        return;
    }
    for (AppSceneViewController *guest in self.displayingVCs) {
        guest.shouldIgnoreSceneUpdates = NO;
        [(DecoratedAppSceneViewController *)guest.delegate unminimizeWindowPiP];
    }
}

/// Puts every guest back where it was before PiP: content view home,
/// window unminimized, background notifications and scene updates back
/// on, split-screen visibility rules live again. Shared by didStop and
/// failedToStart so a PiP that never started cannot strand the split
/// halves hidden on the composite canvas. Idempotent: with no guests
/// showing it does nothing, so repeat or late callbacks are harmless.
- (void)restoreGuestsAfterPiP {
    if (!self.displayingVCs.count) return;
    NSArray<AppSceneViewController*> *guests = self.displayingVCs;
    BOOL restoredEarly = self.compositeGuestsRestoredEarly;
    // Clear first: re-entrant callbacks see no guests and no-op.
    self.displayingVC = nil;
    self.displayingVCs = nil;
    self.compositeFrames = nil;
    self.compositeGuestsRestoredEarly = NO;
    // Keep compositePiPActive set while the halves unhide (see willStop):
    // clearing it first lets the first unhide dissolve the split while
    // the second half is still hidden. Cleared after the loop, before
    // the visibility sync below. No-op when willStop already restored.
    for (AppSceneViewController *guest in guests) {
        guest.shouldIgnoreSceneUpdates = NO;
        if (!restoredEarly && guest.contentView) {
            [guest.view insertSubview:guest.contentView atIndex:0];
            // Canvas frames carry split offsets; home is the guest bounds.
            guest.contentView.frame = guest.view.bounds;
            guest.contentView.autoresizingMask = UIViewAutoresizingNone; // see willStop: flexible mask disables scene frame sync
        }
        [guest setBackgroundNotificationEnabled:true];
        if (!restoredEarly) {
            [(DecoratedAppSceneViewController *)guest.delegate unminimizeWindowPiP];
        }
        // resize if needed (eg orientation differs)
        [(DecoratedAppSceneViewController *)guest.delegate updateVerticalConstraints];
    }
    LCWindowSnapManager.shared.compositePiPActive = NO;
    // guoguo-2: guest bounds during willStop can still be the pre-PiP
    // full size, leaving one half double-width/overflowing after return
    // (2027-01-02 recording). Force a frame sync once layout settles.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        for (AppSceneViewController *guest in guests) {
            if (guest.contentView) {
                guest.contentView.frame = guest.view.bounds;
                guest.contentView.autoresizingMask = UIViewAutoresizingNone;
            }
            [guest updateFrameWithSettingsBlock:nil];
        }
    });
    // Both halves are back; visibility changes mean the usual thing
    // again. Sync once so the divider catches up on anything the
    // composite suppression skipped while PiP was up.
    [LCWindowSnapManager.shared windowVisibilityDidChange];

    self.pipVideoCallContentView.transform = CGAffineTransformIdentity;
    if([NSUserDefaults.lcSharedDefaults boolForKey:@"LCAutoEndPiP"]) {
        self.pipController = nil;
        self.pipVideoCallViewController = nil;
    }
    // FIXME: HostingController path causes a tiny flicker during transition to and from PiP.
}

- (void)pictureInPictureControllerDidStopPictureInPicture:(AVPictureInPictureController *)pictureInPictureController {
    if (pictureInPictureController != self.pipController) return;
    [self restoreGuestsAfterPiP];
}

- (void)pictureInPictureController:(AVPictureInPictureController *)pictureInPictureController failedToStartPictureInPictureWithError:(NSError *)error {
    NSLog(@"%@", error.description);
    if (pictureInPictureController != self.pipController) return;
    // willStart may already have minimized both halves and moved their
    // content onto the canvas; restore exactly like a normal stop.
    [self restoreGuestsAfterPiP];
}

- (void)observeValueForKeyPath:(NSString*)keyPath ofObject:(NSObject*)object change:(NSDictionary<NSString *,id> *) change context:(void *) context {
    if (!self.displayingVCs.count) return;
    CGRect rect = [change[@"new"] CGRectValue];
    if (self.isComposite) {
        // One uniform scale for the whole canvas, so the two halves keep
        // their split proportions inside the PiP window.
        if (self.compositeSize.width <= 0 || self.compositeSize.height <= 0) return;
        CGFloat scale = MIN(rect.size.width / self.compositeSize.width,
                            rect.size.height / self.compositeSize.height);
        self.pipVideoCallContentView.transform = CGAffineTransformScale(CGAffineTransformIdentity, scale, scale);
        return;
    }
    CGFloat scale = self.displayingVC.usesHostingControllerAPI ? self.displayingVC.scaleRatio : 1;
    CGAffineTransform transform1 = CGAffineTransformScale(CGAffineTransformIdentity, rect.size.width / self.displayingVC.contentView.bounds.size.width/scale,rect.size.height /self.displayingVC.contentView.bounds.size.height/scale);
    self.pipVideoCallContentView.transform = transform1;
}

@end
