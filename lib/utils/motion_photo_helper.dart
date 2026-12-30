import 'dart:convert';
import 'dart:io';

import 'package:wechat_assets_picker/wechat_assets_picker.dart';
import 'package:path_provider/path_provider.dart';

import '../services/private_image_cache.dart';

/// 实况照片（Motion Photo / 动态照片）解析与提取工具类
///
/// 兼容小米（MIUI / 澎湃 HyperOS）、荣耀（MagicOS / 华为体系）、Google Pixel、三星等
/// 将内嵌在单个 JPEG 尾部的 MP4 视频流高速解析、提取并就地缓存。
class MotionPhotoHelper {
  MotionPhotoHelper._();

  /// 内存解析缓存：文件路径 -> 提取出的临时 MP4 视频文件 (null 表示非实况图)
  static final Map<String, File?> _memoryCache = {};

  /// 内存缓存：AssetEntity id -> 是否为实况图
  static final Map<String, bool> _assetMotionCache = {};

  /// 检查相册中的 AssetEntity 是否为实况图（支持 iOS Live Photo 及 Android 各厂商动态照片）
  /// 快速查询是否为实况（或已检测出的实况），无须异步开销
  static bool isLiveOrCachedMotion(AssetEntity asset) {
    if (asset.isLivePhoto) return true;
    return _assetMotionCache[asset.id] == true;
  }

  static Future<bool> isMotionPhotoAsset(AssetEntity asset) async {
    if (asset.isLivePhoto) return true;
    if (_assetMotionCache.containsKey(asset.id)) {
      return _assetMotionCache[asset.id]!;
    }
    try {
      final file = await asset.file;
      if (file == null) {
        _assetMotionCache[asset.id] = false;
        return false;
      }
      final isMotion = await isMotionPhoto(file);
      _assetMotionCache[asset.id] = isMotion;
      return isMotion;
    } catch (_) {
      _assetMotionCache[asset.id] = false;
      return false;
    }
  }

  /// 检查网络 URL 对应的本地缓存文件是否为实况照片
  static Future<bool> isMotionPhotoUrl(String url) async {
    if (url.isEmpty) return false;
    try {
      final cache = PrivateImageCache();
      final info = cache.mediaInfo(url);
      if (info != null) return info.isMotion;
      // Never fetch an original merely to detect whether a photo is live.
      final fileInfo = await cache.getOriginalFromCache(url);
      if (fileInfo != null) {
        return await isMotionPhoto(fileInfo.file);
      }
      return (await cache.getInfo(url, withPreview: true))?.isMotion ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 检查指定本地文件是否为实况照片（极速二进制检索，无需解压视频）
  static Future<bool> isMotionPhoto(File? file) async {
    if (file == null || !await file.exists()) return false;
    final path = file.path;
    if (_memoryCache.containsKey(path)) {
      return _memoryCache[path] != null;
    }
    try {
      final length = await file.length();
      final mp4Offset = await _findMp4Offset(file, length);
      return mp4Offset > 0;
    } catch (_) {
      return false;
    }
  }

  /// 将实况照片提取纯静态 JPEG 保存到指定的私有目标文件（如草稿箱缓存文件）
  ///
  /// 不依赖选图器的实况识别或文件大小。保留 JPEG 主图与视频前的辅助图像，
  /// 移除第一段 MP4 及其后的所有数据（编辑过的照片可能带有多段视频）。
  /// 提取失败必须交给调用方处理，不能回退为上传原始实况文件。
  static Future<File> extractStillImageTo(
    File sourceFile,
    File destinationFile,
  ) async {
    if (sourceFile.absolute.path == destinationFile.absolute.path) {
      throw ArgumentError('静态照片不能覆盖源文件');
    }
    final length = await sourceFile.length();
    final jpegEnd = await _findJpegEnd(sourceFile, length);
    final mp4Offset = jpegEnd == null
        ? -1
        : await _findMp4Offset(
            sourceFile,
            length,
            startOffset: jpegEnd,
            first: true,
          );
    final stillLength = mp4Offset > 0 ? mp4Offset : length;
    await destinationFile.parent.create(recursive: true);
    final pending = File('${destinationFile.path}.pending');
    try {
      await sourceFile.openRead(0, stillLength).pipe(pending.openWrite());
      if (await pending.length() != stillLength) {
        throw const FileSystemException('静态照片提取不完整，请重试');
      }
      return await pending.rename(destinationFile.path);
    } finally {
      if (await pending.exists()) await pending.delete();
    }
  }

  /// 获取或提取实况照片的 MP4 视频文件
  ///
  /// 如果存在内嵌 MP4，则返回对应的 .mp4 文件；如果是普通静态图，返回 null。
  static Future<File?> getOrExtractMotionVideo(File file) {
    return _extracting.putIfAbsent(
      file.path,
      () => _extractMotionVideo(file).whenComplete(() {
        _extracting.remove(file.path);
      }),
    );
  }

  static final _extracting = <String, Future<File?>>{};

  static Future<File?> _extractMotionVideo(File file) async {
    final path = file.path;
    if (_memoryCache.containsKey(path)) {
      final cachedFile = _memoryCache[path];
      if (cachedFile != null && await cachedFile.exists()) {
        return cachedFile;
      }
    }

    try {
      final length = await file.length();
      // 1. 查找 MP4 文件头特征 'ftyp'
      final mp4Offset = await _findMp4Offset(file, length);
      if (mp4Offset == -1) {
        _memoryCache[path] = null;
        return null;
      }

      final expectedVideoSize = length - mp4Offset;
      if (expectedVideoSize <= 0) {
        _memoryCache[path] = null;
        return null;
      }

      // 目标视频缓存文件保存在应用私有临时缓存目录，杜绝污染手机相册
      final tempDir = await getTemporaryDirectory();
      final videoDir = Directory('${tempDir.path}/motion_videos');
      if (!await videoDir.exists()) {
        await videoDir.create(recursive: true);
      }
      final videoPath =
          '${videoDir.path}/motion_${path.hashCode}_$expectedVideoSize.mp4';
      final targetVideoFile = File(videoPath);

      // 如果已存在且大小一致，直接复用
      if (await targetVideoFile.exists()) {
        final existingSize = await targetVideoFile.length();
        if (existingSize == expectedVideoSize) {
          _memoryCache[path] = targetVideoFile;
          return targetVideoFile;
        }
      }

      // 2. 从原图切割后半段 MP4 字节流并保存
      await file.openRead(mp4Offset, length).pipe(targetVideoFile.openWrite());
      if (await targetVideoFile.length() != expectedVideoSize) return null;

      _memoryCache[path] = targetVideoFile;
      return targetVideoFile;
    } catch (e) {
      // 容错：解析失败不影响普通看图
      return null;
    }
  }

  /// 将实况照片自适应注入目标设备（如荣耀 MagicOS 或小米 HyperOS）的 XMP 元数据，保存到目标文件
  static Future<void> saveAdaptedMotionPhoto(
    File sourceFile,
    File destinationFile, {
    String? targetManufacturer,
  }) async {
    if (await destinationFile.exists() &&
        await FileSystemEntity.identical(
          sourceFile.path,
          destinationFile.path,
        )) {
      throw ArgumentError('实况照片必须保存到不同的文件');
    }
    try {
      final length = await sourceFile.length();
      final mp4Offset = await _findMp4Offset(sourceFile, length);

      // 如果不是实况图，直接复制原始文件
      if (mp4Offset == -1) {
        await sourceFile.copy(destinationFile.path);
        return;
      }

      final videoLength = length - mp4Offset;
      final signature = await sourceFile.openRead(0, 2).first;
      if (signature.length != 2 ||
          signature[0] != 0xff ||
          signature[1] != 0xd8) {
        await sourceFile.copy(destinationFile.path);
        return;
      }

      // 判断目标机型
      final m = (targetManufacturer ?? '').toLowerCase();
      final isHonorOrHuawei = m.contains('honor') || m.contains('huawei');

      // 构造精准适配目标机型的 XMP 描述内容
      final String xmpXml;
      if (isHonorOrHuawei) {
        xmpXml =
            '<x:xmpmeta xmlns:x="adobe:ns:meta/">'
            '<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">'
            '<rdf:Description rdf:about="" '
            'xmlns:HwCamera="http://ns.huawei.com/camera/1.0/" '
            'HwCamera:MovingPhoto="1" '
            'HwCamera:MovingPhotoVersion="1" '
            'HwCamera:MovingPhotoOffset="$videoLength" '
            'xmlns:GCamera="http://ns.google.com/photos/1.0/camera/" '
            'GCamera:MotionPhoto="1" '
            'GCamera:MotionPhotoVersion="1" '
            'GCamera:MicroVideo="1" '
            'GCamera:MicroVideoVersion="1" '
            'GCamera:MicroVideoOffset="$videoLength"/>'
            '</rdf:RDF>'
            '</x:xmpmeta>';
      } else {
        // 小米 / Redmi / Google / 通用规范
        xmpXml =
            '<x:xmpmeta xmlns:x="adobe:ns:meta/">'
            '<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">'
            '<rdf:Description rdf:about="" '
            'xmlns:GCamera="http://ns.google.com/photos/1.0/camera/" '
            'GCamera:MotionPhoto="1" '
            'GCamera:MotionPhotoVersion="1" '
            'GCamera:MotionPhotoPresentationTimestampUs="0" '
            'GCamera:MicroVideo="1" '
            'GCamera:MicroVideoVersion="1" '
            'GCamera:MicroVideoOffset="$videoLength" '
            'GCamera:MicroVideoPresentationTimestampUs="0"/>'
            '</rdf:RDF>'
            '</x:xmpmeta>';
      }

      final xmpBytes = utf8.encode(xmpXml);
      // http://ns.adobe.com/xap/1.0/\x00 标准 XMP APP1 命名空间前缀（29 字节）
      final xmpNamespace = [
        ...utf8.encode('http://ns.adobe.com/xap/1.0/'),
        0x00,
      ];
      final payloadLength = xmpNamespace.length + xmpBytes.length;
      final segmentLength = payloadLength + 2;

      final app1Segment = <int>[
        0xFF, 0xE1, // APP1 marker
        (segmentLength >> 8) & 0xFF,
        segmentLength & 0xFF,
        ...xmpNamespace,
        ...xmpBytes,
      ];

      // 保持 MP4 与 JPEG 主体原样，按流写入，避免多次分配整张照片的内存。
      final output = destinationFile.openWrite();
      try {
        output.add(signature);
        output.add(app1Segment);
        await output.addStream(sourceFile.openRead(2, length));
        await output.flush();
      } finally {
        await output.close();
      }
      if (await destinationFile.length() != length + app1Segment.length) {
        throw const FileSystemException('实况照片写入不完整');
      }
    } catch (_) {
      // 容错兜底：若转译异常则直接复制原图
      await sourceFile.copy(destinationFile.path);
    }
  }

  /// 在 JPEG 文件中查找 MP4 'ftyp' box 的起始偏移量
  ///
  /// MP4 规范：起始 4 字节为 Box Size，紧接 4 字节 ASCII 字符 'ftyp' (0x66, 0x74, 0x79, 0x70)
  static Future<int> _findMp4Offset(
    File file,
    int fileLength, {
    int startOffset = 0,
    bool first = false,
  }) async {
    final raf = await file.open(mode: FileMode.read);
    try {
      // 实况视频通常追加在尾部，我们从文件末尾向前检索以获得极佳性能
      // 每次读取 256KB 的数据块
      const chunkSize = 256 * 1024;
      int currentEnd = fileLength;
      var found = -1;

      // 最多向前检索整个文件
      while (currentEnd - startOffset >= 8) {
        final currentStart = (currentEnd - chunkSize - 8).clamp(
          startOffset,
          fileLength,
        );
        final readLength = currentEnd - currentStart;
        await raf.setPosition(currentStart);
        final buffer = await raf.read(readLength);

        // 在当前 buffer 中查找 'ftyp'
        for (int i = buffer.length - 4; i >= 4; i--) {
          if (buffer[i] == 0x66 && // 'f'
              buffer[i + 1] == 0x74 && // 't'
              buffer[i + 2] == 0x79 && // 'y'
              buffer[i + 3] == 0x70) {
            // 'p'
            final boxSize =
                (buffer[i - 4] << 24) |
                (buffer[i - 3] << 16) |
                (buffer[i - 2] << 8) |
                buffer[i - 1];

            // MP4 ftyp box 大小通常在 8 到 1024 字节之间
            if (boxSize >= 8 && boxSize <= 1024) {
              final globalOffset = currentStart + (i - 4);
              if (globalOffset + boxSize <= fileLength) {
                if (!first) return globalOffset;
                found = globalOffset;
              }
            }
          }
        }

        if (currentStart == startOffset) break;
        currentEnd = currentStart + 8; // 保留 8 字节重叠防止边界跨越
      }

      return found;
    } finally {
      await raf.close();
    }
  }

  /// Parse JPEG markers rather than searching for FF D9: EXIF thumbnails and
  /// other APP segments may themselves contain complete JPEGs or MP4 headers.
  /// The returned position is after the primary image's EOI; null is non-JPEG.
  static Future<int?> _findJpegEnd(File file, int length) async {
    final input = await file.open();
    try {
      final signature = await input.read(2);
      if (signature.length < 2 ||
          signature[0] != 0xff ||
          signature[1] != 0xd8) {
        return null;
      }
      var position = 2;
      while (position < length) {
        await input.setPosition(position);
        if (await input.readByte() != 0xff) break;
        var marker = await input.readByte();
        while (marker == 0xff) {
          marker = await input.readByte();
        }
        if (marker == 0xd9) return await input.position();
        if (marker < 0 || marker == 0 || marker == 0xd8) break;
        if (marker == 0x01 || (marker >= 0xd0 && marker <= 0xd7)) {
          position = await input.position();
          continue;
        }
        final sizeBytes = await input.read(2);
        if (sizeBytes.length != 2) break;
        final size = (sizeBytes[0] << 8) | sizeBytes[1];
        if (size < 2) break;
        position = await input.position() + size - 2;
        if (position > length) break;
        if (marker == 0xda) {
          // Entropy-coded scans can contain stuffed FF 00 and restart markers.
          // Search in blocks; retain a pending FF across block boundaries.
          await input.setPosition(position);
          var prefix = -1;
          var nextMarker = -1;
          while (position < length && nextMarker < 0) {
            final bytes = await input.read(256 * 1024);
            if (bytes.isEmpty) break;
            for (var i = 0; i < bytes.length; i++) {
              final byte = bytes[i];
              if (byte == 0xff) {
                prefix = position + i;
              } else if (prefix >= 0) {
                if (byte != 0 && (byte < 0xd0 || byte > 0xd7)) {
                  nextMarker = prefix;
                  break;
                }
                prefix = -1;
              }
            }
            position += bytes.length;
          }
          if (nextMarker < 0) break;
          position = nextMarker;
        }
      }
      throw const FormatException('JPEG 数据不完整，无法提取静态照片');
    } finally {
      await input.close();
    }
  }
}
