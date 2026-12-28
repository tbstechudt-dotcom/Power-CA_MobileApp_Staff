import 'package:flutter/material.dart';

import '../../../app/theme.dart';
import '../../../shared/widgets/soft_page.dart';
import '../../auth/domain/entities/staff.dart';
import '../../jobs/presentation/pages/job_detail_page.dart';
import '../data/chat_store.dart';
import '../domain/chat_models.dart';
import 'chat_room_page.dart';
import 'chat_widgets.dart';
import 'new_chat_page.dart';

/// Job cards in chat: pick a chat to share a job into (from the job details
/// page), pick a job to share (from a chat's attach menu), and open a shared
/// job.

/// Orange used for job cards and the attach menu's Job button.
const chatJobColor = Color(0xFFE8590C);

/// Status dot colors, as on the Jobs pages.
Color chatJobStatusColor(SoftPalette p, String? status) {
  switch (status) {
    case 'Waiting':
      return p.warning;
    case 'Planning':
      return p.accent;
    case 'Progress':
      return p.success;
    case 'Work Done':
      return p.isDark ? const Color(0xFF2DD4BF) : const Color(0xFF0D9488);
    case 'Delivery':
      return p.leave;
    default:
      return p.muted;
  }
}

/// Opens the job details page for a job shared in a chat, read fresh from
/// the server.
Future<void> openSharedJob(
  BuildContext context,
  Staff me,
  ChatJob job,
) async {
  final messenger = ScaffoldMessenger.of(context);
  final navigator = Navigator.of(context);
  try {
    final details = await ChatStore.instance.jobDetails(job.jobId);
    if (details == null) {
      messenger.showSnackBar(
        const SnackBar(content: Text('This job is no longer available')),
      );
      return;
    }
    await navigator.push(
      MaterialPageRoute(
        builder: (_) => JobDetailPage(currentStaff: me, job: details),
      ),
    );
  } catch (e) {
    messenger.showSnackBar(
      SnackBar(content: Text("Couldn't open the job. ${chatError(e)}")),
    );
  }
}

/// Small square briefcase badge.
class ChatJobBadge extends StatelessWidget {
  final double size;
  const ChatJobBadge({super.key, this.size = 40});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: chatJobColor.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(size * 0.28),
      ),
      child: Icon(Icons.work_rounded, color: chatJobColor, size: size * 0.52),
    );
  }
}

/// One-line job summary: badge, "Job KJ/24/101", client, and description.
/// Used above the message box before a job is sent, and in the pickers.
class ChatJobPreview extends StatelessWidget {
  final ChatJob job;
  final Widget? trailing;

  const ChatJobPreview({super.key, required this.job, this.trailing});

  @override
  Widget build(BuildContext context) {
    final p = SoftPalette.of(context);
    final heading = job.client.isNotEmpty ? job.client : job.work;
    final detail = [
      if (job.jobNo.isNotEmpty) job.jobNo,
      if (job.client.isNotEmpty && job.work.isNotEmpty) job.work,
    ].join(' · ');
    return Row(
      children: [
        const ChatJobBadge(),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                heading.isEmpty ? 'Job' : heading,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: SoftText.heading(p, size: 14.5),
              ),
              if (detail.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SoftText.caption(p, size: 12.5),
                ),
              ],
            ],
          ),
        ),
        if (trailing != null) ...[const SizedBox(width: 8), trailing!],
      ],
    );
  }
}

// ------------------------------------------------------- share to a chat

/// Job details > Share: pick one of my chats, or a colleague, to send the
/// job card to. The chosen chat opens with the job ready to send, so a
/// message can be added first.
class ShareToChatPage extends StatefulWidget {
  final Staff currentStaff;
  final ChatJob job;

  const ShareToChatPage({
    super.key,
    required this.currentStaff,
    required this.job,
  });

  @override
  State<ShareToChatPage> createState() => _ShareToChatPageState();
}

class _ShareToChatPageState extends State<ShareToChatPage> {
  final _store = ChatStore.instance;
  List<ChatRoom> _rooms = [];
  List<ChatContact> _contacts = [];
  bool _loading = true;
  String? _error;
  String _query = '';
  bool _opening = false;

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
      final rooms = await _store.rooms(_me);
      final contacts = await _store.activeContacts(_me);
      await _store.presence(_me.orgId);
      if (!mounted) return;
      setState(() {
        _rooms = rooms;
        _contacts = contacts;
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

  void _openRoom(int roomId, String title, bool isGroup, String? photoUrl) {
    Navigator.pushReplacement(
      context,
      MaterialPageRoute(
        builder: (_) => ChatRoomPage(
          currentStaff: _me,
          roomId: roomId,
          title: title,
          isGroup: isGroup,
          photoUrl: photoUrl,
          shareJob: widget.job,
        ),
      ),
    );
  }

  Future<void> _openContact(ChatContact c) async {
    if (_opening) return;
    setState(() => _opening = true);
    try {
      final roomId = await _store.openDirect(_me, c.staffId);
      if (mounted) _openRoom(roomId, c.name, false, null);
    } catch (e) {
      if (!mounted) return;
      setState(() => _opening = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(chatError(e))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = SoftPalette.of(context);
    final q = _query.trim().toLowerCase();
    bool matches(String name) => q.isEmpty || name.toLowerCase().contains(q);
    final rooms = _rooms.where((r) => matches(_store.titleOf(_me, r))).toList();
    // Colleagues I have no direct chat with yet.
    final direct = {
      for (final r in _rooms)
        if (!r.isGroup) r.otherStaffId,
    };
    final contacts = _contacts
        .where((c) => !direct.contains(c.staffId))
        .where((c) => matches(c.name))
        .toList();

    Widget header(String text) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
          child: Text(text, style: SoftText.overline(p)),
        );

    Widget body;
    if (_loading) {
      body = const Center(child: CircularProgressIndicator());
    } else if (_error != null) {
      body = SoftMessage(
        icon: Icons.wifi_off_rounded,
        title: "Couldn't load chats",
        message: _error,
        actionLabel: 'Retry',
        onAction: _load,
      );
    } else if (rooms.isEmpty && contacts.isEmpty) {
      body = const SoftMessage(
        icon: Icons.search_off_rounded,
        title: 'No matching chats',
        message: 'Try a different name.',
      );
    } else {
      body = ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          if (rooms.isNotEmpty) ...[
            header('RECENT CHATS · ${rooms.length}'),
            for (final r in rooms) _roomRow(p, r),
          ],
          if (contacts.isNotEmpty) ...[
            header('OTHER COLLEAGUES · ${contacts.length}'),
            for (final c in contacts)
              ChatContactRow(contact: c, onTap: () => _openContact(c)),
          ],
        ],
      );
    }

    return ChatPickerScaffold(
      title: 'Share job',
      subtitle: 'Choose a chat',
      body: AbsorbPointer(
        absorbing: _opening,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              margin: const EdgeInsets.fromLTRB(14, 12, 14, 0),
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              decoration: BoxDecoration(
                color: p.surfaceAlt,
                borderRadius: BorderRadius.circular(16),
              ),
              child: ChatJobPreview(job: widget.job),
            ),
            ChatSearchField(
              hint: 'Search chats',
              onChanged: (v) => setState(() => _query = v),
            ),
            if (_opening) const LinearProgressIndicator(minHeight: 2),
            Expanded(child: body),
          ],
        ),
      ),
    );
  }

  Widget _roomRow(SoftPalette p, ChatRoom r) {
    final title = _store.titleOf(_me, r);
    return InkWell(
      onTap: () => _openRoom(r.roomId, title, r.isGroup, r.photoUrl),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 9, 16, 9),
        child: Row(
          children: [
            ChatAvatar(
              name: title,
              isGroup: r.isGroup,
              size: 48,
              photoUrl: r.isGroup ? r.photoUrl : _store.photoOf(r.otherStaffId),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: SoftText.heading(p, size: 15),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    r.isGroup
                        ? 'Group · ${r.memberCount} members'
                        : 'Direct chat',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: SoftText.caption(p, size: 12),
                  ),
                ],
              ),
            ),
            if (r.isPinned)
              Transform.rotate(
                angle: 0.6,
                child: Icon(Icons.push_pin_rounded, size: 16, color: p.muted),
              ),
          ],
        ),
      ),
    );
  }
}

// ------------------------------------------------------------ pick a job

/// Chat attach menu > Job: the firm's open jobs (as on the Jobs tab), with
/// search. Pops the chosen [ChatJob].
class ChatJobPickerPage extends StatefulWidget {
  final Staff currentStaff;
  const ChatJobPickerPage({super.key, required this.currentStaff});

  @override
  State<ChatJobPickerPage> createState() => _ChatJobPickerPageState();
}

class _ChatJobPickerPageState extends State<ChatJobPickerPage> {
  List<ChatJob> _jobs = [];
  bool _loading = true;
  String? _error;
  String _query = '';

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
      final jobs = await ChatStore.instance.shareableJobs(widget.currentStaff);
      if (!mounted) return;
      setState(() {
        _jobs = jobs;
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

  @override
  Widget build(BuildContext context) {
    final p = SoftPalette.of(context);
    final q = _query.trim().toLowerCase();
    final jobs = q.isEmpty
        ? _jobs
        : _jobs
            .where(
              (j) =>
                  '${j.jobNo} ${j.client} ${j.work}'.toLowerCase().contains(q),
            )
            .toList();

    Widget body;
    if (_loading) {
      body = const Center(child: CircularProgressIndicator());
    } else if (_error != null) {
      body = SoftMessage(
        icon: Icons.wifi_off_rounded,
        title: "Couldn't load jobs",
        message: _error,
        actionLabel: 'Retry',
        onAction: _load,
      );
    } else if (jobs.isEmpty) {
      body = SoftMessage(
        icon: Icons.work_outline_rounded,
        title: 'No jobs found',
        message: q.isEmpty
            ? 'There are no open jobs.'
            : 'Nothing matches "$_query".',
      );
    } else {
      body = ListView.separated(
        padding: const EdgeInsets.fromLTRB(0, 6, 0, 24),
        itemCount: jobs.length,
        separatorBuilder: (_, __) =>
            Divider(height: 1, indent: 68, color: p.border),
        itemBuilder: (context, i) {
          final j = jobs[i];
          return InkWell(
            onTap: () => Navigator.pop(context, j),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
              child: ChatJobPreview(
                job: j,
                trailing:
                    j.status == null ? null : _StatusChip(status: j.status!),
              ),
            ),
          );
        },
      );
    }

    return ChatPickerScaffold(
      title: 'Share a job',
      subtitle: _loading
          ? 'Open jobs'
          : '${_jobs.length} open job${_jobs.length == 1 ? '' : 's'}',
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ChatSearchField(
            hint: 'Search job no, client or description',
            onChanged: (v) => setState(() => _query = v),
          ),
          Expanded(child: body),
        ],
      ),
    );
  }
}

/// Status dot and name ("● Progress").
class _StatusChip extends StatelessWidget {
  final String status;
  const _StatusChip({required this.status});

  @override
  Widget build(BuildContext context) {
    final p = SoftPalette.of(context);
    final color = chatJobStatusColor(p, status);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 5),
        Text(
          status,
          style: const TextStyle(
            fontFamily: AppTheme.fontFamily,
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
          ).copyWith(color: p.inkSoft),
        ),
      ],
    );
  }
}
