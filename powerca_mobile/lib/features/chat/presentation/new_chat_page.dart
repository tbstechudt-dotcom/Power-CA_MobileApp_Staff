import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../app/theme.dart';
import '../../../shared/widgets/soft_page.dart';
import '../../../shared/widgets/soft_ui.dart';
import '../../auth/domain/entities/staff.dart';
import '../data/chat_store.dart';
import '../domain/chat_models.dart';
import 'chat_room_page.dart';
import 'chat_widgets.dart';

/// Firm contacts: tap a colleague to open (or start) a one-to-one chat, or
/// pick "New group" to start a group chat.
class NewChatPage extends StatefulWidget {
  final Staff currentStaff;
  const NewChatPage({super.key, required this.currentStaff});

  @override
  State<NewChatPage> createState() => _NewChatPageState();
}

class _NewChatPageState extends State<NewChatPage> {
  final _store = ChatStore.instance;
  List<ChatContact> _contacts = [];
  bool _loading = true;
  String? _error;
  String _query = '';
  int? _opening; // staff id being opened

  Staff get _me => widget.currentStaff;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await _store.activeContacts(_me, refresh: true);
      await _store.presence(_me.orgId);
      await _store.loadPhotos(_me.orgId);
      if (!mounted) return;
      setState(() {
        _contacts = list;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = chatError(e);
        _loading = false;
      });
    }
  }

  Future<void> _openDirect(ChatContact c) async {
    if (_opening != null) return;
    setState(() => _opening = c.staffId);
    try {
      final roomId = await _store.openDirect(_me, c.staffId);
      if (!mounted) return;
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(
          builder: (_) => ChatRoomPage(
            currentStaff: _me,
            roomId: roomId,
            title: c.name,
            isGroup: false,
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _opening = null);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(chatError(e))));
    }
  }

  Future<void> _newGroup() async {
    final created = await Navigator.push<({int roomId, String name})>(
      context,
      MaterialPageRoute(builder: (_) => SelectMembersPage(currentStaff: _me)),
    );
    if (created == null || !mounted) return;
    Navigator.pushReplacement(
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

  @override
  Widget build(BuildContext context) {
    final p = SoftPalette.of(context);
    final filtered = _filter(_contacts, _query);

    return ChatPickerScaffold(
      title: 'New chat',
      subtitle: _loading
          ? 'Firm contacts'
          : '${_contacts.length} firm contact${_contacts.length == 1 ? '' : 's'}',
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ChatSearchField(onChanged: (v) => setState(() => _query = v)),
          if (_query.trim().isEmpty)
            _ActionRow(
              icon: Icons.forum_rounded,
              title: 'New group',
              subtitle: 'Chat with several colleagues',
              onTap: _newGroup,
            ),
          Expanded(
            child: _ContactList(
              loading: _loading,
              error: _error,
              onRetry: _load,
              contacts: filtered,
              header: 'Colleagues',
              emptyTitle: 'No colleagues found',
              itemBuilder: (c) => ChatContactRow(
                contact: c,
                onTap: () => _openDirect(c),
                trailing: _opening == c.staffId
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Icon(
                        Icons.chat_bubble_outline_rounded,
                        size: 20,
                        color: p.muted,
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Pick colleagues for a group.
///
/// Without [roomId] it is step 1 of a new group: pick people, then the
/// arrow opens the name step, and the page pops `(roomId, name)` once the
/// group is created. With [roomId] it adds the picked people to that group,
/// skipping [existingIds], and pops `true`.
class SelectMembersPage extends StatefulWidget {
  final Staff currentStaff;
  final int? roomId;
  final Set<int> existingIds;

  const SelectMembersPage({
    super.key,
    required this.currentStaff,
    this.roomId,
    this.existingIds = const {},
  });

  @override
  State<SelectMembersPage> createState() => _SelectMembersPageState();
}

class _SelectMembersPageState extends State<SelectMembersPage> {
  final _store = ChatStore.instance;

  /// Picked staff ids, in the order they were picked.
  final List<int> _picked = [];

  List<ChatContact> _contacts = [];
  bool _loading = true;
  bool _saving = false;
  String? _error;
  String _query = '';

  /// Search box under the header, opened by the search icon or "Add".
  bool _searchOpen = false;
  final _searchCtrl = TextEditingController();
  final _searchFocus = FocusNode();

  bool get _isNew => widget.roomId == null;
  Staff get _me => widget.currentStaff;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _openSearch() {
    setState(() => _searchOpen = true);
    // Focus once the field is in the tree.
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

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await _store.activeContacts(_me);
      await _store.presence(_me.orgId);
      await _store.loadPhotos(_me.orgId);
      if (!mounted) return;
      setState(() {
        _contacts =
            list.where((c) => !widget.existingIds.contains(c.staffId)).toList();
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = chatError(e);
        _loading = false;
      });
    }
  }

  void _toggle(ChatContact c) {
    HapticFeedback.selectionClick();
    setState(() {
      if (!_picked.remove(c.staffId)) _picked.add(c.staffId);
    });
  }

  List<ChatContact> get _pickedContacts {
    final byId = {for (final c in _contacts) c.staffId: c};
    return [
      for (final id in _picked)
        if (byId[id] != null) byId[id]!,
    ];
  }

  Future<void> _next() async {
    if (_picked.isEmpty || _saving) return;
    FocusScope.of(context).unfocus();

    if (_isNew) {
      final created = await Navigator.push<({int roomId, String name})>(
        context,
        MaterialPageRoute(
          builder: (_) => _GroupNamePage(
            currentStaff: _me,
            members: _pickedContacts,
          ),
        ),
      );
      if (created != null && mounted) Navigator.pop(context, created);
      return;
    }

    setState(() => _saving = true);
    try {
      await _store.addMembers(widget.roomId!, _picked.toList());
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(chatError(e))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = SoftPalette.of(context);
    final filtered = _filter(_contacts, _query);
    final picked = _pickedContacts;

    final String subtitle;
    if (_loading) {
      subtitle = 'Select colleagues';
    } else if (_picked.isEmpty) {
      subtitle = _isNew ? 'Add participants' : 'Select colleagues to add';
    } else {
      subtitle = '${_picked.length} of ${_contacts.length} selected';
    }

    return PopScope(
      // Back closes an open search first.
      canPop: !_searchOpen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _searchOpen) _closeSearch();
      },
      child: ChatPickerScaffold(
        title: _isNew ? 'New group' : 'Add people',
        subtitle: subtitle,
        actions: [
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 180),
            child: SoftIconButton(
              key: ValueKey(_searchOpen),
              icon: _searchOpen ? Icons.close_rounded : Icons.search_rounded,
              tooltip: _searchOpen ? 'Close search' : 'Search colleagues',
              onTap: _searchOpen ? _closeSearch : _openSearch,
            ),
          ),
        ],
        headerBottom: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 12),
            // Search slides open under the header.
            AnimatedSize(
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              alignment: Alignment.topCenter,
              child: _searchOpen
                  ? Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                      child: TextField(
                        controller: _searchCtrl,
                        focusNode: _searchFocus,
                        textInputAction: TextInputAction.search,
                        style: softInputTextStyle(context),
                        decoration: softInputDecoration(
                          context,
                          hint: 'Search name',
                          icon: Icons.search_rounded,
                          pill: true,
                          dense: true,
                        ),
                        onChanged: (v) => setState(() => _query = v),
                      ),
                    )
                  : const SizedBox(width: double.infinity),
            ),
            // Picked people, story style: a dashed "+" then each person.
            SizedBox(
              height: _stripAvatar + 26,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                children: [
                  _AddSlot(onTap: _openSearch),
                  if (picked.isEmpty)
                    // Centred on the circle, not on circle + label.
                    Padding(
                      padding:
                          const EdgeInsets.only(left: 8, right: 16, bottom: 26),
                      child: Center(
                        child: Text(
                          _isNew
                              ? 'Tap colleagues below to add them'
                              : 'Tap colleagues below to add',
                          style: SoftText.caption(p, size: 13),
                        ),
                      ),
                    ),
                  for (final c in picked)
                    _PickedChip(contact: c, onRemove: () => _toggle(c)),
                ],
              ),
            ),
          ],
        ),
        fab: _picked.isEmpty
            ? null
            : FloatingActionButton(
                heroTag: null,
                tooltip: _isNew ? 'Next' : 'Add to group',
                // Deep blue (light) / gold (dark), like the other buttons.
                backgroundColor: softBlue(p),
                foregroundColor: softOnBlue(p),
                elevation: 3,
                shape: const CircleBorder(),
                onPressed: _saving ? null : _next,
                child: _saving
                    ? SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.5,
                          color: softOnBlue(p),
                        ),
                      )
                    : Icon(
                        _isNew
                            ? Icons.arrow_forward_rounded
                            : Icons.check_rounded,
                      ),
              ),
        body: _ContactList(
          loading: _loading,
          error: _error,
          onRetry: _load,
          contacts: filtered,
          header: 'Colleagues',
          emptyTitle: _contacts.isEmpty && !_isNew
              ? 'Everyone is already in this group'
              : 'No colleagues found',
          bottomPadding: 96, // clear of the button
          itemBuilder: (c) => ChatContactRow(
            contact: c,
            selected: _picked.contains(c.staffId),
            onTap: () => _toggle(c),
          ),
        ),
      ),
    );
  }
}

/// Step 2 of a new group: name it, review the participants, create it.
/// Pops `(roomId, name)`.
class _GroupNamePage extends StatefulWidget {
  final Staff currentStaff;
  final List<ChatContact> members;

  const _GroupNamePage({required this.currentStaff, required this.members});

  @override
  State<_GroupNamePage> createState() => _GroupNamePageState();
}

class _GroupNamePageState extends State<_GroupNamePage> {
  final _name = TextEditingController();
  bool _saving = false;
  bool _submitted = false;

  @override
  void initState() {
    super.initState();
    _name.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    setState(() => _submitted = true);
    final name = _name.text.trim();
    if (name.isEmpty || _saving) return;
    FocusScope.of(context).unfocus();
    setState(() => _saving = true);
    try {
      final roomId = await ChatStore.instance.createGroup(
        widget.currentStaff,
        name,
        [for (final m in widget.members) m.staffId],
      );
      if (mounted) Navigator.pop(context, (roomId: roomId, name: name));
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(chatError(e))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = SoftPalette.of(context);
    final showError = _submitted && _name.text.trim().isEmpty;
    final count = widget.members.length + 1; // plus me

    return ChatPickerScaffold(
      title: 'New group',
      subtitle: 'Name your group',
      fab: FloatingActionButton(
        heroTag: null,
        tooltip: 'Create group',
        // Deep blue (light) / gold (dark), like the other buttons.
        backgroundColor: softBlue(p),
        foregroundColor: softOnBlue(p),
        elevation: 3,
        shape: const CircleBorder(),
        onPressed: _saving ? null : _create,
        child: _saving
            ? SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(
                  strokeWidth: 2.5,
                  color: softOnBlue(p),
                ),
              )
            : const Icon(Icons.check_rounded),
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 110),
        children: [
          Container(
            color: p.surface,
            padding: const EdgeInsets.fromLTRB(16, 20, 16, 18),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const ChatAvatar(name: '', isGroup: true, size: 58),
                const SizedBox(width: 16),
                Expanded(
                  child: TextField(
                    controller: _name,
                    autofocus: true,
                    maxLength: 60,
                    textCapitalization: TextCapitalization.words,
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => _create(),
                    style: TextStyle(
                      fontFamily: AppTheme.fontFamily,
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                      color: p.ink,
                    ),
                    cursorColor: softBlue(p),
                    decoration: InputDecoration(
                      hintText: 'Group name (e.g. Audit team)',
                      hintStyle: TextStyle(
                        fontFamily: AppTheme.fontFamily,
                        fontSize: 16,
                        fontWeight: FontWeight.w400,
                        color: p.muted,
                      ),
                      filled: false,
                      isDense: true,
                      contentPadding: const EdgeInsets.only(top: 14, bottom: 8),
                      errorText: showError ? 'Enter a group name' : null,
                      counterStyle: SoftText.caption(p, size: 11),
                      enabledBorder: UnderlineInputBorder(
                        borderSide: BorderSide(color: p.border, width: 1.5),
                      ),
                      focusedBorder: UnderlineInputBorder(
                        borderSide: BorderSide(color: softBlue(p), width: 2),
                      ),
                      errorBorder: UnderlineInputBorder(
                        borderSide: BorderSide(color: p.danger, width: 1.5),
                      ),
                      focusedErrorBorder: UnderlineInputBorder(
                        borderSide: BorderSide(color: p.danger, width: 2),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
            child: Text(
              'Give the group a name your colleagues will recognise.',
              style: SoftText.caption(p, size: 12.5),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 24, 20, 12),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Participants',
                    style: SoftText.heading(p, size: 17),
                  ),
                ),
                Text(
                  '$count',
                  style: SoftText.caption(p, size: 13)
                      .copyWith(fontWeight: FontWeight.w600),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Wrap(
              spacing: 4,
              runSpacing: 12,
              children: [
                _MemberTile(
                  name: 'You',
                  avatarName: widget.currentStaff.name,
                  photoUrl:
                      ChatStore.instance.photoOf(widget.currentStaff.staffId),
                ),
                for (final m in widget.members)
                  _MemberTile(
                    name: m.name,
                    avatarName: m.name,
                    photoUrl: ChatStore.instance.photoOf(m.staffId),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------- pieces

List<ChatContact> _filter(List<ChatContact> list, String query) {
  final q = query.trim().toLowerCase();
  return q.isEmpty
      ? list
      : list.where((c) => c.name.toLowerCase().contains(q)).toList();
}

/// Page shared by the new-chat, new-group and share screens. Same look as
/// the chat list: the Home screen's soft blue glow behind a round back
/// button, title and [actions], then [body] on a white sheet with rounded
/// top corners. [headerBottom] sits on the glow under the title.
class ChatPickerScaffold extends StatelessWidget {
  final String title;
  final String subtitle;
  final Widget body;
  final Widget? fab;
  final List<Widget> actions;
  final Widget? headerBottom;

  const ChatPickerScaffold({
    super.key,
    required this.title,
    required this.subtitle,
    required this.body,
    this.fab,
    this.actions = const [],
    this.headerBottom,
  });

  @override
  Widget build(BuildContext context) {
    final p = SoftPalette.of(context);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: p.isDark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
      child: SoftScaffold(
        title: title,
        subtitle: subtitle,
        titleSize: 18,
        actions: actions,
        homeBackground: true,
        headerBottom: headerBottom,
        floatingActionButton: AnimatedSwitcher(
          duration: const Duration(milliseconds: 180),
          transitionBuilder: (child, a) =>
              ScaleTransition(scale: a, child: child),
          child: fab ?? const SizedBox.shrink(),
        ),
        body: Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Container(
            width: double.infinity,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: p.surface,
              borderRadius:
                  const BorderRadius.vertical(top: Radius.circular(28)),
            ),
            child: body,
          ),
        ),
      ),
    );
  }
}

/// Rounded grey search box without inner borders.
class ChatSearchField extends StatelessWidget {
  final ValueChanged<String> onChanged;
  final String hint;
  const ChatSearchField({
    super.key,
    required this.onChanged,
    this.hint = 'Search name',
  });

  @override
  Widget build(BuildContext context) {
    final p = SoftPalette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
      child: Container(
        height: 46,
        decoration: BoxDecoration(
          color: p.surfaceAlt,
          borderRadius: BorderRadius.circular(23),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 14),
        child: Row(
          children: [
            Icon(Icons.search_rounded, size: 21, color: p.muted),
            const SizedBox(width: 10),
            Expanded(
              child: TextField(
                onChanged: onChanged,
                textInputAction: TextInputAction.search,
                cursorColor: softBlue(p),
                style: TextStyle(
                  fontFamily: AppTheme.fontFamily,
                  fontSize: 15,
                  color: p.ink,
                ),
                decoration: InputDecoration(
                  hintText: hint,
                  hintStyle: TextStyle(
                    fontFamily: AppTheme.fontFamily,
                    fontSize: 15,
                    color: p.muted,
                  ),
                  filled: false,
                  isDense: true,
                  contentPadding: EdgeInsets.zero,
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  disabledBorder: InputBorder.none,
                  errorBorder: InputBorder.none,
                  focusedErrorBorder: InputBorder.none,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// "New group" style row with a filled round icon.
class _ActionRow extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  const _ActionRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = SoftPalette.of(context);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
        child: Row(
          children: [
            Container(
              width: 50,
              height: 50,
              decoration: BoxDecoration(
                color: softBlue(p),
                shape: BoxShape.circle,
              ),
              child: Icon(icon, color: softOnBlue(p), size: 22),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: SoftText.heading(p, size: 15.5)),
                  const SizedBox(height: 2),
                  Text(subtitle, style: SoftText.caption(p, size: 12.5)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Loading / error / empty states plus the contact list with a header and
/// a slim scroll bar on the right.
class _ContactList extends StatefulWidget {
  final bool loading;
  final String? error;
  final VoidCallback onRetry;
  final List<ChatContact> contacts;
  final String header;
  final String emptyTitle;
  final double bottomPadding;
  final Widget Function(ChatContact) itemBuilder;

  const _ContactList({
    required this.loading,
    required this.error,
    required this.onRetry,
    required this.contacts,
    required this.header,
    required this.emptyTitle,
    required this.itemBuilder,
    this.bottomPadding = 24,
  });

  @override
  State<_ContactList> createState() => _ContactListState();
}

class _ContactListState extends State<_ContactList> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = SoftPalette.of(context);
    final w = widget;
    if (w.loading) return const Center(child: CircularProgressIndicator());
    if (w.error != null) {
      return SoftMessage(
        icon: Icons.wifi_off_rounded,
        title: "Couldn't load contacts",
        message: w.error,
        actionLabel: 'Retry',
        onAction: w.onRetry,
      );
    }
    if (w.contacts.isEmpty) {
      return SoftMessage(
        icon: Icons.person_search_outlined,
        title: w.emptyTitle,
      );
    }
    return RawScrollbar(
      controller: _scroll,
      // Always shown, so it's clear the list goes on.
      thumbVisibility: true,
      thickness: 4,
      radius: const Radius.circular(4),
      thumbColor: p.muted.withValues(alpha: p.isDark ? 0.55 : 0.4),
      crossAxisMargin: 4,
      mainAxisMargin: 18,
      // Stop above the round button at the bottom.
      padding: EdgeInsets.only(bottom: w.bottomPadding),
      child: ListView.builder(
        controller: _scroll,
        padding: EdgeInsets.only(bottom: w.bottomPadding),
        itemCount: w.contacts.length + 1,
        itemBuilder: (context, i) {
          if (i == 0) {
            return Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
              child: Row(
                children: [
                  Expanded(
                    child:
                        Text(w.header, style: SoftText.heading(p, size: 17)),
                  ),
                  Text(
                    '${w.contacts.length}',
                    style: SoftText.caption(p, size: 13)
                        .copyWith(fontWeight: FontWeight.w600),
                  ),
                ],
              ),
            );
          }
          return w.itemBuilder(w.contacts[i - 1]);
        },
      ),
    );
  }
}

/// One colleague. With [selected] it shows a round tick on the right:
/// an empty ring, filled deep blue (gold in dark mode) once picked.
class ChatContactRow extends StatelessWidget {
  final ChatContact contact;
  final VoidCallback onTap;
  final bool? selected;
  final Widget? trailing;

  const ChatContactRow({
    super.key,
    required this.contact,
    required this.onTap,
    this.selected,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final p = SoftPalette.of(context);
    final on = selected ?? false;
    final presence = ChatStore.instance.presenceOf(contact.staffId);
    final seenLabel = chatPresenceLabel(presence);
    final online = presence?.online ?? false;
    final blue = softBlue(p);
    return Material(
      color: on
          ? blue.withValues(alpha: p.isDark ? 0.12 : 0.06)
          : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 11, 20, 11),
          child: Row(
            children: [
              ChatAvatar(
                name: contact.name,
                size: 50,
                photoUrl: ChatStore.instance.photoOf(contact.staffId),
                online: online,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      contact.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SoftText.heading(p, size: 15),
                    ),
                    if (seenLabel != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        seenLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: SoftText.caption(p, size: 12).copyWith(
                          color: online ? chatOnlineColor : null,
                          fontWeight: online ? FontWeight.w600 : null,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (trailing != null) ...[
                const SizedBox(width: 8),
                trailing!,
              ],
              if (selected != null) ...[
                const SizedBox(width: 8),
                AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  curve: Curves.easeOut,
                  width: 26,
                  height: 26,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: on ? blue : Colors.transparent,
                    border: Border.all(
                      color: on ? blue : p.muted.withValues(alpha: 0.45),
                      width: 2,
                    ),
                  ),
                  child: AnimatedScale(
                    scale: on ? 1 : 0,
                    duration: const Duration(milliseconds: 160),
                    curve: Curves.easeOutBack,
                    child: Icon(
                      Icons.check_rounded,
                      size: 16,
                      color: softOnBlue(p),
                    ),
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

/// Size of the round avatars in the picked-people strip.
const double _stripAvatar = 60;

/// First slot of the picked-people strip: a dashed "+" circle that opens
/// the search.
class _AddSlot extends StatelessWidget {
  final VoidCallback onTap;
  const _AddSlot({required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = SoftPalette.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: SizedBox(
        width: 72,
        child: Column(
          children: [
            CustomPaint(
              painter: _DashedCirclePainter(
                p.muted.withValues(alpha: p.isDark ? 0.7 : 0.55),
              ),
              child: SizedBox(
                width: _stripAvatar,
                height: _stripAvatar,
                child: Icon(Icons.add_rounded, size: 28, color: p.inkSoft),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Add',
              maxLines: 1,
              style: SoftText.caption(p, size: 12).copyWith(color: p.inkSoft),
            ),
          ],
        ),
      ),
    );
  }
}

/// Dashed outline of [_AddSlot]'s circle.
class _DashedCirclePainter extends CustomPainter {
  final Color color;
  const _DashedCirclePainter(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    const dashes = 22;
    const gap = 0.45; // share of each step left empty
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round;
    final rect = Offset.zero & size;
    final circle = rect.deflate(paint.strokeWidth / 2);
    const step = 2 * 3.141592653589793 / dashes;
    for (var i = 0; i < dashes; i++) {
      canvas.drawArc(circle, i * step, step * (1 - gap), false, paint);
    }
  }

  @override
  bool shouldRepaint(_DashedCirclePainter old) => old.color != color;
}

/// Picked person in the strip above the list; tap to remove.
class _PickedChip extends StatelessWidget {
  final ChatContact contact;
  final VoidCallback onRemove;

  const _PickedChip({required this.contact, required this.onRemove});

  @override
  Widget build(BuildContext context) {
    final p = SoftPalette.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onRemove,
      child: SizedBox(
        width: 72,
        child: Column(
          children: [
            SizedBox(
              width: _stripAvatar,
              height: _stripAvatar,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  // Thin white ring so the avatar stands out on the glow.
                  Container(
                    padding: const EdgeInsets.all(2.5),
                    decoration: BoxDecoration(
                      color: p.surface,
                      shape: BoxShape.circle,
                    ),
                    child: ChatAvatar(
                      name: contact.name,
                      size: _stripAvatar - 5,
                      photoUrl: ChatStore.instance.photoOf(contact.staffId),
                    ),
                  ),
                  Positioned(
                    right: -2,
                    bottom: -2,
                    child: Container(
                      width: 20,
                      height: 20,
                      decoration: BoxDecoration(
                        color: p.muted,
                        shape: BoxShape.circle,
                        border: Border.all(color: p.surface, width: 2),
                      ),
                      child: Icon(
                        Icons.close_rounded,
                        size: 12,
                        color: p.surface,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            Text(
              contact.name.split(' ').first,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: SoftText.caption(p, size: 12).copyWith(color: p.inkSoft),
            ),
          ],
        ),
      ),
    );
  }
}

/// Avatar with a first name under it, for the participants grid.
class _MemberTile extends StatelessWidget {
  final String name;
  final String avatarName;
  final String? photoUrl;

  const _MemberTile({
    required this.name,
    required this.avatarName,
    this.photoUrl,
  });

  @override
  Widget build(BuildContext context) {
    final p = SoftPalette.of(context);
    return SizedBox(
      width: 76,
      child: Column(
        children: [
          ChatAvatar(name: avatarName, size: 52, photoUrl: photoUrl),
          const SizedBox(height: 6),
          Text(
            name.split(' ').first,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: SoftText.caption(p, size: 12).copyWith(color: p.inkSoft),
          ),
        ],
      ),
    );
  }
}
