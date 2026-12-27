import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import 'apple_engine_ffi.dart';

/// iOS local model storage and embedded-engine bridge.
///
/// The Flutter side owns the app-sandbox model directory and the model
/// downloader. The native side only exposes the existing in-process
/// `quanta_core` C ABI, so iOS does not need a background daemon or a
/// fork/exec helper.
class IosLocalEngineService {
  static const MethodChannel _channel = MethodChannel(
    'dev.quanta/native_engine',
  );
  static String? _modelsDir;
  static bool _cancelDownload = false;

  static bool get isSupported => const AppleEngineFfi().isSupported;

  static String _baseName(String path) {
    final cleaned = path.replaceAll('\\', '/');
    final parts = cleaned.split('/').where((s) => s.isNotEmpty).toList();
    return parts.isEmpty ? cleaned : parts.last;
  }

  static String _extension(String name) {
    final i = name.lastIndexOf('.');
    return i < 0 ? '' : name.substring(i).toLowerCase();
  }

  static String? _fallbackModelsDirectory() {
    final home = Platform.environment['HOME'];
    if (home != null && home.isNotEmpty) {
      return '$home/Documents/TarkhModels';
    }
    try {
      return '${Directory.systemTemp.parent.path}'
          '${Platform.pathSeparator}Documents${Platform.pathSeparator}TarkhModels';
    } catch (_) {
      return null;
    }
  }

  static Future<String?> modelsDirectory() async {
    if (_modelsDir != null) return _modelsDir;
    String? dir;
    try {
      dir = await _channel.invokeMethod<String>('iosModelsDirectory');
    } catch (_) {
      dir = null;
    }
    if (dir == null || dir.isEmpty) {
      dir = _fallbackModelsDirectory();
    }
    if (dir == null || dir.isEmpty) return null;
    try {
      await Directory(dir).create(recursive: true);
      _modelsDir = dir;
      return dir;
    } catch (_) {
      return null;
    }
  }

  static bool _isProjector(String name) {
    final low = name.toLowerCase();
    return _extension(name) == '.gguf' &&
        (low.contains('mmproj') || low.contains('projector'));
  }

  static bool _isCompanion(String name) {
    if (_isProjector(name)) return false;
    final low = name.toLowerCase();
    final ext = _extension(name);
    if (ext == '.pack' || ext == '.dspk' || ext == '.bin') return true;
    if (ext == '.tarkh' &&
        (low.contains('_ple.') ||
            low.contains('-ple.') ||
            low.startsWith('ple_') ||
            low.startsWith('ple-'))) {
      return true;
    }
    if (ext == '.gguf' &&
        (low.contains('dflash') ||
            low.contains('eagle') ||
            low.contains('draft') ||
            low.contains('mtp') ||
            low.contains('dspark') ||
            low.contains('hot_head'))) {
      return true;
    }
    return false;
  }

  static Future<List<Map<String, Object?>>> listModels() async {
    final dirPath = await modelsDirectory();
    if (dirPath == null) return const [];
    final dir = Directory(dirPath);
    if (!await dir.exists()) return const [];
    final out = <Map<String, Object?>>[];
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      final name = _baseName(entity.path);
      if (name.startsWith('.') || name.endsWith('.part')) continue;
      final ext = _extension(name);
      final projector = _isProjector(name);
      final companion = _isCompanion(name);
      if (ext != '.tarkh' && ext != '.gguf' && !projector && !companion) {
        continue;
      }
      final stat = await entity.stat();
      out.add(<String, Object?>{
        'id': entity.path,
        'name': name,
        'bytes': stat.size,
        'projector': projector,
        'companion': companion,
        'parts': 1,
        'source': 'imported',
        'directory': entity.parent.path,
        'fileName': name,
        'parentDir': _baseName(entity.parent.path),
        'format': ext.replaceFirst('.', ''),
      });
    }
    return out;
  }

  static Future<List<Map<String, Object?>>> importModels({
    required void Function(String name, int bytes, int? total) onProgress,
  }) async {
    final dirPath = await modelsDirectory();
    if (dirPath == null) return const [];
    List<PlatformFile> picked;
    try {
      picked = await FilePicker.pickFiles(
        type: FileType.any,
      );
    } catch (_) {
      return const [];
    }
    for (final file in picked) {
      final name = _baseName(
        file.name.isNotEmpty ? file.name : (file.path ?? ''),
      );
      if (name.isEmpty || name.endsWith('.part')) continue;
      final target = File('$dirPath${Platform.pathSeparator}$name');
      final sourceBytes = await file.length() ?? 0;
      if (await target.exists() && await target.length() == sourceBytes) {
        continue;
      }
      final part = File('${target.path}.part');
      final sink = part.openWrite();
      var copied = 0;
      try {
        await for (final chunk in file.readAsByteStream()) {
          sink.add(chunk);
          copied += chunk.length;
          onProgress(name, copied, sourceBytes > 0 ? sourceBytes : null);
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
      if (await target.exists()) await target.delete();
      await part.rename(target.path);
    }
    return listModels();
  }

  static bool _isInsideModelsDir(String path, String dirPath) {
    final filePath = File(path).absolute.path;
    final root = Directory(dirPath).absolute.path;
    return filePath == root || filePath.startsWith('$root${Platform.pathSeparator}');
  }

  static Future<void> deletePath(String id) async {
    final dirPath = await modelsDirectory();
    if (dirPath == null || !_isInsideModelsDir(id, dirPath)) return;
    final file = File(id);
    if (await file.exists()) await file.delete();
  }

  static Future<({int deletedCount, int freedBytes, List<String> deletedNames})>
  deleteBundle(String id) async {
    final dirPath = await modelsDirectory();
    if (dirPath == null || !_isInsideModelsDir(id, dirPath)) {
      return (deletedCount: 0, freedBytes: 0, deletedNames: const <String>[]);
    }
    final file = File(id);
    if (!await file.exists()) {
      return (deletedCount: 0, freedBytes: 0, deletedNames: const <String>[]);
    }
    final size = await file.length();
    final name = _baseName(file.path);
    await file.delete();
    return (deletedCount: 1, freedBytes: size, deletedNames: <String>[name]);
  }

  static Future<bool> cancelDownload() async {
    _cancelDownload = true;
    return true;
  }

  static Future<({bool ok, int downloadedCount, int totalBytes})>
  downloadBundle({
    required String modelId,
    required String modelName,
    required List<({String fileName, String url, int expectedBytes})> files,
    required void Function(Map<String, Object?> progress) onProgress,
  }) async {
    final dirPath = await modelsDirectory();
    if (dirPath == null) {
      throw Exception('iOS model directory is unavailable.');
    }
    _cancelDownload = false;
    final client = http.Client();
    var completedBytes = 0;
    var totalBytes = 0;
    var downloadedCount = 0;
    final knownTotal = files.fold<int>(
      0,
      (sum, f) => sum + (f.expectedBytes > 0 ? f.expectedBytes : 0),
    );
    try {
      for (var index = 0; index < files.length; index++) {
        if (_cancelDownload) throw Exception('cancelled');
        final f = files[index];
        final safeName = _baseName(f.fileName);
        if (safeName.isEmpty) continue;
        final target = File('$dirPath${Platform.pathSeparator}$safeName');
        final part = File('${target.path}.part');
        final minComplete = f.expectedBytes > 0
            ? (f.expectedBytes * 90) ~/ 100
            : 1;
        if (await target.exists() &&
            await target.length() >= minComplete &&
            await target.length() > 0) {
          final bytes = await target.length();
          completedBytes += bytes;
          totalBytes += bytes;
          downloadedCount++;
          continue;
        }
        final existing = await part.exists() ? await part.length() : 0;
        final request = http.Request('GET', Uri.parse(f.url));
        if (existing > 0) request.headers['Range'] = 'bytes=$existing-';
        final response = await client.send(request);
        if (response.statusCode != 200 && response.statusCode != 206) {
          throw HttpException(
            'HTTP ${response.statusCode} while downloading ${f.fileName}',
          );
        }
        final append = response.statusCode == 206 && existing > 0;
        if (!append && await part.exists()) await part.delete();
        final offset = append ? existing : 0;
        final contentLength = response.contentLength;
        final fileTotal = f.expectedBytes > 0
            ? f.expectedBytes
            : (contentLength != null && contentLength >= 0
                  ? offset + contentLength
                  : 0);
        final sink = part.openWrite(
          mode: append ? FileMode.append : FileMode.write,
        );
        var written = offset;
        final sw = Stopwatch()..start();
        var lastTick = -1000;
        try {
          await for (final chunk in response.stream) {
            if (_cancelDownload) throw Exception('cancelled');
            sink.add(chunk);
            written += chunk.length;
            final elapsed = sw.elapsedMilliseconds;
            if (elapsed - lastTick >= 250) {
              lastTick = elapsed;
              final bps = elapsed > 0 ? written / (elapsed / 1000.0) : null;
              final overallTotal = knownTotal > 0 ? knownTotal : fileTotal;
              final overall = overallTotal > 0
                  ? ((completedBytes + written) / overallTotal).clamp(0.0, 1.0)
                  : 0.0;
              final remaining = overallTotal > 0
                  ? (overallTotal - completedBytes - written).clamp(0, overallTotal)
                  : 0;
              onProgress(<String, Object?>{
                'active': true,
                'modelId': modelId,
                'fileIndex': index + 1,
                'fileCount': files.length,
                'fileName': f.fileName,
                'fileBytes': written,
                'fileTotal': fileTotal,
                'overallFraction': overall,
                'bytesPerSecond': bps,
                'etaSeconds': bps != null && bps > 0 ? (remaining / bps).ceil() : null,
                'resumedBytes': append ? existing : 0,
                'error': null,
              });
            }
          }
          await sink.flush();
        } finally {
          await sink.close();
        }
        if (await target.exists()) await target.delete();
        await part.rename(target.path);
        final actual = await target.length();
        completedBytes += actual;
        totalBytes += actual;
        downloadedCount++;
      }
      onProgress(<String, Object?>{
        'active': false,
        'modelId': modelId,
        'fileIndex': files.length,
        'fileCount': files.length,
        'fileName': files.isNotEmpty ? files.last.fileName : '',
        'fileBytes': totalBytes,
        'fileTotal': totalBytes,
        'overallFraction': 1.0,
        'bytesPerSecond': null,
        'etaSeconds': 0,
        'resumedBytes': 0,
        'error': null,
      });
      return (ok: true, downloadedCount: downloadedCount, totalBytes: totalBytes);
    } catch (error) {
      onProgress(<String, Object?>{
        'active': false,
        'modelId': modelId,
        'fileIndex': 0,
        'fileCount': files.length,
        'fileName': '',
        'fileBytes': 0,
        'fileTotal': 0,
        'overallFraction': 0.0,
        'bytesPerSecond': null,
        'etaSeconds': null,
        'resumedBytes': 0,
        'error': error.toString(),
      });
      rethrow;
    } finally {
      client.close();
    }
  }

  static Future<({int port, String key, String? projector})> start({
    required String modelPath,
    required int contextSize,
    required int threads,
    required bool kvK8v4,
  }) async {
    const ffi = AppleEngineFfi();
    if (!ffi.isSupported) {
      throw Exception('Apple quanta_core FFI is not linked into this build.');
    }
    final int port;
    try {
      port = ffi.startEmbedded(
        AppleEmbeddedConfig(
          modelPath: modelPath,
          alias: 'quanta-local',
          port: 0,
          threads: threads,
          maxCtx: contextSize,
          kvK8v4: kvK8v4,
        ),
      );
    } catch (error) {
      throw Exception('Failed to start embedded engine: $error');
    }
    return (port: port, key: '', projector: null);
  }

  static Future<({bool running, String? error})> status() async {
    const ffi = AppleEngineFfi();
    if (!ffi.isSupported) return (running: false, error: 'Apple FFI unavailable');
    final err = ffi.lastError();
    return (running: ffi.isRunning(), error: err.isEmpty ? null : err);
  }

  static Future<void> stop() async {
    const AppleEngineFfi().stopEmbedded();
  }

  static Future<({int availableBytes, int totalBytes})> storageStats() async {
    try {
      final map = await _channel.invokeMapMethod<String, Object?>(
        'storageStats',
      );
      if (map == null) return (availableBytes: 0, totalBytes: 0);
      return (
        availableBytes: (map['availableBytes'] as num?)?.toInt() ?? 0,
        totalBytes: (map['totalBytes'] as num?)?.toInt() ?? 0,
      );
    } catch (_) {
      return (availableBytes: 0, totalBytes: 0);
    }
  }
}
