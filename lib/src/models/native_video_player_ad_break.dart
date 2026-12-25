import 'package:flutter/foundation.dart';

/// State of a stitched ad break reported by the native HLS parser.
@immutable
class NativeVideoPlayerAdBreak {
  const NativeVideoPlayerAdBreak({
    this.isActive = false,
    this.position,
    this.total,
    this.remaining,
    this.duration,
  });

  /// No ad break playing. The default state.
  static const NativeVideoPlayerAdBreak inactive = NativeVideoPlayerAdBreak();

  /// Whether the playhead is inside a stitched ad break.
  final bool isActive;

  /// One-based position of this ad inside the pod.
  final int? position;

  /// Total number of ads in the pod.
  final int? total;

  /// Time left in this ad.
  final Duration? remaining;

  /// Full duration of this ad when known.
  final Duration? duration;

  factory NativeVideoPlayerAdBreak.fromMap(Map<dynamic, dynamic> map) {
    final bool active = map['isActive'] as bool? ?? false;
    if (!active) return inactive;
    final int? position = (map['position'] as num?)?.toInt();
    final int? total = (map['total'] as num?)?.toInt();
    final int? remainingMs = (map['remainingMs'] as num?)?.toInt();
    final int? durationMs = (map['durationMs'] as num?)?.toInt();
    return NativeVideoPlayerAdBreak(
      isActive: true,
      position: position,
      total: total,
      remaining: remainingMs == null
          ? null
          : Duration(milliseconds: remainingMs < 0 ? 0 : remainingMs),
      duration: durationMs == null
          ? null
          : Duration(milliseconds: durationMs < 0 ? 0 : durationMs),
    );
  }

  @override
  bool operator ==(Object other) {
    return other is NativeVideoPlayerAdBreak &&
        other.isActive == isActive &&
        other.position == position &&
        other.total == total &&
        other.remaining == remaining &&
        other.duration == duration;
  }

  @override
  int get hashCode =>
      Object.hash(isActive, position, total, remaining, duration);
}
