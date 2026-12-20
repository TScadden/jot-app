import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/report_asset_font_cache.dart';

void main() {
  test('concurrent reports wait for one shared parallel font fetch', () async {
    final waits = {
      'regular': Completer<ByteData>(),
      'bold': Completer<ByteData>(),
      'italic': Completer<ByteData>(),
    };
    final calls = <String>[];
    final cache = ReportAssetFontCache<int>(waits.keys.toList(), (path) {
      calls.add(path);
      return waits[path]!.future;
    }, (bytes) => bytes.length);

    final first = cache.load();
    final second = cache.load();
    expect(identical(first, second), isTrue);
    expect(calls, ['regular', 'bold', 'italic']);
    expect(cache.value, isNull);
    for (final wait in waits.values) {
      wait.complete(ByteData(1));
    }
    expect(await Future.wait([first, second]), [3, 3]);
    final settled = cache.load();
    expect(identical(first, settled), isFalse);
    expect(await settled, 3);
    expect(calls, hasLength(3));
  });

  test('an unavailable asset gives both reports the same fallback', () async {
    var loads = 0;
    final cache = ReportAssetFontCache<int>(['missing'], (_) async {
      loads++;
      throw StateError('missing fixture');
    }, (bytes) => bytes.length);
    final first = cache.load();
    expect(await Future.wait([first, cache.load()]), [null, null]);
    final settled = cache.load();
    expect(identical(first, settled), isFalse);
    expect(await settled, isNull);
    expect(loads, 1);
  });

  test('a reset cannot be overwritten by an older deferred asset read', () async {
    final paused = Completer<ByteData>();
    final cache = ReportAssetFontCache<int>(['font'], (_) => paused.future,
        (bytes) => bytes.length);
    final first = cache.load();
    cache.reset(7);
    paused.complete(ByteData(1));
    expect(await first, 7);
    expect(await cache.load(), 7);
  });
}
