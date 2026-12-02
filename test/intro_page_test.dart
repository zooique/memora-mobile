/// 介绍页（App 内说明）测试：入口可达、返回正常、复制内容正确、版本要求上文案。
///
/// 为什么要锁这四条：介绍页是发版首屏的「用户能不能跑起来」说明面——
///   - 入口唯一（设置页「说明」卡片），不许再长出第二个并列说明入口；
///   - 插件版本要求（≥ 0.15.0）必须真的在屏上，否则用户装完连不上却不知道缺什么；
///   - 地址复制是唯一可操作的交付（本仓无 `url_launcher`），写错 URL 等于给错门牌；
///   - 返回路径要正常，不能把用户困在介绍页。
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memora_mobile/src/ui/app.dart';

/// 从主页进入设置页（介绍页的唯一入口在设置页的「说明」卡片里）。
Future<void> _openSettings(WidgetTester tester) async {
  await tester.pumpWidget(const MemoraMobileApp());
  await tester.tap(find.byIcon(Icons.settings_outlined));
  await tester.pumpAndSettle();
}

/// 从设置页点「说明」卡片进入介绍页（卡片可能在首屏之下，先滚动到位）。
Future<void> _openIntro(WidgetTester tester) async {
  final Finder entry = find.byKey(
    const ValueKey<String>('settings-about-entry'),
  );
  // 设置页加卡后说明卡在 viewport 外：ListView 懒构建（屏外子项还没 build，
  // finder 匹配 0 个会让 ensureVisible 求 single 失败），先拖到位再定位。
  for (int i = 0; i < 10 && entry.evaluate().isEmpty; i++) {
    await tester.drag(find.byType(ListView).first, const Offset(0, -300));
    await tester.pumpAndSettle();
  }
  await tester.ensureVisible(entry);
  await tester.pumpAndSettle();
  await tester.tap(entry);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('介绍页可从设置页进入、返回正常，文案写明插件版本要求', (WidgetTester tester) async {
    await _openSettings(tester);
    expect(find.text('设置'), findsOneWidget);

    await _openIntro(tester);
    // 进入的是介绍页，不是并列的第二个说明面。
    expect(find.text('关于 memora 手机端'), findsOneWidget);
    // 发版硬门槛：插件版本 ≥ 0.15.0 必须出现在屏上。
    expect(find.textContaining('≥ 0.15.0'), findsWidgets);
    // 用途与配对步骤的要素都在（说明「手机是遥控器」且要先在 PC 生成连接串）。
    expect(find.textContaining('遥控器'), findsOneWidget);
    expect(find.textContaining('远程控制'), findsWidgets);
    expect(find.textContaining('导入并连接'), findsOneWidget);

    // 返回设置页：不把用户困在介绍页。
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('设置'), findsOneWidget);
    expect(find.text('契约层自检'), findsOneWidget);
    expect(find.text('关于 memora 手机端'), findsNothing);
  });

  testWidgets('复制按钮写入剪贴板的是仓库地址与下载列表页地址', (WidgetTester tester) async {
    // 拦截平台通道，真实读回 Clipboard.setData 的文本（不靠「按钮存在」糊弄）。
    String? written;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (MethodCall call) async {
        if (call.method == 'Clipboard.setData') {
          written =
              (call.arguments as Map<dynamic, dynamic>)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await _openSettings(tester);
    await _openIntro(tester);

    // 仓库地址：固定 URL。
    final Finder repoCopy = find.byTooltip('复制仓库地址');
    await tester.ensureVisible(repoCopy);
    await tester.pumpAndSettle();
    await tester.tap(repoCopy);
    await tester.pumpAndSettle();
    expect(written, 'https://github.com/zooique/memora-mobile');

    // 下载地址：只写 Releases 列表页，不写带版本号的直链。
    final Finder downloadCopy = find.byTooltip('复制下载地址');
    await tester.ensureVisible(downloadCopy);
    await tester.pumpAndSettle();
    await tester.tap(downloadCopy);
    await tester.pumpAndSettle();
    expect(written, 'https://github.com/zooique/memora-mobile/releases');

    // 等复制提示的 SnackBar 自己收起，避免测试结束时残留计时器。
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });
}
