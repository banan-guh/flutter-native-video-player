# flutter-native-video-player

ermchat's fork of [plug-and-pay/flutter-native-video-player](https://github.com/plug-and-pay/flutter-native-video-player), an MIT-licensed Flutter plugin that wraps AVPlayer on iOS and ExoPlayer (Media3) on Android.

This fork exists to carry a small set of native player changes needed by ermchat. Upstream remains the source of general fixes and features.

## Fork changes

- Optional low-latency playback for live HLS, off by default.
  - Android: media3 HLS parser promotes Twitch `#EXT-X-TWITCH-PREFETCH` segments and rewrites target duration, MediaItem live configuration sets the live edge offset and catch-up speeds, and the player gets low-latency buffer tuning when created with low latency enabled.
  - iOS: an `AVAssetResourceLoaderDelegate` rewrites master and media playlists, promotes prefetch segments, lowers target duration, and sets `configuredTimeOffsetFromLive`. If the proxied item fails to load, it retries once with the plain URL so playback falls back to normal latency.
  - Dart API: `NativeVideoPlayerLowLatencyConfig` and `controller.setLowLatencyConfig(...)`. Also accepts the config in `NativeVideoPlayerController` creation params and `load` when enabled.
- Native Twitch stitched-ad parsing on both platforms.
  - Reads `#EXT-X-DATERANGE` tags with `CLASS="twitch-stitched-ad"` or Twitch ad attributes.
  - Emits `adBreakChanged` updates with `isActive`, `position`, `total`, `remainingMs` and `durationMs`.
  - Dart API: `controller.adBreak` and `controller.adBreakStream`.
- Defaults remain stock platform behavior for VOD and non-opt-in streams.

## Branch layout

- `master` mirrors upstream and is kept clean for GitHub's Sync fork button.
- `ermchat-patches` is the default branch and carries fork changes.
- To sync, update `master` from upstream, then merge `master` into `ermchat-patches`.

Pin ermchat's dependency to a commit on `ermchat-patches`:

```yaml
dependencies:
  better_native_video_player:
    git:
      url: https://github.com/banan-guh/flutter-native-video-player.git
      ref: <commit-sha>
```

For local development, a `path:` dependency works the same way.

## What the plugin is

`better_native_video_player` gives Flutter apps native playback with app-drawn controls:

- AVPlayer on iOS and ExoPlayer on Android
- HLS, MP4, local files and live streams
- quality, audio track and caption selection
- Picture-in-Picture, fullscreen, background audio and lock screen controls
- AirPlay on iOS and Chromecast support
- DRM, playlists, offline downloads and playback analytics in upstream

Upstream documentation and examples are at [plug-and-pay/flutter-native-video-player](https://github.com/plug-and-pay/flutter-native-video-player). Check the source for exact API details while this fork is under development.

## Basic usage

```dart
final controller = NativeVideoPlayerController(
  id: 1,
  autoPlay: true,
  showNativeControls: false,
);

await controller.initialize();
await controller.load(
  url: 'https://example.com/master.m3u8',
  headers: {'Referer': 'https://example.com'},
);
```

```dart
NativeVideoPlayer(controller: controller)
```

Opt-in low latency and listen for stitched-ad updates:

```dart
await controller.setLowLatencyConfig(
  const NativeVideoPlayerLowLatencyConfig(enabled: true),
);

controller.adBreakStream.listen((adBreak) {
  if (adBreak.isActive) {
    print('Ad ${adBreak.position}/${adBreak.total}: ${adBreak.remaining}');
  }
});
```

Low latency and ad events are opt-in or passive: with no config passed, playback matches the stock plugin.

## Platform setup

- Android: no manifest changes required.
- iOS: add `audio` and `picture-in-picture` to `UIBackgroundModes` in `Info.plist` for background audio and PiP. See upstream documentation for AirPlay and local network setup.

## License

MIT. See [LICENSE](LICENSE).

Fork changes are adapted from [tommyxchow/flutter-native-video-player](https://github.com/tommyxchow/flutter-native-video-player) (`frosty-patches` branch), also MIT licensed, Copyright (c) 2025 Better Native Video Player Contributors. The license notice is preserved in this repository.
