import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_native_contact_picker/flutter_native_contact_picker.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../app/theme.dart';
import '../../../core/services/notification_service.dart';
import '../../../shared/widgets/soft_page.dart';
import '../../auth/domain/entities/staff.dart';
import '../data/chat_store.dart';
import '../domain/chat_models.dart';
import 'chat_job_share.dart';
import 'chat_location.dart';
import 'chat_widgets.dart';
import 'new_chat_page.dart';

/// One conversation (direct or group), laid out like a messenger: app-bar
/// header with avatar, patterned background, bubbles with tails, time and
/// ticks inside the bubble, a floating message box, and document / photo /
/// phone-contact / location / job attachments. New messages arrive live,
/// and the header's search finds messages in the chat.
class ChatRoomPage extends StatefulWidget {
  final Staff currentStaff;
  final int roomId;
  final String title;
  final bool isGroup;

  /// Group photo as the chat list knows it (refreshed on open).
  final String? photoUrl;

  /// A job to send: shown above the message box, ready to send with an
  /// optional message (Job details > Share).
  final ChatJob? shareJob;

  const ChatRoomPage({
    super.key,
    required this.currentStaff,
    required this.roomId,
    required this.title,
    required this.isGroup,
    this.photoUrl,
    this.shareJob,
  });

  @override
  State<ChatRoomPage> createState() => _ChatRoomPageState();
}

/// Delivery state of one of my messages.
enum _Status { sending, failed, sent, read }

const _documentExtensions = [
  'pdf', 'doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx', 'txt', 'csv', 'zip', //
  'png', 'jpg', 'jpeg',
];
const _imageExtensions = ['png', 'jpg', 'jpeg', 'gif', 'webp', 'heic'];

class _ChatRoomPageState extends State<ChatRoomPage> {
  final _store = ChatStore.instance;
  final _input = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();

  /// Saved messages, sorted by id.
  final List<ChatMessage> _messages = [];
  final Set<int> _ids = {};

  /// My messages still on their way (negative ids), and those that failed.
  final List<ChatMessage> _pending = [];
  final Set<int> _failed = {};
  int _tempId = 0;

  List<ChatMember> _members = [];
  bool _loading = true;
  String? _error;
  bool _showJump = false;

  /// Who created this group (for the "created this group" card).
  int? _creatorId;

  /// Group photo, and whether a new one is being saved.
  String? _roomPhoto;
  bool _photoBusy = false;

  /// Job waiting above the message box to be sent.
  ChatJob? _draftJob;

  RealtimeChannel? _channel;
  Timer? _poll;
  Timer? _readDebounce;

  // Search inside the chat.
  bool _searchOpen = false;
  final _searchCtrl = TextEditingController();
  final _searchFocus = FocusNode();
  Timer? _searchDebounce;
  int _searchRun = 0;
  int _revealRun = 0;
  bool _searching = false;

  /// The search that [_matches] are for (lower case), and the matching
  /// message ids, newest first. [_matchIndex] is the one shown.
  String _searchQuery = '';
  List<int> _matches = [];
  int _matchIndex = 0;
  final Map<int, GlobalKey> _matchKeys = {};

  Staff get _me => widget.currentStaff;
  bool get _hasText => _input.text.trim().isNotEmpty;
  bool get _canSend => _hasText || _draftJob != null;

  @override
  void initState() {
    super.initState();
    _roomPhoto = widget.photoUrl;
    _draftJob = widget.shareJob;
    // No notifications for this chat while it is open; clear any shown.
    _store.roomOpened(widget.roomId);
    NotificationService().cancelChatNotification(widget.roomId);
    _input.addListener(() {
      setState(() {});
      // Lets the others see "typing…".
      if (_hasText) _store.sendTyping(_me, widget.roomId);
    });
    _store.typingChanged.addListener(_onTyping);
    if (widget.isGroup) {
      _store.roomInfo(widget.roomId).then((info) {
        if (!mounted) return;
        setState(() {
          _creatorId = info.creatorId;
          _roomPhoto = info.photoUrl;
        });
      }).catchError((_) {});
    }
    _scroll.addListener(() {
      final show = _scroll.hasClients && _scroll.offset > 400;
      if (show != _showJump) setState(() => _showJump = show);
    });
    _load();
    _loadMembers();
    _channel = _store.watchRoom(widget.roomId, _receive);
    // Backup for realtime, and refreshes the read ticks.
    _poll = Timer.periodic(const Duration(seconds: 8), (_) {
      _fetchNew();
      _loadMembers();
    });
  }

  @override
  void dispose() {
    _store.roomClosed(widget.roomId);
    _store.typingChanged.removeListener(_onTyping);
    _store.unwatch(_channel);
    _poll?.cancel();
    _readDebounce?.cancel();
    _searchDebounce?.cancel();
    _input.dispose();
    _focus.dispose();
    _scroll.dispose();
    _searchCtrl.dispose();
    _searchFocus.dispose();
    _store.markRead(_me, widget.roomId).catchError((_) {});
    super.dispose();
  }

  void _onTyping() {
    if (mounted) setState(() {});
  }

  // ------------------------------------------------------------------ data

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await _store.messages(widget.roomId);
      if (!mounted) return;
      setState(() {
        _messages
          ..clear()
          ..addAll(list);
        _ids
          ..clear()
          ..addAll(list.map((m) => m.id));
        _loading = false;
      });
      _markReadSoon();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = chatError(e);
        _loading = false;
      });
    }
  }

  Future<void> _loadMembers() async {
    try {
      await _store.contacts(_me.orgId);
      final m = await _store.members(widget.roomId);
      await _store.presence(_me.orgId); // online / last seen for the header
      await _store.loadPhotos(_me.orgId);
      if (mounted) setState(() => _members = m);
    } catch (_) {
      // Members only feed the subtitle and ticks; the chat works without.
    }
  }

  Future<void> _fetchNew() async {
    if (_loading || _error != null) return;
    try {
      final after = _messages.isEmpty ? 0 : _messages.last.id;
      for (final m in await _store.messagesAfter(widget.roomId, after)) {
        _receive(m);
      }
    } catch (_) {
      // Try again on the next tick.
    }
  }

  void _receive(ChatMessage m) {
    if (!mounted || _ids.contains(m.id)) return;
    setState(() {
      _ids.add(m.id);
      _messages
        ..add(m)
        ..sort((a, b) => a.id.compareTo(b.id));
      // My own message came back through realtime before the send call
      // returned: drop the matching placeholder.
      if (m.senderId == _me.staffId) {
        final i = _pending.indexWhere(
          (t) =>
              !_failed.contains(t.id) &&
              t.body == m.body &&
              t.fileName == m.fileName &&
              t.job?.jobId == m.job?.jobId,
        );
        if (i >= 0) _pending.removeAt(i);
      }
    });
    if (m.senderId != _me.staffId) _markReadSoon();
  }

  void _markReadSoon() {
    _readDebounce?.cancel();
    _readDebounce = Timer(const Duration(milliseconds: 600), () {
      _store.markRead(_me, widget.roomId).catchError((_) {});
    });
  }

  // --------------------------------------------------------------- sending

  /// Sends [text], or what is typed, with the waiting job card if any (the
  /// typed text is then its message).
  void _sendText([String? text]) {
    final body = (text ?? _input.text).trim();
    final job = text == null ? _draftJob : null;
    if (body.isEmpty && job == null) return;
    if (text == null) _input.clear();
    if (job != null) setState(() => _draftJob = null);
    _queue(
      ChatMessage(
        id: --_tempId,
        roomId: widget.roomId,
        senderId: _me.staffId,
        body: body,
        createdAt: DateTime.now(),
        fileType: job == null ? null : 'job',
        job: job,
      ),
    );
  }

  void _sendFile(Uint8List bytes, String name, {required bool isImage}) {
    if (bytes.length > ChatStore.maxFileBytes) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Files must be 10 MB or smaller')),
      );
      return;
    }
    // Whatever is typed goes with the file as its caption.
    final caption = _input.text.trim();
    _input.clear();
    _queue(
      ChatMessage(
        id: --_tempId,
        roomId: widget.roomId,
        senderId: _me.staffId,
        body: caption,
        createdAt: DateTime.now(),
        fileName: name,
        fileSize: bytes.length,
        fileType: isImage ? 'image' : 'document',
        localBytes: bytes,
      ),
    );
  }

  void _sendContact(String name, String phone) {
    _queue(
      ChatMessage(
        id: --_tempId,
        roomId: widget.roomId,
        senderId: _me.staffId,
        body: '',
        createdAt: DateTime.now(),
        fileName: name,
        fileType: 'contact',
        contactPhone: phone,
      ),
    );
  }

  /// Attach menu > Location: find where I am, confirm, send.
  Future<void> _shareLocation() async {
    final pick = await showChatLocationSheet(context);
    if (pick == null || !mounted) return;
    _queue(
      ChatMessage(
        id: --_tempId,
        roomId: widget.roomId,
        senderId: _me.staffId,
        body: '',
        createdAt: DateTime.now(),
        fileName: pick.address,
        fileType: 'location',
        latitude: pick.latitude,
        longitude: pick.longitude,
      ),
    );
  }

  void _queue(ChatMessage temp) {
    setState(() => _pending.add(temp));
    _jumpToLatest();
    _deliver(temp);
  }

  Future<void> _deliver(ChatMessage temp) async {
    try {
      final saved = temp.isJob
          ? await _store.sendJob(
              _me,
              widget.roomId,
              job: temp.job!,
              caption: temp.body,
            )
          : temp.isLocation
              ? await _store.sendLocation(
                  _me,
                  widget.roomId,
                  latitude: temp.latitude!,
                  longitude: temp.longitude!,
                  address: temp.fileName,
                )
              : temp.isContact
                  ? await _store.sendContact(
                      _me,
                      widget.roomId,
                      name: temp.fileName!,
                      phone: temp.contactPhone!,
                    )
                  : temp.localBytes != null
                      ? await _store.sendFile(
                          _me,
                          widget.roomId,
                          bytes: temp.localBytes!,
                          fileName: temp.fileName!,
                          isImage: temp.isImage,
                          caption: temp.body,
                        )
                      : await _store.send(_me, widget.roomId, temp.body);
      if (!mounted) return;
      setState(() => _pending.removeWhere((t) => t.id == temp.id));
      _receive(saved);
    } catch (e) {
      if (!mounted) return;
      setState(() => _failed.add(temp.id));
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Not sent. ${chatError(e)}')),
      );
    }
  }

  void _retry(ChatMessage temp) {
    setState(() => _failed.remove(temp.id));
    _deliver(temp);
  }

  void _jumpToLatest() {
    if (_scroll.hasClients) {
      _scroll.animateTo(
        0,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    }
  }

  _Status _statusOf(ChatMessage m) {
    if (m.id < 0) {
      return _failed.contains(m.id) ? _Status.failed : _Status.sending;
    }
    final others = _members.where((x) => x.staffId != _me.staffId).toList();
    if (others.isNotEmpty &&
        others.every(
          (x) => x.lastReadAt != null && !x.lastReadAt!.isBefore(m.createdAt),
        )) {
      return _Status.read;
    }
    return _Status.sent;
  }

  // ----------------------------------------------------------- attachments

  Future<void> _showAttachMenu() async {
    final p = SoftPalette.of(context);
    Widget option(
      IconData icon,
      String label,
      Color color,
      String value,
      BuildContext ctx,
    ) =>
        _AttachOption(
          icon: icon,
          label: label,
          color: color,
          onTap: () => Navigator.pop(ctx, value),
        );
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
          child: GridView.count(
            crossAxisCount: 3,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            childAspectRatio: 1.05,
            children: [
              option(
                Icons.insert_drive_file_rounded,
                'Document',
                const Color(0xFF5B5FE0),
                'document',
                ctx,
              ),
              option(
                Icons.photo_camera_rounded,
                'Camera',
                p.accent,
                'camera',
                ctx,
              ),
              option(
                Icons.photo_library_rounded,
                'Gallery',
                const Color(0xFFD6336C),
                'gallery',
                ctx,
              ),
              option(
                Icons.location_on_rounded,
                'Location',
                const Color(0xFF2F9E44),
                'location',
                ctx,
              ),
              option(
                Icons.person_rounded,
                'Contact',
                const Color(0xFF0C8599),
                'contact',
                ctx,
              ),
              option(Icons.work_rounded, 'Job', chatJobColor, 'job', ctx),
            ],
          ),
        ),
      ),
    );
    switch (choice) {
      case 'document':
        await _pickFile(document: true);
      case 'gallery':
        await _pickFile(document: false);
      case 'camera':
        await _takePhoto();
      case 'contact':
        await _pickContact();
      case 'location':
        await _shareLocation();
      case 'job':
        await _pickJob();
    }
  }

  /// Attach menu > Job: pick one of the firm's jobs; it waits above the
  /// message box so a message can go with it.
  Future<void> _pickJob() async {
    final job = await Navigator.push<ChatJob>(
      context,
      MaterialPageRoute(builder: (_) => ChatJobPickerPage(currentStaff: _me)),
    );
    if (job == null || !mounted) return;
    setState(() => _draftJob = job);
    _focus.requestFocus();
  }

  /// Opens the phone's contact list; the chosen name and number are sent.
  Future<void> _pickContact() async {
    try {
      final c = await FlutterNativeContactPicker().selectPhoneNumber();
      if (c == null || !mounted) return;
      final phone =
          (c.selectedPhoneNumber ?? c.phoneNumbers?.firstOrNull ?? '').trim();
      if (phone.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('That contact has no phone number')),
        );
        return;
      }
      final name = (c.fullName ?? '').trim();
      _sendContact(name.isEmpty ? phone : name, phone);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text("Couldn't open your contacts. ${chatError(e)}"),
          ),
        );
      }
    }
  }

  Future<void> _callContact(ChatMessage m) async {
    final number = m.contactPhone!.replaceAll(RegExp(r'[^0-9+]'), '');
    final ok = await launchUrl(Uri(scheme: 'tel', path: number));
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No app found to make calls')),
      );
    }
  }

  Future<void> _pickFile({required bool document}) async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: document ? FileType.custom : FileType.image,
        allowedExtensions: document ? _documentExtensions : null,
        withData: true,
      );
      final file = result?.files.firstOrNull;
      if (file == null) return;
      var bytes = file.bytes;
      if (bytes == null && file.path != null) {
        bytes = await File(file.path!).readAsBytes();
      }
      if (bytes == null || !mounted) return;
      final ext = (file.extension ?? '').toLowerCase();
      _sendFile(
        bytes,
        file.name,
        isImage: !document || _imageExtensions.contains(ext),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text("Couldn't open the file. ${chatError(e)}")),
        );
      }
    }
  }

  Future<void> _takePhoto() async {
    try {
      final shot = await ImagePicker().pickImage(
        source: ImageSource.camera,
        imageQuality: 80,
        maxWidth: 2000,
      );
      if (shot == null) return;
      final bytes = await shot.readAsBytes();
      if (!mounted) return;
      _sendFile(
        bytes,
        'Photo_${DateTime.now().millisecondsSinceEpoch}.jpg',
        isImage: true,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text("Couldn't open the camera. ${chatError(e)}")),
        );
      }
    }
  }

  Future<void> _openFile(ChatMessage m) async {
    if (m.isJob) {
      await openSharedJob(context, _me, m.job!);
      return;
    }
    if (m.isLocation) {
      final ok = await openChatLocation(m.latitude!, m.longitude!);
      if (!ok && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('No maps app found')),
        );
      }
      return;
    }
    if (m.isContact) {
      await _callContact(m);
      return;
    }
    if (m.isImage) {
      await Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => _ImageViewer(message: m)),
      );
      return;
    }
    if (m.fileUrl == null) return; // still uploading
    final ok = await launchUrl(
      Uri.parse(m.fileUrl!),
      mode: LaunchMode.externalApplication,
    );
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No app found to open this file')),
      );
    }
  }

  Future<void> _messageActions(ChatMessage m) async {
    HapticFeedback.selectionClick();
    final failed = _failed.contains(m.id);
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (m.body.trim().isNotEmpty)
              ListTile(
                leading: const Icon(Icons.copy_rounded),
                title: const Text('Copy text'),
                onTap: () => Navigator.pop(ctx, 'copy'),
              ),
            if (m.isLocation) ...[
              ListTile(
                leading: const Icon(Icons.map_outlined),
                title: const Text('Open in Maps'),
                onTap: () => Navigator.pop(ctx, 'maps'),
              ),
              ListTile(
                leading: const Icon(Icons.copy_rounded),
                title: const Text('Copy address'),
                onTap: () => Navigator.pop(ctx, 'copyplace'),
              ),
            ],
            if (m.isContact) ...[
              ListTile(
                leading: const Icon(Icons.call_rounded),
                title: Text('Call ${m.fileName}'),
                onTap: () => Navigator.pop(ctx, 'call'),
              ),
              ListTile(
                leading: const Icon(Icons.copy_rounded),
                title: const Text('Copy number'),
                onTap: () => Navigator.pop(ctx, 'copynumber'),
              ),
            ],
            if (m.isJob) ...[
              ListTile(
                leading: const Icon(Icons.work_outline_rounded),
                title: const Text('View job'),
                onTap: () => Navigator.pop(ctx, 'job'),
              ),
              if (m.job!.jobNo.isNotEmpty)
                ListTile(
                  leading: const Icon(Icons.copy_rounded),
                  title: const Text('Copy job number'),
                  onTap: () => Navigator.pop(ctx, 'copyjob'),
                ),
            ],
            if (m.hasFile && m.fileUrl != null)
              ListTile(
                leading: const Icon(Icons.open_in_new_rounded),
                title: Text(m.isImage ? 'View photo' : 'Open document'),
                onTap: () => Navigator.pop(ctx, 'open'),
              ),
            if (failed) ...[
              ListTile(
                leading: const Icon(Icons.refresh_rounded),
                title: const Text('Try again'),
                onTap: () => Navigator.pop(ctx, 'retry'),
              ),
              ListTile(
                leading: const Icon(Icons.delete_outline_rounded),
                title: const Text('Remove'),
                onTap: () => Navigator.pop(ctx, 'remove'),
              ),
            ],
          ],
        ),
      ),
    );
    if (!mounted) return;
    switch (action) {
      case 'copy':
        await Clipboard.setData(ClipboardData(text: m.body));
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Message copied'),
            duration: Duration(seconds: 1),
          ),
        );
      case 'maps':
        await _openFile(m);
      case 'copyplace':
        await Clipboard.setData(
          ClipboardData(
            text: chatPlaceName(m.fileName ?? '').isNotEmpty
                ? chatPlaceName(m.fileName!)
                : chatCoordinates(m.latitude!, m.longitude!),
          ),
        );
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Address copied'),
            duration: Duration(seconds: 1),
          ),
        );
      case 'copynumber':
        await Clipboard.setData(ClipboardData(text: m.contactPhone!));
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Number copied'),
            duration: Duration(seconds: 1),
          ),
        );
      case 'call':
        await _callContact(m);
      case 'job':
        await _openFile(m);
      case 'copyjob':
        await Clipboard.setData(ClipboardData(text: m.job!.jobNo));
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Job number copied'),
            duration: Duration(seconds: 1),
          ),
        );
      case 'open':
        await _openFile(m);
      case 'retry':
        _retry(m);
      case 'remove':
        setState(() {
          _pending.removeWhere((t) => t.id == m.id);
          _failed.remove(m.id);
        });
    }
  }

  // ------------------------------------------------------------ group info

  Future<void> _showGroupInfo() async {
    await _loadMembers();
    if (!mounted) return;
    final p = SoftPalette.of(context);

    // Me first, then admins, then everyone else by name.
    String nameOf(ChatMember m) => _store.nameOf(_me.orgId, m.staffId);
    final members = [..._members]..sort((a, b) {
        if (a.staffId == _me.staffId) return -1;
        if (b.staffId == _me.staffId) return 1;
        if (a.isAdmin != b.isAdmin) return a.isAdmin ? -1 : 1;
        return nameOf(a).compareTo(nameOf(b));
      });
    final count = members.length;

    final action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: false,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        return ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(ctx).size.height * 0.88,
          ),
          child: Container(
            decoration: BoxDecoration(
              color: p.background,
              borderRadius:
                  const BorderRadius.vertical(top: Radius.circular(28)),
            ),
            clipBehavior: Clip.antiAlias,
            child: SafeArea(
              top: false,
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.only(bottom: 20),
                children: [
                  // ---- drag handle
                  Center(
                    child: Container(
                      margin: const EdgeInsets.only(top: 10),
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                        color: p.muted.withValues(alpha: 0.3),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),

                  // ---- header: avatar, name, member count, actions
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 22, 20, 22),
                    child: Column(
                      children: [
                        ChatEditableAvatar(
                          size: 76,
                          onTap: () => Navigator.pop(ctx, 'photo'),
                          avatar: ChatAvatar(
                            name: widget.title,
                            isGroup: true,
                            size: 76,
                            photoUrl: _roomPhoto,
                          ),
                        ),
                        const SizedBox(height: 14),
                        Text(
                          widget.title,
                          textAlign: TextAlign.center,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: SoftText.title(p, size: 21),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Group · $count member${count == 1 ? '' : 's'}',
                          style: SoftText.caption(p, size: 13),
                        ),
                        const SizedBox(height: 20),
                        Row(
                          children: [
                            Expanded(
                              child: SoftPillButton(
                                label: 'Add people',
                                icon: Icons.person_add_alt_1_rounded,
                                height: 46,
                                onPressed: () => Navigator.pop(ctx, 'add'),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: SoftPillButton(
                                label: 'Leave group',
                                icon: Icons.logout_rounded,
                                variant: SoftPillVariant.danger,
                                height: 46,
                                onPressed: () => Navigator.pop(ctx, 'leave'),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),

                  // ---- members
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 0, 24, 10),
                    child: Row(
                      children: [
                        Text('Members', style: SoftText.heading(p, size: 15)),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: p.surfaceAlt,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            '$count',
                            style: SoftText.caption(p, size: 12)
                                .copyWith(fontWeight: FontWeight.w700),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    margin: const EdgeInsets.symmetric(horizontal: 16),
                    decoration: BoxDecoration(
                      color: p.surface,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: p.border),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      children: [
                        for (var i = 0; i < members.length; i++) ...[
                          if (i > 0)
                            Divider(height: 1, indent: 70, color: p.border),
                          _memberRow(ctx, p, members[i], nameOf(members[i])),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
    if (!mounted || action == null) return;
    if (action.startsWith('dm:')) {
      await _messageMember(int.parse(action.substring(3)));
    } else if (action == 'photo') {
      await _changeGroupPhoto();
    } else if (action == 'add') {
      await _addPeople();
    } else if (action == 'leave') {
      final ok = await showSoftConfirmDialog(
        context,
        title: 'Leave group?',
        message: "You'll stop getting messages from ${widget.title}.",
        confirmLabel: 'Leave',
        destructive: true,
      );
      if (!ok || !mounted) return;
      try {
        await _store.leaveGroup(_me, widget.roomId);
        if (mounted) Navigator.pop(context);
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(chatError(e))));
        }
      }
    }
  }

  /// One person in the group info sheet. Tapping someone else opens a
  /// one-to-one chat with them.
  Widget _memberRow(
    BuildContext ctx,
    SoftPalette p,
    ChatMember m,
    String name,
  ) {
    final isMe = m.staffId == _me.staffId;
    final presence = isMe ? null : _store.presenceOf(m.staffId);
    final seenLabel = chatPresenceLabel(presence);

    Widget tag(String text, Color color) => Container(
          margin: const EdgeInsets.only(left: 6),
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
          decoration: BoxDecoration(
            color: p.tint(color),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            text,
            style: SoftText.caption(p, size: 11)
                .copyWith(color: color, fontWeight: FontWeight.w700),
          ),
        );

    return InkWell(
      onTap: isMe ? null : () => Navigator.pop(ctx, 'dm:${m.staffId}'),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 11, 12, 11),
        child: Row(
          children: [
            ChatAvatar(
              name: name,
              size: 42,
              photoUrl: _store.photoOf(m.staffId),
              online: !isMe && presence?.online == true,
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SoftText.heading(p, size: 15),
                        ),
                      ),
                      if (isMe) tag('You', p.muted),
                      if (m.isAdmin) tag('Admin', p.accent),
                    ],
                  ),
                  if (seenLabel != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      seenLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SoftText.caption(p, size: 12).copyWith(
                        color: presence!.online ? chatOnlineColor : null,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (!isMe)
              Container(
                width: 36,
                height: 36,
                margin: const EdgeInsets.only(left: 8),
                decoration: BoxDecoration(
                  color: p.accentSoft,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.chat_bubble_outline_rounded,
                  size: 17,
                  color: p.accent,
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// Group info > photo: view, change or remove the group's photo.
  Future<void> _changeGroupPhoto() async {
    final current = _roomPhoto;
    final ChatPhotoChoice? choice;
    try {
      choice = await pickChatPhoto(
        context,
        title: 'Group photo',
        canRemove: current != null,
        onView: current == null
            ? null
            : () => ChatPhotoViewer.open(context, widget.title, current),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text("Couldn't open the photo. ${chatError(e)}")),
        );
      }
      return;
    }
    if (choice == null || !mounted) return;
    setState(() => _photoBusy = true);
    try {
      final url = await _store.setGroupPhoto(
        widget.roomId,
        choice.remove ? null : choice.bytes,
        oldUrl: current,
      );
      if (mounted) setState(() => _roomPhoto = url);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text("Couldn't save the photo. ${chatError(e)}")),
        );
      }
    } finally {
      if (mounted) setState(() => _photoBusy = false);
    }
  }

  Future<void> _addPeople() async {
    final added = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => SelectMembersPage(
          currentStaff: _me,
          roomId: widget.roomId,
          existingIds: _members.map((m) => m.staffId).toSet(),
        ),
      ),
    );
    if (added == true) _loadMembers();
  }

  Future<void> _messageMember(int staffId) async {
    try {
      final roomId = await _store.openDirect(_me, staffId);
      if (!mounted) return;
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => ChatRoomPage(
            currentStaff: _me,
            roomId: roomId,
            title: _store.nameOf(_me.orgId, staffId),
            isGroup: false,
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(chatError(e))));
      }
    }
  }

  // ---------------------------------------------------------------- search

  void _openSearch() {
    _focus.unfocus();
    setState(() => _searchOpen = true);
    // Focus once the field is on screen so the keyboard opens.
    WidgetsBinding.instance
        .addPostFrameCallback((_) => _searchFocus.requestFocus());
  }

  void _closeSearch() {
    _searchDebounce?.cancel();
    _searchRun++; // drop a search still running
    _revealRun++;
    _searchFocus.unfocus();
    _searchCtrl.clear();
    setState(() {
      _searchOpen = false;
      _searching = false;
      _searchQuery = '';
      _matches = [];
      _matchIndex = 0;
      _matchKeys.clear();
    });
  }

  void _onSearchChanged(String text) {
    setState(() {}); // clear button
    _searchDebounce?.cancel();
    _searchDebounce =
        Timer(const Duration(milliseconds: 350), () => _runSearch(text));
  }

  /// Finds the messages containing [text], newest first, and shows the
  /// newest. Older matches than the loaded messages are loaded first, so
  /// the whole chat is searched.
  Future<void> _runSearch(String text) async {
    final q = text.trim().toLowerCase();
    final run = ++_searchRun;
    _revealRun++;
    if (q.isEmpty) {
      setState(() {
        _searching = false;
        _searchQuery = '';
        _matches = [];
        _matchIndex = 0;
        _matchKeys.clear();
      });
      return;
    }
    setState(() => _searching = true);

    final serverIds = await _store.searchIds(widget.roomId, q);
    if (!mounted || run != _searchRun) return;
    if (serverIds != null && serverIds.isNotEmpty && _messages.isNotEmpty) {
      final oldestMatch = serverIds.reduce(math.min);
      final loadedFrom = _messages.first.id;
      if (oldestMatch < loadedFrom) {
        try {
          final older = await _store.messagesBetween(
            widget.roomId,
            fromId: oldestMatch,
            beforeId: loadedFrom,
          );
          if (!mounted || run != _searchRun) return;
          setState(() {
            for (final m in older) {
              if (_ids.add(m.id)) _messages.add(m);
            }
            _messages.sort((a, b) => a.id.compareTo(b.id));
          });
        } catch (_) {
          // Search the messages already loaded.
        }
      }
    }

    final matches = [
      for (final m in _messages.reversed)
        if (m.searchText.contains(q)) m.id,
    ];
    setState(() {
      _searching = false;
      _searchQuery = q;
      _matches = matches;
      _matchIndex = 0;
      _matchKeys
        ..clear()
        ..addAll({for (final id in matches) id: GlobalKey()});
    });
    if (matches.isNotEmpty) await _revealMatch(towardsOlder: true);
  }

  /// Older ([step] 1) or newer ([step] -1) match.
  void _stepMatch(int step) {
    final next = _matchIndex + step;
    if (next < 0 || next >= _matches.length) return;
    setState(() => _matchIndex = next);
    _revealMatch(towardsOlder: step > 0);
  }

  /// Scrolls the current match into the middle of the screen. Messages far
  /// off screen aren't built yet, so it first scrolls a screen at a time
  /// (towards older messages, or newer ones) until the match is built.
  Future<void> _revealMatch({required bool towardsOlder}) async {
    if (_matches.isEmpty) return;
    final run = ++_revealRun;
    final key = _matchKeys[_matches[_matchIndex]];
    if (key == null) return;
    await WidgetsBinding.instance.endOfFrame;
    var older = towardsOlder;
    var turned = false;
    for (var i = 0; i < 500; i++) {
      if (!mounted || run != _revealRun || !_scroll.hasClients) return;
      if (key.currentContext != null) break;
      final pos = _scroll.position;
      // The list is reversed: older messages are further from offset 0.
      final step = pos.viewportDimension * 0.8;
      final target = (older ? pos.pixels + step : pos.pixels - step)
          .clamp(pos.minScrollExtent, pos.maxScrollExtent);
      if (target == pos.pixels) {
        if (turned) break; // not found either way
        turned = true;
        older = !older;
        continue;
      }
      _scroll.jumpTo(target);
      await WidgetsBinding.instance.endOfFrame;
    }
    final ctx = key.currentContext;
    if (ctx != null && ctx.mounted) {
      await Scrollable.ensureVisible(
        ctx,
        alignment: 0.5,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    }
  }

  // ------------------------------------------------------------------ build

  /// The other person in a direct chat (null until members load).
  int? get _otherStaffId {
    if (widget.isGroup) return null;
    for (final m in _members) {
      if (m.staffId != _me.staffId) return m.staffId;
    }
    return null;
  }

  bool get _otherOnline => _store.presenceOf(_otherStaffId)?.online ?? false;

  String? get _typingNow =>
      _store.typingLabel(_me, widget.roomId, isGroup: widget.isGroup);

  /// Subtitle in green: someone is typing, or the other person is online.
  bool get _subtitleLive => _typingNow != null || _otherOnline;

  String get _subtitle {
    final typing = _typingNow;
    if (typing != null) return typing;
    if (!widget.isGroup) {
      return chatPresenceLabel(_store.presenceOf(_otherStaffId)) ??
          'Firm contact';
    }
    if (_members.isEmpty) return 'Group';
    final names = _members
        .where((m) => m.staffId != _me.staffId)
        .map((m) => _store.nameOf(_me.orgId, m.staffId).split(' ').first)
        .toList();
    return 'You, ${names.join(', ')}';
  }

  /// The other person's profile photo (direct chats), or the group photo.
  String? get _headerPhoto =>
      widget.isGroup ? _roomPhoto : _store.photoOf(_otherStaffId);

  @override
  Widget build(BuildContext context) {
    final p = SoftPalette.of(context);
    final colors = _ChatColors.of(p);
    return PopScope(
      // Back closes an open search first.
      canPop: !_searchOpen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _searchOpen) _closeSearch();
      },
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value:
            p.isDark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
        child: Scaffold(
          backgroundColor: colors.wallpaper,
          body: Column(
            children: [
              _searchOpen ? _searchHeader(p) : _header(p),
              Expanded(
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: RepaintBoundary(
                        child: CustomPaint(
                          painter: _WallpaperPainter(colors.pattern),
                        ),
                      ),
                    ),
                    Positioned.fill(child: _body(p, colors)),
                    if (_showJump)
                      Positioned(
                        right: 14,
                        bottom: 10,
                        child: Material(
                          color: p.surface,
                          shape: const CircleBorder(),
                          elevation: 2,
                          child: InkWell(
                            customBorder: const CircleBorder(),
                            onTap: _jumpToLatest,
                            child: Padding(
                              padding: const EdgeInsets.all(8),
                              child: Icon(
                                Icons.keyboard_double_arrow_down_rounded,
                                color: p.inkSoft,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              _searchOpen ? _searchNav(p) : _composer(p, colors),
            ],
          ),
        ),
      ),
    );
  }

  /// Header while searching: back (closes search), the search box, clear.
  Widget _searchHeader(SoftPalette p) {
    const none = InputBorder.none;
    return Material(
      color: p.surface,
      child: DecoratedBox(
        decoration:
            BoxDecoration(border: Border(bottom: BorderSide(color: p.border))),
        child: SafeArea(
          bottom: false,
          child: SizedBox(
            height: 64,
            child: Row(
              children: [
                IconButton(
                  tooltip: 'Close search',
                  icon: Icon(Icons.arrow_back_rounded, color: p.ink),
                  onPressed: _closeSearch,
                ),
                Expanded(
                  child: TextField(
                    controller: _searchCtrl,
                    focusNode: _searchFocus,
                    textInputAction: TextInputAction.search,
                    cursorColor: p.accent,
                    onChanged: _onSearchChanged,
                    // Enter searches now, or goes to the next older match.
                    onSubmitted: (text) {
                      _searchFocus.requestFocus();
                      if (text.trim().toLowerCase() != _searchQuery) {
                        _searchDebounce?.cancel();
                        _runSearch(text);
                      } else {
                        _stepMatch(1);
                      }
                    },
                    style: TextStyle(
                      fontFamily: AppTheme.fontFamily,
                      fontSize: 16,
                      color: p.ink,
                    ),
                    decoration: InputDecoration(
                      hintText: 'Search messages',
                      hintStyle: TextStyle(
                        fontFamily: AppTheme.fontFamily,
                        fontSize: 16,
                        color: p.muted,
                      ),
                      filled: false,
                      border: none,
                      enabledBorder: none,
                      focusedBorder: none,
                      disabledBorder: none,
                      errorBorder: none,
                      focusedErrorBorder: none,
                      isDense: true,
                    ),
                  ),
                ),
                if (_searchCtrl.text.isNotEmpty)
                  IconButton(
                    tooltip: 'Clear',
                    icon: Icon(Icons.close_rounded, color: p.muted),
                    onPressed: () {
                      _searchCtrl.clear();
                      _onSearchChanged('');
                      _searchFocus.requestFocus();
                    },
                  )
                else
                  const SizedBox(width: 8),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Bottom bar while searching: "2 of 7" and older / newer arrows.
  Widget _searchNav(SoftPalette p) {
    final count = _matches.length;
    final String label;
    if (_searching) {
      label = 'Searching…';
    } else if (_searchQuery.isEmpty) {
      label = 'Search this chat';
    } else if (count == 0) {
      label = 'No messages found';
    } else {
      label = '${_matchIndex + 1} of $count';
    }
    return Material(
      color: p.surface,
      child: DecoratedBox(
        decoration:
            BoxDecoration(border: Border(top: BorderSide(color: p.border))),
        child: SafeArea(
          top: false,
          child: SizedBox(
            height: 54,
            child: Row(
              children: [
                const SizedBox(width: 18),
                if (_searching) ...[
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 10),
                ],
                Expanded(
                  child: Text(
                    label,
                    style: SoftText.body(p, size: 14.5, color: p.inkSoft),
                  ),
                ),
                IconButton(
                  tooltip: 'Older match',
                  icon: const Icon(Icons.keyboard_arrow_up_rounded),
                  onPressed:
                      _matchIndex < count - 1 ? () => _stepMatch(1) : null,
                ),
                IconButton(
                  tooltip: 'Newer match',
                  icon: const Icon(Icons.keyboard_arrow_down_rounded),
                  onPressed: _matchIndex > 0 ? () => _stepMatch(-1) : null,
                ),
                const SizedBox(width: 6),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Header tap: group info for groups; the other person's photo, if they
  /// have one, for direct chats.
  VoidCallback? get _onHeaderTap {
    if (widget.isGroup) return _showGroupInfo;
    final photo = _headerPhoto;
    if (photo == null) return null;
    return () => ChatPhotoViewer.open(context, widget.title, photo);
  }

  Widget _header(SoftPalette p) {
    return Material(
      color: p.surface,
      child: DecoratedBox(
        decoration:
            BoxDecoration(border: Border(bottom: BorderSide(color: p.border))),
        child: SafeArea(
          bottom: false,
          child: SizedBox(
            height: 64,
            child: Row(
              children: [
                IconButton(
                  tooltip: 'Back',
                  icon: Icon(Icons.arrow_back_rounded, color: p.ink),
                  onPressed: () => Navigator.of(context).maybePop(),
                ),
                Expanded(
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: _onHeaderTap,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Row(
                        children: [
                          ChatAvatar(
                            name: widget.title,
                            isGroup: widget.isGroup,
                            size: 40,
                            photoUrl: _headerPhoto,
                            online: _otherOnline,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  widget.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: SoftText.heading(p, size: 16.5),
                                ),
                                const SizedBox(height: 1),
                                Text(
                                  _subtitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: SoftText.caption(p, size: 12).copyWith(
                                    color:
                                        _subtitleLive ? chatOnlineColor : null,
                                    fontWeight:
                                        _subtitleLive ? FontWeight.w600 : null,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Search in chat',
                  icon: Icon(Icons.search_rounded, color: p.ink),
                  onPressed: _loading || _error != null ? null : _openSearch,
                ),
                if (widget.isGroup)
                  IconButton(
                    tooltip: 'Group info',
                    icon: _photoBusy
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Icon(Icons.more_vert_rounded, color: p.ink),
                    onPressed: _showGroupInfo,
                  )
                else
                  const SizedBox(width: 4),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// A job waiting to be sent, above the message box, with a remove button.
  Widget _draftJobStrip(SoftPalette p, _ChatColors colors, ChatJob job) {
    return Container(
      margin: const EdgeInsets.fromLTRB(8, 6, 8, 0),
      padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
      decoration: BoxDecoration(
        color: colors.field,
        borderRadius: BorderRadius.circular(18),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: p.isDark ? 0.3 : 0.07),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: ChatJobPreview(
        job: job,
        trailing: IconButton(
          tooltip: "Don't send the job",
          icon: Icon(Icons.close_rounded, color: p.muted),
          onPressed: () => setState(() => _draftJob = null),
        ),
      ),
    );
  }

  /// Message box: rounded field with an attach button inside, and a round
  /// action button that is the camera while empty and Send once typing
  /// (or while a job waits to be sent).
  Widget _composer(SoftPalette p, _ChatColors colors) {
    final hasText = _canSend;
    final draft = _draftJob;
    const none = InputBorder.none;
    return SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (draft != null) _draftJobStrip(p, colors, draft),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 50),
                    padding: const EdgeInsets.only(left: 18, right: 4),
                    decoration: BoxDecoration(
                      color: colors.field,
                      borderRadius: BorderRadius.circular(25),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black
                              .withValues(alpha: p.isDark ? 0.3 : 0.07),
                          blurRadius: 8,
                          offset: const Offset(0, 2),
                        ),
                      ],
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _input,
                            focusNode: _focus,
                            minLines: 1,
                            maxLines: 6,
                            maxLength: 4000,
                            textCapitalization: TextCapitalization.sentences,
                            keyboardType: TextInputType.multiline,
                            cursorColor: p.accent,
                            style: TextStyle(
                              fontFamily: AppTheme.fontFamily,
                              fontSize: 15.5,
                              color: p.ink,
                              height: 1.3,
                            ),
                            // Override every border and fill from the app theme,
                            // so no box is drawn inside the rounded field.
                            decoration: InputDecoration(
                              hintText: draft == null
                                  ? 'Message'
                                  : 'Add a message (optional)',
                              hintStyle: TextStyle(
                                fontFamily: AppTheme.fontFamily,
                                fontSize: 15.5,
                                color: p.muted,
                              ),
                              filled: false,
                              border: none,
                              enabledBorder: none,
                              focusedBorder: none,
                              disabledBorder: none,
                              errorBorder: none,
                              focusedErrorBorder: none,
                              counterText: '',
                              isDense: true,
                              contentPadding:
                                  const EdgeInsets.symmetric(vertical: 15),
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: 'Attach',
                          onPressed: _showAttachMenu,
                          icon: Transform.rotate(
                            angle: -math.pi / 4,
                            child: Icon(
                              Icons.attach_file_rounded,
                              color: p.muted,
                              size: 24,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Material(
                  color: colors.send,
                  shape: const CircleBorder(),
                  elevation: 1,
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: hasText ? _sendText : _takePhoto,
                    child: SizedBox(
                      width: 50,
                      height: 50,
                      child: AnimatedSwitcher(
                        duration: const Duration(milliseconds: 160),
                        transitionBuilder: (child, a) =>
                            ScaleTransition(scale: a, child: child),
                        child: Icon(
                          hasText
                              ? Icons.send_rounded
                              : Icons.photo_camera_rounded,
                          key: ValueKey(hasText),
                          size: 22,
                          color: colors.onSend,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _body(SoftPalette p, _ChatColors colors) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return SoftMessage(
        icon: Icons.wifi_off_rounded,
        title: "Couldn't load messages",
        message: _error,
        actionLabel: 'Retry',
        onAction: _load,
      );
    }
    final all = [..._messages, ..._pending];
    if (all.isEmpty) return _emptyState(p);

    // Build oldest -> newest with day chips, then show reversed so the list
    // opens at the newest message.
    final items = <Widget>[
      _noticeChip(p),
      if (widget.isGroup) _groupIntroCard(p),
    ];
    for (var i = 0; i < all.length; i++) {
      final m = all[i];
      final prev = i > 0 ? all[i - 1] : null;
      final newDay = prev == null ||
          chatDayLabel(prev.createdAt) != chatDayLabel(m.createdAt);
      if (newDay) items.add(_DayChip(label: chatDayLabel(m.createdAt)));
      final mine = m.senderId == _me.staffId;
      final sameSender = !newDay && prev.senderId == m.senderId;
      // Search matches get a key so they can be scrolled to.
      final matchKey = _matchKeys[m.id];
      final bubble = _Bubble(
        message: m,
        mine: mine,
        colors: colors,
        senderName: widget.isGroup && !mine && !sameSender
            ? _store.nameOf(_me.orgId, m.senderId)
            : null,
        firstInRun: !sameSender,
        status: mine ? _statusOf(m) : null,
        highlight: matchKey == null ? null : _searchQuery,
        currentMatch: matchKey != null &&
            _matches.isNotEmpty &&
            _matches[_matchIndex] == m.id,
        onLongPress: () => _messageActions(m),
        onTap: _failed.contains(m.id) ? () => _messageActions(m) : null,
        onOpenFile: () => _openFile(m),
      );
      items.add(
        matchKey == null ? bubble : KeyedSubtree(key: matchKey, child: bubble),
      );
    }

    return ListView(
      controller: _scroll,
      reverse: true,
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      children: items.reversed.toList(),
    );
  }

  Widget _noticeChip(SoftPalette p) {
    // Soft blue to match the app (was yellow).
    final fg = p.isDark ? p.muted : const Color(0xFF3A4F78);
    return Center(
      child: Container(
        margin: const EdgeInsets.fromLTRB(24, 4, 24, 4),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: p.isDark ? p.surfaceAlt : const Color(0xFFDCE6F7),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.apartment_rounded, size: 14, color: fg),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                widget.isGroup
                    ? 'Group chat with colleagues in your firm'
                    : 'Chat with a colleague in your firm',
                textAlign: TextAlign.center,
                style: SoftText.caption(p, size: 11.5).copyWith(color: fg),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Top of a group chat: who created it, members, Group info / Add members.
  Widget _groupIntroCard(SoftPalette p) {
    final creator = _creatorId;
    final who = creator == null
        ? null
        : creator == _me.staffId
            ? 'You'
            : _store.nameOf(_me.orgId, creator);
    final count = _members.length;

    Widget button(IconData icon, String label, VoidCallback onTap) => SizedBox(
          width: double.infinity,
          height: 44,
          child: OutlinedButton.icon(
            onPressed: onTap,
            icon: Icon(icon, size: 18),
            label: Text(label),
            style: OutlinedButton.styleFrom(
              foregroundColor: AppTheme.primaryColor,
              side: BorderSide(color: p.border),
              shape: const StadiumBorder(),
              textStyle: const TextStyle(
                fontFamily: AppTheme.fontFamily,
                fontSize: 14.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        );

    return Center(
      child: Container(
        width: 300,
        margin: const EdgeInsets.symmetric(vertical: 10),
        padding: const EdgeInsets.fromLTRB(20, 22, 20, 18),
        decoration: BoxDecoration(
          color: p.surface,
          borderRadius: BorderRadius.circular(20),
          boxShadow: p.shadow,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ChatAvatar(
              name: widget.title,
              isGroup: true,
              size: 64,
              photoUrl: _roomPhoto,
            ),
            const SizedBox(height: 12),
            Text(
              who == null ? widget.title : '$who created this group',
              textAlign: TextAlign.center,
              style: SoftText.heading(p, size: 16),
            ),
            const SizedBox(height: 4),
            Text(
              count == 0
                  ? 'Group'
                  : 'Group · $count member${count == 1 ? '' : 's'}',
              style: SoftText.caption(p, size: 13),
            ),
            const SizedBox(height: 16),
            button(Icons.info_outline_rounded, 'Group info', _showGroupInfo),
            const SizedBox(height: 10),
            button(Icons.person_add_alt_1_rounded, 'Add members', _addPeople),
          ],
        ),
      ),
    );
  }

  Widget _emptyState(SoftPalette p) {
    if (widget.isGroup) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [_noticeChip(p), _groupIntroCard(p)],
          ),
        ),
      );
    }
    final first = widget.title.split(' ').first;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _noticeChip(p),
            const SizedBox(height: 18),
            Container(
              width: 280,
              padding: const EdgeInsets.fromLTRB(20, 24, 20, 20),
              decoration: BoxDecoration(
                color: p.surface,
                borderRadius: BorderRadius.circular(20),
                boxShadow: p.shadow,
              ),
              child: Column(
                children: [
                  ChatAvatar(
                    name: widget.title,
                    isGroup: widget.isGroup,
                    size: 72,
                    photoUrl: _headerPhoto,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    widget.title,
                    textAlign: TextAlign.center,
                    style: SoftText.heading(p, size: 17),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    widget.isGroup
                        ? 'No messages in this group yet'
                        : 'No messages yet',
                    style: SoftText.caption(p, size: 13),
                  ),
                  const SizedBox(height: 18),
                  SoftPillButton(
                    label: widget.isGroup
                        ? 'Say hi to the group 👋'
                        : 'Say hi to $first 👋',
                    variant: SoftPillVariant.tonal,
                    height: 44,
                    onPressed: () => _sendText('Hi 👋'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// --------------------------------------------------------------- styling

class _ChatColors {
  final Color wallpaper;
  final Color pattern;
  final Color mine;
  final Color theirs;
  final Color field;
  final Color send;
  final Color onSend;
  final Color read;

  const _ChatColors({
    required this.wallpaper,
    required this.pattern,
    required this.mine,
    required this.theirs,
    required this.field,
    required this.send,
    required this.onSend,
    required this.read,
  });

  // The send button uses the same deep blue as "New chat" on the chat list.
  factory _ChatColors.of(SoftPalette p) => p.isDark
      ? _ChatColors(
          wallpaper: const Color(0xFF0E1621),
          pattern: Colors.white.withValues(alpha: 0.03),
          mine: const Color(0xFF1F3B63),
          theirs: p.surface,
          field: p.surface,
          send: softBlue(p),
          onSend: softOnBlue(p),
          read: const Color(0xFFF2D38A), // light gold, matches the accent
        )
      : _ChatColors(
          wallpaper: const Color(0xFFE9EEF5),
          // Fainter doodles and a stronger sent-bubble blue, so messages
          // stand out from the background.
          pattern: const Color(0x080B1A30),
          mine: const Color(0xFFC8DBFB),
          theirs: Colors.white,
          field: Colors.white,
          send: softBlue(p),
          onSend: softOnBlue(p),
          read: AppTheme.primaryColor,
        );
}

/// Faint repeating doodles behind the messages.
class _WallpaperPainter extends CustomPainter {
  final Color color;
  _WallpaperPainter(this.color);

  static const _icons = [
    Icons.chat_bubble_outline_rounded,
    Icons.work_outline_rounded,
    Icons.event_note_outlined,
    Icons.task_alt_rounded,
    Icons.description_outlined,
    Icons.schedule_rounded,
    Icons.calculate_outlined,
    Icons.folder_open_rounded,
  ];

  @override
  void paint(Canvas canvas, Size size) {
    const step = 68.0;
    final painters = [
      for (final icon in _icons)
        TextPainter(
          text: TextSpan(
            text: String.fromCharCode(icon.codePoint),
            style: TextStyle(
              fontFamily: icon.fontFamily,
              package: icon.fontPackage,
              fontSize: 22,
              color: color,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout(),
    ];
    var row = 0;
    for (var y = 12.0; y < size.height; y += step, row++) {
      final shift = row.isOdd ? step / 2 : 0.0;
      var col = 0;
      for (var x = 10.0 + shift; x < size.width; x += step, col++) {
        final tp = painters[(row * 3 + col) % painters.length];
        canvas.save();
        canvas.translate(x, y);
        canvas.rotate(((row + col) % 3 - 1) * 0.25);
        tp.paint(canvas, Offset.zero);
        canvas.restore();
      }
    }
  }

  @override
  bool shouldRepaint(_WallpaperPainter old) => old.color != color;
}

class _AttachOption extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  const _AttachOption({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = SoftPalette.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 58,
              height: 58,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              child: Icon(icon, color: Colors.white, size: 26),
            ),
            const SizedBox(height: 8),
            Text(
              label,
              style: SoftText.caption(p, size: 12.5).copyWith(color: p.inkSoft),
            ),
          ],
        ),
      ),
    );
  }
}

class _DayChip extends StatelessWidget {
  final String label;
  const _DayChip({required this.label});

  @override
  Widget build(BuildContext context) {
    final p = SoftPalette.of(context);
    return Center(
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 10),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        decoration: BoxDecoration(
          color: p.surface,
          borderRadius: BorderRadius.circular(8),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: p.isDark ? 0.2 : 0.05),
              blurRadius: 2,
              offset: const Offset(0, 1),
            ),
          ],
        ),
        child: Text(
          label,
          style: SoftText.caption(p, size: 11.5).copyWith(color: p.inkSoft),
        ),
      ),
    );
  }
}

class _Bubble extends StatelessWidget {
  final ChatMessage message;
  final bool mine;
  final _ChatColors colors;
  final String? senderName;
  final bool firstInRun;
  final _Status? status;
  final VoidCallback onLongPress;
  final VoidCallback? onTap;
  final VoidCallback onOpenFile;

  /// Search text to mark in the message (lower case), if it matches.
  final String? highlight;

  /// This is the search match being shown: outlined, marked in orange.
  final bool currentMatch;

  const _Bubble({
    required this.message,
    required this.mine,
    required this.colors,
    required this.senderName,
    required this.firstInRun,
    required this.status,
    required this.onLongPress,
    required this.onOpenFile,
    this.onTap,
    this.highlight,
    this.currentMatch = false,
  });

  bool get _uploading => status == _Status.sending && message.hasFile;

  static const _matchMark = Color(0xFFFFE58F);
  static const _currentMark = Color(0xFFFFB84D);

  /// [text] as spans, with each case-insensitive match of [highlight]
  /// marked.
  List<InlineSpan> _marked(String text) {
    final q = highlight;
    if (q == null || q.isEmpty) return [TextSpan(text: text)];
    final lower = text.toLowerCase();
    // Rare letters change length when lower-cased; don't mark those.
    if (lower.length != text.length) return [TextSpan(text: text)];
    final mark = TextStyle(
      backgroundColor: currentMatch ? _currentMark : _matchMark,
      color: Colors.black,
    );
    final spans = <InlineSpan>[];
    var start = 0;
    while (true) {
      final i = lower.indexOf(q, start);
      if (i < 0) break;
      if (i > start) spans.add(TextSpan(text: text.substring(start, i)));
      spans.add(TextSpan(text: text.substring(i, i + q.length), style: mark));
      start = i + q.length;
    }
    if (start < text.length) spans.add(TextSpan(text: text.substring(start)));
    return spans;
  }

  /// A one-style text with search matches marked.
  Widget _markedText(String text, TextStyle style, {int? maxLines}) =>
      Text.rich(
        TextSpan(children: _marked(text)),
        style: style,
        maxLines: maxLines,
        overflow: maxLines == null ? null : TextOverflow.ellipsis,
      );

  @override
  Widget build(BuildContext context) {
    final p = SoftPalette.of(context);
    final bg = mine ? colors.mine : colors.theirs;
    const tail = 8.0;
    const r = Radius.circular(12);
    final time = chatBubbleTime(message.createdAt);
    final hasCaption = message.body.trim().isNotEmpty;

    Widget meta({Color? color}) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              time,
              style: SoftText.caption(p, size: 10.5)
                  .copyWith(color: color ?? p.muted),
            ),
            if (status != null) ...[
              const SizedBox(width: 3),
              _tick(p, onImage: color != null),
            ],
          ],
        );
    // Room reserved at the end of the last line so the time fits beside it.
    final metaWidth = (time.length * 6.2) + (status != null ? 22 : 4);

    Widget textWithMeta(String text) => Stack(
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: Text.rich(
                TextSpan(
                  children: [
                    ..._marked(text),
                    WidgetSpan(child: SizedBox(width: metaWidth, height: 14)),
                  ],
                ),
                style: TextStyle(
                  fontFamily: AppTheme.fontFamily,
                  fontSize: 15,
                  height: 1.3,
                  color: p.ink,
                ),
              ),
            ),
            Positioned(right: 0, bottom: 0, child: meta()),
          ],
        );

    final children = <Widget>[
      if (senderName != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(2, 0, 2, 3),
          child: Text(
            senderName!,
            style: SoftText.caption(p, size: 12.5).copyWith(
              color: _nameColor(message.senderId),
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
    ];

    if (message.isJob) {
      children.add(_jobTile(p));
      children.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 6, 2, 0),
          child: hasCaption
              ? textWithMeta(message.body)
              : Align(alignment: Alignment.centerRight, child: meta()),
        ),
      );
    } else if (message.isLocation) {
      children.add(_locationTile(p, meta));
    } else if (message.isContact) {
      children.add(_contactTile(p, meta));
    } else if (message.isImage) {
      children.add(_imageTile(p, meta, overlayMeta: !hasCaption));
      if (hasCaption) {
        children.add(
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 6, 2, 0),
            child: textWithMeta(message.body),
          ),
        );
      }
    } else if (message.hasFile) {
      children.add(_documentTile(p));
      children.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 6, 2, 0),
          child: hasCaption
              ? textWithMeta(message.body)
              : Align(alignment: Alignment.centerRight, child: meta()),
        ),
      );
    } else {
      children.add(textWithMeta(message.body));
    }

    final radius = BorderRadius.only(
      topLeft: mine || !firstInRun ? r : Radius.zero,
      topRight: !mine || !firstInRun ? r : Radius.zero,
      bottomLeft: r,
      bottomRight: r,
    );
    final bubble = Container(
      width: message.isCard ? 264 : null,
      padding: message.isCard
          ? const EdgeInsets.fromLTRB(4, 4, 4, 5)
          : const EdgeInsets.fromLTRB(10, 6, 8, 6),
      // Outline of the search match being shown (drawn over, so the bubble
      // doesn't change size).
      foregroundDecoration: currentMatch
          ? BoxDecoration(
              borderRadius: radius,
              border: Border.all(color: _currentMark, width: 2),
            )
          : null,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: radius,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: p.isDark ? 0.18 : 0.06),
            blurRadius: 1.5,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: children,
      ),
    );

    return Padding(
      padding: EdgeInsets.only(
        top: firstInRun ? 6 : 2,
        left: mine ? 48 : 0,
        right: mine ? 0 : 48,
      ),
      child: Align(
        alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
        child: GestureDetector(
          onLongPress: onLongPress,
          onTap: onTap,
          child: Padding(
            // Leave room for the tail on the outer side.
            padding:
                EdgeInsets.only(left: mine ? 0 : tail, right: mine ? tail : 0),
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                bubble,
                if (firstInRun)
                  Positioned(
                    top: 0,
                    left: mine ? null : -tail,
                    right: mine ? -tail : null,
                    child: CustomPaint(
                      size: const Size(tail, 10),
                      painter: _TailPainter(color: bg, pointsLeft: !mine),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _imageTile(
    SoftPalette p,
    Widget Function({Color? color}) meta, {
    required bool overlayMeta,
  }) {
    final Widget image = message.localBytes != null
        ? Image.memory(message.localBytes!, fit: BoxFit.cover)
        : Image.network(
            message.fileUrl!,
            fit: BoxFit.cover,
            loadingBuilder: (context, child, progress) => progress == null
                ? child
                : Container(
                    color: p.surfaceAlt,
                    alignment: Alignment.center,
                    child: const CircularProgressIndicator(strokeWidth: 2),
                  ),
            errorBuilder: (_, __, ___) => Container(
              color: p.surfaceAlt,
              alignment: Alignment.center,
              child:
                  Icon(Icons.broken_image_outlined, color: p.muted, size: 36),
            ),
          );
    return GestureDetector(
      onTap: _uploading ? null : onOpenFile,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(9),
        child: SizedBox(
          height: 240,
          width: double.infinity,
          child: Stack(
            fit: StackFit.expand,
            children: [
              image,
              if (_uploading)
                Container(
                  color: Colors.black26,
                  alignment: Alignment.center,
                  child: const SizedBox(
                    width: 36,
                    height: 36,
                    child: CircularProgressIndicator(
                      strokeWidth: 3,
                      color: Colors.white,
                    ),
                  ),
                ),
              if (overlayMeta)
                Positioned(
                  right: 6,
                  bottom: 6,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.45),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: meta(color: Colors.white),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// Shared phone contact: avatar, name, number, and a Call button.
  /// Shared location: drawn map with a pin, the address, and the time.
  /// Tapping opens it in the phone's maps app.
  Widget _locationTile(SoftPalette p, Widget Function({Color? color}) meta) {
    final lat = message.latitude!;
    final lng = message.longitude!;
    final address = chatPlaceName(message.fileName ?? '');
    final hasAddress = address.isNotEmpty;
    return InkWell(
      onTap: status == _Status.sending ? null : onOpenFile,
      borderRadius: BorderRadius.circular(9),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(9),
            child: SizedBox(
              height: 140,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ChatMapPreview(seed: (lat * 1000 + lng * 1000).round()),
                  // The drawn map is only a picture, not the real place:
                  // say where to see it.
                  Positioned(
                    right: 8,
                    bottom: 8,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: p.surface.withValues(alpha: 0.92),
                        borderRadius: BorderRadius.circular(20),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.12),
                            blurRadius: 4,
                            offset: const Offset(0, 1),
                          ),
                        ],
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.open_in_new_rounded,
                            size: 13,
                            color: p.inkSoft,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            'Open in Maps',
                            style: SoftText.caption(p, size: 11.5)
                                .copyWith(color: p.inkSoft),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 8, 6, 0),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.only(top: 1),
                  child: Icon(
                    Icons.location_on_rounded,
                    size: 18,
                    color: Color(0xFFE03131),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _markedText(
                        hasAddress ? address : 'Location',
                        SoftText.heading(p, size: 13.5),
                        maxLines: 2,
                      ),
                      // Coordinates only when there's no address to show.
                      if (!hasAddress) ...[
                        const SizedBox(height: 2),
                        Text(
                          chatCoordinates(lat, lng),
                          style: SoftText.caption(p, size: 11.5),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 4, 2, 0),
            child: Align(alignment: Alignment.centerRight, child: meta()),
          ),
        ],
      ),
    );
  }

  Widget _contactTile(SoftPalette p, Widget Function({Color? color}) meta) {
    final name = message.fileName ?? message.contactPhone!;
    final divider = Colors.black.withValues(alpha: p.isDark ? 0.25 : 0.08);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 8, 6, 4),
          child: Row(
            children: [
              CircleAvatar(
                radius: 22,
                backgroundColor:
                    const Color(0xFF0C8599).withValues(alpha: 0.14),
                child: Text(
                  chatInitials(name),
                  style: const TextStyle(
                    fontFamily: AppTheme.fontFamily,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF0C8599),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _markedText(
                      name,
                      SoftText.heading(p, size: 14.5),
                      maxLines: 1,
                    ),
                    const SizedBox(height: 2),
                    _markedText(
                      message.contactPhone!,
                      SoftText.caption(p, size: 12.5),
                      maxLines: 1,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 2),
          child: Align(alignment: Alignment.centerRight, child: meta()),
        ),
        Divider(height: 1, thickness: 1, color: divider),
        InkWell(
          onTap: status == _Status.sending ? null : onOpenFile,
          borderRadius:
              const BorderRadius.vertical(bottom: Radius.circular(10)),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.call_rounded, size: 17, color: colors.read),
                const SizedBox(width: 6),
                Text(
                  'Call',
                  style: SoftText.heading(p, size: 13.5)
                      .copyWith(color: colors.read),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// Shared job: job no, client, description and status (as when shared),
  /// and "View job". Tapping opens the job's details.
  Widget _jobTile(SoftPalette p) {
    final job = message.job!;
    final status = job.status;
    final heading = job.client.isNotEmpty ? job.client : job.work;
    return Material(
      color: Colors.black.withValues(alpha: p.isDark ? 0.18 : 0.045),
      borderRadius: BorderRadius.circular(9),
      child: InkWell(
        borderRadius: BorderRadius.circular(9),
        onTap: onOpenFile,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 10, 10, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const ChatJobBadge(size: 36),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'JOB',
                          style: SoftText.caption(p, size: 10.5).copyWith(
                            color: chatJobColor,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.8,
                          ),
                        ),
                        if (job.jobNo.isNotEmpty)
                          _markedText(
                            job.jobNo,
                            SoftText.heading(p, size: 13.5),
                            maxLines: 1,
                          ),
                      ],
                    ),
                  ),
                ],
              ),
              if (heading.isNotEmpty) ...[
                const SizedBox(height: 8),
                _markedText(
                  heading,
                  SoftText.heading(p, size: 14.5),
                  maxLines: 2,
                ),
              ],
              if (job.client.isNotEmpty && job.work.isNotEmpty) ...[
                const SizedBox(height: 2),
                _markedText(
                  job.work,
                  SoftText.caption(p, size: 12.5).copyWith(color: p.inkSoft),
                  maxLines: 3,
                ),
              ],
              const SizedBox(height: 8),
              Row(
                children: [
                  if (status != null) ...[
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: chatJobStatusColor(p, status),
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 5),
                    Text(
                      status,
                      style: SoftText.caption(p, size: 11.5).copyWith(
                        color: p.inkSoft,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                  const Spacer(),
                  Text(
                    'View job',
                    style: SoftText.heading(p, size: 13)
                        .copyWith(color: colors.read),
                  ),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 18,
                    color: colors.read,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _documentTile(SoftPalette p) {
    final ext = message.extension;
    final badge = _extColor(ext);
    final details = [chatFileSize(message.fileSize), ext]
        .where((s) => s.isNotEmpty)
        .join(' · ');
    return Material(
      color: Colors.black.withValues(alpha: p.isDark ? 0.18 : 0.045),
      borderRadius: BorderRadius.circular(9),
      child: InkWell(
        borderRadius: BorderRadius.circular(9),
        onTap: _uploading ? null : onOpenFile,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 10, 6, 10),
          child: Row(
            children: [
              Container(
                width: 38,
                height: 46,
                decoration: BoxDecoration(
                  color: badge,
                  borderRadius: BorderRadius.circular(6),
                ),
                alignment: Alignment.bottomCenter,
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(
                  ext.length > 4 ? ext.substring(0, 4) : ext,
                  style: const TextStyle(
                    fontFamily: AppTheme.fontFamily,
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                    letterSpacing: 0.3,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _markedText(
                      message.fileName ?? 'Document',
                      SoftText.heading(p, size: 13.5),
                      maxLines: 2,
                    ),
                    const SizedBox(height: 2),
                    Text(details, style: SoftText.caption(p, size: 11.5)),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              SizedBox(
                width: 34,
                height: 34,
                child: _uploading
                    ? const Padding(
                        padding: EdgeInsets.all(8),
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Container(
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border:
                              Border.all(color: p.muted.withValues(alpha: 0.5)),
                        ),
                        child: Icon(
                          Icons.arrow_downward_rounded,
                          size: 18,
                          color: p.inkSoft,
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _tick(SoftPalette p, {bool onImage = false}) {
    final grey = onImage ? Colors.white : p.muted;
    switch (status!) {
      case _Status.sending:
        return Icon(Icons.schedule_rounded, size: 13, color: grey);
      case _Status.failed:
        return Icon(Icons.error_outline_rounded, size: 15, color: p.danger);
      case _Status.sent:
        return Icon(Icons.done_rounded, size: 15, color: grey);
      case _Status.read:
        return Icon(
          Icons.done_all_rounded,
          size: 15,
          color: onImage ? const Color(0xFF9FD2FF) : colors.read,
        );
    }
  }

  static Color _extColor(String ext) {
    switch (ext) {
      case 'PDF':
        return const Color(0xFFE03131);
      case 'DOC':
      case 'DOCX':
        return const Color(0xFF1C64D9);
      case 'XLS':
      case 'XLSX':
      case 'CSV':
        return const Color(0xFF0F9D58);
      case 'PPT':
      case 'PPTX':
        return const Color(0xFFE8590C);
      case 'ZIP':
        return const Color(0xFF7950F2);
      default:
        return const Color(0xFF64748B);
    }
  }

  /// A steady color per sender in group chats.
  static Color _nameColor(int staffId) {
    const palette = [
      Color(0xFF1E6FD9),
      Color(0xFF0E9F6E),
      Color(0xFFD9480F),
      Color(0xFF7048E8),
      Color(0xFFC2255C),
      Color(0xFF0B7285),
      Color(0xFFB7791F),
    ];
    return palette[staffId.abs() % palette.length];
  }
}

/// Small triangle that joins the first bubble of a run to its side.
class _TailPainter extends CustomPainter {
  final Color color;
  final bool pointsLeft;
  _TailPainter({required this.color, required this.pointsLeft});

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path();
    if (pointsLeft) {
      path
        ..moveTo(size.width, 0)
        ..lineTo(0, 0)
        ..quadraticBezierTo(
          size.width * 0.55,
          size.height * 0.35,
          size.width,
          size.height,
        )
        ..close();
    } else {
      path
        ..moveTo(0, 0)
        ..lineTo(size.width, 0)
        ..quadraticBezierTo(
          size.width * 0.45,
          size.height * 0.35,
          0,
          size.height,
        )
        ..close();
    }
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_TailPainter old) =>
      old.color != color || old.pointsLeft != pointsLeft;
}

/// Full-screen photo with pinch-to-zoom.
class _ImageViewer extends StatelessWidget {
  final ChatMessage message;
  const _ImageViewer({required this.message});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(
          message.body.trim().isNotEmpty ? message.body.trim() : 'Photo',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 16),
        ),
        actions: [
          if (message.fileUrl != null)
            IconButton(
              tooltip: 'Open in browser',
              icon: const Icon(Icons.open_in_new_rounded),
              onPressed: () => launchUrl(
                Uri.parse(message.fileUrl!),
                mode: LaunchMode.externalApplication,
              ),
            ),
        ],
      ),
      body: Center(
        child: InteractiveViewer(
          maxScale: 5,
          child: message.localBytes != null
              ? Image.memory(message.localBytes!)
              : Image.network(message.fileUrl!),
        ),
      ),
    );
  }
}
