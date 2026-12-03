# Plan — Region select (lasso) beside Screenshot in the overlay

Status: **implemented** (see §8 for what shipped vs. what was dropped)
Scope: `translation_app` (overlay UI + one small native-free crop path)
Next version after this lands: `0.1.14+2025` (read `pubspec.yaml`; bump `+2024` → `+2025` per AGENTS.md)

Goal: a second option next to **Screenshot** in the floating overlay that captures the screen, lets the
user **draw (lasso) the area they want**, optionally **zoom in on the captured screen before drawing**,
then translates **only that region** — the Gemini "Circle Screen" flow from the video.

---

## 0. Decisions proposed (confirm before coding)

1. **Entry point (user decision):** a third button of **equal size** beside `Translate` and `Screenshot`
   (`Icons.crop_free`, label `Region`). The two existing buttons shrunk slightly (font 13→11, icon 16→14,
   horizontal padding 8→4) so three label+icon buttons fit one row; the clear icon button stays as-is.
2. **Selection UI lives inside the existing overlay FlutterView** (a full-screen `Stack` layer), not a new
   Activity and not a second window. The overlay window is already
   `MATCH_PARENT × (screen − navBar)`, `TYPE_APPLICATION_OVERLAY`, `gravity=TOP`
   (`TranslationOverlayService.kt:1194-1296`), so a full-screen layer needs zero native work.
3. **No native change at all.** Reuse the existing `captureScreen` channel method; crop in Dart.
4. **History:** reuse `inputType: 'screenshot'` (no model/schema/migration change).
5. **"Zoom" is pinch only:** two fingers zoom the captured screen (8× max) so small text can be picked
   precisely, "fit to screen" resets it. Drawn zoom gestures (double circle, zigzag) stay out of scope.
6. **Handles (user decision):** all four corners of the selection are draggable (32 dp grab radius), the
   box itself drags to move. No edge handles, no aspect lock.

---

## 1. Current state (verified in code)

| Piece | Where |
|---|---|
| Button row (Translate flex 5 / Screenshot flex 4 / Clear) | `lib/main.dart:1264-1283` |
| `_handleScreenshot` | `lib/main.dart:579` |
| `_performScreenshotTranslation` (template guard → capture → prepare → request → history) | `lib/main.dart:987-1100` |
| Capture channel `dev.flutter.org/screenshot` → `captureScreen` | `lib/main.dart:1017-1029` |
| Native capture: alpha 0 → 2 frames → MediaProjection → JPEG q90 → alpha 1 | `TranslationOverlayService.kt:694-890` |
| Image downscale/validate (1568 px long edge, 3 MB) | `lib/utils/image_payload.dart` (`ImagePayloadPreparer.prepare`) |
| Overlay entrypoint `_OverlayApp` / `_TranslatorOverlayContent` | `lib/main.dart:63, 202` |
| E2E harness with loopback stub server (asserts the outbound request) | `integration_test/camera_translate_e2e_test.dart` |
| Existing capture e2e case | `integration_test/app_test.dart:208` |

Side note (pre-existing, not fixed here): the screenshot path passes `mimeType: 'image/png'` for bytes the
native side encoded as **JPEG q90** (`main.dart:1068` vs `TranslationOverlayService.kt:~845`). It survives
because `ImagePayloadPreparer` re-encodes; a cropped PNG makes it accurate.

---

## 2. Feature flow (state machine)

```
idle ──tap region button──▶ capturing ──bytes──▶ selecting ──lasso──▶ adjusting
                                   │                    │                 │
                              (fail/denied)         (tap = ignore)    confirm ──▶ translating ──▶ done
                                   ▼                    │                 │
                                 idle ◀────cancel/back──┴─────────────────┘
```

- **capturing:** identical behaviour to today (overlay alpha 0, capture, alpha 1). The selection layer is
  pushed **only after** the bytes arrive, so there is no flash of the dimming overlay.
- **selecting:** captured image drawn `BoxFit.contain` on black, dimmed 55 %; freehand stroke in white 3 px
  with a soft outline; magnifier loupe (`RawMagnifier`, 120 dp, 2×) follows the finger.
- **adjusting:** on stroke end, if `bounds.shortestSide < 48 px` → ignore (stray tap). Otherwise the freehand
  outline becomes a rounded rect (radius 12 dp) with 4 corner handles (48 dp touch targets). Drag a handle
  to resize, drag inside to move, pinch to zoom the image, double-tap toggles fit/1:1.
- **translating:** crop → `ImagePayloadPreparer.prepare` → the same
  `buildTemplateRequest(imageBase64…, model: profile.visionModel)` + `_runOverlayTranslation` used today.

---

## 3. Crop math (the only non-UI logic)

`lib/overlay/region_crop.dart`, pure functions, no widgets:

- `Rect normalizeSelection(Rect raw, Rect imageRect, {double minSide = 48})` → clamped, degenerate-safe.
- `Rect viewToImageRect(Rect viewRect, Matrix4 transform, Size imageSize)` → image pixel rect for the
  current pan/zoom transform (`InteractiveViewer` + `TransformationController`).
- `Future<Uint8List> cropToPng(ui.Image image, Rect pixelRect)` → `PictureRecorder` +
  `Canvas.drawImageRect` + `toByteData(format: png)`.

No new dependency; `dart:ui` only. Guard: `pixelRect` clamped to image bounds, reject `< 8 px` after
mapping; `ui.Image.dispose()` after the crop so the ~10 MB full-screen bitmap is not retained.

---

## 4. Files touched

| File | Change | ≈ lines |
|---|---|---|
| `lib/overlay/region_picker.dart` | **new** — selection layer widget, painter, gestures, loupe, handles | ~260 |
| `lib/overlay/region_crop.dart` | **new** — crop/selection math | ~60 |
| `lib/overlay/region_translation.dart` | **new** — `translateImageBytes()` extracted out of `_performScreenshotTranslation` (unchanged logic, reused by both modes) | ~120 (moved) |
| `lib/main.dart` | new state field + `_handleRegionScreenshot`, `Stack` wrapper, 1 new button, screenshot path now calls the extracted function | ~40 net |
| `lib/l10n/app_en.arb`, `app_ar.arb` + `app_localizations{,_en,_ar}.dart` | 4 strings: tooltip, layer hint, confirm, cancel | ~15 |
| `test/overlay/region_crop_test.dart` | **new** — normalize / transform / clamp / degenerate asserts | ~70 |
| `test/overlay/region_picker_test.dart` | **new** — stroke → bounds → confirm callback | ~60 |
| `translation_app/pubspec.yaml` | build bump only | 1 |

`main.dart` is already 1733 lines; the extraction in §4 removes ~120 of them, so the net file count stays
flat and the new logic lands in files under 300 lines.

---

## 5. Edge cases / risks

1. **`FLAG_SECURE` app under the overlay** → capture is black. Report as-is (same as today's Screenshot);
   no detection heuristic.
2. **Rotation during selection** → the layer is sized to the capture; rotate would deform it. Lock
   orientation with `SystemChrome.setPreferredOrientations` while selecting, restore on exit.
3. **MediaProjection consent denied / re-request** → reuse `requestMediaProjection()`; the selection layer
   must not open on `PERMISSION_DENIED`.
4. **Row width at 360 dp** → adding a 40 dp button shrinks the Screenshot label; verify labels don't wrap
   (Arabic is longer than English — check `app_ar`).
5. **Memory** → one full-screen decode (~10 MB). Decode once, use it for both background and crop, dispose
   after confirm or cancel.
6. **Double-submit** → `_isLoading` already disables both buttons; the region layer must also refuse to open
   while `_isLoading`.
7. **History spam** → cancel writes nothing (matches today's cancel semantics).
8. **History entry text** for a region translation is `Region translation`; `inputType` stays `screenshot`.
9. **MIME fix along the way:** the screenshot path used to declare `image/png` for bytes the native side
   encodes as JPEG q90. `_translateScreenImage` now takes `sourceMimeType` (`image/jpeg` for a full
   screenshot, `image/png` for a crop).

---

## 6. Verification

1. `melos analyze` clean (note: CI analyze needs `--no-fatal-infos` in this repo).
2. `flutter test test/overlay/` — crop math + widget.
3. E2E on our own redroid (`x86_64` APK from the release, port 5556 container per project notes):
   open overlay → tap region button → draw → confirm → stub server asserts `image` part present and the
   base64 decodes to the crop's aspect ratio (±1 px) → stub returns text → overlay shows it.
4. Manual on device: lasso a small word, confirm only that word is translated.
5. Release: `gh auth switch --user digitaltrekkerr` (repo `digitaltrekkerr/jusoor`) → push `main` → release
   workflow → download arm64-v8a asset → `aapt dump badging` → send.

---

## 7. Out of scope

- Drawn zoom gestures (double-circle / zigzag), pinch-drag "Zoom-Catcher" unification.
- In-place translated overlay on top of the other app (bubble over the region).
- Saving crops, OCR-only mode, multi-region selection.
- Any change to the native capture pipeline.

---

## 8. What actually shipped

- `lib/overlay/region_crop.dart` — pure math (`fitContain`, `viewToImage`/`imageToView`, `normalizeSelection`,
  `hitCorner`, `resizeFromCorner`, `moveInside`, `clampScale`, `cropToPng`).
- `lib/overlay/region_picker.dart` — full-screen layer: decode → fit → lasso → rounded box → 4 draggable
  corners → pinch zoom → crop → `onConfirm(PNG bytes)`.
- `lib/main.dart` — three equal buttons, `_overlayImageTemplate()` / `_captureScreenBytes()` /
  `_translateScreenImage()` extracted (so both modes share one path), `_handleRegionScreenshot`,
  `_handleRegionConfirm`, `_cancelRegionSelection`, and the `Stack` that hosts the layer.
- Tests: `test/overlay/region_crop_test.dart` (13) + `test/overlay/region_picker_test.dart` (2), all green;
  full suite `flutter test` 211 green; `flutter analyze` clean.

Dropped on purpose: the separate `integration_test/region_translate_e2e_test.dart` (the widget test already
covers lasso → crop → bytes, and the camera e2e already covers crop-free image → provider) and the magnifier
loupe (not requested; pinch covers it). Drawn zoom gestures remain out of scope.
