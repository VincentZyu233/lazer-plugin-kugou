// Run in Lazer 2.1.300 with the synthetic HTTP fixture, never a real account.
import 'package:flutter_test/flutter_test.dart';
import 'package:lazer_nextgen/cache/disk_cache.dart';
import 'package:lazer_nextgen/data/catalog.dart';
import 'package:lazer_nextgen/gateway/gateway.dart';
import 'package:lazer_nextgen/state/app_state.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'lazer_kugou_contract_test.dart' as kg;

const _lists = '/v7/get_all_list';
const _files = '/v4/get_list_all_file';
const _add = '/cloudlist.service/v6/add_song';

String _hash(int i) => i.toRadixString(16).padLeft(32, '0');
kg.Json _row(int i) => {'name': 'Track $i', 'hash': _hash(i), 'fileid': i};
List<kg.Json> _tracks(int count) => List.generate(count, (i) => _row(i + 1));

class _State extends AppState {
  _State(Catalog catalog) : super(catalog: catalog);

  @override
  SessionUser get user => const SessionUser(
    name: 'Tester',
    handle: 'fixture',
    method: AuthMethod.qrcode,
    detail: 'mock',
    userId: 7,
  );
}

void main() {
  late kg.Fixture f;
  setUp(() async {
    f = kg.Fixture();
    await f.start();
  });

  MusicId list(int id) => f.gateway.id(MusicEntityKind.playlist, '$id');

  MusicId song(int id) => f.gateway.id(MusicEntityKind.song, _hash(id));
  final rejected = throwsA(isA<MusicGatewayException>());

  test('only unknown numeric playlists can use the public fallback', () async {
    const public = '/pubsongs/v2/get_other_list_file_nofilt';
    f.rows.add(kg.playlist(42));
    f.respond = (uri, body) {
      if (uri.path == public) {
        return kg.ok({
          'songs': [_row(7)],
        });
      }
      if (uri.path == _files && body['listid'] == 42) {
        return {'status': 503, 'body': 'offline'};
      }
      return null;
    };
    await expectLater(f.gateway.playlistSongs(list(42)), rejected);
    expect(f.requests, isNot(contains(public)));
    final tracks = await f.gateway.playlistSongs(list(98765));
    expect(tracks.items.single.id.value, _hash(7));
    expect(f.requests.where((p) => p == public), hasLength(1));
  });

  test('a duplicate verified by fallback hash needs no extra reads', () async {
    f.rows.add({...kg.playlist(42), 'count': 1, 'is_custom_pic': 1});
    f.respond = (uri, body) {
      if (uri.path == _add) {
        return kg.ok({'listid': 42, 'count': 1, 'info': []});
      }
      if (uri.path == _files) {
        return kg.ok({
          'info': [
            {'hash': '', 'AudioHash': _hash(4), 'fileid': 4},
          ],
        });
      }
      return null;
    };
    await f.gateway.addToPlaylist(list(42), [song(4)]);
    final page = await f.gateway.playlistSongs(list(42));
    expect(page.items.single.id.value, _hash(4));
    expect(f.requests.where((p) => p == _files), hasLength(2));
    expect(f.requests.where((p) => p == _add), hasLength(1));
  });

  test('an optional cover probe cannot consume detail retries', () async {
    f.rows.add({...kg.playlist(42), 'count': 3, 'is_custom_pic': 0});
    var reads = 0;
    f.respond = (uri, body) {
      if (uri.path == _add) {
        f.rows.single['count'] = 4;
        return kg.ok({
          'listid': 42,
          'info': [_row(4)],
        });
      }
      if (uri.path == _files) {
        return kg.ok({'info': _tracks(++reads < 4 ? 3 : 4)});
      }
      return null;
    };
    await f.gateway.addToPlaylist(list(42), [song(4)]);
    expect((await f.gateway.playlists()).items.single.songCount, 4);
    expect(reads, 1);
    expect((await f.gateway.playlistSongs(list(42))).items, hasLength(4));
    expect(reads, 4);
    expect(f.requests.where((p) => p == _add), hasLength(1));
  });

  test(
    'consecutive adds reconcile together and leave other lists alone',
    () async {
      f.rows.addAll([
        for (final i in [42, 43]) {...kg.playlist(i), 'is_custom_pic': 1},
      ]);
      final reads = <int>[];
      f.respond = (uri, body) {
        if (uri.path == _add) {
          final entries = [
            for (final row in body['data']) {'hash': row['hash'], 'fileid': 1},
          ];
          return kg.ok({'listid': 42, 'info': entries});
        }
        if (uri.path != _files) return null;
        reads.add(body['listid']);
        if (body['listid'] == 43) {
          return kg.ok({
            'info': [_row(9)],
          });
        }
        return kg.ok({
          'info': [if (reads.length > 2) _row(1), _row(2), _row(3)],
        });
      };
      await f.gateway.addToPlaylist(list(42), [song(1)]);
      await f.gateway.addToPlaylist(list(42), [song(2), song(3)]);
      expect(
        (await f.gateway.playlistSongs(list(43))).items.single.id.value,
        _hash(9),
      );
      expect((await f.gateway.playlistSongs(list(42))).items, hasLength(3));
      expect(reads, [43, 42, 42]);
      expect(f.requests.where((p) => p == _add), hasLength(2));
    },
  );

  test('a newly appended track can belong to the next raw page', () async {
    f.rows.add({...kg.playlist(42), 'count': 100, 'is_custom_pic': 1});
    final pages = <int>[];
    f.respond = (uri, body) {
      if (uri.path == _add) {
        return kg.ok({
          'listid': 42,
          'count': 101,
          'info': [_row(101)],
        });
      }
      if (uri.path != _files) return null;
      pages.add(body['page']);
      if (body['page'] == 1) return kg.ok({'info': _tracks(100)});
      return kg.ok({
        'info': [if (pages.length == 3) _row(101)],
      });
    };
    await f.gateway.addToPlaylist(list(42), [song(101)]);
    final first = await f.gateway.playlistSongs(list(42));
    final tail = await f.gateway.playlistSongs(list(42), offset: 100);
    expect(first.items.first.id.value, _hash(100));
    expect(tail.items.single.id.value, _hash(101));
    expect(pages, [1, 2, 2]);
    expect(f.requests.where((p) => p == _add), hasLength(1));
  });

  for (final change in ['account', 'gid', 'hidden track']) {
    test('no stale read retry after a change of $change', () async {
      f.rows.add({...kg.playlist(42), 'is_custom_pic': 1});
      f.respond = (uri, body) {
        if (uri.path == '/v7/login_by_verifycode') {
          return kg.ok({'userid': 8, 'token': 'second'});
        }
        if (uri.path == _add) {
          return kg.ok({
            'listid': 42,
            'count': 2,
            'info': [_row(2)],
          });
        }
        if (uri.path == _lists) return kg.ok({'info': f.rows});
        if (uri.path == _files) {
          return kg.ok({
            'info': [
              _row(1),
              if (change == 'hidden track') {'fileid': 2, 'shield': 1},
            ],
          });
        }
        return null;
      };
      await f.gateway.addToPlaylist(list(42), [song(2)]);
      if (change == 'account') {
        await f.gateway.loginWithCaptcha('13000000000', '123456');
      }
      if (change == 'gid') f.rows.single['list_create_gid'] = 'new';
      final fresh = await f.gateway.playlistSongs(list(42));
      expect(fresh.items.single.id.value, _hash(1));
      expect(f.requests.where((p) => p == _files), hasLength(1));
    });
  }

  test(
    'after add, a delayed 3/4 read converges before disk cache write',
    () async {
      SharedPreferences.setMockInitialValues({});
      await f.gateway.checkSession();
      final cache = DiskCache(directory: () async => f.dir);
      final catalog = Catalog(gateway: f.gateway, cache: cache);
      final state = _State(catalog);
      addTearDown(() async {
        state.dispose();
        await cache.settle();
      });
      final key = list(42).cacheKey;
      f.rows.add({...kg.playlist(42), 'count': 3, 'is_custom_pic': 1});
      var after = false;
      var reads = 0;
      f.respond = (uri, body) {
        if (uri.path == _add) {
          after = true;
          f.rows.single['count'] = 4;
          return kg.ok({
            'listid': 42,
            'count': 4,
            'info': [_row(4)],
          });
        }
        if (uri.path == _files && body['listid'] == 42) {
          final n = after && ++reads >= 3 ? 4 : 3;
          return kg.ok({'listid': 42, 'count': n, 'info': _tracks(n)});
        }
        return null;
      };
      await state.refreshCollections(force: true);
      expect((await catalog.playlistTrackPages(key).single).length, 3);
      await cache.settle();
      await state.addSongToCloudPlaylist(key, song(4).cacheKey);
      expect(state.collections.created.single.trackCount, 4);
      expect(reads, 0);
      final fresh = await catalog.playlistTrackPages(key).single;
      expect(fresh.map((s) => s.title), [
        'Track 4',
        'Track 3',
        'Track 2',
        'Track 1',
      ]);
      expect(reads, 3);
      await cache.settle();
      final disk = Catalog(gateway: f.gateway, cache: cache);
      expect(await disk.cachedPlaylistTracks(key), hasLength(4));
      expect(f.requests.where((p) => p == _add), hasLength(1));
      final logs = f.storage['debug_logs'].toString();
      for (final value in [
        'fixture-token',
        _hash(4),
        'List 42',
        'Track 4',
        'gid-42',
      ]) {
        expect(logs, isNot(contains(value)));
      }
    },
  );

  test('same count still checks the confirmed hash, once per write', () async {
    f.rows.add({...kg.playlist(42), 'count': 3, 'is_custom_pic': 1});
    var reads = 0;
    f.respond = (uri, body) {
      if (uri.path == _add) {
        return kg.ok({
          'listid': 42,
          'info': [_row(4)],
        });
      }
      if (uri.path != _files) return null;
      final info = _tracks(3);
      if (++reads >= 2) info.last = {..._row(4), 'FileHash': ''};
      return kg.ok({'info': info});
    };
    await f.gateway.addToPlaylist(list(42), [song(4)]);
    final page = await f.gateway.playlistSongs(list(42));
    expect(page.items.first.id.value, _hash(4));
    expect(reads, 2);
    await f.gateway.playlistSongs(list(42));
    expect(reads, 3);
    expect(f.requests.where((p) => p == _add), hasLength(1));
  });

  test('repeated stale details are bounded and never replay writes', () async {
    f.rows.add({...kg.playlist(42), 'count': 3, 'is_custom_pic': 1});
    var n = 3;
    f.respond = (uri, body) {
      if (uri.path == _add) {
        return kg.ok({
          'listid': 42,
          'count': 4,
          'info': [_row(4)],
        });
      }
      if (uri.path == _files) return kg.ok({'info': _tracks(n)});
      return null;
    };
    await f.gateway.addToPlaylist(list(42), [song(4)]);
    await expectLater(f.gateway.playlistSongs(list(42)), rejected);
    await expectLater(f.gateway.playlistSongs(list(42)), rejected);
    expect(f.requests.where((p) => p == _files), hasLength(4));
    n = 4;
    expect((await f.gateway.playlistSongs(list(42))).items, hasLength(4));
    expect(f.requests.where((p) => p == _add), hasLength(1));
  });

  for (final n in [101, 205]) {
    test('private paging skips shields without losing tracks at $n', () async {
      f.rows.add({...kg.playlist(42), 'count': n, 'is_custom_pic': 1});
      final hidden = {37, if (n > 101) 102, if (n > 101) 200};
      final raw = [
        for (var i = 1; i <= n; i++)
          if (hidden.contains(i)) {'fileid': i, 'shield': 1} else _row(i),
      ];
      final pages = <int>[];
      f.respond = (uri, body) {
        if (uri.path != _files) return null;
        final int page = body['page'];
        pages.add(page);
        return kg.ok({
          'info': raw.skip((page - 1) * 100).take(100).toList(),
          'count': n,
        });
      };
      final catalog = Catalog(
        gateway: f.gateway,
        cache: DiskCache(directory: () async => f.dir),
      );
      addTearDown(catalog.cache.settle);
      final batches = await catalog
          .playlistTrackPages(list(42).cacheKey)
          .toList();
      expect(batches.first, hasLength(100));
      final expected = [
        for (var start = 0; start < n; start += 100)
          ...raw
              .skip(start)
              .take(100)
              .toList()
              .reversed
              .where((r) => r['shield'] == null)
              .map((r) => r['name']),
      ];
      expect(
        batches.expand((page) => page).map((track) => track.title),
        expected,
      );
      expect(pages, n == 101 ? [1, 2] : [1, 2, 2, 3, 3]);
    });
  }

  test('custom offsets and heart file IDs survive skipped rows', () async {
    f.rows.addAll([kg.playlist(2, special: 2), kg.playlist(42)]);
    final raw = [
      _row(1),
      {'fileid': 2, 'shield': 1},
      _row(3),
      _row(4),
      _row(5),
    ];
    final deletes = <kg.Json>[];
    f.respond = (uri, body) {
      if (uri.path == _files) {
        final int page = body['page'];
        return kg.ok({'info': raw.skip((page - 1) * 3).take(3).toList()});
      }
      if (uri.path == '/v4/delete_songs') {
        deletes.add(body);
        return kg.ok({});
      }
      return null;
    };
    final page = await f.gateway.playlistSongs(list(42), limit: 3, offset: 1);
    expect(page.items.map((s) => s.id.value), [1, 5, 4].map(_hash));
    final liked = await f.gateway.favorites(limit: 3);
    expect(liked.items.map((s) => s.id.value), [3, 1, 5].map(_hash));
    final tail = await f.gateway.favorites(limit: 3, offset: 3);
    expect(tail.items.single.id.value, _hash(4));
    await f.gateway.setFavorite(song(5), false);
    expect(deletes.single['data'][0]['fileid'], 5);
  });

  test('failed continuation cannot become a successful short page', () async {
    f.rows.add(kg.playlist(42));
    f.respond = (uri, body) {
      if (uri.path != _files) return null;
      if (body['page'] != 1) return {'status': 503, 'body': 'offline'};
      return kg.ok({
        'info': [
          _row(1),
          {'fileid': 2, 'shield': 1},
        ],
      });
    };
    await expectLater(f.gateway.playlistSongs(list(42), limit: 2), rejected);
  });

  final system = [kg.playlist(1, special: 1), kg.playlist(2, special: 2)];

  test('rechecks system-only data once even after a write', () async {
    f.rows.addAll([...system, kg.playlist(42)]);
    var reads = 0;
    f.respond = (uri, body) {
      if (uri.path == _add) {
        return kg.ok({
          'listid': 42,
          'info': [_row(4)],
        });
      }
      if (uri.path == _lists && ++reads == 2) return kg.ok({'info': system});
      return null;
    };
    await f.gateway.addToPlaylist(list(42), [song(4)]);
    final fresh = await f.gateway.playlists();
    expect(fresh.items.map((v) => v.id.value), ['1', '42']);
    expect(reads, 3);
    expect(f.requests.where((p) => p == _add), hasLength(1));
    expect(f.requests, isNot(contains('/v5/login_by_token')));
  });

  test('keep cached playlists through partial reads after renewal', () async {
    await f.gateway.checkSession();
    final cache = DiskCache(directory: () async => f.dir);
    addTearDown(cache.settle);
    final catalog = Catalog(gateway: f.gateway, cache: cache);
    Future<List<String>> sync() async {
      await catalog.invalidateCollections(7);
      final result = await catalog.platformCollections(f.gateway);
      return result.created.map((v) => v.name).toList();
    }

    f.rows.addAll([...system, kg.playlist(42)]);
    expect(await sync(), ['List 1', 'List 42']);
    f.rows.removeLast();
    f.respond = (uri, body) {
      if (uri.path == '/v5/login_by_token') {
        return kg.ok({'userid': 7, 'token': 'renewed'});
      }
      if (uri.path != _lists) return null;
      if (body['token'] != 'renewed') {
        return {'status': 401, 'body': 'unauthorized'};
      }
      return kg.ok({'info': system});
    };
    expect(await sync(), ['List 1', 'List 42']);
    await expectLater(f.gateway.playlists(), rejected);
    expect(f.requests.where((p) => p == '/v5/login_by_token'), hasLength(1));
    f.respond = null;
    expect(await sync(), ['List 1']);
    f.rows.clear();
    expect(await sync(), isEmpty);
  });

  test('a first or different account may have only system lists', () async {
    f.respond = (uri, body) {
      if (uri.path == '/v7/login_by_verifycode') {
        return kg.ok({'userid': 8, 'token': 'second'});
      }
      if (uri.path == _lists && f.rows.isEmpty) return kg.ok({'info': system});
      return null;
    };
    expect((await f.gateway.playlists()).items.single.id.value, '1');
    f.rows.add(kg.playlist(42));
    expect((await f.gateway.playlists()).items.single.id.value, '42');
    await f.gateway.loginWithCaptcha('13000000000', '123456');
    f.rows.clear();
    f.requests.clear();
    expect((await f.gateway.playlists()).items.single.id.value, '1');
    expect(f.requests, [_lists]);
  });

  test('a new ID found by lookup survives an older list during add', () async {
    f.rows.add({...kg.playlist(9), 'name': 'New'});
    f.respond = (uri, body) {
      if (uri.path.endsWith('/add_list')) {
        f.rows.addAll([
          {...kg.playlist(1, special: 1), 'name': 'New'},
          {...kg.playlist(10, type: 1), 'name': 'New'},
          {...kg.playlist(42), 'name': 'New', 'is_custom_pic': 1},
        ]);
        return kg.ok({});
      }
      if (uri.path == _add) {
        return kg.ok({
          'listid': 42,
          'info': [_row(4)],
        });
      }
      return null;
    };
    final created = await f.gateway.createPlaylist('New');
    expect(created.id.value, '42');
    final fresh = f.rows.removeLast();
    await f.gateway.addToPlaylist(created.id, [song(4)]);
    f.rows.add({...fresh, 'list_create_gid': 'other'});
    await expectLater(f.gateway.addToPlaylist(created.id, [song(5)]), rejected);
    f.rows.removeLast();
    await expectLater(f.gateway.addToPlaylist(created.id, [song(6)]), rejected);
    expect(f.requests.where((p) => p.endsWith('/add_list')), hasLength(1));
    expect(f.requests.where((p) => p == _add), hasLength(1));
  });

  test('empty hashes do not hide a usable track or its cover', () async {
    const art = 'https://img.kugou.com/400/track.jpg';
    f.rows.add({...kg.playlist(42), 'count': 4});
    f.respond = (uri, body) => uri.path == _files
        ? kg.ok({
            'info': [
              {..._row(1), 'AudioHash': _hash(9)},
              {'FileHash': '', 'hash': '  ', 'AudioHash': _hash(2)},
              {'hash': '', 'hash_flac': _hash(3)},
              {..._row(4), 'FileHash': '', 'cover': art},
            ],
          })
        : null;
    final item = (await f.gateway.playlists()).items.single;
    expect(item.coverUrl, art);
    final tracks = (await f.gateway.playlistSongs(list(42))).items;
    expect(tracks.map((s) => s.id.value), [4, 3, 2, 1].map(_hash));
  });
}
