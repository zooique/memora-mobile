/// 后台保活（电池豁免通道）测试：状态映射 + 设置页卡片 + 按钮投递。
///
/// 通道真源在 `MainActivity.kt`；本测试用 mock 打桩 Kotlin 侧应答，
/// 钉住 Dart 侧的三态降级语义（未知一律不炸、不谎报「已豁免」）。
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memora_mobile/src/platform/power_optimize.dart';
import 'package:memora_mobile/src/ui/connection_controller.dart';
import 'package:memora_mobile/src/ui/settings_page.dart';

/// 被测通道（与 MainActivity.kt 的 CHANNEL 同值）。
const MethodChannel powerChannel = MethodChannel('zooique.memora/power');

/// 记录到的通道调用方法名。
final List<String> calls = <String>[];

/// 打桩：按 [reply] 应答；null = 不设 handler（模拟 MissingPluginException）。
void mockPower({required Object? Function(MethodCall call)? reply}) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
        powerChannel,
        reply == null
            ? null
            : (MethodCall call) async {
                calls.add(call.method);
                return reply(call);
              },
      );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(calls.clear);

  group('PowerOptimize.status 三态映射', () {
    test('通道回 true → exempt', () async {
      mockPower(reply: (_) => true);
      expect(await PowerOptimize.status(), BatteryExemptionStatus.exempt);
    });

    test('通道回 false → notExempt', () async {
      mockPower(reply: (_) => false);
      expect(await PowerOptimize.status(), BatteryExemptionStatus.notExempt);
    });

    test('通道抛 PlatformException → unknown（不炸、不谎报）', () async {
      mockPower(reply: (_) => throw PlatformException(code: 'oem-stripped'));
      expect(await PowerOptimize.status(), BatteryExemptionStatus.unknown);
    });

    test('通道不存在（非 Android / MissingPlugin）→ unknown', () async {
      mockPower(reply: null);
      expect(await PowerOptimize.status(), BatteryExemptionStatus.unknown);
    });

    test('requestIgnore / openAppSettings 失败一律 false（不让异常上抛到 UI）', () async {
      mockPower(reply: (_) => throw PlatformException(code: 'denied'));
      expect(await PowerOptimize.requestIgnore(), isFalse);
      expect(await PowerOptimize.openAppSettings(), isFalse);
    });
  });

  testWidgets('设置页「后台保活」卡片：状态随通道应答上屏，按钮投递到通道', (WidgetTester tester) async {
    mockPower(reply: (_) => false); // 未豁免 → 应出现「请求豁免」按钮
    final BridgeConnectionController controller = BridgeConnectionController(
      store: null,
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(home: SettingsPage(controller: controller)),
    );
    // initState 的异步查询要一拍才落定
    await tester.pumpAndSettle();

    expect(find.text('后台保活'), findsOneWidget);
    expect(find.text('电池豁免：未开启'), findsOneWidget);
    expect(find.text('请求豁免'), findsOneWidget);

    calls.clear();
    await tester.tap(find.text('打开应用设置'));
    await tester.pumpAndSettle();
    expect(calls, contains('openAppSettings'));
  });

  testWidgets('已豁免时不显示「请求豁免」（按钮面随状态收敛）', (WidgetTester tester) async {
    mockPower(reply: (_) => true);
    final BridgeConnectionController controller = BridgeConnectionController(
      store: null,
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(home: SettingsPage(controller: controller)),
    );
    await tester.pumpAndSettle();

    expect(find.text('电池豁免：已开启'), findsOneWidget);
    expect(find.text('请求豁免'), findsNothing);
    expect(find.text('打开应用设置'), findsOneWidget);
  });
}
