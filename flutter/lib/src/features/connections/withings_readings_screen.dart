import 'package:flutter/material.dart';

import '../../data/health_connect_service.dart';
import '../../data/session_store.dart';
import '../../data/withings_health_connect_service.dart';
import '../../theme/notel_colors.dart';

typedef _SessionStamp = ({int generation, String owner});

/// The Withings display deliberately has no persisted data or cloud endpoint.
/// Every read is an explicit interaction and the result is bound to the
/// authenticated account/generation and the foreground screen instance.
class WithingsReadingsScreen extends StatefulWidget {
  const WithingsReadingsScreen({
    super.key,
    this.sessions,
    this.readingsService,
    this.healthConnectService,
  });

  final SessionStore? sessions;
  final WithingsHealthConnectService? readingsService;
  final HealthConnectService? healthConnectService;

  @override
  State<WithingsReadingsScreen> createState() => _WithingsReadingsScreenState();
}

class _WithingsReadingsScreenState extends State<WithingsReadingsScreen>
    with WidgetsBindingObserver {
  late final SessionStore _sessions = widget.sessions ?? SessionStore();
  late final WithingsHealthConnectService _service =
      widget.readingsService ?? WithingsHealthConnectService();
  late final HealthConnectService _healthConnect =
      widget.healthConnectService ?? HealthConnectService();

  WithingsMetric _metric = WithingsMetric.weight;
  int _days = 7;
  int _request = 0;
  bool _busy = false;
  _SessionStamp? _bound;
  WithingsReadResult? _result;
  final Map<WithingsMetric, WithingsReadResult> _latest = {};
  String? _notice;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    ++_request;
    _result = null;
    _latest.clear();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && mounted) {
      // No sensitive readings remain on a backgrounded screen, including
      // one paused during a system permission prompt. Re-read on demand.
      setState(() {
        ++_request;
        _busy = false;
        _result = null;
        _latest.clear();
        _notice = null;
      });
    }
  }

  Future<_SessionStamp?> _session() async {
    try {
      return await _sessions.withCredentials((generation) async {
        final owner = await _sessions.readUserId() ??
            (await _sessions.readEmail())?.trim().toLowerCase();
        final token = await _sessions.readToken();
        if (generation == null ||
            owner == null ||
            owner.trim().isEmpty ||
            token == null ||
            token.trim().isEmpty ||
            await _sessions.readEmailVerified() == false) {
          return null;
        }
        return (generation: generation, owner: owner);
      });
    } catch (_) {
      return null;
    }
  }

  Future<_SessionStamp?> _capture(int request) async {
    final session = await _session();
    if (!mounted || request != _request) return null;
    if (session == null || (_bound != null && _bound != session)) {
      setState(() {
        _result = null;
        _latest.clear();
        _busy = false;
        _notice = 'Sign in with a verified account and reopen this screen.';
      });
      return null;
    }
    _bound ??= session;
    return session;
  }

  Future<bool> _stillCurrent(int request, _SessionStamp session) async {
    final current = await _session();
    if (!mounted || request != _request) return false;
    if (current != session) {
      setState(() {
        _result = null;
        _latest.clear();
        _busy = false;
        _notice = 'The account changed. Reopen this screen to continue.';
      });
      return false;
    }
    return true;
  }

  Future<void> _read() async {
    if (_busy) return;
    final request = ++_request;
    final metric = _metric;
    final days = _days;
    setState(() {
      _busy = true;
      _result = null;
      _notice = null;
    });
    final session = await _capture(request);
    if (session == null) return;
    final result = await _service.read(metric, days);
    if (!await _stillCurrent(request, session)) return;
    setState(() {
      _busy = false;
      _result = result;
      _latest[metric] = result;
    });
  }

  // Manual, sequential per-type queries avoid concurrent provider load.
  // No optional permission is requested here; inaccessible types remain
  // unknown/permission-denied until the user chooses one individually.
  Future<void> _readAll() async {
    if (_busy) return;
    final request = ++_request;
    final days = _days;
    setState(() {
      _busy = true;
      _latest.clear();
      _result = null;
      _notice = null;
    });
    final session = await _capture(request);
    if (session == null) return;
    for (final metric in WithingsMetric.values) {
      if (!await _stillCurrent(request, session)) return;
      final result = await _service.read(metric, days);
      if (!await _stillCurrent(request, session)) return;
      setState(() {
        _latest[metric] = result;
        if (metric == _metric) _result = result;
      });
    }
    if (!await _stillCurrent(request, session)) return;
    setState(() => _busy = false);
  }

  Future<void> _grant() async {
    if (_busy || !_metric.needsOptionalGrant) return;
    final metric = _metric;
    final request = ++_request;
    setState(() {
      _result = null;
      _latest.remove(metric);
      _busy = true;
      _notice = null;
    });
    final session = await _capture(request);
    if (session == null) return;
    if (!mounted) return;
    final proceed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Allow ${metric.label.toLowerCase()}?'),
        content: Text(
          'Tabs can read ${metric.label.toLowerCase()} from Health Connect '
          'to show recent records written by the Withings app on this device. '
          'This is optional. This readings view does not upload, share, '
          'save or send these measurements to AI. You can revoke access '
          'in Health Connect at any time.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Not now'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Continue'),
          ),
        ],
      ),
    );
    if (!await _stillCurrent(request, session)) return;
    if (proceed != true) {
      setState(() {
        _busy = false;
        _result = const WithingsReadResult(WithingsReadStatus.permission);
      });
      return;
    }
    final requested = await _service.requestOptionalPermission(metric);
    if (!await _stillCurrent(request, session)) return;
    setState(() {
      _busy = false;
      _notice = requested
          ? 'Tap Read selected measurement to check access and data.'
          : 'The request could not finish. Try again in Health Connect.';
      _result = requested
          ? null
          : const WithingsReadResult(WithingsReadStatus.permission);
    });
  }

  Future<void> _settings() async {
    try {
      await _healthConnect.openHealthConnectSettings();
    } catch (_) {
      if (mounted) {
        setState(() => _notice = 'Open Health Connect in your phone settings.');
      }
    }
  }

  void _resetSelection(VoidCallback change, {bool clear = false}) {
    if (_busy) return;
    setState(() {
      ++_request;
      change();
      if (clear) _latest.clear();
      _result = _latest[_metric];
      _notice = null;
    });
  }

  String _statusText(WithingsReadResult result) => switch (result.status) {
        WithingsReadStatus.permission =>
          'Health Connect has not granted access to this measurement.',
        WithingsReadStatus.unavailable =>
          'This reading could not be checked. Try again in Tabs.',
        WithingsReadStatus.limit =>
          'There are too many records to read safely. Try the 7-day range.',
        WithingsReadStatus.ready => result.readings.isEmpty
            ? 'No records written by Withings in the selected range. '
                'Check the Withings app, export settings and health permissions.'
            : '${result.readings.length} readings from Withings',
      };

  String _format(WithingsReading reading, WithingsMetric metric) {
    String number(double value) {
      if (value == value.truncateToDouble()) return value.toStringAsFixed(0);
      return value.toStringAsFixed(2);
    }

    final second = reading.second;
    if (second != null) {
      return '${number(reading.value)}/${number(second)} ${metric.unit}';
    }
    return '${number(reading.value)} ${metric.unit}';
  }

  Widget _metricGroup(String label, List<WithingsMetric> metrics) => Card(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: Text(label, style: Theme.of(context).textTheme.titleMedium),
            ),
            for (final metric in metrics)
              ListTile(
                dense: true,
                title: Text(metric.label),
                subtitle: Text(_latest[metric] == null
                    ? 'Not checked'
                    : _latest[metric]!.readings.isNotEmpty
                        ? _format(_latest[metric]!.readings.first, metric)
                        : switch (_latest[metric]!.status) {
                            WithingsReadStatus.ready => 'No exported readings',
                            WithingsReadStatus.permission => 'Access not granted',
                            WithingsReadStatus.unavailable => 'Unavailable',
                            WithingsReadStatus.limit => 'Range too large',
                          }),
                trailing: const Icon(Icons.chevron_right),
                selected: _metric == metric,
                onTap: _busy
                    ? null
                    : () => _resetSelection(() => _metric = metric),
              ),
          ],
        ),
      );

  Widget _header() {
    final result = _result;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Withings via Health Connect',
            style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 8),
        const Text(
          'In Withings, open Profile → Settings → Export health data to '
          'Health Connect. Enable the categories you want to share. '
          'Accounts created on or after October 13, 2026 may need Withings+ '
          'to export. This view is read-only, not a direct Withings account link.',
        ),
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Skeletal muscle mass',
                    style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 4),
                const Text(
                  'Not available through Health Connect. Skeletal muscle mass '
                  'and skeletal muscle index cannot be substituted with '
                  'lean body mass or bone mass.',
                ),
              ],
            ),
          ),
        ),
        ExpansionTile(
          title: const Text('Other unavailable Withings measurements'),
          children: const [
            ListTile(title: Text('Total muscle mass / fat mass (kg)'),
                subtitle: Text('No exact supported record in this integration.')),
            ListTile(title: Text('Nerve Response Score / Electrodermal Assessment'),
                subtitle: Text('No supported source record; these are distinct measurements.')),
            ListTile(title: Text('Continuous temperature average'),
                subtitle: Text('Not interchangeable with a body temperature point reading.')),
            ListTile(title: Text('Wide Sounds (stethoscope)'),
                subtitle: Text('Not transferred to Tabs by this integration.')),
          ],
        ),
        const SizedBox(height: 8),
        const Text(
          'Only records actually written by the Withings app appear here. '
          'These selected measurements are displayed on this device and '
          'are not added to other Tabs records, AI, reports or sharing.',
        ),
        const SizedBox(height: 16),
        SegmentedButton<int>(
          segments: const [
            ButtonSegment(value: 7, label: Text('7 days')),
            ButtonSegment(value: 30, label: Text('30 days')),
          ],
          selected: {_days},
          onSelectionChanged: _busy
              ? null
              : (value) => _resetSelection(() => _days = value.single, clear: true),
        ),
        const SizedBox(height: 8),
        OutlinedButton(
          key: const ValueKey('read_all_withings_measurements'),
          onPressed: _busy ? null : _readAll,
          child: const Text('Read available measurements'),
        ),
        if (_latest.length > 1) ...[
          _metricGroup('Body measurements · Withings', const [
            WithingsMetric.weight, WithingsMetric.height,
            WithingsMetric.bodyFat, WithingsMetric.leanBodyMass,
            WithingsMetric.boneMass, WithingsMetric.bmr,
          ]),
          _metricGroup('Vitals · Withings', const [
            WithingsMetric.bloodPressure, WithingsMetric.restingHeartRate,
            WithingsMetric.hrv, WithingsMetric.respiratoryRate,
            WithingsMetric.bodyTemperature,
          ]),
        ],
        const SizedBox(height: 8),
        Text('Selected measurement', style: Theme.of(context).textTheme.titleMedium),
        DropdownButton<WithingsMetric>(
          key: const ValueKey('withings_metric'),
          isExpanded: true,
          value: _metric,
          items: [
            for (final metric in WithingsMetric.values)
              DropdownMenuItem(value: metric, child: Text(metric.label)),
          ],
          onChanged: _busy
              ? null
              : (value) {
                  if (value != null) _resetSelection(() => _metric = value);
                },
        ),
        const SizedBox(height: 16),
        FilledButton(
          key: const ValueKey('read_withings_measurement'),
          onPressed: _busy ? null : _read,
          child: Text(_busy ? 'Checking…' : 'Read selected measurement'),
        ),
        if (_notice != null) Text(_notice!),
        if (result != null) ...[
          const SizedBox(height: 12),
          Text(_statusText(result),
              key: const ValueKey('withings_read_status')),
          if (result.status == WithingsReadStatus.permission &&
              _metric.needsOptionalGrant)
            OutlinedButton(
              key: const ValueKey('withings_optional_permission'),
              onPressed: _busy ? null : _grant,
              child: Text('Allow ${_metric.label.toLowerCase()}'),
            ),
          if (result.readings.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text('Latest reading',
                style: Theme.of(context).textTheme.titleMedium),
            Text(_format(result.readings.first, _metric),
                style: Theme.of(context).textTheme.headlineMedium),
            if (result.readings.length > 1 &&
                _metric != WithingsMetric.bloodPressure &&
                result.readings.first.timeMs != result.readings.last.timeMs)
              Text('Change, oldest to latest: '
                  '${(result.readings.first.value - result.readings.last.value).toStringAsFixed(2)} '
                  '${_metric.unit}'),
            const SizedBox(height: 12),
            Text('Reading history · Withings',
                style: Theme.of(context).textTheme.titleMedium),
          ],
        ],
        TextButton(
          onPressed: _busy ? null : _settings,
          child: const Text('Manage Health Connect permissions'),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_healthConnect.isIOS) {
      return Scaffold(
        appBar: AppBar(title: const Text('Connected Data')),
        body: const Padding(
          padding: EdgeInsets.all(16),
          child: Text('No source-specific providers are available on this phone yet.'),
        ),
      );
    }
    final readings = _result?.readings ?? const <WithingsReading>[];
    return Scaffold(
      backgroundColor: NotelColors.palette.background,
      appBar: AppBar(title: const Text('Connected Data')),
      body: SafeArea(
        child: ListView.builder(
          padding: const EdgeInsets.all(16),
          itemCount: 1 + readings.length,
          itemBuilder: (context, index) {
            if (index == 0) return _header();
            final reading = readings[index - 1];
            final time = DateTime.fromMillisecondsSinceEpoch(reading.timeMs);
            final l = MaterialLocalizations.of(context);
            return ListTile(
              title: Text(_format(reading, _metric)),
              subtitle: Text(
                '${l.formatMediumDate(time)} · ${l.formatTimeOfDay(TimeOfDay.fromDateTime(time))}',
              ),
            );
          },
        ),
      ),
    );
  }
}
