# LC Light Keep-Alive — Porting Manifest

Opt-in silent-audio keep-alive for multitask guests. Off by default.
Designed to replay onto a newer upstream base with minimal touch points.

## New file (whole feature lives here)

- `LiveContainerSwiftUI/MultitaskSupport/LCKeepAliveManager.swift`
  - Silent WAV loop (10 s, 8 kHz mono, volume 0, loops forever)
  - `AVAudioSession` category `.playback`, option `.mixWithOthers`
    (does not interrupt or duck other apps), preferred IO buffer 0.5 s
  - Audio interruption notification: resumes loop on `.ended`
  - Host lifecycle: on `didEnterBackground` (re)starts loop and
    re-asserts every registered guest scene; on `willEnterForeground`
    re-asserts again. Guests may pause themselves on scene
    deactivation even while the host process stays alive, so the
    scene re-assert is part of keep-alive, not an extra.
  - Runs only when toggle on AND at least one multitask guest exists;
    stops and deactivates session (notify others) when guests reach 0
    or toggle turns off.
  - Toggle key: `LCKeepAliveAudio` in app-group defaults
    (`LCUtils.appGroupUserDefault`), default false.
  - Depends only on: AVFoundation, UIKit notifications,
    `LCUtils.appGroupUserDefault`. No split-screen graft symbols.

## Upstream touch points (replay these, nothing else)

1. `LiveContainerSwiftUI/MultitaskSupport/MultitaskManager.swift`
   - register/unregister: +1 line each calling
     `LCKeepAliveManager.shared.guestCountChanged(count)`.
   - If upstream rewrites guest tracking, call `guestCountChanged`
     wherever the live guest count changes.
2. `LiveContainerSwiftUI/MultitaskSupport/AppSceneViewController.m`
   - End of `setUpAppPresenter`: register a scene re-assert block
     (weak self; `presenter.scene updateSettingsWithBlock` setting
     `foreground = YES`, `deactivationReasons = 0` — same trick as
     existing `setBackgroundNotificationEnabled:`).
   - `appTerminationCleanUp`: unregister the block before
     `unregisterMultitaskContainer`.
   - If upstream changes scene hosting, keep the block body pointing
     at whatever re-asserts guest scene foreground.
3. `LiveContainerSwiftUI/Views/Settings/LCMultitaskSettingView.swift`
   - `@AppStorage("LCKeepAliveAudio", store: LCUtils.appGroupUserDefault)`
     + Toggle + `onChange` calling `LCKeepAliveManager.shared.refresh()`.
4. `Resources/Localizable.xcstrings`
   - Key `lc.settings.keepAliveAudio` (en + zh-Hans), appended at end.

## Prerequisites already in base (verify on replay)

- `UIBackgroundModes` includes `audio` in `LiveContainer/Info.plist`.
- Synchronized folder group picks up the new Swift file automatically;
  if upstream switches to explicit file lists, add the file to the
  LiveContainerSwiftUI target.
- Deployment target iOS 15: all APIs used are iOS 15-safe
  (`onChange(of:)` single-parameter form, AVAudioSession options).

## Known limits

- Does not prevent jetsam (memory) kills, e.g. split-screen dual
  guests under memory pressure.
- Classic (non-multitask) guests are not covered; host process is
  replaced there.
- Forcing guest scenes foreground while backgrounded costs battery;
  that is why it is opt-in and guest-gated.

## Device test list

1. Toggle off (default): behavior unchanged, exit LC guests die as before.
2. Toggle on, open guest (incl. split-screen pair), exit LC:
   return after 5/15/30/60 min, guests still alive and responsive.
3. Play music in another app while keep-alive runs: not interrupted.
4. Phone call / Siri interruption, then return: loop resumes
   (check `[LCKeepAlive]` log lines).
5. Close all guests: loop stops, lock-screen/other audio unaffected.
6. Guest that pauses on background (video/timer): keeps running
   while host backgrounded with toggle on.
