import 'package:flutter/foundation.dart';

/// Opt-in low-latency playback tuning for live HLS streams.
///
/// Disabled by default. When enabled, native players apply the configured
/// live-edge offset and platform-specific live HLS tuning. Intended for
/// hosts that know their stream can sustain low-latency playback.
@immutable
class NativeVideoPlayerLowLatencyConfig {
  const NativeVideoPlayerLowLatencyConfig({
    this.enabled = false,
    this.targetOffset = const Duration(seconds: 2),
    this.minOffset = const Duration(seconds: 1),
    this.maxOffset = const Duration(seconds: 30),
    this.minPlaybackSpeed = 0.97,
    this.maxPlaybackSpeed = 1.03,
    this.maxPrefetchSegments = 1,
    this.minBufferDuration = const Duration(seconds: 2),
    this.maxBufferDuration = const Duration(seconds: 10),
    this.bufferForPlayback = const Duration(seconds: 1),
    this.bufferForPlaybackAfterRebuffer = const Duration(milliseconds: 1500),
  }) : assert(maxPrefetchSegments >= 0, 'maxPrefetchSegments must be >= 0'),
       assert(minPlaybackSpeed > 0, 'minPlaybackSpeed must be > 0'),
       assert(
         maxPlaybackSpeed >= minPlaybackSpeed,
         'maxPlaybackSpeed must be >= minPlaybackSpeed',
       );

  /// Stock platform behavior.
  static const NativeVideoPlayerLowLatencyConfig disabled =
      NativeVideoPlayerLowLatencyConfig();

  /// Whether low-latency playback tuning is applied to live HLS streams.
  final bool enabled;

  /// Desired distance from the live edge (Android LiveConfiguration,
  /// iOS configuredTimeOffsetFromLive).
  final Duration targetOffset;

  /// Minimum distance from the live edge. Android only.
  final Duration minOffset;

  /// Maximum distance from the live edge before catch-up accelerates. Android only.
  final Duration maxOffset;

  /// Minimum catch-up playback speed. Android only.
  final double minPlaybackSpeed;

  /// Maximum catch-up playback speed. Android only.
  final double maxPlaybackSpeed;

  /// Number of Twitch `#EXT-X-TWITCH-PREFETCH` segments promoted into the
  /// media playlist. Applies on both platforms. Zero leaves prefetch lines alone.
  final int maxPrefetchSegments;

  /// Android ExoPlayer buffer tuning applied when low latency is enabled at
  /// player creation.
  final Duration minBufferDuration;
  final Duration maxBufferDuration;
  final Duration bufferForPlayback;
  final Duration bufferForPlaybackAfterRebuffer;

  NativeVideoPlayerLowLatencyConfig copyWith({
    bool? enabled,
    Duration? targetOffset,
    Duration? minOffset,
    Duration? maxOffset,
    double? minPlaybackSpeed,
    double? maxPlaybackSpeed,
    int? maxPrefetchSegments,
    Duration? minBufferDuration,
    Duration? maxBufferDuration,
    Duration? bufferForPlayback,
    Duration? bufferForPlaybackAfterRebuffer,
  }) {
    return NativeVideoPlayerLowLatencyConfig(
      enabled: enabled ?? this.enabled,
      targetOffset: targetOffset ?? this.targetOffset,
      minOffset: minOffset ?? this.minOffset,
      maxOffset: maxOffset ?? this.maxOffset,
      minPlaybackSpeed: minPlaybackSpeed ?? this.minPlaybackSpeed,
      maxPlaybackSpeed: maxPlaybackSpeed ?? this.maxPlaybackSpeed,
      maxPrefetchSegments: maxPrefetchSegments ?? this.maxPrefetchSegments,
      minBufferDuration: minBufferDuration ?? this.minBufferDuration,
      maxBufferDuration: maxBufferDuration ?? this.maxBufferDuration,
      bufferForPlayback: bufferForPlayback ?? this.bufferForPlayback,
      bufferForPlaybackAfterRebuffer:
          bufferForPlaybackAfterRebuffer ?? this.bufferForPlaybackAfterRebuffer,
    );
  }

  Map<String, dynamic> toMap() => <String, dynamic>{
    'enabled': enabled,
    'targetOffsetMs': targetOffset.inMilliseconds,
    'minOffsetMs': minOffset.inMilliseconds,
    'maxOffsetMs': maxOffset.inMilliseconds,
    'minPlaybackSpeed': minPlaybackSpeed,
    'maxPlaybackSpeed': maxPlaybackSpeed,
    'maxPrefetchSegments': maxPrefetchSegments,
    'minBufferMs': minBufferDuration.inMilliseconds,
    'maxBufferMs': maxBufferDuration.inMilliseconds,
    'bufferForPlaybackMs': bufferForPlayback.inMilliseconds,
    'bufferForPlaybackAfterRebufferMs':
        bufferForPlaybackAfterRebuffer.inMilliseconds,
  };

  @override
  bool operator ==(Object other) {
    return other is NativeVideoPlayerLowLatencyConfig &&
        other.enabled == enabled &&
        other.targetOffset == targetOffset &&
        other.minOffset == minOffset &&
        other.maxOffset == maxOffset &&
        other.minPlaybackSpeed == minPlaybackSpeed &&
        other.maxPlaybackSpeed == maxPlaybackSpeed &&
        other.maxPrefetchSegments == maxPrefetchSegments &&
        other.minBufferDuration == minBufferDuration &&
        other.maxBufferDuration == maxBufferDuration &&
        other.bufferForPlayback == bufferForPlayback &&
        other.bufferForPlaybackAfterRebuffer == bufferForPlaybackAfterRebuffer;
  }

  @override
  int get hashCode => Object.hash(
    enabled,
    targetOffset,
    minOffset,
    maxOffset,
    minPlaybackSpeed,
    maxPlaybackSpeed,
    maxPrefetchSegments,
    minBufferDuration,
    maxBufferDuration,
    bufferForPlayback,
    bufferForPlaybackAfterRebuffer,
  );
}
