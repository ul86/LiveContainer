//
//  LCCompositeFloatManager.h
//  LiveContainer
//
//  guoguo-3: in-LC operable composite float. The two split guests shrink
//  into one draggable, resizable float over whatever else shows in LC.
//  Unlike system PiP the guests stay live scene views, so taps, scrolls
//  and typing reach them directly. Main/secondary swap from the toolbar.
//

#import <UIKit/UIKit.h>

@class DecoratedAppSceneViewController;

API_AVAILABLE(ios(16.0))
@interface LCCompositeFloatManager : NSObject

@property(class, nonatomic, readonly) LCCompositeFloatManager *shared;
@property(nonatomic, readonly) BOOL isFloating;

/// Enters the float from a two-app split (window + its split partner),
/// or restores the split when already floating. NO when there is no
/// split partner to float with.
- (BOOL)toggleFloatForWindow:(DecoratedAppSceneViewController *)window;
- (BOOL)isWindowFloating:(DecoratedAppSceneViewController *)window;
- (BOOL)isFloatChromeView:(UIView *)view;
/// Back to the split halves, exactly as they were.
- (void)restoreFloatAnimated:(BOOL)animated;
- (void)swapMainAndSecondary;
/// Keeps the float above other windows (a third app opened under it)
/// and inside the host after rotation.
- (void)raiseFloat;
- (void)layoutFloatInView:(UIView *)hostView;

@end
