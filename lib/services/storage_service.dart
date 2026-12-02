import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:http/http.dart' as http;

import '../utils/url_helper.dart';
import '../utils/image_request_urls.dart';
import '../constants/api_config.dart';
import 'api_http_client.dart';
import 'auth_session.dart';
import 'http_request.dart';

/// 分片上传被主动取消的异常
class UploadCancelledException implements Exception {
  final String message;
  const UploadCancelledException([this.message = '上传已取消']);

  @override
  String toString() => message;
}

/// 支持发送进度字节回调的 MultipartRequest
class _ChunkMultipartRequestWithProgress extends http.MultipartRequest {
  final void Function(int bytesSent)? onBytesSent;

  _ChunkMultipartRequestWithProgress(
    super.method,
    super.url, {
    this.onBytesSent,
  });

  @override
  http.ByteStream finalize() {
    final byteStream = super.finalize();
    int bytes = 0;

    return http.ByteStream(
      byteStream.transform(
        StreamTransformer.fromHandlers(
          handleData: (data, sink) {
            bytes += data.length;
            onBytesSent?.call(bytes);
            sink.add(data);
          },
        ),
      ),
    );
  }
}

/// 图片上传服务（分片拆包 + 显式合并引擎）
class StorageService {
  static const String _baseUrl = ApiConfig.apiBaseUrl;
  final HttpRequests _http;
  final http.Client Function() _uploadClientFactory;
  final _sessionRevision = AuthSession.revision;
  static const _mib = 1024 * 1024;
  DateTime? _lastFastChunk;

  StorageService({
    HttpRequests? http,
    http.Client Function()? uploadClientFactory,
  }) : _http = http ?? HttpRequests(),
       _uploadClientFactory = uploadClientFactory ?? ApiHttpClient.create;

  void _ensureSession() {
    if (AuthSession.revision != _sessionRevision) {
      throw const UploadCancelledException('登录状态已变化，上传已取消');
    }
  }

  /// 安全解析普通 Response JSON
  dynamic _safeDecodeBody(String body, int statusCode) {
    try {
      return jsonDecode(body);
    } catch (e) {
      final preview = body.length > 200 ? '${body.substring(0, 200)}...' : body;
      throw Exception('服务器返回非 JSON（状态 $statusCode）: $preview');
    }
  }

  /// 直接核实服务器原图，避免把本地缓存或已清理的预上传 URL 当作有效图片。
  Future<bool> originalExists(String url) async {
    _ensureSession();
    final response = await _http.head(
      Uri.parse(ImageRequestUrls.original(UrlHelper.normalize(url))),
      headers: {'Cache-Control': 'no-cache'},
    );
    _ensureSession();
    if (response.statusCode == 200) return true;
    if (response.statusCode == 404 || response.statusCode == 410) return false;
    throw Exception('核实原图失败（${response.statusCode}），请稍后重试');
  }

  /// 主动中止上传并清理服务端临时分片
  Future<void> abortUpload(String uploadId) async {
    if (uploadId.isEmpty) return;
    try {
      await _http.post(
        Uri.parse('$_baseUrl/upload/abort'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'upload_id': uploadId}),
        timeout: const Duration(seconds: 5),
      );
    } catch (_) {
      // 忽略超时或网络断开异常，服务端被动定时清理机制兜底
    }
  }

  /// 同一张照片的分片和合并共用连接，每个上传任务固定分片大小。
  Future<String> uploadImage(
    File file,
    String folder, {
    void Function(double progress)? onProgress,
    bool Function()? isCancelled,
    void Function(String uploadId)? onUploadIdCreated,
  }) async {
    _ensureSession();
    final totalBytes = await file.length();
    if (totalBytes <= 0) {
      throw Exception('文件为空或不存在');
    }

    // 网络情况未知时先用小片。近期传输能在半个超时窗口内发送 4 MiB 时再放大。
    final fastChunk = _lastFastChunk;
    final chunkSize =
        fastChunk != null &&
            DateTime.now().difference(fastChunk) < const Duration(minutes: 5)
        ? 4 * _mib
        : _mib;
    final totalChunks = (totalBytes / chunkSize).ceil();

    final uploadId =
        'upl_${DateTime.now().millisecondsSinceEpoch}_${totalBytes}_${100000 + math.Random().nextInt(900000)}';
    onUploadIdCreated?.call(uploadId);
    final fileName = file.path
        .split(Platform.pathSeparator)
        .last
        .split('/')
        .last;

    final raf = await file.open(mode: FileMode.read);
    http.Client? connection;
    Future<http.Response> send(
      Future<http.Response> Function(http.Client) request,
    ) async {
      _ensureSession();
      final client = connection ??= _uploadClientFactory();
      try {
        final response = await request(client)
            .timeout(const Duration(seconds: 60));
        _ensureSession();
        return response;
      } catch (_) {
        client.close();
        connection = null;
        rethrow;
      }
    }

    try {
      onProgress?.call(0.0);

      // ─── 第一阶段：逐片上传 ───
      for (int i = 0; i < totalChunks; i++) {
        _ensureSession();
        if (isCancelled?.call() == true) {
          await abortUpload(uploadId);
          throw const UploadCancelledException();
        }

        final start = i * chunkSize;
        final end = (start + chunkSize > totalBytes)
            ? totalBytes
            : start + chunkSize;
        final currentChunkSize = end - start;

        await raf.setPosition(start);
        final chunkBytes = await raf.read(currentChunkSize);

        int attempts = 0;
        const maxChunkAttempts = 3;

        while (true) {
          _ensureSession();
          if (isCancelled?.call() == true) {
            await abortUpload(uploadId);
            throw const UploadCancelledException();
          }

          attempts++;
          try {
            final uri = Uri.parse('$_baseUrl/upload/chunk');
            final request = _ChunkMultipartRequestWithProgress(
              'POST',
              uri,
              onBytesSent: (bytesSent) {
                // 计算当前整体进度 (0% ~ 95%)
                final bytesInChunk = bytesSent.clamp(0, currentChunkSize);
                final overallBytes = start + bytesInChunk;
                final ratio = (overallBytes / totalBytes).clamp(0.0, 1.0);
                onProgress?.call(ratio * 0.95);
              },
            );

            // 先添加参数字段（确保在 multipart 流中排在文件前面）
            request.fields['upload_id'] = uploadId;
            request.fields['chunk_index'] = i.toString();
            request.fields['total_chunks'] = totalChunks.toString();
            request.fields['folder'] = folder;

            // 添加文件分片
            request.files.add(
              http.MultipartFile.fromBytes(
                'file',
                chunkBytes,
                filename: '${fileName}_$i',
              ),
            );

            final timer = Stopwatch()..start();
            final response = await send(
              (client) async =>
                  http.Response.fromStream(await client.send(request)),
            );
            timer.stop();
            if (response.statusCode < 200 || response.statusCode >= 300) {
              throw Exception('分片 $i 上传失败（${response.statusCode}）');
            }
            final decoded = _safeDecodeBody(response.body, response.statusCode);

            if (decoded['ok'] != true) {
              throw Exception(decoded['error'] ?? '分片 $i 服务器返回失败');
            }
            if (currentChunkSize >= _mib) {
              final estimatedFourMiB =
                  timer.elapsed * (4 * _mib / currentChunkSize);
              final fast =
                  attempts == 1 &&
                  estimatedFourMiB <= const Duration(seconds: 30);
              _lastFastChunk = fast ? DateTime.now() : null;
            }

            // 当前分片成功，跳出重试循环进入下一分片
            break;
          } catch (e) {
            _lastFastChunk = null;
            _ensureSession();
            if (isCancelled?.call() == true) {
              await abortUpload(uploadId);
              throw const UploadCancelledException();
            }
            if (attempts >= maxChunkAttempts) {
              throw Exception('分片 $i 上传失败（已重试 $maxChunkAttempts 次）: $e');
            }
            // 局部重试，绝不将整个任务进度归零！等待 500ms 重传当前片
            await Future.delayed(const Duration(milliseconds: 500));
          }
        }
      }

      // ─── 第二阶段：通知合并 ───
      if (isCancelled?.call() == true) {
        await abortUpload(uploadId);
        throw const UploadCancelledException();
      }

      onProgress?.call(0.95);

      int mergeAttempts = 0;
      const maxMergeAttempts = 3;

      while (true) {
        _ensureSession();
        if (isCancelled?.call() == true) {
          await abortUpload(uploadId);
          throw const UploadCancelledException();
        }

        mergeAttempts++;
        try {
          final mergeRes = await send(
            (client) => client.post(
              Uri.parse('$_baseUrl/upload/merge'),
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({
                'upload_id': uploadId,
                'filename': fileName,
                'total_chunks': totalChunks,
                'folder': folder,
              }),
            ),
          );

          if (mergeRes.statusCode < 200 || mergeRes.statusCode >= 300) {
            throw Exception('文件合并失败（${mergeRes.statusCode}）');
          }

          final decoded = _safeDecodeBody(mergeRes.body, mergeRes.statusCode);
          if (decoded['ok'] != true) {
            throw Exception(decoded['error'] ?? '文件合并失败');
          }

          final url = decoded['data']?['url'] as String?;
          if (url == null || url.isEmpty) {
            throw Exception('合并成功但未返回图片 URL');
          }

          onProgress?.call(1.0);
          return UrlHelper.normalize(url);
        } catch (e) {
          _ensureSession();
          if (isCancelled?.call() == true) {
            await abortUpload(uploadId);
            throw const UploadCancelledException();
          }
          if (mergeAttempts >= maxMergeAttempts) {
            rethrow;
          }
          await Future.delayed(const Duration(milliseconds: 500));
        }
      }
    } finally {
      connection?.close();
      await raf.close();
    }
  }

  /// 删除服务器上的旧图片
  Future<void> deleteImage(String url) async {
    if (url.isEmpty) return;
    try {
      await _http.post(
        Uri.parse('$_baseUrl/upload/delete'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'url': UrlHelper.imageReference(url)}),
      );
    } catch (_) {
      // 忽略删除失败
    }
  }
}
