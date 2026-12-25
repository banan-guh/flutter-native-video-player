import 'package:better_native_video_player/better_native_video_player.dart';
import 'package:better_native_video_player/src/platform/video_player_method_channel.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel nativeChannel = MethodChannel('native_video_player');
  final List<MethodCall> calls = <MethodCall>[];
  NativeVideoPlayerController? testController;

  setUp(() {
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(nativeChannel, (call) async {
          calls.add(call);
          if (call.method == 'getAvailableQualities') return <Object?>[];
          return null;
        });
  });

  tearDown(() async {
    await testController?.dispose().timeout(
      const Duration(seconds: 1),
      onTimeout: () {},
    );
    testController = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(nativeChannel, null);
  });

  test('low latency config maps defaults and custom fields', () {
    const config = NativeVideoPlayerLowLatencyConfig();
    expect(config.enabled, isFalse);
    expect(config.toMap()['targetOffsetMs'], 2000);
    expect(config.toMap()['maxPrefetchSegments'], 1);

    final custom = config.copyWith(
      enabled: true,
      targetOffset: const Duration(milliseconds: 1500),
      maxPrefetchSegments: 0,
    );
    expect(custom.enabled, isTrue);
    expect(custom.toMap()['targetOffsetMs'], 1500);
    expect(custom.toMap()['maxPrefetchSegments'], 0);
    expect(custom == config.copyWith(enabled: true), isFalse);
  });

  test('ad break model parses inactive and active payloads', () {
    expect(
      NativeVideoPlayerAdBreak.fromMap({'isActive': false}),
      NativeVideoPlayerAdBreak.inactive,
    );
    final active = NativeVideoPlayerAdBreak.fromMap({
      'isActive': true,
      'position': 2,
      'total': 7,
      'remainingMs': 30400,
      'durationMs': 30235,
    });
    expect(active.isActive, isTrue);
    expect(active.position, 2);
    expect(active.total, 7);
    expect(active.remaining, const Duration(milliseconds: 30400));
    expect(active.duration, const Duration(milliseconds: 30235));
  });

  test('method channel forwards low latency config with view id', () async {
    final channel = VideoPlayerMethodChannel(primaryPlatformViewId: 4);
    final config = const NativeVideoPlayerLowLatencyConfig(
      enabled: true,
      targetOffset: Duration(milliseconds: 1500),
    );
    await channel.setLowLatencyConfig(config.toMap());

    expect(calls, hasLength(1));
    expect(calls.single.method, 'setLowLatencyConfig');
    expect(calls.single.arguments, {'viewId': 4, 'config': config.toMap()});
  });

  test('load includes low latency config only when provided', () async {
    final channel = VideoPlayerMethodChannel(primaryPlatformViewId: 4);
    await channel.load(url: 'https://example.com/a.m3u8', autoPlay: false);
    expect((calls.single.arguments as Map)['lowLatencyConfig'], isNull);

    calls.clear();
    final config = const NativeVideoPlayerLowLatencyConfig(enabled: true);
    await channel.load(
      url: 'https://example.com/a.m3u8',
      autoPlay: false,
      lowLatencyConfig: config.toMap(),
    );
    expect((calls.single.arguments as Map)['lowLatencyConfig'], config.toMap());
  });

  testWidgets(
    'controller routes ad break events and sends low latency config',
    (tester) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const int controllerId = 8801;
      const int viewId = 9801;
      MockStreamHandlerEventSink? viewSink;
      messenger.setMockStreamHandler(
        EventChannel('native_video_player_controller_$controllerId'),
        MockStreamHandler.inline(onListen: (arguments, events) {}),
      );
      messenger.setMockStreamHandler(
        EventChannel('native_video_player_$viewId'),
        MockStreamHandler.inline(
          onListen: (arguments, events) {
            viewSink = events;
          },
        ),
      );

      final controller = NativeVideoPlayerController(id: controllerId);
      testController = controller;
      await tester.pumpWidget(const SizedBox());
      final BuildContext context = tester.element(find.byType(SizedBox));
      await controller.onPlatformViewCreated(viewId, context);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump();

      final List<NativeVideoPlayerAdBreak> events =
          <NativeVideoPlayerAdBreak>[];
      controller.adBreakStream.listen(events.add);

      viewSink!.success({
        'event': 'adBreakChanged',
        'isActive': true,
        'position': 2,
        'total': 7,
        'remainingMs': 30000,
        'durationMs': 30235,
      });
      viewSink!.success({
        'event': 'adBreakChanged',
        'isActive': true,
        'position': 2,
        'total': 7,
        'remainingMs': 29000,
        'durationMs': 30235,
      });
      viewSink!.success({'event': 'adBreakChanged', 'isActive': false});
      await tester.pump();

      expect(events, hasLength(3));
      expect(events[0].position, 2);
      expect(events[0].total, 7);
      expect(events[1].remaining, const Duration(milliseconds: 29000));
      expect(events[2], NativeVideoPlayerAdBreak.inactive);
      expect(controller.adBreak, NativeVideoPlayerAdBreak.inactive);

      const config = NativeVideoPlayerLowLatencyConfig(enabled: true);
      await controller.setLowLatencyConfig(config);
      expect(controller.lowLatencyConfig, config);
      expect(
        calls.where((call) => call.method == 'setLowLatencyConfig').single,
        isA<MethodCall>().having((call) => call.arguments, 'arguments', {
          'viewId': viewId,
          'config': config.toMap(),
        }),
      );
    },
  );
}
