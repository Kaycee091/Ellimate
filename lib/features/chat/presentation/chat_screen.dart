import 'dart:async';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:go_router/go_router.dart';
import 'package:uuid/uuid.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/services/providers.dart';
import '../../../core/utils/date_time_utils.dart';
import '../../../features/auth/domain/auth_providers.dart';
import '../../../features/chat/data/chat_repository.dart';
import '../../../shared/models/apartment.dart';
import '../../../shared/models/chat_message.dart';
import '../../../shared/widgets/ellimate_avatar.dart';
import '../../../shared/widgets/ellimate_states.dart';
import '../../roommates/presentation/roommates_screen.dart'
    show roommatesProvider;
import 'attachment_opener.dart';
import '../voice/voice_note_player.dart';
import '../voice/voice_note_utils.dart';
import '../voice/voice_recorder.dart';
import '../../../core/security/app_lock_controller.dart';
import '../voice/voice_note_cache.dart';

final chatMessagesProvider =
    StateNotifierProvider<ChatNotifier, AsyncValue<List<ChatMessage>>>((ref) {
  // Start over when the user signs in as someone else or changes apartment.
  ref.watch(currentUserIdProvider);
  ref.watch(currentApartmentProvider.select((a) => a.valueOrNull?.id));
  return ChatNotifier(ref);
});

/// Roommates' messages since the user last opened the chat (for the badge
/// on the Chat tab). Recounted whenever a message arrives or changes.
final chatUnreadCountProvider = FutureProvider<int>((ref) async {
  final apartmentId =
      ref.watch(currentApartmentProvider.select((a) => a.valueOrNull?.id));
  if (apartmentId == null) return 0;
  ref.watch(chatMessagesProvider.select((s) {
    final list = s.valueOrNull;
    return list == null || list.isEmpty ? null : list.last.id;
  }));
  return ref.read(chatRepositoryProvider).unreadCount(apartmentId);
});

/// Delivery and read times of every member, kept live with Realtime.
final chatReceiptsProvider =
    StateNotifierProvider<ChatReceiptsNotifier, Map<String, ChatReceipt>>(
        (ref) {
  final apartmentId =
      ref.watch(currentApartmentProvider.select((a) => a.valueOrNull?.id));
  return ChatReceiptsNotifier(ref, apartmentId);
});

/// The user's own "share read receipts" setting (on by default).
final readReceiptsSettingProvider = FutureProvider<bool>((ref) async {
  ref.watch(currentUserIdProvider);
  return ref.read(chatRepositoryProvider).fetchReadReceiptsSetting();
});

class ChatReceiptsNotifier extends StateNotifier<Map<String, ChatReceipt>> {
  ChatReceiptsNotifier(Ref ref, this._apartmentId)
      : _client = ref.read(supabaseClientProvider),
        _repo = ref.read(chatRepositoryProvider),
        super(const {}) {
    final id = _apartmentId;
    if (id == null) return;
    _repo.fetchReceipts(id).then((r) {
      if (mounted) state = {...r, ...state};
    });
    _channel = _repo.subscribeToReceipts(
      apartmentId: id,
      onReceipt: (r) {
        if (mounted) state = {...state, r.userId: r};
      },
    );
  }

  final String? _apartmentId;
  final SupabaseClient _client;
  final ChatRepository _repo;
  RealtimeChannel? _channel;

  @override
  void dispose() {
    final c = _channel;
    if (c != null) _client.removeChannel(c);
    super.dispose();
  }
}

/// What is needed to send a message again after a failure.
class _Outgoing {
  _Outgoing(this.text, this.bytes, this.name, {this.voice});
  final String text;
  final Uint8List? bytes;
  final String? name;
  final _OutgoingVoice? voice;

  /// Set once the file is stored: a retry after a failed save only saves
  /// the message again, without a second upload.
  UploadedChatAttachment? uploaded;
}

class _OutgoingVoice {
  const _OutgoingVoice(this.format, this.duration, this.waveform);
  final VoiceNoteFormat format;
  final Duration duration;
  final List<int> waveform;
}

class ChatNotifier extends StateNotifier<AsyncValue<List<ChatMessage>>> {
  ChatNotifier(this._ref)
      : _client = _ref.read(supabaseClientProvider),
        super(const AsyncValue.loading()) {
    _init();
  }

  final Ref _ref;
  final SupabaseClient _client;
  RealtimeChannel? _channel;
  RealtimeChannel? _hiddenChannel;
  String? _apartmentId;
  final Map<String, UserProfileSummary?> _profiles = {};
  final Map<String, _Outgoing> _outgoing = {};
  Timer? _deliveredTimer;

  ChatRepository get _repo => _ref.read(chatRepositoryProvider);
  String? get _me => _ref.read(currentUserIdProvider);

  Future<void> _init() async {
    try {
      final apartment = await _ref.read(currentApartmentProvider.future);
      if (!mounted) return;
      if (apartment == null) {
        state = const AsyncValue.data([]);
        return;
      }
      _apartmentId = apartment.id;
      await _loadMessages();
      _subscribeToMessages();
    } catch (e, st) {
      if (mounted) state = AsyncValue.error(e, st);
    }
  }

  /// Tells the others this device has the chat (debounced).
  void _markDelivered() {
    final id = _apartmentId;
    if (id == null) return;
    _deliveredTimer?.cancel();
    _deliveredTimer = Timer(const Duration(milliseconds: 800), () {
      _repo.markDelivered(id);
    });
  }

  Future<void> _refreshProfiles() async {
    if (_apartmentId == null) return;
    final members = await _ref
        .read(apartmentRepositoryProvider)
        .fetchMembers(_apartmentId!);
    for (final m in members) {
      _profiles[m.userId] = m.profile;
    }
  }

  ChatMessage _enrich(ChatMessage msg) {
    final profile = _profiles[msg.userId];
    return msg.copyWith(
      senderName: profile?.name ?? msg.senderName,
      senderAvatarUrl: profile?.avatarUrl ?? msg.senderAvatarUrl,
    );
  }

  List<ChatMessage> get _current => state.valueOrNull ?? const <ChatMessage>[];

  /// Adds a message, or swaps it for the one shown while it was sending
  /// (our own messages arrive from the insert response and from realtime).
  void _addMessage(ChatMessage msg) {
    if (!mounted) return;
    final current = _current;
    final i = current.indexWhere((m) => m.id == msg.id);
    if (i >= 0) {
      if (!current[i].isPending) return;
      final updated = [...current];
      updated[i] = _enrich(msg).copyWith(
        senderName: current[i].senderName,
        senderAvatarUrl: current[i].senderAvatarUrl,
      );
      _outgoing.remove(msg.id);
      state = AsyncValue.data(_sorted(updated));
      return;
    }
    state = AsyncValue.data(_sorted([...current, _enrich(msg)]));
  }

  /// Sent messages by time; the ones still sending stay at the bottom.
  static List<ChatMessage> _sorted(List<ChatMessage> list) {
    final sent = list.where((m) => !m.isPending).toList()
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    final pending = list.where((m) => m.isPending).toList()
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return [...sent, ...pending];
  }

  /// Swaps in a newer version of a message we already show (an edit or a
  /// deletion), keeping its sender details and the viewer's own choices.
  void _replaceMessage(ChatMessage msg) {
    if (!mounted) return;
    final current = state.valueOrNull;
    if (current == null) return;
    final i = current.indexWhere((m) => m.id == msg.id);
    if (i < 0) return;
    final old = current[i];
    final updated = [...current];
    updated[i] = _enrich(msg).copyWith(
      senderName: old.senderName,
      senderAvatarUrl: old.senderAvatarUrl,
      attachmentHiddenForMe: old.attachmentHiddenForMe,
    );
    state = AsyncValue.data(updated);
  }

  void _removeLocal(String messageId) {
    if (!mounted) return;
    state = AsyncValue.data(_current.where((m) => m.id != messageId).toList());
  }

  void _hideAttachmentLocal(String messageId) {
    if (!mounted) return;
    state = AsyncValue.data([
      for (final m in _current)
        m.id == messageId ? m.copyWith(attachmentHiddenForMe: true) : m,
    ]);
  }

  static const _pageSize = 50;
  bool _hasMore = false;
  bool _loadingOlder = false;

  /// Whether older messages can be loaded.
  bool get hasMore => _hasMore;

  Future<List<ChatMessage>> _withHidden(List<ChatMessage> msgs) async {
    final hidden = await _repo.fetchHiddenAttachments(msgs.map((m) => m.id));
    if (hidden.isEmpty) return msgs;
    return [
      for (final m in msgs)
        hidden.contains(m.id) ? m.copyWith(attachmentHiddenForMe: true) : m,
    ];
  }

  Future<void> _loadMessages() async {
    if (_apartmentId == null) return;
    try {
      var msgs = await _repo.fetchMessages(
        apartmentId: _apartmentId!,
        limit: _pageSize,
      );
      msgs = await _withHidden(msgs);
      try {
        await _refreshProfiles();
      } catch (_) {
        // Names from the message query are good enough as a fallback.
      }
      _hasMore = msgs.length >= _pageSize;
      if (!mounted) return;
      // Keep messages that are still on their way out
      final known = {for (final m in msgs) m.id};
      final pending =
          _current.where((m) => m.isPending && !known.contains(m.id));
      state = AsyncValue.data(_sorted([...msgs.map(_enrich), ...pending]));
      _markDelivered();
    } catch (e, st) {
      if (mounted && state.valueOrNull == null) {
        state = AsyncValue.error(e, st);
      }
    }
  }

  /// Loads the page of messages before the oldest one shown.
  Future<void> loadOlder() async {
    final current = state.valueOrNull;
    if (_apartmentId == null || current == null || current.isEmpty) return;
    if (_loadingOlder || !_hasMore) return;
    _loadingOlder = true;
    try {
      final oldest =
          current.firstWhere((m) => !m.isPending, orElse: () => current.first);
      var older = await _repo.fetchMessages(
        apartmentId: _apartmentId!,
        limit: _pageSize,
        beforeId: oldest.id,
      );
      older = await _withHidden(older);
      _hasMore = older.length >= _pageSize;
      if (!mounted) return;
      final known = {for (final m in _current) m.id};
      state = AsyncValue.data([
        ...older.where((m) => !known.contains(m.id)).map(_enrich),
        ..._current,
      ]);
    } finally {
      _loadingOlder = false;
    }
  }

  bool _lostConnection = false;
  bool _catchingUp = false;
  Timer? _readyFallback;

  /// Live again after a network drop: fetch what was missed meanwhile.
  void _onReady() {
    _readyFallback?.cancel();
    if (!_lostConnection || !mounted) return;
    _lostConnection = false;
    _catchUp();
  }
  AppLifecycleListener? _lifecycle;

  /// Merges the newest page into what is shown: adds messages missed while
  /// offline and applies edits / deletions, without dropping older pages.
  Future<void> _catchUp() async {
    final id = _apartmentId;
    if (id == null || _catchingUp || !mounted) return;
    _catchingUp = true;
    try {
      var latest = await _repo.fetchMessages(apartmentId: id, limit: _pageSize);
      latest = await _withHidden(latest);
      if (!mounted) return;
      final byId = {for (final m in _current) m.id: m};
      final gap = latest.length >= _pageSize &&
          latest.every((m) => !byId.containsKey(m.id));
      if (gap) {
        // More was missed than one page: start again from the newest.
        _hasMore = true;
        final pending = _current.where((m) => m.isPending);
        state = AsyncValue.data(_sorted([...latest.map(_enrich), ...pending]));
      } else {
        for (final m in latest) {
          final old = byId[m.id];
          byId[m.id] = old == null
              ? _enrich(m)
              : _enrich(m).copyWith(
                  senderName: old.senderName,
                  senderAvatarUrl: old.senderAvatarUrl,
                );
          if (old != null && old.isPending) _outgoing.remove(m.id);
        }
        state = AsyncValue.data(_sorted(byId.values.toList()));
      }
      _markDelivered();
      _ref.invalidate(chatReceiptsProvider);
    } catch (_) {
      // Still offline: the next reconnect or resume tries again.
    } finally {
      _catchingUp = false;
    }
  }

  void _subscribeToMessages() {
    if (_apartmentId == null) return;

    _channel = _repo.subscribeToMessages(
      apartmentId: _apartmentId!,
      onMessage: (msg) async {
        // Someone we haven't seen yet (e.g. a new roommate)
        if (!_profiles.containsKey(msg.userId)) {
          try {
            await _refreshProfiles();
          } catch (_) {}
        }
        _addMessage(msg);
        if (msg.userId != _me) _markDelivered();
      },
      onChanged: _replaceMessage,
      onStatus: (status) {
        if (status == RealtimeSubscribeStatus.subscribed) {
          // Wait for the server to deliver changes again (onReady); catch
          // up anyway should that signal not come.
          _readyFallback?.cancel();
          _readyFallback = Timer(const Duration(seconds: 5), _onReady);
        } else {
          _readyFallback?.cancel();
          _lostConnection = true;
        }
      },
      onReady: _onReady,
    );
    // Phones pause sockets in the background; check for missed messages
    // when the app comes back.
    _lifecycle ??= AppLifecycleListener(onResume: _catchUp);

    final me = _me;
    if (me != null) {
      _hiddenChannel = _repo.subscribeToHidden(
        userId: me,
        onHidden: (id, attachmentOnly) =>
            attachmentOnly ? _hideAttachmentLocal(id) : _removeLocal(id),
      );
    }
  }

  Future<void> editMessage(String messageId, String text) async {
    final updated =
        await _repo.editMessage(messageId: messageId, message: text);
    _replaceMessage(updated);
  }

  /// Removes the message for everyone (sender, or admin moderation).
  Future<void> deleteForEveryone(String messageId) async {
    await _ref.read(voiceNotePlayerProvider).forget(messageId);
    final msg = _current.where((m) => m.id == messageId).firstOrNull;
    final updated = await _repo.deleteMessage(
      messageId,
      attachmentPath: msg?.attachmentPath,
      legacyImagePath: msg?.imagePath,
    );
    _replaceMessage(updated);
  }

  /// Hides the message for the current user only.
  Future<void> deleteForMe(String messageId) async {
    await _ref.read(voiceNotePlayerProvider).forget(messageId);
    if (_outgoing.containsKey(messageId)) {
      discardFailed(messageId);
      return;
    }
    await _repo.hideMessage(messageId);
    _removeLocal(messageId);
  }

  Future<void> deleteAttachmentForEveryone(String messageId) async {
    await _ref.read(voiceNotePlayerProvider).forget(messageId);
    final updated = await _repo.deleteAttachment(messageId);
    _replaceMessage(updated);
  }

  Future<void> deleteAttachmentForMe(String messageId) async {
    await _ref.read(voiceNotePlayerProvider).forget(messageId);
    await _repo.hideMessage(messageId, attachmentOnly: true);
    _hideAttachmentLocal(messageId);
  }

  String? get apartmentId => _apartmentId;

  /// Shows the message at once, then uploads the file (if any) and sends.
  /// A failure leaves it in the list marked "Not sent" with a retry.
  Future<void> sendMessage(
    String message,
    String userId, {
    Uint8List? fileBytes,
    String? fileName,
  }) async {
    if (_apartmentId == null) {
      throw const AppException(
        message: 'Join an apartment to start chatting.',
      );
    }
    final id = const Uuid().v4();
    final out = _Outgoing(message.trim(), fileBytes, fileName);
    _outgoing[id] = out;
    final info = fileBytes != null && fileName != null
        ? ChatRepository.validateAttachment(
            filename: fileName, sizeBytes: fileBytes.length)
        : null;
    final me = _profiles[userId];
    _addMessage(ChatMessage(
      id: id,
      apartmentId: _apartmentId!,
      userId: userId,
      message: out.text,
      createdAt: DateTime.now().toUtc(),
      attachmentName: fileName,
      attachmentSize: fileBytes?.length,
      attachmentType: info?.type,
      attachmentMime: info?.mime,
      senderName: me?.name,
      senderAvatarUrl: me?.avatarUrl,
      sendStatus:
          fileBytes != null ? SendStatus.uploading : SendStatus.sending,
    ));
    await _send(id, userId);
  }

  /// Sends a recorded voice note like any other message: shown at once,
  /// "Not sent" with a retry on failure. Its file name comes from the
  /// message id, so a retry never uploads or posts it twice.
  Future<void> sendVoiceNote(
    String userId, {
    required Uint8List bytes,
    required VoiceNoteFormat format,
    required Duration duration,
    required List<int> waveform,
  }) async {
    if (_apartmentId == null) {
      throw const AppException(
          message: 'Join an apartment to start chatting.');
    }
    final problem = validateVoiceNote(
        sizeBytes: bytes.length, duration: duration, mime: format.mime);
    if (problem != null) throw ValidationException(message: problem);
    final id = const Uuid().v4();
    _outgoing[id] = _Outgoing('', bytes, 'Voice note',
        voice: _OutgoingVoice(format, duration, waveform));
    final me = _profiles[userId];
    _addMessage(ChatMessage(
      id: id,
      apartmentId: _apartmentId!,
      userId: userId,
      message: '',
      createdAt: DateTime.now().toUtc(),
      attachmentName: 'Voice note',
      attachmentSize: bytes.length,
      attachmentType: 'voice',
      attachmentMime: format.mime,
      voiceDurationMs: duration.inMilliseconds,
      voiceWaveform: downsampleWaveform(waveform),
      senderName: me?.name,
      senderAvatarUrl: me?.avatarUrl,
      sendStatus: SendStatus.uploading,
    ));
    // The sender never downloads their own recording to play it.
    unawaited(_ref.read(voiceNoteCacheProvider).put(
          voiceNotePath(
            apartmentId: _apartmentId!,
            userId: userId,
            messageId: id,
            extension: format.extension,
          ),
          bytes,
        ));
    await _send(id, userId);
  }

  Future<void> _send(String id, String userId) async {
    final out = _outgoing[id];
    if (out == null || _apartmentId == null) return;
    try {
      var uploaded = out.uploaded;
      final needsUpload = uploaded == null && out.bytes != null;
      if (needsUpload) _setStatus(id, SendStatus.uploading);
      if (!needsUpload) {
        // Nothing to upload (text, or stored by an earlier attempt).
      } else if (out.voice != null) {
        uploaded = await _repo.uploadVoiceNote(
          apartmentId: _apartmentId!,
          userId: userId,
          messageId: id,
          bytes: out.bytes!,
          format: out.voice!.format,
          duration: out.voice!.duration,
          waveform: out.voice!.waveform,
        );
      } else if (out.name != null) {
        uploaded = await _repo.uploadAttachment(
          apartmentId: _apartmentId!,
          userId: userId,
          bytes: out.bytes!,
          filename: out.name!,
          fileId: id,
        );
      }
      out.uploaded = uploaded;
      if (needsUpload) _setStatus(id, SendStatus.sending);
      final sent = await _repo.sendMessage(
        id: id,
        apartmentId: _apartmentId!,
        userId: userId,
        message: out.text,
        attachment: uploaded,
      );
      _outgoing.remove(id);
      _addMessage(sent);
    } catch (e) {
      // The realtime echo may already have confirmed it
      final shown = _current.where((m) => m.id == id).firstOrNull;
      if (shown == null || !shown.isPending) return;
      _setStatus(id, SendStatus.failed);
      rethrow;
    }
  }

  void _setStatus(String id, SendStatus status) {
    if (!mounted) return;
    state = AsyncValue.data([
      for (final m in _current) m.id == id ? m.copyWith(sendStatus: status) : m,
    ]);
  }

  Future<void> retry(String id) async {
    final userId = _me;
    if (userId == null || !_outgoing.containsKey(id)) return;
    _setStatus(id, SendStatus.sending);
    await _send(id, userId);
  }

  void discardFailed(String id) {
    final out = _outgoing.remove(id);
    _removeLocal(id);
    // A voice note may already be uploaded: do not leave it behind.
    final userId = _me;
    if (out?.voice != null && _apartmentId != null && userId != null) {
      _repo.discardVoiceNote(voiceNotePath(
        apartmentId: _apartmentId!,
        userId: userId,
        messageId: id,
        extension: out!.voice!.format.extension,
      ));
    }
  }

  Future<void> refresh() => _loadMessages();

  @override
  void dispose() {
    _deliveredTimer?.cancel();
    _readyFallback?.cancel();
    _lifecycle?.dispose();
    for (final c in [_channel, _hiddenChannel]) {
      if (c != null) _client.removeChannel(c);
    }
    super.dispose();
  }
}

class ChatScreen extends ConsumerStatefulWidget {
  const ChatScreen({super.key});

  @override
  ConsumerState<ChatScreen> createState() => _ChatScreenState();
}

class _PendingAttachment {
  const _PendingAttachment({
    required this.bytes,
    required this.name,
    required this.type,
    required this.mime,
  });

  final Uint8List bytes;
  final String name;
  final String type;
  final String mime;

  String get formattedSize {
    final b = bytes.length;
    if (b < 1024) return '$b B';
    if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(1)} KB';
    return '${(b / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}

class _ChatScreenState extends ConsumerState<ChatScreen>
    with WidgetsBindingObserver {
  final _messageController = TextEditingController();
  final _scrollController = ScrollController();
  _PendingAttachment? _pendingAttachment;
  final Map<String, Future<String>> _signedUrlCache = {};
  String? _lastReadId;
  GoRouter? _router;
  final _voice = VoiceRecorderController();
  bool _sendingVoice = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _voice.addListener(_onVoiceChanged);
    // While the chat is on screen, everything shown counts as read.
    ref.listenManual<AsyncValue<List<ChatMessage>>>(
      chatMessagesProvider,
      (_, next) => _markRead(next.valueOrNull),
      fireImmediately: true,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Coming back from a page opened over the chat (e.g. a profile)
    final router = GoRouter.maybeOf(context);
    if (router != _router) {
      _router?.routerDelegate.removeListener(_onRouteChanged);
      _router = router;
      _router?.routerDelegate.addListener(_onRouteChanged);
    }
  }

  void _onRouteChanged() =>
      _markRead(ref.read(chatMessagesProvider).valueOrNull);

  void _onVoiceChanged() {
    final error = _voice.error;
    if (error != null && mounted) {
      _voice.clearError();
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(error)));
    }
  }

  /// Tap: hands-free recording. Hold: records until released (slide up to
  /// lock, slide left to cancel). Either way it ends in a preview.
  Future<void> _startVoice({required bool hold}) async {
    if (_voice.phase != VoiceRecorderPhase.idle) return;
    final allowed = await ensureMicrophonePermission(context);
    if (!allowed || !mounted) return;
    await ref.read(voiceNotePlayerProvider).pause();
    await _voice.start(lockedMode: !hold);
  }

  Future<void> _sendVoice() async {
    if (_sendingVoice) return; // double tap
    final userId = ref.read(currentUserIdProvider);
    if (userId == null) return;
    _sendingVoice = true;
    try {
      final note = await _voice.takeForSending();
      if (note == null) return;
      await ref.read(chatMessagesProvider.notifier).sendVoiceNote(
            userId,
            bytes: note.bytes,
            format: note.format,
            duration: note.duration,
            waveform: note.waveform,
          );
      _scrollToBottom();
    } on AppException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Voice note not sent. Tap it to retry.')));
      }
    } finally {
      _sendingVoice = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // A call or switching apps: keep what was recorded as a preview
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _voice.interrupt();
    }
    if (state == AppLifecycleState.resumed) {
      _markRead(ref.read(chatMessagesProvider).valueOrNull);
    }
  }

  /// The user can actually see the conversation: the app is in the
  /// foreground and no other page covers the chat.
  bool get _chatVisible {
    if (!mounted) return false;
    final life = WidgetsBinding.instance.lifecycleState;
    if (life != null && life != AppLifecycleState.resumed) return false;
    try {
      final path = _router?.routerDelegate.currentConfiguration.uri.path;
      if (path != null && path != '/chat') return false;
    } catch (_) {}
    return ModalRoute.of(context)?.isCurrent ?? true;
  }

  Future<void> _markRead(List<ChatMessage>? messages) async {
    if (messages == null || !_chatVisible) return;
    final apartmentId = ref.read(chatMessagesProvider.notifier).apartmentId;
    if (apartmentId == null) return;
    final lastId = messages.isEmpty ? '' : messages.last.id;
    if (lastId == _lastReadId) return;
    _lastReadId = lastId;
    await ref.read(chatRepositoryProvider).markRead(apartmentId);
    if (mounted) ref.invalidate(chatUnreadCountProvider);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _router?.routerDelegate.removeListener(_onRouteChanged);
    _messageController.dispose();
    _scrollController.dispose();
    _voice.removeListener(_onVoiceChanged);
    _voice.dispose();
    super.dispose();
  }

  Future<String> _getSignedUrl(ChatMessage msg) {
    final path = msg.effectiveAttachmentPath!;
    final isLegacy =
        (msg.attachmentPath == null || msg.attachmentPath!.isEmpty) &&
            msg.imagePath != null;
    return _signedUrlCache.putIfAbsent(
      path,
      () => ref
          .read(chatRepositoryProvider)
          .getAttachmentSignedUrl(path, isLegacyImageBucket: isLegacy),
    );
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
        );
      }
    });
  }

  void _stageAttachment(Uint8List bytes, String name) {
    try {
      final info = ChatRepository.validateAttachment(
        filename: name,
        sizeBytes: bytes.length,
      );
      setState(() {
        _pendingAttachment = _PendingAttachment(
          bytes: bytes,
          name: name,
          type: info.type,
          mime: info.mime,
        );
      });
    } on AppException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.message)),
        );
      }
    }
  }

  Future<void> _pickImage(ImageSource source) async {
    try {
      final picker = ImagePicker();
      final picked =
          await AppLockController.whileSuspended(() => picker.pickImage(
                source: source,
                maxWidth: 1600,
                maxHeight: 1600,
                imageQuality: 85,
              ));
      if (picked == null) return;
      final bytes = await picked.readAsBytes();
      if (!mounted) return;
      _stageAttachment(bytes, picked.name);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Unable to select image: $e')),
        );
      }
    }
  }

  Future<void> _pickFile({FileType fileType = FileType.any}) async {
    try {
      final result = await AppLockController.whileSuspended(
          () => FilePicker.platform.pickFiles(
                type: fileType,
                withData: true,
              ));
      if (result == null || result.files.isEmpty) return;
      final file = result.files.first;
      final bytes = file.bytes;
      if (bytes == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Unable to read the selected file.')),
          );
        }
        return;
      }
      if (!mounted) return;
      _stageAttachment(bytes, file.name);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Unable to select file: $e')),
        );
      }
    }
  }

  void _showAttachmentMenu() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.cardSurface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.photo_library_outlined,
                    color: AppColors.primaryCoral),
                title: const Text('Photo or Image'),
                subtitle: const Text('JPG, PNG, HEIC, WebP, GIF'),
                onTap: () {
                  Navigator.pop(ctx);
                  _pickImage(ImageSource.gallery);
                },
              ),
              if (!kIsWeb)
                ListTile(
                  leading: const Icon(Icons.camera_alt_outlined,
                      color: AppColors.primaryCoral),
                  title: const Text('Take Photo'),
                  onTap: () {
                    Navigator.pop(ctx);
                    _pickImage(ImageSource.camera);
                  },
                ),
              ListTile(
                leading: const Icon(Icons.description_outlined,
                    color: AppColors.blue),
                title: const Text('Document or any file'),
                subtitle: const Text(
                    'PDF, Office, ZIP and every other type (up to 25 MB)'),
                onTap: () {
                  Navigator.pop(ctx);
                  _pickFile(fileType: FileType.any);
                },
              ),
              ListTile(
                leading: const Icon(Icons.videocam_outlined,
                    color: AppColors.purple),
                title: const Text('Video'),
                subtitle: const Text('MP4, MOV, 3GP, MKV and more'),
                onTap: () {
                  Navigator.pop(ctx);
                  _pickFile(fileType: FileType.video);
                },
              ),
              ListTile(
                leading: const Icon(Icons.audiotrack_outlined,
                    color: AppColors.success),
                title: const Text('Audio'),
                subtitle: const Text('MP3, M4A, voice notes and more'),
                onTap: () {
                  Navigator.pop(ctx);
                  _pickFile(fileType: FileType.audio);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// The message appears at once (with a clock) and is sent in the
  /// background; a failure marks it "Not sent" with a retry.
  Future<void> _sendMessage() async {
    final text = _messageController.text.trim();
    final pending = _pendingAttachment;
    if (text.isEmpty && pending == null) return;

    final user = ref.read(currentUserProvider);
    final apartmentId = ref.read(chatMessagesProvider.notifier).apartmentId;
    if (user == null || apartmentId == null) return;

    _messageController.clear();
    setState(() => _pendingAttachment = null);
    _scrollToBottom();
    try {
      await ref.read(chatMessagesProvider.notifier).sendMessage(
            text,
            user.id,
            fileBytes: pending?.bytes,
            fileName: pending?.name,
          );
    } on AppException catch (e) {
      _showError(e.message);
    } catch (_) {
      _showError('Message not sent. Tap it to try again.');
    }
  }

  void _showError(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _retry(ChatMessage msg) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: AppColors.cardSurface,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.refresh_rounded,
                  color: AppColors.primaryNavy),
              title: const Text('Try again'),
              onTap: () => Navigator.pop(ctx, 'retry'),
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline_rounded,
                  color: AppColors.error),
              title: const Text('Delete',
                  style: TextStyle(color: AppColors.error)),
              onTap: () => Navigator.pop(ctx, 'discard'),
            ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    final notifier = ref.read(chatMessagesProvider.notifier);
    if (action == 'discard') notifier.discardFailed(msg.id);
    if (action == 'retry') {
      try {
        await notifier.retry(msg.id);
      } on AppException catch (e) {
        _showError(e.message);
      } catch (_) {
        _showError('Message not sent. Check your connection.');
      }
    }
  }

  String? _lastMessageId;

  Future<void> _loadOlder() async {
    try {
      await ref.read(chatMessagesProvider.notifier).loadOlder();
    } on AppException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }

  /// Whether the user may remove [msg] for everyone: their own message, or
  /// as an admin (only the main admin may remove the main admin's).
  bool _canDeleteForEveryone(ChatMessage msg, {required bool isAdmin}) {
    final me = ref.read(currentUserIdProvider);
    if (msg.userId == me) return true;
    if (!isAdmin) return false;
    final apt = ref.read(currentApartmentProvider).valueOrNull;
    if (apt == null) return true; // the database still checks
    if (apt.isOwner(me)) return true;
    return !apt.isOwner(msg.userId);
  }

  /// Options for a message: info, open, edit, remove attachment, delete.
  Future<void> _openMessageActions(
    ChatMessage msg, {
    required bool isMe,
    required bool isAdmin,
  }) async {
    if (msg.sendStatus == SendStatus.failed) return _retry(msg);
    if (msg.isPending) return;

    final preview = msg.isDeleted
        ? 'Deleted message'
        : msg.message.isNotEmpty
            ? msg.message
            : (msg.attachmentName ?? 'Attachment');
    final forEveryone = _canDeleteForEveryone(msg, isAdmin: isAdmin);

    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: AppColors.cardSurface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 4, 24, 12),
                child: Text(
                  preview,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.small,
                ),
              ),
              const Divider(height: 1, color: AppColors.lightBorder),
              if (isMe && !msg.isDeleted)
                ListTile(
                  leading: const Icon(Icons.info_outline_rounded,
                      color: AppColors.primaryNavy),
                  title: const Text('Message info'),
                  subtitle: const Text('Delivered to and read by'),
                  onTap: () => Navigator.pop(ctx, 'info'),
                ),
              if (msg.hasAttachment) ...[
                ListTile(
                  leading: const Icon(Icons.open_in_new_rounded,
                      color: AppColors.primaryNavy),
                  title: const Text('Open with…'),
                  onTap: () => Navigator.pop(ctx, 'open'),
                ),
                if (!kIsWeb)
                  ListTile(
                    leading: const Icon(Icons.ios_share_rounded,
                        color: AppColors.primaryNavy),
                    title: const Text('Share or save'),
                    onTap: () => Navigator.pop(ctx, 'share'),
                  ),
              ],
              if (isMe && !msg.isDeleted)
                ListTile(
                  leading: const Icon(Icons.edit_outlined,
                      color: AppColors.primaryNavy),
                  title: Text(msg.hasAttachment
                      ? (msg.message.isEmpty ? 'Add caption' : 'Edit caption')
                      : 'Edit message'),
                  onTap: () => Navigator.pop(ctx, 'edit'),
                ),
              if (msg.hasAttachment)
                ListTile(
                  leading: const Icon(Icons.hide_image_outlined,
                      color: AppColors.error),
                  title: const Text('Remove attachment',
                      style: TextStyle(color: AppColors.error)),
                  subtitle: Text(forEveryone
                      ? 'For you, or for everyone'
                      : 'Only for you'),
                  onTap: () => Navigator.pop(ctx, 'remove_attachment'),
                ),
              ListTile(
                leading: const Icon(Icons.delete_outline_rounded,
                    color: AppColors.error),
                title: Text(
                  !isMe && isAdmin && forEveryone && !msg.isDeleted
                      ? 'Delete message (Admin)'
                      : 'Delete message',
                  style: const TextStyle(color: AppColors.error),
                ),
                onTap: () => Navigator.pop(ctx, 'delete'),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted) return;
    switch (action) {
      case 'info':
        _showMessageInfo(msg);
      case 'open':
        await AttachmentOpener(ref.read(chatRepositoryProvider))
            .open(context, msg, signedUrl: _getSignedUrl(msg));
      case 'share':
        await AttachmentOpener(ref.read(chatRepositoryProvider))
            .share(context, msg, signedUrl: _getSignedUrl(msg));
      case 'edit':
        await _editMessage(msg);
      case 'remove_attachment':
        await _removeAttachment(msg,
            forEveryoneAllowed: forEveryone, isMe: isMe);
      case 'delete':
        await _deleteMessage(msg,
            forEveryoneAllowed: forEveryone && !msg.isDeleted, isMe: isMe);
    }
  }

  void _showMessageInfo(ChatMessage msg) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.cardSurface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _MessageInfoSheet(message: msg),
    );
  }

  /// One dialog with the allowed choices. Returns 'me', 'everyone' or null.
  Future<String?> _askScope({
    required String title,
    required String body,
    required bool forEveryoneAllowed,
    required String meLabel,
    required String everyoneLabel,
  }) {
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actionsOverflowDirection: VerticalDirection.down,
        actionsOverflowButtonSpacing: 4,
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'me'),
            child:
                Text(meLabel, style: const TextStyle(color: AppColors.error)),
          ),
          if (forEveryoneAllowed)
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'everyone'),
              child: Text(everyoneLabel,
                  style: const TextStyle(color: AppColors.error)),
            ),
        ],
      ),
    );
  }

  Future<void> _removeAttachment(ChatMessage msg,
      {required bool forEveryoneAllowed, required bool isMe}) async {
    final sender = msg.senderName ?? 'this member';
    final scope = await _askScope(
      title: 'Remove attachment?',
      body: forEveryoneAllowed
          ? (isMe
              ? 'Remove the file only from your chat, or for everyone in the apartment. The text of the message stays.'
              : "As an admin you can remove $sender's file for everyone. The text of the message stays.")
          : 'The file will disappear from your chat only. Other members still see it.',
      forEveryoneAllowed: forEveryoneAllowed,
      meLabel: 'Remove for me',
      everyoneLabel: 'Remove for everyone',
    );
    if (scope == null || !mounted) return;
    final notifier = ref.read(chatMessagesProvider.notifier);
    try {
      if (scope == 'everyone') {
        await notifier.deleteAttachmentForEveryone(msg.id);
      } else {
        await notifier.deleteAttachmentForMe(msg.id);
      }
    } on AppException catch (e) {
      _showError(e.message);
    }
  }

  Future<void> _editMessage(ChatMessage msg) async {
    final controller = TextEditingController(text: msg.message);
    final text = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(msg.hasAttachment ? 'Edit caption' : 'Edit message'),
        content: TextField(
          controller: controller,
          autofocus: true,
          minLines: 1,
          maxLines: 6,
          maxLength: 5000,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(hintText: 'Message'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, controller.text),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (text == null || !mounted) return;
    // A file can stand on its own; a text message cannot be emptied.
    if (text.trim().isEmpty && !msg.hasAttachment) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('A message cannot be empty. Delete it instead.'),
      ));
      return;
    }
    if (text.trim() == msg.message) return;
    try {
      await ref.read(chatMessagesProvider.notifier).editMessage(msg.id, text);
    } on AppException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }

  Future<void> _deleteMessage(ChatMessage msg,
      {required bool forEveryoneAllowed, required bool isMe}) async {
    final sender = msg.senderName ?? 'this member';
    final scope = await _askScope(
      title: isMe || msg.isDeleted
          ? 'Delete message?'
          : "Delete $sender's message?",
      body: msg.isDeleted
          ? 'Remove this deleted-message note from your chat.'
          : forEveryoneAllowed
              ? (isMe
                  ? 'Delete it only from your chat, or for everyone in the apartment.'
                  : 'As an apartment admin you can remove this message for everyone. It will show "Message deleted by administrator".')
              : 'The message will disappear from your chat only. Other members still see it.',
      forEveryoneAllowed: forEveryoneAllowed,
      meLabel: 'Delete for me',
      everyoneLabel: 'Delete for everyone',
    );
    if (scope == null || !mounted) return;
    final notifier = ref.read(chatMessagesProvider.notifier);
    try {
      if (scope == 'everyone') {
        await notifier.deleteForEveryone(msg.id);
      } else {
        await notifier.deleteForMe(msg.id);
      }
    } on AppException catch (e) {
      _showError(e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final messagesAsync = ref.watch(chatMessagesProvider);
    final currentUser = ref.watch(currentUserProvider);
    final apartment = ref.watch(currentApartmentProvider);
    final isAdmin = ref.watch(isAdminProvider);
    final receipts = ref.watch(chatReceiptsProvider);
    final members = ref.watch(roommatesProvider).valueOrNull ?? const [];

    return Scaffold(
      backgroundColor: AppColors.creamBackground,
      appBar: AppBar(
        backgroundColor: AppColors.white,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Apartment Chat', style: AppTypography.sectionHeading),
            apartment.when(
              data: (apt) =>
                  Text(apt?.name ?? '', style: AppTypography.caption),
              loading: () => const SizedBox.shrink(),
              error: (_, __) => const SizedBox.shrink(),
            ),
          ],
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () => ref.read(chatMessagesProvider.notifier).refresh(),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: messagesAsync.when(
              loading: () => const ElliMateLoading(),
              error: (e, _) => ElliMateErrorState(
                message: 'Unable to load messages.',
                onRetry: () =>
                    ref.read(chatMessagesProvider.notifier).refresh(),
              ),
              data: (messages) {
                // Only follow the conversation when a new message arrives
                // at the bottom (not on edits or when loading older ones).
                final lastId = messages.isEmpty ? null : messages.last.id;
                if (lastId != _lastMessageId) {
                  _lastMessageId = lastId;
                  WidgetsBinding.instance
                      .addPostFrameCallback((_) => _scrollToBottom());
                }

                if (messages.isEmpty) {
                  return const ElliMateEmptyState(
                    icon: Icons.chat_bubble_outline_rounded,
                    title: 'No messages yet',
                    subtitle: 'Start the conversation!',
                  );
                }

                final notifier = ref.read(chatMessagesProvider.notifier);
                final showLoadOlder = notifier.hasMore;
                final offset = showLoadOlder ? 1 : 0;

                return ListView.builder(
                  controller: _scrollController,
                  padding: const EdgeInsets.all(16),
                  itemCount: messages.length + offset,
                  itemBuilder: (context, index) {
                    if (showLoadOlder && index == 0) {
                      return Center(
                        child: TextButton.icon(
                          onPressed: _loadOlder,
                          icon: const Icon(Icons.history_rounded, size: 18),
                          label: const Text('Load earlier messages'),
                        ),
                      );
                    }
                    final i = index - offset;
                    final msg = messages[i];
                    final isMe = msg.userId == currentUser?.id;
                    final prevMsg = i > 0 ? messages[i - 1] : null;
                    final showAvatar = prevMsg?.userId != msg.userId;

                    ReceiptState? receipt;
                    if (isMe && !msg.isPending && !msg.isDeleted) {
                      receipt = receiptStateOf(
                        msg.createdAt,
                        [
                          for (final m in members)
                            if (m.userId != msg.userId &&
                                m.canSee(msg.createdAt))
                              m.userId,
                        ],
                        receipts,
                      );
                    }

                    return _ChatBubble(
                      key: ValueKey(msg.id),
                      message: msg,
                      isMe: isMe,
                      showSenderInfo: showAvatar,
                      receipt: receipt,
                      signedUrlFuture: msg.hasAttachment && !msg.isVoiceNote
                          ? _getSignedUrl(msg)
                          : null,
                      onOpenAttachment: msg.hasAttachment && !msg.isVoiceNote
                          ? () =>
                              AttachmentOpener(ref.read(chatRepositoryProvider))
                                  .open(context, msg,
                                      signedUrl: _getSignedUrl(msg))
                          : null,
                      onOpen: msg.isPending && msg.sendStatus != SendStatus.failed
                          ? null
                          : () => _openMessageActions(
                                msg,
                                isMe: isMe,
                                isAdmin: isAdmin,
                              ),
                    );
                  },
                );
              },
            ),
          ),

          // Pending attachment preview
          if (_pendingAttachment != null)
            Container(
              color: AppColors.white,
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppColors.creamBackground,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: AppColors.lightBorder),
                ),
                child: Row(
                  children: [
                    if (_pendingAttachment!.type == 'image')
                      ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: Image.memory(
                          _pendingAttachment!.bytes,
                          width: 44,
                          height: 44,
                          fit: BoxFit.cover,
                        ),
                      )
                    else
                      Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          color: AppColors.lightCoral,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Icon(
                          _iconForType(_pendingAttachment!.type),
                          color: AppColors.primaryCoral,
                        ),
                      ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _pendingAttachment!.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTypography.smallMedium,
                          ),
                          Text(
                            _pendingAttachment!.formattedSize,
                            style: AppTypography.caption
                                .copyWith(color: AppColors.secondaryText),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded, size: 18),
                      tooltip: 'Remove attachment',
                      onPressed: () =>
                          setState(() => _pendingAttachment = null),
                    ),
                  ],
                ),
              ),
            ),

          // Message input
          Container(
            color: AppColors.white,
            padding: EdgeInsets.fromLTRB(
              12,
              8,
              16,
              8 + MediaQuery.of(context).padding.bottom,
            ),
            child: AnimatedBuilder(
              animation: Listenable.merge([_messageController, _voice]),
              builder: (context, _) {
                final voiceActive = _voice.phase != VoiceRecorderPhase.idle;
                final canSend = _messageController.text.trim().isNotEmpty ||
                    _pendingAttachment != null;
                return Row(
                  children: [
                    Expanded(
                      child: voiceActive
                          ? VoiceRecorderStrip(controller: _voice)
                          : Row(
                              children: [
                                IconButton(
                                  onPressed: _showAttachmentMenu,
                                  icon: const Icon(Icons.attach_file_rounded,
                                      color: AppColors.primaryNavy),
                                  tooltip: 'Attach file or media',
                                ),
                                Expanded(
                                  child: Container(
                                    padding:
                                        const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                                    decoration: BoxDecoration(
                                      color: AppColors.creamBackground,
                                      borderRadius: BorderRadius.circular(24),
                                      border: Border.all(color: AppColors.border),
                                    ),
                                    child: TextField(
                                      controller: _messageController,
                                      maxLines: 4,
                                      minLines: 1,
                                      textCapitalization: TextCapitalization.sentences,
                                      style: AppTypography.body,
                                      decoration: InputDecoration(
                                        hintText: 'Type a message...',
                                        hintStyle: AppTypography.body.copyWith(
                                          color: AppColors.secondaryText.withValues(alpha: 0.6),
                                        ),
                                        border: InputBorder.none,
                                        enabledBorder: InputBorder.none,
                                        focusedBorder: InputBorder.none,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                    ),
                    const SizedBox(width: 8),
                    // One gesture area for every state, so a press that
                    // starts recording keeps being tracked.
                    _ComposerButton(
                      mode: _voice.isPreview
                          ? _ComposerMode.sendVoice
                          : _voice.isRecording
                              ? (_voice.locked
                                  ? _ComposerMode.stopRecording
                                  : _ComposerMode.holding)
                              : (canSend
                                  ? _ComposerMode.sendText
                                  : _ComposerMode.mic),
                      onSendText: _sendMessage,
                      onSendVoice: _sendVoice,
                      onStop: _voice.stop,
                      onTapMic: () => _startVoice(hold: false),
                      onHoldStart: () => _startVoice(hold: true),
                      onHoldMove: (offset) {
                        if (!_voice.isRecording || _voice.locked) return;
                        if (offset.dy < -60) _voice.lock();
                        if (offset.dx < -110) _voice.cancel();
                      },
                      onHoldEnd: () {
                        if (_voice.isRecording && !_voice.locked) _voice.stop();
                      },
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

enum _ComposerMode { mic, holding, stopRecording, sendText, sendVoice }

/// The round button at the end of the message box: send, microphone
/// (tap = hands-free, hold = push-to-talk), stop, or send the recording.
class _ComposerButton extends StatelessWidget {
  const _ComposerButton({
    required this.mode,
    required this.onSendText,
    required this.onSendVoice,
    required this.onStop,
    required this.onTapMic,
    required this.onHoldStart,
    required this.onHoldMove,
    required this.onHoldEnd,
  });

  final _ComposerMode mode;
  final VoidCallback onSendText;
  final VoidCallback onSendVoice;
  final VoidCallback onStop;
  final VoidCallback onTapMic;
  final VoidCallback onHoldStart;
  final ValueChanged<Offset> onHoldMove;
  final VoidCallback onHoldEnd;

  @override
  Widget build(BuildContext context) {
    final (IconData icon, Color color, String label, double size) =
        switch (mode) {
      _ComposerMode.mic => (Icons.mic_rounded, AppColors.primaryCoral,
          'Record voice note (tap, or hold to talk)', 44),
      _ComposerMode.holding =>
        (Icons.mic_rounded, AppColors.error, 'Recording: release to stop', 56),
      _ComposerMode.stopRecording =>
        (Icons.stop_rounded, AppColors.error, 'Stop recording', 44),
      _ComposerMode.sendText =>
        (Icons.send_rounded, AppColors.primaryCoral, 'Send message', 44),
      _ComposerMode.sendVoice =>
        (Icons.send_rounded, AppColors.primaryCoral, 'Send voice note', 44),
    };
    final micLike =
        mode == _ComposerMode.mic || mode == _ComposerMode.holding;
    return Tooltip(
      message: label,
      child: Semantics(
        button: true,
        label: label,
        child: GestureDetector(
          onTap: switch (mode) {
            _ComposerMode.mic => onTapMic,
            _ComposerMode.stopRecording => onStop,
            _ComposerMode.sendText => onSendText,
            _ComposerMode.sendVoice => onSendVoice,
            _ComposerMode.holding => null,
          },
          onLongPressStart: micLike ? (_) => onHoldStart() : null,
          onLongPressMoveUpdate:
              micLike ? (d) => onHoldMove(d.offsetFromOrigin) : null,
          onLongPressEnd: micLike ? (_) => onHoldEnd() : null,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            width: size,
            height: size,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            child: Icon(icon, color: AppColors.white, size: 22),
          ),
        ),
      ),
    );
  }
}

IconData _iconForType(String type) {
  switch (type) {
    case 'image':
      return Icons.image_outlined;
    case 'video':
      return Icons.videocam_outlined;
    case 'audio':
      return Icons.audiotrack_outlined;
    case 'document':
      return Icons.description_outlined;
    default:
      return Icons.insert_drive_file_outlined;
  }
}

class _ChatBubble extends StatelessWidget {
  const _ChatBubble({
    super.key,
    required this.message,
    required this.isMe,
    required this.showSenderInfo,
    this.receipt,
    this.signedUrlFuture,
    this.onOpen,
    this.onOpenAttachment,
  });

  final ChatMessage message;
  final bool isMe;
  final bool showSenderInfo;

  /// Sent / delivered / read, for the sender's own messages.
  final ReceiptState? receipt;
  final Future<String>? signedUrlFuture;

  /// Opens the message options (or the retry choices of a failed send).
  final VoidCallback? onOpen;
  final VoidCallback? onOpenAttachment;

  Widget _status(Color metaColor) {
    final status = message.sendStatus;
    if (status == SendStatus.uploading) {
      return Semantics(
        label: 'Uploading',
        child: Icon(Icons.cloud_upload_outlined, size: 14, color: metaColor),
      );
    }
    if (status == SendStatus.sending) {
      return Semantics(
        label: 'Sending',
        child: Icon(Icons.schedule_rounded, size: 14, color: metaColor),
      );
    }
    if (status == SendStatus.failed) {
      return Semantics(
        label: 'Not sent',
        child:
            const Icon(Icons.error_rounded, size: 14, color: AppColors.white),
      );
    }
    switch (receipt) {
      case ReceiptState.read:
        return const Tooltip(
          message: 'Read',
          child:
              Icon(Icons.done_all_rounded, size: 16, color: Color(0xFF7FE3FF)),
        );
      case ReceiptState.delivered:
        return Tooltip(
          message: 'Delivered',
          child: Icon(Icons.done_all_rounded, size: 16, color: metaColor),
        );
      case ReceiptState.sent:
        return Tooltip(
          message: 'Sent',
          child: Icon(Icons.done_rounded, size: 16, color: metaColor),
        );
      case null:
        return const SizedBox.shrink();
    }
  }

  @override
  Widget build(BuildContext context) {
    final deleted = message.isDeleted;
    final failed = message.sendStatus == SendStatus.failed;
    final bubbleColor = deleted
        ? AppColors.lightBorder
        : failed
            ? AppColors.error.withValues(alpha: 0.85)
            : isMe
                ? AppColors.primaryCoral
                : AppColors.white;
    final textColor = deleted
        ? AppColors.secondaryText
        : isMe
            ? AppColors.white
            : AppColors.primaryNavy;
    final metaColor = isMe && !deleted
        ? AppColors.white.withValues(alpha: 0.7)
        : AppColors.secondaryText;
    final showRemovedNote = !deleted &&
        (message.attachmentRemoved || message.attachmentHiddenForMe);

    final bubble = Container(
      constraints: BoxConstraints(
        maxWidth: MediaQuery.of(context).size.width * 0.72,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: bubbleColor,
        borderRadius: BorderRadius.only(
          topLeft: const Radius.circular(16),
          topRight: const Radius.circular(16),
          bottomLeft: Radius.circular(isMe ? 16 : 4),
          bottomRight: Radius.circular(isMe ? 4 : 16),
        ),
        boxShadow: deleted
            ? null
            : [
                BoxShadow(
                  color: AppColors.primaryNavy.withValues(alpha: 0.05),
                  blurRadius: 8,
                  offset: const Offset(0, 2),
                ),
              ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (deleted)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.block_rounded,
                    size: 14, color: AppColors.secondaryText),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    message.isDeletedByAdmin
                        ? 'Message deleted by administrator'
                        : isMe
                            ? 'You deleted this message'
                            : 'This message was deleted',
                    style: AppTypography.body.copyWith(
                      color: textColor,
                      fontStyle: FontStyle.italic,
                    ),
                  ),
                ),
              ],
            )
          else ...[
            if (message.isVoiceNote && message.hasAttachment) ...[
              VoiceNoteBubble(message: message, isMine: isMe),
              if (message.message.isNotEmpty) const SizedBox(height: 8),
            ] else if (message.isPending && message.attachmentName != null) ...[
              _PendingFileChip(message: message),
              if (message.message.isNotEmpty) const SizedBox(height: 8),
            ] else if (message.hasAttachment && signedUrlFuture != null) ...[
              _AttachmentView(
                message: message,
                signedUrlFuture: signedUrlFuture!,
                isMe: isMe,
                onOpen: onOpenAttachment,
              ),
              if (message.message.isNotEmpty) const SizedBox(height: 8),
            ] else if (showRemovedNote) ...[
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.hide_image_outlined, size: 14, color: metaColor),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      message.attachmentHiddenForMe
                          ? 'You removed this attachment'
                          : message.attachmentRemovedByAdmin
                              ? 'Attachment removed by administrator'
                              : 'Attachment removed',
                      style: AppTypography.caption.copyWith(
                        color: metaColor,
                        fontStyle: FontStyle.italic,
                      ),
                    ),
                  ),
                ],
              ),
              if (message.message.isNotEmpty) const SizedBox(height: 6),
            ],
            if (message.message.isNotEmpty)
              Text(
                message.message,
                style: AppTypography.body.copyWith(color: textColor),
              ),
          ],
          const SizedBox(height: 2),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                failed
                    ? 'Not sent · Tap to retry'
                    : message.sendStatus == SendStatus.uploading
                        ? 'Uploading…'
                    : message.isEdited
                        ? 'Edited · ${DateTimeUtils.formatChatTime(message.createdAt)}'
                        : DateTimeUtils.formatChatTime(message.createdAt),
                style: AppTypography.caption
                    .copyWith(color: failed ? AppColors.white : metaColor),
              ),
              if (isMe && !deleted) ...[
                const SizedBox(width: 4),
                _status(metaColor),
              ],
            ],
          ),
        ],
      ),
    );

    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        mainAxisAlignment:
            isMe ? MainAxisAlignment.end : MainAxisAlignment.start,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (!isMe) ...[
            if (showSenderInfo)
              ElliMateAvatar(
                imageUrl: message.senderAvatarUrl,
                name: message.senderName ?? '?',
                radius: 16,
                userId: message.userId,
              )
            else
              const SizedBox(width: 32),
            const SizedBox(width: 8),
          ],
          Flexible(
            child: Column(
              crossAxisAlignment:
                  isMe ? CrossAxisAlignment.end : CrossAxisAlignment.start,
              children: [
                if (!isMe && showSenderInfo) ...[
                  Padding(
                    padding: const EdgeInsets.only(left: 4, bottom: 2),
                    child: Text(
                      message.senderName ?? 'Unknown',
                      style: AppTypography.caption.copyWith(
                        color: AppColors.primaryNavy,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
                if (onOpen == null)
                  bubble
                else
                  Semantics(
                    button: true,
                    hint: failed ? 'Retry sending' : 'Message options',
                    child: GestureDetector(
                      onTap: onOpen,
                      onLongPress: onOpen,
                      child: bubble,
                    ),
                  ),
              ],
            ),
          ),
          if (isMe) const SizedBox(width: 8),
        ],
      ),
    );
  }
}

/// A file that is still being uploaded (or failed to upload).
class _PendingFileChip extends StatelessWidget {
  const _PendingFileChip({required this.message});
  final ChatMessage message;

  @override
  Widget build(BuildContext context) {
    final failed = message.sendStatus == SendStatus.failed;
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.white.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (failed)
            const Icon(Icons.cloud_off_rounded,
                color: AppColors.white, size: 20)
          else
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                  strokeWidth: 2, color: AppColors.white),
            ),
          const SizedBox(width: 10),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  message.attachmentName ?? 'Attachment',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.smallMedium
                      .copyWith(color: AppColors.white),
                ),
                Text(
                  failed
                      ? 'Upload failed'
                      : 'Uploading · ${message.formattedAttachmentSize}',
                  style: AppTypography.caption.copyWith(
                    color: AppColors.white.withValues(alpha: 0.8),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Who received and read one of the user's messages. Members who turned
/// read receipts off never show as "Read".
class _MessageInfoSheet extends ConsumerWidget {
  const _MessageInfoSheet({required this.message});
  final ChatMessage message;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final receipts = ref.watch(chatReceiptsProvider);
    final members = ref.watch(roommatesProvider).valueOrNull ?? const [];
    final recipients = [
      for (final m in members)
        if (m.userId != message.userId && m.canSee(message.createdAt)) m,
    ];
    final t = message.createdAt;
    final read = [
      for (final m in recipients)
        if (receipts[m.userId]?.read(t) ?? false) m
    ];
    final delivered = [
      for (final m in recipients)
        if (!read.contains(m) && (receipts[m.userId]?.delivered(t) ?? false)) m
    ];
    final waiting = [
      for (final m in recipients)
        if (!read.contains(m) && !delivered.contains(m)) m
    ];

    Widget section(String title, IconData icon, Color color,
        List<ApartmentMember> list, DateTime? Function(String) time) {
      if (list.isEmpty) return const SizedBox.shrink();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
            child: Row(
              children: [
                Icon(icon, size: 18, color: color),
                const SizedBox(width: 6),
                Text(title, style: AppTypography.smallMedium),
              ],
            ),
          ),
          for (final m in list)
            ListTile(
              dense: true,
              leading: ElliMateAvatar(
                imageUrl: m.profile?.avatarUrl,
                name: m.profile?.name ?? '?',
                radius: 16,
                userId: m.userId,
              ),
              title: Text(m.profile?.name ?? 'Roommate'),
              trailing: time(m.userId) == null
                  ? null
                  : Text(
                      DateTimeUtils.formatChatTime(time(m.userId)!),
                      style: AppTypography.caption,
                    ),
            ),
        ],
      );
    }

    return SafeArea(
      child: ConstrainedBox(
        constraints:
            BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.7),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(vertical: 16),
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Text('Message info', style: AppTypography.sectionHeading),
            ),
            if (recipients.isEmpty)
              const Padding(
                padding: EdgeInsets.all(20),
                child: Text('No other members could see this message yet.'),
              ),
            section('Read by', Icons.done_all_rounded, AppColors.blue, read,
                (u) => receipts[u]?.readAt),
            section(
                'Delivered to',
                Icons.done_all_rounded,
                AppColors.secondaryText,
                delivered,
                (u) => receipts[u]?.deliveredAt),
            section('Not delivered yet', Icons.done_rounded,
                AppColors.secondaryText, waiting, (_) => null),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
              child: Text(
                'Members who turned off read receipts appear as delivered.',
                style: AppTypography.caption,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AttachmentView extends StatelessWidget {
  const _AttachmentView({
    required this.message,
    required this.signedUrlFuture,
    required this.isMe,
    this.onOpen,
  });

  final ChatMessage message;
  final Future<String> signedUrlFuture;
  final bool isMe;

  /// Opens the file with another app (PDF reader, player, …).
  final VoidCallback? onOpen;

  void _showImageDialog(BuildContext context, String url) {
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.black,
        insetPadding: const EdgeInsets.all(16),
        child: Stack(
          children: [
            InteractiveViewer(
              child: Center(
                child: CachedNetworkImage(
                  imageUrl: url,
                  fit: BoxFit.contain,
                  placeholder: (_, __) => const CircularProgressIndicator(
                      color: AppColors.primaryCoral),
                  errorWidget: (_, __, ___) => const Icon(
                      Icons.broken_image_outlined,
                      color: AppColors.white,
                      size: 48),
                ),
              ),
            ),
            Positioned(
              top: 8,
              right: 8,
              child: Row(
                children: [
                  if (onOpen != null)
                    IconButton(
                      icon: const Icon(Icons.open_in_new_rounded,
                          color: AppColors.white),
                      tooltip: 'Open with…',
                      onPressed: onOpen,
                    ),
                  IconButton(
                    icon:
                        const Icon(Icons.close_rounded, color: AppColors.white),
                    tooltip: 'Close',
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final type = message.effectiveAttachmentType;
    final fg = isMe ? AppColors.white : AppColors.primaryNavy;
    final cardBg = isMe
        ? AppColors.white.withValues(alpha: 0.16)
        : AppColors.creamBackground;

    return FutureBuilder<String>(
      future: signedUrlFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: cardBg,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2, color: fg),
                ),
                const SizedBox(width: 8),
                Text('Loading attachment...',
                    style: AppTypography.caption.copyWith(color: fg)),
              ],
            ),
          );
        }

        final url = snapshot.data;
        if (snapshot.hasError || url == null || url.isEmpty) {
          return Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: cardBg,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.error_outline, size: 16, color: fg),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    'Attachment unavailable',
                    style: AppTypography.caption.copyWith(color: fg),
                  ),
                ),
              ],
            ),
          );
        }

        if (type == 'image') {
          return GestureDetector(
            onTap: () => _showImageDialog(context, url),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: ConstrainedBox(
                // Tiny images (icons, stickers) still get a tappable preview.
                constraints: const BoxConstraints(
                  minWidth: 140,
                  minHeight: 100,
                  maxWidth: 240,
                  maxHeight: 220,
                ),
                child: CachedNetworkImage(
                  imageUrl: url,
                  fit: BoxFit.cover,
                  placeholder: (_, __) => Container(
                    height: 120,
                    color: cardBg,
                    child: const Center(
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: AppColors.primaryCoral),
                    ),
                  ),
                  errorWidget: (_, __, ___) => Container(
                    padding: const EdgeInsets.all(12),
                    color: cardBg,
                    child: Icon(Icons.broken_image_outlined, color: fg),
                  ),
                ),
              ),
            ),
          );
        }

        final name = message.attachmentName ?? 'Attachment';
        final size = message.formattedAttachmentSize;
        final subtitle = [
          type.toUpperCase(),
          if (size.isNotEmpty) size,
          'Tap to open',
        ].join(' · ');

        return InkWell(
          onTap: onOpen,
          borderRadius: BorderRadius.circular(10),
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: cardBg,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(_iconForType(type), color: fg, size: 22),
                const SizedBox(width: 10),
                Flexible(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTypography.smallMedium.copyWith(color: fg),
                      ),
                      Text(
                        subtitle,
                        style: AppTypography.caption.copyWith(
                          color: fg.withValues(alpha: 0.78),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Icon(Icons.open_in_new_rounded, color: fg, size: 18),
              ],
            ),
          ),
        );
      },
    );
  }
}
