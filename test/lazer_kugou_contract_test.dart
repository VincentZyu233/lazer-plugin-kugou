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

  test('default pinned, own reversed globally, subscriptions stable across page 100', () async {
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
  });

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
}
