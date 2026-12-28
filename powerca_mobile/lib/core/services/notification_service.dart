import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Singleton service for managing local notifications
/// Handles initialization, permission requests, and notification display
class NotificationService {
  static final NotificationService _instance = NotificationService._internal();
  factory NotificationService() => _instance;
  NotificationService._internal();

  final FlutterLocalNotificationsPlugin _flutterLocalNotificationsPlugin =
      FlutterLocalNotificationsPlugin();

  bool _isInitialized = false;

  /// The app's navigator, so a tapped notification can open a page.
  static final GlobalKey<NavigatorState> navigatorKey =
      GlobalKey<NavigatorState>();

  /// Tap handlers by payload type (the part before ":", e.g. "chat").
  final Map<String, void Function(String id)> _tapHandlers = {};
  bool _launchPayloadTaken = false;

  void registerTapHandler(String type, void Function(String id) handler) {
    _tapHandlers[type] = handler;
  }

  /// Payload of the notification that started the app, given out once.
  Future<String?> takeLaunchPayload() async {
    if (_launchPayloadTaken || !_isInitialized) return null;
    _launchPayloadTaken = true;
    final details = await _flutterLocalNotificationsPlugin
        .getNotificationAppLaunchDetails();
    if (details?.didNotificationLaunchApp != true) return null;
    return details!.notificationResponse?.payload;
  }

  /// Initialize the notification service
  /// Call this once in main.dart before runApp
  Future<void> initialize() async {
    if (_isInitialized) return;

    const AndroidInitializationSettings androidSettings =
        AndroidInitializationSettings('@mipmap/ic_launcher');

    const DarwinInitializationSettings iosSettings =
        DarwinInitializationSettings(
      requestAlertPermission: true,
      requestBadgePermission: true,
      requestSoundPermission: true,
    );

    const InitializationSettings initSettings = InitializationSettings(
      android: androidSettings,
      iOS: iosSettings,
    );

    await _flutterLocalNotificationsPlugin.initialize(
      settings: initSettings,
      onDidReceiveNotificationResponse: _onNotificationTapped,
    );

    _isInitialized = true;
    debugPrint('NotificationService: Initialized');
  }

  /// Request notification permissions (Android 13+ and iOS)
  Future<bool> requestPermissions() async {
    bool granted = true;

    // Android 13+ requires explicit permission request
    final androidPlugin =
        _flutterLocalNotificationsPlugin.resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>();

    if (androidPlugin != null) {
      final result = await androidPlugin.requestNotificationsPermission();
      granted = result ?? false;
    }

    // iOS permission request
    final iosPlugin =
        _flutterLocalNotificationsPlugin.resolvePlatformSpecificImplementation<
            IOSFlutterLocalNotificationsPlugin>();

    if (iosPlugin != null) {
      final result = await iosPlugin.requestPermissions(
        alert: true,
        badge: true,
        sound: true,
      );
      granted = result ?? false;
    }

    debugPrint('NotificationService: Permission granted = $granted');
    return granted;
  }

  /// Show a leave status notification (approved/rejected)
  Future<void> showLeaveStatusNotification({
    required int leaveId,
    required String status,
    required String leaveType,
    required String dateRange,
  }) async {
    if (!_isInitialized) {
      debugPrint('NotificationService: Not initialized, skipping notification');
      return;
    }

    final isApproved = status.toLowerCase() == 'approved';

    const androidDetails = AndroidNotificationDetails(
      'leave_notifications',
      'Leave Notifications',
      channelDescription: 'Notifications for leave request status updates',
      importance: Importance.high,
      priority: Priority.high,
      showWhen: true,
      icon: '@mipmap/ic_launcher',
    );

    const iosDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: true,
      presentSound: true,
    );

    const details = NotificationDetails(
      android: androidDetails,
      iOS: iosDetails,
    );

    await _flutterLocalNotificationsPlugin.show(
      id: leaveId,
      title: 'Leave Request ${isApproved ? 'Approved' : 'Rejected'}',
      body: '$leaveType ($dateRange) has been ${status.toLowerCase()}',
      notificationDetails: details,
      payload: 'leave:$leaveId',
    );

    debugPrint(
        'NotificationService: Showed leave notification for ID $leaveId');
  }

  /// Show a new pinboard reminder notification
  Future<void> showPinboardNotification({
    required String remId,
    required String title,
    required String clientName,
    required String dueDate,
  }) async {
    if (!_isInitialized) {
      debugPrint('NotificationService: Not initialized, skipping notification');
      return;
    }

    const androidDetails = AndroidNotificationDetails(
      'pinboard_notifications',
      'Pinboard Notifications',
      channelDescription: 'Notifications for new pinboard reminders',
      importance: Importance.high,
      priority: Priority.high,
      showWhen: true,
      icon: '@mipmap/ic_launcher',
    );

    const iosDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: true,
      presentSound: true,
    );

    const details = NotificationDetails(
      android: androidDetails,
      iOS: iosDetails,
    );

    await _flutterLocalNotificationsPlugin.show(
      id: remId.hashCode,
      title: 'New Reminder: $title',
      body: 'For $clientName - Due: $dueDate',
      notificationDetails: details,
      payload: 'pinboard:$remId',
    );

    debugPrint(
        'NotificationService: Showed pinboard notification for ID $remId');
  }

  /// Chat notifications use one id per chat so a new message replaces the
  /// previous one instead of stacking up.
  static int _chatNotificationId(int roomId) => 1000000 + roomId;

  /// New chat message(s) in one chat. [title] is the person or group,
  /// [body] the latest message, [unread] how many are unread.
  Future<void> showChatNotification({
    required int roomId,
    required String title,
    required String body,
    int unread = 1,
  }) async {
    if (!_isInitialized) return;
    final details = NotificationDetails(
      android: AndroidNotificationDetails(
        'chat_messages',
        'Chat messages',
        channelDescription: 'New messages from your colleagues',
        importance: Importance.high,
        priority: Priority.high,
        category: AndroidNotificationCategory.message,
        icon: '@mipmap/ic_launcher',
        styleInformation: BigTextStyleInformation(body),
        number: unread,
        subText: unread > 1 ? '$unread new messages' : null,
        groupKey: 'powerca_chat',
      ),
      iOS: DarwinNotificationDetails(
        presentAlert: true,
        presentBadge: true,
        presentSound: true,
        threadIdentifier: 'chat_$roomId',
      ),
    );
    await _flutterLocalNotificationsPlugin.show(
      id: _chatNotificationId(roomId),
      title: title,
      body: body,
      notificationDetails: details,
      payload: 'chat:$roomId',
    );
  }

  /// Remove a chat's notification (e.g. once the chat is opened or read).
  Future<void> cancelChatNotification(int roomId) async {
    if (!_isInitialized) return;
    await _flutterLocalNotificationsPlugin.cancel(
      id: _chatNotificationId(roomId),
    );
  }

  static const int _workLogReminderId = 9001;
  static const String _workLogReminderKey = 'work_log_reminder_last_shown';

  /// Remind the staff member to log today's work.
  ///
  /// Shown at most once per calendar day: the date it was last shown is
  /// stored in SharedPreferences and later calls on the same day are ignored.
  Future<void> showWorkLogReminder() async {
    if (!_isInitialized) return;

    final prefs = await SharedPreferences.getInstance();
    final today = DateFormat('yyyy-MM-dd').format(DateTime.now());
    if (prefs.getString(_workLogReminderKey) == today) {
      debugPrint('NotificationService: Work log reminder already shown today');
      return;
    }

    const details = NotificationDetails(
      android: AndroidNotificationDetails(
        'work_log_reminders',
        'Work Log Reminders',
        channelDescription: 'Daily reminder to log your work',
        importance: Importance.defaultImportance,
        priority: Priority.defaultPriority,
        icon: '@mipmap/ic_launcher',
      ),
      iOS: DarwinNotificationDetails(presentAlert: true, presentSound: true),
    );

    await _flutterLocalNotificationsPlugin.show(
      id: _workLogReminderId,
      title: "Don't forget your work log",
      body: "You haven't logged any work for today yet.",
      notificationDetails: details,
      payload: 'worklog:$today',
    );
    await prefs.setString(_workLogReminderKey, today);
    debugPrint('NotificationService: Showed work log reminder');
  }

  /// Remove the work log reminder (e.g. once today's work is logged).
  Future<void> cancelWorkLogReminder() async {
    if (!_isInitialized) return;
    await _flutterLocalNotificationsPlugin.cancel(id: _workLogReminderId);
  }

  /// Handle notification tap
  void _onNotificationTapped(NotificationResponse response) {
    // Handle notification tap - navigate to relevant page
    // Payload format: "leave:123" or "pinboard:456"
    debugPrint(
        'NotificationService: Tapped notification with payload: ${response.payload}');

    // Navigation can be handled via global navigator key or callback
    // For now, just log the tap - navigation will be implemented if needed
    if (response.payload != null) {
      final parts = response.payload!.split(':');
      if (parts.length == 2) {
        final type = parts[0];
        final id = parts[1];
        debugPrint('NotificationService: Type=$type, ID=$id');
        _tapHandlers[type]?.call(id);
      }
    }
  }
}
