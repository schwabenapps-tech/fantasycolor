import 'dart:async';
import 'dart:io';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../firebase_options.dart';

/// Topic für Massen-Pushes (Firebase Console → „Send to topic“).
const kPushTopicAll = 'all';

/// Hintergrund-Handler — muss Top-Level sein und vor `runApp` registriert werden.
@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  // Isolat: Firebase ggf. neu initialisieren. Anzeige kommt vom OS,
  // wenn die Message ein `notification`-Payload hat.
  try {
    if (Firebase.apps.isEmpty) {
      await Firebase.initializeApp(
        options: DefaultFirebaseOptions.currentPlatform,
      );
    }
  } catch (e, st) {
    debugPrint('FCM background init failed: $e\n$st');
  }
}

/// Firebase Cloud Messaging — Massen-Pushes über Topic [kPushTopicAll].
class PushMessagingService {
  PushMessagingService._();

  static final PushMessagingService instance = PushMessagingService._();

  static const _channelId = 'fantasy_push';
  static const _channelName = 'Updates & events';
  static const _channelDesc =
      'App updates and event announcements for Fairy Fantasy Color';

  final FirebaseMessaging _messaging = FirebaseMessaging.instance;
  final FlutterLocalNotificationsPlugin _local =
      FlutterLocalNotificationsPlugin();

  bool _listenersReady = false;
  bool _registered = false;

  /// Listener + iOS-Foreground-Präsentation. Keine Permission hier.
  Future<void> initialize() async {
    if (_listenersReady) return;
    try {
      await _ensureAndroidPushChannel();
      await _messaging.setForegroundNotificationPresentationOptions(
        alert: true,
        badge: false,
        sound: true,
      );

      FirebaseMessaging.onMessage.listen(_onForegroundMessage);
      FirebaseMessaging.onMessageOpenedApp.listen(_onOpenedFromPush);
      _messaging.onTokenRefresh.listen((_) {
        unawaited(_messaging.subscribeToTopic(kPushTopicAll));
      });

      _listenersReady = true;
    } catch (e, st) {
      debugPrint('PushMessagingService.initialize failed: $e\n$st');
    }
  }

  /// Nach Notification-Permission: Token + Topic `all`.
  Future<void> registerForBroadcasts() async {
    if (_registered) return;
    try {
      await initialize();

      final settings = await _messaging.requestPermission(
        alert: true,
        badge: false,
        sound: true,
        provisional: false,
        announcement: false,
        carPlay: false,
        criticalAlert: false,
      );
      final status = settings.authorizationStatus;
      if (status != AuthorizationStatus.authorized &&
          status != AuthorizationStatus.provisional) {
        debugPrint('PushMessagingService: permission not granted ($status)');
        return;
      }

      // iOS: APNs-Token abwarten, sonst bleibt getToken oft null.
      if (Platform.isIOS) {
        await _messaging.getAPNSToken();
      }

      final token = await _messaging.getToken();
      debugPrint(
        'PushMessagingService: FCM token ${token == null ? 'null' : 'ok'}',
      );

      await _messaging.subscribeToTopic(kPushTopicAll);
      _registered = true;
      debugPrint('PushMessagingService: subscribed to "$kPushTopicAll"');
    } catch (e, st) {
      debugPrint('PushMessagingService.register failed: $e\n$st');
    }
  }

  Future<void> _ensureAndroidPushChannel() async {
    if (!Platform.isAndroid) return;
    const channel = AndroidNotificationChannel(
      _channelId,
      _channelName,
      description: _channelDesc,
      importance: Importance.high,
    );
    await _local
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>()
        ?.createNotificationChannel(channel);
  }

  Future<void> _onForegroundMessage(RemoteMessage message) async {
    final notification = message.notification;
    if (notification == null) return;

    final title = notification.title;
    final body = notification.body;
    if ((title == null || title.isEmpty) && (body == null || body.isEmpty)) {
      return;
    }

    try {
      await _ensureAndroidPushChannel();
      final id = _notificationIdFor(message);
      await _local.show(
        id,
        title,
        body,
        NotificationDetails(
          android: AndroidNotificationDetails(
            _channelId,
            _channelName,
            channelDescription: _channelDesc,
            importance: Importance.high,
            priority: Priority.high,
            styleInformation: body == null || body.isEmpty
                ? null
                : BigTextStyleInformation(body),
          ),
          iOS: const DarwinNotificationDetails(
            presentAlert: true,
            presentBadge: false,
            presentSound: true,
          ),
        ),
        payload: message.data['deeplink']?.toString(),
      );
    } catch (e, st) {
      debugPrint('PushMessagingService.foreground show failed: $e\n$st');
    }
  }

  void _onOpenedFromPush(RemoteMessage message) {
    debugPrint(
      'PushMessagingService: opened from push '
      'messageId=${message.messageId} data=${message.data}',
    );
  }

  int _notificationIdFor(RemoteMessage message) {
    final raw = message.messageId ??
        '${message.sentTime?.millisecondsSinceEpoch ?? 0}'
            '${message.notification?.title ?? ''}'
            '${message.notification?.body ?? ''}';
    return raw.hashCode & 0x7fffffff;
  }
}
