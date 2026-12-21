// Native (Android / iOS / macOS / Windows / Linux) platform audio implementation.
// Plays the exact same broadcast MP3/WAV bytes received via Firebase RTDB.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart' show VoidCallback;
import 'pcm_audio_utils.dart';

final AudioPlayer _nativePlayer = AudioPlayer();
StreamSubscription<void>? _completeSub;
bool _nativeMuted = false;

void unlockPlatformAudio() {
  // No user-gesture AudioContext unlock required on native platforms.
}

void setPlatformMuted(bool muted) {
  _nativeMuted = muted;
  if (_nativeMuted) {
    unawaited(stopPlatformAudio());
  }
}

Future<void> stopPlatformAudio() async {
  await _completeSub?.cancel();
  _completeSub = null;
  try {
    await _nativePlayer.stop();
  } catch (_) {}
}

Future<EncodedAudio> encodePlatformAudioForBroadcast(
  Uint8List rawBytes,
  String mimeType,
) async {
  return PcmAudioUtils.downsampleToCompactWav(rawBytes, mimeType);
}

Future<String> playPlatformBase64({
  required String cacheKey,
  required String base64Data,
  required String mimeType,
  VoidCallback? onEnded,
}) async {
  if (_nativeMuted) return 'muted';
  if (base64Data.isEmpty) return 'error';
  try {
    await stopPlatformAudio();
    final bytes = base64Decode(base64Data);
    if (onEnded != null) {
      _completeSub = _nativePlayer.onPlayerComplete.listen((_) {
        _completeSub?.cancel();
        _completeSub = null;
        onEnded();
      });
    }
    await _nativePlayer.play(BytesSource(bytes));
    return 'playing';
  } catch (_) {
    return 'error';
  }
}

Future<EncodedAudio?> synthesizePlatformBackupPiper({
  required String text,
  required String voiceId,
  required double playbackRate,
}) async {
  // Piper WASM backup is web-only; native hosts degrade cleanly to text-only if
  // all 3 Gemini Free Tier TTS models are exhausted.
  return null;
}
