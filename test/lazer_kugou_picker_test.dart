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
  test(
    'AppState updates the library after adding and after a forced refresh',
    () async {
      SharedPreferences.setMockInitialValues({});
      final f = kg.Fixture();
      await f.start();
      await f.gateway.checkSession();
      final state = _ActiveState(
        Catalog(
          gateway: f.gateway,
          cache: DiskCache(directory: () async => f.dir),
        ),
      );
      addTearDown(() {
        state.dispose();
        state.localLibrary.dispose();
      });
      const first = '0123456789abcdef0123456789abcdef';
      const second = 'abcdef0123456789abcdef0123456789';
      const firstArt = 'https://img.kugou.com/400/first.jpg';
      const secondArt = 'https://img.kugou.com/400/second.jpg';
      final row = {...kg.playlist(4), 'count': 0, 'pic': ''};
      f.rows.add(row);
      final tracks = <kg.Json>[];
      var failProbe = false;
      f.respond = (uri, body) {
        if (uri.path == '/v2/get_res_privilege/lite') {
          return kg.ok([
            {'hash': first, 'name': 'First', 'cover': firstArt},
          ]);
        }
        if (uri.path.endsWith('/add_song')) {
          tracks.add({'hash': first, 'cover': firstArt, 'fileid': 1});
          row['count'] = tracks.length;
          return kg.ok({
            'listid': 4,
            'info': [
              {'hash': first, 'fileid': 1},
            ],
          });
        }
        if (uri.path == '/v4/get_list_all_file' && body['listid'] == 4) {
          if (failProbe) return {'status': 503, 'body': 'offline'};
          return kg.ok({'listid': 4, 'info': tracks});
        }
        return null;
      };
      await state.refreshCollections(force: true);
      final target = state.collections.created.single;
      String? railArt() =>
          state.libraryPlaylists.singleWhere((p) => p.id == target.id).coverUrl;
      expect(railArt(), isNull);
      await state.addSongToCloudPlaylist(
        target.id,
        f.gateway.id(MusicEntityKind.song, first).cacheKey,
      );
      expect(railArt(), firstArt);
      tracks.add({'hash': second, 'cover': secondArt, 'fileid': 2});
      row['count'] = tracks.length;
      failProbe = true;
      await state.refreshCollections(force: true);
      expect(state.collectionsError, isNull);
      expect(railArt(), firstArt);
      failProbe = false;
      await state.refreshCollections(force: true);
      expect(railArt(), secondArt);
      expect(
        (await state.catalog.cachedUserCollections(7))!.created.single.coverUrl,
        secondArt,
      );
      expect(f.requests.where((p) => p.endsWith('/add_song')), hasLength(1));
    },
  );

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
