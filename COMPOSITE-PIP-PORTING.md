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
