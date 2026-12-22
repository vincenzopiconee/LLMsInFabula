import 'dart:async';
import '../models/story_record.dart';
import '../services/ai_story_generator.dart';
import '../services/narrator_profiles.dart';
import '../services/scene_assets.dart';
import '../widgets/narrator_story_box.dart';
import 'package:flutter/material.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:llm_in_fabula/functions/functions.dart';
import 'package:llm_in_fabula/services/tts_manager.dart';

import 'nighttime_page.dart';
import 'werewolf_victory_screen.dart';
import 'farmer_victory_screen.dart';

class VotingResultDay extends StatefulWidget {
  final String roomId;
  final String uid;

  const VotingResultDay({
    super.key,
    required this.roomId,
    required this.uid,
  });

  @override
  State<VotingResultDay> createState() => _VotingResultDayState();
}

class _VotingResultDayState extends State<VotingResultDay> {
  late DatabaseReference _roomRef;
  bool _hasNavigated = false;
  bool _isGenerating = false;

  @override
  void initState() {
    super.initState();
    _roomRef = FirebaseDatabase.instanceFor(
      app: Firebase.app(),
      databaseURL: kDatabaseUrl,
    ).ref("rooms/${widget.roomId}");

    _checkAndGenerateRecap();
  }

  @override
  void dispose() {
    ttsManager.stop();
    super.dispose();
  }

  Future<void> _checkAndGenerateRecap({bool forceRetry = false}) async {
    final snapshot = await _roomRef.get();
    if (!snapshot.exists || snapshot.value is! Map) return;

    final data = snapshot.value as Map;
    final adminId = data['adminId'];
    final Map? stories = data['generated_stories'] as Map?;
    final existing = StoryRecord.fromDynamic(
      stories?['current_story'],
      fallbackSlot: 'current_story',
    );

    if (!forceRetry &&
        existing != null &&
        (existing.isLoading || existing.isReady)) {
      return;
    }

    if (adminId != widget.uid) return;

    if (mounted) setState(() => _isGenerating = true);

    final aiGen = AiStoryGenerator(_roomRef);
    await aiGen.generateStory('day_recap', forceRetry: forceRetry);

    if (mounted) setState(() => _isGenerating = false);
  }

  Future<void> _checkGameStatusAndProceed() async {
    ttsManager.unlockAudio();
    await ttsManager.stop();

    final snapshot = await _roomRef.get();
    if (!snapshot.exists || snapshot.value == null) return;

    final roomData = snapshot.value;
    Map<dynamic, dynamic> playersMap = {};

    if (roomData is Map && roomData.containsKey('players')) {
      final playersRaw = roomData['players'];
      if (playersRaw is Map) {
        playersMap = playersRaw;
      }
    } else {
      return;
    }

    int wolvesCount = 0;
    int goodGuysCount = 0;

    playersMap.forEach((key, value) {
      if (value is Map) {
        final player = value;
        final String role = player['role']?.toString().trim() ?? '';
        final rawAlive = player['alive'];
        final bool isAlive =
            (rawAlive == true || rawAlive.toString().toLowerCase() == 'true');

        if (isAlive && role != 'Spectator' && role != 'Narrator') {
          if (role.toLowerCase() == 'werewolf') {
            wolvesCount++;
          } else {
            goodGuysCount++;
          }
        }
      }
    });

    if (wolvesCount == 0) {
      await _roomRef.update({
        'generated_stories/current_story': null,
        'generated_stories/ending': null,
        'state': 'victory_farmers',
      });
    } else if (wolvesCount >= goodGuysCount) {
      await _roomRef.update({
        'generated_stories/current_story': null,
        'generated_stories/ending': null,
        'state': 'victory_werewolves',
      });
    } else {
      final int nextRound = SceneAssets.parseRoundNumber(roomData) + 1;
      await _roomRef.update({
        'night_actions': null,
        'day_votes': null,
        'day_result': null,
        'night_result': null,
        'pyre_votes': null,
        'tied_players': null,
        'generated_stories/current_story': null,
        'roundNumber': nextRound,
        'state': 'night_phase',
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: colorScheme.secondary,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          elevation: 0,
          scrolledUnderElevation: 0,
          automaticallyImplyLeading: false,
          actions: [
            IconButton(
              icon: Icon(Icons.close, color: colorScheme.onSecondary, size: 28),
              onPressed: () {
                handleExit(context: context, roomRef: _roomRef, uid: widget.uid);
              },
            ),
          ],
        ),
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

            if (!snapshot.hasData || snapshot.data!.snapshot.value == null) {
              return const Center(child: CircularProgressIndicator());
            }

            final data = snapshot.data!.snapshot.value as Map;

            final settings = data['settings'] as Map? ?? {};
            final String narratorStyle =
                settings['llmNarrator']?.toString() ?? NarratorProfiles.defaultId;

            final Map? stories = data['generated_stories'] as Map?;
            final StoryRecord? story = StoryRecord.fromDynamic(
              stories?['current_story'],
              fallbackSlot: 'current_story',
            );
            final bool showLoading = story == null || story.isLoading;

            final adminId = data['adminId'];
            final String currentState = data['state'] ?? '';
            final bool isHost = (adminId == widget.uid);
            final String sceneAsset = SceneAssets.resolveForRoom(
              phase: ScenePhase.votingResult,
              roomData: data,
              roomId: widget.roomId,
            );

            if (!_hasNavigated) {
              if (currentState == 'night_phase') {
                _hasNavigated = true;
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (!context.mounted) return;
                  Navigator.pushReplacement(
                    context,
                    MaterialPageRoute(
                      builder: (_) => NightTimeScreen(
                        roomId: widget.roomId,
                        uid: widget.uid,
                      ),
                    ),
                  );
                });
              } else if (currentState == 'victory_werewolves') {
                _hasNavigated = true;
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (!context.mounted) return;
                  Navigator.pushReplacement(
                    context,
                    MaterialPageRoute(
                      builder: (_) => WerewolvesWinScreen(
                        roomId: widget.roomId,
                        uid: widget.uid,
                      ),
                    ),
                  );
                });
              } else if (currentState == 'victory_farmers') {
                _hasNavigated = true;
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (!context.mounted) return;
                  Navigator.pushReplacement(
                    context,
                    MaterialPageRoute(
                      builder: (_) => FarmersWinScreen(
                        roomId: widget.roomId,
                        uid: widget.uid,
                      ),
                    ),
                  );
                });
              }
            }

            final screenWidth = MediaQuery.of(context).size.width;
            final horizontalPadding =
                screenWidth > 900 ? 64.0 : (screenWidth > 600 ? 40.0 : 24.0);

            return SafeArea(
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    int imageFlex;
                    int boxFlex;

                    if (constraints.maxWidth >= 1400 && constraints.maxHeight >= 700) {
                      imageFlex = 62;
                      boxFlex = 38;
                    } else if (constraints.maxWidth >= 1000 && constraints.maxHeight >= 620) {
                      imageFlex = 58;
                      boxFlex = 42;
                    } else if (constraints.maxWidth >= 750 && constraints.maxHeight >= 560) {
                      imageFlex = 50;
                      boxFlex = 50;
                    } else if (constraints.maxWidth >= 550 && constraints.maxHeight >= 500) {
                      imageFlex = 44;
                      boxFlex = 56;
                    } else {
                      imageFlex = 35;
                      boxFlex = 65;
                    }

                    final spacerTopFlex = constraints.maxHeight >= 600 ? 4 : 2;
                    final spacerBottomFlex = constraints.maxHeight >= 600 ? 2 : 1;

                    return Column(
                      children: [
                        Text(
                          'Results',
                          style: textTheme.titleLarge!.copyWith(
                            fontSize: 45,
                            fontWeight: FontWeight.w700,
                            color: colorScheme.onSecondary,
                          ),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 12),
                        Flexible(
                          flex: imageFlex,
                          child: Center(
                            child: AspectRatio(
                              aspectRatio: 16 / 9,
                              child: Container(
                                decoration: BoxDecoration(
                                  color: Colors.transparent,
                                  borderRadius: BorderRadius.circular(18),
                                  border: Border.all(
                                    color: colorScheme.onSecondary,
                                    width: 3,
                                  ),
                                ),
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(14),
                                  child: Image(
                                    image: AssetImage(sceneAsset),
                                    fit: BoxFit.cover,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        Expanded(
                          flex: boxFlex,
                          child: NarratorStoryBox(
                            narratorId: narratorStyle,
                            story: story,
                            backgroundColor: colorScheme.primary,
                            foregroundColor: colorScheme.onPrimary,
                            writingMessage: 'The narrator is judging...',
                            waitingMessage: 'Waiting for the verdict...',
                            isGeneratingLocal: _isGenerating,
                            isHost: isHost,
                            onRetry: () => _checkAndGenerateRecap(forceRetry: true),
                          ),
                        ),
                        Spacer(flex: spacerTopFlex),
                        if (isHost)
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
                              onPressed:
                                  (!showLoading) ? _checkGameStatusAndProceed : null,
                              child: Text(
                                'Continue',
                                style: TextStyle(
                                  fontSize: 24,
                                  fontWeight: FontWeight.bold,
                                  color: colorScheme.onPrimary,
                                ),
                              ),
                            ),
                          )
                        else
                          Text(
                            "Waiting for the host...",
                            style: TextStyle(
                              fontSize: 20,
                              color: colorScheme.onSecondary,
                              fontStyle: FontStyle.italic,
                            ),
                          ),
                        Spacer(flex: spacerBottomFlex),
                      ],
                    );
                  },
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
