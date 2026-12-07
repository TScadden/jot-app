# PARSER MAPPING — `labs(feb).pdf` (LabCorp, drawn Feb 4, 2026)

**Status: CORRECTED (Dec 4, 2026, fix round for Vera condition
C-APP-2).** This mapping was originally drafted blind (no real PDF was
staged for the drafting lane) against the LabCorp structure documented
in `docs/PARSER-DESIGN.md` §1, the approved mocks
(`docs/design/*.html`), and the panel list in the drafting brief. The
parser has since been run on the real file (package SPIKE-EVIDENCE.md)
and the golden reference below has been corrected to the printed
file's actual contents. **Authority for the corrected numbers: Vera's
independent recount in VERA-REVIEW.md R-1** (poppler `pdftotext -bbox`
word-coordinate banding — a different extraction engine from the
parser's pdfrx/PDFium path), corroborated by the report's own page-1
"Ordered Items" list (exactly 26 result-bearing orders).

Parser: `labcorp_pdf_parser.dart` (core), `labs_pdf_text_layer.dart`
(adapter seam — no library wired), `labs_models.dart` (row/report shapes,
identity keys).

## 1. Acceptance reference (ACCEPTANCE B1)

| Measure | Reference | Source |
|---|---|---|
| Results | **108** | Corrected reference — Vera's independent poppler recount (VERA-REVIEW.md R-1); parser run on the real file (SPIKE-EVIDENCE.md) agrees |
| Panels | **26** | Corrected reference — Vera R-1 (26 titled panel blocks owning ≥ 1 row; the page-1 "Ordered Items" list enumerates exactly 26 result-bearing orders) |
| Unreadable rows | **0** | Corrected reference — Vera R-1 (M1 resolved, see §6) |
| Pages | 7 | Preview mock ("LabCorp Patient Report · 7 pages") — TO CONFIRM |
| Date collected | Feb 4, 2026 | SPEC / mocks |
| Date reported | Feb 12, 2026 | detail mock — TO CONFIRM |
| Ordering clinician | "B. Richards" (mock shows "Ordered by B. Richards · BradsHealth") | detail mock — TO CONFIRM printed form |

The design-stage hand count (109 results / 24 panels) was WRONG and is
superseded by the corrected reference above. What "108 results" means
for the parser: `LabParseReadable.report.resultCount` (rows that
PARSED). The preview mock's "109 found + 1 unreadable Lyme row"
double-counted the Lyme IgG P58 Ab. band: in the real text layer that
band prints "Absent" cleanly and parses as a normal row, so the honest
total is 108 imported + 0 unreadable. A parser that "found" 109 would
be inventing a row (Vera R-1). See §6, M1 (RESOLVED).

## 2. Header block → `LabReportDraft` header fields

Expected LabCorp patient-report header (page 1, above the result table):

| Printed label (expected) | Parsed field | Parser rule |
|---|---|---|
| `Date Collected:` `02/04/2026 0000 Local` | `drawDate = 2026-02-04` | label match `date collected` / `collection date` / `collected`; first `MM/DD/YYYY` in the value |
| `Date Reported:` `02/12/2026 …` | `reportedDate = 2026-02-12` | label match `date reported` / `report date` / `reported` |
| `Ordering Physician:` / `Physician Name` | `orderingClinician` | label match; value inline, to the right, or on the band below (LabCorp's label-over-value grid) |
| Patient name, DOB, Specimen ID, Control ID, Account # | **not parsed, not stored** | `_furniture` skip list; patient identifiers never leave the page |

The ordering-clinician value is stored as printed (e.g. `B RICHARDS`);
the mock's "B. Richards · BradsHealth" formatting is a display question
(see DRAFT-STATUS, Juno copy items). The practice name ("BradsHealth")
is not a parsed field in this draft — TO CONFIRM whether it is printed
in the header and whether it should be.

## 3. Result-table geometry

Expected column header (repeated on every page, possibly on two lines):

```
Tests | Current Result and Flag | Previous Result and Date | Units | Reference Interval
```

- Column anchors = the left x of each header phrase (`_detectColumnHeader`).
  A layout with a **separate `Flag` column** is also supported (anchor
  `_Col.flag`); TO CONFIRM which one this file uses.
- Rows = y-bands (`_buildBands`, tolerance 0.4 × median run height).
- A cell = runs merged left-to-right while the gap ≤ 0.8 × line height.
- The test cell carries LabCorp's performing-site footnote (`Glucose 01`);
  `_footnoteTail` strips trailing `0N` codes from the stored analyte.
- Continuation bands within 0.6 × line height under a row append to that
  row: wrapped analyte names (non-bold), two-line reference intervals
  (kept with their printed `\n`), wrapped units / previous dates.

**Tuning items, in priority order (do these first on the real file):**

1. **Panel header vs. wrapped analyte line.** Both are test-column-only
   bands. The draft uses the run's bold flag when the PDF library exposes
   it (bold → panel header), else vertical tightness. If the chosen
   library cannot report bold, measure the real gap distributions
   (row→row, wrap→wrap, row→panel header) and set the threshold from data.
2. **Row/continuation tightness (0.6 × line height).** Measure.
3. **Cell gap (0.8 × line height).** Must split `23.6 Low` from `21.0
   09/24/2025` when they sit in adjacent columns but keep `Vitamin D,
   25-Hydroxy` together.
4. **Image-only threshold (`kLabTextlessPageMaxChars = 16`).** Check
   against both Elation printouts (Feb 16 / Oct 19, 2026) and a blank
   trailing page, if the Feb file has one.

## 4. Panels (26 by the corrected reference) — structural map

Panel count is a parse OUTPUT: a panel = a printed panel-header line
that owns ≥ 1 imported row. The drafting lane expected several of the
brief's groupings to print as ONE LabCorp order (hence the hand
count's 24); the printed file says otherwise (Vera R-1): CMV prints as
**two** separately titled orders ("Cytomegalovirus (CMV) Ab, IgG" and
"…IgM", each with its own column header) and Complement likewise
("Complement C3, Serum" and "Complement C4, Serum", both separately
titled) — that is the whole 24 → 26 difference. Conversely the CBC
prints inside the NK block with no title of its own, so no 27th panel
arises. The grouping column below is the drafting lane's original
expectation; where it conflicts with the corrected reference, the
corrected reference governs.

| # | Expected printed panel (LabCorp order name) | Analytes the design / brief names | Expected rows | Notes |
|---|---|---|---|---|
| 1 | CBC With Differential/Platelet | Hematocrit **51.8 High** (prev 50.1, 09/24/2025) | TO CONFIRM (LabCorp CBC w/diff typically prints ~20+ rows) | Not in the brief's list but surfaced by the detail mock |
| 2 | CMP14 + eGFR | Glucose 80, Creatinine 0.87, Sodium 142, Albumin 4.9, Calcium 9.8 (all with Sep 24, 2025 previous) | TO CONFIRM — see M2 | Mock section header says "METABOLIC PANEL (14)"; LabCorp's CMP14+eGFR typically prints calculated rows too (eGFR, BUN/Creatinine Ratio, Globulin, A/G Ratio) |
| 3–6 | Immunoglobulins: IgA, Qn; IgM, Qn; IgE, Total; IgG, Qn | Immunoglobulin A, Qn **212 mg/dL** (90–386) | TO CONFIRM | May print as one combined order or as separate orders |
| 7 | IgG heavy/light chains (kappa/lambda) | — | TO CONFIRM | Row-identity note: an IgG row may repeat across panels → see M3 |
| 8–9 | NK cells (CD56/CD16) / Activated T cells | — | TO CONFIRM | Flow panels print % and absolute rows |
| 10 | Interleukin-2 receptor (soluble) | — | TO CONFIRM | |
| 11 | Lyme disease line blot (IgG / IgM bands) | Lyme IgG P58 Ab. — shown unreadable in the preview mock, but **parses cleanly ("Absent") in the real file** (M1 resolved, Vera R-1) | 15 (per reconciliation below) | Band rows are textual (`Absent`/`Present`); the mock's unreadable-row example lives here |
| 12 | EBV antibody panel | — | TO CONFIRM | Textual + numeric (U/mL) rows |
| 13 | CMV antibodies (IgG / IgM) | — | TO CONFIRM | **Prints as TWO separately titled orders** (IgG and IgM, 1 row each) — Vera R-1 |
| 14 | ANA profile | ANA **Positive**, flag **Abnormal**; mock subtitle "Speckled pattern · titer 1:40" | TO CONFIRM — see M4 | Reflex pattern/titer rows |
| 15 | Complement C3 and C4 | Complement C4, Serum **10 Low** (12–38 mg/dL) | TO CONFIRM | **Prints as two separately titled orders** (C3 and C4, 1 row each) — Vera R-1 |
| 16 | Iron and TIBC | — | TO CONFIRM | Iron, TIBC, UIBC, Iron Saturation typically |
| 17 | Ferritin | — | 1 | May be combined with 16 |
| 18 | Vitamin B12 | — | 1 | May be combined with 19 |
| 19 | Folate | — | 1 | |
| 20 | Vitamin C | — | 1 | |
| 21 | Vitamin D, 25-Hydroxy | **23.6 Low** (30.0–100.0 ng/mL), prev **21.0 · 09/24/2025** | 1 | Single-test order: header line and row may share the name (panel fallback, §5) |
| 22 | Magnesium | — | 1 | |
| 23 | DHEA-Sulfate | — | 1 | Age-banded reference interval may print on several lines |
| 24 | Estradiol | — | 1 | |
| 25 | FSH and LH | — | 2 | |
| 26 | Testosterone, Free and Total | Testosterone, Total **512.2 ng/dL** (264.0–916.0) | 2 | |
| 27 | SARS-CoV-2 Semi-Quant Total Ab / IgG | — | TO CONFIRM | |

Reconciliation (filled from the real file; authority: Vera's
independent poppler recount, VERA-REVIEW.md R-1 — the parser's own run
in SPIKE-EVIDENCE.md agrees row for row):

| Printed panel block | Rows |
|---|---|
| NK and Activated T Cells/IL2r (incl. the CBC rows printed inside it) | 27 |
| Lyme, Line Blot, Serum | 15 |
| Comp. Metabolic Panel (14) | 17 |
| Iron and TIBC | 4 |
| IgG Heavy Light Chains (HLC), S | 3 |
| FSH and LH | 2 |
| Testosterone, Free+Total LC/MS | 2 |
| EBV VCA/EA Ab, IgG | 2 |
| SARS-CoV-2 Antibody, IgG | 2 |
| ANA 12 Plus Profile (RDL) | 18 |
| Vitamin B12 | 1 |
| Immunoglobulin A, Qn, Serum | 1 |
| Ferritin | 1 |
| Vitamin C | 1 |
| Complement C4, Serum (standalone) | 1 |
| Folate (Folic Acid), Serum | 1 |
| DHEA-Sulfate | 1 |
| Estradiol | 1 |
| Complement C3, Serum (standalone) | 1 |
| CMV Ab, IgG | 1 |
| Vitamin D, 25-Hydroxy | 1 |
| CMV Ab, IgM | 1 |
| Immunoglobulin E, Total | 1 |
| Magnesium | 1 |
| Immunoglobulin M, Qn, Serum | 1 |
| ANA by IFA Rfx Titer/Pattern | 1 |
| **Total** | **108 results / 26 panels / 0 unreadable** |

No 109th row exists: the two candidate gaps are the p4 "Note: 04" line
plus the wrapped Anti-Centromere name (its result `<1:40` sits on the
continuation band — one row, counted once) and the p5 anti-cardiolipin
interpretation legend under "ANA 12 Plus Profile (RDL) (Cont.)" (zero
data rows). The CMP prints no A/G Ratio row (Vera R-1).

## 5. Spot rows (the four the design surfaces) — expected parser output

| Analyte (stored) | result_literal | result_numeric | flag | units | reference_interval | prev literal / date |
|---|---|---|---|---|---|---|
| Vitamin D, 25-Hydroxy | `23.6` | 23.6 | `low` | `ng/mL` | `30.0-100.0` (as printed; mock renders an en dash) | `21.0` / `2025-09-24` |
| Complement C4, Serum | `10` | 10 | `low` | `mg/dL` | `12-38` | — |
| Hematocrit | `51.8` | 51.8 | `high` | `%` | `37.5-51.0` | `50.1` / `2025-09-24` |
| Anti-Nuclear Ab (ANA) — exact printed name TO CONFIRM | `Positive` | null | `abnormal` | `` | as printed (often `Negative`) | — |

Flags come ONLY from the printed marker (`Low`/`High`/`Abnormal`), never
from comparing the value to the range (LEGAL-CHECK §4, A2).

**Panel fallback:** if a single-test order prints no separate header line,
the row's own analyte name becomes its panel name (`_closeRow`). If the
real file prints BOTH a header line and an identically named row, the
header line opens the panel and the row lands in it — one panel, one row.

## 6. Open mapping questions (flagged, not decided)

- **M1 — RESOLVED (Vera R-1): 108 results / 26 panels / 0 unreadable
  is the truth, and B1 asserts exactly that.** The preview mock's
  "109 results found" + one named unreadable Lyme row double-counted
  the same band: the Lyme IgG P58 Ab. band (p2) prints "Absent"
  cleanly in the real text layer — it is a normal parsed row, not an
  unreadable one. With 0 unreadable, the honest total is 108. The
  design-stage hand count (109/24) is corrected everywhere it appears
  (ACCEPTANCE B1, PORT-PLAN, this mapping) under Vera conditions
  C-APP-2 / C-DOC-1.
- **M2 — CMP14 row count.** Mock header "METABOLIC PANEL (14)" vs. the
  calculated rows LabCorp usually prints under CMP14+eGFR. Whatever the
  file prints is what imports; the mock's "(14)" label may be the order
  name, not a row count.
- **M3 — row identity across panels.** PARSER-DESIGN §2.7 row identity
  (report, analyte, value, units) would collapse the same analyte/value
  printed under two panels in one report. The draft includes the panel
  name (`kLabRowIdentityIncludesPanel`); crew to rule.
- **M4 — ANA reflex rows.** LabCorp prints ANA pattern and titer as their
  own rows. The mock shows them folded into the ANA row's subtitle
  ("Speckled pattern · titer 1:40"). The parser keeps them as separate
  rows (no merging = no re-derivation); the detail screen draft shows
  them as their own rows. If they are flagged rows, the real flagged
  count differs from the mock's 4 (B6 says the real parse wins).
- **M5 — previous result with a flag.** If the previous column prints a
  flag (`21.0 Low 09/24/2025`), the draft keeps `21.0 Low` as the
  previous literal (as printed). TO CONFIRM on the file.
- **M6 — notes.** LabCorp prints comments/interpretive text under some
  panels (Lyme, ANA, vitamin D, testosterone are typical). The draft
  skips them and counts note blocks for the preview's "Panel notes and
  interpretations are skipped" line. If a note marker the draft does not
  know appears, the band falls through to panel-header or orphan
  handling — check the unreadable list on the first real run.
