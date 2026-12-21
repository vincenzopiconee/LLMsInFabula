import 'dart:async';
import '../models/story_record.dart';
import '../services/ai_story_generator.dart';
import '../services/narrator_profiles.dart';
import '../widgets/narrator_story_box.dart';
import 'package:flutter/material.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:llm_in_fabula/functions/functions.dart';
import 'package:llm_in_fabula/services/tts_manager.dart';

class FarmersWinScreen extends StatefulWidget {
  final String roomId;
  final String uid;

  const FarmersWinScreen({
    super.key,
    required this.roomId,
    required this.uid,
  });

  @override
  State<FarmersWinScreen> createState() => _FarmersWinScreenState();
}

class _FarmersWinScreenState extends State<FarmersWinScreen> {
  late DatabaseReference _roomRef;
  bool _isGenerating = false;

  @override
  void initState() {
    super.initState();
    _roomRef = FirebaseDatabase.instanceFor(
      app: Firebase.app(),
      databaseURL: kDatabaseUrl,
    ).ref("rooms/${widget.roomId}");
    _checkAndGenerateEnding();
  }

  @override
  void dispose() {
    ttsManager.stop();
    super.dispose();
  }

  Future<void> _checkAndGenerateEnding({bool forceRetry = false}) async {
    final snapshot = await _roomRef.get();
    if (!snapshot.exists || snapshot.value is! Map) return;

    final data = snapshot.value as Map;
    final adminId = data['adminId'];
    final Map? stories = data['generated_stories'] as Map?;
    final existing = StoryRecord.fromDynamic(
      stories?['ending'],
      fallbackSlot: 'ending',
    );

    if (!forceRetry &&
        existing != null &&
        (existing.isLoading || existing.isReady)) {
      return;
    }

    if (adminId != widget.uid) return;

    if (mounted) setState(() => _isGenerating = true);

    final aiGen = AiStoryGenerator(_roomRef);
    await aiGen.generateStory('victory_farmers', forceRetry: forceRetry);

    if (mounted) setState(() => _isGenerating = false);
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: colorScheme.secondary,
        body: StreamBuilder(
          stream: _roomRef.onValue,
          builder: (context, snapshot) {
            if (snapshot.hasData && snapshot.data!.snapshot.value == null) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (context.mounted) {
                  onRoomClosed(context);
                }
              });
              return const Center(child: CircularProgressIndicator());
            }

            if (!snapshot.hasData || snapshot.data?.snapshot.value == null) {
              return const Center(
                child: CircularProgressIndicator(color: Colors.white),
              );
            }

            final data = snapshot.data!.snapshot.value as Map;
            final settings = data['settings'] as Map? ?? {};
            final String narratorStyle =
                settings['llmNarrator']?.toString() ?? NarratorProfiles.defaultId;
            final bool isHost = data['adminId'] == widget.uid;

            final Map? stories = data['generated_stories'] as Map?;
            final StoryRecord? story = StoryRecord.fromDynamic(
              stories?['ending'],
              fallbackSlot: 'ending',
            );
            final bool showLoading = story == null || story.isLoading;

            return SafeArea(
              child: SizedBox.expand(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24.0),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Spacer(flex: 2),
                      Stack(
                        children: [
                          Positioned(
                            top: 5,
                            child: Text(
                              'FARMERS',
                              style: TextStyle(
                                fontSize: 53,
                                fontWeight: FontWeight.w900,
                                foreground: Paint()
                                  ..color = const Color(0xFFDACD2B),
                                letterSpacing: 1,
                              ),
                              textAlign: TextAlign.center,
                            ),
                          ),
                          Text(
                            'FARMERS',
                            style: TextStyle(
                              fontSize: 52,
                              fontWeight: FontWeight.w900,
                              color: colorScheme.onSecondary,
                              letterSpacing: 2,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ],
                      ),
                      Text(
                        'Won',
                        style: textTheme.titleLarge!.copyWith(
                          fontSize: 45,
                          fontWeight: FontWeight.w700,
                          color: colorScheme.onSecondary,
                        ),
                        textAlign: TextAlign.center,
                      ),
                      const Spacer(flex: 1),
                      Container(
                        width: 200,
                        height: 200,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: const Color(0xFFDACD2B),
                            width: 8,
                          ),
                        ),
                        child: const Center(
                          child: Image(
                            image: AssetImage('assets/images/farmer.png'),
                            width: 200,
                            height: 200,
                          ),
                        ),
                      ),
                      const Spacer(flex: 4),
                      Expanded(
                        flex: 40,
                        child: NarratorStoryBox(
                          narratorId: narratorStyle,
                          story: story,
                          backgroundColor: colorScheme.primary,
                          foregroundColor: colorScheme.onPrimary,
                          writingMessage: 'The narrator is celebrating...',
                          waitingMessage: 'Waiting for the happy ending...',
                          isGeneratingLocal: _isGenerating,
                          isHost: isHost,
                          onRetry: () => _checkAndGenerateEnding(forceRetry: true),
                        ),
                      ),
                      const Spacer(flex: 2),
                      SizedBox(
                        width: 200,
                        height: 58,
                        child: ElevatedButton(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: colorScheme.primary,
                            foregroundColor: colorScheme.onPrimary,
                            disabledBackgroundColor:
                                colorScheme.primary.withAlpha(128),
                            disabledForegroundColor: colorScheme.onPrimary,
                            elevation: 2,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          onPressed: (!showLoading)
                              ? () async {
                                  await ttsManager.stop();
                                  if (!context.mounted) return;
                                  handleExit(
                                    context: context,
                                    roomRef: _roomRef,
                                    uid: widget.uid,
                                  );
                                }
                              : null,
                          child: Text(
                            'Exit Game',
                            style: TextStyle(
                              fontSize: 24,
                              fontWeight: FontWeight.bold,
                              color: colorScheme.onPrimary,
                            ),
                          ),
                        ),
                      ),
                      const Spacer(flex: 1),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
