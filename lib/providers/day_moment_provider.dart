import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/moment.dart';
import '../models/calendar_marked_dates.dart';
import '../models/shared_moment.dart';
import '../services/auth_session.dart';
import '../services/cache_service.dart';
import '../services/private_image_cache.dart';
import '../utils/date_helper.dart';
import '../services/transfer_keep_alive.dart';
import 'auth_provider.dart';
import 'selected_date_provider.dart';

/// 后台图片预加载队列管理：
/// 异步并行下载未缓存图片，同时持有 CPU WakeLock 和前台通知保活服务，确保切后台时网络不中断
typedef _Preload = ({String url, bool thumbnail});
final Set<_Preload> _pendingPreloadUrls = {};
final Set<_Preload> _inFlightPreloadUrls = {};
bool _isPreloadWorkerRunning = false;
int _preloadTotalCount = 0;
int _preloadDoneCount = 0;

Future<({T? value, Object? error})> _capture<T>(Future<T> future) async {
  try {
    return (value: await future, error: null);
  } catch (error) {
    return (value: null, error: error);
  }
}

/// 异步并行预加载当天日记的所有图片（双方所有图片），切后台不断流
void preloadDayImages(List<Moment> moments) {
  final covers = {
    for (final m in moments)
      if (m.imageUrls.isNotEmpty) m.imageUrls.first,
  };
  _preloadImageUrls({
    for (final url in covers) (url: url, thumbnail: false),
    for (final m in moments)
      for (final url in m.imageUrls)
        if (!covers.contains(url)) (url: url, thumbnail: true),
  });
}

void preloadSharedMomentImages(SharedMoment moment) {
  _preloadImageUrls({
    for (final block in moment.blocks)
      if (block.type == SharedMomentBlockType.image)
        (url: block.imageUrl, thumbnail: true),
  });
}

void _preloadImageUrls(Set<_Preload> targetUrls) {
  if (targetUrls.isEmpty) return;

  // 异步处理，绝不阻塞 UI 渲染
  Future(() async {
    final cacheManager = PrivateImageCache();
    final newUrls = <_Preload>[];

    for (final url in targetUrls) {
      if (url.url.isEmpty ||
          _inFlightPreloadUrls.contains(url) ||
          _pendingPreloadUrls.contains(url)) {
        continue;
      }
      final fileInfo =
          await cacheManager.getFileFromCache(url.url) ??
          (!url.thumbnail
              ? null
              : await cacheManager.getFileFromCache(
                  cacheManager.thumbKey(url.url),
                ));
      if (fileInfo == null) {
        newUrls.add(url);
      }
    }

    if (newUrls.isEmpty) return;

    _pendingPreloadUrls.addAll(newUrls);
    _preloadTotalCount += newUrls.length;

    if (!_isPreloadWorkerRunning) {
      _runPreloadWorker();
    }
  });
}

Future<void> _runPreloadWorker() async {
  if (_isPreloadWorkerRunning) return;
  _isPreloadWorkerRunning = true;

  final cacheManager = PrivateImageCache();
  final lease = await TransferKeepAlive.acquire(
    title: 'Diptych 照片缓存',
    content: '正在缓存照片...',
  );
  try {
    while (_pendingPreloadUrls.isNotEmpty) {
      // Leave four of the six download slots available to visible photos.
      final currentBatch = _pendingPreloadUrls.take(2).toList();
      _pendingPreloadUrls.removeAll(currentBatch);
      _inFlightPreloadUrls.addAll(currentBatch);

      await lease.update(
        title: 'Diptych 照片缓存',
        content: '正在缓存照片 ($_preloadDoneCount/$_preloadTotalCount)...',
        maxProgress: _preloadTotalCount,
        progress: _preloadDoneCount,
      );

      await Future.wait(
        currentBatch.map((url) async {
          try {
            await cacheManager
                .getFileStream(
                  url.url,
                  key: cacheManager.displayKey(
                    url.url,
                    thumbnail: url.thumbnail,
                  ),
                )
                .drain<void>();
          } catch (_) {
          } finally {
            _inFlightPreloadUrls.remove(url);
            _preloadDoneCount++;
            await lease.update(
              title: 'Diptych 照片缓存',
              content: '正在缓存照片 ($_preloadDoneCount/$_preloadTotalCount)...',
              maxProgress: _preloadTotalCount,
              progress: _preloadDoneCount,
            );
          }
        }),
      );
    }
  } finally {
    _isPreloadWorkerRunning = false;
    _preloadTotalCount = 0;
    _preloadDoneCount = 0;
    _pendingPreloadUrls.clear();
    _inFlightPreloadUrls.clear();
    await lease.release();
  }
}

/// 解析动态列表，分出自己和对方的
Map<String, Moment?> _splitMoments(
  List<Moment> moments,
  String myUid,
  String partnerUid,
) {
  Moment? myMoment;
  Moment? partnerMoment;
  for (final m in moments) {
    if (m.authorId == myUid) {
      myMoment = m;
    } else if (m.authorId == partnerUid) {
      partnerMoment = m;
    }
  }
  return {'myMoment': myMoment, 'partnerMoment': partnerMoment};
}

/// Let the provider deliver data before encoding or persisting it.
void _cacheInBackground(Future<void> Function() save) {
  unawaited(Future<void>(save).catchError((_) {}));
}

/// 选定日期的双方动态（缓存优先，立即返回；invalidate 后重读缓存）
final dayMomentsProvider = FutureProvider<Map<String, Moment?>>(
  _loadDayMoments,
  retry: (_, _) => null,
);

Future<Map<String, Moment?>> _loadDayMoments(Ref ref) async {
  final selectedDate = ref.watch(selectedDateProvider);
  final dateStr = DateHelper.toDateStr(selectedDate);
  final currentUid = ref.watch(currentUserProvider.select((user) => user?.uid));
  final partnerUid = ref.watch(partnerUserProvider.select((user) => user?.uid));

  const empty = {'myMoment': null, 'partnerMoment': null};
  if (currentUid == null || partnerUid == null) return empty;

  // 加载缓存（null = 从未请求过该日期，[] = 请求过但无数据）
  final sessionRevision = AuthSession.revision;
  bool isCurrent() => ref.mounted && AuthSession.revision == sessionRevision;
  final cacheVersion = CacheService.dayVersion(dateStr);
  bool canWrite() =>
      isCurrent() && CacheService.dayVersion(dateStr) == cacheVersion;
  Future<void> persist(List<Moment> moments, {bool refresh = false}) async {
    if (!canWrite()) return;
    preloadDayImages(moments);
    final saved = await CacheService.saveDayMoments(
      dateStr,
      moments.map((moment) => moment.toJson()).toList(),
      canWrite: canWrite,
    );
    if (!saved) return;
    bool canSync() =>
        isCurrent() && CacheService.dayVersion(dateStr) == cacheVersion + 1;
    await _syncMarkedDatesFromMoments(ref, dateStr, moments, canSync);
    if (refresh && canSync()) ref.invalidateSelf();
  }

  final cached = await CacheService.loadDayMoments(dateStr);
  if (!isCurrent()) return empty;

  if (cached != null) {
    // 缓存命中（包括空数据）→ 秒返，后台静默刷新
    // 后台拉取最新（不阻塞，有变化才刷新 UI）
    final apiService = ref.read(apiServiceProvider);
    final oldJson = jsonEncode(cached);
    apiService
        .getDayMoments(dateStr, [currentUid, partnerUid])
        .then((moments) async {
          if (!canWrite()) return;
          if (jsonEncode(moments.map((m) => m.toJson()).toList()) != oldJson) {
            await persist(moments, refresh: true);
          } else {
            await _syncMarkedDatesFromMoments(ref, dateStr, moments, canWrite);
          }
        })
        .catchError((_) {});

    if (cached.isEmpty) return empty;
    final moments = cached.map((e) => Moment.fromJson(e)).toList();
    preloadDayImages(moments);
    _cacheInBackground(
      () => _syncMarkedDatesFromMoments(ref, dateStr, moments, canWrite),
    );
    return _splitMoments(moments, currentUid, partnerUid);
  }

  // 从未请求过 → 等网络（仅首次）
  final apiService = ref.read(apiServiceProvider);
  final moments = await apiService.getDayMoments(dateStr, [
    currentUid,
    partnerUid,
  ]);
  if (!isCurrent()) return empty;
  if (!canWrite()) {
    final latest = await CacheService.loadDayMoments(dateStr) ?? [];
    if (!isCurrent()) return empty;
    return _splitMoments(
      latest.map(Moment.fromJson).toList(),
      currentUid,
      partnerUid,
    );
  }
  // 空列表也是有效的缓存，避免再次打开时阻塞等待网络。
  _cacheInBackground(() => persist(moments));
  return _splitMoments(moments, currentUid, partnerUid);
}

/// 指定日期的共写日记。
///
/// family 必须自动释放：离开日期再回来时要重新核对服务端，不能在整个进程中
/// 永久复用旧 revision。已缓存的共记或非共记状态都先显示，再后台核对；
/// 普通日记发布前会再次核对服务器状态，防止依赖过期的非共记缓存。
final sharedMomentProvider = FutureProvider.autoDispose
    .family<SharedMoment?, String>(_loadSharedMoment, retry: (_, _) => null);

Future<SharedMoment?> _loadSharedMoment(Ref ref, String dateStr) async {
  final sessionRevision = AuthSession.revision;
  bool isCurrent() => ref.mounted && AuthSession.revision == sessionRevision;
  final cacheVersion = CacheService.sharedMomentVersion(dateStr);
  bool canWrite() =>
      isCurrent() && CacheService.sharedMomentVersion(dateStr) == cacheVersion;
  Future<void> persist(SharedMoment? latest, {bool refresh = false}) async {
    if (!canWrite()) return;
    if (latest != null) preloadSharedMomentImages(latest);
    final result = await CacheService.saveSharedMoment(
      dateStr,
      latest,
      canWrite: canWrite,
    );
    if (!isCurrent() ||
        CacheService.sharedMomentVersion(dateStr) != cacheVersion + 1) {
      return;
    }
    if (result.markedDateChanged) ref.invalidate(markedDatesProvider);
    if (result.saved && refresh) ref.invalidateSelf();
  }

  final cached = await CacheService.loadSharedMoment(dateStr);
  if (!isCurrent()) return null;

  final cachedMoment = cached.moment;
  if (cached.isCached) {
    if (cachedMoment != null) preloadSharedMomentImages(cachedMoment);

    final oldJson = jsonEncode(cachedMoment?.toJson());
    final apiService = ref.read(apiServiceProvider);
    unawaited(
      (() async {
        try {
          final latest = await apiService.getSharedMoment(dateStr);
          if (!canWrite()) return;
          if (jsonEncode(latest?.toJson()) != oldJson) {
            await persist(latest, refresh: true);
          } else {
            if (latest != null) preloadSharedMomentImages(latest);
            final markedDateChanged = await CacheService.updateSharedMomentDate(
              dateStr,
              latest != null,
              canWrite: canWrite,
            );
            if (markedDateChanged && canWrite()) {
              ref.invalidate(markedDatesProvider);
            }
          }
        } catch (_) {
          // 缓存已经可用，后台刷新失败不打断离线阅读。
        }
      })(),
    );

    return cachedMoment;
  }

  final latest = await ref.read(apiServiceProvider).getSharedMoment(dateStr);
  if (!isCurrent()) return null;
  if (!canWrite()) {
    final updated = await CacheService.loadSharedMoment(dateStr);
    return isCurrent() ? updated.moment : null;
  }
  _cacheInBackground(() => persist(latest));
  return latest;
}

/// 日历标记数据（纯本地缓存优先；仅首次无缓存时调一次 API）
final FutureProvider<CalendarMarkedDates> markedDatesProvider =
    FutureProvider<CalendarMarkedDates>((ref) async {
      final cachedA = await CacheService.loadMarkedDates('A');
      final cachedB = await CacheService.loadMarkedDates('B');
      final cachedShared = await CacheService.loadSharedMomentDates();

      if (cachedA != null && cachedB != null && cachedShared != null) {
        // 缓存命中（包括空数据）→ 秒返
        return _mergeSharedCalendarDates(cachedA, cachedB, cachedShared);
      }

      // 首次使用 / 缓存缺失 → 从后端拉取全量
      final apiService = ref.read(apiServiceProvider);
      final (legacyResult, sharedResult) = await (
        _capture(apiService.getCalendarDates()),
        _capture(apiService.getSharedMomentDates()),
      ).wait;
      final map = legacyResult.value;
      final sharedDates = sharedResult.value;
      if (map != null) {
        final listA = map['A'] ?? [];
        final listB = map['B'] ?? [];
        await CacheService.overwriteAllCalendarDates(listA, listB);
      }
      if (sharedDates != null) {
        await CacheService.saveSharedMomentDates(sharedDates);
      }
      return _mergeSharedCalendarDates(
        map?['A'] ?? cachedA ?? const [],
        map?['B'] ?? cachedB ?? const [],
        sharedDates ?? cachedShared ?? const [],
      );
    });

CalendarMarkedDates _mergeSharedCalendarDates(
  List<String> datesA,
  List<String> datesB,
  List<String> sharedDates,
) {
  return CalendarMarkedDates(
    userADates: {...datesA, ...sharedDates},
    userBDates: {...datesB, ...sharedDates},
  );
}

/// 从某天日记列表中纯本地同步日历标记（0 网络开销，保证日记与日历强一致）
Future<void> _syncMarkedDatesFromMoments(
  Ref ref,
  String dateStr,
  List<Moment> moments,
  bool Function() canWrite,
) async {
  final authors = {for (final moment in moments) moment.authorId};
  final results = await Future.wait([
    for (final uid in const ['A', 'B'])
      if (authors.contains(uid))
        CacheService.addMarkedDate(uid, dateStr, canWrite: canWrite),
  ]);
  if (results.contains(true) && canWrite()) {
    ref.invalidate(markedDatesProvider);
  }
}

/// 联网强制拉取所有日期的日记情况并全量覆盖本地缓存（全局刷新或弹窗手动刷新专用）
Future<void> syncCalendarMarkedDatesFromNetwork(
  WidgetRef ref, {
  bool throwOnError = false,
}) async {
  try {
    final apiService = ref.read(apiServiceProvider);
    final (legacyResult, sharedResult) = await (
      _capture(apiService.getCalendarDates()),
      _capture(apiService.getSharedMomentDates()),
    ).wait;
    final map = legacyResult.value;
    final sharedDates = sharedResult.value;
    if (map != null) {
      await CacheService.overwriteAllCalendarDates(
        map['A'] ?? const [],
        map['B'] ?? const [],
      );
    }
    if (sharedDates != null) {
      await CacheService.saveSharedMomentDates(sharedDates);
    }
    if (!ref.context.mounted) return;
    ref.invalidate(markedDatesProvider);
    final error = legacyResult.error ?? sharedResult.error;
    if (throwOnError && error != null) throw error;
  } catch (e) {
    if (throwOnError) rethrow;
  }
}

/// 保存后更新日历标记：本地缓存追加当天日期（纯本地增量更新，不调 API）
Future<void> updateMarkedDateCache(WidgetRef ref) async {
  final currentUser = ref.read(currentUserProvider);
  if (currentUser == null) return;
  final sessionRevision = AuthSession.revision;
  bool isCurrent() =>
      ref.context.mounted && AuthSession.revision == sessionRevision;

  final dateStr = DateHelper.toDateStr(ref.read(selectedDateProvider));
  final targetUid = currentUser.uid.isNotEmpty ? currentUser.uid : 'A';
  await CacheService.addMarkedDate(targetUid, dateStr, canWrite: isCurrent);
  if (!isCurrent()) return;
  ref.invalidate(markedDatesProvider);
}
