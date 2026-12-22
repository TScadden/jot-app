import 'dart:typed_data';

typedef ReportFontAssetReader = Future<ByteData> Function(String path);

/// Each report renderer shares one load, including while the first report
/// still awaits fonts. A missing asset consistently uses the existing fallback.
class ReportAssetFontCache<T> {
  ReportAssetFontCache(this.paths, this.read, this.build);

  final List<String> paths;
  final ReportFontAssetReader read;
  final T Function(List<ByteData> bytes) build;
  Future<T?>? _load;
  T? _value;
  bool _settled = false;
  int _generation = 0;

  T? get value => _value;

  Future<T?> load() {
    // Only share a Future while loading. Once settled, deliver the cached
    // value in the caller's async context, not the original load's zone.
    if (_settled) return Future<T?>.value(_value);
    return _load ??= _readAll(_generation);
  }

  Future<T?> _readAll(int generation) async {
    T? fonts;
    try {
      fonts = build(await Future.wait(paths.map(read)));
    } catch (_) {
      // Keep the renderer's existing fallback on missing or malformed fonts.
    }
    if (generation != _generation) return _value;
    _settled = true;
    return _value = fonts;
  }

  void reset([T? value]) {
    _generation++;
    _value = value;
    _settled = value != null;
    _load = null;
  }
}
