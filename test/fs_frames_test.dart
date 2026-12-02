/// 工作区文件帧的契约测试（`fs_list` / `fs_read` 及其应答）
///
/// 契约真源：宿主 `remoteBridgeProtocol.ts` 的 `FsListFrame` / `FsReadFrame` /
/// `FsListOkFrame` / `FsReadOkFrame` 与 `remoteBridge.handleFsList` / `handleFsRead`。
/// 本测试只锁手机侧「拼帧 / 解帧」：
///   - 根列表不带 `root` / `path`，目录请求带 `root`，`fs_read` 三字段必填；
///   - `fs_list_ok` 用 `kind` 判别根列表 / 目录，坏条目跳过但不拖垮整目录；
///   - `fs_read_ok` 缺 `text` 即契约违规（不许静默降级成空正文）。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:memora_mobile/memora_mobile.dart';

void main() {
  group('fs 上行帧', () {
    test('根列表：只带 rid（不输出 root / path 键）', () {
      final Map<String, Object?> json =
          jsonDecode(buildFsListFrame(rid: 'f-1').toWireJson())
              as Map<String, Object?>;
      expect(json['t'], 'fs_list');
      expect(json['rid'], 'f-1');
      expect(json.containsKey('root'), isFalse);
      expect(json.containsKey('path'), isFalse);
    });

    test('目录：带 root 与 path；根列表带 path 在手机侧即拒绝', () {
      final Map<String, Object?> json =
          jsonDecode(
                buildFsListFrame(
                  rid: 'f-2',
                  root: 0,
                  path: 'docs',
                ).toWireJson(),
              )
              as Map<String, Object?>;
      expect(json['root'], 0);
      expect(json['path'], 'docs');
      expect(
        () => buildFsListFrame(rid: 'f-3', path: 'docs'),
        throwsArgumentError,
      );
      expect(() => buildFsListFrame(rid: 'f-4', root: -1), throwsArgumentError);
      expect(() => buildFsListFrame(rid: ''), throwsArgumentError);
    });

    test('fs_read：rid / root / path 全必填', () {
      final Map<String, Object?> json =
          jsonDecode(
                buildFsReadFrame(
                  rid: 'r-1',
                  root: 1,
                  path: 'a.md',
                ).toWireJson(),
              )
              as Map<String, Object?>;
      expect(json, <String, Object?>{
        't': 'fs_read',
        'rid': 'r-1',
        'root': 1,
        'path': 'a.md',
      });
      expect(
        () => buildFsReadFrame(rid: 'r-2', root: 0, path: ''),
        throwsArgumentError,
      );
      expect(
        () => buildFsReadFrame(rid: '', root: 0, path: 'a.md'),
        throwsArgumentError,
      );
    });
  });

  group('fs 下行帧', () {
    test('fs_list_ok(kind=roots)：解析根名称', () {
      final WireFrame frame = parseFrame(
        '{"t":"fs_list_ok","ch":"ctl","rid":"f-1",'
        '"kind":"roots","roots":["主工作区","第二工作区"]}',
      );
      expect(frame, isA<FsRootsFrame>());
      final FsRootsFrame roots = frame as FsRootsFrame;
      expect(roots.rid, 'f-1');
      expect(roots.roots, <String>['主工作区', '第二工作区']);
    });

    test('fs_list_ok(kind=dir)：坏条目跳过，其余原样接住', () {
      final WireFrame frame = parseFrame(
        '{"t":"fs_list_ok","ch":"ctl","rid":"f-2","kind":"dir",'
        '"root":0,"path":"docs","truncated":true,"entries":['
        '{"name":"a.md","kind":"file"},'
        '{"name":"sub","kind":"dir"},'
        '{"name":"weird","kind":"socket"},'
        '{"kind":"file"}]}',
      );
      expect(frame, isA<FsDirFrame>());
      final FsDirFrame dir = frame as FsDirFrame;
      expect(dir.path, 'docs');
      expect(dir.truncated, isTrue);
      expect(
        dir.entries.map((FsEntry e) => '${e.name}:${e.isDir}').toList(),
        <String>['a.md:false', 'sub:true'],
      );
    });

    test('fs_list_ok 缺 kind 即违规（不猜是根还是目录）', () {
      expect(
        () => parseFrame(
          '{"t":"fs_list_ok","ch":"ctl","rid":"f-3","entries":[]}',
        ),
        throwsA(isA<FrameFormatException>()),
      );
    });

    test('fs_read_ok：text / size / truncated 原样接住，缺 text 即抛', () {
      final WireFrame frame = parseFrame(
        '{"t":"fs_read_ok","ch":"ctl","rid":"r-1","root":0,'
        '"path":"docs/a.md","text":"# hi","size":100,"truncated":true}',
      );
      final FsFileFrame file = frame as FsFileFrame;
      expect(file.text, '# hi');
      expect(file.size, 100);
      expect(file.truncated, isTrue);
      expect(file.displayName, 'a.md');
      expect(
        () => parseFrame(
          '{"t":"fs_read_ok","ch":"ctl","rid":"r-2","root":0,"path":"a",'
          '"size":1,"truncated":false}',
        ),
        throwsA(isA<FrameFormatException>()),
      );
    });
  });
}
