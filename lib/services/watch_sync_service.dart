import 'dart:io';

import 'package:flutter/foundation.dart' show mapEquals;

import '../app_state/sync_settings.dart';
import '../data/local/watch_store.dart';
import 'watch_sync_document.dart';
import 'webdav_client.dart';
import 'webdav_sync_settings.dart';

/// 一次双向同步的结果（用于 UI 文案）。
class WatchSyncResult {
  const WatchSyncResult({
    required this.historyCount,
    required this.favoriteCount,
    required this.uploaded,
    required this.pulledRecords,
    this.historyChanged = false,
    this.favoritesChanged = false,
  });

  final int historyCount;
  final int favoriteCount;

  /// 云端文件是否被本次同步重写。
  final bool uploaded;

  /// 本次从云端合并进本机的条目数（含历史 + 收藏）。
  final int pulledRecords;

  /// 本次合并实际改写的本地列表（含已有条目的进度或元数据变化）。
  final bool historyChanged;
  final bool favoritesChanged;
}

/// 同步时发现云端文件无法解析：中止而不是覆盖，避免把用户的云端数据
/// 用空文档冲掉。
class WatchSyncFormatException implements Exception {
  const WatchSyncFormatException(this.message);

  final String message;

  @override
  String toString() => 'WatchSyncFormatException: $message';
}

/// 观看数据同步编排：
/// 1. GET 云端 JSON（不存在视为空文档）；
/// 2. 与本地文档按记录时间戳合并（删除用墓碑传播）；
/// 3. 云端内容与合并结果不同才 PUT（省流量、省请求次数）；
/// 4. 把合并结果写回本地存储。
///
/// [SyncStrategy.localOverwrite] 时跳过第 2、4 步：本机数据直接覆盖云端。
class WatchSyncService {
  WatchSyncService({
    required this.config,
    this.strategy = SyncStrategy.merge,
    WebDavClient? client,
  }) : _client = client ?? WebDavClient(config: config);

  final WebDavConfig config;
  final SyncStrategy strategy;
  final WebDavClient _client;

  /// 另一台设备抢先写入时的重试上限：重新 GET 后再合并一次。
  /// 两台以上设备连续抢写的概率极低，超过就直接把错误交给上层。
  static const int _maxConflictRetries = 2;

  Future<WatchSyncResult> sync(WatchStore store) async {
    for (int attempt = 0; ; attempt++) {
      final WebDavFile remoteFile = await _downloadFile();
      final SyncDocument local = SyncDocument.fromStore(
        store,
        settings: await readSyncableSettings(),
      );
      try {
        return await (strategy == SyncStrategy.localOverwrite
            ? _overwriteRemote(local, remoteFile)
            : _merge(store, local, remoteFile));
      } on WebDavException catch (error) {
        if (error.statusCode != HttpStatus.preconditionFailed ||
            attempt >= _maxConflictRetries) {
          rethrow;
        }
        // 412：本次上传依据的云端版本已被别的设备改掉。丢掉这次结果，
        // 重新 GET 后按最新云端内容再合并，避免覆盖那台设备的记录。
      }
    }
  }

  /// GET 云端同步文件；解析失败时中止而不是覆盖。
  Future<WebDavFile> _downloadFile() async {
    try {
      return await _client.downloadFile();
    } on FormatException {
      throw const WatchSyncFormatException('云端同步文件无法按 UTF-8 解析，已停止同步以避免覆盖');
    }
  }

  Future<WatchSyncResult> _merge(
    WatchStore store,
    SyncDocument local,
    WebDavFile remoteFile,
  ) async {
    final String? remoteRaw = remoteFile.content;
    SyncDocument remote;
    if (remoteRaw == null || remoteRaw.trim().isEmpty) {
      remote = SyncDocument.empty();
    } else {
      try {
        remote = SyncDocument.fromJsonString(remoteRaw);
      } on FormatException {
        throw const WatchSyncFormatException(
          '云端同步文件格式异常，已停止同步以避免覆盖，请检查远程目录中的 watch-sync.json',
        );
      }
    }

    final SyncDocument merged = mergeSyncDocuments(local, remote);
    // 设置（倍速/昵称）整块新者胜：合并结果与本地不同才落盘，
    // 避免每次同步都重写一份时间戳。
    final SyncableSettings? mergedSettings = merged.settings;
    final settingsChanged = mergedSettings != null &&
        mergedSettings.updatedAt != local.settings?.updatedAt;
    if (settingsChanged) {
      await applySyncedSettings(mergedSettings);
    }

    final bool uploaded = remoteRaw == null || !merged.sameContentAs(remote);
    if (uploaded) {
      await _client.upload(merged.toJsonString(), basedOn: remoteFile);
    }

    // 没有跨过 await 时本地快照仍然有效。等待上传或应用设置后则必须
    // 重新读取并合并，以免覆盖其间的新进度、收藏或删除。
    SyncDocument latest = local;
    SyncDocument applied = merged;
    if (uploaded || settingsChanged) {
      latest = SyncDocument.fromStore(store, settings: await readSyncableSettings());
      applied = mergeSyncDocuments(latest, remote);
    }
    final historyChanged = !applied.sameHistoryAs(latest);
    final favoritesChanged = !applied.sameFavoritesAs(latest);
    final historyDeleted = !mapEquals(applied.deletedHistory, latest.deletedHistory);
    final favoritesDeleted = !mapEquals(applied.deletedFavorites, latest.deletedFavorites);
    if (historyChanged || favoritesChanged || historyDeleted || favoritesDeleted) {
      await store.applySyncedData(
        history: historyChanged ? applied.history : null,
        favorites: favoritesChanged ? applied.favorites : null,
        deletedHistory: historyDeleted ? applied.deletedHistory : null,
        deletedFavorites: favoritesDeleted ? applied.deletedFavorites : null,
      );
    }

    return WatchSyncResult(
      historyCount: applied.history.length,
      favoriteCount: applied.favorites.length,
      uploaded: uploaded,
      pulledRecords:
          (historyChanged ? _countNew(latest.history, applied.history) : 0) +
          (favoritesChanged ? _countNew(latest.favorites, applied.favorites) : 0),
      historyChanged: historyChanged,
      favoritesChanged: favoritesChanged,
    );
  }

  /// 「以本地为准」：不读云端内容做合并，直接把本机数据写成新的云端文件。
  /// 损坏的云端文件也直接替换（用户已在界面上确认过覆盖）。
  Future<WatchSyncResult> _overwriteRemote(
    SyncDocument local,
    WebDavFile remoteFile,
  ) async {
    final String? remoteRaw = remoteFile.content;
    final SyncDocument document = SyncDocument(
      history: local.history,
      favorites: local.favorites,
      deletedHistory: local.deletedHistory,
      deletedFavorites: local.deletedFavorites,
      settings: local.settings,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    bool remoteDiffers = true;
    if (remoteRaw != null && remoteRaw.trim().isNotEmpty) {
      try {
        remoteDiffers = !SyncDocument.fromJsonString(remoteRaw).sameContentAs(document);
      } on FormatException {
        remoteDiffers = true;
      }
    }
    if (remoteDiffers) {
      await _client.upload(document.toJsonString(), basedOn: remoteFile);
    }
    return WatchSyncResult(
      historyCount: document.history.length,
      favoriteCount: document.favorites.length,
      uploaded: remoteDiffers,
      pulledRecords: 0,
    );
  }

  /// 测试连接（不读写同步文件）。
  Future<void> testConnection() => _client.testConnection();

  /// 合并后比本地多出来的条目数（仅用于提示「拉取了 N 条」）。
  static int _countNew(List<WatchSnapshot> local, List<WatchSnapshot> merged) {
    if (merged.isEmpty || local.isEmpty) return merged.length;
    final localIds = {for (final entry in local) entry.seriesId};
    return merged.where((entry) => !localIds.contains(entry.seriesId)).length;
  }
}
