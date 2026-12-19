// Run in Lazer 2.1.300 with the synthetic HTTP fixture, never a real account.
import 'package:flutter_test/flutter_test.dart';
import 'package:lazer_nextgen/gateway/gateway.dart';

import 'lazer_kugou_contract_test.dart' as kg;

const _files = '/v4/get_list_all_file';
const _add = '/cloudlist.service/v6/add_song';

String _hash(int i) => i.toRadixString(16).padLeft(32, '0');
kg.Json _row(int i) => {'name': 'Track $i', 'hash': _hash(i), 'fileid': i};

void main() {
  late kg.Fixture f;
  setUp(() async {
    f = kg.Fixture();
    await f.start();
  });

  MusicId list(int id) => f.gateway.id(MusicEntityKind.playlist, '$id');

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
