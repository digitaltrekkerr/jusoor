# Plan — ML Kit on-device translation as a separate engine (not an AI provider)

Status: **plan only** (no code written yet)
Scope: `translation_app` (+ one new package/service file), no native Kotlin changes expected
Version after landing: read `pubspec.yaml` and bump the build number by exactly 1.

Goal: give Jusoor a **completely offline translation mode** that needs no API key, no network, and no
money per call — Google ML Kit's on-device Translation NMT, ~30 MB per language, Arabic included.

---

## 0. What this is (and is not) — read first

ML Kit Translation is a **neural machine translation engine**, not an AI assistant:

| | Cloud providers today (OpenRouter/Gemini/OpenAI/custom) | ML Kit on-device |
|---|---|---|
| Input | a prompt built from a **template** + text/image | plain text + source lang + target lang |
| Prompt / template | yes, the whole feature | **none — ignored by design** |
| Streaming | token stream (`Stream<String>`) | one full string per call |
| Vision / screenshots | yes (vision model) | **no — text only** |
| API key / profile / baseUrl | yes | **no** |
| Cost / privacy | per-token, text leaves the device | free, nothing leaves the device |
| Quality | high, prompt-steerable (code, markdown, tone) | "casual translation", sentence-level |
| Download | none | ~30 MB per language, once |
| Speed | 1–5 s network round-trip | tens of ms on-device |

Consequences that must be designed around, not fought:

1. Templates, code-preservation prompts, markdown hints and profiles **do not apply** to this engine. The
   engine takes text and returns text.
2. Non-English pairs are translated **through English** internally (Google's models are en-centric), so
   e.g. German→Arabic is German→English→Arabic and quality drops.
3. Whole screenshots cannot be translated offline in v1: there is no OCR in this plan (see §9).
4. Long text must be split into sentences by us, because the API translates a block and long blocks both
   degrade quality and block the UI thread longer.

---

## 1. Decisions to lock before coding

1. **Engine, not provider.** Implement as `OnDeviceTranslationEngine` next to the providers, selected from
   a new switch in the overlay header ("Cloud" / "Offline"), not from the profile list.
2. **Opt-in.** Cloud stays the default; offline appears only after the user enables it in Settings.
3. **Text only in v1.** The Screenshot and Region buttons keep using the cloud template; when offline mode
   is active they show a short explanation instead of silently failing.
4. **Source language:** auto-detect with `google_mlkit_language_id`; fall back to the manually chosen
   source if detection is below a confidence threshold.
5. **History:** keep writing entries with `inputType: 'text'` and `modelUsed: 'mlkit-ondevice'` so the two
   engines stay distinguishable in History without a schema change.
6. **Bundled artifact.** Use the standalone `com.google.mlkit:translate` dependency (the one the Flutter
   plugin pulls), **not** the `play-services-mlkit-translate` variant, so it works on devices without
   Google Play services (our redroid test device has none). Verify during T1.

---

## 2. Tasks

### T1 — Dependency and platform check (0.5 day)

- Add `google_mlkit_translation: ^1.0.0` (pin the exact version at implementation time) and
  `google_mlkit_language_id` for detection.
- **Verify the standalone artifact**: open the plugin's `android/build.gradle` in the pub cache and confirm
  it depends on `com.google.mlkit:translate:*` and not `com.google.android.gms:play-services-mlkit-translate`.
- Check the AARs ship native code for **arm64-v8a and x86_64** (redroid is x86_64). If x86_64 is missing,
  the whole e2e plan changes — e2e then runs on a real arm64 phone, and this must be recorded as a known
  limitation before writing UI code.
- Confirm minSdk (app is 26, ML Kit needs 21) and 16 KB page-size compliance for the bundled `.so` files
  (build with `--release --split-per-abi` and inspect with `zipalign`/`readelf` if unsure).
- Acceptance: a throwaway screen translating "Hello world" → Arabic on redroid **with the network off**.

### T2 — Engine core (1 day)

New file `lib/services/on_device_translation_engine.dart`:

```dart
abstract class TranslationEngine {
  /// Full translation, or a single-element stream so the caller's contract
  /// stays identical to the cloud providers'.
  Stream<String> translate(String text, {required String source, required String target});
  Future<void> dispose();
}
```

- `MlKitTranslationEngine implements TranslationEngine`:
  - keeps one `OnDeviceTranslator` per language pair, reused, `close()`d on dispose;
  - `translate()` splits the input (§T3), translates each chunk, emits the accumulated text so the existing
    overlay UI keeps updating progressively (no partial *sentence*, but progressive overall);
  - throws `TranslationException` (already in `translation_core`) on unsupported pair / model failure.
- Keep the call on the **main isolate**: ML Kit uses a platform channel, and background-isolate plugin
  calls need `BackgroundIsolateBinaryMessenger`. Chunking keeps frames fluid.
- Cancellation: the native call cannot be aborted; the engine checks a `CancelToken` between chunks and
  stops (mirrors what the overlay's cancel flag already does).
- Acceptance: unit test with a fake engine shows chunk-by-chunk emission order and cancel between chunks.

### T3 — Sentence splitting and language mapping (0.5 day)

New file `lib/utils/sentence_splitter.dart` (pure, unit-tested):

- split on `.` `!` `?` `…` `؟` `۔` and blank lines, keep the terminator with its sentence;
- hard cap ~400 chars per chunk (split on the last space before the cap);
- never split inside a fenced code block (triple backticks) — code lines go through as their own chunk;
- collapse runs of whitespace, preserve original newlines when reassembling.

New file `lib/utils/mlkit_language_map.dart`:

- app language names (`kLanguages`) → BCP-47 (`Arabic`→`ar`, `English`→`en`, …) and back;
- a language that ML Kit does not support must return `null` so the UI can disable the engine for it.

Acceptance: tests cover Arabic/English punctuation, the 400-char cap, code fences, and unknown languages.

### T4 — Settings + overlay switch (1 day)

- `SettingsRepository`: new keys `ondevice_engine_enabled` (bool) and `ondevice_prefer_wifi` (bool, default
  true), plus `ondevice_source_lang` (`auto` or an explicit code).
- Settings screen: a new section "Offline translation (ML Kit)" with
  - an enable switch,
  - a language-model manager (below),
  - a one-line explanation: on-device, ~30 MB per language, text only, no prompts/templates, quality is
    casual and non-English pairs go through English.
- Overlay header: a small pill next to the language chip showing the active engine (`Cloud` / `Offline`);
  tapping it toggles when offline is enabled, otherwise it opens Settings.
- Strings in `app_en.arb` + `app_ar.arb` + generated getters: engine label, toggle, download prompts, the
  "screenshots need a cloud template" notice, and the quality note.
- Acceptance: toggling the engine in Settings changes the overlay behaviour without an app restart (mirror
  how `theme_changed` / `text_size_changed` are already pushed over the overlay channel).

### T5 — Model manager UI (0.5 day)

- Screen (or an expandable section) listing languages with: downloaded / not downloaded, size, download and
  delete buttons, "download all for my languages", progress indicator, error state.
- Use `OnDeviceTranslatorModelManager.isModelDownloaded / downloadModel / deleteModel / listDownloaded`.
- Pre-flight before translating: if source or target model is missing, show a single dialog
  ("Arabic model — 30 MB — download now?") with a Wi-Fi note when `ondevice_prefer_wifi` is on
  (`connectivity_plus` would be a new dependency — reuse whatever the app already has; otherwise skip the
  check and only warn in text).
- Acceptance: delete a model, translate, get the dialog, download, translate successfully — all with the
  network on; then switch the network off and translate again with no dialog.

### T6 — Wire it into the existing flows (1 day)

- `main.dart`: `_handleTranslate` asks the engine selector which path to use. When offline:
  - build no prompt, call the engine, write history with `modelUsed: 'mlkit-ondevice'`;
  - expose the same `_isLoading` / `_isCancelling` states so the UI is unchanged.
- `_handleScreenshot` / `_handleRegionScreenshot`: when offline is active, do not capture — show the notice
  from T4 ("Offline mode translates text only; switch to Cloud for screenshots").
- Overlay IPC path (`lib/overlay/overlay_handlers.dart`): same branch, so a translation triggered from the
  other overlay engine behaves identically.
- `ProviderFactory` / `buildTemplateRequest` stay untouched — this is the point of §0.
- Acceptance: three manual runs — text in offline, text in cloud, screenshot in offline (shows notice) —
  all on redroid, with `adb logcat` free of plugin exceptions.

### T7 — Tests (1 day)

- Unit: `sentence_splitter_test.dart`, `mlkit_language_map_test.dart`, engine chunk/cancel test with a fake.
- Widget: model-manager list shows downloaded state and triggers download callback (mock the manager).
- Integration test on redroid (new `integration_test/offline_translate_e2e_test.dart`), modelled on
  `camera_translate_e2e_test.dart` but with **no stub server at all**:
  1. seed prefs with `ondevice_engine_enabled = true` and target `Arabic`;
  2. `adb shell svc wifi disable` / airplane mode before booting the test, or assert with the network off;
  3. type "Good morning" → tap Translate → expect Arabic text in the output box;
  4. assert no HTTP request left the process (the stub-server recorder from the camera test can stay bound
     and must record **zero** requests).
- Acceptance: the test fails if the engine accidentally falls back to a cloud provider.

### T8 — Build, size and release (0.5 day)

- Expect the APK to grow by roughly 2–4 MB per ABI (ML Kit translation + language-id + their `.so` files);
  language packs are **not** in the APK — they download at runtime.
- CI: the existing `release.yml` needs no change (`flutter build apk --release --split-per-abi` already
  bundles native libs). Confirm the arm64 artifact still installs and the `aapt` check passes.
- Version bump + `build-apk` workflow, then verify on a real phone **in airplane mode**.
- Acceptance: fresh install → enable offline → download Arabic + English → airplane mode → overlay
  translates correctly.

---

## 3. Known risks

1. **x86_64 availability** (redroid e2e). If ML Kit ships arm64 only, e2e moves to a physical device and
   redroid can only cover the UI, not the engine.
2. **Quality**. ML Kit is explicitly "casual translation". Technical/UI strings will be worse than the
   current cloud models. Mitigate with the T7 comparison set before making it the default anywhere.
3. **Pivot through English** makes non-English→Arabic flows noticeably worse; the UI must say so.
4. **First-run download**: 30 MB per language on a phone. Never download silently; the T5 dialog exists for
   this reason.
5. **No prompt control**: the existing "keep code formatting / markdown" templates cannot be honoured. Code
   blocks will be translated as ordinary text unless we skip them (T3 keeps them as separate chunks, which
   is the minimum we can do).
6. **Plugin maintenance**: `google_mlkit_translation` is community-maintained; pin the version and keep the
   engine behind our own `TranslationEngine` interface so it can be replaced by Bergamot/OPUS later without
   touching the UI.
7. **Licence**: ML Kit is a closed-source Google SDK. It is fine for the current non-commercial app, but it
   makes the APK ineligible for f-droid.org — a point to remember if that ever comes back up.

---

## 4. Explicitly out of scope

- OCR of screenshots/regions (ML Kit Text Recognition v2 supports Latin/Chinese/Devanagari/Japanese/Korean
  script only — **not Arabic script**, and it would be a separate feature anyway).
- Any other offline model (Bergamot, OPUS-MT/CTranslate2, small LLMs). The `TranslationEngine` interface is
  the seam for those; see the research summary for sizes and trade-offs.
- Speech, batch document translation, glossary/dictionary features.

---

## 5. Order of work and estimate

T1 → T2 → T3 → T4 → T5 → T6 → T7 → T8, roughly **5–6 working days**, with T1 being the go/no-go gate:
if the standalone artifact cannot run on a GMS-less device, the plan stops there and we switch to Bergamot
(MPL-2.0, ~30 MB models, Arabic pairs available) before any UI work is written.
