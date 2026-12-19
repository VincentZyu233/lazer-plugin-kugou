// Copy this test into Lazer's test/ and set KUGOU_PLUGIN to the plugin root.
// Runs the actual gateway and sandbox. Only synthetic data reaches the fixture.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:crypto/crypto.dart';
import 'package:lazer_nextgen/cache/disk_cache.dart';
import 'package:lazer_nextgen/data/catalog.dart';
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

  Json get storage =>
      jsonDecode(File('${dir.path}/storage.json').readAsStringSync());
  Json get session => jsonDecode(storage['kg_session']);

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
    await openRuntime();
  }

  Future<void> openRuntime() async {
    final root = Platform.environment['KUGOU_PLUGIN']!;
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
    addTearDown(runtime.shutdown);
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

  test('a subscribed liked list cannot take over the account heart', () async {
    f.rows.addAll([
      {...playlist(2)..remove('is_def'), 'name': '我喜欢'},
      {...playlist(3, type: 1, special: 2), 'list_create_userid': 8},
    ]);
    final other = (await f.gateway.playlists()).items.single;
    expect(other.id.value, '3');
    expect(other.isFavorites, isFalse);
    expect(other.writable, isFalse);
    final reads = <int>[];
    f.respond = (uri, body) {
      if (uri.path.endsWith('/get_list_all_file')) reads.add(body['listid']);
      return null;
    };
    await f.gateway.favorites();
    expect(reads, [2]);
  });

  test('new playlist read-back can lag the one successful write', () async {
    var reads = 0;
    f.respond = (u, b) {
      if (u.path.endsWith('/add_list'))
        return ok({
          'info': {'listid': 19, 'type': 0},
        });
      if (u.path.endsWith('/add_song')) return ok({'listid': 19, 'info': []});
      if (u.path.endsWith('/get_list_all_file') && ++reads == 2) {
        return ok({
          'listid': 19,
          'info': [
            {'fileid': 5, 'hash': hash},
          ],
        });
      }
      return null;
    };
    final pl = await f.gateway.createPlaylist('New');
    await f.gateway.addToPlaylist(pl.id, [song()]);
    expect(reads, 2);
    expect(f.requests.where((s) => s.endsWith('/add_list')), hasLength(1));
    expect(f.requests.where((s) => s.endsWith('/add_song')), hasLength(1));
  });

  for (final response in [
    {'status': 0, 'error_code': 0, 'errcode': 401},
    {'status': 0, 'error_msg': '', 'errmsg': 'Token 已失效'},
    {'status': 0, 'msg': '登录态已过期'},
    {'status': 401, 'error_code': 0},
  ]) {
    test('renew on explicit cloud rejection $response', () async {
      f.rows.add(playlist(3));
      f.respond = (u, b) {
        if (u.path.endsWith('login_by_token'))
          return ok({'userid': 7, 'token': 'new-session'});
        if (b['token'] == 'fixture-token') return response;
        return null;
      };
      expect((await f.gateway.playlists()).items.single.id.value, '3');
      expect(f.requests, [
        '/v7/get_all_list',
        '/v5/login_by_token',
        '/v7/get_all_list',
      ]);
    });
  }

  test(
    'uninitialized libraries stay distinct from expired credentials',
    () async {
      f.respond = (u, b) => {
        'status': 0,
        'error_code': 0,
        'errcode': 30227,
        'msg': '请重新登录',
      };
      await expectLater(
        f.gateway.playlists(),
        throwsA(
          isA<MusicGatewayException>().having((e) => e.code, 'code', 30227),
        ),
      );
      expect(f.requests, ['/v7/get_all_list']);
      expect(f.session['token'], 'fixture-token');
    },
  );

  test('picker and write use the same ownership rules after refresh', () async {
    f.rows.addAll([
      {...playlist(1, special: 1), 'name': '默认收藏'},
      {...playlist(2, special: 2), 'name': '我喜欢'},
      {...playlist(3), 'name': 'test', 'is_mine': 0, 'list_create_userid': 7},
      {...playlist(9, type: 1), 'name': 'Read only', 'list_create_userid': 7},
    ]);
    final writes = <String>[];
    f.respond = (uri, body) {
      if (uri.path.endsWith('/add_list')) {
        f.rows.add({
          ...playlist(4),
          'name': 'gao kan',
          'is_mine': false,
          'global_collection_id': 'gid-4',
          'source': 1,
        });
        return ok({
          'userid': 7,
          'info': {'type': 0, 'listid': 4, 'list_create_gid': 'gid-4'},
        });
      }
      if (uri.path.endsWith('/add_song')) {
        writes.add(body['listid']);
        return ok({
          'listid': body['listid'],
          'info': [
            {'hash': hash, 'fileid': 12},
          ],
        });
      }
      return null;
    };
    await f.gateway.checkSession();
    final catalog = Catalog(
      gateway: f.gateway,
      cache: DiskCache(directory: () async => f.dir),
    );
    final created = await f.gateway.createPlaylist('gao kan');
    final c = await catalog.platformCollections(f.gateway);
    expect(c.created.map((v) => v.name), ['默认收藏', 'gao kan', 'test']);
    expect(c.subscribed.map((v) => v.name), ['Read only']);
    expect(c.liked, isNotNull);
    await f.gateway.addToPlaylist(created.id, [song()]);
    await f.gateway.addToPlaylist(list('3'), [song()]);
    await f.runtime.shutdown();
    await f.openRuntime();
    expect(
      (await f.gateway.playlists()).items
          .where((e) => e.writable)
          .map((e) => e.id.value),
      ['1', '4', '3'],
    );
    await expectLater(f.gateway.addToPlaylist(list('9'), [song()]), rejected);
    expect(writes, ['4', '3']);
  });

  test(
    'fresh ID bridges incomplete rows but never overrides an explicit conflict',
    () async {
      final partial = {
        'listid': 12,
        'name': 'new',
        'list_create_gid': '',
        'is_mine': 0,
      };
      f.respond = (uri, body) {
        if (uri.path.endsWith('/add_list')) {
          f.rows.add(partial);
          return ok({
            'info': {'listid': 12, 'list_create_gid': 'new-gid'},
          });
        }
        if (uri.path.endsWith('/add_song')) {
          return ok({
            'listid': 12,
            'info': [
              {'hash': hash, 'fileid': 15},
            ],
          });
        }
        return null;
      };
      final created = await f.gateway.createPlaylist('new');
      expect((await f.gateway.playlists()).items.single.writable, isTrue);
      await f.gateway.addToPlaylist(created.id, [song()]);
      for (final conflict in [
        {'list_create_userid': 8},
        {'type': 1},
        {'source': 2},
        {'is_def': 2},
        {'global_collection_id': 'other-gid'},
      ]) {
        f.rows[0] = {...partial, ...conflict};
        await expectLater(
          f.gateway.addToPlaylist(created.id, [song()]),
          rejected,
        );
      }
      expect(f.requests.where((s) => s.endsWith('/add_song')), hasLength(1));
    },
  );

  test(
    'missing type and global-only rows need supporting ownership metadata',
    () async {
      f.rows.addAll([
        {...playlist(3)..remove('type'), 'list_create_userid': '7'},
        {
          ...playlist(4),
          'list_create_gid': '',
          'global_collection_id': 'gid-4',
          'source': 1,
          'list_create_userid': 7,
        },
        {...playlist(5), 'is_mine': false, 'suid': 7},
        {...playlist(6), 'type': 'invalid', 'list_create_userid': 7},
        {
          ...playlist(7),
          'type': '0',
          'list_create_userid': 7,
          'is_mine': false,
        },
      ]);
      final lists = (await f.gateway.playlists()).items;
      expect(lists.where((p) => p.writable).map((p) => p.id.value), [
        '7',
        '4',
        '3',
      ]);
      expect(lists.where((p) => !p.writable).map((p) => p.id.value), [
        '5',
        '6',
      ]);
    },
  );

  test(
    'is_def chooses the actual liked ID and keeps default collection separate',
    () async {
      f.rows.addAll([playlist(2, special: 1), playlist(15, special: 2)]);
      final reads = <int>[], writes = <String>[];
      f.respond = (uri, body) {
        if (uri.path.endsWith('/get_list_all_file')) {
          reads.add(body['listid']);
          return ok({
            'info': [
              {'hash': hash, 'fileid': 33, 'name': 'Track'},
            ],
          });
        }
        if (uri.path.endsWith('/add_song')) {
          writes.add(body['listid']);
          return ok({
            'listid': body['listid'],
            'info': [
              {'hash': hash, 'fileid': 44},
            ],
          });
        }
        if (uri.path.endsWith('/delete_songs')) {
          writes.add(body['listid']);
          return ok({});
        }
        return null;
      };
      final defaults = (await f.gateway.playlists()).items.single;
      expect(defaults.id.value, '2');
      expect(defaults.isFavorites, isFalse);
      expect(defaults.writable, isTrue);
      await f.gateway.favorites();
      await f.gateway.addToPlaylist(defaults.id, [song()]);
      await f.gateway.setFavorite(song(), true);
      await f.gateway.setFavorite(song(), false);
      await expectLater(
        f.gateway.addToPlaylist(list('15'), [song()]),
        rejected,
      );
      expect(reads, [15]);
      expect(writes, ['2', '15', '15']);
      f.rows.removeLast();
      await f.gateway.playlists();
      expect((await f.gateway.favorites()).items, isEmpty);
      await expectLater(f.gateway.setFavorite(song(), true), rejected);
      expect(writes, hasLength(3));
    },
  );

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

  test(
    '401 renews once, saves the new token and t1, and rebuilds both query and body',
    () async {
      final tokens = <String?>[];
      f.rows.add(playlist(8));
      f.respond = (uri, body) {
        if (uri.path == '/v5/login_by_token') {
          return ok({'userid': 7, 'token': 'rotated', 't1': 'next'});
        }
        tokens.addAll([uri.queryParameters['token'], body['token']]);
        if (tokens.length == 2) {
          return {'status': 401, 'body': 'request rejected'};
        }
        return null;
      };
      expect((await f.gateway.playlists()).items.single.id.value, '8');
      expect(f.requests, [
        '/v7/get_all_list',
        '/v5/login_by_token',
        '/v7/get_all_list',
      ]);
      expect(tokens, ['fixture-token', 'fixture-token', 'rotated', 'rotated']);
      expect(f.session['token'], 'rotated');
      expect(f.session['t1'], 'next');
      expect(
        f.storage['debug_logs'].toString(),
        isNot(contains('fixture-token')),
      );
    },
  );

  test(
    'QR initializes plugin identity before refresh, SMS retains its own t1',
    () async {
      final submitted = <Json>[];
      f.respond = (uri, body) {
        switch (uri.path) {
          case '/v2/get_userinfo_qrcode':
            return ok({'status': 4, 'userid': 7, 'token': 'qr-token'});
          case '/risk/v2/r_register_dev':
            return ok({'dfid': 'fixture-device'});
          case '/v5/login_by_token':
            submitted.add(body);
            return ok({'userid': '7', 'token': 'renewed', 't1': 'new-t1'});
          case '/v7/login_by_verifycode':
            return ok({'userid': 7, 'token': 'sms-token', 't1': 'sms-t1'});
        }
        return null;
      };
      expect(await f.gateway.qrCheck('fixture'), 803);
      expect(f.requests, [
        '/v2/get_userinfo_qrcode',
        '/risk/v2/r_register_dev',
        '/v5/login_by_token',
      ]);
      expect(f.session['token'], 'renewed');
      expect(f.session['dfid'], 'fixture-device');
      expect(
        f.session['mid'],
        BigInt.parse(
          md5.convert(utf8.encode('fixture-device')).toString(),
          radix: 16,
        ).toString(),
      );
      expect(submitted.single['pk'], hasLength(256));
      expect(submitted.single['t1'], isNotEmpty);
      expect(submitted.single['p3'], isNotEmpty);
      expect(
        await f.gateway.loginWithCaptcha('13000000000', '123456'),
        isNotNull,
      );
      expect(f.session['t1'], 'sms-t1');
    },
  );

  test(
    'QR keeps initial token if registration and refresh are unavailable',
    () async {
      f.respond = (uri, body) {
        if (uri.path.endsWith('qrcode')) {
          return ok({'status': 4, 'userid': '7', 'token': 'initial'});
        }
        return {'status': 503, 'body': 'offline'};
      };
      expect(await f.gateway.qrCheck('fixture'), 803);
      expect(f.session['token'], 'initial');
      expect(await f.gateway.checkSession(), isNotNull);
      await expectLater(f.gateway.playlists(), rejected);
      expect(f.storage['debug_logs'].toString(), isNot(contains('initial')));
    },
  );

  test(
    'rejects a different account during refresh, no retry loop or forced logout',
    () async {
      f.respond = (uri, body) => uri.path.endsWith('login_by_token')
          ? ok({'userid': 77, 'token': 'different'})
          : {'status': 0, 'error_code': 10001, 'error_msg': 'token已过期'};
      await expectLater(f.gateway.playlists(), rejected);
      await expectLater(f.gateway.favorites(), rejected);
      expect(
        f.requests.where((p) => p.endsWith('login_by_token')),
        hasLength(1),
      );
      expect(f.session['userId'], '7');
      expect(f.session['token'], 'fixture-token');
    },
  );

  test(
    'never replaces a valid Lazer snapshot with an error or partial page',
    () async {
      f.rows.add(playlist(9));
      await f.gateway.checkSession();
      final cache = DiskCache(directory: () async => f.dir);
      final catalog = Catalog(gateway: f.gateway, cache: cache);
      Future<List<String>> sync() async {
        await catalog.invalidateCollections(7);
        return (await catalog.platformCollections(
          f.gateway,
        )).created.map((v) => v.name).toList();
      }

      expect(await sync(), ['List 9']);
      for (final bad in [
        {'status': 0, 'error_code': 30227},
        {'status': 503, 'body': 'unavailable'},
        {'status': 200, 'body': 'bad-json'},
        {
          'status': 1,
          'error_code': 0,
          'errcode': 30227,
          'data': {'info': []},
        },
        ok({}),
        ok({'userid': 7, 'info': []}),
        ok({
          'info': {'unexpected': true},
        }),
        ok({
          'info': [playlist(10)],
          'list_count': 2,
        }),
        ok({'info': [], 'list_count': 42}),
        ok({'userid': 88, 'info': []}),
      ]) {
        f.respond = (u, b) => bad;
        expect(await sync(), ['List 9']);
      }
      f.respond = (u, b) => throw const SocketException('test offline');
      expect(await sync(), ['List 9']);
      f.rows.clear();
      f.respond = (u, b) => u.path == '/v4/get_list_all_file'
          ? {'status': 503, 'body': ''}
          : null;
      expect(await sync(), ['List 9']);
      f.respond = null;
      expect(await sync(), isEmpty);
      expect(f.requests, isNot(contains('/v5/login_by_token')));
    },
  );

  test(
    'a 401 write is never replayed, and an empty private playlist stays empty',
    () async {
      f.rows.add(playlist(8));
      final created = (await f.gateway.playlists()).items.single;
      expect((await f.gateway.playlistSongs(created.id)).items, isEmpty);
      expect(f.requests.last, '/v4/get_list_all_file');
      f.respond = (uri, body) => uri.path.endsWith('add_song')
          ? {'status': 401, 'body': 'unauthorized'}
          : null;
      await expectLater(
        f.gateway.addToPlaylist(created.id, [song()]),
        rejected,
      );
      expect(f.requests.where((p) => p.endsWith('add_song')), hasLength(1));
      expect(f.requests, isNot(contains('/v5/login_by_token')));
    },
  );

  test(
    'an expired session can only retry a read once even when the new token is rejected',
    () async {
      f.respond = (uri, body) => uri.path.endsWith('login_by_token')
          ? ok({'userid': 7, 'token': 'replacement'})
          : {'status': 401, 'body': 'not authorized'};
      await expectLater(f.gateway.playlists(), rejected);
      expect(f.requests, [
        '/v7/get_all_list',
        '/v5/login_by_token',
        '/v7/get_all_list',
      ]);
      await f.gateway.logout();
      expect(await f.gateway.checkSession(), isNull);
      await expectLater(f.gateway.playlists(offset: 100), rejected);
      expect(f.requests, hasLength(3));
    },
  );

  test(
    'a failed follow-up page cannot become a successful partial result',
    () async {
      f.rows.addAll([for (int i = 3; i <= 104; i++) playlist(i)]);
      f.respond = (uri, body) =>
          body['page'] == 2 ? {'status': 503, 'body': 'unavailable'} : null;
      await expectLater(f.gateway.playlists(), rejected);
      f.respond = null;
      expect(
        (await f.gateway.playlists(limit: 100)).items.first.name,
        'List 104',
      );
      expect(
        (await f.gateway.playlists(limit: 100, offset: 100)).items,
        hasLength(2),
      );
    },
  );

  test(
    'a refreshed session survives a VM restart and a subsequent outage',
    () async {
      f.rows.add(playlist(9));
      f.respond = (uri, body) {
        if (uri.path.endsWith('login_by_token')) {
          return ok({'userid': '7', 'token': 'new-token', 't1': 'stored'});
        }
        if (body['token'] == 'fixture-token') {
          return {'status': 0, 'error_msg': '登录已过期'};
        }
        return null;
      };
      expect((await f.gateway.playlists()).items.single.name, 'List 9');
      await f.runtime.shutdown();
      await f.openRuntime();
      final tokens = <String?>[];
      f.respond = (uri, body) {
        tokens.add(body['token']);
        return {'status': 503, 'body': 'offline'};
      };
      expect((await f.gateway.checkSession())?.id.value, '7');
      await expectLater(f.gateway.playlists(), rejected);
      expect(tokens, ['new-token', 'new-token']);
      expect(f.session['t1'], 'stored');
      f.respond = null;
      expect((await f.gateway.playlists()).items.single.name, 'List 9');
    },
  );

  test(
    'switching accounts invalidates pending lists and favorite file IDs',
    () async {
      var uid = 7;
      f.respond = (uri, body) {
        switch (uri.path) {
          case '/v7/get_all_list':
            return ok({'userid': uid, 'list_count': 0, 'info': []});
          case '/v4/get_list_all_file':
            return ok({
              'info': [
                if (uid == 7) {'hash': hash, 'fileid': 1, 'name': 'Song'},
              ],
            });
          case '/cloudlist.service/v5/add_list':
            return ok({'listid': 55});
          case '/v7/login_by_verifycode':
            uid = 8;
            return ok({'userid': uid, 'token': 'second'});
        }
        return null;
      };
      await f.gateway.favorites();
      final saved = await f.gateway.createPlaylist('A');
      expect(
        (await f.gateway.loginWithCaptcha('13000000000', '123456'))?.id.value,
        '8',
      );
      await expectLater(f.gateway.addToPlaylist(saved.id, [song()]), rejected);
      await expectLater(f.gateway.setFavorite(song(), false), rejected);
      expect(
        f.requests.where(
          (p) => p.endsWith('/add_song') || p.endsWith('/delete_songs'),
        ),
        isEmpty,
      );
    },
  );
}
