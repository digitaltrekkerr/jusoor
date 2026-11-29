/// End-to-end test for the direct camera translation flow.
///
/// Run with:
/// ```
/// cd translation_app && flutter test integration_test/camera_translate_e2e_test.dart -d <device_id>
/// ```
///
/// Everything is real except the camera hardware: the app boots its production
/// shell, the real `ImagePicker` path runs (through a fake platform that writes
/// a capture into the app's cache directory, exactly where the real plugin puts
/// one — never the gallery), and the real OpenAI-compatible provider streams a
/// translation from a loopback stub server that records the request it got.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:translation_app/app.dart';
import 'package:translation_app/providers/settings_provider.dart';
import 'package:translation_app/services/settings_repository.dart';
import 'package:translation_app/widgets/image_thumbnail.dart';
import 'package:translation_core/translation_core.dart';

import '../test/support/fake_camera.dart';

const _kAppLocaleKey = 'app_locale';
const _kTranslated = 'مرحبا بالعالم';

/// One captured HTTP request, as the stub server saw it.
class _CapturedRequest {
  _CapturedRequest(this.path, this.headers, this.body);

  final String path;
  final Map<String, String> headers;
  final String body;
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  final captured = <_CapturedRequest>[];
  late HttpServer server;
  late FakeCameraPicker camera;

  setUpAll(() async {
    // The camera has no hardware stand-in on the emulator, so the picker
    // platform is replaced. The capture file lands in the app cache directory
    // — the same place the real plugin writes one.
    camera = FakeCameraPicker(directory: await getTemporaryDirectory());
    ImagePickerPlatform.instance = camera;

    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final body = await utf8.decoder.bind(request).join();
      captured.add(
        _CapturedRequest(
          request.uri.path,
          {
            for (final name in ['authorization', 'content-type'])
              if (request.headers.value(name) != null)
                name: request.headers.value(name)!,
          },
          body,
        ),
      );
      request.response
        ..statusCode = 200
        ..headers.contentType = ContentType('text', 'event-stream', charset: 'utf-8');
      // `write` would latin1-encode and throw on the Arabic delta, so the SSE
      // frames go out as UTF-8 bytes.
      for (final frame in const [
        'data: {"choices":[{"delta":{"content":"مرحبا"}}]}\n\n',
        'data: {"choices":[{"delta":{"content":" بالعالم"}}]}\n\n',
        'data: [DONE]\n\n',
      ]) {
        request.response.add(utf8.encode(frame));
      }
      await request.response.close();
    });
  });

  tearDownAll(() async {
    await server.close(force: true);
    ImagePickerPlatform.instance = FakeCameraPicker();
  });

  /// Boots the production shell with a profile and image template pointing at
  /// the loopback stub, then returns the preferences it used.
  Future<SharedPreferences> seedAndLaunch(WidgetTester tester) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.clear();
    await prefs.setString(_kAppLocaleKey, 'en');

    final repo = SettingsRepository(
      secureStorage: const FlutterSecureStorage(aOptions: AndroidOptions()),
      prefs: prefs,
    );
    await repo.migrateToProfileSystem();
    await repo.restoreBuiltInItems();

    await repo.saveApiKey(const ApiKeyEntry(id: 'e2e-key', name: 'E2E stub'), 'e2e-secret');
    await repo.saveProfile(
      ProviderProfile(
        id: 'e2e-profile',
        name: 'E2E stub',
        providerType: ProviderType.openaiCompatible,
        apiKeyId: 'e2e-key',
        model: 'stub-model',
        visionModel: 'stub-vision',
        baseUrl: 'http://127.0.0.1:${server.port}/v1',
      ),
    );
    await repo.saveTemplate(
      const PromptTemplate(
        id: 'e2e-image-template',
        profileId: 'e2e-profile',
        name: 'E2E image',
        systemPrompt: 'Translate the text in the image to {{target_language}}.',
        supportsText: true,
        supportsImage: true,
      ),
    );
    await repo.setSelectedImageTemplateId('e2e-image-template');

    final container = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(JusoorApp(container: container));
    await settle(tester);
    return prefs;
  }

  testWidgets('E1: camera captures, translates immediately, and shows the photo',
      (tester) async {
    captured.clear();
    camera.requested.clear();
    await seedAndLaunch(tester);

    expect(find.byTooltip('Capture with camera'), findsOneWidget);
    await tester.tap(find.byTooltip('Capture with camera'));

    // Real HTTP against the loopback stub: pump until the stream lands.
    await pumpUntil(tester, () => find.text(_kTranslated).evaluate().isNotEmpty);

    // The camera was used, once, and no gallery pick happened.
    expect(camera.requested, [ImageSource.camera]);
    expect(find.byType(ImageThumbnail), findsOneWidget);
    expect(find.text(_kTranslated), findsOneWidget);

    // Exactly one request went out, it hit the chat endpoint with the vision
    // model, and the capture travelled inside it as a base64 PNG data URL.
    expect(captured, hasLength(1));
    final request = captured.single;
    expect(request.path, '/v1/chat/completions');
    expect(request.headers['authorization'], 'Bearer e2e-secret');
    expect(request.body, contains('"model":"stub-vision"'));
    expect(request.body, contains('data:image/png;base64,'));
    expect(request.body, contains(kTinyPngBase64.substring(0, 32)));
  });

  testWidgets('E2: gallery pick still waits for the Translate button',
      (tester) async {
    captured.clear();
    camera.requested.clear();
    await seedAndLaunch(tester);

    await tester.tap(find.byTooltip('Pick image'));
    await pumpUntil(tester, () => find.byType(ImageThumbnail).evaluate().isNotEmpty);

    expect(camera.requested, [ImageSource.gallery]);
    expect(captured, isEmpty);
  });
}

// ── Helpers ─────────────────────────────────────────────────────────────

/// pumpAndSettle with a short timeout so a stuck frame loop fails fast instead
/// of hanging for the default 10 minutes.
Future<void> settle(WidgetTester tester) => tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 15),
    );

/// Pumps frames until [done] is true, failing after [timeout].
Future<void> pumpUntil(
  WidgetTester tester,
  bool Function() done, {
  Duration timeout = const Duration(seconds: 30),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (done()) return;
    await tester.pump(const Duration(milliseconds: 100));
  }
  fail('Condition not met within $timeout');
}
