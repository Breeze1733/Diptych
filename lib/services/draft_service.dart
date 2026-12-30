import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'private_image_cache.dart';

import 'dart:math';

import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../utils/motion_photo_helper.dart';
import '../utils/url_helper.dart';
import '../models/moment.dart';
import '../models/shared_moment.dart';
import 'shared_diary_draft.dart';

/// 评论和话题草稿。调用方传入的 key 已包含作者与目标标识。
class DraftService {
  static const _commentPrefix = 'comment_draft_';
  static const _pendingCommentPrefix = 'pending_comment_';
  static const _topicPostPrefix = 'topic_post_draft_';

  /// 保存评论草稿。key 由日记 ID 和回复目标 ID 组成。
  static Future<void> saveComment(String key, String content) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('$_commentPrefix$key', content);
  }

  /// 加载评论草稿，无草稿返回 null。
  static Future<String?> loadComment(String key) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString('$_commentPrefix$key');
  }

  static Future<void> savePendingComment(String key, Comment comment) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      '$_pendingCommentPrefix$key',
      jsonEncode(comment.toJson()),
    );
  }

  static Future<Comment?> loadPendingComment(String key) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('$_pendingCommentPrefix$key');
    if (raw == null) return null;
    try {
      return Comment.fromJson(jsonDecode(raw));
    } catch (_) {
      return null;
    }
  }

  /// 仅在评论成功发布后清理草稿。
  static Future<void> clearComment(String key) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('$_commentPrefix$key');
    await prefs.remove('$_pendingCommentPrefix$key');
  }

  /// 在同一次写入中保存正文和提交 ID，重启后也能重试同一次发布。
  static Future<void> saveTopicPost(
    String key,
    String content, {
    String? id,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = jsonEncode({'content': content, 'id': ?id});
    if (!await prefs.setString('topic_submission_$key', raw)) {
      throw StateError('帖子草稿写入失败');
    }
    if (prefs.containsKey('$_topicPostPrefix$key')) {
      await prefs.remove('$_topicPostPrefix$key');
    }
  }

  static Future<({String content, String? id})?> loadTopicPost(
    String key,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('topic_submission_$key');
    if (raw == null) {
      final legacy = prefs.getString('$_topicPostPrefix$key');
      return legacy == null ? null : (content: legacy, id: null);
    }
    final data = jsonDecode(raw) as Map<String, dynamic>;
    return (content: data['content'] as String, id: data['id'] as String?);
  }

  static Future<void> clearTopicPost(String key) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('$_topicPostPrefix$key');
    await prefs.remove('topic_submission_$key');
  }
}

/// A failed restore must not turn an incomplete document into a new draft.
class DraftRestoreException implements Exception {
  final String message;

  const DraftRestoreException(this.message);

  @override
  String toString() => message;
}

/// 一个账号某一天的日记草稿。文件名称与照片顺序无关。
/// 所有写入按调用顺序串行，图片完整落盘后才一次替换清单。
class MomentDraftStore {
  final String userId;
  final String dateStr;
  final bool _shared;
  bool _restoreBlocked = false;
  static final _writes = <String, Future<void>>{};
  static final _sourceNames = <String, Map<String, String>>{};
  static final _random = Random.secure();

  MomentDraftStore({required this.userId, required this.dateStr})
    : _shared = false {
    if (userId.isEmpty || !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(dateStr)) {
      throw ArgumentError('日记草稿需要账号和有效日期');
    }
  }

  MomentDraftStore._forShared({required this.userId, required this.dateStr})
    : _shared = true;

  String get _scope =>
      '${_shared ? 'shared_' : ''}${Uri.encodeComponent(userId)}_$dateStr';
  String get _key => '${_shared ? 'shared' : 'moment'}_draft_v2_$_scope';

  Future<T> _serialized<T>(Future<T> Function() action) =>
      _serialFor(_key, action);

  static Future<T> _serialFor<T>(String key, Future<T> Function() action) {
    final previous = _writes[key] ?? Future<void>.value();
    final result = previous.then((_) => action());
    final tail = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    _writes[key] = tail;
    tail.then((_) {
      if (identical(_writes[key], tail)) _writes.remove(key);
    });
    return result;
  }

  Future<Directory> _directory() async {
    final root = await getApplicationDocumentsDirectory();
    final dir = Directory('${root.path}/drafts/$_scope');
    await dir.create(recursive: true);
    return dir;
  }

  /// 捕获不可变快照，异步上传完成或用户重排不会改写已排队的内容。
  Future<void> save({
    required String feeling,
    required int? mood,
    required List<DraftPhotoItem> items,
    String? baseId,
    int? baseRevision,
  }) {
    final snapshot = List<DraftPhotoItem>.of(items);
    return _serialized(() async {
      _ensureRestored();
      final dir = await _directory();
      final serialized = <Map<String, dynamic>>[];
      for (final item in snapshot) {
        if (!item.isLocal) {
          serialized.add(item.toJson());
          continue;
        }
        final file = item.file;
        if (file == null) throw const FileSystemException('草稿图片不存在');
        final target = await _persistFile(file, dir);
        serialized.add(item.toJson(fileName: _fileName(target)));
      }
      final prefs = await SharedPreferences.getInstance();
      final saved = await prefs.setString(
        _key,
        jsonEncode({
          'version': 3,
          'base_id': ?baseId,
          'base_revision': ?baseRevision,
          'owner_id': userId,
          'feeling': feeling,
          'mood': mood,
          'items': serialized,
        }),
      );
      if (!saved) throw StateError('无法保存草稿');
      await _removeOwnedLegacy(prefs);
      // 编辑器/上传任务仍可能持有旧文件引用，仅 clear 时清理，绝不按序号覆盖。
    });
  }

  Future<DraftData?> load() => _serialized(() async {
    final prefs = await SharedPreferences.getInstance();
    var raw = prefs.getString(_key);
    var legacy = false;
    if (raw == null) {
      raw = prefs.getString('draft_$dateStr');
      legacy = true;
    }
    if (raw == null) {
      _restoreBlocked = false;
      return null;
    }
    return _restore(raw, legacy: legacy);
  });

  /// 只提供给页面的明确恢复操作，绝不在 load 中自动认领无归属旧数据。
  Future<DraftData?> loadLegacyForRecovery() => _serialized(() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('draft_$dateStr');
    if (raw == null) return null;
    try {
      final data = jsonDecode(raw);
      if (data is! Map ||
          data['owner_id'] != null ||
          data['author_id'] != null) {
        return null;
      }
    } on FormatException {
      return null;
    }
    return _restore(raw, legacy: true, allowUnowned: true);
  });

  Future<DraftData?> _restore(
    String raw, {
    required bool legacy,
    bool allowUnowned = false,
  }) async {
    try {
      final draft = await _decodeDraft(
        raw,
        legacy: legacy,
        allowUnowned: allowUnowned,
      );
      _restoreBlocked = false;
      return draft;
    } catch (_) {
      _restoreBlocked = true;
      rethrow;
    }
  }

  void _ensureRestored() {
    if (_restoreBlocked) {
      throw const DraftRestoreException('原草稿尚未完整恢复，已阻止覆盖。请先重试恢复草稿。');
    }
  }

  /// 账号间共用旧草稿认领队列，确认与新清单提交成功后才移除旧记录。
  Future<void> recoverLegacy(DraftData draft) =>
      _serialFor('legacy_$dateStr', () async {
        final prefs = await SharedPreferences.getInstance();
        final source = draft._legacySource;
        if (source == null || prefs.getString('draft_$dateStr') != source) {
          throw StateError('旧草稿已发生变化，请重新打开编辑页');
        }
        await save(
          feeling: draft.feeling,
          mood: draft.mood,
          items: draft.photoItems,
        );
        if (prefs.getString('draft_$dateStr') == source) {
          if (!await prefs.remove('draft_$dateStr')) {
            throw StateError('清理旧草稿记录失败');
          }
        }
      });

  Future<DraftData?> _decodeDraft(
    String raw, {
    required bool legacy,
    bool allowUnowned = false,
  }) async {
    var owned = false;
    try {
      final data = jsonDecode(raw) as Map<String, dynamic>;
      if (!allowUnowned &&
          data['owner_id'] != userId &&
          data['author_id'] != userId) {
        if (legacy) return null;
        throw const DraftRestoreException('草稿账号不匹配，原草稿已保留。');
      }
      owned = true;
      final dir = legacy
          ? Directory(
              '${(await getApplicationDocumentsDirectory()).path}/drafts',
            )
          : await _directory();
      final result = <DraftPhotoItem>[];
      final rawItems = data['items'];
      if (rawItems is List) {
        for (final value in rawItems) {
          if (value is! Map<String, dynamic>) {
            throw const DraftRestoreException('草稿照片记录不完整，原草稿已保留。');
          }
          if (!legacy &&
              value['type'] != 'local' &&
              value['type'] != 'remote') {
            throw const DraftRestoreException('草稿照片类型无效，原草稿已保留。');
          }
          final name = value['file_name'];
          final index = value['local_index'];
          final String? safeName = name is String && _isFileName(name)
              ? name
              : legacy && index is int && index >= 0
              ? '${dateStr}_img_$index.jpg'
              : null;
          final item = DraftPhotoItem.fromJson(
            value,
            file: safeName == null ? null : File('${dir.path}/$safeName'),
          );
          if (item.isLocal &&
              (item.file == null || !await item.file!.exists())) {
            throw const DraftRestoreException('草稿中的本地照片缺失，原草稿已保留。请检查本地存储后重试。');
          }
          if (!item.isLocal && (item.url == null || item.url!.isEmpty)) {
            throw const DraftRestoreException('草稿照片地址无效，原草稿已保留。');
          }
          result.add(item);
        }
      } else if (legacy) {
        final files = <int, File>{};
        if (await dir.exists()) {
          await for (final entry in dir.list()) {
            if (entry is! File) continue;
            final match = RegExp('^${dateStr}_img_(\\d+)\\.jpg\$')
                .firstMatch(_fileName(entry));
            if (match != null) files[int.parse(match.group(1)!)] = entry;
          }
        }
        final indexes = files.keys.toList()..sort();
        for (final index in indexes) {
          result.add(
            DraftPhotoItem(
              isLocal: true,
              file: files[index],
              isMotion: _legacyValue(data, 'live_flags', index) == true,
              uploadLive: _legacyValue(data, 'live_flags', index) == true,
              uploadedUrl: _normalizeDraftUrl(
                _legacyValue(data, 'uploaded', index) as String?,
              ),
              uploadedLive: _legacyValue(data, 'uploaded_live', index) as bool?,
            ),
          );
        }
      } else {
        throw const DraftRestoreException('草稿照片清单不完整，原草稿已保留。');
      }
      return DraftData._(
        data['feeling'] as String? ?? '',
        data['mood'] as int?,
        [for (final item in result) await _prepareRestoredPhoto(item)],
        allowUnowned ? raw : null,
        data['base_id'] as String?,
        data['base_revision'] as int?,
      );
    } on DraftRestoreException {
      rethrow;
    } catch (_) {
      if (owned || !legacy) {
        throw const DraftRestoreException('草稿数据无法完整读取，原草稿已保留。请检查本地存储后重试。');
      }
      return null;
    }
  }

  /// 选图后先取得受管理的稳定路径，页面和上传任务从此使用同一个文件。
  Future<File> importImage(File image) => _serialized(() async {
    _ensureRestored();
    return _persistFile(image, await _directory());
  });

  Future<File> _persistFile(File image, Directory dir) async {
    if (!await image.exists()) {
      throw FileSystemException('草稿图片不存在，保留上一次完整草稿', image.path);
    }
    final ownName = image.parent.absolute.path == dir.absolute.path
        ? _fileName(image)
        : null;
    final stat = await image.stat();
    final sourceKey =
        '${image.path}:${stat.modified.microsecondsSinceEpoch}:${stat.size}';
    final names = _sourceNames.putIfAbsent(_key, () => {});
    final extension = _imageExtension(image);
    final name =
        ownName ?? names[sourceKey] ?? _newName('photo', extension: extension);
    final target = File('${dir.path}/$name');
    if (ownName == null && !await target.exists()) {
      final tmp = File('${target.path}.pending');
      try {
        await image.copy(tmp.path);
        await tmp.rename(target.path);
      } finally {
        if (await tmp.exists()) await tmp.delete();
      }
    }
    names[sourceKey] = name;
    return target;
  }

  Future<void> clear() => _serialized(() async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.remove(_key)) throw StateError('无法清除草稿');
    _restoreBlocked = false;
    await _removeOwnedLegacy(prefs);
    _sourceNames.remove(_key);
    final dir = await _directory();
    // 只删除当前账号、当前日期的文件，不接触未归属旧草稿。
    try {
      await dir.delete(recursive: true);
    } on FileSystemException {
      // 清单已清除，文件删除失败不会恢复已发布草稿。
    }
  });

  Future<File> createStillImage(File motionFile) => _serialized(() async {
    _ensureRestored();
    return _createStillImage(motionFile);
  });

  static String _imageExtension(File image) {
    final extension = image.path.split('.').last.toLowerCase();
    return RegExp(r'^(jpe?g|png|webp|heic|heif|avif|gif|tiff?|bmp)$')
            .hasMatch(extension)
        ? extension
        : 'jpg';
  }

  Future<File> _createStillImage(File image) async {
    final dir = await _directory();
    return MotionPhotoHelper.extractStillImageTo(
      image,
      File(
        '${dir.path}/${_newName('still', extension: _imageExtension(image))}',
      ),
    );
  }

  // Older drafts may have retained motion bytes despite a static selection.
  // Keep the old manifest/original until the caller saves the repaired draft;
  // a URL uploaded from different bytes must not be reused or cached as still.
  Future<DraftPhotoItem> _prepareRestoredPhoto(DraftPhotoItem item) async {
    if (!item.isLocal || item.uploadLive) return item;
    final source = item.file!;
    final still = await _createStillImage(source);
    final changed = await still.length() != await source.length();
    if (!changed) await still.delete();
    return DraftPhotoItem(
      isLocal: true,
      file: changed ? still : source,
      uploadedUrl: changed || item.uploadedLive == true
          ? null
          : item.uploadedUrl,
      uploadedLive: changed || item.uploadedLive == true
          ? null
          : item.uploadedLive,
    );
  }

  static Future<void> transferToMomentCache(
    List<DraftPhotoItem> items,
    List<String> finalImageUrls, {
    PrivateImageCache? cache,
  }) async {
    final targetCache = cache ?? PrivateImageCache();
    for (final item in items) {
      final file = item.file;
      final url = item.uploadedUrl;
      if (!item.isLocal ||
          file == null ||
          url == null ||
          !finalImageUrls.contains(url)) {
        continue;
      }
      try {
        if (!await file.exists()) continue;
        await targetCache.cacheOriginal(url, file);
      } on FileSystemException {
        // 缓存是可选优化，远端保存成功不应被本地缓存失败回滚。
      }
    }
  }

  Future<void> _removeOwnedLegacy(SharedPreferences prefs) async {
    if (_shared) return;
    final raw = prefs.getString('draft_$dateStr');
    if (raw == null) return;
    try {
      final legacy = jsonDecode(raw);
      if (legacy is Map &&
          (legacy['owner_id'] == userId || legacy['author_id'] == userId)) {
        await prefs.remove('draft_$dateStr');
      }
    } on FormatException {
      // 未归属或损坏旧草稿不自动认领和删除。
    }
  }

  static dynamic _legacyValue(
    Map<String, dynamic> data,
    String key,
    int index,
  ) {
    final map = data[key];
    return map is Map ? map['$index'] : null;
  }

  static String _newName(String prefix, {String extension = 'jpg'}) =>
      '${prefix}_${DateTime.now().microsecondsSinceEpoch}_${_random.nextInt(1 << 32)}.$extension';

  static bool _isFileName(String name) =>
      name.isNotEmpty &&
      name != '.' &&
      name != '..' &&
      !name.contains('/') &&
      !name.contains('\\');

  static String _fileName(File file) =>
      file.path.split(Platform.pathSeparator).last.split('/').last;
}

/// 排序、实况开关、上传进度与同一张照片一起持久化，避免按序号错配。
String? _normalizeDraftUrl(String? value) =>
    value == null ? null : UrlHelper.normalize(value);

class DraftPhotoItem {
  final bool isLocal;
  final String? url;
  final File? file;
  final bool isMotion;
  final bool uploadLive;
  final String? uploadedUrl;
  final bool? uploadedLive;

  const DraftPhotoItem({
    required this.isLocal,
    this.url,
    this.file,
    this.isMotion = false,
    this.uploadLive = false,
    this.uploadedUrl,
    this.uploadedLive,
  });

  Map<String, dynamic> toJson({String? fileName}) => {
    'type': isLocal ? 'local' : 'remote',
    if (isLocal && fileName != null) 'file_name': fileName,
    if (!isLocal && url != null) 'url': UrlHelper.imageReference(url!),
    'is_motion': isMotion,
    'upload_live': uploadLive,
    if (isLocal && uploadedUrl != null)
      'uploaded_url': UrlHelper.imageReference(uploadedUrl!),
    if (isLocal && uploadedLive != null) 'uploaded_live': uploadedLive,
  };

  factory DraftPhotoItem.fromJson(Map<String, dynamic> json, {File? file}) =>
      DraftPhotoItem(
        isLocal: json['type'] != 'remote',
        url: _normalizeDraftUrl(json['url'] as String?),
        file: file,
        isMotion: json['is_motion'] as bool? ?? false,
        uploadLive: json['upload_live'] as bool? ?? false,
        uploadedUrl: _normalizeDraftUrl(json['uploaded_url'] as String?),
        uploadedLive: json['uploaded_live'] as bool?,
      );
}

class DraftData {
  final String feeling;
  final int? mood;
  final List<DraftPhotoItem> photoItems;
  final String? _legacySource;
  final String? baseId;
  final int? baseRevision;

  const DraftData._(
    this.feeling,
    this.mood,
    this.photoItems,
    this._legacySource,
    this.baseId,
    this.baseRevision,
  );
}

/// A shared draft is independent of the ordinary diary draft for the same day.
/// Local originals are copied byte-for-byte before its manifest is committed.
class SharedDiaryDraftStore {
  final MomentDraftStore _files;
  SharedDiaryDraftStore({required String userId, required String dateStr})
    : _files = MomentDraftStore._forShared(userId: userId, dateStr: dateStr) {
    if (!['A', 'B'].contains(userId) ||
        !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(dateStr)) {
      throw ArgumentError('共记草稿需要账号和有效日期');
    }
  }

  Future<File> importImage(File image) => _files.importImage(image);

  Future<File> createStillImage(File image) => _files.createStillImage(image);

  String get _workingKey => '${_files._key}_merge';

  Future<void> save(SharedDiaryDraft draft) => _saveAt(_files._key, draft);

  Future<void> saveWorking(
    SharedDiaryDraft draft, {
    required bool publishAfterConflict,
  }) => _saveAt(_workingKey, draft, publishAfterConflict: publishAfterConflict);

  Future<void> _saveAt(
    String key,
    SharedDiaryDraft draft, {
    bool? publishAfterConflict,
  }) {
    final snapshot = {
      'owner_id': _files.userId,
      'base': draft.base.toJson(),
      'blocks': draft.blocks.map((b) => b.toJson()).toList(),
      'splits': jsonDecode(jsonEncode(draft.splits)),
      if (draft.reference != null) 'reference': draft.reference!.toJson(),
      'publish_after_conflict': ?publishAfterConflict,
    };
    final photos = List<SharedDraftPhoto>.of(draft.photos);
    return _files._serialized(() async {
      final dir = photos.any((p) => p.item.isLocal)
          ? await _files._directory()
          : null;
      final serialized = <Map<String, dynamic>>[];
      for (final photo in photos) {
        final item = photo.item;
        final file = item.isLocal
            ? await _files._persistFile(item.file!, dir!)
            : null;
        serialized.add({
          'block_id': photo.blockId,
          'author_id': photo.authorId,
          ...item.toJson(
            fileName: file == null ? null : MomentDraftStore._fileName(file),
          ),
        });
      }
      final prefs = await SharedPreferences.getInstance();
      if (!await prefs.setString(
        key,
        jsonEncode({...snapshot, 'photos': serialized}),
      )) {
        throw StateError('无法保存共记草稿');
      }
    });
  }

  Future<SharedDiaryDraft?> load() => _files._serialized(() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_files._key);
    if (raw == null) return null;
    return _decode(raw);
  });

  Future<SharedDiaryWorkingDraft?> loadWorking() =>
      _files._serialized(() async {
        final prefs = await SharedPreferences.getInstance();
        final raw = prefs.getString(_workingKey);
        if (raw == null) return null;
        final data = jsonDecode(raw) as Map<String, dynamic>;
        return SharedDiaryWorkingDraft(
          draft: await _decode(raw),
          publishAfterConflict: data['publish_after_conflict'] == true,
        );
      });

  Future<void> clearWorking() => _files._serialized(() async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.remove(_workingKey)) throw StateError('无法清除共记合并副本');
    // Files are shared with the primary draft and stay until a full clear.
  });

  Future<SharedDiaryDraft> _decode(String raw) async {
    // Corrupt or missing local data must be reported rather than silently dropped.
    final data = jsonDecode(raw) as Map<String, dynamic>;
    if (data['owner_id'] != _files.userId) throw StateError('共记草稿账号不匹配');
    final base = SharedMoment.fromJson(
      Map<String, dynamic>.from(data['base'] as Map),
    );
    if (base.dateStr != _files.dateStr) throw StateError('共记草稿日期不匹配');
    Directory? dir;
    final photos = <SharedDraftPhoto>[];
    for (final value in data['photos'] as List) {
      final photo = Map<String, dynamic>.from(value as Map);
      final name = photo['file_name'];
      File? file;
      if (photo['type'] == 'local') {
        if (name is! String || !MomentDraftStore._isFileName(name)) {
          throw StateError('草稿图片路径无效');
        }
        dir ??= await _files._directory();
        file = File('${dir.path}/$name');
        if (!await file.exists()) throw StateError('共记草稿中的本地照片缺失，已保留草稿记录');
      }
      photos.add(
        SharedDraftPhoto(
          blockId: photo['block_id'] as String,
          authorId: photo['author_id'] as String,
          item: await _files._prepareRestoredPhoto(
            DraftPhotoItem.fromJson(photo, file: file),
          ),
        ),
      );
    }
    return SharedDiaryDraft(
      base: base,
      blocks: (data['blocks'] as List)
          .map(
            (b) =>
                SharedMomentBlock.fromJson(Map<String, dynamic>.from(b as Map)),
          )
          .toList(),
      splits: (data['splits'] as List)
          .map((s) => Map<String, dynamic>.from(s as Map))
          .toList(),
      photos: photos,
      reference: data['reference'] is Map
          ? SharedMoment.fromJson(
              Map<String, dynamic>.from(data['reference'] as Map),
            )
          : null,
    );
  }

  Future<void> clear() => _files._serialized(() async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.remove(_workingKey)) throw StateError('无法清除共记合并副本');
    if (!await prefs.remove(_files._key)) throw StateError('无法清除共记草稿');
    MomentDraftStore._sourceNames.remove(_files._key);
    try {
      await (await _files._directory()).delete(recursive: true);
    } catch (_) {
      // The manifest is authoritative; leftover private files can be cleaned later.
    }
  });
}
