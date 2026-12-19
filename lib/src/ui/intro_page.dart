/// App 内介绍页 —— 「这是什么 + 先装什么宿主 + 怎么配对 + 去哪下载」。
///
/// 为什么必须有：手机 App 装完连不上任何东西——被控端是 VS Code 里的 memora 插件，
/// 新用户最容易卡在「只装了手机端，不知道 PC 上还要装插件」。本页把这段前提写明。
///
/// 入口只有设置页「说明」卡片（见 `settings_page.dart`），不新增第二个并列说明入口。
///
/// 地址策略（与主仓发版方案 §五 同口径）：
///   - 仓库写固定地址；
///   - 下载只写 Releases 列表页，**不写带版本号的 URL**——版本被删或尚未发布时直链必然 404。
///
/// 边界：本仓零 `url_launcher` 且本切片不加依赖，地址只做「展示 + 复制」，不内跳浏览器；
/// 本仓零 l10n，文案保持硬编码中文；不碰协议与远程控制逻辑。
library;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// 源码仓库地址（固定 URL，不随版本变化）。
const String _REPO_URL = 'https://github.com/zooique/memora-mobile';

/// 安装包发布页（Releases 列表页；列表页永不为单个版本 404）。
const String _RELEASES_URL =
    'https://github.com/zooique/memora-mobile/releases';

/// 最低宿主插件版本：0.15.0 起才有「远程控制」入口，但 0.3.0 的排队编辑命令改用新词根
/// （`remove_queued_input` / `clear_queued_inputs`）与快照 `pendingConfirmCount` 恒写均自宿主
/// 0.16.0 起，低于该版本会出现队列编辑被拒与审批卡清理精度降级；双仓同版配套口径，故取 0.16.0。
const String _MIN_PLUGIN_VERSION = '0.16.0';

/// App 介绍页（无外部依赖：纯静态文案 + 剪贴板复制）。
class IntroPage extends StatelessWidget {
  /// 构造介绍页。
  const IntroPage({super.key});

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final TextTheme text = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('关于 memora 手机端')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          // 1) 用途：一句话说清「手机是遥控器，助手跑在 PC 上」，
          //    避免用户误以为 App 本身能离线回答。
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text('这是什么', style: text.titleMedium),
                  const SizedBox(height: 8),
                  Text(
                    'memora 手机端是你 PC 上 VS Code 里 memora 助手的遥控器：'
                    '查看会话与轮次、看助手实时输出、发提示词、处理审批、发送图片。'
                    '真正的助手跑在 PC 上，手机只做远程操作，不本地运行模型。',
                    style: text.bodyMedium,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          // 2) 前置条件：插件版本这条是硬门槛，单独成卡并用主色强调，
          //    不让它淹没在长段落里。
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text('先装宿主插件（必须）', style: text.titleMedium),
                  const SizedBox(height: 8),
                  Text(
                    '本 App 不能单独使用：PC 的 VS Code 里必须先装 memora 插件，'
                    '且版本 ≥ $_MIN_PLUGIN_VERSION（与本 App 同批发布的配套版本）。'
                    '低于这个版本时部分功能不兼容，请先升级插件。',
                    style: text.bodyMedium,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '要求插件版本 ≥ $_MIN_PLUGIN_VERSION',
                    style: text.bodySmall?.copyWith(
                      color: colors.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          // 3) 配对步骤：与设置页的连接卡同口径（PC 生成串 → 手机粘贴 → PC 批准），
          //    这里只写「大致步骤」，细节仍以设置页为准，避免两处各写一份规则。
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text('配对步骤', style: text.titleMedium),
                  const SizedBox(height: 8),
                  Text(
                    '① 在 PC 的 VS Code 安装 memora 插件（≥ $_MIN_PLUGIN_VERSION）并保持窗口运行。\n'
                    '② 打开「设置 → 远程控制」，生成配对连接串。\n'
                    '③ 回到本 App 的设置页，粘贴连接串后点「导入并连接」。\n'
                    '④ 在 PC 上批准这台手机（每台手机独立身份，最多 3 台，可单独撤销）。\n'
                    '配对一次后自动重连，不需要再粘连接串。',
                    style: text.bodyMedium,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          // 4) 地址：仓库 + 下载，各带一键复制（无 url_launcher，不内跳浏览器）。
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text('地址', style: text.titleMedium),
                  const SizedBox(height: 12),
                  _AddressBlock(
                    title: '开源仓库',
                    description: '源码、文档与问题反馈（MIT 许可证）。',
                    url: _REPO_URL,
                    copyTooltip: '复制仓库地址',
                    copiedNotice: '仓库地址已复制',
                  ),
                  const Divider(height: 24),
                  _AddressBlock(
                    title: '下载地址',
                    description: 'GitHub Releases 发布页（目前仅提供 Android 安装包）。',
                    url: _RELEASES_URL,
                    copyTooltip: '复制下载地址',
                    copiedNotice: '下载地址已复制',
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

/// 一段「标题 + 说明 + 地址 + 复制」的地址块（仓库 / 下载共用同一套度量与交互）。
///
/// 为什么抽成组件：两个地址的展示与复制行为完全同构，复制实现只留一份；
/// 地址文本用等宽字体并允许长按选择，复制按钮只是快捷方式。
class _AddressBlock extends StatelessWidget {
  /// 构造地址块。
  ///
  /// @param title        标题（如「开源仓库」）
  /// @param description  一行说明
  /// @param url          展示并复制的完整地址
  /// @param copyTooltip  复制按钮的 tooltip（同时是组件测试的定位锚点）
  /// @param copiedNotice 复制成功后的提示语
  const _AddressBlock({
    required this.title,
    required this.description,
    required this.url,
    required this.copyTooltip,
    required this.copiedNotice,
  });

  /// 标题。
  final String title;

  /// 一行说明。
  final String description;

  /// 展示并复制的完整地址。
  final String url;

  /// 复制按钮 tooltip。
  final String copyTooltip;

  /// 复制成功提示语。
  final String copiedNotice;

  /// 把地址写入系统剪贴板，并给出一次轻提示。
  ///
  /// 写失败（平台通道异常）不吞掉：同样弹提示，避免「点了看起来没反应」。
  Future<void> _copy(BuildContext context) async {
    try {
      await Clipboard.setData(ClipboardData(text: url));
      if (!context.mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(copiedNotice)));
    } on Object {
      if (!context.mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('复制失败，请长按地址手动复制')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final TextTheme text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(title, style: text.titleSmall),
        const SizedBox(height: 4),
        Text(
          description,
          style: text.bodySmall?.copyWith(color: colors.outline),
        ),
        const SizedBox(height: 6),
        // 地址本体：可长按选择，作为复制按钮之外的兜底。
        SelectableText(
          url,
          style: text.bodyMedium?.copyWith(fontFamily: 'Consolas'),
        ),
        Align(
          alignment: Alignment.centerLeft,
          // Tooltip 既是长按提示，也是组件测试的稳定定位锚点（不靠按钮文案数个数）。
          child: Tooltip(
            message: copyTooltip,
            child: TextButton.icon(
              onPressed: () => _copy(context),
              icon: const Icon(Icons.copy_outlined, size: 18),
              label: const Text('复制'),
            ),
          ),
        ),
      ],
    );
  }
}
