// Run inside Lazer 2.1.300 alongside lazer_kugou_contract_test.dart.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lazer_nextgen/cache/disk_cache.dart';
import 'package:lazer_nextgen/data/catalog.dart';
import 'package:lazer_nextgen/data/models.dart';
import 'package:lazer_nextgen/gateway/gateway.dart';
import 'package:lazer_nextgen/state/app_state.dart';
import 'package:lazer_nextgen/theme/apple_design.dart';
import 'package:lazer_nextgen/widgets/playlist_picker_dialog.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'lazer_kugou_contract_test.dart' as kg;

class _ActiveState extends AppState {
  _ActiveState(Catalog catalog) : super(catalog: catalog);

  @override
  SessionUser get user => const SessionUser(
    name: 'Tester',
    handle: 'fixture',
    method: AuthMethod.qrcode,
    detail: 'mock',
    userId: 7,
  );
  @override
  bool get signedIn => true;
}

void main() {
  testWidgets(
    'refresh replaces cached subscriptions in the real playlist picker',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final f = kg.Fixture();
      late _ActiveState state;
      await tester.runAsync(() async {
        await f.start();
        await f.gateway.checkSession();
        state = _ActiveState(
          Catalog(
            gateway: f.gateway,
            cache: DiskCache(directory: () async => f.dir),
          ),
        );
        addTearDown(() {
          state.dispose();
          state.localLibrary.dispose();
        });
        f.rows.addAll([
          kg.playlist(2, special: 2),
          {...kg.playlist(3, type: 1), 'name': 'Older'},
          {...kg.playlist(4, type: 1), 'name': 'Newer'},
          {...kg.playlist(5, type: 1), 'name': 'Subscription'},
        ]);
        await state.refreshCollections(force: true);
        expect(state.collections.created, isEmpty);
        for (final item in f.rows.skip(1).take(2)) {
          item.addAll({'list_create_userid': 7, 'is_mine': 0, 'type': 0});
        }
        expect(
          (await state.playlistCollectionsFor(f.gateway)).created,
          isEmpty,
        );
        await state.refreshCollections(force: true);
        expect(state.collections.created.map((p) => p.name), [
          'Newer',
          'Older',
        ]);
      });
      final track = Track(
        id: f.gateway
            .id(MusicEntityKind.song, '0123456789abcdef0123456789abcdef')
            .cacheKey,
        title: 'Example',
        artist: 'Artist',
        album: '',
        duration: const Duration(minutes: 2),
        coverSeed: 1,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppleTheme(),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () =>
                    showAddToPlaylistDialog(context, state, track: track),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.text('添加到歌单'), findsOneWidget);
      expect(find.text('Older'), findsOneWidget);
      expect(find.text('Newer'), findsOneWidget);
      expect(find.text('Subscription'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
