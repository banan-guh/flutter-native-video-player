# flutter-native-video-player

ermchat's fork of [plug-and-pay/flutter-native-video-player](https://github.com/plug-and-pay/flutter-native-video-player), an MIT-licensed Flutter plugin that wraps AVPlayer on iOS and ExoPlayer (Media3) on Android.

This fork exists to carry a small set of native player changes needed by ermchat. Upstream remains the source of general fixes and features.

## Fork status

Current patches are in progress. Planned or active changes on `ermchat-patches`:

- Optional low-latency playback for Twitch live HLS, off by default.
  - Android: opt-in prefetch segment promotion, target duration rewriting, live configuration and load control tuning.
  - iOS: opt-in playlist resource loader that promotes Twitch prefetch segments, plus configurable live edge offset.
  - Dart API passthrough so apps can toggle low latency at runtime.
- Twitch stitched-ad break parsing exposed as native events, planned to replace ermchat's Dart manifest polling.

Nothing is enabled unless the host app opts in. Defaults stay stock for VOD and other streams.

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
final controller = NativeVideoPlayerController(id: 1, autoPlay: true);

await controller.initialize();
await controller.load(
  url: 'https://example.com/master.m3u8',
  headers: {'Referer': 'https://example.com'},
);
```

```dart
NativeVideoPlayer(controller: controller)
```

The upstream README and `example/` directory remain useful for full API coverage.

## Platform setup

- Android: no manifest changes required.
- iOS: add `audio` and `picture-in-picture` to `UIBackgroundModes` in `Info.plist` for background audio and PiP. See upstream documentation for AirPlay and local network setup.

## License

MIT. See [LICENSE](LICENSE).

Fork changes are adapted from [tommyxchow/flutter-native-video-player](https://github.com/tommyxchow/flutter-native-video-player) (`frosty-patches` branch), also MIT licensed, Copyright (c) 2025 Better Native Video Player Contributors. The license notice is preserved in this repository.
