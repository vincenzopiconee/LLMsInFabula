import 'dart:async';
import '../functions/functions.dart';
import '../models/story_record.dart';
import '../services/ai_story_generator.dart';
import '../services/narrator_profiles.dart';
import '../services/role_data.dart';
import '../services/scene_assets.dart';
import '../widgets/narrator_story_box.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/material.dart';
import 'package:llm_in_fabula/services/tts_manager.dart';
import 'role_reveal_screen.dart';

class IntroGamePage extends StatefulWidget {
  final String roomId;
  final String uid;

  const IntroGamePage({
    super.key,
    required this.roomId,
    required this.uid,
  });

  @override
  State<IntroGamePage> createState() => _IntroGamePageState();
}

class _IntroGamePageState extends State<IntroGamePage> {
  late DatabaseReference _roomRef;
  bool _hasNavigatedToRole = false;
  bool _isGenerating = false;

  @override
  void initState() {
    super.initState();
    _roomRef = FirebaseDatabase.instanceFor(
      app: Firebase.app(),
      databaseURL: kDatabaseUrl,
    ).ref("rooms/${widget.roomId}");

    _checkAndGenerateIntro();
  }

  @override
  void dispose() {
    ttsManager.stop();
    super.dispose();
  }

  Future<void> _checkAndGenerateIntro({bool forceRetry = false}) async {
    final snapshot = await _roomRef.get();
    if (!snapshot.exists || snapshot.value is! Map) return;

    final data = snapshot.value as Map;
    final adminId = data['adminId'];
    final Map? stories = data['generated_stories'] as Map?;
    final existing = StoryRecord.fromDynamic(
      stories?['intro'],
      fallbackSlot: 'intro',
    );

    if (!forceRetry && existing != null && (existing.isLoading || existing.isReady)) {
      return;
    }
    if (adminId != widget.uid) return;

    if (mounted) setState(() => _isGenerating = true);
    final aiGen = AiStoryGenerator(_roomRef);
    await aiGen.generateStory('intro', forceRetry: forceRetry);
    if (mounted) setState(() => _isGenerating = false);
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: colorScheme.primary,
        appBar: AppBar(
          automaticallyImplyLeading: false,
          centerTitle: true,
          backgroundColor: Colors.transparent,
          elevation: 0,
          actions: [
            IconButton(
              icon: Icon(Icons.close, color: Theme.of(context).colorScheme.secondary),
              onPressed: () {
                handleExit(context: context, roomRef: _roomRef, uid: widget.uid);
              },
            ),
            const SizedBox(width: 8),
          ],
        ),
        body: StreamBuilder(
          stream: _roomRef.onValue,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return Center(child: Text("Errore: ${snapshot.error}"));
            }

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
            final String? state = data['state'];
            final String? adminId = data['adminId'];
            final String sceneAsset = SceneAssets.resolveForRoom(
              phase: ScenePhase.intro,
              roomData: data,
              roomId: widget.roomId,
            );

            final Map? stories = data['generated_stories'] as Map?;
            final StoryRecord? story = StoryRecord.fromDynamic(
              stories?['intro'],
              fallbackSlot: 'intro',
            );
            final bool showLoading = story == null || story.isLoading;
            final bool amIAdmin = widget.uid == adminId;

            if (state == 'reveal_roles' && !_hasNavigatedToRole) {
              final myData = data['players']?[widget.uid];
              final myRole = myData?['role'] ?? 'Farmer';
              _hasNavigatedToRole = true;
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (!context.mounted) return;
                final roleData = rolesData[myRole] ?? rolesData['Farmer']!;
                Navigator.of(context).pushReplacement(
                  MaterialPageRoute(
                    builder: (context) => RoleRevealScreen(
                      roleName: roleData.name,
                      roleImage: roleData.image,
                      roleDescription: roleData.description,
                      roleColor: roleData.color,
                      roomId: widget.roomId,
                      uid: widget.uid,
                    ),
                  ),
                );
              });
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
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8.0),
                          child: Text(
                            'Once upon a time...',
                            style: textTheme.titleLarge!.copyWith(
                              fontSize: 40,
                              color: colorScheme.onPrimary,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ),
                        const SizedBox(height: 12),
                        Flexible(
                          flex: imageFlex,
                          child: Center(
                            child: AspectRatio(
                              aspectRatio: 16 / 9,
                              child: Container(
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(18),
                                  border: Border.all(
                                    color: colorScheme.secondary,
                                    width: 3,
                                  ),
                                ),
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(15),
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
                            backgroundColor: colorScheme.secondary,
                            foregroundColor: colorScheme.onSecondary,
                            border: Border.all(
                              color: colorScheme.secondary,
                              width: 3,
                            ),
                            borderRadius: 18,
                            writingMessage: 'The narrator is writing...',
                            waitingMessage: 'Waiting for the narrator...',
                            isGeneratingLocal: _isGenerating,
                            isHost: amIAdmin,
                            onRetry: () => _checkAndGenerateIntro(forceRetry: true),
                          ),
                        ),
                        Spacer(flex: spacerTopFlex),
                        if (amIAdmin)
                          SizedBox(
                            width: 200,
                            height: 58,
                            child: ElevatedButton(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: colorScheme.secondary,
                                foregroundColor: colorScheme.onSecondary,
                                disabledBackgroundColor: Colors.grey,
                                elevation: 2,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(14),
                                ),
                              ),
                              onPressed: (!showLoading)
                                  ? () async {
                                      ttsManager.unlockAudio();
                                      await ttsManager.stop();
                                      await _roomRef.update({
                                        'state': 'reveal_roles',
                                        'generated_stories/intro/audioBase64': null,
                                      });
                                    }
                                  : null,
                              child: Text(
                                'Continue',
                                style: TextStyle(
                                  fontSize: 24,
                                  fontWeight: FontWeight.bold,
                                  color: colorScheme.onSecondary,
                                ),
                              ),
                            ),
                          )
                        else
                          Text(
                            "Waiting for the host to continue...",
                            style: textTheme.bodyMedium?.copyWith(
                              color: colorScheme.onPrimary,
                            ),
                            textAlign: TextAlign.center,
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
