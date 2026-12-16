import 'package:http/http.dart' as http;
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/support_report/breadcrumbs.dart';
import 'package:tabs_lab/src/data/support_report/report_queue.dart';
import 'package:tabs_lab/src/data/support_report/report_sender.dart';
import 'package:tabs_lab/src/data/support_report/support_reporter.dart';

/// In-memory support_report/ files. [throwOnWrite] simulates a broken
/// disk (the reporter must swallow it).
class MemoryReportFiles implements ReportFiles {
  final Map<String, String> files = {};
  bool throwOnWrite = false;
  bool throwOnRead = false;

  @override
  Future<String?> read(String name) async {
    if (throwOnRead) throw StateError('disk read exploded');
    return files[name];
  }

  @override
  Future<void> write(String name, String content) async {
    if (throwOnWrite) throw StateError('disk write exploded');
    files[name] = content;
  }

  @override
  Future<void> delete(String name) async => files.remove(name);
}

/// A SettingsStore over a plain map.
SettingsStore memorySettings([Map<String, String>? backing]) {
  final m = backing ?? <String, String>{};
  return SettingsStore.withStorage(
    read: (k) async => m[k],
    write: (k, v) async => m[k] = v,
    delete: (k) async => m.remove(k),
  );
}

/// A reporter over memory files and a fake diag endpoint, installed as
/// [SupportReporter.instance]. Platform is android so builds are valid
/// on the test host.
SupportReporter installTestReporter({
  MemoryReportFiles? files,
  http.Client Function()? client,
  DateTime Function()? now,
  bool Function()? recentResponse,
  int Function()? pendingWrites,
  Map<String, String>? settings,
  int Function()? crumbClock,
}) {
  final r = SupportReporter(
    files: files ?? MemoryReportFiles(),
    sender: ReportSender(newClient: client),
    settings: memorySettings(settings),
    now: now,
    recentResponse: recentResponse ?? () => false,
    pendingWrites: pendingWrites ?? () => 0,
    crumbs: crumbClock == null ? null : Breadcrumbs(nowMs: crumbClock),
    platform: 'android',
  );
  SupportReporter.instance = r;
  return r;
}

/// Restores a fresh default reporter (memory-backed so nothing touches
/// a platform channel).
void resetReporter() => installTestReporter();
