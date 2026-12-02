// 会话详情页销毁期的「关闭会话」时序测试（2026-11-29）
//
// 复现并锁定一条真机异常：离开会话详情时，`_SessionDetailPageState.dispose` 同步调
// `controller.closeSession()` → `_notify()` → 父级监听者 `setState`，而此刻正处于
// `finalizeTree`（widget 树锁定期），框架抛
// 「setState() or markNeedsBuild() called when widget tree was locked」。
//
// 修法：把 closeSession 延后到本帧结束（addPostFrameCallback），树已解锁后再通知。
// 本测试用「父级监听者 + 子页销毁」的最小树复刻该时序：
//   - 父级 State 监听控制器并在通知时 setState（等价 HomeView._onChanged）；
//   - 通过整棵树替换让 SessionDetailPage 在 finalizeTree 中被 unmount（子先于父销毁）。
// 变异自证：若 dispose 改回同步 closeSession，本测试会在取异常处红。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memora_mobile/src/ui/connection_controller.dart';
import 'package:memora_mobile/src/ui/session_detail_page.dart';

/// 父级宿主：监听控制器并在通知时 setState（复刻 HomeView 的真实行为）。
class _ListenerParent extends StatefulWidget {
  const _ListenerParent({required this.controller, required this.showDetail});

  /// 被监听的连接控制器（真实实例，store 置空）。
  final BridgeConnectionController controller;

  /// true = 显示会话详情子页；false = 仅显示占位（用于触发子页销毁）。
  final bool showDetail;

  @override
  State<_ListenerParent> createState() => _ListenerParentState();
}

class _ListenerParentState extends State<_ListenerParent> {
  /// 每次通知自增，仅用于制造一次真实的重建（值本身不参与断言）。
  int _ticks = 0;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onChanged);
  }

  /// 控制器通知 → setState。若发生在 widget 树锁定期间即为异常来源。
  void _onChanged() => setState(() => _ticks += 1);

  @override
  void dispose() {
    widget.controller.removeListener(_onChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: widget.showDetail
          ? SessionDetailPage(
              controller: widget.controller,
              sid: 's-1',
              title: '测试会话',
            )
          : const Scaffold(body: Text('已离开')),
    );
  }
}

void main() {
  testWidgets('离开会话详情：closeSession 延后通知，不在树锁定态 setState', (
    WidgetTester tester,
  ) async {
    final BridgeConnectionController controller = BridgeConnectionController(
      store: null,
    );

    // 打开详情
    await tester.pumpWidget(
      _ListenerParent(controller: controller, showDetail: true),
    );
    await tester.pump();

    // 离开详情：整棵树替换 ⇒ 子页在 finalizeTree 中被 unmount ⇒ 触发 dispose
    await tester.pumpWidget(
      _ListenerParent(controller: controller, showDetail: false),
    );
    // 再走一帧，执行延后的 closeSession
    await tester.pump();

    // 关键断言：销毁期没有把 setState 打进锁定的树
    expect(tester.takeException(), isNull);
    // 延后的关闭最终生效
    expect(controller.activeView, isNull);
  });
}
