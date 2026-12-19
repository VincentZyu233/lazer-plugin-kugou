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

  MusicId song(int id) => f.gateway.id(MusicEntityKind.song, _hash(id));
  final rejected = throwsA(isA<MusicGatewayException>());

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
        return kg.ok({'listid': 42, 'info': [_row(4)]});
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
