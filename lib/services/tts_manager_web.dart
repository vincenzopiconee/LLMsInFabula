// Web platform audio bridge using modern dart:js_interop + web/audio_bridge.js.
// Replaces browser-dependent SpeechSynthesis with unified Web Audio API MP3 playback.
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';
import 'package:flutter/foundation.dart' show VoidCallback;
import 'pcm_audio_utils.dart';

@JS('fabulaAudio')
external JSObject? get _fabulaAudio;

void unlockPlatformAudio() {
  try {
    _fabulaAudio?.callMethodVarArgs<JSAny?>('unlock'.toJS, const []);
  } catch (_) {}
}

void setPlatformMuted(bool muted) {
  try {
    _fabulaAudio?.callMethodVarArgs<JSAny?>('setMuted'.toJS, [muted.toJS]);
  } catch (_) {}
}

Future<void> stopPlatformAudio() async {
  try {
    _fabulaAudio?.callMethodVarArgs<JSAny?>('stop'.toJS, const []);
  } catch (_) {}
}

Future<EncodedAudio> encodePlatformAudioForBroadcast(
  Uint8List rawBytes,
  String mimeType,
) async {
  final bridge = _fabulaAudio;
  if (bridge != null) {
    try {
      final rawB64 = base64Encode(rawBytes);
      final jsonResult = bridge.callMethodVarArgs<JSString>(
        'encodePcmToMp3Base64'.toJS,
        [rawB64.toJS, mimeType.toJS, 48.toJS],
      ).toDart;
      final parsed = jsonDecode(jsonResult) as Map<String, dynamic>;
      return EncodedAudio(
        base64: parsed['base64'] as String,
        mimeType: parsed['mimeType'] as String? ?? 'audio/mpeg',
        durationMs: (parsed['durationMs'] as num?)?.toInt() ?? 0,
      );
    } catch (_) {
      // Fall through to pure-Dart WAV fallback below
    }
  }
  return PcmAudioUtils.downsampleToCompactWav(rawBytes, mimeType);
}

Future<String> playPlatformBase64({
  required String cacheKey,
  required String base64Data,
  required String mimeType,
  VoidCallback? onEnded,
}) async {
  final bridge = _fabulaAudio;
  if (bridge == null) return 'error';
  try {
    final JSFunction? endedJs =
        onEnded != null ? (() => onEnded()).toJS : null;
    final promise = bridge.callMethodVarArgs<JSPromise<JSString>>(
      'playBase64'.toJS,
      [cacheKey.toJS, base64Data.toJS, mimeType.toJS, endedJs],
    );
    final status = (await promise.toDart).toDart;
    return status;
  } catch (_) {
    return 'error';
  }
}

/// Strictly backup neural TTS running locally in WebAssembly on the Host browser
/// ONLY when all 3 Gemini Free Tier TTS models fail or hit daily quota.
Future<EncodedAudio?> synthesizePlatformBackupPiper({
  required String text,
  required String voiceId,
  required double playbackRate,
}) async {
  final bridge = _fabulaAudio;
  if (bridge == null) return null;
  try {
    final promise = bridge.callMethodVarArgs<JSPromise<JSString>>(
      'synthesizeBackupPiperMp3'.toJS,
      [text.toJS, voiceId.toJS, playbackRate.toJS, 48.toJS],
    );
    final jsonResult = (await promise.toDart).toDart;
    final parsed = jsonDecode(jsonResult) as Map<String, dynamic>;
    return EncodedAudio(
      base64: parsed['base64'] as String,
      mimeType: parsed['mimeType'] as String? ?? 'audio/mpeg',
      durationMs: (parsed['durationMs'] as num?)?.toInt() ?? 0,
    );
  } catch (err) {
    // ignore: avoid_print
    print('[TtsManagerWeb] Backup Piper WASM synthesis failed: $err');
    return null;
  }
}
