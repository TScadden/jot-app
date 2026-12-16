# Daily Score minimum legs acceptance

Marker `daily_score_min_legs_v1`

The coordinator package was unavailable. This checklist reconstructs the ruling from the S1 review at `59bd320f` and the original B1 red record.

| ID | Acceptance condition |
| --- | --- |
| A1 | A past day with sleep, HRV, or RHR as its sole countable leg remains unscored, with all stored score fields null. |
| A2 | RHR at a valid zero anchor still computes a component subscore of zero. With RHR alone, persist neither a Daily Score nor its components or score metadata. |
| A3 | Two countable legs produce the rounded weighted score using the existing weights renormalized over the available legs. The absent leg's subscore remains null. The detail shows the score, its band, and the missing component. |
| A4 | Arrival of the third countable leg upgrades a stored two-leg result to the full three-leg computation exactly once. |
| A5 | Input changes at the same leg count leave a persisted two-leg or complete score intact during ordinary engine runs. |
| A6 | Today with one leg remains unscored before and after 08:00. Two available legs can score before 08:00, and the third leg can upgrade the score later. |
| A7 | On Home today, RHR alone at or after 08:00 shows `--` and `Waiting on sleep and HRV`, with no numeric Daily Score or provisional marker. With two scored legs and the third still due, Home shows the numeric score and a visible pending or updating indication together. |
| A8 | A stored legacy one-leg result reads as unscored in Daily Score detail. The engine leaves the stored row intact until a countable second leg permits replacement. |
| A9 | Explicit refresh with one leg returns `noChange` and preserves the row. Refresh can install a two-leg score and subsequently upgrade it when the third leg arrives. |
| A10 | Hydration rejects an incoming one-leg score, accepts a two-leg result with the absent subscore null, and preserves a final three-leg result against stale refresh. |
| A11 | Raw or stored biometric zero for sleep, RMSSD, or RHR never supplies a leg. |
| A12 | Raw zeros do not shift baseline medians or satisfy the seven-day baseline gate. Zero sleep nights do not alter the sleep baseline or Sleep Need. |
| A13 | Detail names what actually kept a leg out. A reading still due shows waiting copy, insufficient history shows depth copy, and late HRV or partial sleep shows arrival copy when history is sufficient. Suppress stale depth claims on the legacy one-leg incident. |
| A14 | A successful empty Heart day shows the missing-data notice and both no-readings lines. A partial day retains the notice, a failed read shows the failure notice, and a complete day with samples shows neither. |
