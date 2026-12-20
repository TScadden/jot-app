import 'dart:io';

import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/run_file_picker.dart';
import 'package:tabs_lab/src/features/tools/run_vector_basemap.dart';

/// Opens an on-device map manager. No map is fetched automatically.
/// Returns true if the local installation changed while the dialog was open.
Future<bool> manageOfflineRunMap(
  BuildContext context, {
  LocalRunBasemapProvider? provider,
  RunFilePicker? picker,
}) async {
  final changed = ValueNotifier<bool>(false);
  try {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _OfflineRunMapDialog(
        provider: provider ?? LocalRunBasemapProvider.instance,
        picker: picker ?? RunFilePicker(),
        changed: changed,
        pickerAvailable: Platform.isAndroid || picker != null,
      ),
    );
    return changed.value;
  } finally {
    changed.dispose();
  }
}

class _OfflineRunMapDialog extends StatefulWidget {
  const _OfflineRunMapDialog({
    required this.provider, required this.picker, required this.changed,
    required this.pickerAvailable,
  });

  final LocalRunBasemapProvider provider;
  final RunFilePicker picker;
  final ValueNotifier<bool> changed;
  final bool pickerAvailable;

  @override
  State<_OfflineRunMapDialog> createState() => _OfflineRunMapDialogState();
}

class _OfflineRunMapDialogState extends State<_OfflineRunMapDialog> {
  String? _region;
  String? _notice;
  bool _busy = true;

  @override
  void initState() {
    super.initState();
    _read();
  }

  Future<void> _read() async {
    try {
      final region = await widget.provider.installedRegion();
      if (!mounted) return;
      setState(() { _region = region; _busy = false; });
    } catch (_) {
      _failure("Couldn't check the local map. You can try importing again.");
    }
  }

  void _failure(String notice) {
    if (!mounted) return;
    setState(() { _notice = notice; _busy = false; });
  }

  Future<void> _import() async {
    setState(() { _busy = true; _notice = null; });
    try {
      final picked = await widget.picker.pickRunFile();
      if (picked == null) {
        if (mounted) setState(() => _busy = false);
        return;
      }
      final name = await widget.provider.install(picked.bytes);
      if (!mounted) return;
      widget.changed.value = true;
      setState(() { _region = name; _busy = false; _notice = 'Map installed.'; });
    } on FormatException {
      _failure('Choose a compatible Tabs offline map pack under 2 MB. '
          'Your previous map was not changed.');
    } on RunPickException {
      _failure("Couldn't open the selected file. Try choosing it again.");
    } catch (_) {
      _failure("Couldn't save the offline map. Your previous map was not changed.");
    }
  }

  Future<void> _remove() async {
    setState(() { _busy = true; _notice = null; });
    try {
      await widget.provider.remove();
      if (!mounted) return;
      widget.changed.value = true;
      setState(() { _region = null; _busy = false; _notice = 'Map removed.'; });
    } catch (_) {
      _failure("Couldn't remove the offline map. Try again.");
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        title: const Text('Offline maps'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Import a Tabs offline map pack from Files. Tabs does '
                  'not send your routes or use your location to fetch maps. '
                  'Without a map for the area, you still see your route.'),
              const SizedBox(height: 12),
              if (_busy) const LinearProgressIndicator()
              else Text(_region == null ? 'No map installed' : 'Installed: $_region'),
              if (_region != null) const Text(osmRunMapAttribution),
              if (!widget.pickerAvailable)
                const Text('Importing an offline map is available on Android.'),
              if (_notice != null) ...[
                const SizedBox(height: 8),
                Semantics(liveRegion: true, child: Text(_notice!)),
              ],
            ],
          ),
        ),
        actions: [
          if (_region != null)
            TextButton(onPressed: _busy ? null : _remove, child: const Text('Remove')),
          if (widget.pickerAvailable)
            TextButton(onPressed: _busy ? null : _import, child: const Text('Import map')),
          TextButton(
            onPressed: _busy ? null : () => Navigator.of(context).pop(),
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }
}
