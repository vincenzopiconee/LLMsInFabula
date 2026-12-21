import 'dart:async';
import 'package:flutter/material.dart';
import '../models/story_record.dart';
import '../services/narrator_profiles.dart';
import '../services/tts_manager.dart';

/// Shared narrator box used across all 5 narrated screens (Intro, Night Recap,
/// Day Voting Result, Werewolves Victory, Farmers Victory).
///
/// Key guarantees:
/// - Keyed by `story.id` so every story plays once cleanly with synced typewriter speed.
/// - Handles browser autoplay blocks transparently with a 1-tap "Tap to listen" pill.
/// - Decouples TTS failure from text display so a TTS quota hiccup never hides prose
///   or blocks the Host's Continue button.
/// - Provides a Host-only Retry icon if text generation failed.
class NarratorStoryBox extends StatefulWidget {
  final String narratorId;
  final StoryRecord? story;
  final Color backgroundColor;
  final Color foregroundColor;
  final Border? border;
  final double borderRadius;
  final String writingMessage;
  final String waitingMessage;
  final String audioLoadingMessage;
  final bool isGeneratingLocal;
  final bool isHost;
  final VoidCallback? onRetry;

  const NarratorStoryBox({
    super.key,
    required this.narratorId,
    required this.story,
    required this.backgroundColor,
    required this.foregroundColor,
    this.border,
    this.borderRadius = 16,
    this.writingMessage = 'The narrator is writing...',
    this.waitingMessage = 'Waiting for the narrator...',
    this.audioLoadingMessage = 'The narrator is clearing their throat...',
    this.isGeneratingLocal = false,
    this.isHost = false,
    this.onRetry,
  });

  @override
  State<NarratorStoryBox> createState() => _NarratorStoryBoxState();
}

class _NarratorStoryBoxState extends State<NarratorStoryBox> {
  String? _processedStoryId;
  String _displayedText = '';
  bool _autoplayBlocked = false;
  Timer? _typewriterTimer;
  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _syncStory(widget.story);
  }

  @override
  void didUpdateWidget(covariant NarratorStoryBox oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncStory(widget.story);
  }

  @override
  void dispose() {
    _typewriterTimer?.cancel();
    _scrollController.dispose();
    ttsManager.stop();
    super.dispose();
  }

  void _syncStory(StoryRecord? story) {
    if (story == null || story.isLoading) {
      if (_processedStoryId != null && story?.id != _processedStoryId) {
        _typewriterTimer?.cancel();
        _processedStoryId = null;
        _displayedText = '';
        _autoplayBlocked = false;
      }
      return;
    }

    if (_processedStoryId == story.id) return;
    _processedStoryId = story.id;
    _autoplayBlocked = false;

    final textToShow = (story.hasText)
        ? story.text!
        : 'The narrator was momentarily lost for words...\nYou may continue the game.';

    if (story.hasError) {
      _typewriterTimer?.cancel();
      _displayedText = textToShow;
      return;
    }

    _startTypewriter(textToShow, story.durationMs);

    if (story.hasAudio && !ttsManager.isMuted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _processedStoryId != story.id) return;
        _playAudioForStory(story);
      });
    }
  }

  void _startTypewriter(String fullText, int? durationMs) {
    _typewriterTimer?.cancel();
    _displayedText = '';
    if (fullText.isEmpty) return;

    int msPerChar = 48;
    if (durationMs != null && durationMs > 0) {
      msPerChar = (durationMs / fullText.length).round().clamp(32, 65);
    }

    int currentIndex = 0;
    _typewriterTimer = Timer.periodic(Duration(milliseconds: msPerChar), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (currentIndex < fullText.length) {
        setState(() {
          _displayedText += fullText[currentIndex];
          currentIndex++;
        });
        if (_scrollController.hasClients) {
          _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
        }
      } else {
        timer.cancel();
      }
    });
  }

  Future<void> _playAudioForStory(StoryRecord story) async {
    final result = await ttsManager.playStoryAudio(
      storyId: story.id,
      audioBase64: story.audioBase64,
      audioMime: story.audioMime,
    );
    if (!mounted || _processedStoryId != story.id) return;
    if (result == AudioPlayResult.autoplayBlocked) {
      setState(() => _autoplayBlocked = true);
    } else if (_autoplayBlocked && result == AudioPlayResult.playing) {
      setState(() => _autoplayBlocked = false);
    }
  }

  void _handleToggleMute() {
    ttsManager.toggleMute();
    setState(() {
      if (ttsManager.isMuted) {
        _autoplayBlocked = false;
      }
    });
    final story = widget.story;
    if (!ttsManager.isMuted && story != null && story.hasAudio) {
      _playAudioForStory(story);
    }
  }

  void _handleTapToListen() {
    ttsManager.unlockAudio();
    if (ttsManager.isMuted) {
      ttsManager.toggleMute();
    }
    setState(() => _autoplayBlocked = false);
    final story = widget.story;
    if (story != null && story.hasAudio) {
      _playAudioForStory(story);
    }
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final profile = NarratorProfiles.resolve(widget.narratorId);
    final story = widget.story;

    final bool showLoading = story == null || story.isLoading;
    final String loadingMessage;
    if (story != null && story.isGeneratingAudio) {
      loadingMessage = widget.audioLoadingMessage;
    } else {
      loadingMessage = (widget.isGeneratingLocal || (story?.isGeneratingText ?? false))
          ? widget.writingMessage
          : widget.waitingMessage;
    }

    final bool audioUnavailable =
        story != null && story.isReady && !story.hasAudio && story.audioStatus == 'failed';

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: widget.backgroundColor,
        borderRadius: BorderRadius.circular(widget.borderRadius),
        border: widget.border,
      ),
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.orange, width: 3),
                ),
                child: CircleAvatar(
                  radius: 26,
                  backgroundColor: Colors.grey[200],
                  backgroundImage: AssetImage(profile.imageAsset),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  profile.id,
                  style: textTheme.bodyMedium!.copyWith(
                    fontWeight: FontWeight.bold,
                    fontSize: 20,
                    color: widget.foregroundColor,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (widget.isHost && story != null && story.hasError && widget.onRetry != null)
                IconButton(
                  tooltip: 'Retry narration',
                  onPressed: () {
                    ttsManager.unlockAudio();
                    widget.onRetry!();
                  },
                  icon: Icon(
                    Icons.refresh,
                    color: widget.foregroundColor,
                    size: 24,
                  ),
                ),
              if (_autoplayBlocked && story != null && story.hasAudio && !ttsManager.isMuted)
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: ActionChip(
                    avatar: Icon(
                      Icons.play_arrow_rounded,
                      size: 18,
                      color: widget.backgroundColor,
                    ),
                    label: Text(
                      'Tap to listen',
                      style: TextStyle(
                        color: widget.backgroundColor,
                        fontWeight: FontWeight.bold,
                        fontSize: 13,
                      ),
                    ),
                    backgroundColor: widget.foregroundColor,
                    side: BorderSide.none,
                    onPressed: _handleTapToListen,
                  ),
                ),
              if (audioUnavailable)
                Tooltip(
                  message: 'Voice temporarily unavailable',
                  child: Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: Icon(
                      Icons.hearing_disabled,
                      color: widget.foregroundColor.withValues(alpha: 0.6),
                      size: 20,
                    ),
                  ),
                ),
              IconButton(
                tooltip: ttsManager.isMuted ? 'Unmute narrator' : 'Mute narrator',
                onPressed: _handleToggleMute,
                icon: Icon(
                  ttsManager.isMuted ? Icons.volume_off : Icons.volume_up,
                  color: widget.foregroundColor,
                  size: 24,
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Expanded(
            child: showLoading
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CircularProgressIndicator(color: widget.foregroundColor),
                        const SizedBox(height: 10),
                        Text(
                          loadingMessage,
                          style: TextStyle(
                            color: widget.foregroundColor,
                            fontStyle: FontStyle.italic,
                          ),
                          textAlign: TextAlign.center,
                        ),
                      ],
                    ),
                  )
                : SingleChildScrollView(
                    controller: _scrollController,
                    child: Text(
                      _displayedText,
                      style: textTheme.bodyMedium!.copyWith(
                        fontSize: 20,
                        color: widget.foregroundColor,
                        height: 1.4,
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}
