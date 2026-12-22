/// 可选中正文 —— material_ui 选区层 + 非 selectable 的 Markdown 渲染
///
/// 为什么不用包的 selectable 选项：
/// `flutter_markdown_plus` 内部用的是 legacy `package:flutter/material.dart` 的
/// `SelectableText`，而本仓 UI 全走 `material_ui`（Flutter 3.47 起 Material 拆包后的
/// 官方库）。两套同名类型不同源 —— legacy 选区工具栏（`AdaptiveTextSelectionToolbar`）
/// 要求的 `MaterialLocalizations` 在 `material_ui` 的 MaterialApp 下**根本不存在**：
/// 长按即抛 `No MaterialLocalizations found`，选区浮层整片渲染成 `ErrorWidget`
/// （release 下底色 0xF0C0C0C0 的近白灰面）—— 真机上的现象就是「长按弹出一层白色遮罩」。
///
/// 现由本仓自己的 `SelectionArea` 承载选区：工具栏 / 本地化 / 主题都随 app 走，
/// Markdown 渲染退回 `selectable: false`（纯 `Text`，不再把 legacy 选区链路拉进树）。
///
/// 边界：
///   - 只管「一段 Markdown 的渲染 + 选区」，不传 `styleSheet`——样式真源仍是包默认主题；
///   - 每段自带一个选区域（与改造前「每段一个 SelectableText」同粒度），不跨段连选。
library;

import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:material_ui/material_ui.dart';

/// 可长按选中的 Markdown 正文。
class SelectableMarkdown extends StatelessWidget {
  /// 构造可选中正文。
  ///
  /// @param data Markdown 原文（空串按空段落渲染，由调用方决定是否建本组件）
  const SelectableMarkdown({super.key, required this.data});

  /// Markdown 原文。
  final String data;

  @override
  Widget build(BuildContext context) {
    return SelectionArea(child: MarkdownBody(data: data));
  }
}
