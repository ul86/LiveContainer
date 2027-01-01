//
//  LCGuestCommandTester.h
//  LiveContainer
//
//  guoguo-3 interface verification, step 1 (no networking): ask the
//  frontmost guest to tap itself at a percentage point and screenshot
//  itself, over a Darwin notification + files in its container. This
//  proves the command channel Muse would later drive; step 2 adds
//  the relay + pairing, and only tap/swipe/type/screenshot actions
//  will ever be allowed.
//

#import <UIKit/UIKit.h>

API_AVAILABLE(ios(16.0))
@interface LCGuestCommandTester : NSObject

@property(class, nonatomic, readonly) LCGuestCommandTester *shared;

/// Runs the self-test on the frontmost running guest. Completion on
/// the main queue with a human-readable summary and the guest's
/// screenshot (nil when it could not be taken).
- (void)runSelfTestWithCompletion:(void (^)(NSString *summary, UIImage * _Nullable screenshot))completion NS_SWIFT_NAME(runSelfTest(completion:));

@end
