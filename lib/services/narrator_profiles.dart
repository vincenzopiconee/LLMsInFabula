/// Centralized definitions for all AI Narrator personas, including their
/// prose style instructions, Gemini Native TTS prebuilt voice names,
/// acting directions (`speechMetadata.style`), backup Piper WASM voice IDs,
/// avatars, and bundled demo audio.
class NarratorProfile {
  final String id;
  final String description;
  final String imageAsset;
  final String demoAudioAsset;
  final String demoPhrase;
  final String voiceName;
  final String speechStyle;

  /// Backup neural voice ID used by `@mintplex-labs/piper-tts-web` ONLY when
  /// all 3 Gemini Free Tier TTS models have reached their daily quota.
  final String piperVoiceId;

  /// Subtle vocal pacing/pitch factor applied on backup Piper PCM before MP3
  /// encoding to keep the 4 narrators distinct (1.0 = neutral).
  final double piperRate;

  const NarratorProfile({
    required this.id,
    required this.description,
    required this.imageAsset,
    required this.demoAudioAsset,
    required this.demoPhrase,
    required this.voiceName,
    required this.speechStyle,
    required this.piperVoiceId,
    required this.piperRate,
  });
}

class NarratorProfiles {
  static const String defaultId = 'Bard storyteller';

  static const List<NarratorProfile> all = [
    NarratorProfile(
      id: 'Bard storyteller',
      description:
          'A classic storyteller weaving an immersive tale with warm, poetic, and descriptive language.',
      imageAsset: 'assets/images/bard.png',
      demoAudioAsset: 'assets/audio/demo_bard.mp3',
      demoPhrase:
          'Gather close by the hearth, friends! Tonight our village awakens to a tale of shadows, secrets, and silver moonlight.',
      voiceName: 'Rasalgethi',
      speechStyle:
          'Charismatic, theatrical, warm medieval storyteller speaking with lively energy and clear intonation, like a master bard captivating a crowd.',
      piperVoiceId: 'en_GB-alan-medium',
      piperRate: 1.02,
    ),
    NarratorProfile(
      id: 'Dark Wizard',
      description:
          'A faceless shadow with an eerie, gothic presence, speaking in cryptic whispers.',
      imageAsset: 'assets/images/wizard.png',
      demoAudioAsset: 'assets/audio/demo_wizard.mp3',
      demoPhrase:
          'Beware, mortals. Darkness creeps beneath your doors, and unseen eyes hunger in the mist tonight.',
      voiceName: 'Charon',
      speechStyle:
          'Eerie, gothic dark wizard warning a shadowed village; mysterious, intense, brisk hush without long pauses.',
      piperVoiceId: 'en_GB-northern_english_male-medium',
      piperRate: 0.93,
    ),
    NarratorProfile(
      id: 'Oracle',
      description:
          'A mystical voice delivering prophecies in a slow, rhythmic, and enigmatic tone.',
      imageAsset: 'assets/images/oracle.png',
      demoAudioAsset: 'assets/audio/demo_oracle.mp3',
      demoPhrase:
          'The threads of fate tremble in the dark. Before the dawn returns, hidden truth and quiet deceit shall collide.',
      voiceName: 'Aoede',
      speechStyle:
          'Regal, mystical oracle delivering prophecy with a seamless, unbroken, majestic cadence and confident momentum.',
      piperVoiceId: 'en_GB-cori-medium',
      piperRate: 0.97,
    ),
    NarratorProfile(
      id: 'Old folk',
      description:
          'A village member recounting personal events with a simple, direct, and down-to-earth style.',
      imageAsset: 'assets/images/folk.png',
      demoAudioAsset: 'assets/audio/demo_folk.mp3',
      demoPhrase:
          'Listen closely, young ones. I have lived in this village long enough to hear when the wolves draw near.',
      voiceName: 'Algenib',
      speechStyle:
          'Gravelly, earthy, weathered village elder speaking with nostalgic conviction, strong presence, and a steady rhythm.',
      piperVoiceId: 'en_US-norman-medium',
      piperRate: 0.95,
    ),
  ];

  static final Map<String, NarratorProfile> byId = {
    for (final p in all) p.id: p,
  };

  static NarratorProfile resolve(String? id) {
    if (id != null && byId.containsKey(id)) {
      return byId[id]!;
    }
    return all.first;
  }
}
