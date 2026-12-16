import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/wear_companion_sync.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.notel.notel.playground.flutter/wear');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final outbox = LogEntryOutbox.instance;
  const id = 'e94312fa-bea1-465d-b609-6357e77f8028';
  const spokenAt = 1796740800000;
  const text = 'Headache after lunch';
  late _Backend backend;
  late List<String> completed;
  late List<String> inbox;
  String? disk;
  late bool failWrite;

  setUp(() {
    backend = _Backend();
    completed = [];
    failWrite = false;
    disk = null;
    inbox = [
      jsonEncode({'id': id, 'text': text, 'spokenAtMs': spokenAt}),
    ];
    outbox
      ..debugReset()
      ..debugSetStore(
        read: (_) async => disk,
        write: (_, value) async {
          if (failWrite) throw StateError('simulated disk error');
          disk = value;
        },
        delete: (_) async => disk = null,
      );
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'pendingWatchNotes':
          return List<String>.of(inbox);
        case 'completeWatchNote':
          completed.add(call.arguments as String);
          return true;
        default:
          throw MissingPluginException();
      }
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    outbox.debugReset();
  });

  Future<void> drainAndSettle() async {
    await WearCompanionSync.instance.drainPendingWatchNotes(backend);
    await outbox.flush(backend);
  }

  test(
    'listener inbox drains through Quick Log with the spoken timestamp',
    () async {
      await drainAndSettle();
      final entry = backend.posts.single;
      expect(entry.id, id);
      expect(entry.body, text);
      expect(entry.manualText, text);
      expect(entry.chips, isEmpty);
      expect(entry.categoryId, '7');
      expect(entry.timestamp, spokenAt);
      expect(completed, [id]);
    },
  );

  test(
    'duplicate delivery after restart does not post a second log entry',
    () async {
      await drainAndSettle();
      expect(backend.posts, hasLength(1));
      expect(outbox.entries, isEmpty);
      outbox.debugReset();
      // Repeat the native response as if the process died before the inbox
      // completion was recorded. The Quick Log receipt must survive reload.
      await drainAndSettle();
      expect(backend.posts, hasLength(1));
      expect(outbox.entries, isEmpty);
      expect(completed, [id, id]);
    },
  );

  test('empty inbox makes no category lookup or log write', () async {
    inbox.clear();
    await WearCompanionSync.instance.drainPendingWatchNotes(backend);
    expect(backend.categoryReads, 0);
    expect(backend.posts, isEmpty);
    expect(completed, isEmpty);
    expect(disk, isNull);
  });

  test('failed staging keeps the inbox entry for retry', () async {
    failWrite = true;
    await drainAndSettle();
    expect(backend.posts, isEmpty);
    expect(completed, isEmpty);

    failWrite = false;
    await drainAndSettle();
    expect(backend.posts, hasLength(1));
    expect(completed, [id]);
  });

  test(
    'listener channel errors do not escape into lifecycle callers',
    () async {
      messenger.setMockMethodCallHandler(channel, (_) async {
        throw PlatformException(code: 'inbox_unavailable');
      });
      await expectLater(
        WearCompanionSync.instance.drainPendingWatchNotes(backend),
        completes,
      );
      expect(backend.posts, isEmpty);
    },
  );
}

class _Backend extends TabsBackend {
  final posts = <QuickLogEntry>[];
  int categoryReads = 0;

  @override
  Future<String?> readEmail() async => 'watch@example.com';

  @override
  Future<List<QuickLogCategory>?> fetchLogCategoriesOrNull() async {
    categoryReads++;
    return const [
      QuickLogCategory(
        id: '7',
        name: 'General',
        icon: '',
        colorHex: '',
        isDefault: true,
        sortOrder: 0,
      ),
    ];
  }

  // P3: the outbox flush and Daily Summary post through the observed
  // variant; route it to this fake's bool form.
  @override
  Future<WriteOutcome> postLogEntriesObserved(List<QuickLogEntry> e) async =>
      WriteOutcome.local(await postLogEntries(e));

  @override
  Future<bool> postLogEntries(List<QuickLogEntry> entries) async {
    posts.addAll(entries);
    return true;
  }
}
