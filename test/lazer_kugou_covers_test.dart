// Run with the Lazer 2.1.300 gateway, using only the fixture's synthetic data.
import 'package:flutter_test/flutter_test.dart';
import 'package:lazer_nextgen/gateway/gateway.dart';

import 'lazer_kugou_contract_test.dart' as kg;

const _hash = '0123456789abcdef0123456789abcdef';
const _other = 'abcdef0123456789abcdef0123456789';
const _art = 'https://img.kugou.com/400/song.jpg';
const _otherArt = 'https://img.kugou.com/400/other.jpg';
const _files = '/v4/get_list_all_file';
const _add = '/cloudlist.service/v6/add_song';

kg.Json _added(Object? id, String hash) => kg.ok({
  'listid': id,
  'info': [
    {'hash': hash.toUpperCase(), 'fileid': 31},
  ],
});

void main() {
  late kg.Fixture f;
  setUp(() async {
    f = kg.Fixture();
    await f.start();
  });

  MusicId list(int id) => f.gateway.id(MusicEntityKind.playlist, '$id');

  test('empty or malformed earlier fields do not hide usable covers', () async {
    f.rows.addAll([
      {
        ...kg.playlist(3),
        'imgurl': '',
        'pic': ' http://img.kugou.com/{size}/song.jpg ',
      },
      {
        ...kg.playlist(4, type: 1),
        'imgurl': false,
        'pic': '   ',
        'cover': 'bad',
        'special_cover': '//img.kugou.com/150/other.jpg',
      },
    ]);
    expect((await f.gateway.playlists()).items.map((p) => p.coverUrl), [
      _art,
      _otherArt,
    ]);
    f.respond = (uri, body) => uri.path == _files
        ? kg.ok({
            'info': [
              {'hash': _other, 'Image': '', 'AlbumImg': _otherArt},
              {
                'hash': _hash,
                'Image': 0,
                'cover': '',
                'trans_param': {
                  'union_cover': 'http://img.kugou.com/{size}/song.jpg',
                },
              },
            ],
          })
        : null;
    final songs = (await f.gateway.playlistSongs(list(3))).items;
    expect(songs.map((s) => s.coverUrl), [_art, _otherArt]);
  });

  test('confirmed single adds supply artwork even before cloud sync', () async {
    f.rows.add({...kg.playlist(4), 'count': 0, 'pic': ''});
    f.respond = (uri, body) {
      if (uri.path == '/v3/search/song') {
        return kg.ok({
          'lists': [
            {'hash': _hash, 'name': 'Sky', 'cover': _art},
            {'hash': _other, 'name': 'River', 'cover': _otherArt},
          ],
        });
      }
      if (uri.path == _add) {
        return _added(body['listid'], body['data'][0]['hash']);
      }
      return null;
    };
    final songs = (await f.gateway.search('music')).songs.items;
    expect((await f.gateway.playlists()).items.single.coverUrl, isNull);
    await f.gateway.addToPlaylist(list(4), [songs.first.id]);
    final first = (await f.gateway.playlists()).items.single;
    expect(first.songCount, 0);
    expect(first.coverUrl, _art);
    f.rows.single['count'] = 1;
    await f.gateway.addToPlaylist(list(4), [songs.last.id]);
    f.rows.single['count'] = 2;
    expect((await f.gateway.playlists()).items.single.coverUrl, _otherArt);
    expect((await f.gateway.playlist(list(4))).coverUrl, _otherArt);
    expect(f.requests.where((path) => path == _add), hasLength(2));
    expect(f.requests, isNot(contains(_files)));
  });

  test(
    'never replace custom or ambiguous artwork on a successful add',
    () async {
      f.rows.addAll([
        {...kg.playlist(4), 'pic': _art, 'count': 2, 'is_custom_pic': 1},
        {...kg.playlist(5), 'pic': _art, 'count': 2},
        {...kg.playlist(6), 'pic': '', 'count': 2, 'is_custom_pic': true},
      ]);
      f.respond = (uri, body) {
        if (uri.path == '/v2/get_res_privilege/lite') {
          return kg.ok([
            {'hash': _other, 'name': 'Song', 'cover': _otherArt},
          ]);
        }
        if (uri.path == _add) return _added(body['listid'], _other);
        return null;
      };
      for (final id in [4, 5, 6]) {
        await f.gateway.addToPlaylist(list(id), [
          f.gateway.id(MusicEntityKind.song, _other),
        ]);
      }
      expect((await f.gateway.playlists()).items.map((p) => p.coverUrl), [
        null,
        _art,
        _art,
      ]);
      expect(f.requests, isNot(contains(_files)));
    },
  );

  test(
    'a cold refresh uses the first visible cover and tracks revisions',
    () async {
      f.rows.add({...kg.playlist(4), 'count': 3, 'pic': '', 'list_ver': 1});
      var top = _art;
      final probes = <kg.Json>[];
      f.respond = (uri, body) {
        if (uri.path != _files) return null;
        probes.add(body);
        return kg.ok({
          'info': [
            {'hash': _other, 'cover': _otherArt},
            {'hash': _hash, 'cover': top},
            {'shield': 1, 'cover': _otherArt},
          ],
        });
      };
      Future<String?> refresh() async =>
          (await f.gateway.playlists()).items.single.coverUrl;
      expect(await refresh(), _art);
      expect(await refresh(), _art);
      expect(probes.single, containsPair('show_cover', 1));
      expect(probes.single, containsPair('page', 1));
      expect(probes.single, containsPair('pagesize', 100));
      expect(probes.single, containsPair('listid', 4));
      top = '';
      f.rows.single['list_ver'] = 2;
      expect(await refresh(), _otherArt);
      await f.runtime.shutdown();
      await f.openRuntime();
      top = _art;
      expect(await refresh(), _art);
      f.rows.single['count'] = 0;
      expect(await refresh(), isNull);
      expect(probes, hasLength(3));
    },
  );

  test('only explicitly automatic cloud images can be replaced', () async {
    f.rows.addAll([
      {...kg.playlist(4), 'count': 1, 'pic': _otherArt, 'is_custom_pic': '0'},
      {
        ...kg.playlist(5, type: 1),
        'count': 1,
        'pic': _otherArt,
        'is_custom_pic': 0,
      },
      {...kg.playlist(6), 'source': 2, 'musiclib_id': 22, 'count': 1},
      {...kg.playlist(7, special: 2), 'count': 1},
    ]);
    final readIds = <int>[];
    f.respond = (uri, body) {
      if (uri.path != _files) return null;
      readIds.add(body['listid']);
      return kg.ok({
        'info': [
          {'hash': _hash, 'cover': _art},
        ],
      });
    };
    final lists = (await f.gateway.playlists()).items;
    expect(lists.map((p) => p.coverUrl), [_art, _otherArt]);
    expect(readIds, [4]);
    f.rows.first['is_custom_pic'] = 1;
    expect((await f.gateway.playlists()).items.first.coverUrl, _otherArt);
    expect(readIds, [4]);
  });

  test(
    'a failed or partial cover probe preserves the library and can retry',
    () async {
      f.rows.add({...kg.playlist(4), 'count': 1});
      var step = 0;
      f.respond = (uri, body) {
        if (uri.path != _files) return null;
        step++;
        if (step == 1 || step == 3) return {'status': 503, 'body': 'offline'};
        return kg.ok({
          'info': [
            {'hash': _hash, 'cover': _art},
            if (step >= 5) {'hash': _other, 'cover': _otherArt},
          ],
        });
      };
      Future<String?> refresh() async =>
          (await f.gateway.playlists()).items.single.coverUrl;
      expect(await refresh(), isNull);
      expect(await refresh(), _art);
      f.rows.single['count'] = 2;
      expect(await refresh(), _art);
      expect(await refresh(), _art);
      expect(await refresh(), _otherArt);
      expect(step, 5);
    },
  );

  test('a cover probe cannot use up the normal session retry', () async {
    f.rows.add({...kg.playlist(4), 'count': 1});
    f.respond = (uri, body) {
      if (uri.path == '/v5/login_by_token') {
        return kg.ok({'userid': 7, 'token': 'rotated'});
      }
      if (uri.path != _files) return null;
      if (body['token'] != 'rotated') {
        return {'status': 401, 'body': 'request rejected'};
      }
      return kg.ok({
        'info': [
          {'hash': _hash, 'cover': _art},
        ],
      });
    };
    expect((await f.gateway.playlists()).items.single.coverUrl, isNull);
    expect(f.requests, ['/v7/get_all_list', _files]);
    expect(
      (await f.gateway.playlistSongs(list(4))).items.single.coverUrl,
      _art,
    );
    expect(f.requests.skip(2), [_files, '/v5/login_by_token', _files]);
  });

  test('an add without local artwork gets the first available read', () async {
    f.rows.addAll([
      for (var id = 3; id <= 7; id++)
        {...kg.playlist(id), 'count': id == 3 ? 0 : 1},
    ]);
    final reads = <int>[];
    f.respond = (uri, body) {
      if (uri.path == _add) return _added(3, _hash);
      if (uri.path != _files) return null;
      reads.add(body['listid']);
      return kg.ok({
        'info': [
          {'hash': _hash, 'cover': _art},
        ],
      });
    };
    await f.gateway.addToPlaylist(list(3), [
      f.gateway.id(MusicEntityKind.song, _hash),
    ]);
    f.rows.first['count'] = 1;
    expect((await f.gateway.playlists()).items.last.coverUrl, _art);
    expect(reads, [3, 7]);
    expect(f.requests.where((path) => path == _add), hasLength(1));
  });

  test(
    'duplicate read-back takes the actual first song, never the requested one',
    () async {
      f.rows.add({...kg.playlist(4), 'count': 2});
      f.respond = (uri, body) {
        if (uri.path == _add) return kg.ok({'listid': 4, 'info': []});
        if (uri.path == _files) {
          return kg.ok({
            'info': [
              {'hash': _hash, 'fileid': 21, 'cover': _art},
              {'hash': _other, 'fileid': 22, 'cover': _otherArt},
            ],
          });
        }
        return null;
      };
      await f.gateway.addToPlaylist(list(4), [
        f.gateway.id(MusicEntityKind.song, _hash),
      ]);
      expect((await f.gateway.playlists()).items.single.coverUrl, _otherArt);
      expect(f.requests.where((p) => p == _add), hasLength(1));
      expect(f.requests.where((p) => p == _files), hasLength(1));
    },
  );

  test('100-song boundary and open detail use the same first page', () async {
    f.rows.add({...kg.playlist(4), 'count': 100, 'list_ver': 9});
    f.respond = (uri, body) {
      if (uri.path == '/v2/get_res_privilege/lite') {
        return kg.ok([
          {'hash': _other, 'name': 'New', 'cover': _otherArt},
        ]);
      }
      if (uri.path == _add) return _added(4, _other);
      if (uri.path != _files) return null;
      return kg.ok({
        'info': [
          if (body['page'] == 1)
            for (var i = 0; i < 100; i++)
              {'hash': _hash, 'cover': i == 99 ? _art : _otherArt}
          else
            {'hash': _other, 'cover': _otherArt},
        ],
      });
    };
    await f.gateway.addToPlaylist(list(4), [
      f.gateway.id(MusicEntityKind.song, _other),
    ]);
    f.rows.single['count'] = 101;
    expect((await f.gateway.playlists()).items.single.coverUrl, _art);
    expect((await f.gateway.playlistSongs(list(4))).items.first.coverUrl, _art);
    await f.gateway.playlistSongs(list(4), offset: 100);
    expect((await f.gateway.playlists()).items.single.coverUrl, _art);
    expect(f.requests.where((p) => p == _files), hasLength(3));
  });

  test(
    'budget rotates across lists, browsing page one seeds the next refresh',
    () async {
      f.rows.addAll([
        for (var id = 3; id <= 7; id++)
          {...kg.playlist(id), 'count': 1, 'update_time': 10},
      ]);
      final reads = <int>[];
      f.respond = (uri, body) {
        if (uri.path != _files) return null;
        reads.add(body['listid']);
        return kg.ok({
          'info': [
            {'hash': _hash, 'cover': _art},
          ],
        });
      };
      await f.gateway.playlists(limit: 2);
      await f.gateway.playlists(limit: 3, offset: 2);
      expect(reads, [7, 6]);
      await f.gateway.playlistSongs(list(3));
      final lists = (await f.gateway.playlists()).items;
      expect(reads, [7, 6, 3, 5, 4]);
      expect(lists.every((p) => p.coverUrl == _art), isTrue);
      await f.gateway.playlists();
      expect(reads, hasLength(5));
    },
  );

  test(
    'reusing a list ID after account switch does not carry over artwork',
    () async {
      f.rows.add({...kg.playlist(4), 'count': 1, 'list_ver': 5});
      f.respond = (uri, body) {
        if (uri.path.endsWith('/login_by_verifycode')) {
          return kg.ok({'userid': 8, 'token': 'account-8'});
        }
        if (uri.path == '/v7/get_all_list') {
          return kg.ok({
            'userid': body['userid'],
            'list_count': 1,
            'info': f.rows,
          });
        }
        if (uri.path == _files && body['token'] == 'fixture-token') {
          return kg.ok({
            'info': [
              {'hash': _hash, 'cover': _art},
            ],
          });
        }
        return null;
      };
      expect((await f.gateway.playlists()).items.single.coverUrl, _art);
      await f.gateway.loginWithCaptcha('13000000000', '123456');
      expect((await f.gateway.playlists()).items.single.coverUrl, isNull);
      expect(f.requests.where((p) => p == _files), hasLength(2));
    },
  );
}
