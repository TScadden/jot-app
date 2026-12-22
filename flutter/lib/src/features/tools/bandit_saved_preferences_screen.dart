import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/bandit_preference_store.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

class BanditSavedPreferencesScreen extends StatefulWidget {
  const BanditSavedPreferencesScreen({
    super.key,
    required this.owner,
    required this.verifyOwner,
    this.store,
    this.onOpenLegacy,
  });

  final String owner;
  final VerifyBanditPreferenceOwner verifyOwner;
  final BanditPreferenceStore? store;
  final VoidCallback? onOpenLegacy;

  @override
  State<BanditSavedPreferencesScreen> createState() =>
      _BanditSavedPreferencesScreenState();
}

class _BanditSavedPreferencesScreenState
    extends State<BanditSavedPreferencesScreen> {
  BanditPreferenceStore get _store => widget.store ?? BanditPreferenceStore.instance;
  List<BanditPreference> _items = const [];
  bool _busy = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    try {
      final prefs = await _store.read(widget.owner, verifyOwner: widget.verifyOwner);
      if (mounted) {
        setState(() {
          _items = prefs;
          _busy = false;
          _error = null;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _items = const [];
          _busy = false;
          _error = 'Could not load preferences.';
        });
      }
    }
  }

  Future<void> _update(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (_) {
      if (mounted) {
        setState(() {
          _items = const [];
          _busy = false;
          _error = 'Could not confirm your change. Reload to check what is saved.';
        });
      }
      return;
    }
    if (mounted) await _refresh();
  }

  Future<void> _edit([BanditPreference? preference]) async {
    final text = await showDialog<String>(
      context: context,
      builder: (_) => _EditPreferenceDialog(preference: preference),
    );
    if (!mounted || text == null) return;
    await _update(() => _store.save(
      widget.owner,
      text,
      id: preference?.id,
      verifyOwner: widget.verifyOwner,
    ));
  }

  Future<void> _clearAll() async {
    final agreed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Clear all preferences?'),
        content: const Text('This removes preferences from this device. Your chats stay.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Clear all'),
          ),
        ],
      ),
    );
    if (!mounted || agreed != true) return;
    await _update(() => _store.clear(widget.owner, verifyOwner: widget.verifyOwner));
  }

  @override
  Widget build(BuildContext context) {
    final enabled = !_busy && _error == null;
    return Scaffold(
      backgroundColor: NotelColors.palette.background,
      appBar: AppBar(
        backgroundColor: NotelColors.palette.background,
        title: const Text('Saved preferences'),
      ),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
          children: [
            Text(
              'Bandit uses the preferences you choose to save to tailor replies.',
              style: TextStyle(color: NotelColors.textSecondary),
            ),
            const SizedBox(height: 12),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.lock_outline, color: NotelColors.primaryText),
              title: const Text('On this device'),
              subtitle: const Text('Not synced to other devices. Included in requests to Bandit.'),
            ),
            const SizedBox(height: 16),
            Text(
              'PREFERENCES',
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                letterSpacing: 1,
                color: NotelColors.textSecondary,
              ),
            ),
            const SizedBox(height: 10),
            if (_busy) const LinearProgressIndicator(),
            if (_error case final error?) ...[
              Text(error),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: () {
                    setState(() => _busy = true);
                    _refresh();
                  },
                  child: const Text('Reload'),
                ),
              ),
            ],
            if (enabled && _items.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 14),
                child: Text('No saved preferences yet.'),
              ),
            for (final preference in _items)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: NotelColors.surface,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: NotelColors.cardBorder),
                  ),
                  child: ListTile(
                    title: Text(preference.text),
                    trailing: PopupMenuButton<String>(
                      enabled: enabled,
                      tooltip: 'Preference options',
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 'edit', child: Text('Edit')),
                        PopupMenuItem(value: 'delete', child: Text('Delete')),
                      ],
                      onSelected: (action) {
                        if (action == 'edit') {
                          _edit(preference);
                        } else {
                          _update(() => _store.delete(
                            widget.owner,
                            preference.id,
                            verifyOwner: widget.verifyOwner,
                          ));
                        }
                      },
                    ),
                  ),
                ),
              ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: enabled && _items.length < BanditPreferenceStore.maxCount
                    ? () => _edit() : null,
                icon: const Icon(Icons.add),
                label: const Text('Add a preference'),
              ),
            ),
            if (_items.length >= BanditPreferenceStore.maxCount)
              const Text('Delete a preference before adding another.'),
            if (_items.isNotEmpty) ...[
              const Divider(),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  style: TextButton.styleFrom(foregroundColor: NotelColors.error),
                  onPressed: enabled ? _clearAll : null,
                  child: const Text('Clear all preferences'),
                ),
              ),
              Text(
                'Clearing preferences doesn’t delete your chats.',
                style: TextStyle(color: NotelColors.textSecondary),
              ),
            ],
            if (widget.onOpenLegacy != null) ...[
              const Divider(),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Previous Coach memory'),
                subtitle: const Text('Review or remove older action records.'),
                trailing: const Icon(Icons.chevron_right),
                onTap: enabled ? widget.onOpenLegacy : null,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _EditPreferenceDialog extends StatefulWidget {
  const _EditPreferenceDialog({this.preference});

  final BanditPreference? preference;

  @override
  State<_EditPreferenceDialog> createState() => _EditPreferenceDialogState();
}

class _EditPreferenceDialogState extends State<_EditPreferenceDialog> {
  late final _controller = TextEditingController(text: widget.preference?.text);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final value = BanditPreferenceStore.normalizeText(_controller.text);
    return AlertDialog(
      title: Text(widget.preference == null ? 'Add a preference' : 'Edit preference'),
      content: TextField(
        autofocus: true,
        controller: _controller,
        textCapitalization: TextCapitalization.sentences,
        maxLines: 3,
        maxLength: BanditPreferenceStore.maxLength,
        decoration: const InputDecoration(hintText: 'Keep weekly recaps short'),
        onChanged: (_) => setState(() {}),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: value.isEmpty || value.length > BanditPreferenceStore.maxLength
              ? null : () => Navigator.of(context).pop(value),
          child: const Text('Save preference'),
        ),
      ],
    );
  }
}
