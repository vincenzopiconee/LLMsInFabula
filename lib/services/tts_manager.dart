import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/foundation.dart' show VoidCallback;
import 'package:flutter/services.dart' show rootBundle;
import 'narrator_profiles.dart';
import 'pcm_audio_utils.dart';

import 'tts_manager_io.dart'
    if (dart.library.js_interop) 'tts_manager_web.dart' as platform;

enum AudioPlayResult {
  playing,
  muted,
  autoplayBlocked,
  unavailable,
  cancelled,
  error,
}

class TtsManager {
  static final TtsManager _instance = TtsManager._internal();
  factory TtsManager() => _instance;
  TtsManager._internal();

  bool isMuted = false;

  // In-memory cache of base64-encoded demo assets so host previews are instant.
  final Map<String, String> _demoBase64Cache = {};

  /// Synchronously unlocks browser Web Audio inside a direct user tap handler
  /// (Create Game, Join Game, Ready, Start Game, Continue, Voice Demo, etc.).
  void unlockAudio() {
    platform.unlockPlatformAudio();
  }

  void toggleMute() {
    isMuted = !isMuted;
    platform.setPlatformMuted(isMuted);
    if (isMuted) {
      stop();
    } else {
      unlockAudio();
    }
  }

  /// Compresses raw WAV/PCM bytes returned by Gemini Native TTS into a compact
  /// ~120–150 KB MP3 (on Web) or 12 kHz WAV (on native) for RTDB broadcast.
  Future<EncodedAudio> encodeForBroadcast(
    Uint8List rawBytes,
    String mimeType,
  ) {
    return platform.encodePlatformAudioForBroadcast(rawBytes, mimeType);
  }

  /// Backup neural TTS (Piper WASM on Web Host) — called ONLY when all 3 Gemini
  /// Free Tier TTS models fail or reach their daily quota.
  Future<EncodedAudio?> synthesizeBackupPiperAudio({
    required String text,
    required NarratorProfile profile,
  }) {
    return platform.synthesizePlatformBackupPiper(
      text: text,
      voiceId: profile.piperVoiceId,
      playbackRate: profile.piperRate,
    );
  }

  /// Plays broadcast story audio identically on every device & browser.
  Future<AudioPlayResult> playStoryAudio({
    required String storyId,
    required String? audioBase64,
    String audioMime = 'audio/mpeg',
    VoidCallback? onEnded,
  }) async {
    if (audioBase64 == null || audioBase64.isEmpty) {
      return AudioPlayResult.unavailable;
    }
    if (isMuted) {
      return AudioPlayResult.muted;
    }

    final status = await platform.playPlatformBase64(
      cacheKey: storyId,
      base64Data: audioBase64,
      mimeType: audioMime,
      onEnded: onEnded,
    );

    return _mapStatus(status);
  }

  /// Plays the bundled authentic Gemini TTS voice demo for a narrator persona
  /// in the host room creation screen (instant, zero API quota consumed).
  Future<AudioPlayResult> playDemoVoice(
    String narratorId, {
    VoidCallback? onEnded,
  }) async {
    unlockAudio();
    // Explicit user demo click always plays audio even if previously muted.
    final wasMuted = isMuted;
    if (wasMuted) {
      platform.setPlatformMuted(false);
    }

    try {
      final profile = NarratorProfiles.resolve(narratorId);
      String? b64 = _demoBase64Cache[profile.id];
      if (b64 == null) {
        final data = await rootBundle.load(profile.demoAudioAsset);
        final bytes = data.buffer.asUint8List(
          data.offsetInBytes,
          data.lengthInBytes,
        );
        b64 = base64Encode(bytes);
        _demoBase64Cache[profile.id] = b64;
      }

      final status = await platform.playPlatformBase64(
        cacheKey: 'demo_${profile.id}',
        base64Data: b64,
        mimeType: 'audio/mpeg',
        onEnded: () {
          if (wasMuted && isMuted) {
            platform.setPlatformMuted(true);
          }
          onEnded?.call();
        },
      );
      return _mapStatus(status);
    } catch (_) {
      if (wasMuted && isMuted) {
        platform.setPlatformMuted(true);
      }
      return AudioPlayResult.error;
    }
  }

  Future<void> stop() async {
    await platform.stopPlatformAudio();
  }

  AudioPlayResult _mapStatus(String status) {
    switch (status) {
      case 'playing':
        return AudioPlayResult.playing;
      case 'muted':
        return AudioPlayResult.muted;
      case 'blocked':
        return AudioPlayResult.autoplayBlocked;
      case 'cancelled':
        return AudioPlayResult.cancelled;
      default:
        return AudioPlayResult.error;
    }
  }
}

final ttsManager = TtsManager();
