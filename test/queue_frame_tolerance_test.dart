/// S1 排队读面的**向后兼容**契约（PC 已发、手机尚未消费）
///
/// 判据（设计稿 `设计-远程排队读面与草稿同步-20261216` 判据③）：
///   - 旧手机（不声明 `queue_view`）收到 `delta.p.kind:'queue'` **不崩** ⇒ 落 `UnknownFrame`
///     （未知 kind 是兼容面，`_parseDelta` 的 default 分支），不是契约违规；
///   - 带 `p.queuedInputs` 的**快照照常解析**：多余键被忽略，`pendingQueue` 语义不变
///     （两者是两个字段，不是同一队列的两种写法）。
///
/// fixture 由宿主 `npm run fixtures:gen` 产出并镜像（**禁止手改**）；
/// 真正消费排队投影的 UI 属后续切片，本测试只锁「不崩 + 不误读」。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:memora_mobile/memora_mobile.dart';

void main() {
  const fixtureDir = 'test/fixtures/remote';

  test('delta.p.kind=queue 落到 UnknownFrame（未知 kind 不视为契约违规）', () {
    final frame = parseFrame(
      File('$fixtureDir/delta.queue.frame.json').readAsStringSync(),
    );
    expect(frame, isA<UnknownFrame>());
  });

  test('快照携带 queuedInputs 时照常解析，pendingQueue 语义不变', () {
    final frame = parseFrame(
      File('$fixtureDir/snapshot.queue.frame.json').readAsStringSync(),
    );
    expect(frame, isA<SnapshotFrame>());
    final snapshot = frame as SnapshotFrame;
    // pendingQueue 照旧是字符串数组（内核 interject 队列），未被 queuedInputs 顶替
    expect(snapshot.pendingQueue, ['interject-item']);
    expect(snapshot.sid, 'fixture-queue');
  });

  test('关掉能力的那一帧与本批之前形状等价（帧内无 queuedInputs 键）', () {
    final raw = File('$fixtureDir/snapshot.queue_off.frame.json').readAsStringSync();
    final frame = parseFrame(raw);
    expect(frame, isA<SnapshotFrame>());
    expect(raw.contains('queuedInputs'), isFalse);
  });
}
