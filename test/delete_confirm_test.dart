/// 删除配对档案的二次确认测试（回归：真机误触删除导致「连不上」的误会）。
///
/// 钉住的判据：删除必须经过确认框；「取消」不删档案，「确认」才删。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:memora_mobile/src/contract/pairing_link.dart';
import 'package:memora_mobile/src/transport/pairing_profile.dart';
import 'package:memora_mobile/src/ui/connection_controller.dart';
import 'package:memora_mobile/src/ui/settings_page.dart';

PairingProfile makeProfile(String fp) => PairingProfile(
  host: '192.168.1.9',
  port: 41234,
  serverCertDerBase64: 'AAAA',
  phoneFp: fp,
  deviceName: 'phone',
  clientCertPem: '-----BEGIN CERTIFICATE-----\nX\n-----END CERTIFICATE-----\n',
  clientKeyPem: '-----BEGIN PRIVATE KEY-----\nY\n-----END PRIVATE KEY-----\n',
  pairedAt: 1,
);

void main() {
  testWidgets('删除档案需二次确认：取消不删，确认才删', (WidgetTester tester) async {
    final _MemoryStore store = _MemoryStore(<PairingProfile>[
      makeProfile('ABCD1234'),
    ]);
    final BridgeConnectionController controller = BridgeConnectionController(
      store: store,
    );
    addTearDown(controller.dispose);
    await controller.loadSaved();

    await tester.pumpWidget(
      MaterialApp(home: SettingsPage(controller: controller)),
    );
    await tester.pumpAndSettle();

    // 打开列表项的菜单 → 点「删除」
    await tester.tap(find.byType(PopupMenuButton<String>).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();

    // 必须出现确认框，且此刻档案还在
    expect(find.text('删除配对档案？'), findsOneWidget);
    expect(controller.profiles, hasLength(1));

    // 取消：不删
    await tester.tap(find.widgetWithText(TextButton, '取消'));
    await tester.pumpAndSettle();
    expect(controller.profiles, hasLength(1));

    // 再来一次，确认删除：档案被删
    await tester.tap(find.byType(PopupMenuButton<String>).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(find.text('删除配对档案？'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, '删除'));
    await tester.pumpAndSettle();
    expect(controller.profiles, isEmpty);
  });
}

/// 内存档案存储（widget 测试里避免真实文件 IO 与 fake-async 冲突）。
final class _MemoryStore implements PairingProfileStore {
  _MemoryStore(this._profiles);

  List<PairingProfile> _profiles;
  String? _activeFp;

  @override
  Future<PairingProfileSet> loadSet() async => PairingProfileSet(
    profiles: List<PairingProfile>.unmodifiable(_profiles),
    activeFp: _activeFp ?? (_profiles.isEmpty ? null : _profiles.first.phoneFp),
  );

  @override
  Future<PairingProfile> saveFromLink(
    PairingLink link, {
    required String deviceName,
    String label = '',
  }) => throw UnimplementedError();

  @override
  Future<void> save(PairingProfile profile) async {
    _profiles = _profiles
        .map(
          (PairingProfile item) =>
              item.phoneFp == profile.phoneFp ? profile : item,
        )
        .toList();
  }

  @override
  Future<void> remove(String phoneFp) async {
    _profiles = _profiles
        .where((PairingProfile item) => item.phoneFp != phoneFp)
        .toList();
    if (_activeFp == phoneFp) {
      _activeFp = _profiles.isEmpty ? null : _profiles.first.phoneFp;
    }
  }

  @override
  Future<void> setActive(String phoneFp) async {
    _activeFp = phoneFp;
  }

  @override
  Future<void> clear() async {
    _profiles = <PairingProfile>[];
    _activeFp = null;
  }
}
