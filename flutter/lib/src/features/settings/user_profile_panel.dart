import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';

import 'package:tabs_lab/src/data/analytics.dart';
import 'package:tabs_lab/src/data/common_conditions.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/medication_change_events.dart';
import 'package:tabs_lab/src/data/medications.dart';
import 'package:tabs_lab/src/data/onboarding_sync_outbox.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/text_caps.dart';
import 'package:tabs_lab/src/features/settings/account_actions.dart';
import 'package:tabs_lab/src/features/settings/settings_profile.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/widgets/app_snack_bar.dart';
import 'package:tabs_lab/src/widgets/user_avatar.dart';

/// The consolidated User Profile panel: avatar + nickname, the
/// Personal Health Profile fields with Auto-Fill, Medications,
/// Conditions, and Privacy & Deletion (usage analytics + account
/// deletion).
///
/// This panel is the ONE home for those editors. It used to be a
/// page inside Settings (Settings → User Profile); the profile
/// consolidation (Dec 27, 2026) moved it here so the Home drawer's
/// Profile screen can embed it in its own scroll — a single
/// canonical destination, no second copy of the editors, and no
/// Settings route behind the profile. Settings no longer carries
/// a User Profile page at all.
///
/// State discipline is unchanged from the Settings era: reads come
/// from the one sync pull, every write goes through [_pushProfile]
/// (the single choke point below), medication mutations splice
/// into a FRESH pull before pushing, and a failed push reloads so
/// the UI never claims a value the server did not take. The panel
/// owns no store of its own — it reads and writes the same
/// backend profile document every other surface uses, and reports
/// each landed change through [UserProfilePanel.onDataChanged] so
/// a host screen (the Profile hero) reflects nickname/avatar edits
/// immediately off the same state.
class UserProfilePanel extends StatefulWidget {
  const UserProfilePanel({
    super.key,
    this.backend,
    this.settingsStore,
    this.accountActions,
    this.healthConnectService,
    this.onboardingSyncOutbox,
    this.onLogout,
    this.onDataChanged,
  });

  final TabsBackend? backend;
  final SettingsStore? settingsStore;
  final AccountActions? accountActions;
  final HealthConnectService? healthConnectService;

  /// Injectable C-08 onboarding outbox (Juno P4 supersession).
  /// Null in production (the shared [OnboardingSyncOutbox.instance]).
  final OnboardingSyncOutbox? onboardingSyncOutbox;

  /// Called after a successful account deletion (the app-level
  /// sign-out hand-off, exactly as Settings wired it).
  final VoidCallback? onLogout;

  /// Reports the panel's current profile data after every load
  /// and every landed local change, so the host can render the
  /// same nickname/avatar without a second pull.
  final ValueChanged<SettingsProfileData>? onDataChanged;

  @override
  State<UserProfilePanel> createState() => _UserProfilePanelState();
}

class _UserProfilePanelState extends State<UserProfilePanel> {
  late final TabsBackend _backend = widget.backend ?? TabsBackend();
  late final SettingsStore _store = widget.settingsStore ?? SettingsStore();
  late final AccountActions _actions =
      widget.accountActions ??
      AccountActions(backend: _backend, settingsStore: _store);
  late final OnboardingSyncOutbox _onboardingOutbox =
      widget.onboardingSyncOutbox ?? OnboardingSyncOutbox.instance;

  SettingsProfileData _data = const SettingsProfileData();

  /// True once a real sync pull has populated [_data]; a later
  /// failed load keeps the last-known data instead of blanking
  /// the panel (the Settings Defect B rule, carried over).
  bool _hasRealData = false;

  // PostHog opt-out (Nov 28, 2026; Juno ruling §5): the Privacy
  // card's "Usage analytics" toggle, seeded from SettingsStore in
  // _load (default ON). The toggle state is never sent as an
  // analytics property.
  bool _usageAnalytics = true;
  bool _privacyExpanded = false;
  String? _deleteError;

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// Any landed change to [_data] is reported to the host in the
  /// same motion, so the host's avatar/nickname can never drift
  /// from the editors below (single source of truth).
  @override
  void setState(VoidCallback fn) {
    final before = _data;
    super.setState(fn);
    if (!identical(before, _data)) {
      widget.onDataChanged?.call(_data);
    }
  }

  Future<void> _load({bool reportLoadFailure = true}) async {
    final results = await Future.wait<dynamic>([
      _backend.fetchSyncPull(),
      _store.getUsageAnalyticsEnabled(),
    ]);
    if (!mounted) return;
    final body = results[0] as Map<String, dynamic>?;
    final SettingsProfileData data;
    if (body == null) {
      // Defect B fix (carried from Settings): a failed pull NEVER
      // blanks the panel. Once real data has loaded, keep it whole
      // AND surface the failure; a first-ever failed load sits on
      // defaults with no snack.
      data = _hasRealData ? _data : const SettingsProfileData();
      if (reportLoadFailure && _hasRealData) {
        _snack(
          'Could not load your settings. '
          'Check your connection and try again.',
        );
      }
    } else {
      data = SettingsProfileData.fromPull(body);
      _hasRealData = true;
    }
    setState(() {
      _data = data;
      _usageAnalytics = results[1] as bool;
    });
    // Report load completion even when the pull failed and the
    // panel is sitting on defaults, so a host screen never waits
    // forever on a first report.
    widget.onDataChanged?.call(_data);
  }

  Future<void> _reloadFromServer({bool reportLoadFailure = true}) async {
    _backend.invalidateSyncPull();
    await _load(reportLoadFailure: reportLoadFailure);
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(duration: kAppSnackBarDuration, content: Text(msg)),
    );
  }

  /// Push profile fields; on failure show the honest error and
  /// reload so the UI never claims a value the server did not
  /// take. The single choke point for ALL panel profile pushes:
  /// a successful push invalidates the cached sync pull, and a
  /// landed `conditions` push supersedes the staged onboarding
  /// snapshot's copy of that field (Juno P4), exactly as the
  /// Settings choke point did.
  Future<bool> _pushProfile(Map<String, dynamic> fields) async {
    // GAP-9 (Juno §2): the detailed variant carries the server's
    // error string so a length rejection surfaces VERBATIM in the
    // snack below.
    final result = await _backend.postSyncProfileDetailed(fields);
    final ok = result.ok;
    if (ok) {
      _backend.invalidateSyncPull();
      final supersededKeys = fields.keys
          .where((k) => k == 'userContext' || k == 'conditions')
          .toList();
      if (supersededKeys.isNotEmpty) {
        unawaited(
          _onboardingOutbox.supersedeStagedProfileFields(supersededKeys),
        );
      }
    } else {
      _snack(
        result.serverError ??
            'Could not save. Check your connection and try again.',
      );
      // The save error above IS the honest surface for this
      // failure; the reload's own load-failure snack is suppressed
      // so the user never gets two queued errors for one failure.
      await _reloadFromServer(reportLoadFailure: false);
    }
    return ok;
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: _userProfilePage(),
    );
  }

  Widget _sectionLabel(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(
      text,
      style: TextStyle(
        color: NotelColors.textSecondary,
        fontSize: 12,
        fontWeight: FontWeight.w600,
      ),
    ),
  );

  Widget _card(List<Widget> children, {EdgeInsets? padding}) {
    return Container(
      width: double.infinity,
      padding: padding ?? const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: NotelColors.surface,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: children,
      ),
    );
  }

  Widget _toggleRow(
    String title,
    String subtitle,
    bool value,
    ValueChanged<bool> onChanged, {
    Key? key,
  }) {
    return Row(
      key: key,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  color: NotelColors.textPrimary,
                  fontSize: 16,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: TextStyle(
                  color: NotelColors.textSecondary,
                  fontSize: 11,
                ),
              ),
            ],
          ),
        ),
        Switch(
          value: value,
          onChanged: onChanged,
          activeThumbColor: NotelColors.primary,
        ),
      ],
    );
  }

  // ── USER PROFILE (native :2711-3460) ─────────────────────────────

  List<Widget> _userProfilePage() {
    final d = _data;
    // Round 44 — the User Profile medications list is a DISPLAY
    // filter over the full document: [MedicationDocument] retains
    // every raw row, and only its active indices render below
    // (shared model: parseable, not deleted, not archived —
    // archived ⟺ not present / defensive stamp). Archived and
    // deleted rows stay in `_data.medications`, so every save
    // from this screen still pushes the full list (see the
    // Medications card comment).
    final medDoc = MedicationDocument.fromRawRows(d.medications);
    final activeMedIndices = medDoc.activeIndices;
    final heightIn = d.heightCm == null ? null : (d.heightCm! / 2.54).round();
    final ft = heightIn == null ? null : heightIn ~/ 12;
    final inch = heightIn == null ? null : heightIn % 12;
    final weightLbs = d.weightKg == null
        ? null
        : (d.weightKg! * 2.20462).round();
    return [
      _sectionLabel('USER PROFILE'),
      _card([
        // Profile picture (founder direction, Nov 23, 2026): the
        // user's current pick at 72px, or the initials fallback
        // when none is picked. Settings state carries no account
        // id (identity here is nickname + tag), so the fallback is
        // nickname initials on NotelColors.primary. The button
        // opens the picker; a pick saves immediately (no separate
        // save button) through _pushProfile({'avatarId': id}).
        //
        // Juno a11y ruling: the card avatar carries ONE semantics
        // label — "Profile picture: {Name}", or "Profile picture:
        // not set" on the initials fallback — and the image/initial
        // inside is excluded so nothing reads twice.
        Center(
          child: Semantics(
            container: true,
            image: true,
            label: avatarOptionForId(d.avatarId) != null
                ? 'Profile picture: ${avatarOptionForId(d.avatarId)!.name}'
                : 'Profile picture: not set',
            child: ExcludeSemantics(
              child: UserAvatar(
                key: const ValueKey('profile_avatar'),
                avatarId: d.avatarId.isEmpty ? null : d.avatarId,
                size: 72,
                fallback: _profileInitialsAvatar(d.nickname),
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        SizedBox(
          width: double.infinity,
          child: ElevatedButton(
            key: const ValueKey('edit_profile_picture_button'),
            style: ElevatedButton.styleFrom(
              backgroundColor: NotelColors.surfaceHigh,
              foregroundColor: NotelColors.textPrimary,
              // R49 SE6/S2: 48dp height (stock default is 40).
              minimumSize: const Size(64, 48),
            ),
            onPressed: _showAvatarPicker,
            // Juno copy ruling (Nov 23, 2026): Title Case, matching
            // this card's existing 'Edit Profile' button.
            child: const Text(
              'Edit Profile Picture',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            const Icon(Icons.face, color: NotelColors.primary, size: 28),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Nickname',
                    style: TextStyle(
                      color: NotelColors.textPrimary,
                      // R49 SE7: explicit card-title size (was
                      // inherited), unified at 16.
                      fontSize: 16,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  Row(
                    children: [
                      // Large-text guard (profile consolidation,
                      // Dec 27, 2026): the nickname flexes and
                      // ellipsizes instead of overflowing the row
                      // at 2x text scale on narrow screens.
                      Flexible(
                        child: Text(
                          d.nickname.isEmpty ? 'Not set' : d.nickname,
                          key: const ValueKey('nickname_value'),
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: d.nickname.isEmpty
                                ? NotelColors.textSecondary
                                : NotelColors.primary,
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (d.nickname.isNotEmpty && d.tag.isNotEmpty) ...[
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            '#${d.tag}',
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: NotelColors.textSecondary,
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
            TextButton(
              key: const ValueKey('nickname_edit'),
              // R49 SE6/S2: 48dp button height (stock default is 40).
              style: TextButton.styleFrom(minimumSize: const Size(64, 48)),
              onPressed: _showNicknameDialog,
              child: Text(
                'Edit',
                style: TextStyle(color: NotelColors.textPrimary, fontSize: 12),
              ),
            ),
          ],
        ),
      ]),
      const SizedBox(height: 16),
      _card([
        Row(
          children: [
            Icon(Icons.person, color: NotelColors.primary, size: 28),
            SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Personal Health Profile',
                    style: TextStyle(
                      color: NotelColors.textPrimary,
                      // R49 SE7: explicit card-title size (was
                      // inherited), unified at 16.
                      fontSize: 16,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  Text(
                    'Fetched from Fitbit or manually updated',
                    style: TextStyle(
                      color: NotelColors.textSecondary,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        if (d.age != null && d.age! > 0)
          Text(
            'Age: ${d.age}',
            style: TextStyle(color: NotelColors.textSecondary, fontSize: 13),
          ),
        if (heightIn != null && heightIn > 0)
          Text(
            'Height: $ft\'$inch" ($heightIn in)',
            style: TextStyle(color: NotelColors.textSecondary, fontSize: 13),
          ),
        if (weightLbs != null && weightLbs > 0)
          Text(
            'Weight: $weightLbs lbs',
            style: TextStyle(color: NotelColors.textSecondary, fontSize: 13),
          ),
        if (d.gender.isNotEmpty)
          Text(
            'Gender: ${d.gender}',
            style: TextStyle(color: NotelColors.textSecondary, fontSize: 13),
          ),
        const SizedBox(height: 16),
        SizedBox(
          width: double.infinity,
          child: ElevatedButton(
            key: const ValueKey('edit_profile_button'),
            style: ElevatedButton.styleFrom(
              backgroundColor: NotelColors.surfaceHigh,
              foregroundColor: NotelColors.textPrimary,
              // R49 SE6/S2: 48dp height (stock default is 40).
              minimumSize: const Size(64, 48),
            ),
            onPressed: _showEditProfileDialog,
            child: const Text(
              'Edit Profile',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
        ),
        const SizedBox(height: 8),
        SizedBox(
          width: double.infinity,
          child: ElevatedButton.icon(
            key: const ValueKey('auto_fill_button'),
            style: ElevatedButton.styleFrom(
              backgroundColor: NotelColors.surfaceHigh,
              foregroundColor: NotelColors.textPrimary,
              // R49 SE6/S2: 48dp height (stock default is 40).
              minimumSize: const Size(64, 48),
            ),
            onPressed: _autoFillFromHealthConnect,
            icon: const Icon(Icons.sync, color: NotelColors.primary),
            label: const Text('Auto-Fill from Connected Apps'),
          ),
        ),
      ]),
      const SizedBox(height: 16),
      // Medications (native :3029-3200): rows with the native date
      // range line + delete, and the Add Medication dialog (name,
      // started/ended free-text dates, Still taking). Native has no
      // in-place medication edit — changing an entry is delete + add
      // there too. Every change pushes the full list as the profile
      // `medications` JSON string, the exact SyncProfileRequest field
      // native's SyncManager sends (JotApi.kt:248).
      //
      // Round 44 (founder rule, supersedes the R39 profile
      // presentation): this list shows ACTIVE medications ONLY —
      // archived meds do not appear here at all (no "Ended: …"
      // rows, no Restore buttons; restore lives on the Tools →
      // Medications tab, unchanged). The filter is display-only:
      // it iterates [activeMedIndices] over the full document, so
      // `_data.medications` keeps every raw row and every save
      // from this screen (add/delete over the raw list, archive
      // via MedicationDocument splice-back) still pushes the full
      // list with hidden archived/deleted rows preserved.
      // When no med is active — even if archived meds exist —
      // the existing empty state below shows (no new copy).
      _card([
        Text(
          'Medications',
          style: TextStyle(
            color: NotelColors.textPrimary,
            // R49 SE7: same card-title role as the profile cards
            // above — explicit 16 (was inherited).
            fontSize: 16,
            fontWeight: FontWeight.w500,
          ),
        ),
        Text(
          'Track your current medications',
          style: TextStyle(color: NotelColors.textSecondary, fontSize: 12),
        ),
        const SizedBox(height: 8),
        if (activeMedIndices.isEmpty)
          Text(
            'No medications added yet. Tap the + button to add one manually.',
            style: TextStyle(color: NotelColors.textSecondary, fontSize: 13),
          )
        else
          ...activeMedIndices.map((rawIndex) {
            final m = d.medications[rawIndex];
            // Round 39 — classification goes through the shared
            // MedicationEntry model (the ONE synced source of
            // truth shared with the Tools Medications tab); only
            // active rows reach this map, so the range line is
            // always the Present form.
            final entry = medDoc.entryAt(rawIndex)!;
            final range = 'Started: ${entry.startDate} • Present';
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${m['name'] ?? ''}',
                          style: TextStyle(
                            color: NotelColors.textPrimary,
                            fontWeight: FontWeight.bold,
                            fontSize: 14,
                          ),
                        ),
                        Text(
                          range,
                          style: TextStyle(
                            color: NotelColors.textSecondary,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                  // Vera R39 Finding 1: the archive button keys on
                  // the row's index in the FULL list (rawIndex, not
                  // its position among the visible active rows) and
                  // the handler targets that exact row — unique per
                  // rendered row even for id-less duplicate names.
                  // Archiving an active med here removes it from
                  // this list (Round 44 rule).
                  IconButton(
                    key: ValueKey('archive_medication_at_$rawIndex'),
                    icon: Icon(
                      Icons.archive,
                      size: 20,
                      color: NotelColors.textSecondary,
                    ),
                    tooltip: 'Archive',
                    onPressed: () => _archiveMedication(rawIndex),
                  ),
                  IconButton(
                    key: ValueKey('delete_medication_${m['id'] ?? ''}'),
                    icon: Icon(
                      Icons.delete,
                      size: 18,
                      color: NotelColors.error,
                    ),
                    onPressed: () => _deleteMedication('${m['id'] ?? ''}'),
                  ),
                ],
              ),
            );
          }),
        Align(
          alignment: Alignment.centerRight,
          child: FloatingActionButton.small(
            // No hero flight: this panel now lives on the pushed
            // Profile route, and two default-tagged FAB heroes in
            // one route subtree collide on transition.
            heroTag: null,
            key: const ValueKey('add_medication_button'),
            backgroundColor: NotelColors.primary,
            onPressed: _showAddMedicationDialog,
            child: const Icon(Icons.add, color: Colors.white, size: 20),
          ),
        ),
      ]),
      const SizedBox(height: 16),
      // Conditions (native :3202-3376): chips with remove, plus the
      // Add Condition catalog dialog. The profile push is the JSON
      // list of plain name strings native's ConditionRepository
      // persists (SyncManager.kt:430 sends it as `conditions`).
      _card([
        Text(
          'Conditions',
          style: TextStyle(
            color: NotelColors.textPrimary,
            fontWeight: FontWeight.w500,
          ),
        ),
        Text(
          'Diagnosed or suspected conditions',
          style: TextStyle(color: NotelColors.textSecondary, fontSize: 12),
        ),
        const SizedBox(height: 8),
        if (d.conditions.isEmpty)
          Text(
            'No conditions added yet. Tap the + button to search and add one.',
            style: TextStyle(color: NotelColors.textSecondary, fontSize: 13),
          )
        else
          Wrap(
            spacing: 8,
            children: d.conditions
                .map(
                  (c) => Chip(
                    key: ValueKey('condition_chip_${c['name'] ?? ''}'),
                    label: Text('${c['name'] ?? ''}'),
                    backgroundColor: NotelColors.surfaceHigh,
                    labelStyle: TextStyle(color: NotelColors.textPrimary),
                    onDeleted: () => _removeCondition('${c['name'] ?? ''}'),
                    deleteIconColor: NotelColors.error,
                  ),
                )
                .toList(),
          ),
        Align(
          alignment: Alignment.centerRight,
          child: FloatingActionButton.small(
            heroTag: null,
            key: const ValueKey('add_condition_button'),
            backgroundColor: NotelColors.primary,
            onPressed: _showAddConditionDialog,
            child: const Icon(Icons.add, color: Colors.white, size: 20),
          ),
        ),
      ]),
      const SizedBox(height: 16),
      // Privacy & Deletion (native :3378-3456)
      _card([
        InkWell(
          onTap: () => setState(() => _privacyExpanded = !_privacyExpanded),
          child: Row(
            children: [
              Icon(Icons.security, color: NotelColors.primary, size: 28),
              SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Privacy & Deletion',
                      style: TextStyle(
                        color: NotelColors.textPrimary,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    Text(
                      'GDPR / CCPA compliance data deletion options',
                      style: TextStyle(
                        color: NotelColors.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(Icons.keyboard_arrow_down, color: NotelColors.textSecondary),
            ],
          ),
        ),
        if (_privacyExpanded) ...[
          const SizedBox(height: 12),
          // PostHog opt-out (Nov 28, 2026; Juno ruling §5): the
          // "Usage analytics" toggle lives in this Privacy card —
          // the app's real Settings → Privacy surface at this head.
          // Label + explanation are Juno's exact filed text. OFF
          // persists the preference, closes the Analytics wrapper
          // gate, and calls the SDK opt-out (Analytics.setEnabled);
          // the toggle state is never sent as a property.
          _toggleRow(
            'Usage analytics',
            'See which features get used, so we can improve them. Never includes your health data or anything you type.',
            _usageAnalytics,
            (v) async {
              setState(() => _usageAnalytics = v);
              await _store.setUsageAnalyticsEnabled(v);
              await Analytics.setEnabled(v);
            },
            key: const ValueKey('usage_analytics_toggle'),
          ),
          const SizedBox(height: 16),
          Text(
            'You have the right to request deletion of all your sync information, logs, files, and credentials from our cloud servers and database permanently.',
            style: TextStyle(color: NotelColors.textSecondary, fontSize: 11),
          ),
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              key: const ValueKey('delete_account_button'),
              style: ElevatedButton.styleFrom(
                backgroundColor: NotelColors.error.withValues(alpha: 0.15),
                foregroundColor: NotelColors.error,
              ),
              onPressed: _showDeleteAccountDialog,
              child: const Text(
                'Permanently Delete Account & Data',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
          ),
          if (_deleteError != null) ...[
            const SizedBox(height: 8),
            Text(
              _deleteError!,
              style: TextStyle(color: NotelColors.error, fontSize: 12),
            ),
          ],
        ],
      ]),
    ];
  }

  Future<void> _showNicknameDialog() async {
    final controller = TextEditingController(text: _data.nickname);
    String? error;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          backgroundColor: NotelColors.surface,
          title: Text(
            'Nickname',
            style: TextStyle(
              color: NotelColors.textPrimary,
              fontWeight: FontWeight.bold,
            ),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                key: const ValueKey('nickname_field'),
                controller: controller,
                // GAP-9 (Juno §1g/§2): nickname cap 50 (the
                // existing minimum of 2 and the letters/spaces
                // validations below are unchanged). Label-field
                // counter rules: CapCounter shows the count only
                // within 20 of the cap, plus the at-cap line.
                maxLength: TextCaps.nickname,
                inputFormatters: [
                  LengthLimitingTextInputFormatter(TextCaps.nickname),
                ],
                style: TextStyle(color: NotelColors.textPrimary),
                decoration: InputDecoration(
                  hintText: 'Enter nickname...',
                  hintStyle: TextStyle(color: NotelColors.textSecondary),
                  counterText: '',
                ),
              ),
              CapCounter(
                controller: controller,
                cap: TextCaps.nickname,
                labelStyle: true,
              ),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    error!,
                    style: TextStyle(color: NotelColors.error, fontSize: 11),
                  ),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(
                'Cancel',
                style: TextStyle(color: NotelColors.textPrimary),
              ),
            ),
            TextButton(
              key: const ValueKey('nickname_save'),
              onPressed: () async {
                // Native validation (SettingsViewModel.kt:1509-1526).
                final trimmed = controller.text.trim().replaceAll(
                  RegExp(r'\s+'),
                  ' ',
                );
                if (trimmed.length < 2) {
                  setLocal(
                    () => error = 'Nickname must be at least 2 characters',
                  );
                  return;
                }
                if (!RegExp(r'^[a-zA-Z ]+$').hasMatch(trimmed)) {
                  setLocal(
                    () =>
                        error = 'Nickname can only contain letters and spaces',
                  );
                  return;
                }
                if (' '.allMatches(trimmed).length > 2) {
                  setLocal(
                    () => error = 'Nickname can contain at most 2 spaces',
                  );
                  return;
                }
                final res = await _backend.updateNickname(trimmed);
                if (res != null && res['success'] == true) {
                  if (!mounted) return;
                  setState(() {
                    _data = _data.copyWith(
                      nickname: trimmed,
                      tag: res['tag']?.toString() ?? _data.tag,
                    );
                  });
                  if (ctx.mounted) Navigator.of(ctx).pop();
                } else {
                  setLocal(
                    () => error =
                        res?['error']?.toString() ??
                        'Could not save nickname. Try again.',
                  );
                }
              },
              child: Text(
                'Save',
                style: TextStyle(
                  color: NotelColors.textPrimary,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
      ),
    );
    // Not disposed here: the dialog's exit transition still builds
    // the field after showDialog returns (dispose-after-use crash).
  }

  /// The Settings profile card's no-picture fallback: nickname
  /// initials (first two letters, uppercased; '?' when the nickname
  /// has no letters — the Community friendAvatarInitials rule) on
  /// NotelColors.primary. Settings state carries no account id to
  /// hash a palette color from, so the brand primary is the color.
  Widget _profileInitialsAvatar(String nickname) {
    final letters = <String>[];
    for (final ch in nickname.split('')) {
      if (RegExp(r'\p{L}', unicode: true).hasMatch(ch)) {
        letters.add(ch);
        if (letters.length == 2) break;
      }
    }
    return Container(
      width: 72,
      height: 72,
      decoration: const BoxDecoration(
        shape: BoxShape.circle,
        color: NotelColors.primary,
      ),
      alignment: Alignment.center,
      child: Text(
        letters.isEmpty ? '?' : letters.join().toUpperCase(),
        style: const TextStyle(
          fontSize: 26,
          fontWeight: FontWeight.bold,
          color: Colors.white,
        ),
      ),
    );
  }

  /// Saves a picked profile picture immediately through the single
  /// profile-push choke point. Local state is applied ONLY on
  /// success, so a failed push leaves the shown picture untouched —
  /// and _pushProfile's own failure path reloads from the server,
  /// so the card can never show a picture the server did not
  /// accept (Juno rollback condition, Nov 23, 2026). Only catalog
  /// ids can reach this call: the picker offers exactly the 15
  /// contract ids and there is no free-form path.
  Future<bool> _pickAvatar(String avatarId) async {
    final ok = await _pushProfile({'avatarId': avatarId});
    if (ok && mounted) {
      setState(() => _data = _data.copyWith(avatarId: avatarId));
      // Juno ruling (Nov 23, 2026): on CONFIRMED save the only
      // added success signal is this accessibility announcement —
      // no snackbar/toast; the closing picker + updated card are
      // the visual feedback.
      unawaited(
        SemanticsService.sendAnnouncement(
          View.of(context),
          'Profile picture saved.',
          TextDirection.ltr,
        ),
      );
    }
    return ok;
  }

  /// The profile-picture picker (founder direction, Nov 23, 2026):
  /// a dialog in the Settings dialog pattern, grid of all 15
  /// catalog icons, the current pick ringed + checked. Tapping a
  /// cell saves immediately — there is no separate save button.
  Future<void> _showAvatarPicker() async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => _AvatarPickerDialog(
        currentAvatarId: _data.avatarId,
        onPick: _pickAvatar,
      ),
    );
  }

  Future<void> _showEditProfileDialog() async {
    final d = _data;
    final heightIn = d.heightCm == null ? 0 : (d.heightCm! / 2.54).round();
    final ageC = TextEditingController(
      text: (d.age != null && d.age! > 0) ? '${d.age}' : '',
    );
    final genderC = TextEditingController(text: d.gender);
    final ftC = TextEditingController(
      text: heightIn > 0 ? '${heightIn ~/ 12}' : '',
    );
    final inC = TextEditingController(
      text: heightIn > 0 ? '${heightIn % 12}' : '',
    );
    final weightC = TextEditingController(
      text: d.weightKg != null ? '${(d.weightKg! * 2.20462).round()}' : '',
    );
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: NotelColors.surface,
        title: Text(
          'Edit Profile',
          style: TextStyle(
            color: NotelColors.textPrimary,
            fontWeight: FontWeight.bold,
          ),
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: ageC,
                keyboardType: TextInputType.number,
                style: TextStyle(color: NotelColors.textPrimary),
                decoration: const InputDecoration(labelText: 'Age'),
              ),
              TextField(
                controller: genderC,
                style: TextStyle(color: NotelColors.textPrimary),
                decoration: const InputDecoration(labelText: 'Gender'),
              ),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: ftC,
                      keyboardType: TextInputType.number,
                      style: TextStyle(color: NotelColors.textPrimary),
                      decoration: const InputDecoration(
                        labelText: 'Height (ft)',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: inC,
                      keyboardType: TextInputType.number,
                      style: TextStyle(color: NotelColors.textPrimary),
                      decoration: const InputDecoration(
                        labelText: 'Height (in)',
                      ),
                    ),
                  ),
                ],
              ),
              TextField(
                controller: weightC,
                keyboardType: TextInputType.number,
                style: TextStyle(color: NotelColors.textPrimary),
                decoration: const InputDecoration(labelText: 'Weight'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(
              'Cancel',
              style: TextStyle(color: NotelColors.textSecondary),
            ),
          ),
          TextButton(
            key: const ValueKey('profile_save'),
            onPressed: () async {
              // Build the payload from ONLY the fields that are
              // non-blank and parseable (R29b Vera fix): the profile
              // push only protects keys that are omitted, so a blank
              // field must be left out entirely — coercing blanks to
              // age 0 / heightCm 0.0 / weightKg 0.0 / gender '' would
              // zero-clobber the server's real values whenever Save is
              // tapped after a failed pull (when every field renders
              // blank even though the server holds real data).
              final fields = <String, dynamic>{};
              final ageText = ageC.text.trim();
              final age = int.tryParse(ageText);
              if (ageText.isNotEmpty && age != null) {
                fields['age'] = age;
              }
              final ft = int.tryParse(ftC.text.trim());
              final inch = int.tryParse(inC.text.trim());
              double? heightCm;
              if (ft != null || inch != null) {
                heightCm = ((ft ?? 0) * 12 + (inch ?? 0)) * 2.54;
                fields['heightCm'] = heightCm;
              }
              final weightText = weightC.text.trim();
              final weightLbs = double.tryParse(weightText);
              double? weightKg;
              if (weightText.isNotEmpty && weightLbs != null) {
                weightKg = weightLbs / 2.20462;
                fields['weightKg'] = weightKg;
              }
              if (genderC.text.isNotEmpty) {
                fields['gender'] = genderC.text;
              }
              if (fields.isEmpty) {
                // Nothing parseable to save — make no call at all so
                // a failed-load Save can never touch the server copy.
                if (ctx.mounted) Navigator.of(ctx).pop();
                return;
              }
              // Native saveUserProfile (SettingsViewModel.kt:653-659):
              // DataStore + pushProfileData with cm/kg conversions.
              final ok = await _pushProfile(fields);
              if (ok && mounted) {
                setState(() {
                  _data = _data.copyWith(
                    age: fields.containsKey('age')
                        ? fields['age'] as int
                        : null,
                    heightCm: heightCm,
                    weightKg: weightKg,
                    gender: fields.containsKey('gender')
                        ? fields['gender'] as String
                        : null,
                  );
                });
              }
              if (ctx.mounted) Navigator.of(ctx).pop();
            },
            child: const Text(
              'Save',
              style: TextStyle(color: NotelColors.primary),
            ),
          ),
        ],
      ),
    );
    // Controllers intentionally not disposed here — see nickname
    // dialog note (exit transition still builds the fields).
  }

  // ── Medications / Conditions / Auto-Fill (Round 30) ──────────────

  Future<bool> _saveMedications(List<Map<String, dynamic>> meds) async {
    final raw = jsonEncode(meds);
    setState(() => _data = _data.copyWith(medicationsRaw: raw));
    return await _pushProfile({'medications': raw});
  }

  /// Report-pdf fix (write-path audit, Oct 22, 2026) — the shared
  /// fresh-pull splice standard for EVERY medication mutation on
  /// this screen (the Tools Medications tab's `_mutateDoc`, Vera
  /// R48 F1; Lists/Notes/BP run the same discipline):
  ///
  /// 1. invalidate the cached pull and re-pull the FRESHEST
  ///    profile — a failed pull is a visible error + reload, and
  ///    NOTHING is pushed;
  /// 2. [splice] runs against the FRESH document and returns the
  ///    RAW ROWS to push, or null when its target cannot be
  ///    resolved unambiguously there — the op then REFUSES:
  ///    visible error, the fresh data is rendered, nothing is
  ///    pushed. Rows are raw (not a document encode) so each op
  ///    keeps its pre-fix payload shape byte-for-byte: add/delete
  ///    round-trip hidden rows verbatim (the R44 preservation
  ///    rule), and only archive — whose write IS the stamp —
  ///    returns document-encoded rows;
  /// 3. the spliced full list is saved through [_saveMedications].
  ///
  /// The pre-fix code spliced into `_data.medications` — this
  /// screen's LOAD-TIME snapshot — and pushed that stale list
  /// wholesale. The server stores the medications field whole
  /// (there is no per-row merge), so any whole-blob push built on
  /// a stale snapshot silently reverts every server-side change
  /// made after the screen loaded: a medication archived on
  /// another surface (or in the native app) resurrected as
  /// active, and a medication added there vanished. That is the
  /// exact shape of the Oct 22, 2026 server-blob evidence
  /// (escitalopram still `isPresent:true`, no desvenlafaxine row,
  /// minutes-old whole-list pushes carrying Sep 13 data).
  Future<void> _mutateMedications(
    List<Map<String, dynamic>>? Function(MedicationDocument fresh) splice,
  ) async {
    _backend.invalidateSyncPull();
    final body = await _backend.fetchSyncPull();
    if (body == null) {
      _snack('Could not save. Check your connection and try again.');
      await _reloadFromServer(reportLoadFailure: false);
      return;
    }
    final freshData = SettingsProfileData.fromPull(body);
    if (mounted) {
      setState(() => _data = freshData);
    } else {
      _data = freshData;
    }
    final fresh = MedicationDocument.fromRawRows(freshData.medications);
    final rows = splice(fresh);
    if (rows == null) {
      // Refused (target gone or ambiguous in the fresh data):
      // the fresh data stays rendered; never push, never claim
      // success.
      _snack('Could not save. Check your connection and try again.');
      return;
    }
    final saved = await _saveMedications(rows);
    if (saved) {
      // Phase 1 item 2a (spec §2.6): capture the change events
      // — ONLY now that the profile push has succeeded,
      // diffing the FRESH before-state against the pushed rows
      // (parsed back through the shared model; unparseable
      // rows ride through pushes verbatim and carry no fields
      // to diff). Emission is best-effort and cannot throw.
      // It is fired WITHOUT awaiting: this method's callers
      // dismiss their dialogs when it returns, and a
      // best-effort capture POST (20s transport timeout on a
      // dead connection) must never delay a completed save's
      // UI — the diff above is computed synchronously from the
      // fresh/pushed states either way.
      final afterEntries = <MedicationEntry>[];
      for (final row in rows) {
        final entry = MedicationEntry.fromBlobRow(row);
        if (entry != null) afterEntries.add(entry);
      }
      unawaited(
        emitMedicationChangeEvents(
          _backend,
          diffMedicationLists(
            before: fresh.entries,
            after: afterEntries,
            source: 'settings',
            now: DateTime.now(),
            idGen: generateMedicationUuid,
          ),
        ),
      );
    }
  }

  /// The raw index [entry] occupies in [doc], or -1 — identity
  /// match over the document's aligned entries (the entry came
  /// from this document, via resolveFreshEntry).
  int _rawIndexOfEntry(MedicationDocument doc, MedicationEntry entry) {
    for (var i = 0; i < doc.length; i++) {
      if (identical(doc.entryAt(i), entry)) return i;
    }
    return -1;
  }

  Future<void> _deleteMedication(String id) async {
    // Native deleteMedication (SettingsViewModel.kt:976-989): drop
    // from the profile list and push the whole list — now spliced
    // into the FRESH list (see [_mutateMedications]): the rendered
    // row is re-resolved there by its id, never dropped out of
    // this screen's stale snapshot.
    final current = MedicationDocument.fromRawRows(_data.medications);
    MedicationEntry? target;
    for (final e in current.entries) {
      if (e.id == id) {
        target = e;
        break;
      }
    }
    if (target == null) {
      _snack('Could not save. Check your connection and try again.');
      return;
    }
    final rendered = target;
    await _mutateMedications((fresh) {
      final t = fresh.resolveFreshEntry(rendered);
      if (t == null) return null;
      final rawIndex = _rawIndexOfEntry(fresh, t);
      if (rawIndex < 0) return null;
      // Raw-row removal (the pre-fix delete's payload shape):
      // every other row — parseable or not — is pushed verbatim.
      return [
        for (var i = 0; i < fresh.rawRows.length; i++)
          if (i != rawIndex) fresh.rawRows[i],
      ];
    });
  }

  /// Round 39 — archive via the shared model (the same op the
  /// Tools Medications tab runs): archiving stamps the end date
  /// with today and flips `isPresent` off, native semantics.
  ///
  /// Vera R39 fix pass: [rawIndex] is the row's index in the full
  /// medications list — the op targets that exact row by position
  /// (Finding 1: no name/id first-match, so id-less duplicates
  /// can never stamp the wrong row).
  ///
  /// Report-pdf fix: the op now runs through [_mutateMedications]
  /// — the rendered entry is re-resolved in the FRESH document
  /// (identity → raw-index hint → unique id/composite, the shared
  /// [MedicationDocument.resolveFreshEntry] discipline) and the
  /// splice-back encode over the fresh rows retains unparseable
  /// rows verbatim and extra non-DTO keys (Finding 2), instead of
  /// stamping this screen's stale load-time snapshot and pushing
  /// it wholesale over newer server state.
  Future<void> _archiveMedication(int rawIndex) async {
    final rendered = MedicationDocument.fromRawRows(_data.medications)
        .entryAt(rawIndex);
    if (rendered == null) {
      _snack('Could not save. Check your connection and try again.');
      return;
    }
    final now = DateTime.now();
    await _mutateMedications((fresh) {
      final t = fresh.resolveFreshEntry(rendered, rawIndexHint: rawIndex);
      if (t == null) return null;
      final updated = fresh.archiveEntry(t, now: now);
      // archiveEntry refuses by returning the same document —
      // treat that as this op's refusal too.
      if (identical(updated, fresh)) return null;
      return updated.encode();
    });
  }

  // Round 44: no unarchive/restore on this screen — archived
  // rows never render here (founder rule), so the R39
  // `_unarchiveMedication` handler was removed as dead code.
  // Restore stays available on the Tools → Medications tab.

  Future<void> _showAddMedicationDialog() async {
    final nameC = TextEditingController();
    final startC = TextEditingController();
    final endC = TextEditingController();
    var isPresent = true;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          backgroundColor: NotelColors.surface,
          title: Text(
            'Add Medication',
            style: TextStyle(
              color: NotelColors.textPrimary,
              fontWeight: FontWeight.bold,
            ),
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  key: const ValueKey('medication_name_field'),
                  controller: nameC,
                  style: TextStyle(color: NotelColors.textPrimary),
                  decoration: const InputDecoration(
                    labelText: 'Medication Name',
                  ),
                ),
                TextField(
                  key: const ValueKey('medication_start_field'),
                  controller: startC,
                  style: TextStyle(color: NotelColors.textPrimary),
                  decoration: const InputDecoration(
                    labelText: 'Started Date (e.g. Jun 2026)',
                  ),
                ),
                Row(
                  children: [
                    Checkbox(
                      value: isPresent,
                      onChanged: (v) => setLocal(() => isPresent = v ?? true),
                    ),
                    Text(
                      'Still taking (Present)',
                      style: TextStyle(
                        color: NotelColors.textPrimary,
                        fontSize: 14,
                      ),
                    ),
                  ],
                ),
                if (!isPresent)
                  TextField(
                    key: const ValueKey('medication_end_field'),
                    controller: endC,
                    style: TextStyle(color: NotelColors.textPrimary),
                    decoration: const InputDecoration(
                      labelText: 'Ended Date (e.g. Jul 2026)',
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(
                'Cancel',
                style: TextStyle(color: NotelColors.textSecondary),
              ),
            ),
            TextButton(
              key: const ValueKey('medication_add'),
              onPressed: () async {
                final name = nameC.text.trim();
                if (name.isEmpty) return;
                // Native addMedication (SettingsViewModel.kt:948-974):
                // UUID id, endDate "Present" while still taking, dose /
                // frequency defaults from the Medication DTO.
                final now = DateTime.now();
                final med = <String, dynamic>{
                  'id': '${now.microsecondsSinceEpoch}',
                  'name': name,
                  'startDate': startC.text.trim(),
                  'endDate': isPresent ? 'Present' : endC.text.trim(),
                  'isPresent': isPresent,
                  'dose': 'As prescribed',
                  'frequency': 'Daily',
                  'updatedAt': now.millisecondsSinceEpoch,
                  'isDeleted': false,
                };
                // Report-pdf fix: append to the FRESH list (see
                // _mutateMedications) — appending to this screen's
                // load-time snapshot and pushing it wholesale
                // would revert any server-side change made since
                // the screen loaded.
                await _mutateMedications((fresh) => [...fresh.rawRows, med]);
                if (ctx.mounted) Navigator.of(ctx).pop();
              },
              child: const Text(
                'Add',
                style: TextStyle(color: NotelColors.primary),
              ),
            ),
          ],
        ),
      ),
    );
    // Controllers intentionally not disposed — see nickname dialog note.
  }

  List<String> get _conditionNames =>
      _data.conditions.map((c) => '${c['name'] ?? ''}').toList();

  Future<void> _saveConditions(List<String> names) async {
    // ConditionRepository.normalizeList: trim, drop blanks, dedupe
    // case-insensitively keeping the first spelling.
    final out = <String>[];
    for (final n in names) {
      final t = n.trim();
      if (t.isEmpty) continue;
      if (out.any((e) => e.toLowerCase() == t.toLowerCase())) continue;
      out.add(t);
    }
    final raw = jsonEncode(out);
    setState(() => _data = _data.copyWith(conditionsRaw: raw));
    await _pushProfile({'conditions': raw});
  }

  Future<void> _removeCondition(String name) async {
    await _saveConditions(_conditionNames.where((n) => n != name).toList());
  }

  Future<void> _showAddConditionDialog() async {
    final searchC = TextEditingController();
    var query = '';
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          final added = _conditionNames;
          final filtered = query.isEmpty
              ? commonConditions
              : commonConditions
                    .where((c) => c.toLowerCase().contains(query.toLowerCase()))
                    .toList();
          return AlertDialog(
            backgroundColor: NotelColors.surface,
            title: Text(
              'Add Condition',
              style: TextStyle(
                color: NotelColors.textPrimary,
                fontWeight: FontWeight.bold,
              ),
            ),
            content: SizedBox(
              width: double.maxFinite,
              height: 350,
              child: Column(
                children: [
                  TextField(
                    key: const ValueKey('condition_search_field'),
                    controller: searchC,
                    style: TextStyle(color: NotelColors.textPrimary),
                    decoration: const InputDecoration(
                      labelText: 'Search Conditions',
                    ),
                    onChanged: (v) => setLocal(() => query = v),
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: ListView.builder(
                      itemCount: filtered.length,
                      itemBuilder: (_, i) {
                        final name = filtered[i];
                        final isAdded = added.contains(name);
                        return ListTile(
                          key: ValueKey('condition_option_$name'),
                          title: Text(
                            name,
                            style: TextStyle(
                              color: NotelColors.textPrimary,
                              // R49 preservation: ListTile titles
                              // inherit theme titleMedium, which R49
                              // made bold; w500 preserves the
                              // pre-round weight of this picker.
                              fontWeight: FontWeight.w500,
                              fontSize: 13,
                            ),
                          ),
                          trailing: isAdded
                              ? const Icon(
                                  Icons.check,
                                  color: NotelColors.primary,
                                  size: 18,
                                )
                              : null,
                          onTap: () async {
                            // Native toggles the condition in place and
                            // each change syncs immediately.
                            if (isAdded) {
                              await _removeCondition(name);
                            } else {
                              await _saveConditions([..._conditionNames, name]);
                            }
                            setLocal(() {});
                          },
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                key: const ValueKey('condition_done'),
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text(
                  'Done',
                  style: TextStyle(color: NotelColors.primary),
                ),
              ),
            ],
          );
        },
      ),
    );
    // Controller intentionally not disposed — see nickname dialog note.
  }

  /// Native `syncHealthProfile` (SettingsViewModel.kt:665-694): read
  /// the latest Health Connect weight/height, round to whole pounds /
  /// inches exactly as native does, keep age/gender as they are, and
  /// save through the same profile push as Edit Profile. When Health
  /// Connect holds neither value, nothing is saved and the user is
  /// told plainly.
  Future<void> _autoFillFromHealthConnect() async {
    final hc = widget.healthConnectService ?? HealthConnectService();
    double? weightKg;
    double? heightCm;
    try {
      weightKg = await hc.readLatestWeightKg();
    } catch (_) {
      weightKg = null;
    }
    try {
      heightCm = await hc.readLatestHeightCm();
    } catch (_) {
      heightCm = null;
    }
    if (!mounted) return;
    if ((weightKg == null || weightKg <= 0) &&
        (heightCm == null || heightCm <= 0)) {
      final code = hc.lastReadErrorCode;
      _snack(
        code != null
            ? 'Could not read Health Connect data.'
            : 'No weight or height found in Health Connect yet.',
      );
      return;
    }
    final fields = <String, dynamic>{};
    double? newWeightKg;
    double? newHeightCm;
    if (weightKg != null && weightKg > 0) {
      // Native rounds the HC value to whole pounds before saving.
      newWeightKg = (weightKg * 2.20462).round() / 2.20462;
      fields['weightKg'] = newWeightKg;
    }
    if (heightCm != null && heightCm > 0) {
      // Native rounds the HC value to whole inches before saving.
      newHeightCm = (heightCm / 2.54).round() * 2.54;
      fields['heightCm'] = newHeightCm;
    }
    final ok = await _pushProfile(fields);
    if (ok && mounted) {
      setState(
        () => _data = _data.copyWith(
          weightKg: newWeightKg,
          heightCm: newHeightCm,
        ),
      );
      _snack('Profile updated from Health Connect.');
    }
  }

  /// Native User Profile delete dialog (SettingsScreen.kt:3414-3456).
  Future<void> _showDeleteAccountDialog() async {
    var deleting = false;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          backgroundColor: NotelColors.surface,
          title: Text(
            'Delete Account and Data?',
            style: TextStyle(
              color: NotelColors.textPrimary,
              fontWeight: FontWeight.bold,
            ),
          ),
          content: Text(
            'This action is permanent and cannot be undone. All your notes, history, files, health sync logs, and account profiles will be instantly purged from our servers and database.',
            style: TextStyle(color: NotelColors.textSecondary, fontSize: 14),
          ),
          actions: [
            TextButton(
              onPressed: deleting ? null : () => Navigator.of(ctx).pop(),
              child: Text(
                'Cancel',
                style: TextStyle(color: NotelColors.textSecondary),
              ),
            ),
            TextButton(
              key: const ValueKey('confirm_delete_account'),
              onPressed: deleting
                  ? null
                  : () async {
                      setLocal(() => deleting = true);
                      bool ok;
                      try {
                        ok = await _actions.deleteAccount();
                      } catch (_) {
                        ok = false;
                      }
                      if (!mounted) return;
                      if (ok) {
                        if (ctx.mounted) Navigator.of(ctx).pop();
                        widget.onLogout?.call();
                      } else {
                        if (ctx.mounted) Navigator.of(ctx).pop();
                        setState(
                          () => _deleteError = 'Could not delete your account. Check your connection and try again.',
                        );
                      }
                    },
              child: Text(
                deleting ? 'Deleting...' : 'Delete Permanently',
                style: TextStyle(color: NotelColors.error),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The profile-picture picker dialog (Nov 23, 2026): all 15
/// catalog icons in a 3-column circular grid; the current pick is
/// ringed in the brand primary with a check badge. A tap saves
/// immediately through [onPick] (the Settings _pushProfile choke
/// point): the dialog closes only when the save lands, so a failed
/// save leaves the picker open over the unchanged card picture
/// while _pushProfile's own snack surfaces the failure. While a
/// save is in flight the cells are inert, so a double-tap cannot
/// push twice.
///
/// Juno copy (byte-exact): title 'Choose a Profile Picture'
/// (heading), helper line 'Tap a picture to save it. Your friends
/// will see it next to your name.' directly under the title.
/// Juno a11y: each cell is ONE focusable element whose label is
/// the display name only; selection rides the platform selected
/// flag; the artwork inside is excluded from semantics.
class _AvatarPickerDialog extends StatefulWidget {
  final String currentAvatarId;
  final Future<bool> Function(String avatarId) onPick;

  const _AvatarPickerDialog({
    required this.currentAvatarId,
    required this.onPick,
  });

  @override
  State<_AvatarPickerDialog> createState() => _AvatarPickerDialogState();
}

class _AvatarPickerDialogState extends State<_AvatarPickerDialog> {
  bool _saving = false;

  Future<void> _tap(AvatarOption option) async {
    if (_saving) return;
    setState(() => _saving = true);
    final ok = await widget.onPick(option.id);
    if (!mounted) return;
    if (ok) {
      Navigator.of(context).pop();
    } else {
      setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: NotelColors.surface,
      title: Semantics(
        header: true,
        child: Text(
          'Choose a Profile Picture',
          style: TextStyle(
            color: NotelColors.textPrimary,
            fontWeight: FontWeight.bold,
          ),
        ),
      ),
      content: SizedBox(
        width: double.maxFinite,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Tap a picture to save it. Your friends will see it next to your name.',
                style: TextStyle(
                  color: NotelColors.textSecondary,
                  fontSize: 13,
                ),
              ),
              const SizedBox(height: 16),
              GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: kAvatarCatalog.length,
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 3,
                  mainAxisSpacing: 12,
                  crossAxisSpacing: 12,
                ),
                itemBuilder: (ctx, i) {
                  final option = kAvatarCatalog[i];
                  final selected = option.id == widget.currentAvatarId;
                  return Semantics(
                    button: true,
                    selected: selected,
                    label: option.name,
                    child: InkWell(
                      key: ValueKey('avatar_option_${option.id}'),
                      customBorder: const CircleBorder(),
                      onTap: _saving ? null : () => _tap(option),
                      child: ExcludeSemantics(
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            Padding(
                              padding: const EdgeInsets.all(4),
                              // Perf-lag fix (Nov 23, 2026): decode
                              // at the cell's extent (×3 DPR cap,
                              // avatarDecodeExtent) instead of the
                              // full 480×480 for all 15 cells.
                              child: LayoutBuilder(
                                builder: (ctx, constraints) {
                                  final extent = constraints.maxWidth.isFinite
                                      ? constraints.maxWidth
                                      : constraints.maxHeight;
                                  final decode = avatarDecodeExtent(
                                    extent.isFinite && extent > 0 ? extent : 48,
                                  );
                                  return ClipOval(
                                    child: Image.asset(
                                      option.asset,
                                      fit: BoxFit.cover,
                                      cacheWidth: decode,
                                      cacheHeight: decode,
                                    ),
                                  );
                                },
                              ),
                            ),
                            if (selected)
                              Container(
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: NotelColors.primary,
                                    width: 3,
                                  ),
                                ),
                              ),
                            if (selected)
                              Positioned(
                                right: 0,
                                bottom: 0,
                                child: Container(
                                  width: 22,
                                  height: 22,
                                  decoration: const BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: NotelColors.primary,
                                  ),
                                  child: const Icon(
                                    Icons.check,
                                    size: 14,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: Text(
            'Cancel',
            style: TextStyle(color: NotelColors.textSecondary),
          ),
        ),
      ],
    );
  }
}
