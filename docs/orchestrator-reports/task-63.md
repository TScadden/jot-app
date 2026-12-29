# Bandit evidence access

The chat now receives the existing `HealthCoachScreen._unlocked` decision. `TabsBackend.fetchBanditMembershipProbe` reads `/api/membership/status` for the current session and recognizes `isUnlimited` or `isAdmin`. The existing gate can fall back to the same fields on sync pull. No additional membership request is made.

The internal define still enables evidence in Bandit chat independently of Premium. The existing free-account screen stays locked. The widget test therefore exercises the free request and override directly on `CoachChatScreen`, and opens the Premium case through `HealthCoachScreen`.

For an evidence refusal that returns an ordinary `result`, the existing successful reply branch renders the answer. `CoachEvidence.parse` yields no sources for a missing evidence field, so the chat skips evidence metadata. The test simulates this response and checks for a single answer without a snackbar. A whole-request HTTP 403 remains an authorization failure. The app does not retry around consent or authorization. The separate server implementation was not tested here.

Local Flutter analysis found zero issues, including a final check of the updated test. The Bandit, coach and tools run passed 682 tests. Both evidence tests also passed with `--dart-define=TABS_COACH_MCP_INTERNAL=true`. Hosted CI and its full baseline gate remain unverified pending the orchestrator PR.
