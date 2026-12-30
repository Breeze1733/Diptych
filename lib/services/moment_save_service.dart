import 'package:flutter/foundation.dart';

import '../models/moment.dart';
import '../utils/url_helper.dart';
import 'api_service.dart';
import 'cache_service.dart';

/// 先提交日记记录，再允许调用方清理被替换的图片；缓存失败不改变发布结果。
class MomentSaveService {
  final ApiService api;
  MomentSaveService(this.api);

  Future<MomentSaveResult> save({
    required String dateStr,
    required String authorId,
    required List<String> imageUrls,
    required String feeling,
    required int? mood,
    Moment? existingMoment,
    bool allowSharedArchiveEdit = false,
  }) async {
    if (!allowSharedArchiveEdit && await api.getSharedMoment(dateStr) != null) {
      throw const SharedModeChangedException();
    }
    final previous = existingMoment;
    late Moment saved;
    try {
      if (previous == null) {
        saved = await api.createMoment(
          dateStr: dateStr,
          authorId: authorId,
          imageUrls: imageUrls,
          feeling: feeling,
          mood: mood,
        );
      } else {
        final revision = previous.revision;
        if (revision == null) {
          throw MomentConflictException(await api.getMoment(previous.id));
        }
        saved = await api.updateMoment(previous.id, {
          'image_urls': imageUrls,
          'feeling': feeling,
          'mood': mood,
        }, baseRevision: revision);
      }
    } on MomentConflictException catch (conflict) {
      // A previous attempt may have committed before its response timed out.
      final latest = conflict.latest;
      if (latest.dateStr != dateStr ||
          latest.authorId != authorId ||
          latest.feeling != feeling ||
          latest.mood != mood ||
          !listEquals(
            latest.imageUrls,
            imageUrls.map(UrlHelper.normalize).toList(),
          )) {
        rethrow;
      }
      saved = latest;
    }
    final finalUrls = saved.imageUrls;
    try {
      await CacheService.saveMoment(saved);
    } catch (error) {
      debugPrint('[MomentSave] 发布成功，本地缓存更新失败: $error');
    }
    return MomentSaveResult(
      imageUrls: List.unmodifiable(finalUrls),
      removedUrls: [
        for (final old in previous?.imageUrls ?? <String>[])
          if (!finalUrls.contains(old)) old,
      ],
    );
  }
}

class SharedModeChangedException implements Exception {
  const SharedModeChangedException();

  @override
  String toString() => '当天已切换为共记模式';
}

class MomentSaveResult {
  final List<String> imageUrls;
  final List<String> removedUrls;
  const MomentSaveResult({required this.imageUrls, required this.removedUrls});
}
