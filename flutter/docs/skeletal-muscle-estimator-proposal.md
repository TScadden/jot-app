# Skeletal muscle mass: design only, not a reading

This proposal is for a separate user-initiated educational calculator in Connected Data. It adds no runtime feature, data access, permission, storage or publication. Do not merge as implementation. Do not treat lean mass, fat-free mass, total muscle mass, weight or body-fat percentage as an actual skeletal muscle mass measurement.

## Prefer actual measurements

If a provider offers a documented and licensed exact total skeletal muscle mass (SMM in kg) record in the future, distinguish it from appendicular SMM and other muscle measures. If a person chooses to enter their own actual measured SMM or skeletal muscle index (SMI) manually, ask for the value, measurement method, source label, date and units; never assign "Withings" provenance to an estimate. Only convert index to mass via mass = index (kg/m²) × height² (m²) if the documented index's numerator is the exact desired mass (not appendicular or unspecified). A genuine index remains labeled as such. This manual-entry design requires separate confirmation and privacy review before implementation.

## Optional research equation route

Lee et al., *Am J Clin Nutr* 2000;72:796–803, DOI 10.1093/ajcn/72.3.796, model 2, equation 5 (abstract https://pubmed.ncbi.nlm.nih.gov/10966902/; original article https://ajcn.nutrition.org/article/S0002-9165%2823%2906776-X/fulltext):

Base estimate (kg) = 0.244 × weight (kg) + 7.80 × height (m) + 6.6 × sex coefficient − 0.098 × age (years) − 3.3.

Published sex coefficient: 0 female, 1 male. The published model additionally uses population-specific offsets −1.2, 0 and +1.4 kg. Do not misrepresent the omitted offset as calibrated. Instead of collecting or inferring race/ethnicity, show the range [base − 1.2, base + 1.4] only, with explicit label "range across the original model's population calibration offsets; not a prediction interval". The study used MRI as its reference method and reported R² 0.86 and standard error of estimate (SEE) 2.8 kg for nonobese participants; a 2.8 kg SEE is not a bound or individual guarantee. The nonobese development/validation sample range was age 20–81 and BMI <30. Proposed eligibility additionally requires finite positive weight and height, BMI in [18.5,30), no default demographic selection, explicit confirmation that user inputs fall within the applicable healthy-adult study population. If unsuitable, return no estimate. The estimator is not validated for particular illnesses, pregnancy, minors or changes in body composition over time.

A later research comparison with independently measured MRI estimates is published in https://ajcn.nutrition.org/article/S0002-9165%2823%2904785-8/fulltext; its discussion warns that US-specific population categories and sex-combined correlations can exaggerate individual predictive value. The original paper explicitly calls for additional longitudinal validation. Weight changes alone change this formula by 0.244 kg per 1 kg of body weight; this is not evidence that muscle changed.

**Source-review blocker:** a 2001 erratum is indexed by the investigators' institution at https://einstein.elsevierpure.com/en/publications/erratum-total-body-skeletal-muscle-mass-development-and-cross-val-2/ (AJCN 73(5):995). Two publicly indexed mirrors show correction of Equation 4's discussion and Figure 1D, not Equation 5. Publisher-hosted erratum text has not been independently accessible and must be verified before implementation/release. Do not rely on mirrored content to resolve this blocker.

## UX and isolation

- Distinct card named "Estimate skeletal muscle mass" with "Research estimate, not a Withings or Health Connect reading" before and after calculation.
- No automatic calculation, auto-filled demographics, race/ethnicity questions, diagnosis, age inference, output when any required input is missing or invalid, or reliance on health account data for defaults. User can enter manually or explicitly review and confirm eligible weight/height values, only where their source license allows derivation; no Withings-derived estimate without confirmed rights.
- Inputs and output ephemeral, owner-only and cleared on navigation/session change/inactivity. No AI, MCP, clinical reports, sharing, uploads, persistent history, comparison to measured muscle, or risk categorization. Do not graph model output alongside measured SMM.
- Show formula and source, units, context and error separately. No "muscle gain/loss" or scores. 
- Synthetic example only: 70 kg, 1.75 m, age 40, coefficient 0 => base 23.51 kg; calibration range 22.31–24.91 kg. The same formula with coefficient 1 shifts both bounds by +6.6 kg. Output rounding should be no finer than one decimal and keep internal arithmetic exact.

Proposed tests: synthetic formula boundaries, explicit sex selection, invalid/nonfinite/out-of-study inputs, no source-label spoofing, exact units, stale and missing input states, race field absence, no network calls or persist/sharing, owner logout/change clears, no estimator in source reading/trend/AI data.
