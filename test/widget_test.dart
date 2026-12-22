import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:llm_in_fabula/models/story_record.dart';
import 'package:llm_in_fabula/services/ai_story_generator.dart';
import 'package:llm_in_fabula/services/narrator_profiles.dart';
import 'package:llm_in_fabula/services/pcm_audio_utils.dart';
import 'package:llm_in_fabula/services/scene_assets.dart';
import 'package:llm_in_fabula/widgets/adaptive_dropdown_picker.dart';
import 'package:llm_in_fabula/widgets/narrator_story_box.dart';

void main() {
  group('StoryRecord parsing', () {
    test('parses structured ready story with audio', () {
      final record = StoryRecord.fromDynamic({
        'id': 'night_recap_123',
        'eventType': 'night_recap',
        'status': 'ready',
        'text': 'Dawn breaks softly over the quiet square.',
        'audioStatus': 'ready',
        'audioBase64': 'AAAA',
        'audioMime': 'audio/mpeg',
        'durationMs': 4200,
      });

      expect(record, isNotNull);
      expect(record!.id, 'night_recap_123');
      expect(record.isReady, isTrue);
      expect(record.isLoading, isFalse);
      expect(record.hasText, isTrue);
      expect(record.hasAudio, isTrue);
      expect(record.hasError, isFalse);
      expect(record.durationMs, 4200);
    });

    test('decouples failed audio from ready text', () {
      final record = StoryRecord.fromDynamic({
        'id': 'day_recap_456',
        'eventType': 'day_recap',
        'status': 'ready',
        'text': 'The village stands silent at dusk.',
        'audioStatus': 'failed',
        'audioBase64': null,
        'audioError': '429 quota',
      });

      expect(record, isNotNull);
      expect(record!.isReady, isTrue);
      expect(record.hasText, isTrue);
      expect(record.hasAudio, isFalse);
      expect(record.hasError, isFalse);
    });

    test('parses legacy plain strings and legacy warning strings safely', () {
      final legacyOk = StoryRecord.fromDynamic('Once upon a midnight dreary.');
      expect(legacyOk!.isReady, isTrue);
      expect(legacyOk.hasText, isTrue);
      expect(legacyOk.hasAudio, isFalse);

      final legacyErr = StoryRecord.fromDynamic('⚠️ Error generating story');
      expect(legacyErr!.hasError, isTrue);
    });
  });

  group('NarratorProfiles & AiStoryGenerator configuration', () {
    test('all 4 narrator personas have distinct voices, Piper backups, and demo assets', () {
      expect(NarratorProfiles.all.length, 4);
      final voices = NarratorProfiles.all.map((p) => p.voiceName).toSet();
      final piperVoices = NarratorProfiles.all.map((p) => p.piperVoiceId).toSet();
      final demos = NarratorProfiles.all.map((p) => p.demoAudioAsset).toSet();
      expect(voices.length, 4);
      expect(piperVoices.length, 4);
      expect(demos.length, 4);

      for (final p in NarratorProfiles.all) {
        expect(p.description.isNotEmpty, isTrue);
        expect(p.speechStyle.isNotEmpty, isTrue);
        expect(p.demoPhrase.isNotEmpty, isTrue);
        expect(p.demoAudioAsset.endsWith('.mp3'), isTrue);
        expect(p.piperVoiceId.contains('-medium'), isTrue);
        expect(p.piperRate, inInclusiveRange(0.85, 1.15));
      }

      expect(NarratorProfiles.resolve('Unknown').id, NarratorProfiles.defaultId);
    });

    test('uses only active non-deprecated Gemini text and TTS models', () {
      final textIds = AiStoryGenerator.textModels.map((e) => e.model).toList();
      final ttsIds = AiStoryGenerator.ttsModels.map((e) => e.model).toList();

      expect(textIds, isNotEmpty);
      expect(
        ttsIds,
        equals([
          'gemini-3.8-flash-tts',
          'gemini-3.8-flash-lite-tts',
          'gemini-3.1-flash-tts-preview',
        ]),
      );

      for (final m in [...textIds, ...ttsIds]) {
        expect(m, isNot(contains('2.5')), reason: '2.5 models are deprecated/retired');
        expect(m, isNot('gemini-3.6-flash'));
        expect(m, isNot('gemini-3.5-flash'));
      }

      // Ensure fast high-quota Flash-Lite models come first and gemini-3.8-flash never uses 'minimal'
      expect(textIds[0], 'gemini-3.5-flash-lite');
      expect(textIds[1], 'gemini-3.1-flash-lite');
      final flash38 = AiStoryGenerator.textModels.firstWhere((e) => e.model == 'gemini-3.8-flash');
      expect(flash38.thinkingLevel, isNot('minimal'));

      // Verify 3.1 TTS preview disables speechMetadata while 3.8 models enable it
      expect(AiStoryGenerator.ttsModels[0].useSpeechMetadata, isTrue);
      expect(AiStoryGenerator.ttsModels[1].useSpeechMetadata, isTrue);
      expect(AiStoryGenerator.ttsModels[2].useSpeechMetadata, isFalse);

      // Verify daily vs per-minute quota classification
      expect(
        AiStoryGenerator.isDailyQuotaError(
          429,
          'quotaId: GenerateRequestsPerDayPerProjectPerModel-FreeTier',
        ),
        isTrue,
      );
      expect(
        AiStoryGenerator.isDailyQuotaError(
          429,
          'quotaId: GenerateRequestsPerMinutePerProjectPerModel-FreeTier',
        ),
        isFalse,
      );
      expect(AiStoryGenerator.isDailyQuotaError(503, 'PerDay'), isFalse);
    });

    test('builds action-rich, role-secret prompts and enforces victim name aloud', () {
      final profile = NarratorProfiles.resolve('Dark Wizard');
      final players = {
        'u1': {'name': 'Alice', 'role': 'Werewolf', 'alive': true},
        'u2': {'name': 'Bob', 'role': 'Farmer', 'alive': false},
        'u3': {'name': 'Elena', 'role': 'Doctor', 'alive': true},
        'u4': {'name': 'Marco', 'role': 'Seer', 'alive': true},
      };

      final introPrompt = AiStoryGenerator.buildStoryPrompt(
        eventType: 'intro',
        profile: profile,
        players: players,
        nightResult: 'nobody',
        dayResult: 'nobody',
        gameRules: {'Wolves': 1, 'Doctors': 1, 'Seers': 1, 'Medium': 0},
      );
      expect(introPrompt, contains('1 Werewolf'));
      expect(introPrompt, contains('1 Doctor'));
      expect(introPrompt, contains('1 Seer'));

      final nightPrompt = AiStoryGenerator.buildStoryPrompt(
        eventType: 'night_recap',
        profile: profile,
        players: players,
        nightResult: 'u2',
        dayResult: 'nobody',
        nightActions: {
          'werewolves': {'u1': 'u2'},
          'doctor': {'u3': 'u4'},
          'seer': {'u4': 'u1'},
        },
      );
      expect(nightPrompt, contains('Bob'));
      expect(nightPrompt, contains('Doctor'));
      expect(nightPrompt, contains('Seer'));
      expect(nightPrompt, isNot(contains('brutally killed')));
      expect(nightPrompt, isNot(contains('crime scene')));
      expect(nightPrompt, contains('Dark Wizard'));

      // Verify programmatic victim-name guarantee if LLM ever omits the name
      final guarded = AiStoryGenerator.ensureOutcomeMentioned(
        text: 'Shadows crept across the silent village before dawn.',
        eventType: 'night_recap',
        victimName: 'Bob',
      );
      expect(guarded, contains('Bob'));

      final unchanged = AiStoryGenerator.ensureOutcomeMentioned(
        text: 'Dawn fell cold as Bob was lost in the night.',
        eventType: 'night_recap',
        victimName: 'Bob',
      );
      expect(unchanged, 'Dawn fell cold as Bob was lost in the night.');

      final dayPrompt = AiStoryGenerator.buildStoryPrompt(
        eventType: 'day_recap',
        profile: profile,
        players: players,
        nightResult: 'nobody',
        dayResult: 'u2',
        hadPyreRunoff: true,
      );
      expect(dayPrompt, contains('Bob'));
      expect(dayPrompt, contains('Pyre runoff'));
      expect(dayPrompt, isNot(contains('dramatic execution')));
      expect(dayPrompt, contains('NEVER reveal'));
    });
  });

  group('PcmAudioUtils', () {
    test('parses 24kHz WAV, raw PCM, and downsamples cleanly to 12kHz WAV', () {
      const sr = 24000;
      final pcm = Int16List(sr); // 1 second
      for (int i = 0; i < sr; i++) {
        pcm[i] = (math.sin(2 * math.pi * 440 * i / sr) * 12000).round();
      }
      final wav = PcmAudioUtils.buildWav(pcm, sr);

      final parsedWav = PcmAudioUtils.parseWavOrPcm(wav, 'audio/wav');
      expect(parsedWav.sampleRate, 24000);
      expect(parsedWav.durationMs, 1000);
      expect(parsedWav.samples.length, 24000);

      // Raw PCM (no header)
      final rawPcm = wav.sublist(44);
      final parsedRaw = PcmAudioUtils.parseWavOrPcm(rawPcm, 'audio/L16;codec=pcm;rate=24000');
      expect(parsedRaw.sampleRate, 24000);
      expect(parsedRaw.durationMs, 1000);

      final compact = PcmAudioUtils.downsampleToCompactWav(wav, 'audio/wav');
      expect(compact.mimeType, 'audio/wav');
      expect(compact.durationMs, 1000);
      final compactBytes = base64Decode(compact.base64);
      expect(compactBytes.length, lessThan(wav.length * 0.55));
      expect(String.fromCharCodes(compactBytes.sublist(0, 4)), 'RIFF');
    });
  });

  group('NarratorStoryBox widget', () {
    testWidgets('shows writing spinner when null and audio spinner when audio_generating',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: NarratorStoryBox(
              narratorId: 'Oracle',
              story: null,
              backgroundColor: Color(0xFF022F40),
              foregroundColor: Colors.white,
              isGeneratingLocal: true,
            ),
          ),
        ),
      );

      expect(find.text('The narrator is writing...'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: NarratorStoryBox(
              narratorId: 'Oracle',
              story: StoryRecord(
                id: 's1',
                eventType: 'night_recap',
                status: 'audio_generating',
                text: 'A chill wind swept the valley.',
                audioStatus: 'generating',
                audioBase64: null,
                audioMime: 'audio/mpeg',
              ),
              backgroundColor: Color(0xFF022F40),
              foregroundColor: Colors.white,
            ),
          ),
        ),
      );

      expect(find.text('The narrator is clearing their throat...'), findsOneWidget);
    });

    testWidgets('shows Retry icon for host on error and hides it for non-host', (tester) async {
      bool retried = false;
      const errStory = StoryRecord(
        id: 'err_1',
        eventType: 'night_recap',
        status: 'error',
        text: 'The narrator was momentarily lost for words...',
        audioStatus: 'failed',
        audioBase64: null,
        audioMime: 'audio/mpeg',
        error: 'timeout',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: NarratorStoryBox(
              narratorId: 'Old folk',
              story: errStory,
              backgroundColor: const Color(0xFF022F40),
              foregroundColor: Colors.white,
              isHost: true,
              onRetry: () => retried = true,
            ),
          ),
        ),
      );

      expect(find.byIcon(Icons.refresh), findsOneWidget);
      await tester.tap(find.byIcon(Icons.refresh));
      expect(retried, isTrue);

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: NarratorStoryBox(
              narratorId: 'Old folk',
              story: errStory,
              backgroundColor: Color(0xFF022F40),
              foregroundColor: Colors.white,
              isHost: false,
            ),
          ),
        ),
      );
      expect(find.byIcon(Icons.refresh), findsNothing);
    });

    testWidgets('displays text via typewriter even when audioStatus is failed', (tester) async {
      const readyNoAudio = StoryRecord(
        id: 'ok_no_audio',
        eventType: 'night_recap',
        status: 'ready',
        text: 'Dawn arrives.',
        audioStatus: 'failed',
        audioBase64: null,
        audioMime: 'audio/mpeg',
      );

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: NarratorStoryBox(
              narratorId: 'Bard storyteller',
              story: readyNoAudio,
              backgroundColor: Color(0xFF022F40),
              foregroundColor: Colors.white,
            ),
          ),
        ),
      );

      await tester.pump(const Duration(seconds: 2));
      expect(find.text('Dawn arrives.'), findsOneWidget);
      expect(find.byIcon(Icons.hearing_disabled), findsOneWidget);
    });
  });

  group('AdaptiveNumberPicker widget', () {
    testWidgets('stays compact for 1-digit values and expands cleanly for 2-digit values',
        (tester) async {
      int selected = 4;
      final options = List<int>.generate(27, (i) => i + 4); // 4..30

      Widget buildTestApp(StateSetter? outerSetState) {
        return MaterialApp(
          home: Scaffold(
            body: Center(
              child: StatefulBuilder(
                builder: (context, setState) {
                  return AdaptiveNumberPicker(
                    value: selected,
                    options: options,
                    onChanged: (val) {
                      if (val != null) {
                        setState(() => selected = val);
                      }
                    },
                  );
                },
              ),
            ),
          ),
        );
      }

      await tester.pumpWidget(buildTestApp(null));

      // Single digit "4" stays compact (56px wide)
      final compactSize = tester.getSize(find.byType(AdaptiveNumberPicker));
      expect(compactSize.width, 56.0);
      expect(compactSize.height, 44.0);

      // Open dropdown menu from compact state, verify "10" and scroll to "30"
      await tester.tap(find.byType(DropdownButton<int>));
      await tester.pumpAndSettle();

      final menuScrollable = find.byType(Scrollable).last;
      final tenInMenu = find.text('10').last;
      expect(tenInMenu, findsOneWidget);
      expect(tester.getSize(tenInMenu).height, lessThan(28.0));

      await tester.scrollUntilVisible(
        find.text('30'),
        240,
        scrollable: menuScrollable,
      );
      await tester.pumpAndSettle();

      // Verify "30" inside popup renders on a single line (no vertical wrap)
      final thirtyInMenu = find.text('30').last;
      final menuTextSize = tester.getSize(thirtyInMenu);
      expect(menuTextSize.height, lessThan(28.0));

      await tester.tap(thirtyInMenu);
      await tester.pumpAndSettle();

      // After selecting 30, container smoothly expands to 78px and keeps "30" on 1 line
      expect(selected, 30);
      final expandedSize = tester.getSize(find.byType(AdaptiveNumberPicker));
      expect(expandedSize.width, 78.0);

      final selectedTextFinder = find.descendant(
        of: find.byType(AdaptiveNumberPicker),
        matching: find.text('30'),
      );
      expect(selectedTextFinder, findsOneWidget);
      final selectedTextWidget = tester.widget<Text>(selectedTextFinder);
      expect(selectedTextWidget.maxLines, 1);
      expect(selectedTextWidget.softWrap, isFalse);
      expect(tester.getSize(selectedTextFinder).height, lessThan(28.0));

      // Re-selecting a single digit shrinks back to 56px
      await tester.tap(find.byType(DropdownButton<int>));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('4'),
        -240,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('4').last);
      await tester.pumpAndSettle();

      expect(selected, 4);
      expect(tester.getSize(find.byType(AdaptiveNumberPicker)).width, 56.0);
    });

    test('widthForValue scales predictably by digit count', () {
      expect(AdaptiveNumberPicker.widthForValue(4), 56.0);
      expect(AdaptiveNumberPicker.widthForValue(9), 56.0);
      expect(AdaptiveNumberPicker.widthForValue(10), 78.0);
      expect(AdaptiveNumberPicker.widthForValue(30), 78.0);
      expect(AdaptiveNumberPicker.widthForValue(100), 92.0);
    });
  });

  group('SceneAssets synchronized pool', () {
    test('all 13 scene assets exist on disk and replace legacy watermarked assets', () {
      expect(SceneAssets.introPool.length, 3);
      expect(SceneAssets.nightRecapPool.length, 3);
      expect(SceneAssets.discussionPool.length, 3);
      expect(SceneAssets.votingEliminatedPool.length, 2);
      expect(SceneAssets.votingSparedPool.length, 2);
      expect(SceneAssets.allAssets.length, 13);

      for (final assetPath in SceneAssets.allAssets) {
        expect(
          File(assetPath).existsSync(),
          isTrue,
          reason: 'Expected bundled scene asset to exist: $assetPath',
        );
      }

      for (final legacyPath in const [
        'assets/images/screen_intro.jpg',
        'assets/images/tonight.png',
        'assets/images/discussion.png',
        'assets/images/result.png',
      ]) {
        expect(SceneAssets.allAssets, isNot(contains(legacyPath)));
      }
    });

    test('is deterministic per room/seed and yields independent combinations across matches', () {
      final roomData = {'sceneSeed': 987654321, 'roundNumber': 1, 'day_result': 'player_1'};

      final first = SceneAssets.resolveForRoom(
        phase: ScenePhase.nightRecap,
        roomData: roomData,
        roomId: 'ABCD',
      );
      final second = SceneAssets.resolveForRoom(
        phase: ScenePhase.nightRecap,
        roomData: roomData,
        roomId: 'ABCD',
      );
      expect(first, equals(second));

      // Verify independent phase combinations across many matches
      final combos = <String>{};
      for (int seed = 1; seed <= 250; seed++) {
        final intro = SceneAssets.assetForPhase(phase: ScenePhase.intro, seed: seed);
        final night = SceneAssets.assetForPhase(phase: ScenePhase.nightRecap, seed: seed);
        final disc = SceneAssets.assetForPhase(phase: ScenePhase.discussion, seed: seed);
        final elim = SceneAssets.assetForPhase(
          phase: ScenePhase.votingResult,
          seed: seed,
          dayResult: 'victim_uid',
        );
        final spared = SceneAssets.assetForPhase(
          phase: ScenePhase.votingResult,
          seed: seed,
          dayResult: 'nobody',
        );
        combos.add('$intro|$night|$disc|$elim|$spared');
      }
      expect(combos.length, greaterThan(40));
    });

    test('rotates without back-to-back repeats across rounds and respects voting outcome', () {
      const seed = 424242;
      final nights = {
        SceneAssets.assetForPhase(phase: ScenePhase.nightRecap, seed: seed, round: 1),
        SceneAssets.assetForPhase(phase: ScenePhase.nightRecap, seed: seed, round: 2),
        SceneAssets.assetForPhase(phase: ScenePhase.nightRecap, seed: seed, round: 3),
      };
      expect(nights.length, 3);

      final discussions = {
        SceneAssets.assetForPhase(phase: ScenePhase.discussion, seed: seed, round: 1),
        SceneAssets.assetForPhase(phase: ScenePhase.discussion, seed: seed, round: 2),
        SceneAssets.assetForPhase(phase: ScenePhase.discussion, seed: seed, round: 3),
      };
      expect(discussions.length, 3);

      final eliminatedRounds = {
        SceneAssets.assetForPhase(
          phase: ScenePhase.votingResult,
          seed: seed,
          round: 1,
          dayResult: 'u_victim',
        ),
        SceneAssets.assetForPhase(
          phase: ScenePhase.votingResult,
          seed: seed,
          round: 2,
          dayResult: 'u_victim',
        ),
      };
      expect(eliminatedRounds.length, 2);
      for (final path in eliminatedRounds) {
        expect(SceneAssets.votingEliminatedPool, contains(path));
      }

      final sparedRounds = {
        SceneAssets.assetForPhase(
          phase: ScenePhase.votingResult,
          seed: seed,
          round: 1,
          dayResult: 'nobody',
        ),
        SceneAssets.assetForPhase(
          phase: ScenePhase.votingResult,
          seed: seed,
          round: 2,
          dayResult: 'nobody',
        ),
      };
      expect(sparedRounds.length, 2);
      for (final path in sparedRounds) {
        expect(SceneAssets.votingSparedPool, contains(path));
      }

      // Missing seed falls back deterministically to roomId hash
      final fallbackA = SceneAssets.resolveForRoom(
        phase: ScenePhase.intro,
        roomData: const {},
        roomId: 'WOLF',
      );
      final fallbackB = SceneAssets.resolveForRoom(
        phase: ScenePhase.intro,
        roomData: const {},
        roomId: 'WOLF',
      );
      expect(fallbackA, equals(fallbackB));
      expect(SceneAssets.introPool, contains(fallbackA));
    });
  });
}
