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
      if (uri.path == _add)
        return _added(body['listid'], body['data'][0]['hash']);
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
}
