// 轮卡片身份行测试（2026-11-28）
//
// 钉住两件事，都是本轮真机反馈直接引出的：
//  1. 身份行（角色名 · 模型名）必须排在过程时间线**上面**——真机上曾出现
//     「思考」跑到名字上面，用户看不出是谁在干活；
//  2. 本轮 meta 被快照裁剪掉时，退回会话级角色；两处都没有才落到产品名 'Memora'
//     （不编造角色名，也不留空白主语）。
library;

import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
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
  String? createdAt,
  Object? changedFiles,
  Object? assistantLog,
  Object? truncated,
  Object? evidence,
  String? userName,
}) {
  return <String, Object?>{
    'id': 'r-1',
    'status': status,
    'createdAt': createdAt,
    'userMessage': <String, Object?>{
      'content': '帮我写个开头',
      if (userName != null) 'name': userName,
    },
    'assistantMessage': assistantText == null
        ? null
        : <String, Object?>{'content': assistantText},
    if (changedFiles != null) 'changedFiles': changedFiles,
    if (assistantLog != null) 'assistantLog': assistantLog,
    if (truncated != null) 'truncated': truncated,
    if (evidence != null) 'evidence': evidence,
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
Widget _host(
  Map<String, Object?> round, {
  String? sessionRole,
  RoundForm form = RoundForm.self,
  ValueChanged<String>? onOpenChangedFile,
  ValueChanged<String>? onQuoteAssistant,
  ValueChanged<String>? onQuoteUser,
}) {
  return MaterialApp(
    home: Scaffold(
      body: RoundCard(
        round: round,
        sessionRole: sessionRole,
        form: form,
        onOpenChangedFile: onOpenChangedFile,
        onQuoteAssistant: onQuoteAssistant,
        onQuoteUser: onQuoteUser,
      ),
    ),
  );
}

void main() {
  testWidgets('用户气泡右对齐且可选中，助手正文走 Markdown 渲染', (WidgetTester tester) async {
    await tester.pumpWidget(_host(_round(assistantText: '**这是我的回答**')));
    // 用户气泡仍是可系统长按复制的 SelectableText（只此一处：助手已换 MarkdownBody）。
    expect(
      find.byWidgetPredicate(
        (Widget widget) => widget is SelectableText && widget.data == '帮我写个开头',
      ),
      findsOneWidget,
    );
    // 助手正文走 MarkdownBody：raw `**` 不再裸露，渲染成富文本（RichText 星号不出现）。
    expect(find.byType(MarkdownBody), findsOneWidget);
    expect(find.text('这是我的回答', findRichText: true), findsOneWidget);
    expect(find.textContaining('**', findRichText: true), findsNothing);
    // 右对齐判据：用户气泡右缘贴着屏宽 85% 处，而非铺满整屏。
    final double screenWidth = MediaQuery.sizeOf(
      tester.element(find.byType(RoundCard)),
    ).width;
    final Rect bubble = tester.getRect(
      find.ancestor(
        of: find.byWidgetPredicate(
          (Widget w) => w is SelectableText && w.data == '帮我写个开头',
        ),
        matching: find.byType(Container),
      ),
    );
    expect(bubble.right, closeTo(screenWidth, 1.0));
  });

  testWidgets('轮底栏显示本轮起点时间 HH:MM（本地时区），且排在助手正文之后', (WidgetTester tester) async {
    // UTC 时间戳：本地时区为 GMT+8 的机器上应显示 18:05，不受格式化实现里取本地时区影响。
    await tester.pumpWidget(
      _host(
        _round(assistantText: '回答正文', createdAt: '2026-11-28T10:05:00.000Z'),
      ),
    );
    final DateTime local = DateTime.parse('2026-11-28T10:05:00.000Z').toLocal();
    final String expected =
        '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
    // 时间出现两处：用户气泡 footer + 轮底栏（与 PC 同构），两处都取同一本轮起点 ts。
    expect(find.text(expected), findsNWidgets(2));
    expect(find.byKey(const ValueKey<String>('user-clock')), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('round-clock')), findsOneWidget);
    expect(
      tester.getTopLeft(find.byKey(const ValueKey<String>('round-clock'))).dy,
      greaterThan(tester.getBottomLeft(find.byType(MarkdownBody)).dy),
      reason: '轮底栏时间必须排在助手正文之后',
    );
  });

  testWidgets('起点 ts 缺失 / 非法时底栏不显示时间（不拿当前时间冒充）', (WidgetTester tester) async {
    await tester.pumpWidget(_host(_round(assistantText: '回答正文')));
    // 助手正文已换 MarkdownBody，SelectableText 只剩用户气泡一处。
    expect(find.byType(SelectableText), findsOneWidget);
    // 用「没有任何 HH:MM 形态文本」判据，避免硬编码某个时区下的具体时刻。
    for (final Text element in tester.widgetList<Text>(find.byType(Text))) {
      expect(RegExp(r'^\d{2}:\d{2}$').hasMatch(element.data ?? ''), isFalse);
    }
  });

  testWidgets('底栏有整链复制按钮，内容与 PC roundChainText 同口径', (
    WidgetTester tester,
  ) async {
    // 拦截 platform channel，真实读回 Clipboard.setData 写入的文本（不靠「按钮存在」糊弄）。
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

    await tester.pumpWidget(
      _host(
        _round(
          assistantText: '第一段回答\n\n第二段回答',
          createdAt: '2026-11-28T10:05:00.000Z',
        ),
      ),
    );
    expect(find.byTooltip('复制整轮问答'), findsOneWidget);
    await tester.tap(find.byTooltip('复制整轮问答'));
    await tester.pump();
    // 整链 = 用户提问 + 全部回答，空行分隔；不含时间戳、不含角色名。
    expect(written, '帮我写个开头\n\n第一段回答\n\n第二段回答');
  });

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
    await tester.pumpWidget(
      _host(_round(metaRole: '严谨工程师', metaLlm: 'mimo-v2.6-flash')),
    );
    expect(find.text('严谨工程师'), findsOneWidget);
    expect(find.text('生成中…'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('严谨工程师')).dy,
      lessThan(tester.getTopLeft(find.byType(ProcessTimeline)).dy),
    );
  });

  testWidgets('本轮 meta 缺失 ⇒ 退回会话级角色；两处都没有 ⇒ 产品名兜底', (
    WidgetTester tester,
  ) async {
    // 长轮重开：meta 被快照裁掉，会话列表还记着角色
    await tester.pumpWidget(_host(_round(), sessionRole: '共鸣小说家'));
    expect(find.text('共鸣小说家'), findsOneWidget);

    // 旧档案：会话没记录角色、本轮也没有 meta ⇒ 用产品名兜底（不编造角色）
    await tester.pumpWidget(_host(_round()));
    expect(find.text('Memora'), findsOneWidget);
  });

  testWidgets('宝形态（assistant）：身份行与过程时间线隐藏，正文包灰底卡片，复制按钮保留', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      _host(
        _round(
          metaRole: '共鸣小说家',
          metaLlm: 'mimo-v2.6-flash',
          assistantText: '回答正文',
        ),
        sessionRole: '共鸣小说家',
        form: RoundForm.assistant,
      ),
    );

    // 身份行与过程线整段隐藏（PC body[data-form='assistant'] 同口径）。
    expect(find.text('共鸣小说家'), findsNothing);
    expect(find.textContaining('mimo-v2.6-flash'), findsNothing);
    expect(find.byType(ProcessTimeline), findsNothing);
    // 正文仍在，且外面套了带圆角的装饰容器（查 BoxDecoration 而非硬编码颜色）。
    expect(find.byType(MarkdownBody), findsOneWidget);
    expect(
      find.ancestor(
        of: find.byType(MarkdownBody),
        matching: find.byWidgetPredicate(
          (Widget w) =>
              w is Container &&
              w.decoration is BoxDecoration &&
              (w.decoration! as BoxDecoration).borderRadius != null,
        ),
      ),
      findsOneWidget,
    );
    // 底栏复制整链在宝形态保留（PC 助手形态也有，只是 hover 才显）。
    expect(find.byTooltip('复制整轮问答'), findsOneWidget);
  });

  testWidgets('「引用此回答」只在宝形态出现，工作会话不挂引用按钮', (WidgetTester tester) async {
    final Map<String, Object?> round = _round(assistantText: '回答正文');

    // 宝形态：按钮出现，点击回传本轮全部助手正文（前序段 + 末段，空行分隔）。
    final List<String> quoted = <String>[];
    await tester.pumpWidget(
      _host(round, form: RoundForm.assistant, onQuoteAssistant: quoted.add),
    );
    expect(find.byTooltip('引用此回答'), findsOneWidget);
    await tester.tap(find.byTooltip('引用此回答'));
    expect(quoted, <String>['回答正文']);

    // 工作会话：即便注入了回调也不建按钮（判据是 form，不是回调是否存在）。
    await tester.pumpWidget(_host(round, onQuoteAssistant: quoted.add));
    expect(find.byTooltip('引用此回答'), findsNothing);
  });

  testWidgets('「引用此回答」覆盖暂停-续跑的全部助手段（不含用户提问）', (WidgetTester tester) async {
    final List<String> quoted = <String>[];
    await tester.pumpWidget(
      _host(
        _round(
          assistantText: '最后一段',
          assistantLog: <Object?>[
            <String, Object?>{'content': '第一段'},
            <String, Object?>{'content': '第二段'},
          ],
        ),
        form: RoundForm.assistant,
        onQuoteAssistant: quoted.add,
      ),
    );
    await tester.tap(find.byTooltip('引用此回答'));
    expect(quoted, <String>['第一段\n\n第二段\n\n最后一段']);
  });

  testWidgets('生成中（无正文）不建「引用此回答」：空引用没有意义', (WidgetTester tester) async {
    final List<String> quoted = <String>[];
    await tester.pumpWidget(
      _host(_round(), form: RoundForm.assistant, onQuoteAssistant: quoted.add),
    );
    expect(find.byTooltip('引用此回答'), findsNothing);
  });

  testWidgets('用户气泡 footer：复制与时间两种形态都在，引用只在宝形态', (WidgetTester tester) async {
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

    final Map<String, Object?> round = _round(
      assistantText: '助手回答',
      createdAt: '2026-11-28T10:05:00.000Z',
    );
    final DateTime local = DateTime.parse('2026-11-28T10:05:00.000Z').toLocal();
    final String expectedClock =
        '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';

    // 两种形态都保留复制与时间；引用只在宝形态出现（与轮底「引用此回答」同一判据）。
    for (final RoundForm form in RoundForm.values) {
      final List<String> quoted = <String>[];
      await tester.pumpWidget(
        _host(round, form: form, onQuoteUser: quoted.add),
      );

      expect(find.byTooltip('复制本条'), findsOneWidget);
      expect(
        find.byTooltip('引用此气泡'),
        form == RoundForm.assistant ? findsOneWidget : findsNothing,
        reason: '$form 的用户气泡引用按钮应与「引用此回答」同判据（仅宝形态）',
      );
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey<String>('user-clock')))
            .data,
        expectedClock,
        reason: '$form 的 footer 时间取本轮起点 ts（与轮底栏同源）',
      );
      // 按钮在气泡外：不是 SelectableText 的后代，避免与长按选区菜单抢事件。
      expect(
        find.descendant(
          of: find.byType(SelectableText),
          matching: find.byTooltip('复制本条'),
        ),
        findsNothing,
      );

      // 复制的是「该条用户原文」，不是助手回答、也不是整轮链。
      written = null;
      await tester.tap(find.byTooltip('复制本条'));
      await tester.pump();
      expect(written, '帮我写个开头');

      if (form == RoundForm.assistant) {
        await tester.tap(find.byTooltip('引用此气泡'));
        expect(quoted, <String>['帮我写个开头']);
      } else {
        expect(quoted, isEmpty, reason: '工作会话用户气泡不挂引用');
      }
    }
  });

  testWidgets('宝形态未注入引用回调时用户 footer 只留复制与时间', (WidgetTester tester) async {
    await tester.pumpWidget(
      _host(
        _round(assistantText: '回答', createdAt: '2026-11-28T10:05:00.000Z'),
        form: RoundForm.assistant,
      ),
    );
    expect(find.byTooltip('复制本条'), findsOneWidget);
    expect(find.byTooltip('引用此气泡'), findsNothing);
  });

  testWidgets('宝内部种子轮没有用户气泡，也就没有 footer', (WidgetTester tester) async {
    await tester.pumpWidget(
      _host(
        _round(assistantText: '汇报', userName: '__internal_settlement_seed__'),
      ),
    );
    expect(find.byTooltip('复制本条'), findsNothing);
    expect(find.byTooltip('引用此气泡'), findsNothing);
  });

  testWidgets('底栏间距两种形态对齐：图标与时间留一点缝，左侧内缩一点', (WidgetTester tester) async {
    final Map<String, Object?> round = _round(
      assistantText: '回答正文',
      createdAt: '2026-11-28T10:05:00.000Z',
    );
    // 只看向轮底栏时间（用户气泡 footer 也有一枚同值时间，按 key 区分，不混成两个匹配）。
    final Finder clockFinder = find.byKey(
      const ValueKey<String>('round-clock'),
    );

    // 用卡片正文左缘作基准：底栏图标应内缩一点点（不是贴死，也不是工作会话原样的大缝）。
    for (final RoundForm form in RoundForm.values) {
      // 宝形态注入引用回调，让「引用此回答」真的建出来（真实页面恒注入）；
      // 否则助手底栏会退回「复制 + 时间」，测不到新增按钮后的间距。
      await tester.pumpWidget(
        _host(round, form: form, onQuoteAssistant: (String _) {}),
      );
      // 底栏最后一个动作：宝形态多一枚「引用此回答」，它才是紧邻时间的那个。
      final Finder lastAction = form == RoundForm.assistant
          ? find.byKey(const ValueKey<String>('round-quote-answer'))
          : find.byKey(const ValueKey<String>('round-copy-chain'));
      final Finder copyIcon = find.descendant(
        of: find.byKey(const ValueKey<String>('round-copy-chain')),
        matching: find.byIcon(Icons.copy_outlined),
      );
      // 度量图标本体（不是 Tooltip 外框）：图标应离卡片左缘 4px（Padding 内缩）。
      final double iconLeft = tester.getTopLeft(copyIcon).dx;
      final double gap =
          tester.getTopLeft(clockFinder).dx -
          tester
              .getTopRight(
                find.descendant(
                  of: lastAction,
                  matching: find.byIcon(
                    form == RoundForm.assistant
                        ? Icons.format_quote
                        : Icons.copy_outlined,
                  ),
                ),
              )
              .dx;
      expect(
        gap,
        inInclusiveRange(4, 10),
        reason: '$form 图标与时间留一点缝（6px），不紧贴死也不散开',
      );
      expect(iconLeft, greaterThan(0), reason: '$form 底栏图标不应贴着卡片左边缘');
      expect(find.byTooltip('复制整轮问答'), findsOneWidget);
    }
  });

  testWidgets('已收场轮默认折叠，点摘要展开后点文件回传原路径', (WidgetTester tester) async {
    final List<String> opened = <String>[];
    await tester.pumpWidget(
      _host(
        _round(
          assistantText: '改好了',
          status: 'complete',
          changedFiles: <Object?>['src/a.ts', 'docs/b.md'],
        ),
        onOpenChangedFile: opened.add,
      ),
    );
    // 默认折叠：只有摘要，文件名不出现
    expect(find.text('本轮改动了 2 个文件'), findsOneWidget);
    expect(find.text('src/a.ts'), findsNothing);
    // 展开后才出现文件行
    await tester.tap(find.text('本轮改动了 2 个文件'));
    await tester.pump();
    expect(find.text('src/a.ts'), findsOneWidget);
    await tester.tap(find.text('docs/b.md'));
    expect(opened, <String>['docs/b.md']);
  });

  testWidgets('运行中轮不显示清单（清单只做收场快照）', (WidgetTester tester) async {
    await tester.pumpWidget(
      _host(
        _round(
          assistantText: '进行中',
          status: 'running',
          changedFiles: <Object?>['src/a.ts'],
        ),
      ),
    );
    expect(find.textContaining('本轮改动了'), findsNothing);
    expect(find.text('src/a.ts'), findsNothing);
  });

  testWidgets('宝形态（assistant）不显示清单', (WidgetTester tester) async {
    await tester.pumpWidget(
      _host(
        _round(
          assistantText: '回答正文',
          status: 'complete',
          changedFiles: <Object?>['src/a.ts'],
        ),
        form: RoundForm.assistant,
      ),
    );
    expect(find.textContaining('本轮改动了'), findsNothing);
  });

  testWidgets('坏条目跳过而不拒整帧（非字符串 / 空串）', (WidgetTester tester) async {
    await tester.pumpWidget(
      _host(
        _round(
          assistantText: '改好了',
          status: 'complete',
          changedFiles: <Object?>['ok.ts', 42, '', null],
        ),
      ),
    );
    expect(find.text('本轮改动了 1 个文件'), findsOneWidget);
    await tester.tap(find.text('本轮改动了 1 个文件'));
    await tester.pump();
    expect(find.text('ok.ts'), findsOneWidget);
  });

  testWidgets('裁剪计数按对象读，提示没显示多少（不再是永不触发的布尔）', (WidgetTester tester) async {
    await tester.pumpWidget(
      _host(
        _round(
          assistantText: '回答正文',
          truncated: <String, Object?>{'processEvents': 7, 'assistantLog': 3},
        ),
      ),
    );
    expect(find.textContaining('更早的 7 条过程'), findsOneWidget);
    expect(find.textContaining('3 段前序回答'), findsOneWidget);

    // 未裁剪（字段缺省）不提示——不拿假信号吓人
    await tester.pumpWidget(_host(_round(assistantText: '回答正文')));
    expect(find.textContaining('手机端未显示'), findsNothing);
  });

  testWidgets('output_truncated 证据明示「模型没写完」，不与快照裁剪混为一谈', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      _host(
        _round(
          assistantText: '汇报只写了一半',
          status: 'complete',
          evidence: <Object?>[
            <String, Object?>{
              'type': 'web_search_result',
              'payload': <String, Object?>{'count': 0},
            },
            <String, Object?>{
              'type': 'output_truncated',
              'payload': <String, Object?>{'contentChars': 8},
            },
          ],
        ),
      ),
    );
    expect(
      find.byKey(const ValueKey<String>('round-output-truncated')),
      findsOneWidget,
    );
    expect(find.textContaining('模型输出上限截断'), findsOneWidget);
    // 没有远程快照裁剪计数时，不得顺手显示「手机端未显示…」。
    expect(find.textContaining('手机端未显示'), findsNothing);

    // 只有其他证据的旧轮不提示：不能按正文短或 status=complete 猜。
    await tester.pumpWidget(
      _host(
        _round(
          assistantText: '汇报只写了一半',
          status: 'complete',
          evidence: <Object?>[
            <String, Object?>{'type': 'empty_response'},
          ],
        ),
      ),
    );
    expect(
      find.byKey(const ValueKey<String>('round-output-truncated')),
      findsNothing,
    );
  });

  testWidgets('delivery_failed 证据明示「这一轮没交付」，与截断提示各占一行', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      _host(
        _round(
          assistantText: '',
          status: 'interrupted',
          evidence: <Object?>[
            <String, Object?>{
              'type': 'delivery_failed',
              'payload': <String, Object?>{'reason': 'stream-interrupted'},
            },
          ],
        ),
      ),
    );
    expect(
      find.byKey(const ValueKey<String>('round-delivery-failed')),
      findsOneWidget,
    );
    expect(find.textContaining('没交付完整内容'), findsOneWidget);
    // 交付失败不等于模型截断：不顺手点亮 output_truncated 那条提示。
    expect(
      find.byKey(const ValueKey<String>('round-output-truncated')),
      findsNothing,
    );

    // 只有 status=interrupted、没有证据的轮（用户主动停）不提示——盘面上这两件事同态。
    await tester.pumpWidget(
      _host(_round(assistantText: '我停了', status: 'interrupted')),
    );
    expect(
      find.byKey(const ValueKey<String>('round-delivery-failed')),
      findsNothing,
    );
  });

  test('delivery_failed 四因各有一句人话，未知因回落通用句', () {
    ({String reason, String text})? read(Object? reason) =>
        deliveryFailureNotice(<Object?>[
          <String, Object?>{
            'type': 'delivery_failed',
            'payload': <String, Object?>{'reason': reason},
          },
        ]);

    expect(read('empty-response')?.text, contains('没返回任何内容'));
    expect(read('dropped-tool-calls')?.text, contains('只发了工具调用'));
    expect(read('request-failed')?.text, contains('没送到上游'));
    expect(read('stream-interrupted')?.text, contains('输出中途断了'));
    // 未识别 / 缺失 reason：事实仍成立，只丢归因，不能静默不显示。
    expect(read('some-future-reason')?.reason, 'some-future-reason');
    expect(read('some-future-reason')?.text, contains('原因未标记'));
    expect(read(null)?.reason, 'unknown');
    expect(read(null)?.text, contains('原因未标记'));
    // 无证据 / 坏结构返回 null，不按 status 猜。
    expect(deliveryFailureNotice(null), isNull);
    expect(deliveryFailureNotice('delivery_failed'), isNull);
    expect(
      deliveryFailureNotice(<Object?>[
        42,
        <String, Object?>{'type': 'other'},
      ]),
      isNull,
    );
  });

  test('output_truncated 判据只认证据类型，坏数据不拖垮整轮', () {
    expect(hasOutputTruncatedEvidence(null), isFalse);
    expect(hasOutputTruncatedEvidence('output_truncated'), isFalse);
    expect(
      hasOutputTruncatedEvidence(<Object?>[
        null,
        42,
        <String, Object?>{'type': 'other'},
        <String, Object?>{'type': 'output_truncated'},
      ]),
      isTrue,
    );
  });

  testWidgets('step_limit_reached 明示步数撞顶，不冒充失败/截断', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      _host(
        _round(
          assistantText: '（撞顶提示）',
          status: 'complete',
          evidence: <Object?>[
            <String, Object?>{
              'type': 'step_limit_reached',
              'payload': <String, Object?>{'iteration': 120, 'limit': 120},
            },
          ],
        ),
      ),
    );
    expect(
      find.byKey(const ValueKey<String>('round-step-limit')),
      findsOneWidget,
    );
    // 文案带内核下发的上限数字；「不是出错」必须在场——撞顶不判失败
    expect(find.textContaining('120 步'), findsOneWidget);
    expect(find.textContaining('不是出错'), findsOneWidget);
    // 撞顶与截断/交付失败是不同证据：不顺手点亮另两条提示
    expect(
      find.byKey(const ValueKey<String>('round-output-truncated')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('round-delivery-failed')),
      findsNothing,
    );

    // 无证据的正常轮不提示（判据只认证据，不按 status 猜）
    await tester.pumpWidget(
      _host(_round(assistantText: '说完了', status: 'complete')),
    );
    expect(
      find.byKey(const ValueKey<String>('round-step-limit')),
      findsNothing,
    );
  });

  test('step_limit_reached 判据只认证据类型，缺 payload 回落通用句', () {
    String? read(Object? payload) => stepLimitNotice(<Object?>[
      <String, Object?>{'type': 'step_limit_reached', 'payload': payload},
    ]);

    // 正常载荷：文案带 limit 数字
    expect(read(<String, Object?>{'iteration': 120, 'limit': 120}), contains('120 步'));
    // payload 缺数字（旧轮 / 坏载荷）：撞顶事实仍成立，只丢数字，回落通用句
    expect(read(<String, Object?>{'iteration': 120}), contains('步数达到上限'));
    expect(read(null), contains('步数达到上限'));
    // 无证据 / 非数组 / 混入坏条目：null，旧轮保持原渲染
    expect(stepLimitNotice(null), isNull);
    expect(stepLimitNotice('step_limit_reached'), isNull);
    expect(
      stepLimitNotice(<Object?>[
        42,
        <String, Object?>{'type': 'other'},
      ]),
      isNull,
    );
  });

  testWidgets('搜索失败证据从 round.evidence 接到过程区，零命中不误报', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      _host(
        _round(
          assistantText: '我查一下',
          evidence: <Object?>[
            <String, Object?>{
              'type': 'web_search_result',
              'payload': <String, Object?>{
                'count': 0,
                'titles': <Object?>[],
                'degraded': true,
              },
            },
          ],
        ),
      ),
    );
    // 先展开过程时间线（证据警告在展开区）；测试桩里的 thinking 不参与摘要计数，
    // 所以不点摘要文案，直接点该组件的第一个展开开关。
    await tester.tap(
      find
          .descendant(
            of: find.byType(ProcessTimeline),
            matching: find.byType(InkWell),
          )
          .first,
    );
    await tester.pump();
    expect(
      find.byKey(const ValueKey<String>('process-search-degraded')),
      findsOneWidget,
    );

    // 先卸载，重置 ProcessTimeline 的展开状态，避免第二次点击变成「收起」。
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(
      _host(
        _round(
          assistantText: '确实没有',
          evidence: <Object?>[
            <String, Object?>{
              'type': 'web_search_result',
              'payload': <String, Object?>{'count': 0, 'titles': <Object?>[]},
            },
          ],
        ),
      ),
    );
    await tester.tap(
      find
          .descendant(
            of: find.byType(ProcessTimeline),
            matching: find.byType(InkWell),
          )
          .first,
    );
    await tester.pump();
    expect(
      find.byKey(const ValueKey<String>('process-search-degraded')),
      findsNothing,
    );
  });

  testWidgets('暂停-续跑的前序回答一起渲染，整链复制含全部段', (WidgetTester tester) async {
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

    await tester.pumpWidget(
      _host(
        _round(
          assistantText: '最后一段',
          assistantLog: <Object?>[
            <String, Object?>{'content': '第一段'},
            <String, Object?>{'content': ''},
            <String, Object?>{'content': '第二段'},
          ],
        ),
      ),
    );
    // 前序段与末段都上屏（空段跳过）
    expect(find.textContaining('第一段', findRichText: true), findsOneWidget);
    expect(find.textContaining('第二段', findRichText: true), findsOneWidget);
    expect(find.textContaining('最后一段', findRichText: true), findsOneWidget);

    await tester.tap(find.byTooltip('复制整轮问答'));
    await tester.pump();
    expect(written, '帮我写个开头\n\n第一段\n\n第二段\n\n最后一段');
  });

  testWidgets('宝内部种子轮不画用户气泡，内部指令也不进复制链', (WidgetTester tester) async {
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

    await tester.pumpWidget(
      _host(
        _round(
          assistantText: '本轮汇报：已完成',
          userName: '__internal_settlement_seed__',
        ),
      ),
    );
    // 内部唤醒指令只进模型上下文：不上用户气泡
    expect(
      find.byWidgetPredicate(
        (Widget w) => w is SelectableText && w.data == '帮我写个开头',
      ),
      findsNothing,
    );
    // 助手主动汇报正文照常显示
    expect(find.textContaining('本轮汇报', findRichText: true), findsOneWidget);

    await tester.tap(find.byTooltip('复制整轮问答'));
    await tester.pump();
    expect(written, '本轮汇报：已完成');
  });

  testWidgets('真正由 memora宝 发送的托管输入仍画用户气泡（不误伤）', (WidgetTester tester) async {
    await tester.pumpWidget(
      _host(_round(assistantText: '收到', userName: 'memora宝')),
    );
    expect(
      find.byWidgetPredicate(
        (Widget w) => w is SelectableText && w.data == '帮我写个开头',
      ),
      findsOneWidget,
    );
  });
}
