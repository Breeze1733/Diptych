import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/app_notification.dart';
import 'api_service.dart';

/// 本地通知持久化与中转队列同步服务
class NotificationService {
  static const _prefix = 'cached_notifications_';

  // 串行化本地读改写，网络等待不占用队列。
  static Future<void> _writes = Future.value();

  static Future<T> _write<T>(Future<T> Function() action) {
    final result = _writes.then((_) => action());
    _writes = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  /// 读取本地保存的通知列表（按时间倒序）
  static Future<List<AppNotification>> loadLocalNotifications(
    String userId,
  ) async {
    if (userId.isEmpty) return [];
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('$_prefix$userId');
    if (raw == null) return [];
    try {
      final list = jsonDecode(raw) as List;
      final notifs = list
          .map((e) => AppNotification.fromJson(e as Map<String, dynamic>))
          .toList();
      notifs.sort((a, b) => b.createdAt.compareTo(a.createdAt));
      return notifs;
    } catch (_) {
      return [];
    }
  }

  /// 保存通知列表到本地
  static Future<void> saveLocalNotifications(
    String userId,
    List<AppNotification> list,
  ) async {
    if (userId.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    final jsonList = list.map((e) => e.toJson()).toList();
    if (!await prefs.setString('$_prefix$userId', jsonEncode(jsonList))) {
      throw StateError('通知未保存');
    }
  }

  /// 同步服务端待读队列（拉取 ➔ 合并入本地持久化）
  static Future<List<AppNotification>> sync(
    String userId,
    ApiService api,
  ) async {
    if (userId.isEmpty) return [];

    final pending = await api.getPendingNotifications(userId);
    return _write(() async {
      final local = await loadLocalNotifications(userId);
      if (pending.isEmpty) return local;
      final byId = {for (final item in local) item.id: item};
      for (final item in pending) {
        byId[item.id] = item.copyWith(isRead: byId[item.id]?.isRead ?? false);
      }
      final merged = byId.values.toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
      await saveLocalNotifications(userId, merged);
      // 断网时保留服务端副本，下次同步按 ID 去重再确认。
      unawaited(
        api
            .acknowledgeNotifications(userId, pending.map((n) => n.id).toList())
            .catchError((Object _) {}),
      );
      return merged;
    });
  }

  /// 标记单条通知为已读
  static Future<List<AppNotification>> markAsRead(
    String userId,
    String notificationId,
  ) => _write(() async {
    final list = await loadLocalNotifications(userId);
    final updated = list.map((n) {
      if (n.id == notificationId) {
        return n.copyWith(isRead: true);
      }
      return n;
    }).toList();
    await saveLocalNotifications(userId, updated);
    return updated;
  });

  /// 全部标记为已读
  static Future<List<AppNotification>> markAllAsRead(String userId) =>
      _write(() async {
        final list = await loadLocalNotifications(userId);
        final updated = list.map((n) => n.copyWith(isRead: true)).toList();
        await saveLocalNotifications(userId, updated);
        return updated;
      });

  /// 清空本地所有通知
  static Future<void> clearAll(String userId) => _write(() async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.remove('$_prefix$userId')) {
      throw StateError('信箱未清空');
    }
  });
}
