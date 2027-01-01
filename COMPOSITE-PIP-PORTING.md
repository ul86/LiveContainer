# Composite PiP porting notes

Direction 4, option 1: both split-screen guests composed into the single
system picture-in-picture window, at their split positions and proportions.
Watch-only, like all system PiP; no touches reach the guests.

## Files

- `LiveContainerSwiftUI/MultitaskSupport/PiPManager.m` — all composite
  logic. `displayingVCs` holds one guest normally (original path
  unchanged) or both split halves; `prepareCompositeCanvas` lays their
  content views out on one canvas; KVO bounds scaling is uniform for the
  canvas so split proportions hold.
- `LiveContainerSwiftUI/MultitaskSupport/LCWindowSnapManager.h/.m` — two
  read-mostly additions: `splitPartnerForWindow:` (the other half) and
  `compositePiPActive`, which stops `windowVisibilityDidChange` from
  dissolving the split screen while PiP hides both windows.

## Porting to a newer upstream

Take PiPManager.m whole if upstream PiP is unchanged; otherwise re-apply
the `displayingVCs` generalization. The snap-manager additions are
additive and independent of the split internals beyond `_first`/`_second`.

## Known limits / to verify on device

- Guest content keeps its split size; a guest whose scene resizes during
  PiP (rotation) may letterbox until PiP restarts.
- Starting PiP from either half shows both; stopping returns both to the
  split screen.
- Single-app PiP (no split partner) must behave exactly as before.

## Review fixes (three-way checklist, 2027-01-01)
- failedToStart shares the idempotent `restoreGuestsAfterPiP` path with
  didStop; a failed start restores both halves instead of stranding them.
- Restore clears displayingVC/displayingVCs/compositeFrames first;
  delegate callbacks ignore any controller that is not the current one.
- Restore clears compositePiPActive then syncs windowVisibilityDidChange
  once so the divider catches up.
- Partner contentView nil-checked before composing.
- Frame ratio / scaleRatio / hosting-controller behaviour intentionally
  unchanged pending on-device verification.

## Device fixes (2027-01-01 evening)
- Black host background in composite PiP: `compositePiPActive` setter in
  LCWindowSnapManager also hides `_phoneBackdrop`/`_divider`, revealing
  the app list; clearing it restores them under the returning halves.
- Remembered split pair: minimizing one half (yellow dot / capsule)
  remembers both windows and `_ratio` in LCWindowSnapManager instead of
  dissolving for good; opening either app (dock or app list, via
  `bringMultitaskViewToFront`) calls `restoreRememberedPhoneSplitForWindow:`
  and both return to their halves. Leaving for good forgets the pair:
  divider dragged to the screen end, green button, or the window menu's
  new "Exit Split Screen" item (all set `_dissolvePhoneSplitExplicitly`);
  forming a new split, cancelling, or either app closing also forgets.
  Restore suppresses `windowVisibilityDidChange` while unhiding halves.
  zC public source dissolves on minimize exactly as upstream did; this
  remembered-pair layer is additive inside LCWindowSnapManager plus one
  dock call site and one menu item, so it re-applies cleanly upstream.
- Restore animation: composite willStop puts both halves back at their
  final split positions in one no-animation transaction (backdrop/divider
  first, content views home with guest-bounds frames) and fades them in
  together; didStop then only clears state. Previously content stayed on
  the canvas until didStop, so the system restore stretched it toward the
  source half over empty fading windows: overlap, black side, landing jump.
- TweakLoader stale-copy fix: `signTweaks` (module page signature button,
  force; and app-launch signing after importing a plugin) included
  Tweaks/TweakLoader.dylib. It is a symlink into the bundle; the signer
  copies through it and renames a regular signed file over the link,
  freezing that loader version in the tweaks folder. LCBootstrap only
  created the link when missing, so after an LC update guests kept loading
  the old loader and guest-side split/Home-button hooks silently reverted.
  Fix: signTweaks skips TweakLoader.dylib (bundle-signed already), and
  LCBootstrap re-points the link at the current bundle loader on every
  guest launch, repairing a stale link or materialized copy automatically.
- Split half laid out landscape/double-width after composite PiP
  (2027-01-01 recording): PiP restore set the guests' contentView
  autoresizingMask to flexible width/height. That mask is the
  native-window live-resize signal — AppSceneViewController
  viewWillLayoutSubviews skips updateFrameWithSettingsBlock while it
  is set — so restored guests stopped syncing scene frame and
  interface orientation to their window. A video guest stuck in
  landscape then overflowed its split half (two-pane layout, title
  overlap) while a freshly added second app looked fine. Fix:
  restore with UIViewAutoresizingNone (the zC original never touched
  the mask), heal the mask in didEnterPhoneSplitSlot/didLeave, and
  sync frame+orientation+insets together on split entry instead of
  an insets-only update that resets contentView to the stale scene
  frame. Porting: keep the mask None for virtual-window guests;
  only native-window mode (MultitaskAppWindow) may set it flexible.
- Composite PiP tap returned to a single app (2027-01-01 recording):
  willStop cleared compositePiPActive before unhiding the halves, so
  unhiding the first half fired windowVisibilityDidChange while the
  second was still hidden and dissolved the split. Fix: keep the flag
  set until both halves are unhidden (willStop and the shared
  restoreGuestsAfterPiP path), clear it before the final visibility
  sync. minimizeWindowPiP's completion also only hides when its fade
  actually finished, so a mid-fade stop cannot re-hide a half.
- Third app broke the split layout (2027-01-01 recording): adding a
  third app replaced the second half correctly, but tapping the
  replaced app in the dock brought it back at its full-screen frame
  over the split. Fix: LCWindowSnapManager bringWindowIntoPhoneSplit:
  swaps a running app into the second half while a split shows, called
  from MultitaskDockView bringMultitaskViewToFront before the
  remembered-pair restore (PiP windows keep their own way back).
- Version display: Info.plist LCGuoguoVersion (guoguo-1, bump each
  build), shown first in LCUtils getVersionInfo; bundle versions stay
  numeric for signing/install.
- Guest video fullscreen in portrait split (2027-01-01 recording,
  Kazumi): fullscreen only asks the guest scene for landscape
  orientations (Flutter setPreferredOrientations ->
  requestGeometryUpdateWithPreferences on the guest UIWindowScene);
  nothing reached the host, so the guest stayed a portrait half and
  the 16:9 video did not grow. Fix: TweakLoader (LiveProcess guests)
  hooks that request and posts a Darwin notification named for the
  container (LC_GUEST_ORIENTATION_NOTIFICATION_PREFIX in utils.h,
  ".landscape"/".portrait"); DecoratedAppSceneViewController listens
  beside the window-touched notification and forwards to
  LCWindowSnapManager guestDidRequestLandscapeFullscreen: /
  guestDidRequestPortrait:. Entering minimizes the other half (the
  pair is remembered as usual), lifts the guest full screen, and
  requests landscape geometry on the host scene; exiting requests
  portrait and restores the remembered split. Portrait split only;
  needs device verification that the guest hook fires and the host
  rotation is accepted.
- Source list cap removed (guoguo-1): LCAltStoreSourcesView section
  showed only first 50 apps plus a "too many apps, use search" note.
  Now shows all apps in a LazyVStack so large merged sources (400+)
  load while scrolling instead of rendering eagerly.
- Sources tab blank on return (2027-01-01): onAppear collapsed all
  expanded sources while the scroll offset stayed deep in a large
  (417-app) source, leaving a blank page until scrolling up. Fix in
  LCAltStoreSourcesView: keep expanded state across appearances and
  scroll back to a top anchor when the sources tab is reselected.
- guoguo-1 build retrigger round 30 (queue timeout).
- guoguo-2 (2027-01-02): fullscreen also hooks status-bar orientation,
  host retries rotation after minimizing other half; PiP return forces
  delayed guest frame sync (double-width overflow); sources tab keeps
  scroll position on return instead of scrolling to top.
- guoguo-2 build retrigger round 31 (queue timeout).
- guoguo-2 build retrigger round 32 (queue timeout).
- guoguo-3 (2027-01-02): merged source disappeared after reinstall —
  source URLs were in UserDefaults.standard (lost with a fresh
  container) while apps live in the App Group. Now persisted to
  LCUtils.appGroupUserDefault (standard kept as legacy fallback/write),
  Guo's merged source auto-seeded back if missing unless deliberately
  removed (LCGuoguoMergedSourceRemoved), and refreshSource always
  assigns the decoded source (cache-equal early return left it nil).
- guoguo-3 icon: LinaBell avatar in LC frame, pink Guo-3 label at
  bottom; regenerate per build with tools/guoguo-icon.py Guo-N
  (base tools/guoguo-icon-base.png), bump with LCGuoguoVersion.
- guoguo-3 composite float + guest command step 1 (2027-01-02):
  LCCompositeFloatManager (new, MultitaskSupport) shrinks both split
  guests into one draggable/resizable float over other LC windows;
  guests are not reparented, only frames shrink, chrome hit-tests
  toolbar/divider/resize-corner only so taps/scrolls/typing reach the
  live guests. Main 62% / secondary 38% stacked, divider drag adjusts
  ratio, double-tap divider or toolbar button swaps main/secondary,
  toolbar drag edge-snaps, pinch/corner resizes. Entry: long-press
  split divider or window menu 复合浮窗; restore returns both halves
  (snap slots never change). Snap manager compositeFloatActive guards
  layout/visibility/divider/claim/prepare/bring-into-split; host view
  keeps float above third apps and relayouts on rotation; minimize,
  maximize, guest fullscreen, PiP start and guest exit restore the
  float first. Icon standard: LinaBell avatar full-bleed, Guo-N label
  top-right (tools/guoguo-icon.py Guo-N).
  Guest command step 1 (no networking): LCGuestCommandTester (host,
  Settings > 多任务 test button) writes command.json into the
  frontmost guest container Library/Caches/LCGuestCommand and posts
  Darwin LC_GUEST_COMMAND_NOTIFICATION_PREFIX+dataUUID; TweakLoader
  guest hook taps itself at the percentage point (layered synthetic
  touch, method reported), screenshots itself, writes result.json +
  screenshot.jpg and posts the result notification. Only tap +
  screenshot; relay/pairing is step 2. Needs device verification:
  float touch/keyboard, third-app-under-float, synthetic tap method
  on iOS 27.2.1, screenshot of remote scene content.

- 霸陵一哥必须修（guoguo-3）：LCMultitaskSettingView 加 @available(iOS 16.0)；LCCompositeFloatManager/LCGuestCommandTester 的 ObjC 类扩展加 API_AVAILABLE(ios(16.0))（头文件已有）；浮窗 divider 触摸高 10→28pt、pill 居中。
- UX 优先项（guoguo-3，霸气八舅清单）：分屏首次轻提示「长按分隔条，进复合浮窗」（NSUserDefaults LCFloatEntryHintShown 只一次）；浮窗两半最小高 120pt（layout 钳制+divider 比例动态下限，浮窗最小高 300→340）；工具栏 38→44pt、按钮符号 17pt semibold+内边距加大、还原图标改 rectangle.split.2x1（不再像最大化）；接口自测摘要带应用名（pendingAppName，成功/失败/超时都带）。
- 浮窗键盘避让（guoguo-3）：LCCompositeFloatManager 监听
  UIKeyboardWillChangeFrame/WillHide（单例 init 注册），键盘弹起浮窗
  按键盘动画时长/曲线上移到底边在键盘上方，空间不够才临时缩高
  （下限 240pt，低于正常最小高 340），每次从避让前 frame 重算防漂移；
  收起精确恢复避让前位置/高度，用户避让期间拖动/缩放则保留其位置
  只恢复高度。clampedFloatFrame 键盘感知（宿主 layoutSubviews 每帧
  调 layoutFloat 不会把浮窗拽回键盘下）；键盘状态在非浮窗时也跟踪，
  分屏打字中进浮窗同样避让；还原浮窗清避让状态。浮窗工具栏不显示
  应用名（去掉 titleLabel，界面本身可见）。待真机验证：客体键盘通知
  是否到达宿主进程、横屏键盘空间不足时的覆盖程度、避让动画与客体
  场景帧同步是否错位。
