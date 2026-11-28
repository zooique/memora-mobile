// 轮卡片身份行测试（2026-11-28）
//
// 钉住两件事，都是本轮真机反馈直接引出的：
//  1. 身份行（角色名 · 模型名）必须排在过程时间线**上面**——真机上曾出现
//     「思考」跑到名字上面，用户看不出是谁在干活；
//  2. 本轮 meta 被快照裁剪掉时，退回会话级角色；两处都没有才落到产品名 'Memora'
//     （不编造角色名，也不留空白主语）。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memora_mobile/src/ui/process_timeline.dart';
import 'package:memora_mobile/src/ui/session_detail_page.dart';

/// 造一轮：`metaRole` / `metaLlm` 为 null = 本轮没有 meta（模拟长轮被裁剪）。
Map<String, Object?> _round({
  String? metaRole,
  String? metaLlm,
  String? assistantText,
  String status = 'running',
}) {
  return <String, Object?>{
    'id': 'r-1',
    'status': status,
    'userMessage': <String, Object?>{'content': '帮我写个开头'},
    'assistantMessage': assistantText == null
        ? null
        : <String, Object?>{'content': assistantText},
    'processEvents': <Object?>[
      if (metaRole != null)
        <String, Object?>{
          'type': 'meta',
          'seq': 1,
          'ts': '2026-11-28T10:00:00.000Z',
          'payload': <String, Object?>{'role': metaRole, 'llm': metaLlm},
        },
      <String, Object?>{
        'type': 'thinking',
        'seq': 2,
        'ts': '2026-11-28T10:00:01.000Z',
        'payload': <String, Object?>{'phase': 'llm_calling'},
      },
    ],
  };
}

/// 把轮卡片放进最小可用宿主（MaterialApp 提供 MaterialLocalizations）。
Widget _host(Map<String, Object?> round, {String? sessionRole}) {
  return MaterialApp(
    home: Scaffold(
      body: RoundCard(round: round, sessionRole: sessionRole),
    ),
  );
}

void main() {
  testWidgets('身份行在过程时间线之上，且显示 角色名 · 模型名', (WidgetTester tester) async {
    await tester.pumpWidget(
      _host(_round(metaRole: '共鸣小说家', metaLlm: 'mimo-v2.6-flash')),
    );

    final Finder role = find.text('共鸣小说家');
    final Finder timeline = find.byType(ProcessTimeline);
    expect(role, findsOneWidget);
    expect(timeline, findsOneWidget);
    // 模型名跟在角色名后面（同一行），用文本包含断言即可
    expect(find.textContaining('mimo-v2.6-flash'), findsOneWidget);

    // 顺序判据：角色名在时间线上面（真机回归点是这条）
    expect(
      tester.getTopLeft(role).dy,
      lessThan(tester.getTopLeft(timeline).dy),
      reason: '身份行必须排在过程时间线之前',
    );
  });

  testWidgets('生成中也要有身份行（正文未到，主语不能缺席）', (WidgetTester tester) async {
    await tester.pumpWidget(_host(_round(metaRole: '严谨工程师', metaLlm: 'mimo-v2.6-flash')));
    expect(find.text('严谨工程师'), findsOneWidget);
    expect(find.text('生成中…'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('严谨工程师')).dy,
      lessThan(tester.getTopLeft(find.byType(ProcessTimeline)).dy),
    );
  });

  testWidgets('本轮 meta 缺失 ⇒ 退回会话级角色；两处都没有 ⇒ 产品名兜底', (WidgetTester tester) async {
    // 长轮重开：meta 被快照裁掉，会话列表还记着角色
    await tester.pumpWidget(_host(_round(), sessionRole: '共鸣小说家'));
    expect(find.text('共鸣小说家'), findsOneWidget);

    // 旧档案：会话没记录角色、本轮也没有 meta ⇒ 用产品名兜底（不编造角色）
    await tester.pumpWidget(_host(_round()));
    expect(find.text('Memora'), findsOneWidget);
  });
}
