# Battery fix3 B2 record

Implementation paused at the test-correctness gate. The target branch was rebased onto `origin/main` at `bbfe9445e1d4e8d9ac17f2afd88ae8c210d7e04a`. The isolation test file matches B1 head `47198c575963d6ba17695ec0a92327614a8d1f89` byte for byte.

## h1 requires a coordinator ruling

The fake disk write signals entry, waits for release, then assigns the supplied string to the disk map unconditionally. h1 waits for that entry and awaits `fg.clear()` before it releases the write. A clear that shares a commit lock with the already-dispatched write therefore times out in h1, even though the brief explicitly allows serialization against clear.

A clear that returns while this particular write is paused allows the fake to put the old payload back on disk when the test releases it. The final assertion runs after both futures finish, so a subsequent cleanup could pass h1 even if the cleared payload was briefly restored to disk. An epoch can make that payload unreadable through the store, but this fake cannot use an epoch to prevent its unconditional disk assignment.

The coordinator needs to resolve whether h1 should exercise a clear that waits for an already-dispatched commit, or a storage seam that can revoke a pending commit before it lands. The existing fixture requires the clear to finish first while providing no way to revoke the raw write it is holding.

## Fencing design considered

A durable owner epoch independent of blob presence can revoke sessions that warmed before the first write. Writers need to revalidate the epoch after a disk read and at commit, and clear must either revoke an uncommitted write or serialize with a commit already in progress. Serializing the per-owner read, mutation, and commit also gives same-generation mutations a shared view of the last committed state. No B2 production change was applied.

## Isolation coverage

| Test | Clause |
| --- | --- |
| h1 | A late persist leaves neither a reloadable summary nor owner data on disk after both operations finish. The fixture issue above limits what this proves at the exact moment of clear. |
| h2 | Both D1 and D2 survive overlapping same-generation writes. |
| h3 | Clear fences a stale writer that warmed with an absent key. |
| h4 | Rejected captures leave the prior owner revoked on repeat. |
| h5 | The first finalization keeps its morning start, hold, and B0. |
| h6 | Same-date samples combine to 2 high minutes, 6 peak minutes, and 14 EU. |
| h7a | A real walk replaces a previously seeded aggregate and supplies the morning start. |
| h7b | A later seed preserves an existing walk. |
| h8 | Repeated capture preserves the walked summary and landed morning score. |

The suite uses separate Dart objects over one fake disk. It does not exercise two Flutter engines, a held disk read, a read during the gap between a late disk write and its cleanup, or process termination in that gap.

## Suite runs

All runs used the PC's Mountain Standard Time setting and `TZ=America/Denver`.

| Head | Run | Result |
| --- | --- | --- |
| `7a4822d6` | Full isolation suite immediately after replay | 6 RED / 3 PASS, exit 1. h1, h2, h3, h5, h6, and h7a failed. h4, h7b, and h8 passed. |
| `d25b6c24` | Full isolation suite after preserving main's single post-capture sync in the conflict resolution | 6 RED / 3 PASS, exit 1. Identical split. |

The finding-specific runs, final battery suites, and targeted analysis remain pending implementation.
