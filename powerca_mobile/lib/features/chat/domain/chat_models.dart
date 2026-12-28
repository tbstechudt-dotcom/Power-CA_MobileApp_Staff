import 'package:flutter/foundation.dart';

int? _toInt(dynamic v) =>
    v == null ? null : (v is num ? v.toInt() : int.tryParse('$v'));

DateTime? _toDate(dynamic v) =>
    v == null ? null : DateTime.tryParse('$v')?.toLocal();

/// A colleague in the same firm (`mbstaff` with the same org_id).
@immutable
class ChatContact {
  final int staffId;
  final String name;
  final bool isActive;

  const ChatContact({
    required this.staffId,
    required this.name,
    this.isActive = true,
  });

  factory ChatContact.fromRow(Map<String, dynamic> r) {
    final status = r['active_status'];
    return ChatContact(
      staffId: _toInt(r['staff_id']) ?? 0,
      name: _titleCase((r['name'] ?? '').toString()),
      // mbstaff.active_status: 0 = active
      isActive: status == null || _toInt(status) == 0,
    );
  }

  String get initials => chatInitials(name);
}

/// One chat in the list (`mbchat_rooms` function row).
@immutable
class ChatRoom {
  final int roomId;
  final bool isGroup;
  final String? groupName;
  final int? otherStaffId; // direct chats: the other person
  final int memberCount;
  final String? lastMessage;
  final DateTime? lastMessageAt;
  final int? lastSenderId;
  final int unread;
  final DateTime? createdAt;

  /// My last message has been read by everyone else (009_mbchat_location.sql).
  final bool othersRead;

  /// When I pinned this chat; null when not pinned (010_mbchat_extras.sql).
  final DateTime? pinnedAt;

  /// Group photo (010_mbchat_extras.sql).
  final String? photoUrl;

  const ChatRoom({
    required this.roomId,
    required this.isGroup,
    this.groupName,
    this.otherStaffId,
    this.memberCount = 0,
    this.lastMessage,
    this.lastMessageAt,
    this.lastSenderId,
    this.unread = 0,
    this.createdAt,
    this.othersRead = false,
    this.pinnedAt,
    this.photoUrl,
  });

  factory ChatRoom.fromRow(Map<String, dynamic> r) => ChatRoom(
        roomId: _toInt(r['room_id'])!,
        isGroup: (r['room_type'] ?? 'D').toString().trim() == 'G',
        groupName: (r['room_name'] as String?)?.trim(),
        otherStaffId: _toInt(r['other_staff_id']),
        memberCount: _toInt(r['member_count']) ?? 0,
        lastMessage: r['last_message'] as String?,
        lastMessageAt: _toDate(r['last_message_at']),
        lastSenderId: _toInt(r['last_sender_id']),
        unread: _toInt(r['unread']) ?? 0,
        createdAt: _toDate(r['created_at']),
        othersRead: r['others_read'] == true,
        pinnedAt: _toDate(r['pinned_at']),
        photoUrl: _blankToNull(r['photo_url']),
      );

  bool get isPinned => pinnedAt != null;

  DateTime get activityAt =>
      lastMessageAt ?? createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);

  /// The same chat pinned at [pinnedAt], or unpinned when it is null.
  ChatRoom withPin(DateTime? pinnedAt) => ChatRoom(
        roomId: roomId,
        isGroup: isGroup,
        groupName: groupName,
        otherStaffId: otherStaffId,
        memberCount: memberCount,
        lastMessage: lastMessage,
        lastMessageAt: lastMessageAt,
        lastSenderId: lastSenderId,
        unread: unread,
        createdAt: createdAt,
        othersRead: othersRead,
        pinnedAt: pinnedAt,
        photoUrl: photoUrl,
      );
}

/// One message (`mbchatmessages`).
@immutable
class ChatMessage {
  final int id;
  final int roomId;
  final int senderId;
  final String body;
  final DateTime createdAt;

  // Attachment (007_mbchat_attachments.sql)
  final String? fileUrl;
  final String? fileName;
  final int? fileSize;
  final String? fileType; // 'image', 'document', 'contact', 'location', 'job'

  /// Shared phone contact: name is in [fileName], number here.
  final String? contactPhone;

  /// Shared location (address, if found, is in [fileName]).
  final double? latitude;
  final double? longitude;

  /// Shared job card (010_mbchat_extras.sql).
  final ChatJob? job;

  /// Picked file bytes, kept while my attachment is uploading so a photo
  /// can be previewed before it has a URL.
  final Uint8List? localBytes;

  const ChatMessage({
    required this.id,
    required this.roomId,
    required this.senderId,
    required this.body,
    required this.createdAt,
    this.fileUrl,
    this.fileName,
    this.fileSize,
    this.fileType,
    this.contactPhone,
    this.latitude,
    this.longitude,
    this.job,
    this.localBytes,
  });

  factory ChatMessage.fromRow(Map<String, dynamic> r) => ChatMessage(
        id: _toInt(r['msg_id'])!,
        roomId: _toInt(r['room_id'])!,
        senderId: _toInt(r['sender_id']) ?? 0,
        body: (r['body'] ?? '').toString(),
        createdAt: _toDate(r['created_at']) ?? DateTime.now(),
        fileUrl: r['file_url'] as String?,
        fileName: r['file_name'] as String?,
        fileSize: _toInt(r['file_size']),
        fileType: (r['file_type'] as String?)?.trim(),
        contactPhone: (r['contact_phone'] as String?)?.trim(),
        latitude: (r['latitude'] as num?)?.toDouble(),
        longitude: (r['longitude'] as num?)?.toDouble(),
        job: _toInt(r['job_id']) == null
            ? null
            : ChatJob.fromInfo(_toInt(r['job_id'])!, r['job_info']),
      );

  bool get hasFile =>
      fileName != null && (fileUrl != null || localBytes != null);
  bool get isImage => hasFile && fileType == 'image';
  bool get isContact => fileType == 'contact' && contactPhone != null;
  bool get isLocation =>
      fileType == 'location' && latitude != null && longitude != null;
  bool get isJob => fileType == 'job' && job != null;

  /// Drawn as a fixed-width card (file, contact, place or job).
  bool get isCard => hasFile || isContact || isLocation || isJob;

  /// Everything search looks in, lower case. Keep in step with the server's
  /// mbchat_search function (010_mbchat_extras.sql).
  String get searchText => [
        body,
        fileName,
        contactPhone,
        job?.jobNo,
        job?.client,
        job?.work,
      ].whereType<String>().join(' ').toLowerCase();

  /// "PDF", "XLSX"...
  String get extension {
    final n = fileName ?? '';
    final i = n.lastIndexOf('.');
    return i < 0 || i == n.length - 1
        ? 'FILE'
        : n.substring(i + 1).toUpperCase();
  }
}

/// A job shared into a chat: the job id, plus what the card shows as it was
/// when shared (`mbchatmessages.job_id` / `job_info`).
@immutable
class ChatJob {
  final int jobId;
  final String jobNo;
  final String client;
  final String work;
  final String? status; // "Progress", "Waiting"...

  const ChatJob({
    required this.jobId,
    required this.jobNo,
    required this.client,
    required this.work,
    this.status,
  });

  factory ChatJob.fromInfo(int jobId, dynamic info) {
    final j = info is Map ? Map<String, dynamic>.from(info) : const {};
    String text(String key) => (j[key] ?? '').toString().trim();
    return ChatJob(
      jobId: jobId,
      jobNo: text('job_no'),
      client: text('client'),
      work: text('work'),
      status: _blankToNull(j['status']),
    );
  }

  /// From a job as the Jobs pages hold it (job_id, jobNo, company, job,
  /// status).
  factory ChatJob.fromJobMap(Map<String, dynamic> job) {
    String text(String key) {
      final v = (job[key] ?? '').toString().trim();
      return v == 'N/A' ? '' : v;
    }

    return ChatJob(
      jobId: _toInt(job['job_id']) ?? 0,
      jobNo: text('jobNo'),
      client: text('company'),
      work: text('job'),
      status: _blankToNull(job['status']),
    );
  }

  Map<String, dynamic> toInfo() => {
        'job_no': _cut(jobNo, 40),
        'client': _cut(client, 120),
        'work': _cut(work, 200),
        if (status != null) 'status': status,
      };

  /// "KJ/24/101 · ABC Traders" (whichever parts are known).
  String get label => [jobNo, client].where((s) => s.isNotEmpty).join(' · ');
}

/// Job status code (`jobshead.job_status`) named as on the Jobs pages.
String chatJobStatus(dynamic code) {
  switch ('${code ?? ''}'.trim()) {
    case 'P':
      return 'Progress';
    case 'D':
      return 'Delivery';
    case 'A':
    case 'L':
      return 'Planning';
    case 'G':
      return 'Work Done';
    case 'C':
      return 'Closed';
    default:
      return 'Waiting';
  }
}

/// Whether a colleague is in the app now, and when they last were
/// (`mbchat_presence` row, 008_mbchat_presence.sql).
@immutable
class ChatPresence {
  final int staffId;
  final bool online;
  final DateTime lastSeen;

  const ChatPresence({
    required this.staffId,
    required this.online,
    required this.lastSeen,
  });

  factory ChatPresence.fromRow(Map<String, dynamic> r) => ChatPresence(
        staffId: _toInt(r['staff_id']) ?? 0,
        online: r['online'] == true,
        lastSeen: _toDate(r['last_seen']) ?? DateTime.now(),
      );
}

String? _blankToNull(dynamic v) {
  final s = v?.toString().trim();
  return s == null || s.isEmpty ? null : s;
}

String _cut(String s, int max) => s.length > max ? s.substring(0, max) : s;

/// "2.4 MB", "820 KB".
String chatFileSize(int? bytes) {
  if (bytes == null || bytes <= 0) return '';
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).round()} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

/// "TEST USER (DUMMY)" -> "TU".
String chatInitials(String name) {
  final parts = name
      .split(RegExp(r'\s+'))
      .map((w) => w.replaceAll(RegExp(r'[^A-Za-z0-9]'), ''))
      .where((w) => w.isNotEmpty)
      .toList();
  if (parts.length >= 2) return '${parts[0][0]}${parts[1][0]}'.toUpperCase();
  if (parts.isNotEmpty) return parts[0][0].toUpperCase();
  return '?';
}

/// "RAMESH KUMAR" -> "Ramesh Kumar".
String _titleCase(String name) => name
    .trim()
    .split(RegExp(r'\s+'))
    .where((w) => w.isNotEmpty)
    .map((w) => w[0].toUpperCase() + w.substring(1).toLowerCase())
    .join(' ');
