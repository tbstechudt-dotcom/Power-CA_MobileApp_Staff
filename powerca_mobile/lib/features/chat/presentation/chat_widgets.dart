import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';

import '../../../core/utils/error_messages.dart';
import '../../../shared/widgets/soft_page.dart';
import '../domain/chat_models.dart';

/// Round avatar: the profile or group photo when there is one, otherwise
/// initials or a group icon.
class ChatAvatar extends StatelessWidget {
  final String name;
  final bool isGroup;
  final double size;

  /// Profile or group photo; initials / group icon while it loads or if it
  /// can't be shown.
  final String? photoUrl;

  /// Green dot at the bottom right: the person is in the app now.
  final bool online;

  const ChatAvatar({
    super.key,
    required this.name,
    this.isGroup = false,
    this.size = 46,
    this.photoUrl,
    this.online = false,
  });

  @override
  Widget build(BuildContext context) {
    final p = SoftPalette.of(context);
    final color = isGroup ? p.leave : p.accent;
    final Widget fallback = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: p.tint(color), shape: BoxShape.circle),
      alignment: Alignment.center,
      child: isGroup
          ? Icon(Icons.groups_rounded, size: size * 0.5, color: color)
          : Text(
              chatInitials(name),
              style:
                  SoftText.heading(p, size: size * 0.34).copyWith(color: color),
            ),
    );
    final avatar = ChatPhoto(url: photoUrl, size: size, fallback: fallback);
    if (!online) return avatar;
    final dot = (size * 0.28).clamp(10.0, 16.0);
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          avatar,
          Positioned(
            right: 0,
            bottom: 0,
            child: Container(
              width: dot,
              height: dot,
              decoration: BoxDecoration(
                color: chatOnlineColor,
                shape: BoxShape.circle,
                border: Border.all(color: p.surface, width: 2),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A round photo of [size], showing [fallback] while it loads, when there is
/// no [url], or when it can't be loaded.
class ChatPhoto extends StatelessWidget {
  final String? url;
  final double size;
  final Widget fallback;

  const ChatPhoto({
    super.key,
    required this.url,
    required this.size,
    required this.fallback,
  });

  @override
  Widget build(BuildContext context) {
    final u = url;
    if (u == null || u.isEmpty) return fallback;
    final px = (size * MediaQuery.devicePixelRatioOf(context)).round();
    return ClipOval(
      child: SizedBox(
        width: size,
        height: size,
        child: Image.network(
          u,
          fit: BoxFit.cover,
          cacheWidth: px,
          gaplessPlayback: true,
          frameBuilder: (context, child, frame, sync) =>
              frame == null && !sync ? fallback : child,
          errorBuilder: (_, __, ___) => fallback,
        ),
      ),
    );
  }
}

/// Full-screen photo (profile or group) with pinch-to-zoom.
class ChatPhotoViewer extends StatelessWidget {
  final String title;
  final String url;

  const ChatPhotoViewer({super.key, required this.title, required this.url});

  static Future<void> open(BuildContext context, String title, String url) =>
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => ChatPhotoViewer(title: title, url: url),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 16),
        ),
      ),
      body: Center(
        child: InteractiveViewer(
          maxScale: 5,
          child: Image.network(
            url,
            errorBuilder: (_, __, ___) => const Icon(
              Icons.broken_image_outlined,
              color: Colors.white54,
              size: 48,
            ),
          ),
        ),
      ),
    );
  }
}

/// What the photo sheet returned: new photo bytes, or remove the photo.
typedef ChatPhotoChoice = ({Uint8List? bytes, bool remove});

/// Bottom sheet to take or choose a profile / group photo, or view
/// ([onView]) or remove ([canRemove]) the current one. The photo is shrunk
/// to at most 640 px. Null when cancelled or viewed.
Future<ChatPhotoChoice?> pickChatPhoto(
  BuildContext context, {
  required String title,
  bool canRemove = false,
  VoidCallback? onView,
}) async {
  final p = SoftPalette.of(context);
  final action = await showModalBottomSheet<String>(
    context: context,
    builder: (ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(title, style: SoftText.heading(p, size: 16)),
            ),
          ),
          if (onView != null)
            ListTile(
              leading: const Icon(Icons.zoom_in_rounded),
              title: const Text('View photo'),
              onTap: () => Navigator.pop(ctx, 'view'),
            ),
          if (!kIsWeb)
            ListTile(
              leading: const Icon(Icons.photo_camera_outlined),
              title: const Text('Take photo'),
              onTap: () => Navigator.pop(ctx, 'camera'),
            ),
          ListTile(
            leading: const Icon(Icons.photo_library_outlined),
            title: const Text('Choose from gallery'),
            onTap: () => Navigator.pop(ctx, 'gallery'),
          ),
          if (canRemove)
            ListTile(
              leading: Icon(Icons.delete_outline_rounded, color: p.danger),
              title: Text('Remove photo', style: TextStyle(color: p.danger)),
              onTap: () => Navigator.pop(ctx, 'remove'),
            ),
        ],
      ),
    ),
  );
  if (action == null) return null;
  if (action == 'view') {
    onView?.call();
    return null;
  }
  if (action == 'remove') return (bytes: null, remove: true);
  final shot = await ImagePicker().pickImage(
    source: action == 'camera' ? ImageSource.camera : ImageSource.gallery,
    maxWidth: 640,
    maxHeight: 640,
    imageQuality: 82,
    preferredCameraDevice: CameraDevice.front,
  );
  if (shot == null) return null;
  return (bytes: await shot.readAsBytes(), remove: false);
}

/// Avatar with a small camera badge, for screens where my photo (or a
/// group's) can be changed by tapping it.
class ChatEditableAvatar extends StatelessWidget {
  final Widget avatar;
  final double size;
  final bool busy;
  final VoidCallback? onTap;

  const ChatEditableAvatar({
    super.key,
    required this.avatar,
    required this.size,
    this.busy = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = SoftPalette.of(context);
    final badge = (size * 0.36).clamp(20.0, 30.0);
    return Semantics(
      button: onTap != null,
      label: 'Change photo',
      child: GestureDetector(
        onTap: busy ? null : onTap,
        child: SizedBox(
          width: size,
          height: size,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              avatar,
              if (busy)
                Positioned.fill(
                  child: Container(
                    decoration: const BoxDecoration(
                      color: Colors.black38,
                      shape: BoxShape.circle,
                    ),
                    alignment: Alignment.center,
                    child: SizedBox(
                      width: size * 0.36,
                      height: size * 0.36,
                      child: const CircularProgressIndicator(
                        strokeWidth: 2.5,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              Positioned(
                right: -2,
                bottom: -2,
                child: Container(
                  width: badge,
                  height: badge,
                  decoration: BoxDecoration(
                    color: p.isDark ? p.accent : const Color(0xFF1E3A8A),
                    shape: BoxShape.circle,
                    border: Border.all(color: p.surface, width: 2),
                  ),
                  child: Icon(
                    Icons.photo_camera_rounded,
                    size: badge * 0.52,
                    color: p.isDark ? p.background : Colors.white,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Green used for "online".
const chatOnlineColor = Color(0xFF22C55E);

/// "online", "last seen just now", "last seen today at 4:30 PM",
/// "last seen yesterday at 9:05 AM", "last seen 12 Dec at 6:10 PM",
/// "last seen 12 Dec 2025". Null when not known.
String? chatPresenceLabel(ChatPresence? presence) {
  if (presence == null) return null;
  if (presence.online) return 'online';
  final t = presence.lastSeen;
  final now = DateTime.now();
  if (now.difference(t).inMinutes < 1) return 'last seen just now';
  final days = DateTime(now.year, now.month, now.day)
      .difference(DateTime(t.year, t.month, t.day))
      .inDays;
  final time = DateFormat('h:mm a').format(t);
  if (days <= 0) return 'last seen today at $time';
  if (days == 1) return 'last seen yesterday at $time';
  if (t.year == now.year) {
    return 'last seen ${DateFormat('d MMM').format(t)} at $time';
  }
  return 'last seen ${DateFormat('d MMM yyyy').format(t)}';
}

/// Small filled count badge ("3", "99+").
class ChatUnreadBadge extends StatelessWidget {
  final int count;
  final Color? color;
  final Color? textColor;

  const ChatUnreadBadge({
    super.key,
    required this.count,
    this.color,
    this.textColor,
  });

  @override
  Widget build(BuildContext context) {
    final p = SoftPalette.of(context);
    return Container(
      constraints: const BoxConstraints(minWidth: 22),
      height: 22,
      padding: const EdgeInsets.symmetric(horizontal: 7),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: color ?? p.accent,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        count > 99 ? '99+' : '$count',
        style: SoftText.caption(p, size: 11.5).copyWith(
          color: textColor ?? Colors.white,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

bool _sameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

/// Chat list time: "10:42 AM", "Yesterday", "Mon", "12 Dec".
String chatListTime(DateTime t) {
  final now = DateTime.now();
  if (_sameDay(t, now)) return DateFormat('h:mm a').format(t);
  if (_sameDay(t, now.subtract(const Duration(days: 1)))) return 'Yesterday';
  if (now.difference(t).inDays < 7) return DateFormat('EEE').format(t);
  if (t.year == now.year) return DateFormat('d MMM').format(t);
  return DateFormat('d MMM yyyy').format(t);
}

/// Day separator inside a chat: "Today", "Yesterday", "Mon, 12 Dec 2026".
String chatDayLabel(DateTime t) {
  final now = DateTime.now();
  if (_sameDay(t, now)) return 'Today';
  if (_sameDay(t, now.subtract(const Duration(days: 1)))) return 'Yesterday';
  return DateFormat('EEE, d MMM yyyy').format(t);
}

String chatBubbleTime(DateTime t) => DateFormat('h:mm a').format(t);

/// User-facing error text; explains a missing server setup.
String chatError(Object e) {
  final s = e.toString();
  // Function / table missing: 006_mbchat.sql has not been run yet.
  if (s.contains('PGRST202') ||
      s.contains('PGRST205') ||
      s.contains('42883') ||
      s.contains('42P01')) {
    debugPrint('Chat server error: $s');
    return "Chat isn't set up on the server yet. Please contact your office.";
  }
  // Column missing: a later chat migration (007-010) not run yet.
  if (s.contains('PGRST204') || s.contains('42703')) {
    debugPrint('Chat column server error: $s');
    return "This chat feature isn't set up on the server yet. Please contact your office.";
  }
  return ErrorMessages.friendly(e);
}
