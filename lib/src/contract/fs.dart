/// 工作区文件树帧（phone ↔ host）—— `fs_list` / `fs_read` 及其应答
///
/// 契约真源（按优先级）：
///   ① 宿主实现：`remoteBridgeProtocol.ts` 的 `FsListFrame` / `FsReadFrame` /
///      `FsListOkFrame` / `FsReadOkFrame` 与 `remoteBridge.handleFsList` / `handleFsRead`；
///   ② 方案 §6.5 的封套分组（文件面与 `session_list` 同族：跨会话、只读、走 ctl）。
///
/// 边界：
///   - 路径判据（`..` / 绝对路径 / 隐藏段）**全在宿主**，本层不做第二份校验——
///     手机只负责把用户点到的相对路径原样发出去；
///   - 失败一律走 `err{code:'forbidden', msg}`（宿主固定码集合不扩），页面显示 `msg`。
part of 'frame.dart';

/// 列工作区请求（`fs_list`）：`root` 省略 = 只要根名称列表。
final class FsListRequestFrame extends WireFrame {
  const FsListRequestFrame({
    required this.rid,
    required this.root,
    required this.path,
  });

  /// 请求 id（根列表与目录列表都可能并发，回执按它配对）。
  final String rid;

  /// 根序号（null = 请求根名称列表）。
  final int? root;

  /// 相对路径（null / 空串 = 根目录；根列表请求恒为 null）。
  final String? path;

  String toWireJson() => jsonEncode(<String, Object?>{
    't': 'fs_list',
    'rid': rid,
    if (root != null) 'root': root,
    if (path != null && path!.isNotEmpty) 'path': path,
  });
}

/// 构造一条 `fs_list` 上行帧。
///
/// 三条 fail-fast 与宿主解析同口径（发出去也会被断连，错误应停在手机侧）：
/// `rid` 非空；`root` 非负；根列表请求不许带 path。
FsListRequestFrame buildFsListFrame({
  required String rid,
  int? root,
  String? path,
}) {
  if (rid.isEmpty) throw ArgumentError.value(rid, 'rid', '不能为空');
  if (root != null && root < 0) throw ArgumentError.value(root, 'root', '必须非负');
  final String trimmedPath = (path ?? '').trim();
  if (root == null && trimmedPath.isNotEmpty) {
    throw ArgumentError.value(path, 'path', '根列表请求不能带 path');
  }
  return FsListRequestFrame(
    rid: rid,
    root: root,
    path: trimmedPath.isEmpty ? null : trimmedPath,
  );
}

/// 读文本请求（`fs_read`）。
final class FsReadRequestFrame extends WireFrame {
  const FsReadRequestFrame({
    required this.rid,
    required this.root,
    required this.path,
  });

  /// 请求 id。
  final String rid;

  /// 根序号。
  final int root;

  /// 相对路径（宿主会再判合法性；空串在手机侧就拒绝）。
  final String path;

  String toWireJson() => jsonEncode(<String, Object?>{
    't': 'fs_read',
    'rid': rid,
    'root': root,
    'path': path,
  });
}

/// 构造一条 `fs_read` 上行帧（`path` 空串 fail-fast：宿主会把空路径判坏）。
FsReadRequestFrame buildFsReadFrame({
  required String rid,
  required int root,
  required String path,
}) {
  if (rid.isEmpty) throw ArgumentError.value(rid, 'rid', '不能为空');
  if (root < 0) throw ArgumentError.value(root, 'root', '必须非负');
  if (path.isEmpty) throw ArgumentError.value(path, 'path', '不能为空');
  return FsReadRequestFrame(rid: rid, root: root, path: path);
}

/// 一个目录项（`fs_list_ok(kind=dir).entries` 的一行）。
final class FsEntry {
  const FsEntry({required this.name, required this.isDir});

  /// 从一条 JSON 对象构造；缺 `name` 或缺合法 `kind` 返回 null（调用方跳过单条坏数据）。
  static FsEntry? tryFromJson(Map<String, Object?> json) {
    final Object? name = json['name'];
    final Object? kind = json['kind'];
    if (name is! String || name.isEmpty) return null;
    if (kind == 'dir') return FsEntry(name: name, isDir: true);
    if (kind == 'file') return FsEntry(name: name, isDir: false);
    // 未知类型（宿主将来扩展）不猜：宁可少一行，也不把不可预览项当文件点开
    return null;
  }

  /// 条目名（不含目录前缀）。
  final String name;

  /// 是否目录（决定点击后「进下一层」还是「开文件」）。
  final bool isDir;
}

/// 根名称列表应答（`fs_list_ok` + `kind:'roots'`）。
final class FsRootsFrame extends WireFrame {
  const FsRootsFrame({required this.rid, required this.roots});

  /// 从封套构造；缺 `roots` 数组即契约违规。
  factory FsRootsFrame.fromEnvelope(Map<String, Object?> envelope) {
    return FsRootsFrame(
      rid: _requireString(envelope, 'rid'),
      roots: _requireStringList(envelope, 'roots'),
    );
  }

  /// 与上行同值。
  final String rid;

  /// 根名称（顺序即定址序号；**不含 PC 绝对路径**）。
  final List<String> roots;
}

/// 目录内容应答（`fs_list_ok` + `kind:'dir'`）。
final class FsDirFrame extends WireFrame {
  const FsDirFrame({
    required this.rid,
    required this.root,
    required this.path,
    required this.entries,
    required this.truncated,
  });

  /// 从封套构造；`entries` 不是数组即违规，单条坏项跳过（不拖垮整个目录）。
  factory FsDirFrame.fromEnvelope(Map<String, Object?> envelope) {
    final List<Object?> raw = _requireList(envelope, 'entries');
    final List<FsEntry> entries = <FsEntry>[];
    for (final Object? item in raw) {
      if (item is! Map<String, Object?>) continue;
      final FsEntry? entry = FsEntry.tryFromJson(item);
      if (entry != null) entries.add(entry);
    }
    return FsDirFrame(
      rid: _requireString(envelope, 'rid'),
      root: _requireInt(envelope, 'root'),
      path: _optionalString(envelope, 'path') ?? '',
      entries: entries,
      truncated: envelope['truncated'] == true,
    );
  }

  /// 与上行同值。
  final String rid;

  /// 根序号（与上行同值）。
  final int root;

  /// 已归一化的相对路径（空串 = 根目录）。
  final String path;

  /// 目录项（宿主已排序 / 过滤隐藏面）。
  final List<FsEntry> entries;

  /// 是否因条目过多被截断。
  final bool truncated;
}

/// 文本内容应答（`fs_read_ok`）。
final class FsFileFrame extends WireFrame {
  const FsFileFrame({
    required this.rid,
    required this.root,
    required this.path,
    required this.text,
    required this.size,
    required this.truncated,
  });

  /// 从封套构造；缺 `text` / `size` 即契约违规（宿主构造点恒带）。
  factory FsFileFrame.fromEnvelope(Map<String, Object?> envelope) {
    final Object? text = envelope['text'];
    if (text is! String) throw const FrameFormatException('字段 text 缺失或不是字符串');
    return FsFileFrame(
      rid: _requireString(envelope, 'rid'),
      root: _requireInt(envelope, 'root'),
      path: _requireString(envelope, 'path'),
      text: text,
      size: _requireInt(envelope, 'size'),
      truncated: envelope['truncated'] == true,
    );
  }

  /// 与上行同值。
  final String rid;

  /// 根序号。
  final int root;

  /// 相对路径（宿主回带，页面据此显示标题）。
  final String path;

  /// 文本正文（可能被截断，见 [truncated]）。
  final String text;

  /// 文件真实字节数。
  final int size;

  /// 是否只回了前 N 字节（页面要显式提示「仅显示开头」）。
  final bool truncated;

  /// 文件名的最后一段（页面标题用；不做路径解析以外的推断）。
  String get displayName {
    final int slash = path.lastIndexOf('/');
    return slash < 0 ? path : path.substring(slash + 1);
  }
}

/// 解析 `fs_list_ok`（判别联合：根列表 / 目录内容）。
///
/// `kind` 缺失 = 契约违规（宿主构造点恒带）；未知 kind 按兼容面透传。
WireFrame _parseFsListOk(Map<String, Object?> envelope) {
  final Object? kind = envelope['kind'];
  if (kind is! String) {
    throw const FrameFormatException('fs_list_ok 缺少字符串字段 kind');
  }
  if (kind == 'roots') return FsRootsFrame.fromEnvelope(envelope);
  if (kind == 'dir') return FsDirFrame.fromEnvelope(envelope);
  return UnknownFrame(type: 'fs_list_ok', raw: envelope);
}
