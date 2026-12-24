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
  bool _detail = false;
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

  // Keep canonical HC SI values intact; follow existing Tabs profile and
  // Key Metrics display convention (lb, ft/in) without inventing a setting.
  double _displayValue(double value, WithingsMetric metric) => switch (metric) {
    WithingsMetric.weight || WithingsMetric.boneMass || WithingsMetric.leanBodyMass =>
      value / 0.45359237,
    WithingsMetric.height => value / 2.54,
    _ => value,
  };

  String _displayUnit(WithingsMetric metric) => switch (metric) {
    WithingsMetric.weight || WithingsMetric.boneMass || WithingsMetric.leanBodyMass => 'lb',
    WithingsMetric.height => 'in',
    _ => metric.unit,
  };

  String _number(double value) => value == value.truncateToDouble()
      ? value.toStringAsFixed(0) : value.toStringAsFixed(2);

  String _format(WithingsReading reading, WithingsMetric metric) {
    final value = _displayValue(reading.value, metric);
    final second = reading.second;
    if (second != null) {
      return '${_number(value)}/${_number(second)} ${_displayUnit(metric)}';
    }
    if (metric == WithingsMetric.height) {
      final rounded = double.parse(value.toStringAsFixed(2));
      final feet = (rounded / 12).floor();
      return '$feet ft ${_number(rounded - feet * 12)} in';
    }
    return '${_number(value)} ${_displayUnit(metric)}';
  }

  String _readingDate(WithingsReading reading) {
    final time = DateTime.fromMillisecondsSinceEpoch(reading.timeMs);
    final l = MaterialLocalizations.of(context);
    return '${l.formatMediumDate(time)} · ${l.formatTimeOfDay(TimeOfDay.fromDateTime(time))}';
  }

  String _cardStatus(WithingsReadResult? result) {
    if (result == null) return 'Not checked';
    return switch (result.status) {
      WithingsReadStatus.ready => 'No exported readings',
      WithingsReadStatus.permission => 'Access not granted',
      WithingsReadStatus.unavailable => 'Unavailable',
      WithingsReadStatus.limit => 'Range too large',
    };
  }

  IconData _metricIcon(WithingsMetric metric) => switch (metric) {
    WithingsMetric.weight => Icons.monitor_weight_outlined,
    WithingsMetric.height => Icons.height,
    WithingsMetric.boneMass => Icons.accessibility_new,
    WithingsMetric.leanBodyMass => Icons.fitness_center,
    WithingsMetric.bodyFat => Icons.percent,
    WithingsMetric.bodyTemperature => Icons.thermostat_outlined,
    WithingsMetric.bloodPressure => Icons.favorite_border,
    WithingsMetric.restingHeartRate => Icons.monitor_heart_outlined,
    WithingsMetric.hrv => Icons.show_chart,
    WithingsMetric.respiratoryRate => Icons.air,
    WithingsMetric.bmr => Icons.local_fire_department_outlined,
  };

  void _openMetric(WithingsMetric metric) {
    _resetSelection(() { _metric = metric; _detail = true; });
  }

  void _backToDashboard() {
    if (_busy) {
      ++_request;
      _busy = false;
    }
    setState(() { _detail = false; _result = null; _notice = null; });
  }

  Widget _metricCard(WithingsMetric metric) {
    final data = _latest[metric];
    final reading = data?.readings.isNotEmpty == true ? data!.readings.first : null;
    final text = Theme.of(context).textTheme;
    final colors = Theme.of(context).colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: colors.outlineVariant),
      ),
      child: InkWell(
        key: ValueKey('withings_card_${metric.name}'),
        borderRadius: BorderRadius.circular(18),
        onTap: _busy ? null : () => _openMetric(metric),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Icon(_metricIcon(metric), color: colors.primary, size: 23),
                const Spacer(),
                Icon(Icons.chevron_right, size: 18, color: colors.onSurfaceVariant),
              ]),
              const SizedBox(height: 8),
              Text(metric.label, style: text.titleSmall),
              const SizedBox(height: 5),
              Text(reading == null ? '—' : _format(reading, metric),
                  style: text.headlineSmall?.copyWith(fontWeight: FontWeight.bold)),
              const SizedBox(height: 4),
              Text(reading == null ? _cardStatus(data) : _readingDate(reading),
                  style: text.bodySmall),
            ],
          ),
        ),
      ),
    );
  }

  Widget _metricGroup(String label, List<WithingsMetric> metrics) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.only(top: 16, bottom: 9),
        child: Text(label, style: Theme.of(context).textTheme.titleMedium),
      ),
      LayoutBuilder(builder: (context, constraints) {
        final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
        final columns = constraints.maxWidth < 320 || scale > 1.25 ? 1 : 2;
        final width = (constraints.maxWidth - (columns - 1) * 10) / columns;
        return Wrap(
          spacing: 10, runSpacing: 10,
          children: [
            for (final metric in metrics)
              SizedBox(width: width, child: _metricCard(metric)),
          ],
        );
      }),
    ],
  );

  void _showHelp() => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (context) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('About Withings data', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 12),
            if (!_latest.values.any((r) => r.readings.isNotEmpty))
              const Text('If Withings readings are missing, confirm access in Health Connect. '
                  'Only if Withings is not linked, open Withings → Profile → Settings → '
                  'Export health data to Health Connect. Accounts created on or after '
                  'October 13, 2026 may need Withings+ to export.'),
            const SizedBox(height: 12),
            const Text('Only actual records written by Withings appear here. This '
                'readings view is on-device, read-only, and does not add data to '
                'other Tabs records, AI, reports or sharing.'),
            const SizedBox(height: 12),
            Text('Not available through this integration', style: Theme.of(context).textTheme.titleMedium),
            const Text('Skeletal muscle mass and skeletal muscle index are distinct '
                'from lean body mass and bone mass. Total muscle mass and fat mass '
                '(kg), Nerve Response Score and Electrodermal Assessment, continuous '
                'temperature average and Wide Sounds are not supported source records.'),
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('Done')),
          ],
        ),
      ),
    ),
  );

  Widget _range() => SegmentedButton<int>(
    segments: const [
      ButtonSegment(value: 7, label: Text('7 days')),
      ButtonSegment(value: 30, label: Text('30 days')),
    ],
    selected: {_days},
    onSelectionChanged: _busy ? null
        : (value) => _resetSelection(() => _days = value.single, clear: true),
  );

  Widget _dashboard() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(children: [
            Icon(Icons.health_and_safety_outlined, color: Theme.of(context).colorScheme.primary, size: 28),
            const SizedBox(width: 10),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Withings via Health Connect', style: Theme.of(context).textTheme.titleMedium),
              Text(_busy ? 'Checking…' : _latest.values.any((r) => r.readings.isNotEmpty)
                  ? 'Withings readings found' : _latest.isEmpty ? 'Not checked' :
                      _latest.values.any((r) => r.status != WithingsReadStatus.ready)
                          ? 'Some readings could not be checked' : 'No exported readings',
                  style: Theme.of(context).textTheme.bodySmall),
            ])),
            IconButton(onPressed: _showHelp, icon: const Icon(Icons.info_outline), tooltip: 'Source and data privacy'),
          ]),
        ),
      ),
      const SizedBox(height: 12),
      _range(),
      const SizedBox(height: 8),
      FilledButton.icon(
        key: const ValueKey('read_all_withings_measurements'),
        onPressed: _busy ? null : _readAll,
        icon: const Icon(Icons.refresh),
        label: Text(_busy ? 'Checking…' : 'Refresh readings'),
      ),
      if (_notice != null) Text(_notice!),
      _metricGroup('Body measurements · Withings', const [
        WithingsMetric.weight, WithingsMetric.height, WithingsMetric.bodyFat,
        WithingsMetric.leanBodyMass, WithingsMetric.boneMass, WithingsMetric.bmr,
      ]),
      const SizedBox(height: 10),
      Card(
        margin: EdgeInsets.zero,
        child: ListTile(
          leading: const Icon(Icons.fitness_center),
          title: const Text('Skeletal muscle mass'),
          subtitle: const Text('Not available through Health Connect'),
          trailing: const Icon(Icons.info_outline),
          onTap: _showHelp,
        ),
      ),
      _metricGroup('Vitals · Withings', const [
        WithingsMetric.bloodPressure, WithingsMetric.restingHeartRate, WithingsMetric.hrv,
        WithingsMetric.respiratoryRate, WithingsMetric.bodyTemperature,
      ]),
      const SizedBox(height: 12),
      OutlinedButton.icon(onPressed: _showHelp, icon: const Icon(Icons.info_outline),
        label: const Text('Data availability & privacy')),
    ],
  );

  Widget _detailHeader() {
    final result = _result;
    final text = Theme.of(context).textTheme;
    final observed = result?.readings.expand((r) => [r.value, if (r.second != null) r.second!]).toList() ?? <double>[];
    final chartMin = observed.isEmpty ? null : observed.reduce((a,b) => a < b ? a : b);
    final chartMax = observed.isEmpty ? null : observed.reduce((a,b) => a > b ? a : b);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(_metric.label, style: text.titleLarge),
        const SizedBox(height: 4),
        Text('Withings via Health Connect', style: text.bodySmall),
        const SizedBox(height: 16),
        _range(),
        const SizedBox(height: 8),
        if (result == null || result.readings.isEmpty)
          FilledButton(
            key: const ValueKey('read_withings_measurement'),
            onPressed: _busy ? null : _read,
            child: Text(_busy ? 'Checking…' : 'Read selected measurement'),
          )
        else
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              key: const ValueKey('read_withings_measurement'),
              onPressed: _busy ? null : _read,
              icon: const Icon(Icons.refresh),
              label: const Text('Refresh reading'),
            ),
          ),
        if (_notice != null) Text(_notice!),
        if (result != null) ...[
          Text(_statusText(result), key: const ValueKey('withings_read_status')),
          if (result.status == WithingsReadStatus.permission && _metric.needsOptionalGrant)
            OutlinedButton(
              key: const ValueKey('withings_optional_permission'),
              onPressed: _busy ? null : _grant,
              child: Text('Allow ${_metric.label.toLowerCase()}'),
            ),
          if (result.readings.isNotEmpty) ...[
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Latest reading', style: text.titleMedium),
                  Text(_format(result.readings.first, _metric), style: text.headlineMedium),
                  Text(_readingDate(result.readings.first), style: text.bodySmall),
                  if (result.readings.length > 1 && _metric != WithingsMetric.bloodPressure &&
                      result.readings.first.timeMs != result.readings.last.timeMs)
                    Text('Change, oldest to latest: '
                        '${_displayValue(result.readings.first.value - result.readings.last.value, _metric).toStringAsFixed(2)} '
                        '${_displayUnit(_metric)}'),
                ]),
              ),
            ),
            if (result.readings.length > 1) ...[
              const SizedBox(height: 8),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('Observed readings', style: text.titleMedium),
                    Text('Each dot is a recorded measurement. No estimated points.', style: text.bodySmall),
                    if (_metric == WithingsMetric.bloodPressure)
                      Text('Purple: systolic · secondary color: diastolic', style: text.bodySmall),
                    Text('Units: ${_displayUnit(_metric)}', style: text.bodySmall),
                    const SizedBox(height: 12),
                    Semantics(
                      label: 'Chart of ${result.readings.length} recorded observations, see reading history for exact values.',
                      child: SizedBox(
                        width: double.infinity, height: 130,
                        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: Column(mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                Text(chartMax == null ? '' : _displayValue(chartMax, _metric).toStringAsFixed(2), style: text.bodySmall),
                                Text(chartMin == null ? '' : _displayValue(chartMin, _metric).toStringAsFixed(2), style: text.bodySmall),
                              ]),
                          ),
                          Expanded(child: CustomPaint(key: const ValueKey('withings_observed_chart'), painter: _ObservedPoints(
                            result.readings,
                            Theme.of(context).colorScheme.primary,
                            Theme.of(context).colorScheme.tertiary,
                            Theme.of(context).colorScheme.outlineVariant,
                          ))),
                        ]),
                      ),
                    ),
                    Text('${_readingDate(result.readings.last)} – ${_readingDate(result.readings.first)}',
                      style: text.bodySmall),
                  ]),
                ),
              ),
            ],
            const SizedBox(height: 12),
            Text('Reading history · Withings', style: text.titleMedium),
          ],
        ],
        TextButton(onPressed: _busy ? null : _settings,
          child: const Text('Manage Health Connect permissions')),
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
    final readings = _detail ? (_result?.readings ?? const <WithingsReading>[]) : const <WithingsReading>[];
    return PopScope<void>(
      canPop: !_detail,
      onPopInvokedWithResult: (didPop, _) { if (!didPop && _detail) _backToDashboard(); },
      child: Scaffold(
      backgroundColor: NotelColors.palette.background,
      appBar: AppBar(
        leading: _detail ? BackButton(onPressed: _backToDashboard) : null,
        title: const Text('Connected Data'),
        actions: [IconButton(onPressed: _showHelp, icon: const Icon(Icons.help_outline), tooltip: 'Data availability and privacy')],
      ),
      body: SafeArea(
        child: ListView.builder(
          key: ValueKey(_detail ? 'withings_detail' : 'withings_dashboard'),
          padding: const EdgeInsets.all(16),
          itemCount: 1 + readings.length,
          itemBuilder: (context, index) {
            if (index == 0) return _detail ? _detailHeader() : _dashboard();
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
    ));
  }
}

class _ObservedPoints extends CustomPainter {
  const _ObservedPoints(this.points, this.color, this.pairedColor, this.axis);
  final List<WithingsReading> points;
  final Color color, pairedColor, axis;

  @override
  void paint(Canvas canvas, Size size) {
    if (points.isEmpty || size.width < 16 || size.height < 16) return;
    final values = points.expand((p) => [p.value, if (p.second != null) p.second!]);
    final minimum = values.reduce((a,b) => a < b ? a : b);
    final maximum = values.reduce((a,b) => a > b ? a : b);
    final start = points.last.timeMs;
    final end = points.first.timeMs;
    final left = 8.0, top = 8.0, right = size.width - 8.0, bottom = size.height - 8.0;
    final grid = Paint()..color = axis..strokeWidth = 1;
    for (final f in [0.0, 0.5, 1.0]) {
      final y = top + (bottom-top)*f;
      canvas.drawLine(Offset(left,y), Offset(right,y), grid);
    }
    for (final point in points) {
      final x = start == end ? (left+right)/2 :
          left + (right-left)*(point.timeMs-start)/(end-start);
      double y(double v) => minimum == maximum ? (top+bottom)/2 :
          bottom - (bottom-top)*(v-minimum)/(maximum-minimum);
      canvas.drawCircle(Offset(x,y(point.value)), 3.5, Paint()..color = color);
      if (point.second != null) {
        canvas.drawCircle(Offset(x,y(point.second!)), 3.5, Paint()..color = pairedColor);
      }
    }
  }

  @override
  bool shouldRepaint(_ObservedPoints oldDelegate) =>
      oldDelegate.points != points || oldDelegate.color != color ||
      oldDelegate.pairedColor != pairedColor || oldDelegate.axis != axis;
}
