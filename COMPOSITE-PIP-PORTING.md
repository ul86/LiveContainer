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
