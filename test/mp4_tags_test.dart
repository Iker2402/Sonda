import 'package:flutter_test/flutter_test.dart';
import 'package:sonda/services/mp4_tags.dart';

void main() {
  test('reads title, artist, date, description and comment', () {
    final t = readMp4TextTags('test/fixtures/tags.m4a');
    expect(t['©nam'], 'Bad Bunny - DtMF (Official Video)');
    expect(t['©ART'], 'BadBunnyVEVO');
    expect(t['©day'], '20250105');
    expect(t['desc'], 'Descripción del vídeo con ñ');
    expect(t['©cmt'], 'Comentario');
  });

  test('anything else gives no tags', () {
    expect(readMp4TextTags('test/metadata_test.dart'), isEmpty);
    expect(readMp4TextTags('/no/existe.mp4'), isEmpty);
  });
}
