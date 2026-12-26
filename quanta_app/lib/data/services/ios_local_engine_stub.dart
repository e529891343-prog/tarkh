class IosLocalEngineService {
  static bool get isSupported => false;

  static Future<String?> modelsDirectory() async => null;

  static Future<List<Map<String, Object?>>> listModels() async =>
      const <Map<String, Object?>>[];

  static Future<List<Map<String, Object?>>> importModels({
    required void Function(String name, int bytes, int? total) onProgress,
  }) async => const <Map<String, Object?>>[];

  static Future<void> deletePath(String id) async {}

  static Future<({int deletedCount, int freedBytes, List<String> deletedNames})>
  deleteBundle(String id) async => (
    deletedCount: 0,
    freedBytes: 0,
    deletedNames: const <String>[],
  );

  static Future<({bool ok, int downloadedCount, int totalBytes})>
  downloadBundle({
    required String modelId,
    required String modelName,
    required List<({String fileName, String url, int expectedBytes})> files,
    required void Function(Map<String, Object?> progress) onProgress,
  }) async => (ok: false, downloadedCount: 0, totalBytes: 0);

  static Future<bool> cancelDownload() async => false;

  static Future<({int port, String key, String? projector})> start({
    required String modelPath,
    required int contextSize,
    required int threads,
    required bool kvK8v4,
  }) async => (port: 0, key: '', projector: null);

  static Future<({bool running, String? error})> status() async =>
      (running: false, error: null);

  static Future<void> stop() async {}

  static Future<({int availableBytes, int totalBytes})> storageStats() async =>
      (availableBytes: 0, totalBytes: 0);
}
