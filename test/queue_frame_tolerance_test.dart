/// S1/S2 排队读面的**向后兼容**契约（PC 已发、手机尚未消费）
///
/// 判据（设计稿 `设计-远程排队读面与草稿同步-20261216` 判据③）：
///   - 旧手机收到 `delta.p.kind:'queue'` **不崩** ⇒ 落 `UnknownFrame`
///     （未知 kind 是兼容面，`_parseDelta` 的 default 分支），不是契约违规；
///   - 带 `p.queuedInputs` 的**快照照常解析**：多余键被忽略，`pendingQueue` 语义不变
///     （两者是两个字段，不是同一队列的两种写法）。
///
/// 读面**不设 caps**（2026-12-16 撤除 `queue_view`）：宿主恒下发，手机端靠未知 kind 兜底，
/// 故本测试锁的是「不崩 + 不误读」，不是「声明了才收到」。
///
/// fixture 由宿主 `npm run fixtures:gen` 产出并镜像（**禁止手改**）；
/// 真正消费排队投影的 UI 属后续切片，本测试只锁兼容面。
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

  test('无队列的快照不带 queuedInputs 键（旧形状逐字节不变）', () {
    final raw = File('$fixtureDir/snapshot.simple.frame.json').readAsStringSync();
    final frame = parseFrame(raw);
    expect(frame, isA<SnapshotFrame>());
    expect(raw.contains('queuedInputs'), isFalse);
  });
}
