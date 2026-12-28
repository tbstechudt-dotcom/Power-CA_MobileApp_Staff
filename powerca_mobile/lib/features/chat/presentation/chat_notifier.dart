import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/services/notification_service.dart';
import '../../auth/domain/entities/staff.dart';
import '../data/chat_store.dart';
import '../domain/chat_models.dart';
import 'chat_room_page.dart';

/// Puts new chat messages in the phone's notification area while the app is
/// running, in front or in the background.
///
/// One notification per chat ("Arul Maniam" or "Audit team: Arul: ..."),
/// replaced as more messages come in and removed once the chat is read.
/// Nothing is shown for the chat that is open on screen. Tapping a
/// notification opens that chat.
///
/// It also reports this user as "online" to colleagues while the app is open
/// and "last seen" when it is left.
///
/// Started after sign-in ([start]) and stopped on logout ([stop]). Once the
/// app is closed completely the phone stops it; reaching a closed app needs
/// server push (Firebase), which this does not cover.
class ChatNotifier with WidgetsBindingObserver {
  ChatNotifier._();
  static final ChatNotifier instance = ChatNotifier._();

  final _store = ChatStore.instance;
  final _notifications = NotificationService();

  Staff? _me;
  RealtimeChannel? _channel;
  Timer? _poll;
  Timer? _heartbeat;
  Timer? _debounce;
  bool _checking = false;
  bool _checkAgain = false;
  bool _foreground = true;

  /// Last message time per chat as of the previous check; null before the
  /// first one, so messages already waiting at sign-in don't all pop up.
  Map<int, DateTime?>? _seen;
  final Map<int, ChatRoom> _rooms = {};
  final Set<int> _shown = {};

  Future<void> start(Staff me) async {
    if (_me?.staffId == me.staffId) return; // already running
    stop();
    _me = me;
    WidgetsBinding.instance.addObserver(this);
    _notifications.registerTapHandler('chat', (id) {
      final roomId = int.tryParse(id);
      if (roomId != null) _open(roomId);
    });
    // Every new message updates its chat row, so watching the firm's chats
    // is enough to hear about messages in any of mine.
    _channel = _store.watchFirm(me.orgId, _checkSoon);
    // "typing…" in chat lists and headers.
    _store.startTyping(me.orgId);
    // Backup in case the live connection drops.
    _poll = Timer.periodic(const Duration(seconds: 30), (_) => _check());
    // "online" for colleagues: report in now and every minute while open.
    _store.reportSeen(me, online: true);
    _heartbeat = Timer.periodic(const Duration(minutes: 1), (_) {
      if (_foreground) _store.reportSeen(me, online: true);
    });
    await _check();

    // The app was started by tapping a chat notification.
    final payload = await _notifications.takeLaunchPayload();
    if (payload != null && payload.startsWith('chat:')) {
      final roomId = int.tryParse(payload.substring(5));
      if (roomId != null) _open(roomId);
    }
  }

  void stop() {
    final me = _me;
    if (me == null) return;
    _store.reportSeen(me, online: false); // logged out: "last seen" now
    WidgetsBinding.instance.removeObserver(this);
    _heartbeat?.cancel();
    _store.stopTyping();
    _store.unwatch(_channel);
    _channel = null;
    _poll?.cancel();
    _debounce?.cancel();
    for (final id in _shown) {
      _notifications.cancelChatNotification(id);
    }
    _shown.clear();
    _rooms.clear();
    _seen = null;
    _me = null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final wasForeground = _foreground;
    _foreground = state == AppLifecycleState.resumed;
    final me = _me;
    if (_foreground) {
      _check();
      if (!wasForeground && me != null) _store.reportSeen(me, online: true);
    } else if (state == AppLifecycleState.paused && me != null) {
      // App left (home button, switched app, screen off): "last seen" now.
      _store.reportSeen(me, online: false);
    }
  }

  void _checkSoon() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 600), _check);
  }

  Future<void> _check() async {
    final me = _me;
    if (me == null) return;
    if (_checking) {
      _checkAgain = true;
      return;
    }
    _checking = true;
    try {
      final rooms = await _store.rooms(me);
      if (_me?.staffId != me.staffId) return; // logged out meanwhile
      final first = _seen == null;
      final seen = <int, DateTime?>{};
      for (final r in rooms) {
        _rooms[r.roomId] = r;
        final before = _seen?[r.roomId];
        seen[r.roomId] = r.lastMessageAt;

        if (r.unread == 0) {
          // Read here or on another device: clear its notification.
          if (_shown.remove(r.roomId)) {
            _notifications.cancelChatNotification(r.roomId);
          }
          continue;
        }
        if (first) continue;
        final isNew = r.lastMessageAt != null &&
            (before == null || r.lastMessageAt!.isAfter(before));
        if (!isNew || r.lastSenderId == me.staffId) continue;
        // Already looking at this chat.
        if (_foreground && _store.activeRoomId == r.roomId) continue;
        _show(me, r);
      }
      _seen = seen;
    } catch (e) {
      debugPrint('ChatNotifier: check failed: $e');
    } finally {
      _checking = false;
      if (_checkAgain) {
        _checkAgain = false;
        unawaited(_check());
      }
    }
  }

  void _show(Staff me, ChatRoom r) {
    final sender = _store.nameOf(me.orgId, r.lastSenderId);
    final preview = (r.lastMessage ?? '').trim();
    final text = preview.isEmpty ? 'New message' : preview;
    _shown.add(r.roomId);
    _notifications.showChatNotification(
      roomId: r.roomId,
      title: r.isGroup ? _store.titleOf(me, r) : sender,
      body: r.isGroup ? '${sender.split(' ').first}: $text' : text,
      unread: r.unread,
    );
  }

  Future<void> _open(int roomId) async {
    final me = _me;
    final navigator = NotificationService.navigatorKey.currentState;
    if (me == null || navigator == null) return;
    if (!_rooms.containsKey(roomId)) await _check();
    final room = _rooms[roomId];
    if (room == null) return;
    _shown.remove(roomId);
    _notifications.cancelChatNotification(roomId);
    if (_store.activeRoomId == roomId) return; // already open
    navigator.push(
      MaterialPageRoute(
        builder: (_) => ChatRoomPage(
          currentStaff: me,
          roomId: roomId,
          title: _store.titleOf(me, room),
          isGroup: room.isGroup,
        ),
      ),
    );
  }
}
