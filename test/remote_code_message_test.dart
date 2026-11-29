/// 宿主错误码 → 用户文案的映射测试（纯函数，不起连接）。
///
/// 为什么要这层测试：宿主把**所有文件面失败**都压在 `forbidden` 错误码上，真因放在 `msg`
/// （见宿主 `remoteBridge.sendFsError`）。手机端若无视 `msg`、一律译成「没有权限」，
/// 用户删掉文件后会被引导去 PC 改一个无关的权限配置——这是**错误原因谎报**，
/// 且没有任何测试会红（读者信了，测试不会拦）。
///
/// 覆盖：① 文件面真因优先；② 无 msg 时才是权限文案；③ 配对码原文案不回退；
/// ④ 未知错误码同时保留 code 与 msg。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:memora_mobile/src/ui/connection_controller.dart';

void main() {
  group('describeRemoteCode', () {
    test('forbidden 带宿主真因 → 显示真因，不显示「没有权限」', () {
      final String text = describeRemoteCode('forbidden', '文件或目录不存在');
      expect(text, contains('文件或目录不存在'));
      expect(text, isNot(contains('没有这个权限')));
    });

    test('forbidden 无 msg → 才是设备权限文案', () {
      expect(describeRemoteCode('forbidden', null), contains('没有这个权限'));
      expect(describeRemoteCode('forbidden', '   '), contains('没有这个权限'));
    });

    test('bad_passcode 文案不受 msg 影响', () {
      final String text = describeRemoteCode('bad_passcode', 'ignored');
      expect(text, contains('配对码无效或已过期'));
      expect(text, isNot(contains('ignored')));
    });

    test('未知错误码 → code 与 msg 都保留', () {
      final String text = describeRemoteCode('weird_code', '补充说明');
      expect(text, contains('weird_code'));
      expect(text, contains('补充说明'));
    });
  });
}
