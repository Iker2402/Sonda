import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sonda/services/updates.dart';

void main() {
  setUp(() => HttpOverrides.global = null);

  test('versions compare by number', () {
    expect(Updates.isNewer('1.21.0', '1.20.0'), isTrue);
    expect(Updates.isNewer('v1.10.0', '1.9.3'), isTrue);
    expect(Updates.isNewer('1.20.0', '1.20.0'), isFalse);
    expect(Updates.isNewer('1.19.9', '1.20.0'), isFalse);
    expect(Updates.isNewer('2.0.0', '1.99.99'), isTrue);
  });

  test('the update window shows the news, not the downloads', () {
    expect(
      Updates.notesFrom('Novedades:\n- Una\n\nDescargas directas:\n- apk'),
      'Novedades:\n- Una',
    );
    expect(Updates.notesFrom('Descargas directas:\n- apk'), '');
  });

  test('finds the newer release and downloads its file with the key', () async {
    final payload = List<int>.generate(70000, (i) => i % 251);
    final seen = <String, String?>{};
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final base = 'http://127.0.0.1:${server.port}';
    server.listen((req) async {
      final res = req.response;
      seen[req.uri.path] = req.headers.value('authorization');
      if (req.uri.path == '/repos/Iker2402/Sonda/releases/latest') {
        if (req.headers.value('authorization') != 'Bearer buena') {
          res.statusCode = 401;
        } else {
          res.headers.contentType = ContentType.json;
          res.write(
            jsonEncode({
              'tag_name': 'v1.21.0',
              'body': 'Novedades:\n- Sola por wifi\n\nDescargas directas:\n- x',
              'assets': [
                {'name': 'Sonda-Setup.exe', 'url': '$base/asset/1', 'size': 9},
                {
                  'name': 'Sonda.apk',
                  'url': '$base/asset/2',
                  'size': payload.length,
                },
              ],
            }),
          );
        }
      } else if (req.uri.path == '/asset/2') {
        // Like GitHub: the API sends to a short-lived link elsewhere.
        expect(req.headers.value('accept'), 'application/octet-stream');
        res.statusCode = 302;
        res.headers.set('location', '$base/almacen/sonda.apk?firma=1');
      } else if (req.uri.path == '/almacen/sonda.apk') {
        res.add(payload);
      } else {
        res.statusCode = 404;
      }
      await res.close();
    });
    Updates.api = Uri.parse(base);

    await expectLater(
      Updates.check(token: 'mala', current: '1.20.0', asset: 'Sonda.apk'),
      throwsA(isA<UpdateException>()),
    );
    expect(
      await Updates.check(
        token: 'buena',
        current: '1.21.0',
        asset: 'Sonda.apk',
      ),
      isNull,
    );
    final u = await Updates.check(
      token: 'buena',
      current: '1.20.0',
      asset: 'Sonda.apk',
    );
    expect(u, isNotNull);
    expect(u!.version, '1.21.0');
    expect(u.notes, 'Novedades:\n- Sola por wifi');
    expect(u.size, payload.length);

    final dir = await Directory.systemTemp.createTemp('sonda-update');
    addTearDown(() => dir.delete(recursive: true));
    var last = 0.0;
    final file = await Updates.download(
      u,
      token: 'buena',
      dir: dir,
      onProgress: (x) => last = x,
    );
    expect(await file.readAsBytes(), payload);
    expect(last, 1.0);
    expect(file.path.endsWith('Sonda.apk'), isTrue);
    // The key goes to the API, never to the file store.
    expect(seen['/asset/2'], 'Bearer buena');
    expect(seen['/almacen/sonda.apk'], isNull);
  });
}
