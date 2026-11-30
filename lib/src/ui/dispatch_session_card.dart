/// 派活会话卡（宝对话流里的按钮）
///
/// 对齐 PC `dispatchSessionCard.ts` 的心智：卡是**对话流里的一个按钮**，不是会话状态的
/// 第二块面板——只回答「这一轮派给了哪个会话」。因此卡面只有三件事：
/// 图标 + 会话名（查不到真名回落 sid）+ 运行中小圆点；整卡可点。
///
/// 刻意不显示等待 / 完成 / 中止：那些是会话页相位的职责，卡片重复一份就会与
/// 会话页显示不同步（运行态本身也只随列表刷新，见台账未闭合项）。
library;

import 'package:material_ui/material_ui.dart';

import 'dispatch_cards.dart';

/// 一张派活卡（纯展示，导航由父层回调承担）。
class DispatchSessionCard extends StatelessWidget {
  /// 构造派活卡。
  ///
  /// @param card 卡片数据（身份 / 标题 / 运行态 / 锚点）
  /// @param onTap 点击回调（父层做本地导航；组件不依赖 Navigator）
  const DispatchSessionCard({
    super.key,
    required this.card,
    required this.onTap,
  });

  /// 卡片数据。
  final DispatchCardSpec card;

  /// 点击回调。
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final TextTheme textTheme = Theme.of(context).textTheme;
    return Padding(
      // 与轮次之间留一点缝，但比轮间距小：卡属于「上一轮的结果」，不另起一段。
      padding: const EdgeInsets.only(top: 2, bottom: 6),
      child: Align(
        alignment: Alignment.centerLeft,
        child: ConstrainedBox(
          // 标题过长时截断而不是撑满整行：卡是入口，不是正文。
          constraints: BoxConstraints(
            maxWidth: MediaQuery.sizeOf(context).width * 0.8,
          ),
          child: Material(
            color: colors.surfaceContainerHighest.withValues(alpha: 0.6),
            borderRadius: BorderRadius.circular(10),
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 7,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    // 运行中小圆点：只认宿主 runningIds；没有就不占位（不显示「非运行」灰点）。
                    if (card.running) ...<Widget>[
                      SizedBox(
                        width: 10,
                        height: 10,
                        child: CircularProgressIndicator(
                          strokeWidth: 1.5,
                          color: colors.primary,
                        ),
                      ),
                      const SizedBox(width: 6),
                    ],
                    Icon(
                      Icons.smart_toy_outlined,
                      size: 15,
                      color: colors.primary,
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        card.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.bodyMedium?.copyWith(
                          color: colors.onSurface,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
