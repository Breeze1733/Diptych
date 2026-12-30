import 'dart:async';

import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'auth_session.dart';
import 'private_image_cache.dart';
import 'transfer_keep_alive.dart';

class PreloadSettings {
  static const _key = 'metered_cover_only';
  static const _network = MethodChannel(
    'com.splitmoments.split_moments/media_scanner',
  );

  static Future<bool> get coverOnly async =>
      (await SharedPreferences.getInstance()).getBool(_key) ?? false;

  static Future<bool> setCoverOnly(bool value) async =>
      (await SharedPreferences.getInstance()).setBool(_key, value);

  static Future<bool> shouldLimit() async {
    try {
      if (!await coverOnly) return false;
      return await _network.invokeMethod<bool>('isMeteredNetwork') ?? true;
    } catch (_) {
      // 无法判断网络或读取偏好时，只预加载封面。
      return true;
    }
  }
}

/// Reserves each URL from the first cache check until its transfer finishes.
class ImagePreloadQueue {
  final _reserved = <String>{};
  final _pending = <String>{};
  final _secondary = <String>{};
  Set<String> _current = const {};

  void prioritize(Set<String> urls) => _current = urls;
  bool isSecondary(String url) => _secondary.contains(url);

  bool get hasPending => _pending.isNotEmpty;

  Future<int> enqueueUncached(
    Iterable<String> urls, {
    Set<String> secondary = const {},
    required bool Function() isCurrent,
    required Future<bool> Function(String) isCached,
  }) async {
    // A pending photo can become the cover when a diary is reordered.
    _secondary.removeAll(urls.where((url) => !secondary.contains(url)));
    final candidates = [
      for (final url in urls)
        if (url.isNotEmpty && _reserved.add(url)) url,
    ];
    _secondary.addAll(candidates.where(secondary.contains));
    final missing = <String>[];
    for (final url in candidates) {
      if (!isCurrent()) return 0;
      try {
        if (!await isCached(url)) {
          missing.add(url);
          continue;
        }
      } catch (_) {
        // A failed lookup can be retried by a later preload.
      }
      finish(url);
    }
    _pending.addAll(missing);
    return missing.length;
  }

  List<String> take(int count) {
    final batch = _current.where(_pending.contains).take(count).toList();
    if (batch.length < count) {
      batch.addAll(
        _pending
            .where((url) => !_current.contains(url))
            .take(count - batch.length),
      );
    }
    _pending.removeAll(batch);
    return batch;
  }

  void finish(String url) {
    _reserved.remove(url);
    _secondary.remove(url);
  }
}

class ImagePreloader {
  ImagePreloadQueue _queue = ImagePreloadQueue();
  bool _running = false;
  int _total = 0;
  int _done = 0;

  ImagePreloader() {
    AuthSession.changes.listen((_) {
      // Drop all pending work, including outstanding cache probes.
      _queue = ImagePreloadQueue();
      _running = false;
      _total = _done = 0;
    });
  }

  void add(Set<String> urls, {Set<String> secondary = const {}}) {
    if (urls.isEmpty || AuthSession.userId == null) return;
    final queue = _queue;
    queue.prioritize(urls);
    unawaited(_enqueue(queue, urls, secondary));
  }

  Future<void> _enqueue(
    ImagePreloadQueue queue,
    Set<String> urls,
    Set<String> secondary,
  ) async {
    final cache = PrivateImageCache();
    final count = await queue.enqueueUncached(
      urls,
      secondary: secondary,
      isCurrent: () => queue == _queue,
      isCached: (url) async => await cache.getFileFromCache(url) != null,
    );
    if (queue != _queue || count == 0) return;
    _total += count;
    if (_running) return;
    _running = true;
    final lease = await TransferKeepAlive.acquire(
      title: 'Diptych 照片缓存',
      content: '正在缓存照片...',
    );
    try {
      while (queue == _queue && queue.hasPending) {
        final limit = await PreloadSettings.shouldLimit();
        if (queue != _queue) break;
        final batch = queue.take(2);
        await Future.wait(
          batch.map((url) async {
            try {
              if (limit && queue.isSecondary(url)) return;
              await cache
                  .getFileStream(url, key: cache.displayKey(url))
                  .drain<void>();
            } catch (_) {
              // 可见图片仍可独立重试。
            } finally {
              queue.finish(url);
              if (queue == _queue) {
                _done++;
                await lease.update(
                  content: '正在缓存照片 ($_done/$_total)...',
                  maxProgress: _total,
                  progress: _done,
                );
              }
            }
          }),
        );
      }
    } finally {
      if (queue == _queue) {
        _running = false;
        _total = _done = 0;
      }
      await lease.release();
    }
  }
}
