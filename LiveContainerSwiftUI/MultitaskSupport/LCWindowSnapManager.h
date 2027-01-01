//
//  LCWindowSnapManager.h
//  LiveContainer
//

#import <UIKit/UIKit.h>

@class DecoratedAppSceneViewController;

/// The halves of the screen a window snaps to. They split the screen across
/// its long side: top and bottom in portrait, left and right in landscape.
typedef NS_ENUM(NSInteger, LCWindowSnapSlot) NS_SWIFT_NAME(LCWindowSnapSlot) {
    LCWindowSnapSlotNone NS_SWIFT_NAME(none) = 0,
    /// The top half, or the left half in landscape.
    LCWindowSnapSlotFirst NS_SWIFT_NAME(first) = 1,
    /// The bottom half, or the right half in landscape.
    LCWindowSnapSlotSecond NS_SWIFT_NAME(second) = 2,
};

/// Posted as an iPhone's split screen starts waiting for its second app,
/// gets one, or ends.
extern NSNotificationName const LCPhoneSplitDidChangeNotification NS_SWIFT_NAME(LCPhoneSplitDidChange);

/// The radius of the corners where the two halves of an iPhone's split
/// screen meet the divider.
extern const CGFloat LCPhoneSplitCornerRadius;

/// Snaps windows to halves of the screen, as Windows does: a window dragged
/// to the top or bottom edge shows where it would go, and fills that half
/// when let go. With a window in each half, a divider between them slides to
/// share the screen differently.
///
/// On iPhone, where apps fill the screen rather than float in windows, it
/// runs the split screen other phones have instead: two apps edge to edge,
/// one above the other (side by side in landscape), over black, with a
/// divider between them that slides, closes the app beyond it when it's let
/// go near the end of the screen, and swaps them on a double tap.
API_AVAILABLE(ios(16.0))
@interface LCWindowSnapManager : NSObject

@property(class, nonatomic, readonly) LCWindowSnapManager *shared;

/// The half a window dragged with the finger at `location` would snap to,
/// or none when the finger isn't at an edge.
- (LCWindowSnapSlot)slotForFingerLocation:(CGPoint)location inView:(UIView *)hostView;

/// Shows where a dragged window would go, under it, while the finger is at
/// an edge, and hides that again when it moves away.
- (void)showPreviewForWindow:(DecoratedAppSceneViewController *)window fingerLocation:(CGPoint)location;

/// Hides where a dragged window would go.
- (void)hidePreview;

/// Snaps a window into a half. A window already there floats again, back
/// where it was before it snapped.
- (void)snapWindow:(DecoratedAppSceneViewController *)window toSlot:(LCWindowSnapSlot)slot;

/// Takes a window out of its half. It stays where it is until it moves.
- (void)releaseWindow:(DecoratedAppSceneViewController *)window;

/// Where a snapped window goes now, or CGRectNull for one that isn't snapped.
- (CGRect)frameForWindow:(DecoratedAppSceneViewController *)window;

/// Lays the snapped windows and the divider out again, as when the screen
/// rotates.
- (void)layoutInView:(UIView *)hostView;

/// Shows the divider only while a window shows in each half, as one is
/// minimized or comes back.
- (void)windowVisibilityDidChange;

/// The other window sharing the split screen with `window`, or nil when
/// `window` isn't in a two-app split. Used by composite PiP, which shows
/// both halves in one picture-in-picture window.
- (DecoratedAppSceneViewController * _Nullable)splitPartnerForWindow:(DecoratedAppSceneViewController *)window;

/// While composite PiP hides both split windows, visibility changes must
/// not dissolve the split screen they will return to.
@property(nonatomic) BOOL compositePiPActive;

/// While the composite float shrinks both split windows, layout and
/// visibility changes must not snap them back to their halves or
/// dissolve the split they will return to.
@property(nonatomic) BOOL compositeFloatActive;

/// Keeps the divider above the windows after one comes to the front.
- (void)keepDividerOnTopInView:(UIView *)hostView;

/// Whether the halves are stacked top and bottom in the view, as in
/// portrait, rather than side by side.
- (BOOL)stacksVerticallyInView:(UIView *)hostView;

#pragma mark iPhone split screen

/// Whether windows are laid out as on a phone: each app fills the screen,
/// or a half of the split screen. On iPhone.
@property(class, nonatomic, readonly) BOOL usesPhoneLayout;

/// Has the next window that opens, or the running app's window brought
/// forward, go into `slot` of the split screen, if one comes soon. The first
/// half starts a new split screen; the second goes beside the first.
- (void)requestPhoneSplitSlot:(LCWindowSnapSlot)slot NS_SWIFT_NAME(requestPhoneSplitSlot(_:));
/// Forgets a request no window took, as when the app didn't open.
- (void)cancelPhoneSplitRequest;
/// Puts `window` into the split screen when a request is waiting for it,
/// and says whether it did.
- (BOOL)claimPhoneSplitRequestForWindow:(DecoratedAppSceneViewController *)window NS_SWIFT_NAME(claimPhoneSplitRequest(forWindow:));
/// Whether an app fills the first half while the second waits for one to
/// be picked.
@property(nonatomic, readonly) BOOL isAwaitingSecondPhoneSplitApp;
/// The container of the app in the first half, which the picker leaves out.
@property(nonatomic, readonly, nullable) NSString *firstPhoneSplitDataUUID;
/// The first half's share of the screen, so the picker panel waiting in
/// the second half lines up with the divider as it stands, not only at
/// an even split.
@property(nonatomic, readonly) CGFloat phoneSplitRatio;
/// Puts a full-screen window into the first half, to wait for a second
/// app, as its green button does.
- (void)startPhoneSplitWithWindow:(DecoratedAppSceneViewController *)window;
/// Ends a split screen still waiting for its second app: its app fills the
/// screen again.
- (void)cancelPhoneSplit;
/// Ends the split screen with `window` filling the screen, and the other
/// app in the dock, as `window`'s green button does. This is an explicit
/// exit: the split pair is forgotten, not remembered for restoring.
- (void)makeFullScreenFromPhoneSplit:(DecoratedAppSceneViewController *)window;
/// Brings back a split screen one half of which was minimized into the
/// dock: minimizing remembers the pair and their share of the screen, and
/// opening either app again puts both back in their halves. Says whether
/// it did; NO when `window` isn't half of a remembered pair. Dragging the
/// divider to the end of the screen, or leaving by the green button or
/// the window menu, dissolves the pair for good instead.
- (BOOL)restoreRememberedPhoneSplitForWindow:(DecoratedAppSceneViewController *)window NS_SWIFT_NAME(restoreRememberedPhoneSplit(forWindow:));
/// Makes room beside the app that shows for an app added from the multitask
/// dock: an app filling the screen goes into the first half, and in a split
/// screen the second half takes the new app. Says whether an app shows to go
/// beside; with none, the new app fills the screen.
- (BOOL)prepareToAddPhoneSplitAppInView:(UIView *)hostView NS_SWIFT_NAME(prepareToAddPhoneSplitApp(in:));
/// Brings a running app forward into the second half of the split screen
/// showing, replacing the app there (which goes into the dock), as adding
/// a third app does. Says whether it did; NO when no split shows or the
/// window is already one of its halves. Without this, an app replaced
/// earlier came back from the dock at its full-screen frame over the
/// split screen, breaking the layout.
- (BOOL)bringWindowIntoPhoneSplit:(DecoratedAppSceneViewController *)window NS_SWIFT_NAME(bringWindowIntoPhoneSplit(_:));
/// A guest in the split screen asked for landscape-only orientations
/// (video fullscreen): the request only reaches its own scene, so the
/// host lifts it out of the split to fill the screen and rotates to
/// landscape. The pair is remembered, as when a half is minimized.
- (void)guestDidRequestLandscapeFullscreen:(DecoratedAppSceneViewController *)window;
/// The guest gave orientations back (fullscreen exited): restore the
/// remembered split and portrait, if this window was lifted for it.
- (void)guestDidRequestPortrait:(DecoratedAppSceneViewController *)window;

@end
