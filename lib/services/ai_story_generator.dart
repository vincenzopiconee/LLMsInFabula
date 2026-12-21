import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:firebase_database/firebase_database.dart';
import 'package:http/http.dart' as http;
import '../models/story_record.dart';
import 'narrator_profiles.dart';
import 'pcm_audio_utils.dart';
import 'tts_manager.dart';

class AiStoryGenerator {
  final DatabaseReference roomRef;
  final http.Client _httpClient;

  static const String _geminiApiKey = String.fromEnvironment('GEMINI_API_KEY');

  /// Active, non-deprecated Free Tier text models ordered with fast, high-quota
  /// Flash-Lite models (~1s latency, ~500 RPD each) first to avoid `503`/timeout
  /// waits on overloaded preview/flagship tiers.
  static const List<({String model, String? thinkingLevel, int timeoutSec})>
      textModels = [
    (model: 'gemini-3.5-flash-lite', thinkingLevel: null, timeoutSec: 10),
    (model: 'gemini-3.1-flash-lite', thinkingLevel: null, timeoutSec: 10),
    (model: 'gemini-flash-lite-latest', thinkingLevel: null, timeoutSec: 10),
    (model: 'gemini-3-flash-preview', thinkingLevel: 'minimal', timeoutSec: 8),
    (model: 'gemini-helium', thinkingLevel: 'minimal', timeoutSec: 8),
    (model: 'gemini-3.8-flash', thinkingLevel: 'low', timeoutSec: 8),
  ];

  /// Active, non-deprecated Free Tier native Gemini TTS models (3 × 10 RPD =
  /// 30 free studio-voice stories/day). Piper WASM is ONLY invoked as a 4th
  /// backup if all 3 Gemini models fail or exhaust their daily quota.
  static const List<({String model, bool useSpeechMetadata})> ttsModels = [
    (model: 'gemini-3.8-flash-tts', useSpeechMetadata: true),
    (model: 'gemini-3.8-flash-lite-tts', useSpeechMetadata: true),
    (model: 'gemini-3.1-flash-tts-preview', useSpeechMetadata: false),
  ];

  /// Tracks Gemini TTS models that have already hit their daily Free Tier cap
  /// (`GenerateRequestsPerDay`) today so later stories skip straight to models
  /// with remaining quota instead of firing redundant 429 requests.
  static String _exhaustedDayKey = '';
  static final Set<String> _dailyExhaustedTtsModels = <String>{};

  static String _currentUtcDayKey() {
    final now = DateTime.now().toUtc();
    return '${now.year}-${now.month}-${now.day}';
  }

  static bool isDailyQuotaError(int statusCode, String responseBody) {
    if (statusCode != 429) return false;
    final lower = responseBody.toLowerCase();
    return lower.contains('perday') ||
        lower.contains('per day') ||
        lower.contains('requestsperday');
  }

  static void resetDailyQuotaCache() {
    _exhaustedDayKey = '';
    _dailyExhaustedTtsModels.clear();
  }

  static const List<Map<String, String>> _safetySettings = [
    {
      'category': 'HARM_CATEGORY_DANGEROUS_CONTENT',
      'threshold': 'BLOCK_ONLY_HIGH',
    },
    {
      'category': 'HARM_CATEGORY_HARASSMENT',
      'threshold': 'BLOCK_ONLY_HIGH',
    },
    {
      'category': 'HARM_CATEGORY_HATE_SPEECH',
      'threshold': 'BLOCK_ONLY_HIGH',
    },
    {
      'category': 'HARM_CATEGORY_SEXUALLY_EXPLICIT',
      'threshold': 'BLOCK_ONLY_HIGH',
    },
  ];

  static const Duration _ttsTimeout = Duration(seconds: 22);

  AiStoryGenerator(this.roomRef, {http.Client? httpClient})
      : _httpClient = httpClient ?? http.Client();

  static String slotForEvent(String eventType) {
    if (eventType == 'intro') return 'intro';
    if (eventType == 'ending' ||
        eventType == 'victory_werewolves' ||
        eventType == 'victory_farmers') {
      return 'ending';
    }
    return 'current_story';
  }

  /// Clears only the audio blob from a completed story slot (e.g. leaving Intro)
  /// so non-story screens never re-download audio payloads.
  static Future<void> clearSlotAudio(DatabaseReference roomRef, String slot) async {
    try {
      await roomRef.child('generated_stories/$slot/audioBase64').remove();
    } catch (_) {}
  }

  /// Clears the transient `current_story` slot cleanly between game phases.
  static Future<void> clearCurrentStory(DatabaseReference roomRef) async {
    try {
      await roomRef.child('generated_stories/current_story').remove();
    } catch (_) {}
  }

  /// Resolves the victim's player name for `night_recap` or `day_recap`, or null
  /// if no player was eliminated.
  static String? resolveEliminatedName({
    required String eventType,
    required Map<dynamic, dynamic> players,
    required String nightResult,
    required String dayResult,
  }) {
    String? targetUid;
    if (eventType == 'night_recap' &&
        nightResult != 'nobody' &&
        nightResult != 'saved' &&
        nightResult.isNotEmpty) {
      targetUid = nightResult;
    } else if (eventType == 'day_recap' &&
        dayResult != 'nobody' &&
        dayResult.isNotEmpty) {
      targetUid = dayResult;
    }
    if (targetUid == null) return null;
    final victimData = players[targetUid];
    if (victimData is Map) {
      final rawName = victimData['name']?.toString().trim();
      if (rawName != null && rawName.isNotEmpty) return rawName;
    }
    return null;
  }

  /// Guarantees that when someone dies during the night or day vote, their exact
  /// name is always present in the final spoken narration.
  static String ensureOutcomeMentioned({
    required String text,
    required String eventType,
    required String? victimName,
  }) {
    if (victimName == null || victimName.isEmpty) return text;
    if (text.toLowerCase().contains(victimName.toLowerCase())) return text;

    if (eventType == 'night_recap') {
      return 'Tragedy struck in the night: $victimName has died. $text';
    }
    if (eventType == 'day_recap') {
      return 'The village has spoken: $victimName has been eliminated. $text';
    }
    return text;
  }

  /// Builds a rich, role-secret prompt describing all performed actions and
  /// explicitly requiring the narrator to name eliminated players out loud.
  static String buildStoryPrompt({
    required String eventType,
    required NarratorProfile profile,
    required Map<dynamic, dynamic> players,
    required String nightResult,
    required String dayResult,
    Map<dynamic, dynamic> nightActions = const {},
    Map<dynamic, dynamic> gameRules = const {},
    bool hadPyreRunoff = false,
  }) {
    final statusBuffer = StringBuffer('PLAYER LIST:\n');
    int activeCount = 0;
    players.forEach((key, value) {
      if (value is Map) {
        final name = value['name'] ?? 'Unknown';
        final role = value['role'] ?? 'Unknown';
        final isAlive = value['alive'] == true;
        if (role != 'Spectator' && role != 'Narrator') {
          activeCount++;
          statusBuffer.writeln(
            '- $name ($role) [${isAlive ? 'ALIVE' : 'DEAD'}]',
          );
        }
      }
    });

    final victimName = resolveEliminatedName(
      eventType: eventType,
      players: players,
      nightResult: nightResult,
      dayResult: dayResult,
    );

    final actionSummary = StringBuffer();
    String task = '';

    switch (eventType) {
      case 'intro':
        final int wolves = _toInt(gameRules['Wolves']);
        final int doctors = _toInt(gameRules['Doctors']);
        final int seers = _toInt(gameRules['Seers']);
        final int mediums = _toInt(gameRules['Medium']);
        final int farmers =
            (activeCount - wolves - doctors - seers - mediums).clamp(0, 99);

        final roleParts = <String>[];
        if (wolves > 0) roleParts.add('$wolves Werewolf${wolves > 1 ? 's' : ''}');
        if (doctors > 0) roleParts.add('$doctors Doctor${doctors > 1 ? 's' : ''}');
        if (seers > 0) roleParts.add('$seers Seer${seers > 1 ? 's' : ''}');
        if (mediums > 0) roleParts.add('$mediums Medium${mediums > 1 ? 's' : ''}');
        if (farmers > 0) roleParts.add('$farmers Farmer${farmers > 1 ? 's' : ''}');

        if (roleParts.isNotEmpty) {
          actionSummary.writeln(
            'ROLES HIDDEN IN THIS MATCH: ${roleParts.join(', ')}.',
          );
        }
        task =
            'It is the very first night. Introduce the village and the looming mystery. No one has died yet. Clearly introduce the forces and roles hidden among the villagers (${roleParts.isNotEmpty ? roleParts.join(', ') : 'Werewolves and Villagers'}) and hint at the secret actions they will take in the dark, WITHOUT ever revealing which player holds which role.';
        break;

      case 'night_recap':
        final bool wolvesActed = _hasEntries(nightActions['werewolves']);
        final bool doctorActed = _hasEntries(nightActions['doctor']);
        final bool seerActed = _hasSeerAction(nightActions['seer']);
        final bool mediumActed = _hasEntries(nightActions['medium']);

        actionSummary.writeln(
          'NIGHT ACTIONS PERFORMED (describe every action below atmospherically, keeping all player identities, roles, and private discoveries 100% SECRET):',
        );

        if (nightResult == 'saved') {
          actionSummary.writeln(
            '- Werewolves prowled and attacked a villager in the dark.',
          );
          actionSummary.writeln(
            '- The Doctor guarded the exact victim in time and SAVED them — nobody died tonight!',
          );
        } else if (victimName != null) {
          actionSummary.writeln(
            '- Werewolves hunted in the night and KILLED $victimName.',
          );
          if (doctorActed) {
            actionSummary.writeln(
              '- The Doctor kept silent vigil over another villager, unable to reach $victimName in time.',
            );
          }
        } else {
          if (wolvesActed) {
            actionSummary.writeln(
              '- Werewolves stirred in the shadows, yet no villager fell tonight.',
            );
          }
          if (doctorActed) {
            actionSummary.writeln(
              '- The Doctor watched quietly over a home in the village.',
            );
          }
        }

        if (seerActed) {
          actionSummary.writeln(
            '- The Seer woke in secret and peered into the shadows to investigate a villager\'s true nature (do NOT reveal who was inspected or what was discovered).',
          );
        }
        if (mediumActed) {
          actionSummary.writeln(
            '- The Medium listened beyond the veil to spirits of the departed (do NOT reveal who was contacted or what was revealed).',
          );
        }
        actionSummary.writeln(
          '- Meanwhile, the other villagers lay restless behind locked doors.',
        );

        if (nightResult == 'saved') {
          task =
              'It is morning. Weave EVERY night action listed above into your story. MANDATORY: clearly announce out loud that the wolves attacked, the Doctor protected their target in time, and NO ONE DIED last night. Never reveal who the Doctor is, who was targeted, or any player\'s role.';
        } else if (victimName != null) {
          task =
              'It is morning. Weave EVERY night action listed above into your story. MANDATORY: you MUST clearly say out loud the exact name "$victimName" and announce unmistakably that $victimName died during the night at the hands of the wolves. Describe the eerie morning discovery without graphic gore. Never reveal $victimName\'s secret role, the identities of the wolves, or who performed any secret night action.';
        } else {
          task =
              'It is morning. Weave EVERY night action listed above into your story. MANDATORY: clearly announce out loud that NO ONE DIED during the night, though suspicion lingers in the morning air. Never reveal any player\'s role.';
        }
        break;

      case 'day_recap':
        if (hadPyreRunoff) {
          actionSummary.writeln(
            'DAY ACTIONS PERFORMED: The village debated fiercely, tied in the first ballot, and held a tense final Pyre runoff vote.',
          );
        } else {
          actionSummary.writeln(
            'DAY ACTIONS PERFORMED: The village gathered in the square, debated suspicions, and cast their votes.',
          );
        }

        if (victimName == null) {
          task =
              'Describe the tense village vote. MANDATORY: clearly announce out loud that the vote ended in a tie or hesitation and NO ONE WAS ELIMINATED today. Tension deepens as night returns.';
        } else {
          task =
              'Describe the tense village debate and vote. MANDATORY: you MUST clearly say out loud the exact name "$victimName" and announce unmistakably that the village voted to condemn and eliminate $victimName at the pyre. Keep the tone solemn and dramatic without graphic detail, and NEVER reveal $victimName\'s secret role.';
        }
        break;

      case 'ending':
      case 'victory_werewolves':
        task =
            'THE WEREWOLVES HAVE WON! They now outnumber or have eliminated the villagers. Describe the dramatic fall of the village into shadow and explicitly read aloud the names of the victorious werewolves.';
        break;

      case 'victory_farmers':
        task =
            'THE VILLAGERS HAVE WON! The last werewolf has been uncovered and banished. Describe dawn breaking over the safe village and explicitly read aloud the names of the winning villagers and their roles.';
        break;
    }

    return '''
You are the Narrator of a tabletop "Werewolf" (Lupus in Fabula) party game. Always speak in English.

NARRATOR PERSONA: ${profile.id}
NARRATION STYLE INSTRUCTION: ${profile.description}

${statusBuffer.toString()}
${actionSummary.isNotEmpty ? '${actionSummary.toString()}\n' : ''}EVENT TO NARRATE:
$task

Write a vivid spoken narration (55 to 85 words). Be engaging and immersive according to your persona.
Write plain prose only: no bullet points, no markdown, no asterisks, no underscores, no emojis, and no bracketed stage directions.
Remember that each player's secret role (even if dead) MUST remain hidden unless this is a victory ending.
Remember that WHO performed secret night actions (Seer, Doctor, Medium, Werewolves) and WHAT the Seer or Medium discovered MUST NEVER be revealed.
Use clear, natural English meant to be spoken aloud to all players.
''';
  }

  /// Generates both the story prose AND a single compressed studio-quality TTS
  /// MP3 on the Host, writing both atomically to Firebase RTDB so every browser
  /// receives and plays the exact same narration.
  Future<void> generateStory(
    String eventType, {
    bool forceRetry = false,
  }) async {
    final targetNode = slotForEvent(eventType);
    final slotRef = roomRef.child('generated_stories/$targetNode');
    final storyId = '${eventType}_${DateTime.now().millisecondsSinceEpoch}';

    try {
      final snapshot = await roomRef.get();
      if (!snapshot.exists || snapshot.value is! Map) return;

      final data = snapshot.value as Map;
      final existingStories = data['generated_stories'] as Map?;
      final existingRecord = StoryRecord.fromDynamic(
        existingStories?[targetNode],
        fallbackSlot: targetNode,
      );

      if (!forceRetry &&
          existingRecord != null &&
          (existingRecord.isLoading || existingRecord.isReady)) {
        return;
      }

      if (_geminiApiKey.isEmpty) {
        throw Exception(
          'GEMINI_API_KEY is not configured. Supply it via --dart-define-from-file=.env',
        );
      }

      final playersRaw = data['players'];
      final Map<dynamic, dynamic> players =
          (playersRaw is Map) ? playersRaw : {};
      final nightResult = data['night_result']?.toString() ?? 'nobody';
      final dayResult = data['day_result']?.toString() ?? 'nobody';
      final nightActions =
          (data['night_actions'] is Map) ? (data['night_actions'] as Map) : {};
      final hadPyreRunoff = _hasEntries(data['pyre_votes']);
      final settings = data['settings'] as Map? ?? {};
      final gameRules =
          (settings['gameRules'] is Map) ? (settings['gameRules'] as Map) : {};
      final narratorId =
          settings['llmNarrator']?.toString() ?? NarratorProfiles.defaultId;
      final profile = NarratorProfiles.resolve(narratorId);

      // 1. Lock the slot & clear any legacy narrator_error key
      await roomRef.child('generated_stories').update({
        'narrator_error': null,
        targetNode: {
          'id': storyId,
          'eventType': eventType,
          'status': 'generating',
          'audioStatus': 'generating',
          'text': null,
          'audioBase64': null,
          'audioMime': null,
          'durationMs': null,
          'error': null,
          'audioError': null,
          'updatedAt': ServerValue.timestamp,
        },
      });

      // 2. Generate story text across fast active Free Tier text cascade
      final prompt = buildStoryPrompt(
        eventType: eventType,
        profile: profile,
        players: players,
        nightResult: nightResult,
        dayResult: dayResult,
        nightActions: nightActions,
        gameRules: gameRules,
        hadPyreRunoff: hadPyreRunoff,
      );

      final textResult = await _generateTextWithCascade(prompt);
      final victimName = resolveEliminatedName(
        eventType: eventType,
        players: players,
        nightResult: nightResult,
        dayResult: dayResult,
      );
      final finalText = ensureOutcomeMentioned(
        text: textResult.text,
        eventType: eventType,
        victimName: victimName,
      );

      // Immediately persist prose so clients transition to "clearing their throat..."
      await slotRef.update({
        'status': 'audio_generating',
        'audioStatus': 'generating',
        'text': finalText,
        'modelUsed': textResult.model,
        'error': null,
        'updatedAt': ServerValue.timestamp,
      });

      // 3. Synthesize studio-quality audio ONCE and broadcast compressed MP3.
      // Primary: all 3 Gemini Native TTS models (30 free stories/day).
      // Strictly backup: local Host Piper WASM neural TTS if all 3 Gemini TTS models fail/hit daily quota.
      try {
        EncodedAudio? encoded;
        String usedTtsModel = '';
        Object? geminiTtsError;

        try {
          final ttsResult = await _generateTtsWithCascade(
            finalText,
            profile,
            ignoreDailyCache: forceRetry,
          );
          encoded = await ttsManager.encodeForBroadcast(
            ttsResult.bytes,
            ttsResult.mimeType,
          );
          usedTtsModel = ttsResult.model;
        } catch (err) {
          geminiTtsError = err;
          // ignore: avoid_print
          print(
            '[AiStoryGenerator] All Gemini TTS models unavailable ($err). Activating backup Piper WASM TTS...',
          );
          final backup = await ttsManager
              .synthesizeBackupPiperAudio(text: finalText, profile: profile)
              .timeout(const Duration(seconds: 75), onTimeout: () => null);
          if (backup != null && backup.base64.isNotEmpty) {
            encoded = backup;
            usedTtsModel = 'piper-wasm:${profile.piperVoiceId}';
          }
        }

        if (encoded != null && encoded.base64.isNotEmpty) {
          await slotRef.update({
            'status': 'ready',
            'audioStatus': 'ready',
            'audioBase64': encoded.base64,
            'audioMime': encoded.mimeType,
            'durationMs': encoded.durationMs,
            'ttsModelUsed': usedTtsModel,
            'audioError': null,
            'updatedAt': ServerValue.timestamp,
          });
        } else {
          throw geminiTtsError ?? Exception('Both Gemini TTS and Piper backup failed');
        }
      } catch (ttsErr, ttsStack) {
        // Decoupled failure: text STILL displays cleanly and never blocks the game!
        // ignore: avoid_print
        print('[AiStoryGenerator] ⚠️ TTS failed for "$eventType": $ttsErr');
        // ignore: avoid_print
        print('[AiStoryGenerator] TTS StackTrace: $ttsStack');

        await slotRef.update({
          'status': 'ready',
          'audioStatus': 'failed',
          'audioBase64': null,
          'audioError': ttsErr.toString(),
          'updatedAt': ServerValue.timestamp,
        });
      }
    } catch (e, stackTrace) {
      // ignore: avoid_print
      print('[AiStoryGenerator] ❌ ERROR generating story for "$eventType": $e');
      // ignore: avoid_print
      print('[AiStoryGenerator] StackTrace: $stackTrace');

      await slotRef.set({
        'id': storyId,
        'eventType': eventType,
        'status': 'error',
        'audioStatus': 'failed',
        'text':
            'The narrator was momentarily lost for words...\nYou may continue the game.',
        'audioBase64': null,
        'error': e.toString(),
        'updatedAt': ServerValue.timestamp,
      });
    }
  }

  Future<({String text, String model})> _generateTextWithCascade(
    String prompt,
  ) async {
    Object? lastError;

    for (final entry in textModels) {
      try {
        final url = Uri.parse(
          'https://generativelanguage.googleapis.com/v1beta/models/${entry.model}:generateContent?key=$_geminiApiKey',
        );

        final Map<String, dynamic> generationConfig = {
          'maxOutputTokens': 1024,
          'temperature': 0.9,
        };
        if (entry.thinkingLevel != null) {
          generationConfig['thinkingConfig'] = {
            'thinkingLevel': entry.thinkingLevel,
          };
        }

        final response = await _httpClient
            .post(
              url,
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({
                'contents': [
                  {
                    'parts': [
                      {'text': prompt},
                    ],
                  },
                ],
                'generationConfig': generationConfig,
                'safetySettings': _safetySettings,
              }),
            )
            .timeout(Duration(seconds: entry.timeoutSec));

        if (response.statusCode != 200) {
          throw Exception(
            'Gemini text error (${entry.model} - HTTP ${response.statusCode}): ${_truncate(response.body)}',
          );
        }

        final jsonResponse = jsonDecode(response.body) as Map<String, dynamic>;
        final candidates = jsonResponse['candidates'] as List?;
        if (candidates == null || candidates.isEmpty) {
          final blockReason = jsonResponse['promptFeedback']?['blockReason'];
          throw Exception(
            'No candidates returned (${entry.model}, blockReason=$blockReason)',
          );
        }

        final first = candidates.first as Map<String, dynamic>;
        final parts = first['content']?['parts'] as List?;
        final textBuffer = StringBuffer();
        if (parts != null) {
          for (final p in parts) {
            if (p is Map && p['thought'] != true && p['text'] != null) {
              textBuffer.write(p['text'].toString());
            }
          }
        }

        final cleaned = _cleanNarrationText(textBuffer.toString());
        if (cleaned.isNotEmpty) {
          return (text: cleaned, model: entry.model);
        }

        final finishReason = first['finishReason'];
        throw Exception(
          'Empty narration returned (${entry.model}, finishReason=$finishReason)',
        );
      } catch (err) {
        // ignore: avoid_print
        print(
          '[AiStoryGenerator] Text model ${entry.model} failed: $err. Trying next fallback...',
        );
        lastError = err;
      }
    }

    throw lastError ?? Exception('All Gemini text models failed');
  }

  Future<({Uint8List bytes, String mimeType, String model})>
      _generateTtsWithCascade(
    String narrationText,
    NarratorProfile profile, {
    bool ignoreDailyCache = false,
  }) async {
    final todayKey = _currentUtcDayKey();
    if (_exhaustedDayKey != todayKey) {
      _exhaustedDayKey = todayKey;
      _dailyExhaustedTtsModels.clear();
    }

    Object? lastError;
    final List<({String model, bool useSpeechMetadata})> transientRetryCandidates = [];

    for (final entry in ttsModels) {
      if (!ignoreDailyCache && _dailyExhaustedTtsModels.contains(entry.model)) {
        // ignore: avoid_print
        print(
          '[AiStoryGenerator] Skipping ${entry.model} (daily Free Tier cap already reached today).',
        );
        continue;
      }

      try {
        return await _callGeminiTtsModel(
          model: entry.model,
          useSpeechMetadata: entry.useSpeechMetadata,
          narrationText: narrationText,
          profile: profile,
        );
      } on _GeminiTtsException catch (err) {
        lastError = err;
        if (err.isDailyQuotaExhausted) {
          _dailyExhaustedTtsModels.add(entry.model);
          // ignore: avoid_print
          print(
            '[AiStoryGenerator] TTS model ${entry.model} hit daily Free Tier limit (10 RPD). Moving to next model...',
          );
        } else {
          if (err.isTransient) {
            transientRetryCandidates.add(entry);
          }
          // ignore: avoid_print
          print(
            '[AiStoryGenerator] TTS model ${entry.model} failed: $err. Trying next fallback...',
          );
        }
      } catch (err) {
        lastError = err;
        // ignore: avoid_print
        print(
          '[AiStoryGenerator] TTS model ${entry.model} failed: $err. Trying next fallback...',
        );
      }
    }

    // Only retry ONCE if a model failed from a transient 503 or PerMinute 429 —
    // never waste time retrying models whose daily 10 RPD quota is exhausted.
    if (transientRetryCandidates.isNotEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 2500));
      final retryEntry = transientRetryCandidates.first;
      try {
        return await _callGeminiTtsModel(
          model: retryEntry.model,
          useSpeechMetadata: retryEntry.useSpeechMetadata,
          narrationText: narrationText,
          profile: profile,
        );
      } catch (err) {
        lastError = err;
      }
    }

    throw lastError ?? Exception('All Gemini TTS models exhausted for today');
  }

  Future<({Uint8List bytes, String mimeType, String model})> _callGeminiTtsModel({
    required String model,
    required bool useSpeechMetadata,
    required String narrationText,
    required NarratorProfile profile,
  }) async {
    final url = Uri.parse(
      'https://generativelanguage.googleapis.com/v1beta/models/$model:generateContent?key=$_geminiApiKey',
    );

    final Map<String, dynamic> textPart = {'text': narrationText};
    if (useSpeechMetadata) {
      textPart['speechMetadata'] = {'style': profile.speechStyle};
    }

    final response = await _httpClient
        .post(
          url,
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'contents': [
              {
                'parts': [textPart],
              },
            ],
            'generationConfig': {
              'responseModalities': ['AUDIO'],
              'speechConfig': {
                'voiceConfig': {
                  'prebuiltVoiceConfig': {
                    'voiceName': profile.voiceName,
                  },
                },
              },
            },
          }),
        )
        .timeout(_ttsTimeout);

    if (response.statusCode != 200) {
      final dailyCap = isDailyQuotaError(response.statusCode, response.body);
      final transient = response.statusCode == 503 ||
          (response.statusCode == 429 && !dailyCap);
      throw _GeminiTtsException(
        'Gemini TTS error ($model - HTTP ${response.statusCode}): ${_truncate(response.body)}',
        isDailyQuotaExhausted: dailyCap,
        isTransient: transient,
      );
    }

    final jsonResponse = jsonDecode(response.body) as Map<String, dynamic>;
    final candidates = jsonResponse['candidates'] as List?;
    if (candidates == null || candidates.isEmpty) {
      throw _GeminiTtsException('No TTS candidates returned ($model)');
    }

    final parts = candidates.first['content']?['parts'] as List?;
    Map<String, dynamic>? inlineData;
    if (parts != null) {
      for (final p in parts) {
        if (p is Map && p['inlineData'] is Map) {
          inlineData = Map<String, dynamic>.from(p['inlineData'] as Map);
          break;
        }
      }
    }

    final b64 = inlineData?['data']?.toString();
    final mime = inlineData?['mimeType']?.toString() ?? 'audio/wav';
    if (b64 == null || b64.isEmpty) {
      throw _GeminiTtsException('TTS response missing inlineData ($model)');
    }

    final rawBytes = base64Decode(b64);
    if (rawBytes.isEmpty) {
      throw _GeminiTtsException('Decoded TTS audio was empty ($model)');
    }

    return (bytes: rawBytes, mimeType: mime, model: model);
  }

  static bool _hasEntries(dynamic value) {
    return value is Map && value.isNotEmpty;
  }

  static bool _hasSeerAction(dynamic seerVal) {
    if (seerVal is! Map || seerVal.isEmpty) return false;
    if (seerVal['action'] == 'skip') return false;
    return true;
  }

  static int _toInt(dynamic val) {
    if (val is int) return val;
    if (val is num) return val.toInt();
    return int.tryParse('$val') ?? 0;
  }

  static String _cleanNarrationText(String raw) {
    return raw
        .replaceAll(RegExp(r'[*_`#]'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static String _truncate(String s, [int maxLen = 220]) {
    if (s.length <= maxLen) return s;
    return '${s.substring(0, maxLen)}...';
  }
}

class _GeminiTtsException implements Exception {
  final String message;
  final bool isDailyQuotaExhausted;
  final bool isTransient;

  const _GeminiTtsException(
    this.message, {
    this.isDailyQuotaExhausted = false,
    this.isTransient = false,
  });

  @override
  String toString() => message;
}
