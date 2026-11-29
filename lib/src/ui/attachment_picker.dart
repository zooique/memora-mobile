/// 输入区「＋」附件弹窗（图片 / 项目文件两条入口）
///
/// 交互参照微信 / 飞书的「＋ → 功能格 → 选择 → 回到输入区」：
///   - 「图片」：调系统相册（Android image_picker），**先压缩到桥帧预算内**再交给
///     调用方持有（不在这里发送——发送与清空归页面 State 的单一读口）；
///   - 「项目文件」：push 既有 [FilesPage] 选择模式，选中回传 `(root, 相对路径)`，
///     调用方把路径当**文本引用**插入输入框（不上传内容、不缓存文件文本）。
///
/// 为什么单独成文件：`session_detail_page.dart` 已 1100+ 行， picker 的 IO / 压缩 /
/// 弹窗布局与会话渲染无关；且本文件的两个回调都是纯出口，不碰会话状态（SSOT）。
library;

import 'dart:typed_data';

import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import 'files_page.dart';
import 'connection_controller.dart';
import '../contract/image_compress.dart';
import '../contract/send_image.dart';

/// 「＋」选择结果：二选一，互斥判别（不会有「既插入文本又附带图片」的双真源态）。
sealed class AttachmentPick {
  const AttachmentPick();
}

/// 选中了工作区文件：调用方把路径插入输入框。
final class FileReferencePick extends AttachmentPick {
  const FileReferencePick(this.path);

  /// 相对路径（root 已由宿主定址；这里只保留 `path`——root 序号易失，不长期持有）。
  final String path;
}

/// 选中了图片：调用方把它加入待发列表。
final class ImagePicks extends AttachmentPick {
  const ImagePicks(this.images);

  /// 已压缩到桥帧预算内的提案（每张都过了 [compressForSend]）。
  final List<ImageProposal> images;
}

/// 呼出「＋」弹窗，返回用户选择（取消 = null）。
///
/// @param context      页面 BuildContext（弹窗锚点）
/// @param controller   文件能力面（工作区目录树）
/// @param canPickFiles 宿主是否声明 `fs` 能力（旧宿主此项置灰，不静默给空列表）
Future<AttachmentPick?> showAttachmentPicker({
  required BuildContext context,
  required FilesApi controller,
  required bool canPickFiles,
}) {
  return showModalBottomSheet<AttachmentPick>(
    context: context,
    showDragHandle: true,
    builder: (BuildContext sheetContext) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          ListTile(
            leading: const Icon(Icons.photo_outlined),
            title: const Text('图片'),
            subtitle: const Text('从相册选择，压缩后发送'),
            onTap: () => _pickImages(sheetContext),
          ),
          ListTile(
            leading: const Icon(Icons.folder_open_outlined),
            title: const Text('项目文件'),
            subtitle: Text(canPickFiles ? '从工作区选择，插入路径引用' : '当前宿主不支持文件浏览'),
            enabled: canPickFiles,
            onTap: canPickFiles
                ? () => _pickFile(sheetContext, controller)
                : null,
          ),
          const SizedBox(height: 8),
        ],
      ),
    ),
  );
}

/// 相册选图 → 逐张压缩 → 回传提案。
///
/// 拒收（坏图 / 压不进预算）如实上屏：弹一个 SnackBar，不静默丢图。
/// 一次最多 [maxSendImages] 张（与宿主一轮上限同口径，前置提示不发注定被拒的帧）。
Future<void> _pickImages(BuildContext context) async {
  final ImagePicker picker = ImagePicker();
  final List<XFile> allPicked = await picker.pickMultiImage();
  // 前置裁剪：不让 chip 显示注定被宿主拒收的张数；预算按实际留下的张数算。
  final List<XFile> picked = capImagesToTurnLimit(0, allPicked);
  if (picked.isEmpty || !context.mounted) return;

  final List<ImageProposal> proposals = <ImageProposal>[];
  final List<String> rejected = <String>[];
  if (allPicked.length > picked.length) {
    rejected.add(
      '本轮最多 $maxSendImages 张，另有 ${allPicked.length - picked.length} 张未加入',
    );
  }
  final int budget = compressedTargetBytes(picked.length);
  for (final XFile file in picked) {
    try {
      final Uint8List bytes = await file.readAsBytes();
      final CompressResult result = compressForSend(
        bytes: bytes,
        name: file.name,
        targetBytes: budget,
      );
      if (result.ok) {
        proposals.add(result.proposal!);
      } else {
        rejected.add('${file.name}: ${result.reason}');
      }
    } on Object catch (error) {
      rejected.add('${file.name}: $error');
    }
  }
  if (!context.mounted) return;
  if (rejected.isNotEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('${rejected.length} 张图片未能添加：${rejected.first}')),
    );
  }
  if (proposals.isEmpty) return;
  Navigator.of(context).pop<AttachmentPick>(ImagePicks(proposals));
}

/// 工作区文件选择：push 既有目录树，选中回传相对路径。
Future<void> _pickFile(BuildContext context, FilesApi controller) async {
  final String? path = await Navigator.of(context).push<String>(
    MaterialPageRoute<String>(
      builder: (BuildContext context) => FilesPage(
        api: controller,
        onPick: (int root, String picked) =>
            Navigator.of(context).pop<String>(picked),
      ),
    ),
  );
  if (path == null || !context.mounted) return;
  Navigator.of(context).pop<AttachmentPick>(FileReferencePick(path));
}
