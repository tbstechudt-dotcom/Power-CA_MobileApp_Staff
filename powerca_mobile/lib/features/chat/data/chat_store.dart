import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../auth/domain/entities/staff.dart';
import '../domain/chat_models.dart';

/// A chat member row.
typedef ChatMember = ({int staffId, bool isAdmin, DateTime? lastReadAt});

/// Reads and writes the staff chat tables in Supabase
/// (`mbchatrooms`, `mbchatmembers`, `mbchatmessages`, see 006_mbchat.sql).
///
/// Notifies listeners whenever chats may have changed (a message sent,
/// a chat read, a group created) so the list and the menu badge reload.
class ChatStore extends ChangeNotifier {
  ChatStore._();
  static final ChatStore instance = ChatStore._();

  /// Chats currently open on screen, newest last (a chat can open another
  /// from its group info). No notifications are shown for the top one.
  final List<int> _openRooms = [];
  int? get activeRoomId => _openRooms.isEmpty ? null : _openRooms.last;
  void roomOpened(int roomId) => _openRooms.add(roomId);
  void roomClosed(int roomId) {
    final i = _openRooms.lastIndexOf(roomId);
    if (i >= 0) _openRooms.removeAt(i);
  }

  SupabaseClient get _db => Supabase.instance.client;

  /// Firm contacts by staff id, cached per org.
  final Map<int, Map<int, ChatContact>> _contacts = {};

  // ---------------------------------------------------------------- contacts

  /// Everyone in the firm, including inactive staff (needed to name old
  /// messages). Use [activeContacts] for pickers.
  Future<Map<int, ChatContact>> contacts(
    int orgId, {
    bool refresh = false,
  }) async {
    if (!refresh && _contacts[orgId] != null) return _contacts[orgId]!;
    final rows = await _db
        .from('mbstaff')
        .select('staff_id, name, active_status')
        .eq('org_id', orgId)
        .order('name');
    final map = <int, ChatContact>{};
    for (final r in rows) {
      final c = ChatContact.fromRow(r);
      if (c.staffId != 0 && c.name.isNotEmpty) map[c.staffId] = c;
    }
    return _contacts[orgId] = map;
  }

  /// Active colleagues of [me], sorted by name.
  Future<List<ChatContact>> activeContacts(
    Staff me, {
    bool refresh = false,
  }) async {
    final all = await contacts(me.orgId, refresh: refresh);
    return all.values
        .where((c) => c.isActive && c.staffId != me.staffId)
        .toList()
      ..sort((a, b) => a.name.compareTo(b.name));
  }

  /// Display name of a staff member ("Former staff" when unknown).
  String nameOf(int orgId, int? staffId) =>
      _contacts[orgId]?[staffId]?.name ?? 'Former staff';

  // ------------------------------------------------------------------ photos

  /// Profile photo URL by staff id (`mbstaffphoto`, 010_mbchat_extras.sql).
  final Map<int, String> _photos = {};
  DateTime? _photosLoadedAt;
  int? _photosOrg;

  /// Bumped whenever a profile photo is loaded or changed, so screens that
  /// show avatars outside the chat lists (side menu, profile) can rebuild.
  final photosChanged = ValueNotifier<int>(0);

  /// A staff member's profile photo, if they have set one.
  String? photoOf(int? staffId) => staffId == null ? null : _photos[staffId];

  /// Loads the firm's profile photos (at most once a minute unless
  /// [refresh]). Keeps the last known photos if the server can't be reached
  /// or isn't set up for them yet.
  Future<void> loadPhotos(int orgId, {bool refresh = false}) async {
    final at = _photosLoadedAt;
    if (!refresh &&
        _photosOrg == orgId &&
        at != null &&
        DateTime.now().difference(at) < const Duration(minutes: 1)) {
      return;
    }
    _photosLoadedAt = DateTime.now();
    _photosOrg = orgId;
    try {
      final rows = await _db
          .from('mbstaffphoto')
          .select('staff_id, photo_url')
          .eq('org_id', orgId);
      final next = <int, String>{
        for (final r in rows)
          if (r['staff_id'] is num && '${r['photo_url'] ?? ''}'.isNotEmpty)
            (r['staff_id'] as num).toInt(): r['photo_url'] as String,
      };
      if (!mapEquals(next, _photos)) {
        _photos
          ..clear()
          ..addAll(next);
        photosChanged.value++;
      }
    } catch (e) {
      debugPrint('ChatStore: photos unavailable: $e');
    }
  }

  /// Largest photo accepted (they are resized on the phone first).
  static const maxPhotoBytes = 3 * 1024 * 1024;

  Future<String> _uploadPhoto(
    String folder,
    String name,
    Uint8List bytes,
  ) async {
    if (bytes.length > maxPhotoBytes) {
      throw Exception('Photos must be 3 MB or smaller');
    }
    final path =
        'chat/$folder/${name}_${DateTime.now().millisecondsSinceEpoch}.jpg';
    await _db.storage.from('attachments').uploadBinary(
          path,
          bytes,
          fileOptions: const FileOptions(contentType: 'image/jpeg'),
        );
    return _db.storage.from('attachments').getPublicUrl(path);
  }

  /// Deletes an old photo file; failures only leave the file behind.
  Future<void> _deletePhotoFile(String? url) async {
    const marker = '/attachments/';
    final i = url?.indexOf(marker) ?? -1;
    if (url == null || i < 0) return;
    final path = Uri.decodeComponent(url.substring(i + marker.length));
    try {
      await _db.storage.from('attachments').remove([path]);
    } catch (e) {
      debugPrint('ChatStore: old photo not removed: $e');
    }
  }

  /// Sets (or with null [bytes], removes) my profile photo.
  Future<void> setMyPhoto(Staff me, Uint8List? bytes) async {
    final old = _photos[me.staffId];
    if (bytes == null) {
      await _db.from('mbstaffphoto').delete().eq('staff_id', me.staffId);
      _photos.remove(me.staffId);
    } else {
      final url = await _uploadPhoto('photos', 'staff_${me.staffId}', bytes);
      await _db.from('mbstaffphoto').upsert({
        'staff_id': me.staffId,
        'org_id': me.orgId,
        'photo_url': url,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      });
      _photos[me.staffId] = url;
    }
    photosChanged.value++;
    notifyListeners();
    unawaited(_deletePhotoFile(old));
  }

  /// Sets (or with null [bytes], removes) a group's photo. Returns the new
  /// URL.
  Future<String?> setGroupPhoto(
    int roomId,
    Uint8List? bytes, {
    String? oldUrl,
  }) async {
    final url = bytes == null
        ? null
        : await _uploadPhoto('photos', 'group_$roomId', bytes);
    await _db
        .from('mbchatrooms')
        .update({'photo_url': url}).eq('room_id', roomId);
    notifyListeners();
    unawaited(_deletePhotoFile(oldUrl));
    return url;
  }

  // ------------------------------------------------------------------- rooms

  Future<List<ChatRoom>> rooms(Staff me) async {
    await contacts(me.orgId);
    await loadPhotos(me.orgId);
    final rows =
        await _db.rpc('mbchat_rooms', params: {'p_staff_id': me.staffId});
    final list = [
      for (final r in rows as List)
        ChatRoom.fromRow(Map<String, dynamic>.from(r as Map)),
    ];
    // Pinned first (newest pin on top), the rest in the server's order. The
    // server already sorts this way once 010_mbchat_extras.sql is run.
    final pinned = list.where((r) => r.isPinned).toList()
      ..sort((a, b) => b.pinnedAt!.compareTo(a.pinnedAt!));
    return [...pinned, ...list.where((r) => !r.isPinned)];
  }

  /// Most chats one person can pin.
  static const maxPinned = 3;

  /// Pins or unpins a chat for me only.
  Future<void> setPinned(Staff me, int roomId, {required bool pinned}) async {
    await _db
        .from('mbchatmembers')
        .update({
          'pinned_at': pinned ? DateTime.now().toUtc().toIso8601String() : null,
        })
        .eq('room_id', roomId)
        .eq('staff_id', me.staffId);
    notifyListeners();
  }

  Future<int> unreadTotal(Staff me) async {
    final v = await _db
        .rpc('mbchat_unread_total', params: {'p_staff_id': me.staffId});
    return v is num ? v.toInt() : 0;
  }

  /// Title shown for a chat: group name, or the other person's name.
  String titleOf(Staff me, ChatRoom room) => room.isGroup
      ? (room.groupName?.isNotEmpty == true ? room.groupName! : 'Group')
      : nameOf(me.orgId, room.otherStaffId);

  Future<int> openDirect(Staff me, int otherStaffId) async {
    final id = await _db.rpc(
      'mbchat_open_direct',
      params: {
        'p_org_id': me.orgId,
        'p_staff_id': me.staffId,
        'p_other_id': otherStaffId,
      },
    );
    return (id as num).toInt();
  }

  Future<int> createGroup(Staff me, String name, List<int> memberIds) async {
    final id = await _db.rpc(
      'mbchat_create_group',
      params: {
        'p_org_id': me.orgId,
        'p_staff_id': me.staffId,
        'p_name': name.trim(),
        'p_members': memberIds,
      },
    );
    notifyListeners();
    return (id as num).toInt();
  }

  /// Members of a chat, admins first, with when each last read it
  /// (used for the read ticks).
  Future<List<ChatMember>> members(int roomId) async {
    final rows = await _db
        .from('mbchatmembers')
        .select('staff_id, is_admin, last_read_at')
        .eq('room_id', roomId)
        .order('is_admin', ascending: false)
        .order('joined_at');
    return [
      for (final r in rows)
        (
          staffId: (r['staff_id'] as num).toInt(),
          isAdmin: r['is_admin'] == true,
          lastReadAt: DateTime.tryParse('${r['last_read_at']}')?.toLocal(),
        ),
    ];
  }

  Future<void> addMembers(int roomId, List<int> staffIds) async {
    if (staffIds.isEmpty) return;
    await _db.from('mbchatmembers').upsert(
      [
        for (final s in staffIds) {'room_id': roomId, 'staff_id': s},
      ],
      onConflict: 'room_id,staff_id',
      ignoreDuplicates: true,
    );
    notifyListeners();
  }

  Future<void> leaveGroup(Staff me, int roomId) async {
    await _db
        .from('mbchatmembers')
        .delete()
        .eq('room_id', roomId)
        .eq('staff_id', me.staffId);
    notifyListeners();
  }

  // ---------------------------------------------------------------- messages

  /// The latest [limit] messages, oldest first.
  Future<List<ChatMessage>> messages(int roomId, {int limit = 300}) async {
    final rows = await _db
        .from('mbchatmessages')
        .select()
        .eq('room_id', roomId)
        .order('msg_id', ascending: false)
        .limit(limit);
    return [for (final r in rows) ChatMessage.fromRow(r)].reversed.toList();
  }

  /// Messages from [fromId] up to (not including) [beforeId], oldest first.
  /// Used to bring older search matches into the loaded chat.
  Future<List<ChatMessage>> messagesBetween(
    int roomId, {
    required int fromId,
    required int beforeId,
    int limit = 2000,
  }) async {
    final rows = await _db
        .from('mbchatmessages')
        .select()
        .eq('room_id', roomId)
        .gte('msg_id', fromId)
        .lt('msg_id', beforeId)
        .order('msg_id', ascending: false)
        .limit(limit);
    return [for (final r in rows) ChatMessage.fromRow(r)].reversed.toList();
  }

  /// Ids of the messages in a chat containing [query], newest first. Null
  /// when the server can't search yet (010_mbchat_extras.sql not run), so
  /// the caller searches the loaded messages only.
  Future<List<int>?> searchIds(int roomId, String query) async {
    try {
      final rows = await _db.rpc(
        'mbchat_search',
        params: {'p_room_id': roomId, 'p_query': query.trim()},
      );
      return [
        for (final r in rows as List)
          ((r is Map ? r['msg_id'] : r) as num).toInt(),
      ];
    } catch (e) {
      debugPrint('ChatStore: server search unavailable: $e');
      return null;
    }
  }

  /// Messages newer than [afterId], oldest first (polling backup).
  Future<List<ChatMessage>> messagesAfter(int roomId, int afterId) async {
    final rows = await _db
        .from('mbchatmessages')
        .select()
        .eq('room_id', roomId)
        .gt('msg_id', afterId)
        .order('msg_id');
    return [for (final r in rows) ChatMessage.fromRow(r)];
  }

  Future<ChatMessage> send(Staff me, int roomId, String text) async {
    final row = await _db
        .from('mbchatmessages')
        .insert(
          {'room_id': roomId, 'sender_id': me.staffId, 'body': text.trim()},
        )
        .select()
        .single();
    notifyListeners();
    return ChatMessage.fromRow(row);
  }

  /// Largest attachment accepted.
  static const maxFileBytes = 10 * 1024 * 1024;

  /// Uploads a document or photo to the `attachments` bucket and sends it
  /// as a message, with an optional [caption].
  Future<ChatMessage> sendFile(
    Staff me,
    int roomId, {
    required Uint8List bytes,
    required String fileName,
    required bool isImage,
    String caption = '',
  }) async {
    if (bytes.length > maxFileBytes) {
      throw Exception('Files must be 10 MB or smaller');
    }
    final safeName = fileName.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final path =
        'chat/$roomId/${DateTime.now().millisecondsSinceEpoch}_$safeName';
    await _db.storage.from('attachments').uploadBinary(path, bytes);
    final url = _db.storage.from('attachments').getPublicUrl(path);

    final row = await _db
        .from('mbchatmessages')
        .insert({
          'room_id': roomId,
          'sender_id': me.staffId,
          'body': caption.trim(),
          'file_url': url,
          'file_name':
              fileName.length > 200 ? fileName.substring(0, 200) : fileName,
          'file_size': bytes.length,
          'file_type': isImage ? 'image' : 'document',
        })
        .select()
        .single();
    notifyListeners();
    return ChatMessage.fromRow(row);
  }

  /// Shares a phone contact (name and number) as a message.
  Future<ChatMessage> sendContact(
    Staff me,
    int roomId, {
    required String name,
    required String phone,
  }) async {
    final row = await _db
        .from('mbchatmessages')
        .insert({
          'room_id': roomId,
          'sender_id': me.staffId,
          'body': '',
          'file_name': name.length > 200 ? name.substring(0, 200) : name,
          'file_type': 'contact',
          'contact_phone': phone.length > 40 ? phone.substring(0, 40) : phone,
        })
        .select()
        .single();
    notifyListeners();
    return ChatMessage.fromRow(row);
  }

  /// Shares a location (with its street address, if found) as a message.
  Future<ChatMessage> sendLocation(
    Staff me,
    int roomId, {
    required double latitude,
    required double longitude,
    String? address,
  }) async {
    final label = address?.trim();
    final row = await _db
        .from('mbchatmessages')
        .insert({
          'room_id': roomId,
          'sender_id': me.staffId,
          'body': '',
          'file_type': 'location',
          'file_name': label == null || label.isEmpty
              ? null
              : (label.length > 200 ? label.substring(0, 200) : label),
          'latitude': latitude,
          'longitude': longitude,
        })
        .select()
        .single();
    notifyListeners();
    return ChatMessage.fromRow(row);
  }

  /// Shares a job as a card, with an optional [caption].
  Future<ChatMessage> sendJob(
    Staff me,
    int roomId, {
    required ChatJob job,
    String caption = '',
  }) async {
    final row = await _db
        .from('mbchatmessages')
        .insert({
          'room_id': roomId,
          'sender_id': me.staffId,
          'body': caption.trim(),
          'file_type': 'job',
          'job_id': job.jobId,
          'job_info': job.toInfo(),
        })
        .select()
        .single();
    notifyListeners();
    return ChatMessage.fromRow(row);
  }

  /// Who created a group (for "You created this group") and its photo.
  Future<({int? creatorId, String? photoUrl})> roomInfo(int roomId) async {
    Map<String, dynamic>? row;
    try {
      row = await _db
          .from('mbchatrooms')
          .select('created_by, photo_url')
          .eq('room_id', roomId)
          .maybeSingle();
    } catch (_) {
      // photo_url missing until 010_mbchat_extras.sql is run.
      row = await _db
          .from('mbchatrooms')
          .select('created_by')
          .eq('room_id', roomId)
          .maybeSingle();
    }
    final v = row?['created_by'];
    final photo = '${row?['photo_url'] ?? ''}'.trim();
    return (
      creatorId: v is num ? v.toInt() : int.tryParse('${v ?? ''}'),
      photoUrl: photo.isEmpty ? null : photo,
    );
  }

  // -------------------------------------------------------------------- jobs

  /// Open jobs of my firm and branch, newest first, for sharing into a chat
  /// (same jobs as the Jobs tab).
  Future<List<ChatJob>> shareableJobs(Staff me) async {
    final rows = await _db
        .from('jobshead')
        .select('job_id, job_uid, job_status, work_desc, client_id')
        .eq('org_id', me.orgId)
        .eq('loc_id', me.locId)
        .neq('job_status', 'C')
        .order('job_id', ascending: false);
    final clients = await _clientNames([for (final r in rows) r['client_id']]);
    final seen = <int>{};
    return [
      for (final r in rows)
        if (r['job_id'] is num && seen.add((r['job_id'] as num).toInt()))
          ChatJob(
            jobId: (r['job_id'] as num).toInt(),
            jobNo: '${r['job_uid'] ?? ''}'.trim(),
            client: clients[_asInt(r['client_id'])] ?? '',
            work: '${r['work_desc'] ?? ''}'.trim(),
            status: chatJobStatus(r['job_status']),
          ),
    ];
  }

  /// A shared job as the job details page needs it, read fresh from the
  /// server. Null if the job no longer exists.
  Future<Map<String, dynamic>?> jobDetails(int jobId) async {
    final r = await _db
        .from('jobshead')
        .select(
          'job_id, job_uid, job_status, jobdate, targetdate, work_desc, client_id',
        )
        .eq('job_id', jobId)
        .maybeSingle();
    if (r == null) return null;
    final clientId = _asInt(r['client_id']);
    final clients = await _clientNames([clientId]);
    String date(dynamic v) {
      final d = DateTime.tryParse('${v ?? ''}');
      return d == null ? '' : DateFormat('dd MMM yyyy').format(d);
    }

    return {
      'job_id': _asInt(r['job_id']),
      'client_id': clientId,
      'jobNo': r['job_uid'] ?? 'N/A',
      'status': chatJobStatus(r['job_status']),
      'company': clients[clientId] ?? 'Unknown Client',
      'job': r['work_desc'] ?? 'No description',
      'startDate': date(r['jobdate']),
      'deadline': date(r['targetdate']),
    };
  }

  Future<Map<int, String>> _clientNames(List<dynamic> ids) async {
    final list = ids.map(_asInt).whereType<int>().toSet().toList();
    if (list.isEmpty) return {};
    final rows = await _db
        .from('climaster')
        .select('client_id, clientname')
        .inFilter('client_id', list);
    return {
      for (final c in rows)
        if (_asInt(c['client_id']) != null)
          _asInt(c['client_id'])!: '${c['clientname'] ?? ''}'.trim(),
    };
  }

  static int? _asInt(dynamic v) =>
      v is num ? v.toInt() : int.tryParse('${v ?? ''}');

  Future<void> markRead(Staff me, int roomId) async {
    await _db.rpc(
      'mbchat_mark_read',
      params: {'p_room_id': roomId, 'p_staff_id': me.staffId},
    );
    notifyListeners();
  }

  // ---------------------------------------------------------------- realtime

  /// Calls [onMessage] for every new message in [roomId].
  RealtimeChannel watchRoom(int roomId, void Function(ChatMessage) onMessage) {
    return _db
        .channel('mbchat_room_$roomId')
        .onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'mbchatmessages',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'room_id',
            value: roomId,
          ),
          callback: (payload) =>
              onMessage(ChatMessage.fromRow(payload.newRecord)),
        )
        .subscribe();
  }

  /// Calls [onChange] when any chat of the firm changes (new message or
  /// new chat), so the chat list can reload.
  RealtimeChannel watchFirm(int orgId, VoidCallback onChange) {
    return _db
        .channel('mbchat_org_${orgId}_${DateTime.now().microsecondsSinceEpoch}')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'mbchatrooms',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'org_id',
            value: orgId,
          ),
          callback: (_) => onChange(),
        )
        .subscribe();
  }

  // -------------------------------------------------------------- presence

  Map<int, ChatPresence> _presence = {};

  /// Online / last seen from the latest [presence] call, if known.
  ChatPresence? presenceOf(int? staffId) =>
      staffId == null ? null : _presence[staffId];

  /// Online / last seen for everyone in the firm. Keeps the last known
  /// values if the server can't be reached or isn't set up for it yet.
  Future<Map<int, ChatPresence>> presence(int orgId) async {
    try {
      final rows =
          await _db.rpc('mbchat_presence', params: {'p_org_id': orgId});
      final list = [
        for (final r in rows as List)
          ChatPresence.fromRow(Map<String, dynamic>.from(r as Map)),
      ];
      _presence = {for (final pr in list) pr.staffId: pr};
    } catch (e) {
      debugPrint('ChatStore: presence unavailable: $e');
    }
    return _presence;
  }

  /// Tell colleagues I'm in the app ([online] true, every minute) or have
  /// just left it (false). Failures are ignored; the next report retries.
  Future<void> reportSeen(Staff me, {required bool online}) async {
    try {
      await _db.rpc(
        'mbchat_seen',
        params: {
          'p_staff_id': me.staffId,
          'p_org_id': me.orgId,
          'p_online': online,
        },
      );
    } catch (e) {
      debugPrint('ChatStore: presence report failed: $e');
    }
  }

  // ---------------------------------------------------------------- typing

  /// Bumped whenever someone starts or stops typing; screens listen to it.
  /// (Separate from notifyListeners, which reloads chat lists.)
  final typingChanged = ValueNotifier<int>(0);

  RealtimeChannel? _typingChannel;
  Timer? _typingSweep;
  DateTime _lastTypingSent = DateTime.fromMillisecondsSinceEpoch(0);

  /// room id -> staff id -> when their "typing" expires.
  final Map<int, Map<int, DateTime>> _typing = {};

  /// Listen for colleagues typing anywhere in the firm. Typing signals are
  /// sent live only (Supabase broadcast), never stored.
  void startTyping(int orgId) {
    stopTyping();
    _typingChannel = _db
        .channel('mbchat_typing_$orgId')
        .onBroadcast(
          event: 'typing',
          callback: (msg) {
            final data = msg['payload'] is Map
                ? Map<String, dynamic>.from(msg['payload'] as Map)
                : msg;
            final room = (data['room_id'] as num?)?.toInt();
            final staff = (data['staff_id'] as num?)?.toInt();
            if (room == null || staff == null) return;
            (_typing[room] ??= {})[staff] =
                DateTime.now().add(const Duration(seconds: 5));
            typingChanged.value++;
          },
        )
        .subscribe();
    // Drop typists who went quiet.
    _typingSweep = Timer.periodic(const Duration(seconds: 1), (_) {
      final now = DateTime.now();
      var changed = false;
      for (final who in _typing.values) {
        final before = who.length;
        who.removeWhere((_, until) => until.isBefore(now));
        changed |= who.length != before;
      }
      if (changed) typingChanged.value++;
    });
  }

  void stopTyping() {
    _typingSweep?.cancel();
    if (_typingChannel != null) _db.removeChannel(_typingChannel!);
    _typingChannel = null;
    _typing.clear();
  }

  /// Tell the chat I'm typing (at most every 3 seconds).
  void sendTyping(Staff me, int roomId) {
    final now = DateTime.now();
    if (_typingChannel == null ||
        now.difference(_lastTypingSent) < const Duration(seconds: 3)) {
      return;
    }
    _lastTypingSent = now;
    _typingChannel!.sendBroadcastMessage(
      event: 'typing',
      payload: {'room_id': roomId, 'staff_id': me.staffId},
    ).catchError((_) => ChannelResponse.error);
  }

  /// Colleagues typing in a chat right now (excluding me).
  List<int> typingIn(int roomId, int myStaffId) => [
        for (final e in (_typing[roomId] ?? const <int, DateTime>{}).entries)
          if (e.key != myStaffId) e.key,
      ];

  /// "typing…" or "Arul is typing…" / "Arul, Chitra are typing…".
  String? typingLabel(Staff me, int roomId, {required bool isGroup}) {
    final ids = typingIn(roomId, me.staffId);
    if (ids.isEmpty) return null;
    if (!isGroup) return 'typing…';
    final names = ids.map((id) => nameOf(me.orgId, id).split(' ').first);
    return ids.length == 1
        ? '${names.first} is typing…'
        : '${names.join(', ')} are typing…';
  }

  Future<void> unwatch(RealtimeChannel? channel) async {
    if (channel != null) await _db.removeChannel(channel);
  }
}
