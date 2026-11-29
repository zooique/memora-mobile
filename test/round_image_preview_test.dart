/// 用户气泡的附件渲染测试（本地留影命中显示图，miss 诚实降级文字卡）
///
/// 判据：只按 `sha256` 命中（不按位次 / 状态），不造空 src、不显示破图、
/// 无附件轮形状逐字不变。blob 通道未实现前不放「点按加载」死按钮。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:memora_mobile/memora_mobile.dart';
import 'package:memora_mobile/src/ui/session_detail_page.dart';

// 命中分支必须给真图片字节：假字节会让 Image.memory 的解码器抛异常，
// 那是测试造伤，不是实现缺陷。真机路径送来的始终是压缩后的真 JPEG。
final String _encoded = base64.encode(img.encodeJpg(img.Image(width: 8, height: 8)));
const String _missSha = '0000000000000000000000000000000000000000000000000000000000000000';

String _hitSha() => sha256.convert(base64.decode(_encoded)).toString();

Map<String, Object?> _imageRef({
  required String sha,
  required String name,
}) =>
    <String, Object?>{
      'sha256': sha,
      'name': name,
      'mime': 'image/jpeg',
      'width': 10,
      'height': 8,
      'bytes': 3,
    };

Map<String, Object?> _round(List<Object?> attachments) => <String, Object?>{
  'id': 'r-1',
  'status': 'settled',
  'userMessage': <String, Object?>{
    'content': '看图',
    'attachments': attachments,
  },
  'assistantMessage': <String, Object?>{'content': '收到'},
};

Widget _host(
  Map<String, Object?> round,
  SentImageCache? cache, {
  Future<Uint8List> Function(String ref, String? mime)? loader,
}) => MaterialApp(
  home: Scaffold(
    body: RoundCard(
      round: round,
      sessionRole: 'Memora',
      imageCache: cache,
      imageLoader: loader,
    ),
  ),
);

void main() {
  testWidgets('本机留影命中 → 显示缩略图，不显示降级文案', (WidgetTester tester) async {
    final SentImageCache cache = SentImageCache();
    cache.remember(
      ImageProposal(
        base64: _encoded,
        mime: 'image/jpeg',
        name: 'a.jpg',
        width: 10,
        height: 8,
        sha256: '',
      ),
    );
    await tester.pumpWidget(
      _host(_round(<Object?>[_imageRef(sha: _hitSha(), name: 'a.jpg')]), cache),
    );

    expect(find.byType(Image), findsOneWidget);
    expect(find.textContaining('本机未留存'), findsNothing);
    // 正文仍在：图片不挤掉文本，也不把 SelectableText 换成别的可复制组件。
    expect(
      find.byWidgetPredicate(
        (Widget w) => w is SelectableText && w.data == '看图',
      ),
      findsOneWidget,
    );
  });

  testWidgets('未留影 → 诚实文字卡，不造空 Image', (WidgetTester tester) async {
    await tester.pumpWidget(
      _host(
        _round(<Object?>[_imageRef(sha: _missSha, name: '历史图.jpg')]),
        SentImageCache(),
      ),
    );
    expect(find.text('图片 历史图.jpg（本机未留存）'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
  });

  testWidgets('两张附件分别命中与 miss：各走各的分支，不串位', (
    WidgetTester tester,
  ) async {
    final SentImageCache cache = SentImageCache();
    cache.remember(
      ImageProposal(
        base64: _encoded,
        mime: 'image/jpeg',
        name: 'a.jpg',
        width: 10,
        height: 8,
        sha256: '',
      ),
    );
    await tester.pumpWidget(
      _host(
        _round(<Object?>[
          _imageRef(sha: _hitSha(), name: 'a.jpg'),
          _imageRef(sha: _missSha, name: 'b.jpg'),
        ]),
        cache,
      ),
    );
    expect(find.byType(Image), findsOneWidget);
    expect(find.text('图片 b.jpg（本机未留存）'), findsOneWidget);
  });

  testWidgets('无附件轮形状不变：不新增图片节点或降级文案', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      _host(
        <String, Object?>{
          'id': 'r-0',
          'status': 'settled',
          'userMessage': <String, Object?>{'content': '纯文字'},
          'assistantMessage': <String, Object?>{'content': '收到'},
        },
        SentImageCache(),
      ),
    );
    expect(find.byType(Image), findsNothing);
    expect(find.textContaining('本机未留存'), findsNothing);
  });

  testWidgets('缓存未注入（旧调用点）时只出文字卡，不抛', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      _host(_round(<Object?>[_imageRef(sha: _hitSha(), name: 'a.jpg')]), null),
    );
    expect(find.text('图片 a.jpg（本机未留存）'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
  });

  testWidgets('缓存 miss + loader 命中 → 取回后显示图并写回缓存（blob 回看）', (
    WidgetTester tester,
  ) async {
    final SentImageCache cache = SentImageCache();
    final String sha = _hitSha();
    await tester.pumpWidget(
      _host(
        _round(<Object?>[_imageRef(sha: sha, name: '历史图.jpg')]),
        cache,
        loader: (String ref, String? mime) async {
          expect(ref, sha);
          expect(mime, 'image/jpeg');
          return base64.decode(_encoded);
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsOneWidget);
    expect(cache.bytesFor(sha), isNotNull); // 取回即写回缓存，下次不再请求
    expect(find.textContaining('本机未留存'), findsNothing);
  });

  testWidgets('loader 失败 → 显示宿主真因文字卡，不破图', (WidgetTester tester) async {
    await tester.pumpWidget(
      _host(
        _round(<Object?>[_imageRef(sha: _missSha, name: 'x.jpg')]),
        SentImageCache(),
        loader: (String ref, String? mime) async {
          throw const BridgeErrorException(
            phase: 'request',
            code: 'forbidden',
            message: '图片过大，暂不预览',
          );
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsNothing);
    expect(find.text('图片 x.jpg（图片过大，暂不预览）'), findsOneWidget);
  });
}
