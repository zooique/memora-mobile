/// 设置页 —— **配对导入入口**：粘贴连接串 → 连接 → 之后免口令重连。
///
/// 为什么不再手工填地址 / 端口：mTLS 需要服务端证书 DER 与客户端身份，手抄不可能替代连接串；
/// 保留两个「填了也连不上」的输入框只会制造假入口（点了必然失败，却看起来像支持）。
///
/// 自检按钮**实跑**一次 [parseFrame] 并把运行期结果贴到屏上——
/// 不写「契约层已就绪」这类静态文案（静态文案会与代码漂移，且没有测试会红）。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:memora_mobile/memora_mobile.dart';
import 'package:memora_mobile/src/platform/power_optimize.dart';

import 'connection_controller.dart';
import 'intro_page.dart';

/// 设置页。
class SettingsPage extends StatefulWidget {
  /// 构建设置页。
  ///
  /// @param controller 连接控制器（与会话页共用同一份）
  const SettingsPage({super.key, required this.controller});

  /// 连接控制器。
  final BridgeConnectionController controller;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

/// [SettingsPage] 的状态：连接串输入 + 档案列表 + 自检结果。
class _SettingsPageState extends State<SettingsPage> {
  /// 配对连接串输入框（粘贴一次即导入）。
  final TextEditingController _linkController = TextEditingController();

  /// 备注名输入框（可选；导入时随档案落盘，纯本地展示）。
  final TextEditingController _labelController = TextEditingController();

  /// 自检结果文案；null 表示还没点过。
  String? _selfTestResult;

  /// 自检是否通过；null 表示还没点过（用于决定结果文字颜色）。
  bool? _selfTestPassed;

  /// 电池豁免状态（进页面查一次；请求 / 设置页回来后重查）。
  BatteryExemptionStatus _exemption = BatteryExemptionStatus.unknown;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onConnectionChanged);
    unawaited(_refreshExemption());
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onConnectionChanged);
    _linkController.dispose();
    _labelController.dispose();
    super.dispose();
  }

  /// 连接状态变化时重建页面（错误 / 状态文案随控制器走）。
  void _onConnectionChanged() {
    if (mounted) setState(() {});
  }

  /// 重查电池豁免状态（系统对话框 / 设置页返回后状态可能已变）。
  Future<void> _refreshExemption() async {
    final BatteryExemptionStatus next = await PowerOptimize.status();
    if (mounted) setState(() => _exemption = next);
  }

  /// 豁免状态的展示文案（唯一落点；含 unknown 的手动检查引导）。
  String get _exemptionLabel => switch (_exemption) {
    BatteryExemptionStatus.exempt => '已开启',
    BatteryExemptionStatus.notExempt => '未开启',
    BatteryExemptionStatus.unknown => '无法查询（请在系统设置中手动允许后台运行）',
  };

  /// 导入连接串并连接（失败原因由控制器写进 error，不在这里猜）。
  Future<void> _importLink() async {
    final String label = _labelController.text.trim();
    await widget.controller.importLinkAndConnect(
      _linkController.text.trim(),
      label: label,
    );
    // await 期间页面可能已被关闭（State 已 dispose），此时再碰 TextEditingController 会抛错
    if (!mounted) return;
    // 导入成功才清空连接串：串里含客户端私钥材料，不该长期留在输入框里；
    // 失败保留原文——用户可以直接改一处重试，不用重新复制。
    if (widget.controller.status == BridgeConnectionStatus.connected) {
      _linkController.clear();
    }
    // 备注名是一次性输入：导入后清空，避免下一台 PC 误用上一台的名字
    if (label.isNotEmpty) _labelController.clear();
  }

  /// 档案展示名：有备注用备注，没有回落 endpoint（不编序号，不空着）。
  String _displayName(PairingProfile profile) =>
      profile.label.isNotEmpty ? profile.label : profile.endpoint;

  /// 重命名档案（弹小窗改 [PairingProfile.label]；取消 = 不改）。
  Future<void> _renameProfile(PairingProfile profile) async {
    final TextEditingController input = TextEditingController(
      text: profile.label,
    );
    final String? result = await showDialog<String>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('重命名'),
        content: TextField(
          controller: input,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: '备注名',
            hintText: '如：家里 PC',
            border: OutlineInputBorder(),
          ),
          onSubmitted: (String value) => Navigator.of(dialogContext).pop(value),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(input.text),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    input.dispose();
    if (result == null) return;
    await widget.controller.renameProfile(profile.phoneFp, result.trim());
  }

  /// 删除前的二次确认（删除不可逆：档案里是客户端身份材料，删了只能回 PC 重新配对）。
  ///
  /// 为什么必须有：真机实测出现过「误触删除 → 连不上」的误会（2026-12-02）。
  /// 删除没有确认框 = 一次误触就丢身份，且用户无从得知发生了什么。
  Future<bool> _confirmDeleteProfile(String name) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('删除配对档案？'),
        content: Text(
          '将删除「$name」的本地档案。删除后需回 PC 设置页重新生成连接串并导入，'
          '才能再次连接；此操作不可撤销。',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    return confirmed ?? false;
  }

  /// 实跑一次契约解析，把结果写回页面。
  ///
  /// 用最小合法 snapshot 封套（字段形状与主仓 golden fixture 一致）；
  /// 只有解析出 [SnapshotFrame] 才算通过。
  void _runContractSelfTest() {
    const String rawFrame =
        '{"t":"evt","kind":"snapshot","sid":"self-test",'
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

  /// 连接状态的一句话摘要（如实：不把「正在连接」写成「已连接」）。
  String _statusLabel(BridgeConnectionStatus status) {
    switch (status) {
      case BridgeConnectionStatus.idle:
        return '未连接';
      case BridgeConnectionStatus.connecting:
        return '正在连接…';
      case BridgeConnectionStatus.connected:
        return '已连接';
      case BridgeConnectionStatus.failed:
        return '连接失败';
    }
  }

  /// 打开 App 介绍页。
  ///
  /// 「说明」卡片是唯一入口：不新增第二个并列说明入口（主仓发版方案 §三 的口径），
  /// 卡片本身就是摘要，点进详情页看完整说明与地址。
  void _openIntro() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => const IntroPage(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final BridgeConnectionController controller = widget.controller;
    final bool busy = controller.status == BridgeConnectionStatus.connecting;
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
                  Text('连接 PC', style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 8),
                  Text(
                    '在 PC 的「设置 → 远程控制」生成配对连接串，复制后粘贴到这里。'
                    '每台手机要单独生成一次配对码（一条串只登记一台设备，最多 3 台）；'
                    '被 PC 批准后会用同一身份自动重连，不再需要口令。',
                    style: Theme.of(
                      context,
                    ).textTheme.bodySmall?.copyWith(color: colors.outline),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _linkController,
                    minLines: 1,
                    maxLines: 3,
                    decoration: const InputDecoration(
                      labelText: '配对连接串',
                      hintText: 'memora-pair://v2?...',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _labelController,
                    decoration: const InputDecoration(
                      labelText: '备注名（可选）',
                      hintText: '如：家里 PC —— 便于在列表里识别切换',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: <Widget>[
                      FilledButton(
                        onPressed: busy ? null : _importLink,
                        child: const Text('导入并连接'),
                      ),
                      OutlinedButton(
                        onPressed: busy || controller.profile == null
                            ? null
                            : () => controller.reconnect(userInitiated: true),
                        child: const Text('重新连接'),
                      ),
                      TextButton(
                        onPressed:
                            busy ||
                                controller.status !=
                                    BridgeConnectionStatus.connected
                            ? null
                            : () => controller.disconnect(),
                        child: const Text('断开'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text(
                    '状态：${_statusLabel(controller.status)}'
                    '${controller.profile == null ? '' : ' · ${_displayName(controller.profile!)}'}',
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                  if (controller.error != null) ...<Widget>[
                    const SizedBox(height: 8),
                    Text(
                      controller.error!,
                      style: TextStyle(color: colors.error),
                    ),
                  ],
                  if (controller.notice != null) ...<Widget>[
                    const SizedBox(height: 8),
                    Text(
                      controller.notice!,
                      style: Theme.of(
                        context,
                      ).textTheme.bodySmall?.copyWith(color: colors.outline),
                    ),
                  ],
                ],
              ),
            ),
          ),
          // 已保存的 PC 清单：点按切换、菜单里重命名 / 删除（多档案的管理面）。
          if (controller.profiles.isNotEmpty) ...<Widget>[
            const SizedBox(height: 12),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '已保存的 PC',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '点按切换连接；每份档案是一台 PC 的独立身份（PC 侧设备表各占一行）。',
                      style: Theme.of(
                        context,
                      ).textTheme.bodySmall?.copyWith(color: colors.outline),
                    ),
                    const SizedBox(height: 4),
                    for (final PairingProfile item in controller.profiles)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          item.phoneFp == controller.profile?.phoneFp
                              ? Icons.check_circle
                              : Icons.computer_outlined,
                          color: item.phoneFp == controller.profile?.phoneFp
                              ? colors.primary
                              : colors.outline,
                        ),
                        title: Text(_displayName(item)),
                        subtitle: Text(
                          '${item.endpoint} · ${item.phoneFp.substring(0, 8)}…',
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(color: colors.outline),
                        ),
                        trailing: PopupMenuButton<String>(
                          onSelected: (String action) async {
                            if (action == 'rename') {
                              await _renameProfile(item);
                            } else if (action == 'delete') {
                              if (await _confirmDeleteProfile(
                                _displayName(item),
                              )) {
                                await controller.removeProfile(item.phoneFp);
                              }
                            }
                          },
                          itemBuilder: (BuildContext menuContext) =>
                              <PopupMenuEntry<String>>[
                                const PopupMenuItem<String>(
                                  value: 'rename',
                                  child: Text('重命名'),
                                ),
                                PopupMenuItem<String>(
                                  value: 'delete',
                                  child: Text(
                                    '删除',
                                    style: TextStyle(color: colors.error),
                                  ),
                                ),
                              ],
                        ),
                        onTap: busy
                            ? null
                            : () => controller.switchProfile(item.phoneFp),
                      ),
                  ],
                ),
              ),
            ),
          ],
          if (controller.profile != null) ...<Widget>[
            const SizedBox(height: 12),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '当前档案',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 8),
                    Text('名称：${_displayName(controller.profile!)}'),
                    Text('地址：${controller.profile!.endpoint}'),
                    Text('设备名：${controller.profile!.deviceName}'),
                    Text(
                      '设备指纹：${controller.profile!.phoneFp.substring(0, 8)}…'
                      '（PC 设置页可核对 / 撤销）',
                      style: Theme.of(
                        context,
                      ).textTheme.bodySmall?.copyWith(color: colors.outline),
                    ),
                    const SizedBox(height: 8),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        style: TextButton.styleFrom(
                          foregroundColor: colors.error,
                        ),
                        onPressed: busy
                            ? null
                            : () async {
                                final PairingProfile current =
                                    controller.profile!;
                                if (await _confirmDeleteProfile(
                                  _displayName(current),
                                )) {
                                  await controller.forgetProfile();
                                }
                              },
                        child: const Text('删除此档案'),
                      ),
                    ),
                    Text(
                      '「删除」只删手机本地档案；要让 PC 彻底拒绝这台设备，请在 PC 设置页撤销。',
                      style: Theme.of(
                        context,
                      ).textTheme.bodySmall?.copyWith(color: colors.outline),
                    ),
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(height: 12),
          // 后台保活：电池豁免状态 + 两个系统入口（文案真源在此一处）。
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text('后台保活', style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 8),
                  Text(
                    '系统可能在后台限制连接；建议把 memora 加入电池优化白名单，'
                    '切后台时才不会断连。',
                    style: Theme.of(
                      context,
                    ).textTheme.bodySmall?.copyWith(color: colors.outline),
                  ),
                  const SizedBox(height: 8),
                  Text('电池豁免：$_exemptionLabel'),
                  const SizedBox(height: 4),
                  Row(
                    children: <Widget>[
                      if (_exemption == BatteryExemptionStatus.notExempt)
                        TextButton(
                          onPressed: () async {
                            await PowerOptimize.requestIgnore();
                            // 系统对话框关掉后状态才落定：回来重查一次
                            await _refreshExemption();
                          },
                          child: const Text('请求豁免'),
                        ),
                      TextButton(
                        onPressed: () async {
                          await PowerOptimize.openAppSettings();
                          await _refreshExemption();
                        },
                        child: const Text('打开应用设置'),
                      ),
                    ],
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
                    style: Theme.of(
                      context,
                    ).textTheme.bodySmall?.copyWith(color: colors.outline),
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
                        color: _selfTestPassed == true
                            ? colors.primary
                            : colors.error,
                        fontFamily: 'Consolas',
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          // 「说明」卡片：整卡可点，进介绍页（摘要留在卡面，详情与地址在详情页）。
          // clipBehavior 必须开，否则 InkWell 的水波纹会画出卡片圆角。
          Card(
            key: const ValueKey<String>('settings-about-entry'),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: _openIntro,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: Text(
                            '说明',
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        ),
                        // 右箭头是「能点进去」的显式信号，避免摘要卡被当成纯文本。
                        Icon(Icons.chevron_right, color: colors.outline),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '手机端可以：看会话列表、进会话看轮次与流式输出、发提示词、处理审批卡。'
                      '连接使用双向证书指纹固定（mTLS），首次配对需在 PC 上确认；'
                      '每台手机独立身份，最多登记 3 台，PC 侧可单独撤销任意一台。',
                      style: Theme.of(
                        context,
                      ).textTheme.bodySmall?.copyWith(color: colors.outline),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '查看用途、插件版本要求、配对步骤与下载地址',
                      style: Theme.of(
                        context,
                      ).textTheme.bodySmall?.copyWith(color: colors.primary),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
