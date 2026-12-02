/// 工作区文件页的组件测试：根 → 目录 → 文件三层懒加载与错误态
///
/// 为什么用假 [FilesApi]：页面只依赖「根 / 目录 / 文本」三件事，注入假实现即可
/// 离线验证导航与渲染（不建 WS、不碰 TLS），真机链路由台账挂账。
library;

import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memora_mobile/memora_mobile.dart';
import 'package:memora_mobile/src/ui/connection_controller.dart';
import 'package:memora_mobile/src/ui/files_page.dart';
import 'dart:typed_data';

/// 假文件能力面（根一个、目录两层、文件是 Markdown）。
final class _FakeFilesApi implements FilesApi {
  /// 构造。
  ///
  /// @param failRoots 为 true 时根列表请求直接抛（验证错误态）
  _FakeFilesApi({this.failRoots = false});

  /// 是否让根列表失败。
  final bool failRoots;

  @override
  bool get canBrowseFiles => true;

  @override
  Future<List<String>> loadFsRoots() async {
    if (failRoots) throw StateError('还没有连上 PC。');
    return <String>['主工作区'];
  }

  @override
  Future<FsDirFrame> loadFsDir({
    required int root,
    required String path,
  }) async {
    final List<FsEntry> entries = path.isEmpty
        ? <FsEntry>[
            const FsEntry(name: 'docs', isDir: true),
            const FsEntry(name: 'README.md', isDir: false),
          ]
        : <FsEntry>[const FsEntry(name: '样例.md', isDir: false)];
    return FsDirFrame(
      rid: 'fake',
      root: root,
      path: path,
      entries: entries,
      truncated: false,
    );
  }

  @override
  Future<FsFileFrame> loadFsFile({
    required int root,
    required String path,
  }) async {
    return FsFileFrame(
      rid: 'fake',
      root: root,
      path: path,
      text: '# 样例标题\n\n正文内容',
      size: 30,
      truncated: false,
    );
  }

  @override
  String describeError(Object error) => '读取失败：$error';

  @override
  Future<Uint8List> loadAttachmentBytes({
    required String ref,
    String? mime,
  }) async {
    // 文件页测试不涉及图片字节：返回空即视为不可用（页面不会调用到）
    throw UnimplementedError('文件页测试不涉及图片字节');
  }
}

/// 包一层 MaterialApp（页面自带 Scaffold，这里只提供导航与主题）。
Widget _wrap(Widget child) => MaterialApp(home: child);

void main() {
  testWidgets('根 → 目录 → 文件：三层导航逐层懒加载', (WidgetTester tester) async {
    final _FakeFilesApi api = _FakeFilesApi();
    await tester.pumpWidget(_wrap(FilesPage(api: api)));
    await tester.pumpAndSettle();

    // 第一层：根名称（只给名字，不给绝对路径）
    expect(find.text('主工作区'), findsOneWidget);
    await tester.tap(find.text('主工作区'));
    await tester.pumpAndSettle();

    // 第二层：目录内容（目录在前、文件在后由宿主排序，这里只验存在与类型分流）
    expect(find.text('docs'), findsOneWidget);
    expect(find.text('README.md'), findsOneWidget);
    await tester.tap(find.text('docs'));
    await tester.pumpAndSettle();
    expect(find.text('样例.md'), findsOneWidget);

    // 第三层：Markdown 文件用富文本渲染（不是裸文本）
    await tester.tap(find.text('样例.md'));
    await tester.pumpAndSettle();
    expect(find.byType(MarkdownBody), findsOneWidget);
  });

  testWidgets('根列表失败：显示可读原因 + 重试按钮，不白屏', (WidgetTester tester) async {
    await tester.pumpWidget(
      _wrap(FilesPage(api: _FakeFilesApi(failRoots: true))),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('还没有连上 PC。'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
  });

  testWidgets('选择模式穿透工作区根层：点文件回传 (root, path)，不进只读预览', (
    WidgetTester tester,
  ) async {
    final List<String> picked = <String>[];
    await tester.pumpWidget(
      _wrap(
        FilesPage(
          api: _FakeFilesApi(),
          onPick: (int root, String path) => picked.add('$root:$path'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 根层必须把选择模式继续传下去（漏传会让这里退化成只读预览）
    await tester.tap(find.text('主工作区'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('README.md'));
    await tester.pumpAndSettle();

    expect(picked, <String>['0:README.md']);
    expect(find.byType(MarkdownBody), findsNothing);
  });
}
