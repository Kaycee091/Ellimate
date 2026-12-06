import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:livekit_client/livekit_client.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc show Helper;
import 'package:permission_handler/permission_handler.dart';

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/services/device_permission.dart';
import '../../../core/services/meeting_start_alert.dart';
import '../../../core/services/notification_service.dart';
import '../../../core/services/providers.dart';
import '../../../core/services/meeting_volume.dart';
import '../../../features/auth/domain/auth_providers.dart';
import '../../../shared/models/apartment.dart';
import '../../../shared/models/notification_preference.dart';
import '../../../shared/models/meeting.dart';
import '../../../shared/widgets/ellimate_avatar.dart';
import '../../chat/voice/voice_note_player.dart';
import '../../chat/voice/voice_recorder.dart';
import '../../roommates/presentation/roommates_screen.dart';
import '../data/meetings_repository.dart';
import 'meetings_screen.dart';
import '../call/ongoing_call_service.dart';

enum _Phase { connecting, connected, reconnecting, failed, ended }

/// How every meeting room is set up.
/// * Audio: echo cancellation, noise suppression and automatic gain on;
///   Opus DTX (silence costs no data) and RED (redundant audio, survives
///   packet loss).
/// * Video: simulcast (three qualities, each viewer gets what its network
///   and tile size allow), adaptive stream (no video for hidden or tiny
///   tiles) and dynacast (layers nobody watches are paused). Under pressure
///   video quality drops first; audio has priority.
const meetingRoomOptions = RoomOptions(
  adaptiveStream: true,
  dynacast: true,
  defaultCameraCaptureOptions: CameraCaptureOptions(
    cameraPosition: CameraPosition.front,
    params: VideoParametersPresets.h540_169,
  ),
  defaultAudioCaptureOptions: AudioCaptureOptions(
    noiseSuppression: true,
    echoCancellation: true,
    autoGainControl: true,
  ),
  defaultAudioPublishOptions: AudioPublishOptions(dtx: true, red: true),
  defaultVideoPublishOptions: VideoPublishOptions(simulcast: true),
);

/// Whether to warn the user that their connection is struggling.
bool weakConnection(ConnectionQuality q) =>
    q == ConnectionQuality.poor || q == ConnectionQuality.lost;

/// A live meeting. The room token comes from the meeting-token Edge
/// Function, which checks that this member may join; nothing is recorded.
class MeetingRoomScreen extends ConsumerStatefulWidget {
  const MeetingRoomScreen({super.key, required this.meetingId});
  final String meetingId;

  @override
  ConsumerState<MeetingRoomScreen> createState() => _MeetingRoomScreenState();
}

enum _AudioRoute { speaker, earpiece, bluetooth }

class _MeetingRoomScreenState extends ConsumerState<MeetingRoomScreen>
    with WidgetsBindingObserver {
  late final MeetingsRepository _repo = ref.read(meetingsRepositoryProvider);

  /// Roommates' voices at the chosen playback volume (100–200 %).
  final RemoteGainController _gain = RemoteGainController(apply: applyRemoteTrackGain);
  Room? _room;
  EventsListener<RoomEvent>? _events;
  MeetingConnection? _conn;
  _Phase _phase = _Phase.connecting;
  String? _error;
  String _endedReason = 'You left the meeting.';
  bool _leaving = false;
  bool _micAllowed = false;
  bool _speakerOn = false;
  bool _frontCamera = true;
  bool _busyControl = false;
  _AudioRoute _route = _AudioRoute.earpiece;

  /// This phone's link to the call, as LiveKit measures it.
  ConnectionQuality _quality = ConnectionQuality.unknown;

  /// The camera is switched off while the app is in the background (Android
  /// does not allow it there) and back on when the user returns.
  bool _cameraPausedInBackground = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => _connect());
    // Playback volume of roommates' voices, applied live (fades in).
    _gain.setTarget(meetingGain(ref.read(meetingVolumeProvider)));
    ref.listenManual<int>(meetingVolumeProvider, (_, v) {
      _gain.setTarget(meetingGain(v));
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    // Leaving the page by any route leaves the call.
    _teardown(recordLeave: _phase != _Phase.ended);
    _gain.dispose();
    super.dispose();
  }

  /// Minimising or locking the phone keeps the call (audio continues via
  /// the ongoing-call service); only the camera pauses.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final lp = _room?.localParticipant;
    if (lp == null) return;
    if (state == AppLifecycleState.paused && lp.isCameraEnabled()) {
      _cameraPausedInBackground = true;
      lp.setCameraEnabled(false).catchError((_) => null);
    } else if (state == AppLifecycleState.resumed && _cameraPausedInBackground) {
      _cameraPausedInBackground = false;
      _setCamera(true);
    }
  }

  /// Ongoing-call notification (Android): keeps the call running in the
  /// background; its "Leave" button leaves the meeting.
  void _startOngoing() {
    final conn = _conn;
    if (conn == null) return;
    OngoingCallService.start(
      title: conn.title,
      micActive: _micAllowed,
      onLeave: () {
        if (mounted && (_phase == _Phase.connected || _phase == _Phase.reconnecting)) {
          _leave();
        }
      },
    );
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text), duration: const Duration(seconds: 2)));
  }

  Future<void> _connect() async {
    setState(() {
      _phase = _Phase.connecting;
      _error = null;
    });
    // Voice notes and calls should not talk over each other.
    unawaited(ref.read(voiceNotePlayerProvider).pause());

    // Faster join: the server checks access and issues the room token while
    // the user answers the microphone question (both take a moment).
    final joining = _repo
        .join(widget.meetingId)
        .then<Object>((c) => c, onError: (Object e) => e);

    _micAllowed = await ensureMicrophonePermission(
      context,
      purpose: 'take part in meetings',
      withoutIt: 'You can still join and listen.',
    );
    if (!mounted) {
      // Left during the question: do not stay listed as attending.
      unawaited(joining.then((r) {
        if (r is MeetingConnection) _repo.leave(widget.meetingId);
      }));
      return;
    }

    try {
      final joined = await joining;
      if (joined is! MeetingConnection) throw joined;
      final conn = joined;
      if (!mounted) return;
      _conn = conn;
      final room = Room(roomOptions: meetingRoomOptions);
      _room = room;
      _listen(room);
      // The microphone is published as part of connecting, not after it.
      await room.connect(
        conn.url,
        conn.token,
        fastConnectOptions: _micAllowed
            ? FastConnectOptions(
                microphone: const TrackOption(enabled: true))
            : null,
      );
      if (!mounted) return;

      if (_micAllowed &&
          !(room.localParticipant?.isMicrophoneEnabled() ?? true)) {
        await room.localParticipant?.setMicrophoneEnabled(true);
      }
      _speakerOn = conn.kind == MeetingKind.video;
      _route = _speakerOn ? _AudioRoute.speaker : _AudioRoute.earpiece;
      await room.setSpeakerOn(_speakerOn);
      _attachRemoteAudio(room);
      setState(() => _phase = _Phase.connected);
      // Joined: stop this meeting's "Meeting started" ring and alert.
      unawaited(NotificationService.silenceMeetingStart(widget.meetingId,
          notificationIds: [
            for (final n in ref.read(notificationsStreamProvider).valueOrNull ??
                const <AppNotification>[])
              if (n.data?['meeting_id'] == widget.meetingId &&
                  n.data?['event'] == meetingStartedEvent)
                n.id,
          ]));
      _startOngoing();

      if (conn.kind == MeetingKind.video) await _setCamera(true);
    } on AppException catch (e) {
      await _teardown(recordLeave: false);
      if (mounted) {
        setState(() {
          _phase = _Phase.failed;
          _error = e.message;
        });
      }
    } catch (e) {
      await _teardown(recordLeave: true);
      if (mounted) {
        setState(() {
          _phase = _Phase.failed;
          _error = 'Could not connect to the meeting. Check your connection and try again.';
        });
      }
    }
  }

  void _listen(Room room) {
    final l = room.createListener();
    _events = l;
    l
      ..on<RoomReconnectingEvent>((_) {
        if (mounted) setState(() => _phase = _Phase.reconnecting);
      })
      ..on<RoomReconnectedEvent>((_) {
        if (mounted) setState(() => _phase = _Phase.connected);
        _toast('Reconnected');
      })
      ..on<RoomDisconnectedEvent>((e) {
        if (_leaving || !mounted) return;
        final ended = e.reason == DisconnectReason.roomDeleted;
        setState(() {
          _phase = _Phase.ended;
          _endedReason = ended
              ? 'The meeting was ended for everyone.'
              : 'You were disconnected from the meeting.';
        });
        unawaited(OngoingCallService.stop());
        if (!ended) unawaited(_repo.leave(widget.meetingId));
      })
      ..on<ParticipantConnectionQualityUpdatedEvent>((e) {
        if (e.participant is! LocalParticipant || !mounted) return;
        setState(() => _quality = e.connectionQuality);
      })
      ..on<TrackSubscribedEvent>((e) {
        final t = e.track;
        if (t is RemoteAudioTrack) _gain.attach(remoteTrackKey(t), t);
      })
      ..on<TrackUnsubscribedEvent>((e) {
        final t = e.track;
        if (t is RemoteAudioTrack) _gain.detach(remoteTrackKey(t));
      })
      ..on<ParticipantConnectedEvent>((e) => _toast('${_nameOf(e.participant)} joined'))
      ..on<ParticipantDisconnectedEvent>((e) => _toast('${_nameOf(e.participant)} left'))
      ..on<RoomEvent>((_) {
        if (mounted) setState(() {});
      });
  }

  Future<void> _teardown({required bool recordLeave}) async {
    _leaving = true;
    unawaited(OngoingCallService.stop());
    final room = _room;
    _room = null;
    _gain.detachAll();
    await _events?.dispose();
    _events = null;
    if (room != null) {
      try {
        await room.disconnect();
      } catch (_) {}
      try {
        await room.dispose();
      } catch (_) {}
    }
    if (recordLeave && _conn != null) unawaited(_repo.leave(widget.meetingId));
  }

  Future<void> _leave() async {
    await _teardown(recordLeave: true);
    if (!mounted) return;
    setState(() => _phase = _Phase.ended);
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/meetings');
    }
  }

  Future<void> _endForEveryone() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('End for everyone?'),
        content: const Text('Everyone in the call is disconnected.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep going')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('End meeting', style: TextStyle(color: AppColors.error)),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await _repo.endForEveryone(widget.meetingId);
      ref.invalidate(meetingsProvider);
      await _teardown(recordLeave: false);
      if (mounted) {
        setState(() {
          _phase = _Phase.ended;
          _endedReason = 'You ended the meeting for everyone.';
        });
      }
    } on AppException catch (e) {
      _toast(e.message);
    }
  }

  Future<void> _toggleMic() async {
    final lp = _room?.localParticipant;
    if (lp == null || _busyControl) return;
    if (!_micAllowed) {
      _micAllowed = await ensureMicrophonePermission(context,
          purpose: 'take part in meetings', withoutIt: 'You can still listen.');
      if (!_micAllowed) return;
      _startOngoing(); // now talking: switch the service to microphone use
    }
    _busyControl = true;
    try {
      await lp.setMicrophoneEnabled(!lp.isMicrophoneEnabled());
    } catch (_) {
      _toast('Could not change the microphone.');
    } finally {
      _busyControl = false;
      if (mounted) setState(() {});
    }
  }

  /// The camera is asked for only in video meetings, when it is turned on.
  Future<void> _setCamera(bool on) async {
    final lp = _room?.localParticipant;
    if (lp == null || _busyControl) return;
    if (on) {
      final allowed = await ensureDevicePermission(
        context,
        permission: Permission.camera,
        name: 'camera',
        icon: Icons.videocam_outlined,
        purpose: 'show yourself in video meetings',
        withoutIt: 'You can still take part with your voice.',
      );
      if (!allowed) return;
    }
    _busyControl = true;
    try {
      await lp.setCameraEnabled(on,
          cameraCaptureOptions: CameraCaptureOptions(
            cameraPosition: _frontCamera ? CameraPosition.front : CameraPosition.back,
            params: VideoParametersPresets.h540_169,
          ));
    } catch (_) {
      _toast('Could not turn the camera ${on ? 'on' : 'off'}.');
    } finally {
      _busyControl = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _flipCamera() async {
    final track = _room?.localParticipant?.videoTrackPublications.firstOrNull?.track;
    if (track == null || _busyControl) return;
    _busyControl = true;
    try {
      _frontCamera = !_frontCamera;
      await track.setCameraPosition(_frontCamera ? CameraPosition.front : CameraPosition.back);
    } catch (_) {
      _frontCamera = !_frontCamera;
      _toast('Could not switch camera.');
    } finally {
      _busyControl = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _setRoute(_AudioRoute route) async {
    final room = _room;
    if (room == null) return;
    if (route == _AudioRoute.bluetooth) {
      // Android 12+ needs "Nearby devices" to route calls to a headset.
      final ok = await ensureDevicePermission(
        context,
        permission: Permission.bluetoothConnect,
        name: 'nearby devices permission',
        icon: Icons.bluetooth_audio_rounded,
        purpose: 'use a Bluetooth headset in meetings',
        withoutIt: 'Calls still work through the speaker or earpiece.',
      );
      if (!ok) return;
    }
    try {
      // Connected headsets (wired or Bluetooth) take priority automatically
      // unless the speaker is forced.
      await room.setSpeakerOn(route == _AudioRoute.speaker);
      setState(() {
        _route = route;
        _speakerOn = route == _AudioRoute.speaker;
      });
      if (route == _AudioRoute.bluetooth) {
        _toast('A connected Bluetooth headset is used for the call.');
      }
    } catch (_) {
      _toast('Could not change the audio output.');
    }
  }

  /// Adds every received voice already in [room] to the volume control.
  void _attachRemoteAudio(Room room) {
    for (final p in room.remoteParticipants.values) {
      for (final pub in p.audioTrackPublications) {
        final t = pub.track;
        if (t != null) _gain.attach(remoteTrackKey(t), t);
      }
    }
  }

  void _chooseVolume() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => const SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: MeetingVolumeControl(),
        ),
      ),
    );
  }

  void _chooseAudio() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (r, icon, label) in [
              (_AudioRoute.speaker, Icons.volume_up_rounded, 'Speaker'),
              (_AudioRoute.earpiece, Icons.phone_in_talk_rounded, 'Phone earpiece'),
              if (OngoingCallService.isSupported)
                (_AudioRoute.bluetooth, Icons.bluetooth_audio_rounded, 'Bluetooth headset'),
            ])
              ListTile(
                leading: Icon(icon),
                title: Text(label),
                trailing: _route == r ? const Icon(Icons.check_rounded) : null,
                onTap: () {
                  Navigator.pop(ctx);
                  _setRoute(r);
                },
              ),
            if (!kIsWeb) ...[
              const Divider(height: 24),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 20),
                child: MeetingVolumeControl(),
              ),
            ],
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Map<String, UserProfileSummary> _profiles = const {};

  String _nameOf(Participant p) {
    final profile = _profiles[p.identity];
    if (profile != null) return profile.name;
    return p.name.isNotEmpty ? p.name : 'Roommate';
  }

  void _showParticipants(List<Participant> people) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text('In the call (${people.length})', style: AppTypography.sectionHeading),
            ),
            for (final p in people)
              ListTile(
                leading: ElliMateAvatar(
                  imageUrl: _profiles[p.identity]?.avatarUrl,
                  name: _nameOf(p),
                  radius: 18,
                ),
                title: Text(p is LocalParticipant ? '${_nameOf(p)} (you)' : _nameOf(p)),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (p.isCameraEnabled()) const Icon(Icons.videocam_rounded, size: 20),
                    const SizedBox(width: 6),
                    Icon(
                      p.isMicrophoneEnabled() ? Icons.mic_rounded : Icons.mic_off_rounded,
                      size: 20,
                      color: p.isMicrophoneEnabled() ? null : AppColors.error,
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
    _profiles = memberProfiles(ref.watch(roommatesProvider).valueOrNull ?? const []);
    final me = ref.watch(currentUserIdProvider);
    final isAdmin = ref.watch(isAdminProvider);
    final meeting = ref.watch(meetingProvider(widget.meetingId)).valueOrNull;

    // The meeting was ended (by the host, an admin or the server).
    ref.listen(meetingProvider(widget.meetingId), (_, next) {
      final m = next.valueOrNull;
      if (m != null && m.isOver && _phase != _Phase.ended && _phase != _Phase.failed) {
        _teardown(recordLeave: false);
        setState(() {
          _phase = _Phase.ended;
          _endedReason = m.status == MeetingStatus.cancelled
              ? 'The meeting was cancelled.'
              : 'The meeting was ended for everyone.';
        });
      }
    });

    final title = _conn?.title ?? meeting?.title ?? 'Meeting';
    final isVideo = (_conn?.kind ?? meeting?.kind) == MeetingKind.video;
    final canEnd = (_conn?.isHost ?? false) || (meeting?.canManage(me, isAdmin: isAdmin) ?? false);
    final room = _room;
    final people = <Participant>[
      if (room?.localParticipant != null) room!.localParticipant!,
      ...?room?.remoteParticipants.values,
    ];

    return PopScope(
      canPop: _phase == _Phase.ended || _phase == _Phase.failed,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _leave();
      },
      child: Scaffold(
        backgroundColor: const Color(0xFF14161F),
        appBar: AppBar(
          backgroundColor: const Color(0xFF14161F),
          foregroundColor: Colors.white,
          leading: IconButton(
            icon: const Icon(Icons.arrow_back_ios_rounded),
            tooltip: 'Leave',
            onPressed: _phase == _Phase.connected || _phase == _Phase.reconnecting
                ? _leave
                : () => context.canPop() ? context.pop() : context.go('/meetings'),
          ),
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title,
                  style: AppTypography.bodySemiBold.copyWith(color: Colors.white),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis),
              Text(
                switch (_phase) {
                  _Phase.connecting => 'Connecting…',
                  _Phase.reconnecting => 'Reconnecting…',
                  _Phase.connected when weakConnection(_quality) =>
                    'Weak connection · video may pause, audio stays on',
                  _Phase.connected =>
                    '${isVideo ? 'Video' : 'Voice'} · ${people.length} in the call',
                  _Phase.failed => 'Not connected',
                  _Phase.ended => 'Meeting left',
                },
                style: AppTypography.caption.copyWith(
                  color: _phase == _Phase.reconnecting ||
                          (_phase == _Phase.connected && weakConnection(_quality))
                      ? Colors.amberAccent
                      : Colors.white70,
                ),
              ),
            ],
          ),
          actions: [
            if (_phase == _Phase.connected || _phase == _Phase.reconnecting)
              IconButton(
                tooltip: 'Participants',
                icon: Badge.count(
                  count: people.length,
                  child: const Icon(Icons.people_alt_outlined),
                ),
                onPressed: () => _showParticipants(people),
              ),
          ],
        ),
        body: SafeArea(child: _body(people, isVideo, canEnd)),
      ),
    );
  }

  Widget _body(List<Participant> people, bool isVideo, bool canEnd) {
    switch (_phase) {
      case _Phase.connecting:
        return const Center(child: CircularProgressIndicator(color: Colors.white));
      case _Phase.failed:
      case _Phase.ended:
        final failed = _phase == _Phase.failed;
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(failed ? Icons.wifi_off_rounded : Icons.call_end_rounded,
                    color: Colors.white70, size: 48),
                const SizedBox(height: 16),
                Text(failed ? (_error ?? 'Could not join.') : _endedReason,
                    textAlign: TextAlign.center,
                    style: AppTypography.body.copyWith(color: Colors.white)),
                const SizedBox(height: 24),
                if (failed)
                  FilledButton(onPressed: _connect, child: const Text('Try again')),
                TextButton(
                  onPressed: () => context.canPop() ? context.pop() : context.go('/meetings'),
                  child: const Text('Back to meetings', style: TextStyle(color: Colors.white70)),
                ),
              ],
            ),
          ),
        );
      case _Phase.connected:
      case _Phase.reconnecting:
        final lp = _room?.localParticipant;
        final micOn = lp?.isMicrophoneEnabled() ?? false;
        final camOn = lp?.isCameraEnabled() ?? false;
        return Column(
          children: [
            if (_phase == _Phase.reconnecting)
              Container(
                width: double.infinity,
                color: Colors.amber.shade800,
                padding: const EdgeInsets.all(8),
                child: const Text('Connection lost. Reconnecting…',
                    textAlign: TextAlign.center, style: TextStyle(color: Colors.white)),
              ),
            if (!_micAllowed)
              Container(
                width: double.infinity,
                color: Colors.white10,
                padding: const EdgeInsets.all(8),
                child: const Text('Microphone is off. You can listen; tap the mic to talk.',
                    textAlign: TextAlign.center, style: TextStyle(color: Colors.white70)),
              ),
            Expanded(child: _grid(people, isVideo)),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
              child: Wrap(
                alignment: WrapAlignment.center,
                spacing: 14,
                runSpacing: 10,
                children: [
                  _Control(
                    icon: micOn ? Icons.mic_rounded : Icons.mic_off_rounded,
                    label: micOn ? 'Mute' : 'Unmute',
                    active: micOn,
                    onTap: _toggleMic,
                  ),
                  if (isVideo)
                    _Control(
                      icon: camOn ? Icons.videocam_rounded : Icons.videocam_off_rounded,
                      label: camOn ? 'Camera off' : 'Camera on',
                      active: camOn,
                      onTap: () => _setCamera(!camOn),
                    ),
                  if (isVideo && camOn)
                    _Control(
                      icon: Icons.cameraswitch_rounded,
                      label: _frontCamera ? 'Rear camera' : 'Front camera',
                      active: true,
                      onTap: _flipCamera,
                    ),
                  _Control(
                    icon: switch (_route) {
                      _AudioRoute.speaker => Icons.volume_up_rounded,
                      _AudioRoute.earpiece => Icons.phone_in_talk_rounded,
                      _AudioRoute.bluetooth => Icons.bluetooth_audio_rounded,
                    },
                    label: switch (_route) {
                      _AudioRoute.speaker => 'Speaker',
                      _AudioRoute.earpiece => 'Earpiece',
                      _AudioRoute.bluetooth => 'Bluetooth',
                    },
                    active: _route != _AudioRoute.earpiece,
                    onTap: _chooseAudio,
                  ),
                  if (!kIsWeb)
                    _Control(
                      key: const ValueKey('meeting-volume-button'),
                      icon: Icons.graphic_eq_rounded,
                      label: 'Volume ${ref.watch(meetingVolumeProvider)}%',
                      active: ref.watch(meetingVolumeProvider) > 100,
                      onTap: _chooseVolume,
                    ),
                  _Control(
                    icon: Icons.call_end_rounded,
                    label: 'Leave',
                    danger: true,
                    onTap: _leave,
                  ),
                  if (canEnd)
                    _Control(
                      icon: Icons.stop_circle_outlined,
                      label: 'End for all',
                      danger: true,
                      onTap: _endForEveryone,
                    ),
                ],
              ),
            ),
          ],
        );
    }
  }

  Widget _grid(List<Participant> people, bool isVideo) {
    if (people.length <= 1) {
      return Column(
        children: [
          Expanded(child: _tile(people.first, isVideo)),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text('Waiting for others to join…',
                style: AppTypography.small.copyWith(color: Colors.white70)),
          ),
        ],
      );
    }
    final columns = people.length <= 2 ? 1 : 2;
    return LayoutBuilder(builder: (context, c) {
      final rows = (people.length / columns).ceil();
      final height = (c.maxHeight - 8 * (rows + 1)) / rows;
      final width = (c.maxWidth - 8 * (columns + 1)) / columns;
      final ratio = (width / height.clamp(120.0, double.infinity)).clamp(0.5, 2.0);
      return GridView.count(
        padding: const EdgeInsets.all(8),
        crossAxisCount: columns,
        mainAxisSpacing: 8,
        crossAxisSpacing: 8,
        childAspectRatio: ratio,
        children: [for (final p in people) _tile(p, isVideo)],
      );
    });
  }

  Widget _tile(Participant p, bool isVideo) {
    final video = isVideo
        ? p.videoTrackPublications
            .where((t) => !t.muted && t.track != null && !t.isScreenShare)
            .map((t) => t.track)
            .whereType<VideoTrack>()
            .firstOrNull
        : null;
    final name = p is LocalParticipant ? 'You' : _nameOf(p);
    return ListenableBuilder(
      listenable: p,
      builder: (context, _) => AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        decoration: BoxDecoration(
          color: const Color(0xFF232634),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: p.isSpeaking ? AppColors.success : Colors.transparent,
            width: 2.5,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (video != null)
              VideoTrackRenderer(video, fit: VideoViewFit.cover)
            else
              Center(
                child: ElliMateAvatar(
                  imageUrl: _profiles[p.identity]?.avatarUrl,
                  name: _nameOf(p),
                  radius: 40,
                ),
              ),
            Positioned(
              left: 8,
              bottom: 8,
              right: 8,
              child: Row(
                children: [
                  Flexible(
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: Colors.black54,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (!p.isMicrophoneEnabled())
                            const Padding(
                              padding: EdgeInsets.only(right: 4),
                              child: Icon(Icons.mic_off_rounded, size: 14, color: Colors.redAccent),
                            ),
                          Flexible(
                            child: Text(name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: Colors.white, fontSize: 12)),
                          ),
                        ],
                      ),
                    ),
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

class _Control extends StatelessWidget {
  const _Control({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.active = false,
    this.danger = false,
  });
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool active;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final bg = danger
        ? AppColors.error
        : active
            ? Colors.white
            : Colors.white24;
    final fg = danger ? Colors.white : (active ? const Color(0xFF14161F) : Colors.white);
    return Semantics(
      button: true,
      label: label,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Material(
            color: bg,
            shape: const CircleBorder(),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Icon(icon, color: fg, size: 26),
              ),
            ),
          ),
          const SizedBox(height: 4),
          ExcludeSemantics(
            child: Text(label, style: const TextStyle(color: Colors.white70, fontSize: 11)),
          ),
        ],
      ),
    );
  }
}

/// Identifies one received audio track. A track re-created after a
/// reconnect has a new id, so it gets the gain again.
String remoteTrackKey(RemoteAudioTrack t) =>
    t.mediaStreamTrack.id ?? t.sid ?? identityHashCode(t).toString();

/// Sets the playback gain of one received track (absolute; 1 = unchanged).
/// WebRTC's receive-side gain: the remote voice's samples are scaled
/// before playback; the microphone and the phone volume are untouched. Not
/// available in browsers, where volume cannot go above 100 %.
Future<void> applyRemoteTrackGain(Object track, double gain) async {
  if (kIsWeb || track is! RemoteAudioTrack) return;
  try {
    await rtc.Helper.setVolume(gain, track.mediaStreamTrack);
  } catch (_) {
    // Keep the current level if this phone refuses.
  }
}

/// The playback volume of roommates' voices: a 100–200 % slider with the
/// percentage, and a one-tap reset to 100 %.
class MeetingVolumeControl extends ConsumerWidget {
  const MeetingVolumeControl({super.key, this.dark = false});

  /// White text, for the dark meeting screen.
  final bool dark;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final percent = ref.watch(meetingVolumeProvider);
    final notifier = ref.read(meetingVolumeProvider.notifier);
    final fg = dark ? Colors.white : AppColors.primaryNavy;
    final muted = dark ? Colors.white70 : AppColors.secondaryText;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(percent > 100 ? Icons.volume_up_rounded : Icons.volume_down_rounded,
                color: fg, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Text("Roommates' voices",
                  style: AppTypography.bodySemiBold.copyWith(color: fg)),
            ),
            Text('$percent%',
                key: const ValueKey('meeting-volume-percent'),
                style: AppTypography.sectionHeading.copyWith(color: fg)),
          ],
        ),
        Slider(
          key: const ValueKey('meeting-volume-slider'),
          value: percent.toDouble(),
          min: meetingVolumeMin.toDouble(),
          max: meetingVolumeMax.toDouble(),
          divisions: (meetingVolumeMax - meetingVolumeMin) ~/ meetingVolumeStep,
          label: '$percent%',
          semanticFormatterCallback: (v) => '${v.round()} percent',
          onChanged: (v) => notifier.set(v),
        ),
        Row(
          children: [
            Expanded(
              child: Text(
                percent == 100
                    ? 'Normal volume.'
                    : '+${meetingGainDb(percent).toStringAsFixed(1)} dB on this phone only. '
                        'Very loud voices may sound distorted.',
                style: AppTypography.caption.copyWith(color: muted),
              ),
            ),
            TextButton(
              key: const ValueKey('meeting-volume-reset'),
              onPressed: percent == 100 ? null : notifier.reset,
              child: const Text('Reset to 100%'),
            ),
          ],
        ),
      ],
    );
  }
}
