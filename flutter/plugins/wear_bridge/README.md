# wear_bridge

Local Flutter plugin carrying the Tabs Wear OS companion MethodChannel
bridge (`com.notel.notel.playground.flutter/wear`), extracted from
`MainActivity` so the generated plugin registrant registers the
handlers on **every** FlutterEngine in the app process — the main
engine and the WorkManager background engine alike. Before the
extraction the handlers existed only in MainActivity's engine, so the
v2 background push's `putToday` call failed with
`MissingPluginException` on the background engine (swallowed by
`WearCompanionSync`'s failure isolation, so the watch silently never
updated from a background trigger).

The handler bodies are a transplant, not a rewrite: channel name,
method names (`putToday`, `pendingWatchNotes`, `completeWatchNote`),
argument/result shapes and the `wear_put_today_failed` error code are
unchanged. No Dart change was required. One schema addition rides
along (Wear V2): `putToday` now also carries the payload's optional
`dayState` string into the DataMap when present; v1 payloads without
the key map exactly as before.

Seams worth knowing:

- **WatchNoteInbox moved with the handler.** The pending-notes inbox
  (SharedPreferences file `wear_note_inbox`) now lives in this
  package so the plugin can serve `pendingWatchNotes` /
  `completeWatchNote` without an app-module dependency. The app
  module's `WatchNoteListener` (a `WearableListenerService`, which
  must stay manifest-declared in the app module) imports it from
  here. Same prefs file, same keys, same synchronized semantics —
  existing on-device inbox state is untouched.
- **Context** is the application context from the plugin binding —
  the same context MainActivity passed (`applicationContext`).
