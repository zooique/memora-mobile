/// 工作区文件页 —— 目录懒加载 + 文本预览（手机端浏览 PC 工作区的唯一入口）
///
/// 数据来源：`FilesApi`（控制器实现）——根名称 → 目录内容 → 文件文本，逐层按需请求。
/// 为什么是「按需懒加载」而不是一次性拉全树：工作区可能有上万文件，全树快照从下发那刻
/// 就开始过期；每次点开目录现读盘，天然没有「手机上是旧列表」的问题。
///
/// 边界：
///   - 不做本地缓存 / 离线镜像（那是第二真源）：每次进入目录 / 文件都现请求；
///   - 不做写入：手机端文件面只读（宿主侧也只接了 `fs_list` / `fs_read`）；
///   - 路径判据（`..` / 隐藏段 / 越界）全在宿主，本页只把用户点到的层级拼成相对路径。
library;

import 'package:material_ui/material_ui.dart';

import '../contract/frame.dart';
import 'connection_controller.dart';
import 'selectable_markdown.dart';

/// 文件页（同一组件两用：`root == null` 列根名称，否则列该根下 `path` 目录）。
class FilesPage extends StatefulWidget {
  /// 构造文件页。
  ///
  /// @param api    文件能力面（真机传控制器；测试注入假实现）
  /// @param root   根序号（null = 根名称列表）
  /// @param path   相对路径（空串 = 根目录）
  /// @param title  标题（缺省按「工作区文件 / 当前目录名」推导）
  const FilesPage({
    super.key,
    required this.api,
    this.root,
    this.path = '',
    this.title,
    this.onPick,
  });

  /// 文件能力面。
  final FilesApi api;

  /// 根序号（null = 只列根名称）。
  final int? root;

  /// 相对路径（空串 = 根目录）。
  final String path;

  /// 页面标题（缺省推导）。
  final String? title;

  /// 选择模式：提供时点文件回传 `(root, 相对路径)` 并退出，不进只读预览。
  ///
  /// 注入回执而非在这里拼提示词：文件页只负责「选中了哪个工作区文件」这一个事实，
  /// 注入形态（文本引用 / 后续结构化 ref）归调用方，避免两处各写一份注入公式。
  final void Function(int root, String path)? onPick;

  @override
  State<FilesPage> createState() => _FilesPageState();
}

/// [FilesPage] 的状态：一次加载 + 下拉重试。
class _FilesPageState extends State<FilesPage> {
  /// 是否正在加载（首屏与重试共用）。
  bool _loading = true;

  /// 加载失败原因（null = 无错误）。
  Object? _error;

  /// 根名称列表（`root == null` 时有效）。
  List<String> _roots = const <String>[];

  /// 目录项（`root != null` 时有效）。
  List<FsEntry> _entries = const <FsEntry>[];

  /// 目录是否被宿主截断（超出条目上限）。
  bool _truncated = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// 拉一次当前层（根或目录），失败只记错误、不抛给框架。
  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final int? root = widget.root;
      if (root == null) {
        final List<String> roots = await widget.api.loadFsRoots();
        _roots = roots;
      } else {
        final FsDirFrame dir = await widget.api.loadFsDir(
          root: root,
          path: widget.path,
        );
        _entries = dir.entries;
        _truncated = dir.truncated;
      }
    } on Object catch (error) {
      _error = error;
    }
    if (mounted) setState(() => _loading = false);
  }

  /// 相对路径拼接（唯一拼接点：根层级为空时不加前导 `/`）。
  String _childPath(String name) =>
      widget.path.isEmpty ? name : '${widget.path}/$name';

  /// 页面标题：显式传入 > 当前目录名 > 根层级固定文案。
  String get _title {
    if (widget.title != null) return widget.title!;
    if (widget.root == null) return '工作区文件';
    final int slash = widget.path.lastIndexOf('/');
    return slash < 0 ? widget.path : widget.path.substring(slash + 1);
  }

  /// 进入子目录（push 新页 = 天然的面包屑回退）。
  void _openDir(String name) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) => FilesPage(
          api: widget.api,
          root: widget.root,
          path: _childPath(name),
          title: name,
          onPick: widget.onPick,
        ),
      ),
    );
  }

  /// 打开文件预览。
  void _openFile(String name) {
    final int? root = widget.root;
    if (root == null) return;
    final String path = _childPath(name);
    final void Function(int root, String path)? onPick = widget.onPick;
    if (onPick != null) {
      Navigator.of(context).pop();
      onPick(root, path);
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) =>
            FileViewPage(api: widget.api, root: root, path: path),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(_title)),
      body: RefreshIndicator(onRefresh: _load, child: _buildBody(context)),
    );
  }

  /// 三种态：加载中 / 失败 / 列表（根或目录项）。
  Widget _buildBody(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    final Object? error = _error;
    if (error != null) {
      return ListView(
        padding: const EdgeInsets.all(24),
        children: <Widget>[
          Icon(
            Icons.folder_off_outlined,
            size: 48,
            color: Theme.of(context).colorScheme.outline,
          ),
          const SizedBox(height: 12),
          Text(
            widget.api.describeError(error),
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyMedium,
          ),
          const SizedBox(height: 12),
          Center(
            child: OutlinedButton(onPressed: _load, child: const Text('重试')),
          ),
        ],
      );
    }
    final int? root = widget.root;
    if (root == null) {
      return ListView(
        children: <Widget>[
          for (final String name in _roots)
            ListTile(
              leading: const Icon(Icons.workspace_premium_outlined),
              title: Text(name),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (BuildContext context) => FilesPage(
                    api: widget.api,
                    root: _roots.indexOf(name),
                    title: name,
                    // 选择模式必须穿透工作区根层：漏传会让「点文件即选中」退化成只读预览
                    onPick: widget.onPick,
                  ),
                ),
              ),
            ),
          if (_roots.isEmpty) const _EmptyHint('PC 上没有打开的工作区文件夹'),
        ],
      );
    }
    if (_entries.isEmpty)
      return ListView(children: const <Widget>[_EmptyHint('这个目录是空的')]);
    return ListView(
      children: <Widget>[
        for (final FsEntry entry in _entries)
          ListTile(
            leading: Icon(
              entry.isDir ? Icons.folder_outlined : Icons.description_outlined,
              color: entry.isDir ? Theme.of(context).colorScheme.primary : null,
            ),
            title: Text(
              entry.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: entry.isDir ? const Icon(Icons.chevron_right) : null,
            onTap: () =>
                entry.isDir ? _openDir(entry.name) : _openFile(entry.name),
          ),
        if (_truncated)
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text('条目过多，只显示了一部分：请到 PC 上查看完整目录。'),
          ),
      ],
    );
  }
}

/// 文件预览页：Markdown 富文本 / 纯文本二选一。
class FileViewPage extends StatefulWidget {
  /// 构造文件预览页。
  ///
  /// @param api  文件能力面
  /// @param root 根序号
  /// @param path 相对路径（宿主回带同值）
  const FileViewPage({
    super.key,
    required this.api,
    required this.root,
    required this.path,
  });

  /// 文件能力面。
  final FilesApi api;

  /// 根序号。
  final int root;

  /// 相对路径。
  final String path;

  @override
  State<FileViewPage> createState() => _FileViewPageState();
}

/// [FileViewPage] 的状态：一次读取 + 错误 / 截断提示。
class _FileViewPageState extends State<FileViewPage> {
  /// 是否正在读取。
  bool _loading = true;

  /// 读取失败原因。
  Object? _error;

  /// 文本应答（含 size / truncated）。
  FsFileFrame? _file;

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// 读一次文件；失败只记错误（页面显示原因 + 重试）。
  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final FsFileFrame file = await widget.api.loadFsFile(
        root: widget.root,
        path: widget.path,
      );
      _file = file;
    } on Object catch (error) {
      _error = error;
    }
    if (mounted) setState(() => _loading = false);
  }

  /// 文件名字：优先用宿主回带的路径（不在手机侧另行解析）。
  String get _title {
    final FsFileFrame? file = _file;
    if (file != null) return file.displayName;
    final int slash = widget.path.lastIndexOf('/');
    return slash < 0 ? widget.path : widget.path.substring(slash + 1);
  }

  /// 是否按 Markdown 渲染（只看扩展名，纯展示选择，不做内容嗅探）。
  bool get _isMarkdown {
    final String name = _title.toLowerCase();
    return name.endsWith('.md') || name.endsWith('.markdown');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(_title)),
      body: _buildBody(context),
    );
  }

  /// 三种态：加载中 / 失败 / 正文。
  Widget _buildBody(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    final Object? error = _error;
    if (error != null) {
      return ListView(
        padding: const EdgeInsets.all(24),
        children: <Widget>[
          Text(
            widget.api.describeError(error),
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyMedium,
          ),
          const SizedBox(height: 12),
          Center(
            child: OutlinedButton(onPressed: _load, child: const Text('重试')),
          ),
        ],
      );
    }
    final FsFileFrame? file = _file;
    if (file == null) return const SizedBox.shrink();
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
      children: <Widget>[
        if (file.truncated)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(
              '文件较大（${file.size} 字节），仅显示开头部分。',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.error,
              ),
            ),
          ),
        if (_isMarkdown)
          // 长按复制走本仓选区层（`SelectableMarkdown`），不用包的 selectable：
          // 后者是 legacy `flutter/material` 链路，长按会整屏糊成白面（见该组件顶部注释）。
          SelectableMarkdown(data: file.text)
        else
          SelectableText(
            file.text,
            style: const TextStyle(
              fontFamily: 'monospace',
              fontSize: 13,
              height: 1.45,
            ),
          ),
      ],
    );
  }
}

/// 空态提示（根为空 / 目录为空）。
class _EmptyHint extends StatelessWidget {
  /// 构造空态提示。
  const _EmptyHint(this.text);

  /// 提示文案。
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 40),
      child: Center(
        child: Text(
          text,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: Theme.of(context).colorScheme.outline,
          ),
        ),
      ),
    );
  }
}
