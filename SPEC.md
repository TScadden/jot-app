# Daily Score minimum legs

Daily Score uses sleep, heart rate variability (HRV), and resting heart rate (RHR). A leg counts when its reading is usable and the existing component scorer can produce a subscore. Apply the same two-leg minimum to today's score, historical scores, explicit refresh, and hydrated scores.

- With fewer than two legs, leave the day unscored. The 08:00 cutoff does not permit a one-leg provisional score.
- At two legs, show and persist the rounded score using the existing weights renormalized over the two available components. Persist the missing subscore as null. Today's two-leg score is available as soon as both legs count, including before 08:00.
- When the third leg becomes countable, upgrade the two-leg score once. Ordinary updates to inputs at the same leg count do not rewrite the standing score. A complete score remains write-once in the normal engine path.
- Treat a legacy one-leg score as unscored on read. It becomes eligible for replacement when two legs count.
- Treat biometric zero as missing for scoring and baseline depth, medians, and Sleep Need. A valid subscore of zero still counts as a component. The two-leg rule applies to it as it does to any other valid subscore.

On Home, today's RHR-only state at or after 08:00 shows `--` and `Waiting on sleep and HRV`. It has no numeric Daily Score or provisional marker. A visible pending or updating indication stays alongside today's two-leg score while the third leg is still due.

In Daily Score detail, explain the actual reason a component did not count. Use waiting language for readings still due, history-depth language when the relevant baseline is genuinely short, and arrival language when a reading became usable after scoring or sleep is still partial. The two-leg score keeps its band and identifies the missing component.

On the Heart day screen, a successful empty read shows the missing-data notice and both no-readings lines. A partial read with samples retains the notice, a failed read shows the failure notice, and a complete read with samples shows neither notice.

Keep the existing scoring formula, weights, anchors, baseline thresholds, and algorithm version.
