import '../services/draft_service.dart';
import '../widgets/photo_grid_picker.dart';

/// 保存草稿时一次性捕获编辑内容，上传进度变化不影响修改判定。
class MomentEditorSnapshot {
  final String feeling;
  final int? mood;
  final List<DraftPhotoItem> items;

  MomentEditorSnapshot({
    required this.feeling,
    required this.mood,
    required List<PhotoEntry> photos,
    required Map<String, String> uploadedUrls,
    required Map<String, bool> uploadedIsLive,
  }) : items = List.unmodifiable([
         for (final photo in photos)
           DraftPhotoItem(
             isLocal: photo.isLocal,
             file: photo.file,
             url: photo.url,
             isMotion: photo.isMotion,
             uploadLive: photo.uploadLive,
             uploadedUrl: uploadedUrls[photo.file?.path],
             uploadedLive: uploadedIsLive[photo.file?.path],
           ),
       ]);

  bool matches(String text, int? currentMood, List<PhotoEntry> photos) {
    if (feeling != text || mood != currentMood || items.length != photos.length)
      return false;
    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      final photo = photos[i];
      if (item.file?.path != photo.file?.path ||
          item.url != photo.url ||
          item.uploadLive != photo.uploadLive)
        return false;
    }
    return true;
  }
}
