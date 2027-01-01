import 'dart:convert';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Round 29 — on-device-only Settings values.
///
/// Native audit (SettingsScreen.kt + SettingsViewModel.kt +
/// NotelPreferences.kt): a handful of settings live ONLY in the native
/// DataStore and are NEVER sent to the server (they are absent from
/// `SyncProfileRequest`, JotApi.kt:219-261, and from
/// `SyncManager.pushProfileData`):
/// - `show_nav_labels` (bool, default true) — NotelPreferences.kt:162
/// - `theme_mode` (string "DARK"|"LIGHT"|"SYSTEM", default DARK) — :163
/// - `user_context_hidden` (bool, default true) — :127 key, :619 default
/// - `tabs_lab_checkin_reminder_enabled` (bool, default true) — :111.
///   Native arms/cancels a 4 AM alarm when this flips; Round 30 wires
///   the Flutter equivalent (ReminderSync in notification_service.dart
///   schedules/cancels the check-in notification with the toggle).
///   VC 100138: the Flutter schedule is now a gated 8 PM one-shot
///   projection (20:00, skipping Tabs days already checked in), not
///   the daily 4 AM notification.
/// - `google_calendar_connected` / `google_calendar_email` and
///   `google_account_connected` / `google_account_email` — native
///   keeps all four in DataStore only (NotelPreferences.kt:155-156,
///   :329-336 and the google-account equivalents); never synced.
/// - `last_sync_time` (epoch ms, default 0) — :128. Native updates it
///   on every successful profile push/pull; the Flutter Settings
///   "Sync Now" stamps it after a successful pull.
///
/// This store mirrors those keys with the app's existing local-storage
/// approach — flutter_secure_storage (Android Keystore-backed
/// EncryptedSharedPreferences), the same store the session and the
/// account-bound caches use. Injectable read/write/delete for tests,
/// following the caches' pattern.
///
/// Customize-wiring fix (Oct 2026): the store is a [ChangeNotifier]
/// and [setShowNavLabels] notifies after the write lands. That is
/// the live-refresh channel for the one preference with a live
/// consumer outside the writing screen: MainShell observes the
/// SHARED store instance it hands to Settings, so flipping the
/// Customize toggle updates the visible dock on the same screen,
/// with no tab switch. Storage stays the source of truth —
/// listeners re-read the key, they never receive a pushed value —
/// and a cold restart re-seeds from storage exactly as before.
/// Notification is deliberately scoped to the setters whose keys
/// have a cross-screen live consumer: [setShowNavLabels], —
/// since the Nav Bar Style package (Nov 24, 2026) —
/// [setNavBarStyle], and — since the theme-mode package
/// (Nov 27, 2026) — [setThemeMode]; no other key has one today.
/// Nav Bar Style (Nov 24, 2026): the bottom navigation bar's
/// style. [solid] is the NEW default for everyone — a fresh
/// install, an unreadable store, and a stored garbage value all
/// resolve to it, and the legacy liquid-glass bool's value does
/// NOT carry over (founder: "Default is Solid for everyone").
/// [liquidGlass] is the shipped PR #170 dock (the DARK liquid
/// glass), selected explicitly in Settings -> Customize.
/// [liquidGlassLight] (Nav Bar Style Fixes package, Nov 24,
/// 2026) is the LIGHT liquid glass: the pre-PR #170 milky dock,
/// mounted by MainShell through NavDockLightGlass on NavDock's
/// legacy (liquidGlass: false) path — the founder: "There's
/// only one liquid glass thing when in reality there should be
/// the light and the dark one."
enum NavBarStyle { solid, liquidGlass, liquidGlassLight }

class SettingsStore extends ChangeNotifier {
  static const showNavLabelsKey = 'settings_show_nav_labels';
  // Nav Bar Liquid Glass package (Nov 24, 2026): the founder's
  // on/off switch for the dock's liquid-glass material. Device-
  // only like every key in this store; default ON (the glass is
  // the new dock look; OFF renders the pre-package dock exactly).
  // Nav Bar Style package (Nov 24, 2026): SUPERSEDED by
  // [navBarStyleKey] below — consumers read the style. Vera
  // adjudicated the legacy accessors in review (PR #172, §7)
  // and they were removed; this key remains only for clear()'s
  // wipe list and the legacy-seed reads in tests.
  static const liquidGlassKey = 'settings_liquid_glass';
  // Nav Bar Style package (Nov 24, 2026): the style preference
  // superseding the liquid-glass bool. Stored values: 'solid' /
  // 'liquid_glass' (dark glass) / 'liquid_glass_light' (light
  // glass, added by the Nav Bar Style Fixes package — existing
  // stored values keep their exact meaning). Device-only like
  // every key in this store,
  // and deliberately NOT in migration_bundle.dart's curated
  // settings list (coordinator ruling, same as PR #170: a
  // device-only appearance pref; the default applies on
  // migrated installs).
  static const navBarStyleKey = 'settings_nav_bar_style';
  static const themeModeKey = 'settings_theme_mode';
  // Legacy default-ON key is intentionally ignored. It cannot demonstrate
  // explicit consent. Versioned consent is local-only and bound to the local
  // auth generation, never an email, account ID, token or analytics property.
  static const usageAnalyticsKey = 'settings_usage_analytics_enabled';
  static const usageAnalyticsConsentKey = 'settings_usage_analytics_consent';
  static const usageAnalyticsConsentVersion = 'v2-first-party';
  static const anonymousAnalyticsConsentKey = 'settings_anonymous_analytics_consent';
  // Opening sound (Dec 2, 2026): the Settings → Customize
  // "Opening sound" toggle for the opening splash's one
  // heartbeat. Default ON (the shipped behavior). Device-only
  // like every key in this store; read by the splash at fire
  // time — OFF means the heartbeat player is never invoked.
  static const openingSoundKey = 'settings_opening_sound_enabled';
  static const userContextHiddenKey = 'settings_user_context_hidden';
  static const checkInReminderKey = 'settings_checkin_reminder_enabled';
  static const batteryDepletionAlertsKey = 'settings_battery_depletion_alerts_enabled';
  static const lastSyncTimeKey = 'settings_last_sync_time';
  static const googleCalendarConnectedKey =
      'settings_google_calendar_connected';
  static const googleCalendarEmailKey = 'settings_google_calendar_email';
  static const googleAccountConnectedKey =
      'settings_google_account_connected';
  static const googleAccountEmailKey = 'settings_google_account_email';
  // Sign in with Apple — the Apple Account connected flag + email,
  // mirroring the Google account keys above: device-only, never
  // synced, written by the Settings link flow and seeded by Apple
  // sign-in itself (login_screen.dart).
  static const appleAccountConnectedKey =
      'settings_apple_account_connected';
  static const appleAccountEmailKey = 'settings_apple_account_email';
  // Dev-only app background override (founder direction Nov 19,
  // 2026): a '#RRGGBB' hex string set from the Developer Terminal
  // by `dev_access` accounts only. Device-only like every key in
  // this store — it is absent from the sync/profile payloads by
  // construction (this store is never serialized into a push).
  static const appBackgroundColorKey = 'settings_app_background_color';
  // Round 66 — Progress Reports prefs (native NotelPreferences:
  // LAST_REPORT_TYPE / LAST_REPORT_RANGE_30D / LAST_REPORT_EXPORT_TIME
  // / APPOINTMENT_DATE / APPOINTMENT_REPORT_TYPE, DataStore-only).
  static const reportLastTypeKey = 'progress_report_last_type';
  static const reportLastRange30dKey = 'progress_report_last_range_30d';
  static const reportLastExportKey = 'progress_report_last_export_ms';
  // Unified Report: the most recent completed report's
  // computedMetrics object (JSON), persisted so the Progress
  // Reports screen's "Latest report" featured card survives
  // across opens. Display data only — the server object is the
  // fact source at generation time.
  static const reportLastMetricsKey = 'progress_report_last_metrics_json';
  static const reportLastPdfPathKey = 'progress_report_last_pdf_path';
  static const reportLastPdfNameKey = 'progress_report_last_pdf_name';
  static const reportLastMetricsMsKey = 'progress_report_last_metrics_ms';
  static const reportPdfThemeKey = 'progress_report_pdf_theme';
  static const reportFocusLabelsKey = 'progress_report_focus_labels';
  static const reportAppointmentDateKey =
      'progress_report_appointment_date';
  static const reportAppointmentTypeKey =
      'progress_report_appointment_type';
  // Appointment Prep Automation (Package B, Dec 2026): the armed
  // appointment-prep list (JSON) that supersedes the legacy
  // single-date keys above. The legacy keys remain only as the
  // migration source (see appointment_prep.dart). Device-only,
  // account-bound like the legacy keys: wiped by [clear] and by
  // the account-identity wipe.
  static const reportAppointmentsV1Key = 'progress_report_appointments_v1';
  // Background Generation package (2026-11-24, Juno Flag BG-4):
  // the epoch-ms instant the user last tapped "Not now" on the
  // weekly background-access ask. The ask is suppressed for
  // exactly 28 days from this stamp, persisted across restarts.
  // Device-only like every key in this store.
  static const weeklyBgAskDismissedAtKey =
      'weekly_bg_ask_dismissed_at_ms';
  // Counter-mutation durability (Oct 2026) — locally persisted
  // deleted-event-counter tombstones (native parity:
  // `deletedEventCounterIds` in NotelPreferences, filtered in
  // SyncManager's pull merge). Device-only, like every key in this
  // store: the ids are the user's own counter ids, are never sent
  // to the server, and are wiped by [clear] on explicit logout /
  // account deletion with the rest of the account-bound state —
  // and, since the correction round (Juno C2), by
  // [clearDeletedCounterIds] on a forced session expiry, which
  // previously left them behind.
  static const deletedCounterIdsKey = 'settings_deleted_counter_ids';
  static const deletedCounterOwnerKey =
      'settings_deleted_counter_owner';
  // Phase 1 item 4 (Oct 2026) — salt & fluid tracking settings:
  // the versioned intake-target history and the remembered
  // quick-add preset amounts, each one JSON blob. Device-local
  // like every key in this store (the intake ENTRIES are the
  // durable, synced record; targets/presets are settings).
  static const intakeTargetsKey = 'intake_targets_v1';
  static const intakePresetsKey = 'intake_presets_v1';
  // Founder seed findings (Oct 28, 2026) — owner stamp for the
  // account-identity keys in this store (Google account / calendar
  // emails + connected flags, report appointment prefs). The store
  // as a whole is device-level (theme, nav, toggles survive account
  // switches by design); the identity keys are one account's data
  // and are owner-checked like the tombstones above.
  static const identityOwnerEmailKey = 'settings_identity_owner_email';

  // Home mock redesign (Dec 18, 2026): the three Home vitals rings'
  // chosen metrics, left to right, as comma-separated
  // SnapshotMetric stable keys. Device-only appearance pref; the
  // defaults (Calories, Sleep, Resting HR) apply when unset.
  static const homeRingMetricsKey = 'settings_home_ring_metrics';

  /// The Home Total cal ring's whole-day burn reference in kcal,
  /// worked out from the profile (Dec 31 2026). Cached so the ring
  /// gauges against the user's own day on the first frame and while
  /// offline, instead of starting on the adult average and jumping.
  static const dailyEnergyReferenceKey = 'settings_daily_energy_reference';

  // Research redesign (Dec 23, 2026): the ids of research library
  // entries the user has opened, comma-separated. Drives the
  // "Read 2 of 3" progress line and the read check on each row.
  // Device-level like the rest of this store.
  static const researchReadEntriesKey = 'settings_research_read_entries';

  Future<String?> Function(String key) _read =
      (key) => const FlutterSecureStorage().read(key: key);
  Future<void> Function(String key, String value) _write =
      (key, value) =>
          const FlutterSecureStorage().write(key: key, value: value);
  Future<void> Function(String key) _delete =
      (key) => const FlutterSecureStorage().delete(key: key);

  SettingsStore();

  SettingsStore._(this._read, this._write, this._delete);

  @visibleForTesting
  factory SettingsStore.withStorage({
    required Future<String?> Function(String key) read,
    required Future<void> Function(String key, String value) write,
    required Future<void> Function(String key) delete,
  }) =>
      SettingsStore._(read, write, delete);

  // A per-receipt in-flight lock prevents two concurrent Home instances
  // presenting the same owner/day/kind. Do not chain unrelated owners' I/O.
  // The storage key is a digest and the value a marker, no health values.
  static final Set<String> _banditHeadsUpClaims = {};

  Future<bool> claimBanditHeadsUp({
    required String owner,
    required String date,
    required String insightKey,
  }) async {
    final normalized = owner.trim().toLowerCase();
    if (normalized.isEmpty || date.isEmpty || insightKey.isEmpty) return false;
    final id = sha256.convert(utf8.encode(jsonEncode([
      normalized, date, insightKey,
    ])));
    final key = 'bandit_heads_up_seen_$id';
    if (!_banditHeadsUpClaims.add(key)) return false;
    try {
      if (await _read(key) != null) return false;
      await _write(key, '1');
      return true;
    } catch (_) {
      return false;
    } finally {
      _banditHeadsUpClaims.remove(key);
    }
  }

  /// Ids of research entries the user has opened. Empty when never
  /// set or unreadable.
  Future<Set<String>> getResearchReadEntryIds() async {
    try {
      final v = await _read(researchReadEntriesKey);
      if (v == null || v.isEmpty) return <String>{};
      return v.split(',').where((e) => e.isNotEmpty).toSet();
    } catch (_) {
      return <String>{};
    }
  }

  Future<void> setResearchReadEntryIds(Set<String> ids) async {
    try {
      await _write(researchReadEntriesKey, ids.join(','));
    } catch (_) {}
  }

  /// The Home rings' stored metric keys (left to right), or null
  /// when never set or unreadable — callers apply their defaults.
  Future<List<String>?> getHomeRingMetricKeys() async {
    try {
      final v = await _read(homeRingMetricsKey);
      if (v == null || v.isEmpty) return null;
      return v.split(',');
    } catch (_) {
      return null;
    }
  }

  /// The cached Total cal reference, or null when never stored or
  /// unreadable — callers fall back to the adult average.
  Future<double?> getDailyEnergyReference() async {
    try {
      final v = await _read(dailyEnergyReferenceKey);
      if (v == null || v.isEmpty) return null;
      return double.tryParse(v);
    } catch (_) {
      return null;
    }
  }

  Future<void> setDailyEnergyReference(double kcal) async {
    try {
      await _write(dailyEnergyReferenceKey, kcal.toString());
    } catch (_) {}
  }

  Future<void> setHomeRingMetricKeys(List<String> keys) async {
    try {
      await _write(homeRingMetricsKey, keys.join(','));
    } catch (_) {}
  }

  Future<bool> _readBool(String key, bool fallback) async {
    try {
      final v = await _read(key);
      if (v == 'true') return true;
      if (v == 'false') return false;
    } catch (_) {}
    return fallback;
  }

  Future<void> _writeBool(String key, bool value) =>
      _write(key, value ? 'true' : 'false');

  /// Native default true (NotelPreferences.kt:269).
  Future<bool> getShowNavLabels() => _readBool(showNavLabelsKey, true);

  /// Writes the preference, then notifies listeners (see the class
  /// doc): observers re-read the key from storage. If the write
  /// itself throws, no notification fires and the error propagates
  /// exactly as it did before this channel existed.
  Future<void> setShowNavLabels(bool v) async {
    await _writeBool(showNavLabelsKey, v);
    notifyListeners();
  }

  /// Nav Bar Style: the stored style if present and valid;
  /// [NavBarStyle.solid] in EVERY other case — absent,
  /// unreadable, garbage, AND regardless of the legacy
  /// [liquidGlassKey] value (the founder's default-is-Solid
  /// ruling supersedes the bool, including glass-on installs).
  /// Never throws.
  Future<NavBarStyle> getNavBarStyle() async {
    try {
      final v = await _read(navBarStyleKey);
      if (v == 'liquid_glass') return NavBarStyle.liquidGlass;
      if (v == 'liquid_glass_light') {
        return NavBarStyle.liquidGlassLight;
      }
      if (v == 'solid') return NavBarStyle.solid;
    } catch (_) {}
    return NavBarStyle.solid;
  }

  /// Writes the style, then notifies listeners (the same live
  /// channel as [setShowNavLabels]): observers re-read the key
  /// from storage.
  Future<void> setNavBarStyle(NavBarStyle v) async {
    await _write(
      navBarStyleKey,
      switch (v) {
        NavBarStyle.solid => 'solid',
        NavBarStyle.liquidGlass => 'liquid_glass',
        NavBarStyle.liquidGlassLight => 'liquid_glass_light',
      },
    );
    notifyListeners();
  }

  /// Native default "DARK" (NotelPreferences.kt:163 comment).
  Future<String> getThemeMode() async {
    try {
      final v = await _read(themeModeKey);
      if (v == 'LIGHT' || v == 'DARK' || v == 'SYSTEM') return v!;
    } catch (_) {}
    return 'DARK';
  }

  /// Writes the mode, then notifies listeners (theme-mode
  /// package, Nov 27, 2026): the mode now has a cross-screen live
  /// consumer — the app root resolves the app's theme from it —
  /// so it joins [setShowNavLabels] / [setNavBarStyle] on the
  /// notification channel. Storage stays the source of truth;
  /// listeners re-read the key.
  Future<void> setThemeMode(String v) async {
    await _write(themeModeKey, v);
    notifyListeners();
  }

  /// The only positive answer is an explicit current-version grant for
  /// this authenticated local session generation. Legacy ON, an unreadable
  /// value, no active session, an old version, and a different generation
  /// all fail closed. The local generation is never sent to analytics.
  Future<bool> getUsageAnalyticsEnabled({int? sessionGeneration}) async {
    if (sessionGeneration == null || sessionGeneration < 0) return false;
    try {
      return await _read(usageAnalyticsConsentKey) ==
          '$usageAnalyticsConsentVersion:$sessionGeneration:granted';
    } catch (_) {
      return false;
    }
  }

  Future<void> setUsageAnalyticsEnabled(bool v, {int? sessionGeneration}) async {
    if (v && (sessionGeneration == null || sessionGeneration < 0)) {
      throw StateError('Usage analytics needs an active session');
    }
    await _write(
      usageAnalyticsConsentKey,
      v ? '$usageAnalyticsConsentVersion:$sessionGeneration:granted'
        : '$usageAnalyticsConsentVersion:declined',
    );
    notifyListeners();
  }

  /// Explicit pre-account consent, separate from every account or auth
  /// generation. No legacy or post-account preference can imply this choice.
  Future<bool> getAnonymousAnalyticsEnabled() async {
    try {
      return await _read(anonymousAnalyticsConsentKey) ==
          '$usageAnalyticsConsentVersion:anonymous:granted';
    } catch (_) { return false; }
  }

  Future<void> setAnonymousAnalyticsEnabled(bool value) async {
    await _write(anonymousAnalyticsConsentKey, value
        ? '$usageAnalyticsConsentVersion:anonymous:granted'
        : '$usageAnalyticsConsentVersion:anonymous:declined');
    notifyListeners();
  }

  /// Opening sound: default ON (an unset, unreadable, or
  /// garbage value all read as ON — the sound is the shipped
  /// behavior and a broken read must never silence it). No
  /// notification: the only consumer is the splash at the next
  /// cold start, which re-reads the key then.
  Future<bool> getOpeningSoundEnabled() =>
      _readBool(openingSoundKey, true);
  Future<void> setOpeningSoundEnabled(bool v) =>
      _writeBool(openingSoundKey, v);

  /// The dev-only app background override as a '#RRGGBB' string,
  /// or null when unset (the resolved background is then the
  /// shipped default). Never throws — an unreadable store reads
  /// as unset, exactly like the other keys in this store.
  Future<String?> getAppBackgroundColorHex() async {
    try {
      final v = await _read(appBackgroundColorKey);
      if (v != null && v.isNotEmpty) return v;
    } catch (_) {}
    return null;
  }

  /// Persists the override hex; null DELETES the key, returning
  /// the device to the unset/default state.
  Future<void> setAppBackgroundColorHex(String? hex) => hex == null
      ? _delete(appBackgroundColorKey)
      : _write(appBackgroundColorKey, hex);

  /// Native default true (NotelPreferences.kt:619, `?: true`).
  Future<bool> getUserContextHidden() =>
      _readBool(userContextHiddenKey, true);
  Future<void> setUserContextHidden(bool v) =>
      _writeBool(userContextHiddenKey, v);

  /// Native default true (NotelPreferences.kt:424).
  Future<bool> getCheckInReminderEnabled() =>
      _readBool(checkInReminderKey, true);
  Future<void> setCheckInReminderEnabled(bool v) =>
      _writeBool(checkInReminderKey, v);

  /// A device-only preference, default on; the OS must also permit the
  /// notification and its channel. Fail closed on unreadable settings.
  Future<bool> getBatteryDepletionAlertsEnabled() async {
    try {
      final value = await _read(batteryDepletionAlertsKey);
      return value == null || value == 'true';
    } catch (_) {
      return false;
    }
  }

  Future<void> setBatteryDepletionAlertsEnabled(bool enabled) =>
      _writeBool(batteryDepletionAlertsKey, enabled);

  Future<int> getLastSyncTimeMs() async {
    try {
      return int.tryParse(await _read(lastSyncTimeKey) ?? '') ?? 0;
    } catch (_) {
      return 0;
    }
  }

  Future<void> setLastSyncTimeMs(int ms) =>
      _write(lastSyncTimeKey, '$ms');

  /// Native default false (NotelPreferences.kt:329).
  Future<bool> getGoogleCalendarConnected() =>
      _readBool(googleCalendarConnectedKey, false);
  Future<void> setGoogleCalendarConnected(bool v) =>
      _writeBool(googleCalendarConnectedKey, v);

  Future<String> getGoogleCalendarEmail() async {
    try {
      return await _read(googleCalendarEmailKey) ?? '';
    } catch (_) {
      return '';
    }
  }

  Future<void> setGoogleCalendarEmail(String v) =>
      _write(googleCalendarEmailKey, v);

  /// Native default false.
  Future<bool> getGoogleAccountConnected() =>
      _readBool(googleAccountConnectedKey, false);
  Future<void> setGoogleAccountConnected(bool v) =>
      _writeBool(googleAccountConnectedKey, v);

  Future<String> getGoogleAccountEmail() async {
    try {
      return await _read(googleAccountEmailKey) ?? '';
    } catch (_) {
      return '';
    }
  }

  Future<void> setGoogleAccountEmail(String v) =>
      _write(googleAccountEmailKey, v);

  /// Sign in with Apple — mirrors [getGoogleAccountConnected].
  Future<bool> getAppleAccountConnected() =>
      _readBool(appleAccountConnectedKey, false);
  Future<void> setAppleAccountConnected(bool v) =>
      _writeBool(appleAccountConnectedKey, v);

  Future<String> getAppleAccountEmail() async {
    try {
      return await _read(appleAccountEmailKey) ?? '';
    } catch (_) {
      return '';
    }
  }

  Future<void> setAppleAccountEmail(String v) =>
      _write(appleAccountEmailKey, v);

  /// R4 (Wrapped package, Dec 2026) — reconciles the Connected
  /// Apps flags from SERVER truth (an auth response or the profile
  /// pull). A null flag means the server response did not carry
  /// that field: UNKNOWN — the current local flag is kept, never
  /// overwritten with false. A non-null flag is authoritative and
  /// is written verbatim. Never throws.
  Future<void> seedIdentityFlags({
    bool? googleConnected,
    bool? appleConnected,
  }) async {
    try {
      if (googleConnected != null) {
        await setGoogleAccountConnected(googleConnected);
      }
      if (appleConnected != null) {
        await setAppleAccountConnected(appleConnected);
      }
    } catch (_) {}
  }

  // ── Round 66 — Progress Reports prefs ───────────────────────────

  /// Native default "health" (NotelPreferences.lastReportType).
  Future<String> getReportLastType() async {
    try {
      final v = await _read(reportLastTypeKey);
      if (v == 'health' || v == 'training' || v == 'custom') return v!;
    } catch (_) {}
    return 'health';
  }

  Future<void> setReportLastType(String v) => _write(reportLastTypeKey, v);

  /// Native default true (NotelPreferences.lastReportRange30d).
  Future<bool> getReportLastRange30d() =>
      _readBool(reportLastRange30dKey, true);
  Future<void> setReportLastRange30d(bool v) =>
      _writeBool(reportLastRange30dKey, v);

  Future<int> getReportLastExportMs() async {
    try {
      return int.tryParse(await _read(reportLastExportKey) ?? '') ?? 0;
    } catch (_) {
      return 0;
    }
  }

  Future<void> setReportLastExportMs(int ms) =>
      _write(reportLastExportKey, '$ms');

  Future<String?> getReportLastMetricsJson() async {
    try {
      final v = await _read(reportLastMetricsKey);
      return (v == null || v.isEmpty) ? null : v;
    } catch (_) {
      return null;
    }
  }

  Future<void> setReportLastMetricsJson(String? v) =>
      _write(reportLastMetricsKey, v ?? '');

  Future<String?> getReportLastPdfPath() async {
    try {
      final v = await _read(reportLastPdfPathKey);
      return (v == null || v.isEmpty) ? null : v;
    } catch (_) {
      return null;
    }
  }

  Future<void> setReportLastPdfPath(String? v) =>
      _write(reportLastPdfPathKey, v ?? '');

  Future<String?> getReportLastPdfName() async {
    try {
      final v = await _read(reportLastPdfNameKey);
      return (v == null || v.isEmpty) ? null : v;
    } catch (_) {
      return null;
    }
  }

  Future<void> setReportLastPdfName(String? v) =>
      _write(reportLastPdfNameKey, v ?? '');

  Future<int> getReportLastMetricsMs() async {
    try {
      return int.tryParse(await _read(reportLastMetricsMsKey) ?? '') ?? 0;
    } catch (_) {
      return 0;
    }
  }

  Future<void> setReportLastMetricsMs(int ms) =>
      _write(reportLastMetricsMsKey, '$ms');

  /// The designed report's saved PDF theme choice (Designed
  /// Report package, ACCEPTANCE Rendering Standard): 'light'
  /// (the default) or 'dark'. Generation reads this; the weekly
  /// auto-generation uses the same saved choice.
  Future<String> getReportPdfTheme() async {
    try {
      final v = await _read(reportPdfThemeKey);
      if (v == 'dark') return 'dark';
    } catch (_) {}
    return 'light';
  }

  Future<void> setReportPdfTheme(String v) =>
      _write(reportPdfThemeKey, v == 'dark' ? 'dark' : 'light');

  /// The user's saved report-focus correction (labels joined by
  /// '|'), or null when no correction has been saved. This is the
  /// on-device copy; the server preference (Mason's endpoint, see
  /// report_focus_client.dart) outranks inference once it lands.
  Future<List<String>?> getReportFocusLabels() async {
    try {
      final v = await _read(reportFocusLabelsKey);
      if (v == null || v.isEmpty) return null;
      return v.split('|').where((e) => e.isNotEmpty).toList();
    } catch (_) {
      return null;
    }
  }

  Future<void> setReportFocusLabels(List<String> labels) =>
      _write(reportFocusLabelsKey, labels.join('|'));

  /// Saved appointment date as ISO `yyyy-MM-dd`, or null when none.
  Future<String?> getReportAppointmentDate() async {
    try {
      final v = await _read(reportAppointmentDateKey);
      return (v == null || v.isEmpty) ? null : v;
    } catch (_) {
      return null;
    }
  }

  Future<void> setReportAppointmentDate(String? iso) =>
      iso == null ? _delete(reportAppointmentDateKey) : _write(reportAppointmentDateKey, iso);

  /// Native default "health" (NotelPreferences.appointmentReportType).
  Future<String> getReportAppointmentType() async {
    try {
      final v = await _read(reportAppointmentTypeKey);
      if (v == 'health' || v == 'training' || v == 'custom') return v!;
    } catch (_) {}
    return 'health';
  }

  Future<void> setReportAppointmentType(String v) =>
      _write(reportAppointmentTypeKey, v);

  /// The armed appointment-prep list as a raw JSON string, or
  /// null when the key was never written (the migration signal —
  /// see appointment_prep.dart). A storage failure reads as null;
  /// the migration then re-runs on a later load, and it is
  /// idempotent, so a re-run is harmless.
  Future<String?> getReportAppointmentsV1() async {
    try {
      final v = await _read(reportAppointmentsV1Key);
      return (v == null || v.isEmpty) ? null : v;
    } catch (_) {
      return null;
    }
  }

  Future<void> setReportAppointmentsV1(String? json) => json == null
      ? _delete(reportAppointmentsV1Key)
      : _write(reportAppointmentsV1Key, json);

  /// Deletes BOTH legacy single-appointment keys (the Package B
  /// migration's cleanup step). Never throws.
  Future<void> clearReportAppointmentLegacy() async {
    try {
      await _delete(reportAppointmentDateKey);
    } catch (_) {}
    try {
      await _delete(reportAppointmentTypeKey);
    } catch (_) {}
  }

  /// The background-access ask's dismissal stamp (epoch ms), or
  /// null when the ask was never dismissed. A storage failure
  /// reads as never-dismissed (the ask may show; it can never be
  /// wrongly suppressed forever by a broken read).
  Future<int?> getWeeklyBgAskDismissedAtMs() async {
    try {
      final v = await _read(weeklyBgAskDismissedAtKey);
      return v == null ? null : int.tryParse(v);
    } catch (_) {
      return null;
    }
  }

  Future<void> setWeeklyBgAskDismissedAtMs(int ms) =>
      _write(weeklyBgAskDismissedAtKey, '$ms');

  // ── Counter delete tombstones (Oct 2026) ──────────────────────

  static String? _normalizeOwner(String? email) {
    final e = email?.trim().toLowerCase();
    return (e == null || e.isEmpty) ? null : e;
  }

  /// The stored tombstone ids with NO owner logic applied.
  /// Never throws.
  Future<Set<String>> _readRawDeletedCounterIds() async {
    try {
      final raw = await _read(deletedCounterIdsKey);
      if (raw == null || raw.isEmpty) return const {};
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const {};
      return decoded.map((e) => '$e').where((e) => e.isNotEmpty).toSet();
    } catch (_) {
      return const {};
    }
  }

  /// The locally persisted deleted-counter ids owned by
  /// [ownerEmail] (the session account email; null when unknown).
  ///
  /// Account binding (following the HomeDataCache owner pattern,
  /// adapted to this data's risk): a POSITIVE owner mismatch — a
  /// stored owner that is a DIFFERENT account — drops the set
  /// (ids deleted, the current account bound in its place) and
  /// returns empty, so one account's tombstones can never hide
  /// another account's counters. A set with NO recorded owner is
  /// ADOPTED instead (the current owner is stamped, the ids kept):
  /// it can only have been written by an email-less surface of
  /// this same install, counter ids are per-account timestamps,
  /// and the hard account-separation guarantee is [clear], which
  /// wipes these keys on explicit logout / account deletion (a
  /// forced session expiry wipes just these two keys via
  /// [clearDeletedCounterIds]).
  ///
  /// Correction round (Juno C2): when [ownerEmail] is UNKNOWN
  /// (null — an email-less surface like Research → Settings) and
  /// the stored set HAS an owner, the read returns EMPTY: the
  /// reader cannot prove the set is theirs, and the previous
  /// return-as-is behavior let a previous account's bound set
  /// filter a new account's counters through that surface. An
  /// UNOWNED set (no stored owner) is still returned as-is to a
  /// null-owner reader — it can only have been written by an
  /// email-less surface of this same install. Nothing is dropped
  /// or re-bound by a null-owner read. Never throws.
  Future<Set<String>> getDeletedCounterIds({String? ownerEmail}) async {
    try {
      final owner = _normalizeOwner(ownerEmail);
      final ids = await _readRawDeletedCounterIds();
      if (ids.isEmpty) return const {};
      final storedOwner =
          _normalizeOwner(await _read(deletedCounterOwnerKey));
      if (owner == null) {
        // Bound to SOME account, reader unknown: not provably
        // theirs — read empty (Juno C2). Unowned set: returned
        // as-is (email-less surfaces of this same install).
        return storedOwner != null ? const {} : ids;
      }
      if (storedOwner != null && storedOwner != owner) {
        // Another account's set: drop it and bind the current
        // account (HomeDataCache clearIfOwnerMismatch pattern).
        try {
          await _delete(deletedCounterIdsKey);
        } catch (_) {}
        try {
          await _write(deletedCounterOwnerKey, owner);
        } catch (_) {}
        return const {};
      }
      if (storedOwner == null) {
        // Unowned set: adopt it for the current account.
        try {
          await _write(deletedCounterOwnerKey, owner);
        } catch (_) {}
      }
      return ids;
    } catch (_) {
      return const {};
    }
  }

  /// Persists the tombstone set for [ownerEmail]. An empty set
  /// deletes the ids key (the owner key is kept/updated so the
  /// binding survives for the next write). Never throws.
  Future<void> setDeletedCounterIds(Set<String> ids,
      {String? ownerEmail}) async {
    final owner = _normalizeOwner(ownerEmail);
    try {
      if (ids.isEmpty) {
        await _delete(deletedCounterIdsKey);
      } else {
        final sorted = ids.toList()..sort();
        await _write(deletedCounterIdsKey, jsonEncode(sorted));
      }
    } catch (_) {}
    if (owner != null) {
      try {
        await _write(deletedCounterOwnerKey, owner);
      } catch (_) {}
    }
  }

  /// The set a WRITE (add/remove) merges against. An owned write
  /// uses the gated read (a positive mismatch has already dropped
  /// the foreign set there). A null-owner write comes from an
  /// email-less surface acting inside a live session — the delete
  /// it accompanies was computed from that session's own fresh
  /// pull — so it merges against the RAW stored set instead of
  /// the gated read: since Juno C2 a null-owner read of a bound
  /// set returns empty, and merging from empty would CLOBBER the
  /// session account's existing tombstones with just the new id.
  /// The stored owner binding is left untouched by null-owner
  /// writes (setDeletedCounterIds only stamps a non-null owner),
  /// and cross-account safety still comes from [clear] on
  /// logout, [clearDeletedCounterIds] on session expiry, and the
  /// owned read's mismatch drop.
  Future<Set<String>> _writeBaseDeletedCounterIds(String? ownerEmail) =>
      _normalizeOwner(ownerEmail) == null
          ? _readRawDeletedCounterIds()
          : getDeletedCounterIds(ownerEmail: ownerEmail);

  /// Adds one id to the tombstone set (idempotent). Never throws.
  Future<void> addDeletedCounterId(String id, {String? ownerEmail}) async {
    if (id.isEmpty) return;
    final ids = await _writeBaseDeletedCounterIds(ownerEmail);
    if (ids.contains(id)) return;
    await setDeletedCounterIds({...ids, id}, ownerEmail: ownerEmail);
  }

  /// Removes one id from the tombstone set. Used to roll a
  /// tombstone back when the delete push itself failed — the
  /// counter was never deleted server-side, so nothing may hide it.
  /// Never throws.
  Future<void> removeDeletedCounterId(String id,
      {String? ownerEmail}) async {
    final ids = await _writeBaseDeletedCounterIds(ownerEmail);
    if (!ids.contains(id)) return;
    await setDeletedCounterIds({...ids}..remove(id),
        ownerEmail: ownerEmail);
  }

  /// Wipes ONLY the two tombstone keys, leaving every other
  /// settings key untouched. Called on a forced session expiry
  /// (Juno C2): expiry is a logout-class event for account-bound
  /// data, but it must not reset the device-level preferences a
  /// full [clear] would — the next sign-in on this device keeps
  /// the user's theme / nav choices while inheriting NONE of the
  /// expired account's delete tombstones. Never throws.
  Future<void> clearDeletedCounterIds() async {
    for (final k in const [deletedCounterIdsKey, deletedCounterOwnerKey]) {
      try {
        await _delete(k);
      } catch (_) {}
    }
  }

  // ── Phase 1 item 4 — intake targets / presets (raw JSON) ──────

  Future<String?> getIntakeTargetsJson() async {
    try {
      return await _read(intakeTargetsKey);
    } catch (_) {
      return null;
    }
  }

  /// The intake-targets blob with NO fail-safe degradation
  /// (D-T01): a read failure THROWS instead of returning null,
  /// so callers that must distinguish "the read failed" from
  /// "nothing was ever stored" (a null / empty success) can —
  /// see [IntakeSettings.loadTargetsOrNull]. [getIntakeTargetsJson]
  /// keeps its degrade-to-null contract for its existing caller.
  Future<String?> getIntakeTargetsJsonOrThrow() =>
      _read(intakeTargetsKey);

  Future<void> setIntakeTargetsJson(String v) =>
      _write(intakeTargetsKey, v);

  Future<String?> getIntakePresetsJson() async {
    try {
      return await _read(intakePresetsKey);
    } catch (_) {
      return null;
    }
  }

  Future<void> setIntakePresetsJson(String v) =>
      _write(intakePresetsKey, v);

  /// The account-identity keys: another account's Google identity
  /// and appointment prefs must never be inherited by the next
  /// account on this device (founder seed findings, Oct 28, 2026 —
  /// before this, they survived everything but an explicit logout,
  /// so Settings → Connected Apps could show the previous account's
  /// Google email after a forced session expiry + re-login).
  static const _identityKeys = [
    googleCalendarConnectedKey,
    googleCalendarEmailKey,
    googleAccountConnectedKey,
    googleAccountEmailKey,
    appleAccountConnectedKey,
    appleAccountEmailKey,
    reportAppointmentDateKey,
    reportAppointmentTypeKey,
    reportAppointmentsV1Key,
  ];

  /// Wipes ONLY the account-identity keys, leaving device-level
  /// preferences untouched. Called on a forced session expiry,
  /// mirroring [clearDeletedCounterIds]. Never throws.
  ///
  /// R4 (Wrapped package, Dec 2026): the owner stamp itself is NO
  /// LONGER deleted here. The Dec 3 failure chain ran through this
  /// delete: forced expiry wiped the stamp, the next Google
  /// re-login seeded the connected flag, and the login funnel's
  /// owner-mismatch check — seeing no stamp — wiped the fresh seed
  /// as foreign residue, so the Connected Apps tile read
  /// disconnected until a manual re-link. Keeping the stamp lets
  /// the mismatch check recognise the returning owner.
  Future<void> clearAccountIdentity() async {
    for (final k in _identityKeys) {
      try {
        await _delete(k);
      } catch (_) {}
    }
  }

  /// Login/register ownership enforcement for the identity keys,
  /// mirroring the other account-bound stores: when the stamped
  /// owner differs from [email] — including legacy state with no
  /// stamp — the identity keys are wiped and re-stamped; device
  /// preferences are never touched. Returns true when a wipe
  /// happened. Never throws.
  Future<bool> clearIdentityIfOwnerMismatch(String? email) async {
    final e = email?.trim().toLowerCase();
    if (e == null || e.isEmpty) return false;
    try {
      final ownerRaw = await _read(identityOwnerEmailKey);
      final owner = ownerRaw?.trim().toLowerCase();
      if (owner == e) return false;
      // R4 race close (Wrapped package, Dec 2026): when the stored
      // identity email (the Google or Apple account email seeded
      // at sign-in) equals the incoming login email, the identity
      // on device IS this account's — the wipe must not run, even
      // when the owner stamp is absent (the Dec 3 sequence: forced
      // logout wiped the stamp, Google re-login seeded the flag,
      // then this check wiped the seed). Stamp the owner and keep
      // the flags.
      for (final k in [googleAccountEmailKey, appleAccountEmailKey]) {
        final stored = (await _read(k))?.trim().toLowerCase();
        if (stored != null && stored.isNotEmpty && stored == e) {
          await _write(identityOwnerEmailKey, e);
          return false;
        }
      }
      var had = owner != null && owner.isNotEmpty;
      if (!had) {
        for (final k in _identityKeys) {
          if (await _read(k) != null) {
            had = true;
            break;
          }
        }
      }
      if (had) await clearAccountIdentity();
      await _write(identityOwnerEmailKey, e);
      return had;
    } catch (_) {
      return false;
    }
  }

  /// Wipes settings on logout or account deletion. The session teardown
  /// owns the separately fenced intake-target history.
  Future<void> clear() async {
    for (final k in const [
      showNavLabelsKey,
      liquidGlassKey,
      navBarStyleKey,
      themeModeKey,
      usageAnalyticsKey,
      usageAnalyticsConsentKey,
      anonymousAnalyticsConsentKey,
      openingSoundKey,
      userContextHiddenKey,
      checkInReminderKey,
      batteryDepletionAlertsKey,
      lastSyncTimeKey,
      googleCalendarConnectedKey,
      googleCalendarEmailKey,
      googleAccountConnectedKey,
      googleAccountEmailKey,
      appleAccountConnectedKey,
      appleAccountEmailKey,
      reportLastTypeKey,
      reportLastRange30dKey,
      reportLastExportKey,
      reportAppointmentDateKey,
      reportAppointmentTypeKey,
      reportAppointmentsV1Key,
      weeklyBgAskDismissedAtKey,
      deletedCounterIdsKey,
      deletedCounterOwnerKey,
      intakePresetsKey,
      identityOwnerEmailKey,
      homeRingMetricsKey,
      // VC 100129: the report generation journal is
      // account-bound outcome metadata — wiped with the rest
      // (key owned by report_generation_journal.dart).
      'report_generation_journal_v1',
    ]) {
      try {
        await _delete(k);
      } catch (_) {}
    }
  }
}
