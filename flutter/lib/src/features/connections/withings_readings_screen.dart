import 'package:flutter/material.dart';

import '../../data/health_connect_service.dart';
import '../../data/session_store.dart';
import '../../data/withings_health_connect_service.dart';
import '../../theme/notel_colors.dart';



/// The Withings display deliberately has no persisted data or cloud endpoint.
/// Every read is an explicit interaction and the result is bound to the
/// authenticated account/generation and the foreground screen instance.
class WithingsMetricDetailScreen extends StatefulWidget {
  const WithingsMetricDetailScreen({
    super.key,
    required this.metric,
    required this.owner,
    this.sessions,
    this.readingsService,
    this.healthConnectService,
  });

  final WithingsMetric metric;
  final WithingsOwnerStamp owner;
  final SessionStore? sessions;
  final WithingsHealthConnectService? readingsService;
  final HealthConnectService? healthConnectService;

  @override
  State<WithingsMetricDetailScreen> createState() => _WithingsReadingsScreenState();
}

class _WithingsReadingsScreenState extends State<WithingsMetricDetailScreen>
    with WidgetsBindingObserver {
  late final SessionStore _sessions = widget.sessions ?? SessionStore();
  late final WithingsHealthConnectService _service =
      widget.readingsService ?? WithingsHealthConnectService();
  late final HealthConnectService _healthConnect =
      widget.healthConnectService ?? HealthConnectService();

  WithingsMetric get _metric => widget.metric;
  int _days = 7;
  int _request = 0;
  bool _busy = false;

  WithingsReadResult? _result;

  String? _notice;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted) _read(); });
  }

  @override
  void dispose() {
    ++_request;
    _result = null;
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
            _notice = null;
      });
    }
  }

  Future<WithingsOwnerStamp?> _session() => readWithingsOwner(_sessions);

  Future<WithingsOwnerStamp?> _capture(int request) async {
    final session = await _session();
    if (!mounted || request != _request) return null;
    if (session == null || widget.owner != session) {
      setState(() {
        _result = null;
            _busy = false;
        _notice = 'Sign in with a verified account and reopen this screen.';
      });
      return null;
    }
    return session;
  }

  Future<bool> _stillCurrent(int request, WithingsOwnerStamp session) async {
    final current = await _session();
    if (!mounted || request != _request) return false;
    if (current != session) {
      setState(() {
        _result = null;
            _busy = false;
        _notice = 'The account changed. Reopen this screen to continue.';
      });
      return false;
    }
    return true;
  }

  Future<void> _read() async {
    if (_busy || _healthConnect.isIOS || !withingsAdditionalMetrics.contains(_metric)) return;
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
    });
  }

  Future<void> _grant() async {
    if (_busy || !_metric.needsOptionalGrant) return;
    final metric = _metric;
    final request = ++_request;
    setState(() {
      _result = null;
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

  void _resetRange(int days) {
    if (_busy) return;
    setState(() { _days = days; _result = null; _notice = null; });
    _read();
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

  String _format(WithingsReading reading, WithingsMetric metric) =>
      '${withingsNumber(withingsDisplayValue(reading.value, metric))} ${withingsDisplayUnit(metric)}';

  String _readingDate(WithingsReading reading) {
    final time = DateTime.fromMillisecondsSinceEpoch(reading.timeMs);
    final l = MaterialLocalizations.of(context);
    return '${l.formatMediumDate(time)} · ${l.formatTimeOfDay(TimeOfDay.fromDateTime(time))}';
  }

  Widget _range() => SegmentedButton<int>(
    segments: const [
      ButtonSegment(value: 7, label: Text('7 days')),
      ButtonSegment(value: 30, label: Text('30 days')),
    ],
    selected: {_days},
    onSelectionChanged: _busy ? null
        : (value) => _resetRange(value.single),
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
                        '${withingsDisplayDelta(result.readings.first.value - result.readings.last.value, _metric).toStringAsFixed(2)} '
                        '${withingsDisplayUnit(_metric)}'),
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
                    Text('Units: ${withingsDisplayUnit(_metric)}', style: text.bodySmall),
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
                                Text(chartMax == null ? '' : withingsDisplayValue(chartMax, _metric).toStringAsFixed(2), style: text.bodySmall),
                                Text(chartMin == null ? '' : withingsDisplayValue(chartMin, _metric).toStringAsFixed(2), style: text.bodySmall),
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
    if (_healthConnect.isIOS || !withingsAdditionalMetrics.contains(_metric)) {
      return Scaffold(appBar: AppBar(title: const Text('Key Metrics')),
        body: const Center(child: Text('Measurement unavailable.')));
    }
    final readings = _result?.readings ?? const <WithingsReading>[];
    return Scaffold(
      backgroundColor: NotelColors.palette.background,
      appBar: AppBar(title: const Text('Key Metrics')),
      body: SafeArea(
        child: ListView.builder(
          padding: const EdgeInsets.all(16),
          itemCount: 1 + readings.length,
          itemBuilder: (context, index) {
            if (index == 0) return _detailHeader();
            final reading = readings[index - 1];
            return ListTile(
              title: Text(_format(reading, _metric)),
              subtitle: Text(_readingDate(reading)),
            );
          },
        ),
      ),
    );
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
