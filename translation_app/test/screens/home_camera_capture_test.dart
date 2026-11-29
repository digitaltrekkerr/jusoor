import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:translation_app/l10n/app_localizations.dart';
import 'package:translation_app/providers/settings_provider.dart';
import 'package:translation_app/providers/translation_provider.dart';
import 'package:translation_app/screens/home_screen.dart';
import 'package:translation_app/widgets/image_thumbnail.dart';
import 'package:translation_core/translation_core.dart';

import '../support/fake_camera.dart';

/// Records every request and reports success, so a test can assert what the
/// screen decided to send without any network or profile configuration.
class _RecordingTranslationNotifier extends TranslationNotifier {
  final List<TranslationRequest> requests = [];

  @override
  TranslationState build() => const TranslationIdle();

  @override
  Future<void> translate(TranslationRequest request) async {
    requests.add(request);
    state = const TranslationDone('translated', 'fake-model', 1);
  }
}

Future<_RecordingTranslationNotifier> _pumpHome(WidgetTester tester) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final notifier = _RecordingTranslationNotifier();
  final container = ProviderContainer(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      translationProvider.overrideWith(() => notifier),
    ],
  );
  addTearDown(container.dispose);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const Scaffold(body: HomeScreen()),
      ),
    ),
  );
  await tester.pump(const Duration(seconds: 1));
  return notifier;
}

void main() {
  late FakeCameraPicker camera;

  setUp(() {
    camera = FakeCameraPicker();
    ImagePickerPlatform.instance = camera;
  });

  testWidgets('camera capture translates immediately with the image attached',
      (tester) async {
    final notifier = await _pumpHome(tester);

    // Image decode and file IO are real async work: hand them the real event
    // loop, then pump the frames they schedule.
    await tester.runAsync(() async {
      await tester.tap(find.byTooltip('Capture with camera'));
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await tester.pumpAndSettle();

    expect(camera.requested, [ImageSource.camera]);
    expect(notifier.requests, hasLength(1));
    final request = notifier.requests.single;
    expect(request.imageBase64, isNotEmpty);
    expect(request.imageMimeType, 'image/png');
    // The capture is shown in the input area and the output carries the
    // result, so the user sees the photo and its translation on one screen.
    expect(find.byType(ImageThumbnail), findsOneWidget);
    expect(find.text('translated'), findsOneWidget);
  });

  testWidgets('gallery pick loads the image but waits for Translate',
      (tester) async {
    final notifier = await _pumpHome(tester);

    await tester.runAsync(() async {
      await tester.tap(find.byTooltip('Pick image'));
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await tester.pumpAndSettle();

    expect(camera.requested, [ImageSource.gallery]);
    expect(find.byType(ImageThumbnail), findsOneWidget);
    expect(notifier.requests, isEmpty);
  });
}
