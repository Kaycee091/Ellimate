import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/services/providers.dart';
import '../../../features/auth/domain/auth_providers.dart';
import '../../../shared/models/meeting.dart';
import '../../../shared/widgets/back_navigation.dart';
import '../../../shared/widgets/digital_time_picker.dart';
import '../../../shared/widgets/ellimate_button.dart';
import '../../../shared/widgets/ellimate_text_field.dart';
import '../../roommates/presentation/roommates_screen.dart';
import 'meetings_screen.dart';

/// New meeting (instant or scheduled) or editing a scheduled one.
class MeetingFormScreen extends ConsumerStatefulWidget {
  const MeetingFormScreen({super.key, this.instant = false, this.existing});
  final bool instant;
  final Meeting? existing;

  @override
  ConsumerState<MeetingFormScreen> createState() => _MeetingFormScreenState();
}

class _MeetingFormScreenState extends ConsumerState<MeetingFormScreen> {
  final _formKey = GlobalKey<FormState>();
  late final _title = TextEditingController(text: widget.existing?.title);
  late final _description =
      TextEditingController(text: widget.existing?.description);
  late MeetingKind _kind = widget.existing?.kind ?? MeetingKind.voice;
  late MeetingAudience _audience =
      widget.existing?.audience ?? MeetingAudience.all;
  late final Set<String> _invitees = {...?widget.existing?.invitees};
  late DateTime? _when = widget.existing?.scheduledAt?.toLocal();
  bool _saving = false;

  bool get _isEdit => widget.existing != null;
  bool get _instant => widget.instant && !_isEdit;

  @override
  void dispose() {
    _title.dispose();
    _description.dispose();
    super.dispose();
  }

  Future<void> _pickWhen() async {
    final picked = await pickDateTime(
      context,
      initial: _when,
      lastDate: DateTime.now().add(const Duration(days: 365)),
      mustBeFuture: true,
    );
    if (picked != null) setState(() => _when = picked);
  }

  Future<void> _save() async {
    if (_saving || !(_formKey.currentState?.validate() ?? false)) return;
    final me = ref.read(currentUserIdProvider);
    final invitees = _invitees.where((u) => u != me).toList();
    String? problem;
    if (!_instant && _when == null) problem = 'Pick a date and time.';
    if (!_instant && _when != null && !_when!.isAfter(DateTime.now())) {
      problem = 'Pick a time in the future.';
    }
    if (_audience == MeetingAudience.invited && invitees.isEmpty) {
      problem = 'Invite at least one roommate.';
    }
    if (problem != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(problem)));
      return;
    }
    setState(() => _saving = true);
    final repo = ref.read(meetingsRepositoryProvider);
    try {
      if (_isEdit) {
        await repo.update(
          meetingId: widget.existing!.id,
          title: _title.text,
          description: _description.text,
          kind: _kind,
          audience: _audience,
          invitees: invitees,
          scheduledAt: _when!,
        );
        ref.invalidate(meetingProvider(widget.existing!.id));
        if (mounted) goBackOrHome(context);
        return;
      }
      final apartment = await ref.read(currentApartmentProvider.future);
      if (apartment == null) return;
      final id = await repo.create(
        apartmentId: apartment.id,
        title: _title.text,
        description: _description.text,
        kind: _kind,
        audience: _audience,
        invitees: invitees,
        scheduledAt: _instant ? null : _when,
      );
      ref.invalidate(meetingsProvider);
      if (!mounted) return;
      // Instant: straight into the room. Scheduled: its details page.
      context.pushReplacement(_instant ? '/meetings/$id/room' : '/meetings/$id');
    } on AppException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final me = ref.watch(currentUserIdProvider);
    final members = (ref.watch(roommatesProvider).valueOrNull ?? const [])
        .where((m) => m.userId != me)
        .toList();

    return Scaffold(
      backgroundColor: AppColors.creamBackground,
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.close_rounded),
          tooltip: 'Close',
          onPressed: () => goBackOrHome(context),
        ),
        title: Text(
          _isEdit ? 'Edit meeting' : (_instant ? 'Start a meeting' : 'Schedule a meeting'),
          style: AppTypography.sectionHeading,
        ),
      ),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            ElliMateTextField(
              label: 'Title',
              hint: 'e.g. House rules',
              controller: _title,
              textCapitalization: TextCapitalization.sentences,
              validator: (v) {
                final t = (v ?? '').trim();
                if (t.isEmpty) return 'Give the meeting a title.';
                if (t.length > 120) return 'Keep it under 120 characters.';
                return null;
              },
            ),
            const SizedBox(height: 16),
            ElliMateTextField(
              label: 'Description (optional)',
              controller: _description,
              maxLines: 3,
              textCapitalization: TextCapitalization.sentences,
              validator: (v) =>
                  (v ?? '').length > 1000 ? 'Keep it under 1000 characters.' : null,
            ),
            const SizedBox(height: 20),
            Text('Meeting type', style: AppTypography.labelText),
            const SizedBox(height: 8),
            SegmentedButton<MeetingKind>(
              segments: const [
                ButtonSegment(
                    value: MeetingKind.voice,
                    icon: Icon(Icons.call_rounded),
                    label: Text('Voice meeting')),
                ButtonSegment(
                    value: MeetingKind.video,
                    icon: Icon(Icons.videocam_rounded),
                    label: Text('Video meeting')),
              ],
              selected: {_kind},
              onSelectionChanged: (s) => setState(() => _kind = s.first),
            ),
            const SizedBox(height: 20),
            Text('Who can take part', style: AppTypography.labelText),
            const SizedBox(height: 8),
            SegmentedButton<MeetingAudience>(
              segments: const [
                ButtonSegment(value: MeetingAudience.all, label: Text('All roommates')),
                ButtonSegment(value: MeetingAudience.invited, label: Text('Invited only')),
              ],
              selected: {_audience},
              onSelectionChanged: (s) => setState(() => _audience = s.first),
            ),
            if (_audience == MeetingAudience.invited) ...[
              const SizedBox(height: 8),
              if (members.isEmpty)
                Text('No other roommates yet.', style: AppTypography.small),
              for (final m in members)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: _invitees.contains(m.userId),
                  title: Text(m.profile?.name ?? 'Roommate'),
                  onChanged: (v) => setState(() =>
                      v == true ? _invitees.add(m.userId) : _invitees.remove(m.userId)),
                ),
              Text('Only people you invite can see and join it.',
                  style: AppTypography.caption),
            ],
            if (!_instant) ...[
              const SizedBox(height: 20),
              Text('Date and time', style: AppTypography.labelText),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _pickWhen,
                icon: const Icon(Icons.event_rounded),
                label: Text(_when == null ? 'Pick date and time' : formatDateTime12(_when!)),
              ),
            ],
            const SizedBox(height: 28),
            ElliMateButton(
              label: _isEdit
                  ? 'Save changes'
                  : (_instant ? 'Start meeting' : 'Schedule meeting'),
              isLoading: _saving,
              onPressed: _save,
            ),
            const SizedBox(height: 8),
            Text(
              _instant
                  ? 'Roommates who can take part are notified that it has started.'
                  : 'Roommates who can take part are notified now and shortly before it starts.',
              style: AppTypography.caption,
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}
