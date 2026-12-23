import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:tabs_lab/src/data/health_record_models.dart';
import 'package:tabs_lab/src/data/health_records_repository.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

/// Explicitly completed events only: a route entered from More tools.
/// Never promotes Appointment Prep, reminders, old notes or Event Counters.
class HealthRecordsScreen extends StatefulWidget {
  const HealthRecordsScreen({super.key, required this.repository});
  final HealthRecordsRepository repository;

  @override
  State<HealthRecordsScreen> createState() => _HealthRecordsScreenState();
}

class _HealthRecordsScreenState extends State<HealthRecordsScreen> {
  HealthRecordsSnapshot? _snapshot;
  bool _loading = true;
  bool _busy = false;
  bool _unavailable = false;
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
    _repo.addListener(_ownerChanged);
    unawaited(_refresh());
  }

  @override
  void didUpdateWidget(covariant HealthRecordsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.repository, _repo)) {
      oldWidget.repository.removeListener(_ownerChanged);
      _repo.addListener(_ownerChanged);
      _request++;
      _snapshot = null;
      _busy = false;
      unawaited(_refresh());
    }
  }

  void _ownerChanged() {
    if (!mounted || _repo.active) return;
    setState(() {
      _request++;
      _snapshot = null;
      _busy = false;
      _loading = false;
      _unavailable = true;
    });
    // An invalidated account's open editor must lose its draft immediately.
    // The editor itself listens to the same repository.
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
    });
    bool current() =>
        mounted && identical(repo, _repo) && _request == request && repo.active;
    try {
      final value = await repo.read();
      if (current()) setState(() => _snapshot = value);
    } catch (_) {
      if (current()) setState(() => _unavailable = true);
    } finally {
      if (current()) setState(() => _loading = false);
    }
  }

  Future<bool> _mutate(
    Future<void> Function(HealthRecordsRepository) action,
  ) async {
    if (!_editable) return false;
    final repo = _repo;
    final request = ++_request;
    setState(() => _busy = true);
    bool current() =>
        mounted && identical(repo, _repo) && request == _request && repo.active;
    try {
      await action(repo);
    } catch (_) {
      if (current()) {
        setState(() {
          _unavailable = true;
          _busy = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Could not confirm the change. Refresh before trying again.',
            ),
          ),
        );
      }
      return false;
    }
    if (!current()) return false;
    setState(() => _busy = false);
    await _refresh();
    return mounted && identical(repo, _repo) && repo.active;
  }

  Future<void> _edit([HealthRecord? record]) async {
    if (!_editable) return;
    final repo = _repo;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => _HealthRecordEditor(
          repository: repo,
          existing: record,
          onSave: (draft) async {
            if (!mounted || !identical(repo, _repo) || !repo.active) {
              return false;
            }
            return _mutate(
              (repo) => record == null
                  ? repo.create(draft)
                  : repo.update(record.id, draft),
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
    if (!mounted || !identical(repo, _repo) || !repo.active || yes != true)
      return;
    await _mutate((repo) => repo.delete(record.id));
  }

  @override
  void dispose() {
    _request++;
    _repo.removeListener(_ownerChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final rows = _repo.active ? _snapshot?.records : null;
    final offline =
        _unavailable || _snapshot?.freshness == HealthRecordsFreshness.saved;
    final sorted = (rows?.toList() ?? <HealthRecord>[])
      ..sort((a, b) => b.event.localDate.compareTo(a.event.localDate));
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
            const Text(
              'Track healthcare events you actually completed. '
              'Appointments and reminders do not count automatically.',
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
                      if (record.event.category != null) record.event.category!,
                      if (record.event.minuteOfDay != null)
                        TimeOfDay(
                          hour: record.event.minuteOfDay! ~/ 60,
                          minute: record.event.minuteOfDay! % 60,
                        ).format(context),
                      if (record.event.timezone != null) record.event.timezone!,
                      if (record.event.durationMinutes != null)
                        '${record.event.durationMinutes} min',
                    ].join(' · '),
                  ),
                  onTap: _editable ? () => _edit(record) : null,
                  trailing: IconButton(
                    tooltip: 'Delete record',
                    onPressed: _editable ? () => _delete(record) : null,
                    icon: const Icon(Icons.delete_outline),
                  ),
                ),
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
    this.existing,
  });
  final HealthRecordsRepository repository;
  final HealthRecord? existing;
  final Future<bool> Function(HealthRecordDraft) onSave;
  @override
  State<_HealthRecordEditor> createState() => _HealthRecordEditorState();
}

class _HealthRecordEditorState extends State<_HealthRecordEditor> {
  late HealthRecordKind _kind;
  String? _category;
  DateTime? _date;
  int? _minuteOfDay;
  late final TextEditingController _duration;
  late final TextEditingController _timezone;
  bool _confirmed = false;
  bool _saving = false;
  bool _unconfirmedSave = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final event = widget.existing?.event;
    _kind = event?.kind ?? HealthRecordKind.visit;
    _category = event?.category;
    _date = event == null ? null : HealthRecordDraft.parseDate(event.localDate);
    _minuteOfDay = event?.minuteOfDay;
    _duration = TextEditingController(
      text: event?.durationMinutes?.toString() ?? '',
    );
    _timezone = TextEditingController(text: event?.timezone ?? '');
    widget.repository.addListener(_invalidate);
  }

  void _invalidate() {
    if (!mounted || widget.repository.active) return;
    _duration.clear();
    _timezone.clear();
    setState(() {
      _category = null;
      _date = null;
      _minuteOfDay = null;
      _confirmed = false;
    });
  }

  @override
  void dispose() {
    widget.repository.removeListener(_invalidate);
    _duration.dispose();
    _timezone.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _date ?? now,
      firstDate: DateTime(1900),
      lastDate: now,
    );
    if (mounted && widget.repository.active && picked != null) {
      setState(() => _date = picked);
    }
  }

  Future<void> _pickTime() async {
    final selected = await showTimePicker(
      context: context,
      initialTime: _minuteOfDay == null
          ? const TimeOfDay(hour: 12, minute: 0)
          : TimeOfDay(hour: _minuteOfDay! ~/ 60, minute: _minuteOfDay! % 60),
    );
    if (mounted && widget.repository.active && selected != null) {
      setState(() => _minuteOfDay = selected.hour * 60 + selected.minute);
    }
  }

  Future<void> _save() async {
    if (!widget.repository.active || _saving || _unconfirmedSave) return;
    try {
      final duration = _duration.text.trim();
      if (duration.isNotEmpty && int.tryParse(duration) == null) {
        throw const FormatException('Enter a whole number of minutes.');
      }
      final zone = _timezone.text.trim();
      final draft = HealthRecordDraft.completed(
        kind: _kind,
        localDate: _date == null ? '' : HealthRecordDraft.dateKey(_date!),
        confirmedCompleted: _confirmed,
        category: _category,
        minuteOfDay: _minuteOfDay,
        timezone: zone.isEmpty ? null : zone,
        durationMinutes: duration.isEmpty ? null : int.parse(duration),
      );
      setState(() {
        _saving = true;
        _error = null;
      });
      final saved = await widget.onSave(draft);
      if (!mounted || !widget.repository.active) return;
      if (saved) {
        Navigator.pop(context);
      } else {
        setState(() {
          _saving = false;
          _unconfirmedSave = true;
          _error = 'Save not confirmed. Your draft is still here. Return to the list and refresh before trying again.';
        });
      }
    } on FormatException catch (error) {
      setState(() => _error = error.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final active = widget.repository.active;
    return Scaffold(
      backgroundColor: NotelColors.palette.background,
      appBar: AppBar(
        title: Text(
          widget.existing == null
              ? 'Add completed event'
              : 'Edit health record',
        ),
      ),
      body: !active
          ? const Center(child: Text('Session changed. Reopen Health Records.'))
          : SafeArea(
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  DropdownButtonFormField<HealthRecordKind>(
                    initialValue: _kind,
                    decoration: const InputDecoration(labelText: 'Event type'),
                    items: [
                      for (final kind in HealthRecordKind.values)
                        DropdownMenuItem(value: kind, child: Text(kind.label)),
                    ],
                    onChanged: (kind) => setState(() {
                      _kind = kind!;
                      _category = null;
                    }),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    key: ValueKey(_kind),
                    initialValue: _category ?? '',
                    decoration: const InputDecoration(
                      labelText: 'Category (optional)',
                    ),
                    items: [
                      const DropdownMenuItem(
                        value: '',
                        child: Text('Not specified'),
                      ),
                      for (final category in _kind.categories)
                        DropdownMenuItem(
                          value: category,
                          child: Text(category),
                        ),
                    ],
                    onChanged: (category) => setState(
                      () => _category = category == '' ? null : category,
                    ),
                  ),
                  ListTile(
                    title: const Text('Date (required)'),
                    subtitle: Text(
                      _date == null
                          ? 'Choose actual date'
                          : HealthRecordDraft.dateKey(_date!),
                    ),
                    trailing: const Icon(Icons.calendar_today),
                    onTap: _pickDate,
                  ),
                  ListTile(
                    title: const Text('Actual time (optional)'),
                    subtitle: Text(
                      _minuteOfDay == null
                          ? 'Not recorded'
                          : TimeOfDay(
                              hour: _minuteOfDay! ~/ 60,
                              minute: _minuteOfDay! % 60,
                            ).format(context),
                    ),
                    onTap: _pickTime,
                    trailing: _minuteOfDay == null
                        ? const Icon(Icons.schedule)
                        : IconButton(
                            tooltip: 'Clear time',
                            icon: const Icon(Icons.close),
                            onPressed: () =>
                                setState(() => _minuteOfDay = null),
                          ),
                  ),
                  TextField(
                    controller: _timezone,
                    maxLength: 80,
                    decoration: const InputDecoration(
                      labelText: 'Time zone (optional)',
                      hintText: 'Example: America/Chicago',
                    ),
                  ),
                  TextField(
                    controller: _duration,
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    maxLength: 6,
                    decoration: const InputDecoration(
                      labelText: 'Actual duration, minutes (optional)',
                    ),
                  ),
                  CheckboxListTile(
                    title: const Text('This event actually took place'),
                    value: _confirmed,
                    onChanged: (value) =>
                        setState(() => _confirmed = value == true),
                  ),
                  if (_error != null)
                    Text(
                      _error!,
                      style: TextStyle(color: NotelColors.palette.error),
                    ),
                  if (_saving) const LinearProgressIndicator(),
                  FilledButton(
                    onPressed: _saving || _unconfirmedSave ? null : _save,
                    child: const Text('Save completed event'),
                  ),
                ],
              ),
            ),
    );
  }
}
