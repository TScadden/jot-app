import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/labs_ai_integration_api.dart';
import 'package:tabs_lab/src/data/labs_api.dart';
import 'package:tabs_lab/src/data/labs_integration_copy.dart';
import 'package:tabs_lab/src/data/labs_models.dart';
import 'package:tabs_lab/src/features/tools/labs_strings.dart';
import 'package:tabs_lab/src/features/tools/labs_widgets.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

/// Labs AI Integration (SPEC §3c) — the MCP people section:
/// "People who can pull your lab results" (Juno I-15…I-27).
///
/// The Labs screen renders this section ONLY when GET
/// /api/labs/ai-features reports `mcp_delegates: true` — the
/// delegate surface stays dark with the server flag.
///
/// State discipline (SPEC §3c): state changes render ONLY after
/// server confirmation. A successful add/revoke re-reads the
/// grant list from the server before the success message shows;
/// a failed add/revoke shows no success message and leaves the
/// prior state on screen. Adding a person IS the activation:
/// the I-20 disclosure is shown, naming the person, BEFORE the
/// activating I-21 tap (ruling condition F-INT-4).
class LabsMcpPeopleSection extends StatefulWidget {
  final LabsApi api;
  const LabsMcpPeopleSection({super.key, required this.api});

  @override
  State<LabsMcpPeopleSection> createState() => _LabsMcpPeopleSectionState();
}

class _LabsMcpPeopleSectionState extends State<LabsMcpPeopleSection> {
  List<McpGrant>? _grants;
  bool _loadFailed = false;
  bool _busy = false;

  /// The person resolved by lookup, awaiting the activating tap
  /// on the disclosure view. Null = the list/entry view.
  McpGrantLookup? _pendingLookup;

  /// Server error text for a failed lookup/add/revoke (the
  /// server's own plain message — Juno ruled no string for the
  /// lookup errors). Never a success message.
  String? _errorText;

  /// I-26 / I-27, set only after a server-confirmed change.
  String? _confirmationText;

  final TextEditingController _tagController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _tagController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final grants = await widget.api.mcpGrants();
      if (!mounted) return;
      setState(() {
        _grants = grants;
        _loadFailed = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadFailed = true);
    }
  }

  List<McpGrant> get _activeGrants =>
      (_grants ?? const []).where((g) => g.isActive).toList();

  Future<void> _lookup() async {
    final tag = _tagController.text.trim();
    if (tag.isEmpty || _busy) return;
    setState(() {
      _busy = true;
      _errorText = null;
      _confirmationText = null;
    });
    try {
      final lookup = await widget.api.lookupMcpGrant(tag);
      if (!mounted) return;
      setState(() {
        _pendingLookup = lookup;
        _busy = false;
      });
    } on LabsIntegrationException catch (e) {
      if (!mounted) return;
      setState(() {
        _errorText = e.serverMessage ?? LabsCopy.loadFailed;
        _busy = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _errorText = LabsCopy.loadFailed;
        _busy = false;
      });
    }
  }

  Future<void> _add() async {
    final lookup = _pendingLookup;
    if (lookup == null || _busy) return;
    setState(() {
      _busy = true;
      _errorText = null;
    });
    try {
      await widget.api.addMcpGrant(lookup.tag);
      // Server-confirmed state only: re-read the list, THEN
      // show I-26.
      final grants = await widget.api.mcpGrants();
      if (!mounted) return;
      setState(() {
        _grants = grants;
        _pendingLookup = null;
        _tagController.clear();
        _confirmationText =
            LabsIntegrationCopy.mcpAdded(lookup.displayName);
        _busy = false;
      });
    } on LabsIntegrationException catch (e) {
      if (!mounted) return;
      // No success message; the disclosure view (prior state)
      // stays on screen.
      setState(() {
        _errorText = e.serverMessage ?? LabsCopy.loadFailed;
        _busy = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _errorText = LabsCopy.loadFailed;
        _busy = false;
      });
    }
  }

  Future<void> _revoke(McpGrant grant) async {
    final name = grant.displayName;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: NotelColors.surface,
        content: Text(LabsIntegrationCopy.mcpRevokeBody(name),
            style: TextStyle(color: NotelColors.textPrimary)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text(LabsIntegrationCopy.mcpKeepAccess),
          ),
          TextButton(
            key: const ValueKey('labs_mcp_revoke_confirm'),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(LabsIntegrationCopy.mcpRemoveButton(name),
                style: TextStyle(color: NotelColors.error)),
          ),
        ],
      ),
    );
    if (ok != true || !mounted || _busy) return;
    setState(() {
      _busy = true;
      _errorText = null;
      _confirmationText = null;
    });
    try {
      await widget.api.revokeMcpGrant(grant.delegateUserId);
      // Server-confirmed state only: re-read the list, THEN
      // show I-27.
      final grants = await widget.api.mcpGrants();
      if (!mounted) return;
      setState(() {
        _grants = grants;
        _confirmationText = LabsIntegrationCopy.mcpRemoved(name);
        _busy = false;
      });
    } on LabsIntegrationException catch (e) {
      if (!mounted) return;
      setState(() {
        _errorText = e.serverMessage ?? LabsCopy.loadFailed;
        _busy = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _errorText = LabsCopy.loadFailed;
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const LabSectionLabel(LabsIntegrationCopy.mcpSectionTitle),
        LabCard(
          padding: const EdgeInsets.all(16),
          child: _pendingLookup != null ? _disclosure() : _list(),
        ),
      ],
    );
  }

  Widget _list() {
    if (_loadFailed) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(LabsCopy.loadFailed,
              style: TextStyle(color: NotelColors.textSecondary)),
          const SizedBox(height: 8),
          TextButton(onPressed: _load, child: const Text(LabsCopy.retry)),
        ],
      );
    }
    final grants = _grants;
    if (grants == null) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 8),
        child: LinearProgressIndicator(),
      );
    }
    final active = _activeGrants;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          active.isEmpty
              ? LabsIntegrationCopy.mcpSharingOff
              : LabsIntegrationCopy.mcpSharingOn,
          style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: NotelColors.textPrimary),
        ),
        for (final g in active) ...[
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(LabsIntegrationCopy.mcpGrantRow(g.displayName),
                        style: TextStyle(
                            fontSize: 13.5,
                            color: NotelColors.textPrimary)),
                    if (g.lastPulledAt != null)
                      Text(
                        LabsIntegrationCopy.mcpLastPulled(
                            formatLabDate(g.lastPulledAt!)),
                        style: TextStyle(
                            fontSize: 12,
                            color: NotelColors.textSecondary),
                      ),
                  ],
                ),
              ),
              TextButton(
                key: ValueKey('labs_mcp_remove_${g.delegateUserId}'),
                onPressed: _busy ? null : () => _revoke(g),
                child: Text(
                    LabsIntegrationCopy.mcpRemoveButton(g.displayName),
                    style: TextStyle(color: NotelColors.error)),
              ),
            ],
          ),
        ],
        if (_confirmationText != null) ...[
          const SizedBox(height: 12),
          Text(_confirmationText!,
              key: const ValueKey('labs_mcp_confirmation'),
              style: TextStyle(fontSize: 13, color: NotelColors.primary)),
        ],
        if (_errorText != null) ...[
          const SizedBox(height: 12),
          Text(_errorText!,
              key: const ValueKey('labs_mcp_error'),
              style: TextStyle(fontSize: 13, color: NotelColors.error)),
        ],
        const SizedBox(height: 16),
        TextField(
          key: const ValueKey('labs_mcp_tag_field'),
          controller: _tagController,
          decoration: const InputDecoration(
            labelText: 'Tag',
            hintText: 'Tag',
          ),
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerRight,
          child: OutlinedButton(
            key: const ValueKey('labs_mcp_lookup_button'),
            onPressed: _busy ? null : _lookup,
            child: const Text('Look up'),
          ),
        ),
      ],
    );
  }

  /// The pre-tap disclosure view (F-INT-4): I-20 in full,
  /// naming the person, BEFORE the activating I-21 tap.
  Widget _disclosure() {
    final lookup = _pendingLookup!;
    final name = lookup.displayName;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(LabsIntegrationCopy.mcpAddDisclosure(name),
            style: TextStyle(
                fontSize: 13.5,
                height: 1.45,
                color: NotelColors.textPrimary)),
        if (_errorText != null) ...[
          const SizedBox(height: 12),
          Text(_errorText!,
              key: const ValueKey('labs_mcp_error'),
              style: TextStyle(fontSize: 13, color: NotelColors.error)),
        ],
        const SizedBox(height: 16),
        SizedBox(
          width: double.infinity,
          height: 48,
          child: FilledButton(
            key: const ValueKey('labs_mcp_add_confirm'),
            onPressed: _busy ? null : _add,
            style: FilledButton.styleFrom(
              backgroundColor: NotelColors.primary,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
            child: Text(LabsIntegrationCopy.mcpAddButton(name),
                style: const TextStyle(fontWeight: FontWeight.w700)),
          ),
        ),
        const SizedBox(height: 8),
        SizedBox(
          width: double.infinity,
          height: 48,
          child: OutlinedButton(
            key: const ValueKey('labs_mcp_add_cancel'),
            onPressed: _busy
                ? null
                : () => setState(() {
                      _pendingLookup = null;
                      _errorText = null;
                    }),
            child: const Text(LabsIntegrationCopy.mcpCancel),
          ),
        ),
      ],
    );
  }
}
