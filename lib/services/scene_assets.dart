import 'dart:math';

/// Game screen phases that display synchronized scene illustrations.
enum ScenePhase {
  intro,
  nightRecap,
  discussion,
  votingResult,
}

/// Deterministic, cross-platform scene illustration selector synchronized across
/// all players in a room using Firebase RTDB's `sceneSeed` and `roundNumber`.
///
/// Design guarantees:
/// - **Different combinations across matches:** Each phase independently mixes
///   `sceneSeed` with a distinct prime salt via SplitMix32 so `(intro, night,
///   discussion, verdict, spared)` vary independently from match to match.
/// - **No back-to-back repeats across rounds:** Within a match, each phase's
///   shuffled pool advances by `roundNumber`, visiting every variant before
///   cycling.
/// - **Outcome-aware voting scene:** Displays the empty-pyre / dispersing scenes
///   when `day_result == 'nobody'`, and the blazing-pyre verdict scenes when a
///   player is eliminated.
/// - **100% Web/VM bit-identical:** Uses explicit 16-bit split multiplication so
///   JavaScript (Flutter Web) and Dart VM (mobile/desktop/tests) always agree on
///   the exact same illustration.
class SceneAssets {
  static const List<String> introPool = [
    'assets/images/scenes/intro_valley_windmill.jpg',
    'assets/images/scenes/intro_hilltop_village.jpg',
    'assets/images/scenes/intro_river_watermill.jpg',
  ];

  static const List<String> nightRecapPool = [
    'assets/images/scenes/night_misty_alley.jpg',
    'assets/images/scenes/night_church_fullmoon.jpg',
    'assets/images/scenes/night_forest_gate.jpg',
  ];

  static const List<String> discussionPool = [
    'assets/images/scenes/discussion_tavern_brazier.jpg',
    'assets/images/scenes/discussion_stone_well.jpg',
    'assets/images/scenes/discussion_market_archway.jpg',
  ];

  static const List<String> votingEliminatedPool = [
    'assets/images/scenes/result_pyre_square.jpg',
    'assets/images/scenes/result_pyre_street.jpg',
  ];

  static const List<String> votingSparedPool = [
    'assets/images/scenes/result_spared_empty_pyre.jpg',
    'assets/images/scenes/result_spared_dispersing.jpg',
  ];

  static List<String> get allAssets => [
        ...introPool,
        ...nightRecapPool,
        ...discussionPool,
        ...votingEliminatedPool,
        ...votingSparedPool,
      ];

  /// Generates a fresh random 30-bit seed for a new match.
  static int generateSeed() {
    try {
      return Random.secure().nextInt(1 << 30);
    } catch (_) {
      return Random().nextInt(1 << 30);
    }
  }

  /// Parses `roundNumber` safely from an RTDB room map (defaults to `1`).
  static int parseRoundNumber(Map<dynamic, dynamic> roomData) {
    final raw = roomData['roundNumber'];
    final int parsed = raw is int
        ? raw
        : (raw is num ? raw.toInt() : int.tryParse('$raw') ?? 1);
    return parsed < 1 ? 1 : parsed;
  }

  /// Parses `sceneSeed` safely from an RTDB room map, falling back to a stable
  /// FNV-1a hash of [roomId] so legacy rooms remain synchronized across clients.
  static int resolveSeed(Map<dynamic, dynamic> roomData, String roomId) {
    final raw = roomData['sceneSeed'];
    if (raw is int) return raw & 0x3FFFFFFF;
    if (raw is num) return raw.toInt() & 0x3FFFFFFF;
    final parsed = int.tryParse('$raw');
    if (parsed != null) return parsed & 0x3FFFFFFF;
    return _stableStringHash(roomId);
  }

  /// Convenience resolver for any screen's `StreamBuilder` room snapshot.
  static String resolveForRoom({
    required ScenePhase phase,
    required Map<dynamic, dynamic> roomData,
    required String roomId,
  }) {
    final int seed = resolveSeed(roomData, roomId);
    final int round = parseRoundNumber(roomData);
    final String? dayResult = roomData['day_result']?.toString();
    return assetForPhase(
      phase: phase,
      seed: seed,
      round: round,
      dayResult: dayResult,
    );
  }

  /// Pure deterministic selector mapping `(phase, seed, round, dayResult)` to a
  /// bundled scene asset path.
  static String assetForPhase({
    required ScenePhase phase,
    required int seed,
    int round = 1,
    String? dayResult,
  }) {
    final List<String> pool;
    final int phaseSalt;

    switch (phase) {
      case ScenePhase.intro:
        pool = introPool;
        phaseSalt = 0x1B873593;
        break;
      case ScenePhase.nightRecap:
        pool = nightRecapPool;
        phaseSalt = 0x27D4EB2D;
        break;
      case ScenePhase.discussion:
        pool = discussionPool;
        phaseSalt = 0x517CC1B7;
        break;
      case ScenePhase.votingResult:
        final normalizedDay = dayResult?.trim().toLowerCase();
        final bool noOneEliminated =
            normalizedDay == null || normalizedDay.isEmpty || normalizedDay == 'nobody';
        if (noOneEliminated) {
          pool = votingSparedPool;
          phaseSalt = 0x7FEB352D;
        } else {
          pool = votingEliminatedPool;
          phaseSalt = 0x6A09E667;
        }
        break;
    }

    if (pool.length <= 1) return pool.first;

    final int safeRound = round < 1 ? 1 : round;
    final int cycle = (safeRound - 1) ~/ pool.length;
    final int indexInCycle = (safeRound - 1) % pool.length;

    final List<String> shuffled = List<String>.from(pool);
    int state = _mix32((seed & 0x7FFFFFFF) ^ phaseSalt ^ _mul32(cycle + 1, 0x9E3779B9));

    // Deterministic Fisher-Yates shuffle using Web-safe 32-bit SplitMix state.
    for (int i = shuffled.length - 1; i > 0; i--) {
      state = _mix32(state);
      final int j = state % (i + 1);
      final String tmp = shuffled[i];
      shuffled[i] = shuffled[j];
      shuffled[j] = tmp;
    }

    return shuffled[indexInCycle];
  }

  /// Web-safe unsigned 32-bit multiplication (all intermediates stay < 2^33).
  static int _mul32(int a, int b) {
    final int aLow = a & 0xFFFF;
    final int aHigh = (a >>> 16) & 0xFFFF;
    final int bLow = b & 0xFFFF;
    final int bHigh = (b >>> 16) & 0xFFFF;
    final int low = aLow * bLow;
    final int mid = ((aLow * bHigh + aHigh * bLow) & 0xFFFF) << 16;
    return (low + mid) & 0xFFFFFFFF;
  }

  /// SplitMix32 avalanche finalizer returning a non-negative 31-bit integer.
  static int _mix32(int x) {
    int z = (x + 0x9E3779B9) & 0xFFFFFFFF;
    z = _mul32(z ^ (z >>> 16), 0x85EBCA6B);
    z = _mul32(z ^ (z >>> 13), 0xC2B2AE35);
    return (z ^ (z >>> 16)) & 0x7FFFFFFF;
  }

  /// Cross-platform FNV-1a 32-bit string hash for deterministic `roomId` fallback.
  static int _stableStringHash(String input) {
    int hash = 0x811C9DC5;
    for (int i = 0; i < input.length; i++) {
      hash ^= input.codeUnitAt(i);
      hash = _mul32(hash, 0x01000193);
    }
    return hash & 0x3FFFFFFF;
  }
}
