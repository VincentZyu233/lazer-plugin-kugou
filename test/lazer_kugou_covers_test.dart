// Run with the Lazer 2.1.300 gateway, using only the fixture's synthetic data.
import 'package:flutter_test/flutter_test.dart';
import 'package:lazer_nextgen/gateway/gateway.dart';

import 'lazer_kugou_contract_test.dart' as kg;

const _hash = '0123456789abcdef0123456789abcdef';
const _other = 'abcdef0123456789abcdef0123456789';
const _art = 'https://img.kugou.com/400/song.jpg';
const _otherArt = 'https://img.kugou.com/400/other.jpg';
const _files = '/v4/get_list_all_file';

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
}
