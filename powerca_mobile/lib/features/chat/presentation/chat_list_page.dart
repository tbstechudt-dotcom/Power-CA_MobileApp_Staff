import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../app/theme.dart';
import '../../../core/services/company_name_cache.dart';
import '../../../shared/widgets/soft_page.dart';
import '../../../shared/widgets/soft_ui.dart';
import '../../auth/domain/entities/staff.dart';
import '../data/chat_store.dart';
import '../domain/chat_models.dart';
import 'chat_room_page.dart';
import 'chat_widgets.dart';
import 'new_chat_page.dart';

/// Side menu > Chat: the staff member's direct and group chats with
/// colleagues of the same firm, newest first.
class ChatListPage extends StatefulWidget {
  final Staff currentStaff;
  const ChatListPage({super.key, required this.currentStaff});

  @override
  State<ChatListPage> createState() => _ChatListPageState();
}

class _ChatListPageState extends State<ChatListPage>
    with WidgetsBindingObserver {
  /// Phone notifications are blocked for the app, so new messages can't
  /// show in the notification area.
  bool _notificationsOff = false;

  final _store = ChatStore.instance;

  List<ChatRoom> _rooms = [];
  bool _loading = true;
  String? _error;
  int _filter = 0; // 0 all, 1 unread, 2 groups, 3 direct
  String _query = '';
  String? _firmName;

  // Search stays hidden behind the header's search icon until tapped.
  bool _searchOpen = false;
  final _searchCtrl = TextEditingController();
  final _searchFocus = FocusNode();

  RealtimeChannel? _channel;
  Timer? _reloadDebounce;
  Timer? _poll;

  Staff get _me => widget.currentStaff;

  /// Same casing as the home header: "T S MANIAM AND ASSOCIATES" ->
  /// "T S Maniam AND Associates" (short all-caps words stay).
  static String _firmTitle(String s) => s.trim().split(RegExp(r'\s+')).map((w) {
        final letters = w.replaceAll(RegExp(r'[^A-Za-z]'), '');
        if (letters.length <= 3 && letters == letters.toUpperCase()) return w;
        final i = w.indexOf(RegExp(r'[A-Za-z]'));
        if (i == -1) return w;
        return w.substring(0, i) +
            w[i].toUpperCase() +
            w.substring(i + 1).toLowerCase();
      }).join(' ');

  /// Firm name for the page title: the cached copy first, then orgmaster.
  Future<void> _loadFirmName() async {
    final cached = await CompanyNameCache.read();
    if (cached != null && mounted) setState(() => _firmName = cached);
    try {
      final row = await Supabase.instance.client
          .from('orgmaster')
          .select('orgname')
          .eq('org_id', _me.orgId)
          .maybeSingle();
      final name = row?['orgname']?.toString().trim();
      if (name != null && name.isNotEmpty && mounted) {
        setState(() => _firmName = name);
      }
    } catch (_) {
      // Keep the cached name (or the plain title).
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _checkNotifications();
    _loadFirmName();
    _load();
    _store.addListener(_scheduleReload);
    _store.typingChanged.addListener(_onTyping);
    _channel = _store.watchFirm(_me.orgId, _scheduleReload);
    // Backup in case realtime is unavailable on the network.
    _poll =
        Timer.periodic(const Duration(seconds: 20), (_) => _load(silent: true));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Back from the phone settings: see if notifications were turned on.
    if (state == AppLifecycleState.resumed) _checkNotifications();
  }

  Future<void> _checkNotifications() async {
    if (kIsWeb) return;
    try {
      final granted = await Permission.notification.isGranted;
      if (mounted) setState(() => _notificationsOff = !granted);
    } catch (_) {
      // Permission check unavailable; leave the banner hidden.
    }
  }

  Future<void> _turnOnNotifications() async {
    final status = await Permission.notification.request();
    // Blocked earlier ("Don't allow"): only the settings page can undo it.
    if (!status.isGranted) await openAppSettings();
    await _checkNotifications();
  }

  Widget _notificationBanner(SoftPalette p) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
      decoration: BoxDecoration(
        color: p.warning.withValues(alpha: p.isDark ? 0.18 : 0.10),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: p.warning.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Icon(Icons.notifications_off_outlined, color: p.warning, size: 22),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Notifications are off',
                  style: SoftText.heading(p, size: 14),
                ),
                const SizedBox(height: 2),
                Text(
                  'Turn them on to see new messages on your phone.',
                  style: SoftText.caption(p, size: 12.5),
                ),
              ],
            ),
          ),
          TextButton(
            onPressed: _turnOnNotifications,
            child: const Text('Turn on'),
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _store.removeListener(_scheduleReload);
    _store.typingChanged.removeListener(_onTyping);
    _store.unwatch(_channel);
    _reloadDebounce?.cancel();
    _poll?.cancel();
    _searchCtrl.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _openSearch() {
    setState(() => _searchOpen = true);
    // Focus once the field is on screen so the keyboard opens.
    WidgetsBinding.instance
        .addPostFrameCallback((_) => _searchFocus.requestFocus());
  }

  void _closeSearch() {
    _searchFocus.unfocus();
    _searchCtrl.clear();
    setState(() {
      _searchOpen = false;
      _query = '';
    });
  }

  void _onTyping() {
    if (mounted) setState(() {});
  }

  void _scheduleReload() {
    _reloadDebounce?.cancel();
    _reloadDebounce =
        Timer(const Duration(milliseconds: 400), () => _load(silent: true));
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final rooms = await _store.rooms(_me);
      await _store.presence(_me.orgId); // green dots on direct chats
      if (!mounted) return;
      setState(() {
        _rooms = rooms;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted || (silent && _rooms.isNotEmpty)) return;
      setState(() {
        _error = chatError(e);
        _loading = false;
      });
    }
  }

  Future<void> _open(ChatRoom room) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ChatRoomPage(
          currentStaff: _me,
          roomId: room.roomId,
          title: _store.titleOf(_me, room),
          isGroup: room.isGroup,
          photoUrl: room.photoUrl,
        ),
      ),
    );
    _load(silent: true);
  }

  /// Long-press on a chat: pin it to the top of the list, or unpin it.
  Future<void> _chatActions(ChatRoom room) async {
    HapticFeedback.selectionClick();
    final p = SoftPalette.of(context);
    final title = _store.titleOf(_me, room);
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
              child: Row(
                children: [
                  _avatarFor(room, title, size: 40),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SoftText.heading(p, size: 16),
                    ),
                  ),
                ],
              ),
            ),
            ListTile(
              leading: Icon(
                room.isPinned
                    ? Icons.push_pin_outlined
                    : Icons.push_pin_rounded,
              ),
              title: Text(room.isPinned ? 'Unpin chat' : 'Pin chat'),
              subtitle: room.isPinned
                  ? null
                  : const Text('Keep it at the top of your chats'),
              onTap: () => Navigator.pop(ctx, 'pin'),
            ),
          ],
        ),
      ),
    );
    if (action == 'pin' && mounted) await _togglePin(room);
  }

  Future<void> _togglePin(ChatRoom room) async {
    final pin = !room.isPinned;
    if (pin && _rooms.where((r) => r.isPinned).length >= ChatStore.maxPinned) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'You can pin up to ${ChatStore.maxPinned} chats. '
            'Unpin one to pin this.',
          ),
        ),
      );
      return;
    }
    // Move it straight away; the reload confirms it.
    final before = _rooms;
    setState(() {
      final updated = room.withPin(pin ? DateTime.now() : null);
      final rest = _rooms.where((r) => r.roomId != room.roomId).toList();
      final pinned = [
        if (pin) updated,
        ...rest.where((r) => r.isPinned),
      ];
      final others = [
        ...rest.where((r) => !r.isPinned),
        if (!pin) updated,
      ]..sort((a, b) => b.activityAt.compareTo(a.activityAt));
      _rooms = [...pinned, ...others];
    });
    try {
      await _store.setPinned(_me, room.roomId, pinned: pin);
    } catch (e) {
      if (!mounted) return;
      setState(() => _rooms = before);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(chatError(e))));
    }
  }

  /// Group photo, or the other person's profile photo.
  Widget _avatarFor(
    ChatRoom room,
    String title, {
    required double size,
    bool online = false,
  }) =>
      ChatAvatar(
        name: title,
        isGroup: room.isGroup,
        size: size,
        online: online,
        photoUrl:
            room.isGroup ? room.photoUrl : _store.photoOf(room.otherStaffId),
      );

  /// Groups tab: go straight to picking members for a new group.
  Future<void> _newGroup() async {
    final created = await Navigator.push<({int roomId, String name})>(
      context,
      MaterialPageRoute(builder: (_) => SelectMembersPage(currentStaff: _me)),
    );
    if (created != null && mounted) {
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => ChatRoomPage(
            currentStaff: _me,
            roomId: created.roomId,
            title: created.name,
            isGroup: true,
          ),
        ),
      );
    }
    _load(silent: true);
  }

  Future<void> _newChat() async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => NewChatPage(currentStaff: _me)),
    );
    _load(silent: true);
  }

  @override
  Widget build(BuildContext context) {
    final p = SoftPalette.of(context);
    final q = _query.trim().toLowerCase();
    final visible = _rooms.where((r) {
      if (_filter == 1 && r.unread == 0) return false;
      if (_filter == 2 && !r.isGroup) return false;
      if (_filter == 3 && r.isGroup) return false;
      return q.isEmpty || _store.titleOf(_me, r).toLowerCase().contains(q);
    }).toList();
    final unreadChats = _rooms.where((r) => r.unread > 0).length;

    return PopScope(
      // Back closes an open search first.
      canPop: !_searchOpen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _searchOpen) _closeSearch();
      },
      child: SoftScaffold(
        title: _firmName == null ? 'Chat' : _firmTitle(_firmName!),
        subtitle: 'Chat with your colleagues',
        titleSize: 16.5,
        actions: [
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 180),
            child: SoftIconButton(
              key: ValueKey(_searchOpen),
              icon: _searchOpen ? Icons.close_rounded : Icons.search_rounded,
              tooltip: _searchOpen ? 'Close search' : 'Search chats',
              onTap: _searchOpen ? _closeSearch : _openSearch,
            ),
          ),
        ],
        floatingActionButton: FloatingActionButton.extended(
          heroTag: 'chat_new',
          // Same deep blue as the work log form's "Save work log" button.
          backgroundColor: softBlue(p),
          foregroundColor: softOnBlue(p),
          onPressed: _filter == 2 ? _newGroup : _newChat,
          icon: AnimatedSwitcher(
            duration: const Duration(milliseconds: 180),
            child: Icon(
              _filter == 2 ? Icons.forum_rounded : Icons.add_comment_rounded,
              key: ValueKey(_filter == 2),
            ),
          ),
          label: AnimatedSize(
            duration: const Duration(milliseconds: 180),
            child: Text(_filter == 2 ? 'New group' : 'New chat'),
          ),
        ),
        // Same look as the Home screen: a soft blue glow in the top-right
        // corner behind the title, search and filter chips.
        homeBackground: true,
        headerBottom: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Breathing room between the title row and the search / chips.
            const SizedBox(height: 12),
            // Search bar slides open under the header when the icon is tapped.
            AnimatedSize(
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              alignment: Alignment.topCenter,
              child: _searchOpen
                  ? Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                      child: TextField(
                        controller: _searchCtrl,
                        focusNode: _searchFocus,
                        textInputAction: TextInputAction.search,
                        style: softInputTextStyle(context),
                        decoration: softInputDecoration(
                          context,
                          hint: 'Search chats',
                          icon: Icons.search_rounded,
                          pill: true,
                          dense: true,
                        ),
                        onChanged: (v) => setState(() => _query = v),
                      ),
                    )
                  : const SizedBox(width: double.infinity),
            ),
            SizedBox(
              height: 38,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                children: [
                  for (final (i, label, icon, count) in [
                    (0, 'All', Icons.forum_outlined, null),
                    (1, 'Unread', Icons.mark_chat_unread_outlined, unreadChats),
                    (2, 'Groups', Icons.groups_outlined, null),
                    (3, 'Direct', Icons.person_outline_rounded, null),
                  ]) ...[
                    if (i > 0) const SizedBox(width: 8),
                    _FilterPill(
                      label: label,
                      icon: icon,
                      count: count,
                      selected: _filter == i,
                      onTap: () => setState(() => _filter = i),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
        body: Padding(
          padding: const EdgeInsets.only(top: 14),
          child: Column(
            children: [
              if (_notificationsOff) _notificationBanner(p),
              // The chats sit on a plain white sheet (messenger style) with
              // rounded top corners, under the Home-style header.
              Expanded(
                child: Container(
                  width: double.infinity,
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(
                    color: p.surface,
                    borderRadius: const BorderRadius.vertical(
                      top: Radius.circular(28),
                    ),
                  ),
                  child: _body(p, visible),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Empty message for the current tab; a search with no hits says so.
  Widget _emptyState() {
    final searching = _query.trim().isNotEmpty;
    final groups = _rooms.where((r) => r.isGroup).length;
    if (_filter == 1 && !searching) {
      return const SoftMessage(
        icon: Icons.mark_chat_read_outlined,
        title: 'No unread chats',
        message: "You're all caught up.",
      );
    }
    if (_filter == 2 && !searching && groups == 0) {
      return SoftMessage(
        icon: Icons.groups_rounded,
        title: 'No groups yet',
        message: 'Create a group to chat with several colleagues at once, '
            'like your audit or GST team.',
        actionLabel: 'Create group',
        onAction: _newGroup,
      );
    }
    if (_filter == 3 && !searching && _rooms.length - groups == 0) {
      return SoftMessage(
        icon: Icons.person_outline_rounded,
        title: 'No direct chats yet',
        message: 'Message a colleague one-to-one.',
        actionLabel: 'New chat',
        onAction: _newChat,
      );
    }
    if (_rooms.isEmpty && !searching) {
      return SoftMessage(
        icon: Icons.chat_bubble_outline_rounded,
        title: 'No chats yet',
        message: 'Tap New chat to message a colleague or start a group.',
        actionLabel: 'New chat',
        onAction: _newChat,
      );
    }
    return const SoftMessage(
      icon: Icons.search_off_rounded,
      title: 'No matching chats',
      message: 'Try a different name.',
    );
  }

  Widget _body(SoftPalette p, List<ChatRoom> visible) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return SoftMessage(
        icon: Icons.wifi_off_rounded,
        title: "Couldn't load chats",
        message: _error,
        actionLabel: 'Retry',
        onAction: _load,
      );
    }
    if (visible.isEmpty) {
      return RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          children: [
            const SizedBox(height: 60),
            _emptyState(),
          ],
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.builder(
        padding: const EdgeInsets.fromLTRB(0, 10, 0, 96),
        itemCount: visible.length,
        itemBuilder: (context, i) => _tile(p, visible[i]),
      ),
    );
  }

  /// One chat, laid out like a messenger list: avatar, name and time on
  /// top; ticks, media icon or "typing…" and the unread count below.
  Widget _tile(SoftPalette p, ChatRoom room) {
    final title = _store.titleOf(_me, room);
    final unread = room.unread > 0;
    final mineLast =
        room.lastMessage != null && room.lastSenderId == _me.staffId;
    final typing = _store.typingLabel(_me, room.roomId, isGroup: room.isGroup);
    final online = !room.isGroup &&
        (_store.presenceOf(room.otherStaffId)?.online ?? false);

    // Messenger style: the preview stays a plain grey line; an unread chat is
    // marked by the green time and count, not by bold text.
    final green = _unreadGreen(p);
    final previewStyle = SoftText.body(
      p,
      size: 14,
      color: unread ? p.inkSoft : p.muted,
    );

    Widget preview;
    if (typing != null) {
      preview = Text(
        typing,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: SoftText.body(p, size: 14, color: green)
            .copyWith(fontWeight: FontWeight.w600),
      );
    } else if (room.lastMessage == null) {
      preview = Text(
        room.isGroup ? 'Group · ${room.memberCount} members' : '',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: previewStyle,
      );
    } else {
      final (icon, text) = _previewParts(room.lastMessage!);
      final sender = room.isGroup && !mineLast
          ? '${_store.nameOf(_me.orgId, room.lastSenderId).split(' ').first}: '
          : '';
      preview = Row(
        children: [
          if (mineLast) ...[
            Icon(
              room.othersRead ? Icons.done_all_rounded : Icons.done_rounded,
              size: 17,
              color: room.othersRead ? AppTheme.primaryColor : p.muted,
            ),
            const SizedBox(width: 3),
          ],
          if (sender.isNotEmpty) Text(sender, style: previewStyle),
          if (icon != null) ...[
            Icon(icon, size: 16, color: unread ? p.inkSoft : p.muted),
            const SizedBox(width: 4),
          ],
          Expanded(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: previewStyle,
            ),
          ),
        ],
      );
    }

    return InkWell(
      onTap: () => _open(room),
      onLongPress: () => _chatActions(room),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
        child: Row(
          children: [
            _avatarFor(room, title, size: 56, online: online),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SoftText.heading(p, size: 16.5)
                              .copyWith(fontWeight: FontWeight.w500),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        chatListTime(room.activityAt),
                        style: SoftText.caption(p, size: 12.5).copyWith(
                          color: unread ? green : p.muted,
                          fontWeight:
                              unread ? FontWeight.w600 : FontWeight.w400,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 5),
                  Row(
                    children: [
                      Expanded(child: preview),
                      if (room.isPinned) ...[
                        const SizedBox(width: 8),
                        Transform.rotate(
                          angle: 0.6,
                          child: Icon(
                            Icons.push_pin_rounded,
                            size: 17,
                            color: p.muted,
                            semanticLabel: 'Pinned',
                          ),
                        ),
                      ],
                      if (unread) ...[
                        const SizedBox(width: 8),
                        ChatUnreadBadge(
                          count: room.unread,
                          color: green,
                          textColor: Colors.white,
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Green of the unread time, unread count and "typing…" (a shade darker
  /// than [chatOnlineColor] in light mode so the small text stays readable).
  static Color _unreadGreen(SoftPalette p) =>
      p.isDark ? chatOnlineColor : const Color(0xFF16A34A);

  /// Media icon and text for a chat-list preview ("Photo", "Document: x",
  /// "Contact: x", "Location", "Job: x" come from the server trigger).
  static (IconData?, String) _previewParts(String message) {
    final m = message.replaceAll('\n', ' ');
    if (m == 'Photo') return (Icons.image_rounded, 'Photo');
    if (m == 'Location') return (Icons.location_on_rounded, 'Location');
    if (m.startsWith('Job: ')) {
      final rest = m.substring(5).trim();
      return (Icons.work_rounded, rest.isEmpty ? 'Job' : 'Job · $rest');
    }
    if (m.startsWith('Document: ')) {
      return (Icons.description_rounded, m.substring(10));
    }
    if (m.startsWith('Contact: ')) {
      return (Icons.person_rounded, m.substring(9));
    }
    return (null, m);
  }
}

/// Filter pill in the Home-style header: deep blue when selected (like the
/// work log form's From–To toggle), white with a hairline border otherwise.
class _FilterPill extends StatelessWidget {
  final String label;
  final IconData icon;
  final int? count;
  final bool selected;
  final VoidCallback onTap;

  const _FilterPill({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
    this.count,
  });

  @override
  Widget build(BuildContext context) {
    final p = SoftPalette.of(context);
    final fg = selected ? softOnBlue(p) : p.inkSoft;
    return Material(
      color: selected ? softBlue(p) : p.surface,
      shape: StadiumBorder(
        side: BorderSide(color: selected ? softBlue(p) : p.border),
      ),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 16, color: selected ? fg : p.muted),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontFamily: AppTheme.fontFamily,
                  fontSize: 13.5,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                  color: fg,
                ),
              ),
              if (count != null && count! > 0) ...[
                const SizedBox(width: 6),
                Text(
                  '$count',
                  style: TextStyle(
                    fontFamily: AppTheme.fontFamily,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: fg.withValues(alpha: 0.8),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
