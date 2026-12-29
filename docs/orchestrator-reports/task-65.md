# Wrapped local replay CI diagnosis

[PR #455, Flutter analyze + test](https://github.com/TScadden/jot-app/actions/runs/52434697325/job/162202854580) reported exit code 0, 7,992 completed, 20 skipped and zero failures. That log provides no evidence for a 300 ms wait. [PR #454's failed job](https://github.com/TScadden/jot-app/actions/runs/52421515329/job/162158505589) lists the two unexpected test identities without assertion details.

I reproduced both failures locally using #454's Flutter diff on the same main revision. The two tests entered the new local lookup with dependencies that their widget fixtures did not supply.

- In Tools, pumpAndSettle timed out at tools_screen_test.dart line 485. The test used the default session with no secure-storage mock. The fixture now supplies empty secure storage, as the adjacent ready-deck test does.
- The push-tap test found zero wrappedNotReady widgets at wrapped_push_tap_test.dart line 220 after six simulated frames. It supplied a signed-in fake session but used the platform-backed video store. The route now accepts an empty test store so the no-file lookup completes without path_provider or disk I/O.

Both names, assertions and pump schedules are unchanged. The account-switch tests use a Completer to hold the matching file result until the session changes.
