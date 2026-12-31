import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:tabs_lab/src/data/appointments_repository.dart';
import 'package:tabs_lab/src/data/calendar_service.dart';
import 'package:tabs_lab/src/data/health_record_models.dart';
import 'package:tabs_lab/src/data/health_records_repository.dart';
import 'package:tabs_lab/src/data/uuid_v4.dart';
import 'package:tabs_lab/src/features/tools/appointments_section.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

class HealthRecordsScreen extends StatefulWidget {
  const HealthRecordsScreen({
    super.key,
    required this.repository,
    this.appointments,
    this.calendar,
    this.autoImportAppointments = true,
    this.now,
  });
  final HealthRecordsRepository repository;

  /// Upcoming Appointments store. Null hides the section entirely
  /// (route not deployed, or no verified owner).
  final AppointmentsRepository? appointments;
  final CalendarService? calendar;
  final bool autoImportAppointments;
  final DateTime Function()? now;
  @override
  State<HealthRecordsScreen> createState() => _HealthRecordsScreenState();
}

class _HealthRecordsScreenState extends State<HealthRecordsScreen>
    with WidgetsBindingObserver {
  HealthRecordsSnapshot? _snapshot;
  ClinicalMcpGrant? _grant;
  bool _loading = true, _busy = false, _unavailable = false;
  int _request = 0;
  HealthRecordsRepository get _repo => widget.repository;
  bool get _editable =>
      _repo.active &&
      !_loading &&
      !_busy &&
      !_unavailable &&
      _snapshot?.editable == true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _repo.addListener(_ownerChanged);
    unawaited(_refresh());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted && !_busy) {
      unawaited(_refresh());
    }
  }

  void _ownerChanged() {
    if (!mounted || _repo.active) return;
    setState(() {
      _request++;
      _snapshot = null;
      _grant = null;
      _busy = false;
      _loading = false;
      _unavailable = true;
    });
  }

  Future<void> _refresh() async {
    final repo = _repo;
    final request = ++_request;
    if (!repo.active) {
      _ownerChanged();
      return;
    }
    setState(() {
      _loading = true;
      _unavailable = false;
      _grant = null;
    });
    bool current() =>
        mounted && identical(repo, _repo) && _request == request && repo.active;
    try {
      final rows = await repo.read();
      if (current()) setState(() => _snapshot = rows);
    } catch (_) {
      if (current()) setState(() => _unavailable = true);
    }
    try {
      final grant = await repo.readGrant();
      if (current()) setState(() => _grant = grant);
    } catch (_) {
      // A missing/stale grant is unknown; never display a guessed OFF state.
    } finally {
      if (current()) setState(() => _loading = false);
    }
  }

  Future<String?> _mutate(
    Future<void> Function(HealthRecordsRepository) action, {
    bool retry = false,
  }) async {
    if ((!_editable && !retry) || !_repo.active || _busy || _loading) {
      return 'stale';
    }
    final repo = _repo;
    final request = ++_request;
    setState(() => _busy = true);
    bool current() =>
        mounted && identical(repo, _repo) && request == _request && repo.active;
    try {
      await action(repo);
    } on ClinicalEventException catch (e) {
      if (current()) {
        setState(() {
          _unavailable = true;
          _busy = false;
        });
      }
      return e.code;
    } catch (_) {
      if (current()) {
        setState(() {
          _unavailable = true;
          _busy = false;
        });
      }
      return 'unconfirmed';
    }
    if (!current()) return 'stale';
    setState(() => _busy = false);
    await _refresh();
    return mounted && identical(repo, _repo) && repo.active ? null : 'stale';
  }

  Future<void> _edit([HealthRecord? record]) async {
    if (!_editable ||
        (record != null &&
            !record.canEditWith(_repo.supportsIdentityPreservation))) {
      return;
    }
    final repo = _repo;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => _HealthRecordEditor(
          repository: repo,
          existing: record,
          now: widget.now ?? DateTime.now,
          onSave: (draft, retry) async {
            if (!mounted || !identical(repo, _repo) || !repo.active) {
              return 'stale';
            }
            return _mutate(
              (repo) => record == null
                  ? repo.create(draft)
                  : repo.update(record, draft),
              retry: retry && record == null,
            );
          },
        ),
      ),
    );
  }

  Future<void> _delete(HealthRecord record) async {
    if (!_editable) return;
    final repo = _repo;
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete health record?'),
        content: const Text('This removes the completed-event record.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (!mounted || !identical(repo, _repo) || !repo.active || yes != true) {
      return;
    }
    final code = await _mutate((repo) => repo.delete(record));
    if (mounted && code != null && repo.active) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            code == 'conflict'
                ? 'This changed elsewhere. Reload before editing.'
                : 'Delete not confirmed. Refresh before trying again.',
          ),
        ),
      );
    }
  }

  Future<void> _changeGrant(bool enabled) async {
    if (_loading || _busy || !_repo.active || _grant == null) return;
    final repo = _repo;
    if (enabled) {
      final yes = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Allow yearly aggregate access?'),
          content: const Text(
            'Your own connected AI (MCP) can read annual healthcare and lab aggregate counts only. It never receives provider or facility names, lab test names, values or notes. You can turn this off anytime.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Allow counts'),
            ),
          ],
        ),
      );
      if (yes != true || !mounted || !repo.active || !identical(repo, _repo)) {
        return;
      }
    }
    if (_loading || _busy || _grant == null || !repo.active) return;
    setState(() {
      _busy = true;
      _grant = null;
    });
    try {
      final grant = await repo.setGrant(enabled);
      if (mounted && repo.active && identical(repo, _repo)) {
        setState(() => _grant = grant);
      }
    } catch (_) {
      if (mounted && repo.active) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Grant change not confirmed. Refresh to check current access.',
            ),
          ),
        );
      }
    } finally {
      if (mounted && repo.active) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _request++;
    WidgetsBinding.instance.removeObserver(this);
    _repo.removeListener(_ownerChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final rows = _repo.active ? _snapshot?.records : null;
    final sorted = (rows?.toList() ?? <HealthRecord>[])
      ..sort((a, b) => b.event.localDate.compareTo(a.event.localDate));
    final offline =
        _unavailable || _snapshot?.freshness == HealthRecordsFreshness.saved;
    return Scaffold(
      backgroundColor: NotelColors.palette.background,
      appBar: AppBar(title: const Text('Health Records')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _editable ? () => _edit() : null,
        icon: const Icon(Icons.add),
        label: const Text('Add completed event'),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 112),
          children: [
            AppointmentsSection(
              repository: widget.appointments,
              calendar: widget.calendar,
              autoImport: widget.autoImportAppointments,
              now: widget.now,
            ),
            const Text(
              'Completed events',
              style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18),
            ),
            const SizedBox(height: 4),
            const Text(
              'Track healthcare events you actually completed. Appointments and reminders do not count automatically.',
            ),
            const SizedBox(height: 12),
            if (_loading || _busy) const LinearProgressIndicator(),
            if (offline) ...[
              Text(
                rows == null ? 'Health records are unavailable.' : 'Showing saved records. Editing needs a fresh connection.',
              ),
              if (rows != null && _snapshot?.asOf != null)
                Text(
                  'Last confirmed: ${MaterialLocalizations.of(context).formatMediumDate(_snapshot!.asOf!.toLocal())}',
                ),
              TextButton(
                onPressed: _loading || _busy || !_repo.active ? null : _refresh,
                child: const Text('Retry'),
              ),
            ],
            if (!offline && !_loading && sorted.isEmpty)
              const Text('No completed health records yet.'),
            for (final record in sorted)
              Card(
                color: NotelColors.palette.surface,
                child: ListTile(
                  key: ValueKey('health-record-${record.id}'),
                  title: Text(record.event.kind.label),
                  subtitle: Text(
                    [
                      record.event.localDate,
                      if (record.event.modality != null)
                        record.event.modality!.label,
                      if (record.effectiveDurationMinutes != null)
                        '${record.effectiveDurationMinutes} min',
                      if (record.hasIdentity)
                        _repo.supportsIdentityPreservation
                            ? 'Private identity retained'
                            : 'Private identity retained · editing unavailable',
                    ].join(' · '),
                  ),
                  onTap:
                      _editable &&
                          record.canEditWith(_repo.supportsIdentityPreservation)
                      ? () => _edit(record)
                      : null,
                  trailing: IconButton(
                    tooltip: 'Delete record',
                    icon: const Icon(Icons.delete_outline),
                    onPressed: _editable ? () => _delete(record) : null,
                  ),
                ),
              ),
            const SizedBox(height: 24),
            const Text('AI connection settings'),
            const Text(
              'Grant your own AI (MCP) access to annual healthcare and lab aggregate counts. No names, lab values or notes. Turning off takes effect on the next MCP request.',
            ),
            if (_grant == null) ...[
              const Text('Access status unavailable.'),
              TextButton(
                onPressed: _loading || _busy || !_repo.active ? null : _refresh,
                child: const Text('Refresh access status'),
              ),
            ] else
              SwitchListTile(
                title: const Text('Share yearly counts with my AI'),
                value: _grant!.enabled,
                onChanged: _loading || _busy ? null : _changeGrant,
              ),
          ],
        ),
      ),
    );
  }
}

class _HealthRecordEditor extends StatefulWidget {
  const _HealthRecordEditor({
    required this.repository,
    required this.onSave,
    required this.now,
    this.existing,
  });
  final HealthRecordsRepository repository;
  final HealthRecord? existing;
  final DateTime Function() now;
  final Future<String?> Function(HealthRecordDraft, bool) onSave;
  @override
  State<_HealthRecordEditor> createState() => _HealthRecordEditorState();
}

class _HealthRecordEditorState extends State<_HealthRecordEditor> {
  late HealthRecordKind _kind;
  ImagingModality? _modality;
  DateTime? _date;
  int? _start, _end;
  bool _nextDay = false, _timingChanged = false, _confirmed = false;
  bool _saving = false, _blocked = false;
  late ClinicalSource _source;
  late final String _clientId;
  late final TextEditingController _duration, _timezone, _provider, _facility;
  HealthRecordDraft? _frozen;
  String? _error;
  bool get _formEnabled => !_saving && !_blocked && _frozen == null;

  @override
  void initState() {
    super.initState();
    final event = widget.existing?.event;
    _kind = event?.kind ?? HealthRecordKind.officeVisit;
    _modality = event?.modality;
    _source = event?.source ?? ClinicalSource.manual;
    _clientId = event?.clientEventId ?? generateUuidV4();
    _date = event == null ? null : HealthRecordDraft.parseDate(event.localDate);
    _duration = TextEditingController(
      text: event?.durationMinutes?.toString() ?? '',
    );
    _timezone = TextEditingController(text: event?.timezone ?? '');
    _provider = TextEditingController();
    _facility = TextEditingController();
    if (event?.startAt != null &&
        event?.endAt != null &&
        event?.timezone != null) {
      final start = ClinicalTiming.local(event!.startAt!, event.timezone!);
      final end = ClinicalTiming.local(event.endAt!, event.timezone!);
      _start = start.hour * 60 + start.minute;
      _end = end.hour * 60 + end.minute;
      _nextDay = HealthRecordDraft.dateKey(end) != event.localDate;
    }
    widget.repository.addListener(_invalidate);
  }

  void _invalidate() {
    if (!mounted || widget.repository.active) return;
    _duration.clear();
    _timezone.clear();
    _provider.clear();
    _facility.clear();
    setState(() {
      _modality = null;
      _date = null;
      _start = null;
      _end = null;
      _confirmed = false;
      _frozen = null;
      _blocked = true;
    });
  }

  @override
  void dispose() {
    widget.repository.removeListener(_invalidate);
    _duration.dispose();
    _timezone.dispose();
    _provider.dispose();
    _facility.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    // A date-only record uses the same civil day as draft validation, not
    // the device's time zone (which may already be on the next day).
    final zone = _timezone.text.trim();
    late final DateTime civilNow;
    try {
      civilNow = ClinicalTiming.completedDay(
        widget.now(),
        zone.isEmpty ? null : zone,
      );
    } on FormatException catch (e) {
      if (mounted) setState(() => _error = e.message);
      return;
    }
    final today = DateTime(civilNow.year, civilNow.month, civilNow.day);
    final existing = _date;
    final initial = existing == null ||
            HealthRecordDraft.dateKey(existing).compareTo(
              HealthRecordDraft.dateKey(today),
            ) > 0
        ? today
        : DateTime(existing.year, existing.month, existing.day);
    final picked = await showDatePicker(
      context: context,
      currentDate: today,
      initialDate: initial,
      firstDate: DateTime(1900),
      lastDate: today,
    );
    if (mounted && widget.repository.active && picked != null) {
      setState(() {
        _date = picked;
        _timingChanged = true;
      });
    }
  }

  Future<void> _pickTime(bool start) async {
    final old = start ? _start : _end;
    final picked = await showTimePicker(
      context: context,
      initialTime: old == null
          ? const TimeOfDay(hour: 12, minute: 0)
          : TimeOfDay(hour: old ~/ 60, minute: old % 60),
    );
    if (mounted && widget.repository.active && picked != null) {
      setState(() {
        if (start) {
          _start = picked.hour * 60 + picked.minute;
        } else {
          _end = picked.hour * 60 + picked.minute;
        }
        _timingChanged = true;
      });
    }
  }

  HealthRecordDraft _draft() {
    final duration = _duration.text.trim();
    if (duration.isNotEmpty && int.tryParse(duration) == null) {
      throw const FormatException('Enter whole minutes.');
    }
    if (_date == null) throw const FormatException('Choose actual date.');
    final date = HealthRecordDraft.dateKey(_date!);
    final zone = _timezone.text.trim();
    DateTime? start, end;
    final previous = widget.existing?.event;
    if (!_timingChanged && previous != null) {
      start = previous.startAt;
      end = previous.endAt;
    } else if (_start != null || _end != null) {
      if (_start == null || _end == null || zone.isEmpty) {
        throw const FormatException(
          'Actual start and end require both times and an IANA zone.',
        );
      }
      start = ClinicalTiming.wallInstant(date, _start!, zone);
      final tomorrow = HealthRecordDraft.dateKey(
        HealthRecordDraft.parseDate(date)!.add(const Duration(days: 1)),
      );
      end = ClinicalTiming.wallInstant(_nextDay ? tomorrow : date, _end!, zone);
    }
    return HealthRecordDraft.completed(
      kind: _kind,
      localDate: date,
      confirmedCompleted: _confirmed,
      clientEventId: _clientId,
      modality: _modality,
      timezone: zone.isEmpty ? null : zone,
      startAt: start,
      endAt: end,
      durationMinutes: duration.isEmpty ? null : int.parse(duration),
      source: _source,
      providerLabel: _provider.text,
      facilityLabel: _facility.text,
      now: widget.now(),
    );
  }

  Future<void> _save() async {
    if (!widget.repository.active || _saving || _blocked) return;
    try {
      final retry = _frozen != null;
      final draft = _frozen ?? _draft();
      setState(() {
        _saving = true;
        _error = null;
      });
      final code = await widget.onSave(draft, retry);
      if (!mounted || !widget.repository.active) return;
      if (code == null) {
        Navigator.pop(context);
        return;
      }
      setState(() {
        _saving = false;
        if (code == 'transport' && widget.existing == null) {
          _frozen = draft;
          _error = 'Save not confirmed. Retry sends the exact same event ID and details, so it cannot create a duplicate.';
        } else {
          _blocked = true;
          _error = code == 'conflict'
              ? 'This changed elsewhere. Return and reload.'
              : 'Save not confirmed. Return and refresh before trying again.';
        }
      });
    } on FormatException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Widget _timeTile(String title, int? minute, bool start) => ListTile(
    title: Text(title),
    subtitle: Text(
      minute == null
          ? 'Not recorded'
          : TimeOfDay(hour: minute ~/ 60, minute: minute % 60).format(context),
    ),
    onTap: _formEnabled ? () => _pickTime(start) : null,
    trailing: minute == null
        ? const Icon(Icons.schedule)
        : IconButton(
            tooltip: 'Clear time',
            icon: const Icon(Icons.close),
            onPressed: !_formEnabled
                ? null
                : () => setState(() {
                    if (start) {
                      _start = null;
                    } else {
                      _end = null;
                    }
                    _timingChanged = true;
                  }),
          ),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: NotelColors.palette.background,
    appBar: AppBar(
      title: Text(
        widget.existing == null ? 'Add completed event' : 'Edit health record',
      ),
    ),
    body: !widget.repository.active
        ? const Center(child: Text('Session changed. Reopen Health Records.'))
        : SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  DropdownButtonFormField<HealthRecordKind>(
                    initialValue: _kind,
                    decoration: const InputDecoration(
                      labelText: 'Completed event type',
                    ),
                    items: [
                      for (final kind in HealthRecordKind.values)
                        DropdownMenuItem(value: kind, child: Text(kind.label)),
                    ],
                    onChanged: !_formEnabled
                        ? null
                        : (kind) => setState(() {
                            _kind = kind!;
                            _modality = null;
                          }),
                  ),
                  if (_kind == HealthRecordKind.imaging)
                    DropdownButtonFormField<ImagingModality>(
                      initialValue: _modality,
                      decoration: const InputDecoration(
                        labelText: 'Imaging modality (required)',
                      ),
                      items: [
                        for (final modality in ImagingModality.values)
                          DropdownMenuItem(
                            value: modality,
                            child: Text(modality.label),
                          ),
                      ],
                      onChanged: !_formEnabled
                          ? null
                          : (value) => setState(() => _modality = value),
                    ),
                  ListTile(
                    title: const Text('Date (required)'),
                    subtitle: Text(
                      _date == null
                          ? 'Choose actual date'
                          : HealthRecordDraft.dateKey(_date!),
                    ),
                    trailing: const Icon(Icons.calendar_today),
                    onTap: _formEnabled ? _pickDate : null,
                  ),
                  CheckboxListTile(
                    title: const Text('Backfilling an earlier completed event'),
                    value: _source == ClinicalSource.backfill,
                    onChanged: !_formEnabled
                        ? null
                        : (value) => setState(
                            () => _source = value == true
                                ? ClinicalSource.backfill
                                : ClinicalSource.manual,
                          ),
                  ),
                  TextField(
                    controller: _timezone,
                    maxLength: 64,
                    enabled: _formEnabled,
                    decoration: const InputDecoration(
                      labelText: 'Time zone (optional)',
                      hintText: 'Example: America/Chicago',
                    ),
                    onChanged: (_) => _timingChanged = true,
                  ),
                  _timeTile('Actual start time (optional)', _start, true),
                  _timeTile('Actual end time (optional)', _end, false),
                  CheckboxListTile(
                    title: const Text('Ended the following day'),
                    value: _nextDay,
                    onChanged: !_formEnabled
                        ? null
                        : (value) => setState(() {
                            _nextDay = value == true;
                            _timingChanged = true;
                          }),
                  ),
                  TextField(
                    controller: _duration,
                    enabled: _formEnabled,
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    maxLength: 5,
                    decoration: const InputDecoration(
                      labelText: 'Actual duration, minutes (optional)',
                    ),
                  ),
                  if (widget.existing == null) ...[
                    const Text(
                      'Optional private labels help count distinct care providers and facilities. Names are not shared with AI. Use the same spelling for the same identity.',
                    ),
                    TextField(
                      controller: _provider,
                      maxLength: 120,
                      enabled: _formEnabled,
                      decoration: const InputDecoration(
                        labelText: 'Provider label (optional)',
                      ),
                    ),
                    TextField(
                      controller: _facility,
                      maxLength: 120,
                      enabled: _formEnabled,
                      decoration: const InputDecoration(
                        labelText: 'Facility label (optional)',
                      ),
                    ),
                  ],
                  if (widget.existing?.hasIdentity == true) ...[
                    const Text(
                      'Private identities are preserved unchanged when you save.',
                    ),
                    if (widget.existing!.hasProviderIdentity)
                      Text(
                        'Provider: ${widget.existing!.privateProviderLabel ?? "Private identity"}',
                      ),
                    if (widget.existing!.hasFacilityIdentity)
                      Text(
                        'Facility: ${widget.existing!.privateFacilityLabel ?? "Private identity"}',
                      ),
                  ],
                  CheckboxListTile(
                    title: const Text('This event actually took place'),
                    value: _confirmed,
                    onChanged: !_formEnabled
                        ? null
                        : (value) => setState(() => _confirmed = value == true),
                  ),
                  if (_error != null)
                    Text(
                      _error!,
                      style: TextStyle(color: NotelColors.palette.error),
                    ),
                  if (_saving) const LinearProgressIndicator(),
                  FilledButton(
                    onPressed: _saving || _blocked ? null : _save,
                    child: Text(
                      _frozen != null
                          ? 'Retry same event'
                          : 'Save completed event',
                    ),
                  ),
                ],
              ),
            ),
          ),
  );
}
