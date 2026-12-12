/// Reserves each URL from the first cache check until its transfer finishes.
class ImagePreloadQueue {
  final _reserved = <String>{};
  final _pending = <String>{};

  bool get hasPending => _pending.isNotEmpty;

  Future<int> enqueueUncached(
    Iterable<String> urls, {
    required Future<bool> Function(String) isCached,
  }) async {
    final candidates = [
      for (final url in urls)
        if (url.isNotEmpty && _reserved.add(url)) url,
    ];
    final missing = <String>[];
    for (final url in candidates) {
      try {
        if (!await isCached(url)) {
          missing.add(url);
          continue;
        }
      } catch (_) {
        // A failed lookup can be retried by a later preload.
      }
      _reserved.remove(url);
    }
    _pending.addAll(missing);
    return missing.length;
  }

  List<String> take(int count) {
    final batch = _pending.take(count).toList();
    _pending.removeAll(batch);
    return batch;
  }

  void finish(String url) => _reserved.remove(url);
}
