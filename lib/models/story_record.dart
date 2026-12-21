/// Structured representation of a narrator story slot stored in Firebase RTDB
/// under `rooms/{roomId}/generated_stories/{slot}` (`intro`, `current_story`, `ending`).
class StoryRecord {
  final String id;
  final String eventType;
  final String status; // 'generating' | 'audio_generating' | 'ready' | 'error'
  final String? text;
  final String audioStatus; // 'generating' | 'ready' | 'failed' | 'none'
  final String? audioBase64;
  final String audioMime;
  final int? durationMs;
  final String? modelUsed;
  final String? ttsModelUsed;
  final String? error;
  final String? audioError;

  const StoryRecord({
    required this.id,
    required this.eventType,
    required this.status,
    required this.text,
    required this.audioStatus,
    required this.audioBase64,
    required this.audioMime,
    this.durationMs,
    this.modelUsed,
    this.ttsModelUsed,
    this.error,
    this.audioError,
  });

  bool get isGeneratingText => status == 'generating';
  bool get isGeneratingAudio => status == 'audio_generating';
  bool get isLoading => isGeneratingText || isGeneratingAudio;
  bool get isReady => status == 'ready';
  bool get hasError => status == 'error';
  bool get hasText => text != null && text!.trim().isNotEmpty;
  bool get hasAudio =>
      audioStatus == 'ready' &&
      audioBase64 != null &&
      audioBase64!.isNotEmpty;

  /// Parses either the new structured story map or a legacy plain-text string.
  static StoryRecord? fromDynamic(dynamic raw, {String fallbackSlot = 'story'}) {
    if (raw == null) return null;

    if (raw is String) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) return null;
      final isLegacyErr = trimmed.startsWith('⚠️');
      return StoryRecord(
        id: 'legacy_${fallbackSlot}_${trimmed.hashCode}',
        eventType: fallbackSlot,
        status: isLegacyErr ? 'error' : 'ready',
        text: isLegacyErr ? null : trimmed,
        audioStatus: 'none',
        audioBase64: null,
        audioMime: 'audio/mpeg',
        error: isLegacyErr ? trimmed : null,
      );
    }

    if (raw is Map) {
      final id = raw['id']?.toString() ?? '${fallbackSlot}_0';
      final eventType = raw['eventType']?.toString() ?? fallbackSlot;
      final status = raw['status']?.toString() ?? 'ready';
      final text = raw['text']?.toString();
      final audioStatus = raw['audioStatus']?.toString() ?? 'none';
      final audioBase64 = raw['audioBase64']?.toString();
      final audioMime = raw['audioMime']?.toString() ?? 'audio/mpeg';
      final rawDur = raw['durationMs'];
      final int? durationMs = rawDur is int
          ? rawDur
          : (rawDur is num ? rawDur.toInt() : int.tryParse('$rawDur'));

      return StoryRecord(
        id: id,
        eventType: eventType,
        status: status,
        text: text,
        audioStatus: audioStatus,
        audioBase64: audioBase64,
        audioMime: audioMime,
        durationMs: durationMs,
        modelUsed: raw['modelUsed']?.toString(),
        ttsModelUsed: raw['ttsModelUsed']?.toString(),
        error: raw['error']?.toString(),
        audioError: raw['audioError']?.toString(),
      );
    }

    return null;
  }
}
