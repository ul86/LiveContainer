//
//  LCGuestCommandTester.m
//  LiveContainer
//

#import "LCGuestCommandTester.h"
#import "DecoratedAppSceneViewController.h"
#import "LiveContainerSwiftUI-Swift.h"
#import "../../LiveContainer/LCSharedUtils.h"
#import "../../LiveContainer/utils.h"
#import "UIKitPrivate.h" // UIView._viewDelegate
#include <notify.h>

API_AVAILABLE(ios(16.0))
@interface LCGuestCommandTester ()
@property(nonatomic, copy) void (^pendingCompletion)(NSString *, UIImage *);
@property(nonatomic, copy) NSString *pendingID;
@property(nonatomic, copy) NSString *pendingDir;
@property(nonatomic, copy) NSString *pendingAppName;
@property(nonatomic) int resultToken;
@property(nonatomic) BOOL listening;
@end

@implementation LCGuestCommandTester

+ (instancetype)shared {
    static LCGuestCommandTester *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [LCGuestCommandTester new]; });
    return shared;
}

/// The frontmost visible guest window, float halves included.
- (DecoratedAppSceneViewController *)frontmostGuest {
    UIView *hostView = MultitaskDockManager.shared.windowHostingView;
    for (UIView *view in hostView.subviews.reverseObjectEnumerator) {
        DecoratedAppSceneViewController *window = (id)view._viewDelegate;
        if ([window isKindOfClass:DecoratedAppSceneViewController.class]
            && !view.hidden && view.alpha > 0.01 && window.dataUUID.length) {
            return window;
        }
    }
    return nil;
}

/// Where the guest's HOME is, mirroring LCBootstrap: shared-bundle
/// guests live in the app group, the rest in Documents. Bookmark
/// containers are not reachable this way and report as unsupported.
- (NSString *)guestHomeForDataUUID:(NSString *)dataUUID {
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    NSURL *appGroup = [LCSharedUtils appGroupPath];
    if (appGroup) {
        [candidates addObject:[appGroup.path stringByAppendingPathComponent:
            [NSString stringWithFormat:@"LiveContainer/Data/Application/%@", dataUUID]]];
    }
    NSString *documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    if (documents) {
        [candidates addObject:[documents stringByAppendingPathComponent:
            [NSString stringWithFormat:@"Data/Application/%@", dataUUID]]];
    }
    for (NSString *candidate in candidates) {
        BOOL isDirectory = NO;
        if ([NSFileManager.defaultManager fileExistsAtPath:candidate isDirectory:&isDirectory] && isDirectory) {
            return candidate;
        }
    }
    return nil;
}

- (void)finishWithSummary:(NSString *)summary screenshot:(UIImage *)screenshot {
    void (^completion)(NSString *, UIImage *) = self.pendingCompletion;
    self.pendingCompletion = nil;
    self.pendingID = nil;
    self.pendingDir = nil;
    self.pendingAppName = nil;
    if (completion) completion(summary, screenshot);
}

- (void)runSelfTestWithCompletion:(void (^)(NSString *, UIImage *))completion {
    if (self.pendingCompletion) {
        completion(@"上一次自测还在跑，等它回来再试。", nil);
        return;
    }
    DecoratedAppSceneViewController *guest = self.frontmostGuest;
    if (!guest) {
        completion(@"没有正在运行的客体：先在多任务里打开一个应用（分屏/浮窗都行），再点自测。", nil);
        return;
    }
    NSString *home = [self guestHomeForDataUUID:guest.dataUUID];
    if (!home) {
        completion([NSString stringWithFormat:@"找不到 %@ 的容器目录（书签容器暂不支持），自测没发出去。", guest.title ?: @"客体"], nil);
        return;
    }
    NSString *dir = [home stringByAppendingPathComponent:@"Library/Caches/LCGuestCommand"];
    NSError *error = nil;
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:&error];
    if (error) {
        completion([NSString stringWithFormat:@"建命令目录失败：%@", error.localizedDescription], nil);
        return;
    }
    // Clear stale outputs so a timeout can't read last run's result.
    for (NSString *name in @[@"result.json", @"screenshot.jpg"]) {
        [NSFileManager.defaultManager removeItemAtPath:[dir stringByAppendingPathComponent:name] error:nil];
    }
    NSString *commandID = NSUUID.UUID.UUIDString;
    NSDictionary *command = @{@"id": commandID, @"action": @"tap",
                              @"x": @0.5, @"y": @0.5, @"screenshot": @YES};
    NSData *data = [NSJSONSerialization dataWithJSONObject:command options:0 error:&error];
    if (!data || ![data writeToFile:[dir stringByAppendingPathComponent:@"command.json"]
                            options:NSDataWritingAtomic error:&error]) {
        completion([NSString stringWithFormat:@"写命令失败：%@", error.localizedDescription ?: @"未知"], nil);
        return;
    }
    self.pendingCompletion = completion;
    self.pendingID = commandID;
    self.pendingDir = dir;
    self.pendingAppName = guest.title.length ? guest.title : @"客体";

    NSString *resultName = [NSString stringWithFormat:@"%s%@",
        LC_GUEST_COMMAND_RESULT_NOTIFICATION_PREFIX, guest.dataUUID];
    if (self.listening) notify_cancel(self.resultToken);
    __weak typeof(self) weakSelf = self;
    uint32_t status = notify_register_dispatch(resultName.UTF8String, &_resultToken,
        dispatch_get_main_queue(), ^(int token) {
            [weakSelf resultArrived];
        });
    self.listening = status == NOTIFY_STATUS_OK;
    if (!self.listening) {
        [self finishWithSummary:@"注册结果监听失败，自测中止。" screenshot:nil];
        return;
    }
    NSString *commandName = [NSString stringWithFormat:@"%s%@",
        LC_GUEST_COMMAND_NOTIFICATION_PREFIX, guest.dataUUID];
    notify_post(commandName.UTF8String);

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if ([weakSelf.pendingID isEqualToString:commandID]) {
            [weakSelf finishWithSummary:[NSString stringWithFormat:@"6 秒没等到 %@ 回音：客体可能没装新版 TweakLoader，或被系统挂起了。先把客体切到前台再试。", weakSelf.pendingAppName ?: @"客体"]
                             screenshot:nil];
        }
    });
}

- (void)resultArrived {
    if (!self.pendingCompletion || !self.pendingDir) return;
    NSString *resultPath = [self.pendingDir stringByAppendingPathComponent:@"result.json"];
    NSData *data = [NSData dataWithContentsOfFile:resultPath];
    NSDictionary *result = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if (![result isKindOfClass:NSDictionary.class]
        || ![result[@"id"] isEqualToString:self.pendingID]) {
        return; // Stale or partial; the timeout will report.
    }
    UIImage *screenshot = [UIImage imageWithContentsOfFile:
        [self.pendingDir stringByAppendingPathComponent:@"screenshot.jpg"]];
    NSString *summary;
    if ([result[@"ok"] boolValue]) {
        summary = [NSString stringWithFormat:@"通了 ✅ %@ 自己点了中心（方式 %@，命中 %@%@），截图 %@。",
            self.pendingAppName ?: @"客体",
            result[@"method"] ?: @"?",
            result[@"hitClass"] ?: @"?",
            [result[@"hitLabel"] length] ? [NSString stringWithFormat:@"「%@」", result[@"hitLabel"]] : @"",
            screenshot ? @"已回传" : @"没截到"];
    } else {
        summary = [NSString stringWithFormat:@"%@ 回音了但没成功：%@（方式 %@，命中 %@）。",
            self.pendingAppName ?: @"客体",
            result[@"error"] ?: @"未知", result[@"method"] ?: @"?", result[@"hitClass"] ?: @"?"];
    }
    [self finishWithSummary:summary screenshot:screenshot];
}

@end
