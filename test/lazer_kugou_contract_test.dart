// Copy this test into Lazer's test/ and set KUGOU_PLUGIN to the plugin root.
// Runs the actual gateway and sandbox. Only synthetic data reaches the fixture.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lazer_nextgen/gateway/gateway.dart';
import 'package:lazer_nextgen/plugins/lua_plugin_runtime.dart';
import 'package:lazer_nextgen/plugins/plugin_manifest.dart';

typedef Json = Map<String, dynamic>;

Json ok(Object data) => {'status': 1, 'data': data};
Json playlist(int id, {int type = 0, int special = 0}) => {
  'listid': id,
  'name': 'List $id',
  'list_create_gid': 'gid-$id',
  'type': type,
  'is_def': special,
  'list_create_username': 'Tester',
};

class Fixture {
  final rows = <Json>[];
  final requests = <String>[];
  Json? Function(Uri, Json)? respond;
  late Directory dir;
  late LuaMusicGateway gateway;
  late LuaPluginRuntime runtime;
  late PluginManifest manifest;

  Future<Json> http(Json request) async {
    final url = Uri.parse(request['url']);
    requests.add(url.path);
    final payload = request['body'] as String? ?? '{}';
    final body = payload.startsWith('{')
        ? jsonDecode(payload) as Json
        : <String, dynamic>{};
    final custom = respond?.call(url, body);
    if (custom != null && custom.containsKey('body')) return custom;
    final size = body['pagesize'] ?? 100;
    final result =
        custom ??
        switch (url.path) {
          '/v7/get_all_list' => ok({
            'userid': 7,
            'list_count': rows.length,
            'info': rows
                .skip((body['page'] - 1) * size as int)
                .take(size)
                .toList(),
          }),
          '/v4/get_list_all_file' => ok({'info': <Json>[]}),
          _ => {'status': 0, 'error_code': 50001},
        };
    return {'status': 200, 'body': jsonEncode(result)};
  }

  Future<void> start() async {
    final root = Platform.environment['KUGOU_PLUGIN']!;
    dir = await Directory.systemTemp.createTemp('kg-fixture-');
    addTearDown(() async {
      await dir.delete(recursive: true);
    });
    await File('${dir.path}/storage.json').writeAsString(
      jsonEncode({
        'kg_session': jsonEncode({
          'userId': '7',
          'userName': 'Tester',
          'token': 'fixture-token',
        }),
      }),
    );
    manifest = PluginManifest.decode(
      File('$root/manifest.json').readAsStringSync(),
    );
    runtime = LuaPluginRuntime(
      manifest: manifest,
      dataDirectory: dir.path,
      httpHandler: http,
      networkGranted: true,
      sources: {
        'main.lua': File('$root/main.lua').readAsStringSync(),
        for (final f in Directory('$root/kgm').listSync().whereType<File>())
          if (f.path.endsWith('.lua'))
            'kgm/${f.uri.pathSegments.last}': f.readAsStringSync(),
      },
    );
    addTearDown(runtime.close);
    await runtime.start();
    final describe = await runtime.invoke('describe', {});
    final declared = (describe as Map)['providers'][0]['capabilities'] as List;
    gateway = LuaMusicGateway(
      runtime: runtime,
      provider: const MusicProvider(id: 'kugou', name: 'Kugou'),
      connectionId: 'test',
      declaredCapabilities: MusicCapability.parseAll(declared),
    );
  }
}

void main() {
  late Fixture f;
  setUp(() async {
    f = Fixture();
    await f.start();
  });

  test(
    'default pinned, own reversed globally, subscriptions stable across page 100',
    () async {
      f.rows.addAll([
        playlist(1, special: 1),
        playlist(2, special: 2),
        for (int i = 3; i <= 103; i++) playlist(i),
        playlist(104, type: 1),
        playlist(105, type: 1),
      ]);
      final first = await f.gateway.playlists(limit: 100);
      final tail = await f.gateway.playlists(limit: 100, offset: 100);
      expect(first.hasMore, isTrue);
      expect(tail.hasMore, isFalse);
      expect([...first.items, ...tail.items].map((p) => p.id.value), [
        '1',
        for (int i = 103; i >= 3; i--) '$i',
        '104',
        '105',
      ]);
      expect(tail.items.last.writable, isFalse);
      expect(f.requests, ['/v7/get_all_list', '/v7/get_all_list']);
      expect((await f.gateway.playlist(first.items[1].id)).name, 'List 103');
    },
  );

  test(
    'empty list, no special rows, custom offsets and first page reload',
    () async {
      expect((await f.gateway.playlists()).items, isEmpty);
      f.rows.addAll([playlist(3), playlist(4), playlist(5)]);
      expect((await f.gateway.playlists(limit: 2)).items.first.id.value, '5');
      expect(
        (await f.gateway.playlists(
          limit: 2,
          offset: 1,
        )).items.map((p) => p.id.value),
        ['4', '3'],
      );
    },
  );

  const hash = '0123456789abcdef0123456789abcdef';
  MusicId song() => f.gateway.id(MusicEntityKind.song, hash);
  MusicId list(String id) => f.gateway.id(MusicEntityKind.playlist, id);
  final rejected = throwsA(isA<MusicGatewayException>());

  test(
    'editPlaylists: private create then immediate add before list propagation',
    () async {
      expect(f.gateway.supports(MusicCapability.editPlaylists), isTrue);
      expect(
        jsonDecode(
          File(
            '${Platform.environment['KUGOU_PLUGIN']}/manifest.json',
          ).readAsStringSync(),
        )['capabilities'],
        contains('editPlaylists'),
      );
      final writes = <Json>[];
      f.respond = (uri, body) {
        if (uri.path.endsWith('/add_list')) {
          writes.add(body);
          return ok({
            'info': {
              'listid': 31,
              'list_create_userid': 7,
              'global_collection_id': 'collection_3_7_31_0',
              'is_pri': 1,
              'type': 0,
              'status': 1,
            },
          });
        }
        if (uri.path.endsWith('/add_song')) {
          writes.add(body);
          return ok({
            'listid': 31,
            'info': [
              {'hash': hash, 'fileid': 9},
            ],
          });
        }
        return null;
      };
      final created = await f.gateway.createPlaylist('春天 & 夏天');
      expect(created.writable, isTrue);
      expect(created.isPublic, isFalse);
      expect(created.id.value, '31');
      await f.gateway.addToPlaylist(created.id, [song(), song()]);
      expect(writes.length, 2);
      expect(writes.first['is_pri'], 1);
      expect(writes.first['name'], '春天 & 夏天');
      expect(writes.last['listid'], '31');
      expect(writes.last['data'], hasLength(1));
      expect(writes.last['data'][0]['hash'], hash.toUpperCase());
    },
  );

  test(
    'creation waits for a delayed new ID without resending the write',
    () async {
      var reads = 0;
      f.respond = (uri, body) {
        if (uri.path.endsWith('add_list')) return ok({});
        if (uri.path.endsWith('get_all_list') && ++reads == 3) {
          f.rows.add({...playlist(12), 'name': 'Delayed', 'is_pri': 1});
        }
        return null;
      };
      final created = await f.gateway.createPlaylist('Delayed');
      expect(created.id.value, '12');
      expect(created.isPublic, isFalse);
      expect(
        f.requests.where((path) => path.endsWith('add_list')),
        hasLength(1),
      );
    },
  );

  test(
    'public create finds only a newly added ID, rejects ambiguous matches',
    () async {
      f.rows.add({...playlist(5), 'name': 'My list'});
      final writes = <Json>[];
      f.respond = (uri, body) {
        if (!uri.path.endsWith('/add_list')) return null;
        writes.add(body);
        f.rows.add({...playlist(10 + writes.length), 'name': 'My list'});
        if (writes.length == 2) {
          f.rows.add({...playlist(20), 'name': 'My list'});
        }
        return ok({'global_collection_id': '998877'});
      };
      final created = await f.gateway.createPlaylist('My list', isPublic: true);
      expect(created.id.value, '11');
      expect(writes.first['is_pri'], 0);
      await expectLater(
        f.gateway.createPlaylist('My list', isPublic: true),
        rejected,
      );
      expect(writes.length, 2);
    },
  );

  test(
    'refuses subscriptions, mismatched owners and incomplete or failed writes',
    () async {
      f.rows.addAll([
        playlist(6, type: 1),
        {...playlist(7), 'list_create_userid': 99},
        playlist(8),
        {...playlist(10), 'is_mine': false},
        {...playlist(11), 'list_create_gid': ''},
      ]);
      for (final id in ['2', '6', '7', '9', '10', '11', 'invalid']) {
        await expectLater(
          f.gateway.addToPlaylist(list(id), [song()]),
          rejected,
        );
      }
      expect(f.requests.where((p) => p.endsWith('/add_song')), isEmpty);
      final responses = [
        {'status': 0, 'error_code': 30227},
        ok({
          'listid': 9,
          'info': [
            {'hash': hash, 'fileid': 1},
          ],
        }),
        ok({'listid': 8, 'info': []}),
      ];
      f.respond = (uri, body) =>
          uri.path.endsWith('/add_song') ? responses.removeAt(0) : null;
      for (var i = 0; i < 3; i++) {
        await expectLater(
          f.gateway.addToPlaylist(list('8'), [song()]),
          rejected,
        );
      }
      expect(f.requests.where((p) => p.endsWith('/add_song')), hasLength(3));
      f.respond = (uri, body) => {'status': 0, 'errcode': 40011};
      await expectLater(f.gateway.setFavorite(song(), true), rejected);
    },
  );

  test(
    'reuses metadata and keeps favorite file IDs separate from other lists',
    () async {
      f.rows.add(playlist(8));
      final writes = <Json>[];
      f.respond = (uri, body) {
        if (uri.path.endsWith('/get_list_all_file')) {
          return ok({
            'info': [
              {
                'hash': hash,
                'fileid': 72,
                'name': 'Tester - Sky',
                'album_id': '32',
                'album_audio_id': 87654,
              },
            ],
          });
        }
        if (uri.path.endsWith('/add_song')) {
          writes.add(body);
          return ok({
            'listid': 8,
            'info': [
              {'hash': hash, 'fileid': 81},
            ],
          });
        }
        if (uri.path.endsWith('/delete_songs')) {
          writes.add(body);
          return ok({});
        }
        return null;
      };
      final favorite = (await f.gateway.favorites()).items.single;
      await f.gateway.addToPlaylist(list('8'), [favorite.id]);
      await f.gateway.setFavorite(favorite.id, false);
      expect(writes.first['data'][0]['name'], 'Tester - Sky');
      expect(writes.first['data'][0]['album_id'], 32);
      expect(writes.first['data'][0]['mixsongid'], 87654);
      expect(writes.last['data'][0]['fileid'], 72);
    },
  );

  test(
    'cold hash lookup and duplicate read-back, without replaying a write',
    () async {
      f.rows.add(playlist(10));
      final writes = <Json>[];
      f.respond = (uri, body) {
        if (uri.path.endsWith('/lite')) {
          return ok([
            {'hash': hash, 'name': 'Sky', 'album_id': '33'},
          ]);
        }
        if (uri.path.endsWith('/add_song')) {
          writes.add(body);
          return ok({'listid': 10, 'info': []});
        }
        if (uri.path.endsWith('/get_list_all_file')) {
          return ok({
            'info': [
              {'fileid': 19, 'hash': hash},
            ],
          });
        }
        return null;
      };
      await f.gateway.addToPlaylist(list('10'), [song()]);
      expect(writes.single['data'][0]['name'], 'Sky');
      expect(writes.single['data'][0]['album_id'], 33);
    },
  );
}
