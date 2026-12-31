import 'dart:async';

import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/appointment_models.dart';
import 'package:tabs_lab/src/data/appointments_repository.dart';
import 'package:tabs_lab/src/data/calendar_appointment_import.dart';
import 'package:tabs_lab/src/data/calendar_service.dart';
import 'package:tabs_lab/src/data/health_records_repository.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

/// The disclosure shown before the system calendar permission request
/// at the Appointments import, and the plain statement of what the
/// import does. Mirrors the Health Coach disclosure's discipline
/// ([calendarCoachDisclosure]) for this different purpose: only
/// healthcare-looking titles are kept, and they are stored in the
/// owner's own health records.
const String appointmentsCalendarDisclosure =
    'Tabs needs permission to read your calendar. Bandit reads the '
    'titles and start times of your events for today and the next 14 '
    'days, keeps only the ones that look like healthcare appointments, '
    'and saves those to the Appointments list in your health records. '
    'Everything else on your calendar is ignored. Saved appointments '
    'can be read by your own connected AI (MCP). You can remove any '
    'appointment, and you can revoke calendar permission at any time '
    'in Android system settings. Tap Continue to proceed.';

/// Shown when a calendar read is not possible. Never worded as "no
/// appointments": a permission gap must not read as an empty calendar.
const String appointmentsPermissionMissingMessage =
    'Tabs cannot read your calendar yet, so appointments have not been '
    'checked.';
const String appointmentsCalendarUnavailableMessage =
    'Your calendar could not be read just now, so appointments have not '
    'been checked. You can try again.';

/// Upcoming healthcare appointments, auto-imported from the device
/// calendar. Renders nothing at all when there is no appointments
/// repository (route not deployed, or no verified owner).
class AppointmentsSection extends StatefulWidget {
  const AppointmentsSection({
    super.key,
    required this.repository,
    this.calendar,
    this.importerBuilder,
    this.autoImport = true,
    this.now,
  });

  final AppointmentsRepository? repository;
  final CalendarService? calendar;

  /// Injectable importer for tests.
  final CalendarAppointmentImporter Function(AppointmentsRepository)?
  importerBuilder;

  /// Off in widget tests that only exercise the list.
  final bool autoImport;
  final DateTime Function()? now;

  @override
  State<AppointmentsSection> createState() => _AppointmentsSectionState();
}

class _AppointmentsSectionState extends State<AppointmentsSection> {
  AppointmentsSnapshot? _snapshot;
  bool _loading = false, _busy = false, _unavailable = false;
  AppointmentImportResult? _lastImport;
  int _request = 0;

  AppointmentsRepository? get _repo {
    final repo = widget.repository;
    return repo != null && repo.active ? repo : null;
  }

  CalendarAppointmentImporter _importer(AppointmentsRepository repo) =>
      widget.importerBuilder?.call(repo) ??
      CalendarAppointmentImporter(
        repository: repo,
        calendar: widget.calendar,
        now: widget.now ?? DateTime.now,
      );

  @override
  void initState() {
    super.initState();
    widget.repository?.addListener(_ownerChanged);
    unawaited(_load(importFirst: widget.autoImport));
  }

  @override
  void didUpdateWidget(covariant AppointmentsSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.repository, widget.repository)) {
      oldWidget.repository?.removeListener(_ownerChanged);
      widget.repository?.addListener(_ownerChanged);
      unawaited(_load(importFirst: widget.autoImport));
    }
  }

  void _ownerChanged() {
    if (!mounted || _repo != null) return;
    setState(() {
      _request++;
      _snapshot = null;
      _busy = false;
      _loading = false;
    });
  }

  /// Reads the list, optionally running one import pass first. The
  /// import never prompts: it runs only when permission is already
  /// granted (see [CalendarAppointmentImporter]).
  Future<void> _load({bool importFirst = false}) async {
    final repo = _repo;
    if (repo == null) return;
    final request = ++_request;
    setState(() {
      _loading = true;
      _unavailable = false;
    });
    bool current() =>
        mounted && identical(repo, widget.repository) && _request == request;
    if (importFirst) {
      final result = await _importer(repo).run();
      if (!current()) return;
      setState(() => _lastImport = result);
    }
    try {
      final rows = await repo.read();
      if (current()) setState(() => _snapshot = rows);
    } on ClinicalEventException {
      if (current()) setState(() => _unavailable = true);
    } catch (_) {
      if (current()) setState(() => _unavailable = true);
    } finally {
      if (current()) setState(() => _loading = false);
    }
  }

  /// The explicit "Import from calendar" tap: discloses, requests
  /// permission when it is missing, then imports.
  Future<void> _importNow() async {
    final repo = _repo;
    if (repo == null || _busy || _loading) return;
    setState(() => _busy = true);
    try {
      final calendar = widget.calendar ?? CalendarService();
      var granted = false;
      try {
        granted = (await calendar.getPermissionStatus()).read;
      } on CalendarException {
        granted = false;
      }
      if (!granted) {
        if (!mounted) return;
        final go = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Read your calendar?'),
            content: const SingleChildScrollView(
              child: Text(appointmentsCalendarDisclosure),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Continue'),
              ),
            ],
          ),
        );
        if (go != true || !mounted) return;
        try {
          final status = await calendar.requestPermissions();
          if (!status.read) {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text(CalendarService.permissionDeniedMessage),
                ),
              );
            }
            return;
          }
        } on CalendarException catch (e) {
          if (mounted) {
            ScaffoldMessenger.of(
              context,
            ).showSnackBar(SnackBar(content: Text(e.message)));
          }
          return;
        }
      }
      if (!mounted) return;
      await _load(importFirst: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _remove(Appointment row) async {
    final repo = _repo;
    if (repo == null || _busy || _loading || _snapshot?.editable != true) {
      return;
    }
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove appointment?'),
        content: const Text(
          'It leaves your appointments list and will not be imported from '
          'your calendar again. Your calendar is not changed.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (yes != true || !mounted || _repo == null) return;
    setState(() => _busy = true);
    String? code;
    try {
      await repo.dismiss(row);
    } on ClinicalEventException catch (e) {
      code = e.code;
    } catch (_) {
      code = 'unconfirmed';
    }
    if (!mounted) return;
    setState(() => _busy = false);
    if (code != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            code == 'conflict'
                ? 'This changed elsewhere. Refresh and try again.'
                : 'Removal not confirmed. Refresh before trying again.',
          ),
        ),
      );
    }
    await _load();
  }

  @override
  void dispose() {
    _request++;
    widget.repository?.removeListener(_ownerChanged);
    super.dispose();
  }

  String _when(Appointment row, BuildContext context) {
    final event = row.appointment;
    final date =
        DateTime.tryParse('${event.localDate}T00:00:00Z') ?? DateTime.now();
    final day = MaterialLocalizations.of(context).formatMediumDate(date);
    if (event.allDay || event.startAt == null || event.timezone == null) {
      return '$day · all day';
    }
    final local = event.startAt!.toLocal();
    final time = TimeOfDay.fromDateTime(local).format(context);
    return '$day · $time';
  }

  @override
  Widget build(BuildContext context) {
    final repo = widget.repository;
    if (repo == null) return const SizedBox.shrink();
    final rows = (_snapshot?.appointments.toList() ?? <Appointment>[])
      ..sort((a, b) {
        final byDate = a.appointment.localDate.compareTo(
          b.appointment.localDate,
        );
        if (byDate != 0) return byDate;
        final left = a.appointment.startAt, right = b.appointment.startAt;
        if (left == null || right == null) return 0;
        return left.compareTo(right);
      });
    final status = _lastImport?.status;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Expanded(
              child: Text(
                'Appointments',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18),
              ),
            ),
            TextButton.icon(
              onPressed: _busy || _loading || _repo == null ? null : _importNow,
              icon: const Icon(Icons.event_available_outlined, size: 18),
              label: const Text('Import from calendar'),
            ),
          ],
        ),
        const Text(
          'Upcoming care Bandit found on your calendar. Only healthcare '
          'events are imported.',
        ),
        const SizedBox(height: 8),
        if (_loading || _busy) const LinearProgressIndicator(),
        if (status == AppointmentImportStatus.permissionMissing)
          const Text(appointmentsPermissionMissingMessage),
        if (status == AppointmentImportStatus.unavailable)
          const Text(appointmentsCalendarUnavailableMessage),
        if (_unavailable)
          Row(
            children: [
              const Expanded(child: Text('Appointments are unavailable.')),
              TextButton(
                onPressed: _loading || _busy ? null : () => _load(),
                child: const Text('Retry'),
              ),
            ],
          ),
        if (!_unavailable && !_loading && rows.isEmpty)
          const Text('No upcoming appointments.'),
        for (final row in rows)
          Card(
            color: NotelColors.palette.surface,
            child: ListTile(
              key: ValueKey('appointment-${row.id}'),
              leading: const Icon(Icons.event_note_outlined),
              title: Text(row.appointment.title),
              subtitle: Text(
                [
                  _when(row, context),
                  row.appointment.kind?.label ?? 'Appointment',
                  if (row.appointment.source == AppointmentSource.calendar)
                    'From calendar',
                ].join(' · '),
              ),
              trailing: IconButton(
                tooltip: 'Remove appointment',
                icon: const Icon(Icons.close),
                onPressed: _busy || _loading || _snapshot?.editable != true
                    ? null
                    : () => _remove(row),
              ),
            ),
          ),
        const SizedBox(height: 24),
      ],
    );
  }
}
