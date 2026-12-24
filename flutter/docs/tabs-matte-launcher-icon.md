# Tabs matte purple Android launcher icon

**Approved design:** the matte revision of the purple icon, not the earlier
glossy/white-rim version. Source: `Tabs-Matte-Purple-Icon.png` (1254 × 1254
RGBA, SHA-256 `a0151f73b88c8e9c3c4cedcde73ac69f0134663f75964b1a2ddb05e455ac5e04`).
The source is retained by the product owner. The generator checks its exact
digest before regenerating anything.

## Conversion and app scope

- No symbol was redrawn. The generator extracts the original tilted white
  note and both violet fold facets from the approved source pixel geometry,
  then scales them as one unit. Optical width 34 dp, maximum essential
  radius approximately 21 dp; centered, matching the approved relative
  icon/logo size rather than enlarging the logo to fill the tile.
- The matte surrounding texture is sampled inside the source silhouette and
  remapped into an **opaque, unmasked** 108 dp background. The white/rimmed
  previous asset is not used. The top stays deep aubergine, the lower area
  muted purple. Neither layer contains a smaller rounded tile or black frame.
- Android defines the 108 dp adaptive layers with a central 72 dp viewport,
  18 dp overscan per side, and a 66 dp always-visible safe zone:
  [AdaptiveIconDrawable](https://developer.android.com/reference/android/graphics/drawable/AdaptiveIconDrawable).
  Both normal and round adaptive XMLs reference the same full-bleed layers;
  the launcher supplies its own mask. Pre-rendered 48 dp legacy normal
  (squircle) and round (circle) fallbacks are supplied at each density.
- The app's min SDK is 26. Actual supported devices select the v26 adaptive
  resources. The legacy fallback files are complete and independently
  inspectable but installing on pre-26 Android is not supported.
- The prod and lab identities both inherit the main launcher resources. No
  manifest, package, permission, Wear, splash asset, Flutter logo, Play
  listing, product flavor or signing configuration changes. Android's own
  automatic launcher-icon-based splash may naturally reflect the new app icon.

## Reproduce and verify

Generator: `flutter/tool/generate_tabs_launcher.py`. Python 3 with
Pillow 13.0.0 and NumPy 2.3.5 were used for the checked-in bytes.

From the Flutter directory, regenerate with the owner's exact source file:

```sh
python3 tool/generate_tabs_launcher.py --source /path/to/Tabs-Matte-Purple-Icon.png
```

Without `--source`, the script is read-only verification of the checked-in
icon resources; `--preview` additionally writes a local contact sheet:

```sh
python3 tool/generate_tabs_launcher.py --preview /tmp/tabs-matte-launcher-preview.png
```

Canonical xxxhdpi master SHA-256s:

- background: `651bcefb6276da6dd4c6ea2540724d089cca690f23e3eb231116364b6f9a4fcb`
- foreground: `15438ed033b364c997dfa87bbf23c081d9d1f4118ffbcba8aa65d96d2f36117f`

Verification checks all 20 density PNGs and 2 adaptive XMLs, alpha and palette
bounds, centered foreground/safe-zone geometry, original white and violet
pixel populations, all fallback pixel arrays against regenerated density
variants, and foreground motion up to ±8 dp under circle, squircle and
rounded-square preview masks. Contact sheet includes true 48/72/96 px
previews. The previews model recognized mask shapes, not a physical phone's
OEM-specific launcher; exact device mask and launcher cache behavior require
a real updated-device check.
