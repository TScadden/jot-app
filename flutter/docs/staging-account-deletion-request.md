# Red Tabs Staging deletion request (source-only)

Settings → Get Help → **Request staging account deletion** opens a user-controlled
email draft to support@jottracker.com with a red-only subject/body. Profile →
Privacy & Deletion has the same distinct red request button and never invokes a
DELETE endpoint or production account. If a mail app cannot open, a visible
selectable fallback gives the support address, subject and exact instructions.
The user sends the message themselves from the verified red mailbox. Neither
the draft nor fallback inserts a saved email, token, health record or password;
they do not execute deletion. The purple account deletion UI is unchanged.

The proposed public web request URL for the red Play listing is
**https://jottracker.com/tabs-staging-delete-account.html**. The authored
static draft in this directory is not published or accepted by Play. It has no
form, analytics or production deletion link. It points to the same support
mailbox. The independent review must confirm the real support operator and
stage-only deletion request procedure described in jot-server's
`docs/staging-account-deletion-operator.md`, actual stage record cleanup,
backup/log retention, timing and account deletion verification. Before
authorized publication, replace the visible draft notice and remove the
retention/deletion review marker from both this page and the red privacy
policy. Review and publish the actual pages byte-for-byte at their distinct
public HTTPS URLs, verify reachable public HTTP 200 and functional request
link without authentication or production redirect, and submit the actual
red account deletion link/Health Connect declaration/Data Safety only after
owner authorization. The protected Steps archive still rejects the privacy
draft marker and missing verified deletion/retention attestation, even if
other flags are set.

No account deletion API is opened; no actual user request was sent, account
deleted, live environment changed, website published or Play edited. The
synthetic UI fixture proves red Get Help and Profile request paths, fallback
when mail launcher fails, no identity or session token in draft, no server
deletion invocation, and ordinary purple deletion regression.
