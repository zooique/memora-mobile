/// 设置页（首切片）：宿主桥地址输入 + 契约层自检。
///
/// 自检按钮**实跑**一次 [parseFrame] 并把运行期结果贴到屏上——
/// 不写「契约层已就绪」这类静态文案（静态文案会与代码漂移，且没有测试会红）。
library;

import 'package:material_ui/material_ui.dart';
import 'package:memora_mobile/memora_mobile.dart';

/// 设置页。
class SettingsPage extends StatefulWidget {
  /// 构建设置页。
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

/// [SettingsPage] 的状态：两个地址输入框 + 自检结果。
class _SettingsPageState extends State<SettingsPage> {
  /// 宿主桥地址输入；默认值只是占位，联调时以宿主实际监听地址为准。
  final TextEditingController _hostController =
      TextEditingController(text: '192.168.1.218');

  /// 宿主桥端口输入；与宿主 `MEMORA_REMOTE_BRIDGE_PORT` 对应。
  final TextEditingController _portController =
      TextEditingController(text: '47999');

  /// 自检结果文案；null 表示还没点过。
  String? _selfTestResult;

  /// 自检是否通过；null 表示还没点过（用于决定结果文字颜色）。
  bool? _selfTestPassed;

  @override
  void dispose() {
    _hostController.dispose();
    _portController.dispose();
    super.dispose();
  }

  /// 实跑一次契约解析，把结果写回页面。
  ///
  /// 用最小合法 snapshot 封套（字段形状与主仓 golden fixture 一致）；
  /// 只有解析出 [SnapshotFrame] 才算通过。
  void _runContractSelfTest() {
    const String rawFrame = '{"t":"evt","kind":"snapshot","sid":"self-test",'
        '"seq":0,"p":{"state":{"phase":"idle"},"rounds":[],"pendingQueue":[]}}';
    try {
      final WireFrame frame = parseFrame(rawFrame);
      setState(() {
        _selfTestPassed = frame is SnapshotFrame;
        _selfTestResult = frame is SnapshotFrame
            ? '契约层 OK：snapshot → ${frame.runtimeType}，phase=${frame.phase}'
            : '契约层异常：期望 SnapshotFrame，实际 ${frame.runtimeType}';
      });
    } on Object catch (error) {
      // 解析失败也必须上屏，不许静默吞掉——否则「契约层坏了」会表现成「点了没反应」。
      setState(() {
        _selfTestPassed = false;
        _selfTestResult = '契约层失败：$error';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text('PC 宿主桥', style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _hostController,
                    decoration: const InputDecoration(
                      labelText: '地址',
                      hintText: '如 192.168.1.218',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _portController,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: '端口',
                      hintText: '如 47999',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text('契约层自检', style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 8),
                  Text(
                    '用一份最小快照帧实跑解析，确认本 App 与主仓契约真源没有脱节。',
                    style: Theme.of(context)
                        .textTheme
                        .bodySmall
                        ?.copyWith(color: colors.outline),
                  ),
                  const SizedBox(height: 12),
                  FilledButton.tonal(
                    onPressed: _runContractSelfTest,
                    child: const Text('运行自检'),
                  ),
                  if (_selfTestResult != null) ...<Widget>[
                    const SizedBox(height: 12),
                    Text(
                      _selfTestResult!,
                      style: TextStyle(
                        color: _selfTestPassed == true ? colors.primary : colors.error,
                        fontFamily: 'Consolas',
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text('说明', style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 8),
                  Text(
                    '手机端只读 PC 上的会话与轮次；命令按宿主权限档位放行。'
                    '连接使用双向证书指纹固定（mTLS），首次配对需在 PC 上确认口令。',
                    style: Theme.of(context)
                        .textTheme
                        .bodySmall
                        ?.copyWith(color: colors.outline),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
