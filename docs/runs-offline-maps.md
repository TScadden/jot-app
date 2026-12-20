# Runs offline maps (Android)

Run routes and personal heat maps remain on the device. Tabs does not look up
your route, location, viewport, or selected map region with a remote service.
The provider reads only a user-selected local vector file through Android's
system file picker, with a separate explicit **Import map** action. With no
map or outside the area of the imported map, Tabs displays the real route
without a street map. This pack contains only public geographic data and is
kept out of Android cloud backup and device transfer. iOS file import is not
implemented.

## Use a prepared map

1. Obtain and unzip the public **Tabs Monaco demo** produced by the
   `Verify Runs offline vector map` workflow (artifact
   `tabs-licensed-monaco-offline-map`). It uses public geography only. The CI
   artifact is for testing; it requires repository access and expires.
2. Put `Tabs-Monaco.offline-map.json` in Android Files. In Runs, open
   **Offline maps → Import map**, choose that file, then tap **Done**.
   Importing a different pack replaces the currently installed region.
3. Keep the source attribution and license with any redistributed pack.
   **Remove** deletes the private local copy; it does not affect your
   activity records or delete the source from Files.

A normal customer should never be asked to run a GIS command: before a public
launch, choose whether to publish a stable, curated static download catalog,
initial supported cities, and retention policy. A public catalog is not
configured in this build. Downloading a chosen region from such a catalog
would be a separate explicit action and would disclose the chosen public
region to the hosting service, never personal GPS. Do not select a catalog
entry from route history or device location, send a route-derived viewport,
or request a package until the user presses Download on a named region.
Do not use openstreetmap.org public tile servers for offline bulk downloads.

## Data, license, limitations

- [© OpenStreetMap contributors](https://www.openstreetmap.org/copyright).
  The Monaco proof uses the [Geofabrik Monaco extract](https://download.geofabrik.de/europe/monaco.html).
  The demo ZIP includes source URL, source checksum, conversion tool, and the
  exact reusable converted map database under the [ODbL 1.0](https://opendatacommons.org/licenses/odbl/1-0/).
  Keep the offline map database under ODbL; routes are collected independently
  and never written into or snapped to that database. Put the attribution and
  credit link or printed URL on any map view or exported image that uses
  real map data. A route-only view needs no map-source attribution.
- The geometry is real, not a prediction. Buildings with an explicit valid
  height may be extruded; absent heights stay flat, not fabricated. The pack
  has no terrain, addresses, places, internet styles, labels, fonts or sprites.
  Some individual features may be missing or out of date even inside a region.
- One non-wrapping region per device, 2 MiB per pack, 7,000 features and 90,000
  vertices per import; loaded views cap at 1,200 relevant features and clip at
  the renderer. Routes can still project across the date line without a map.
- Direct PMTiles/MapLibre native offline tile ingestion is not part of this
  patch. [Protomaps](https://docs.protomaps.com/basemaps/downloads) is an option
  for a larger catalog after separately validating device/offline rendering,
  offline fonts/assets, appropriate layer and license provenance, acquisition
  and no automatic route-derived networking. This compact renderer avoids
  new SDK/dependencies. Existing transparent activity PNG sharing is unchanged; it does not include offline map imagery.

## Maintainer conversion from a local extract

Choose a documented source extract for a small area to share. Process the
public extract only, never a user's route or points:

```sh
osmium tags-filter source.osm.pbf w/highway w/building r/building w/leisure r/leisure w/landuse r/landuse w/natural r/natural w/waterway -o filtered.osm.pbf
osmium export filtered.osm.pbf -o filtered.geojson
python3 tools/build_run_map_pack.py filtered.geojson Tabs-Area.offline-map.json \
  --source-poly source-extent.poly --region 'Example civil region' --bbox WEST SOUTH EAST NORTH
```

Use the pack and source receipt as the distributable database. The generator refuses a bbox outside the source polygon. Supply the matching
provider .poly exterior ring (multi-polygons/holes are fail-closed today).
The Monaco demo bounds intentionally cover only the extract's central core,
not the full country. The converter keeps buildings, parks,
water and road/path classes and discards names and other attributes, apart
from documented height. A vendor GeoJSON/OSM file is not accepted directly
in app; filtering, bounding and license metadata are required for a safe
mobile install. No source or map pack is bundled with the app.

## Public catalog proposal for a follow-up (not enabled)

Host one static allowlisted manifest at a dedicated first-party HTTPS
origin with no account cookies, ad/analytics scripts, SDK or personalized
requests. Use stable hand-curated city IDs (e.g. `monaco-v1`), not search text
or GPS; a broad catalog request should be identical for all users.

Manifest example fields: `schemaVersion`, and per entry `id`, `regionLabel`,
`revisionDate`, `packedBytes`, `sha256`, `bbox`, `packUrl` (versioned
relative path on the same allowlisted origin), `sourceExtractUrl`,
`sourceSha256` and `license = ODbL-1.0`. Publish the exact reusable database,
attribution, conversion recipe and source reference together per revision.
Hash plus verify downloaded length before parsing and installing. Limit
downloads to the existing 2 MiB cap; do not redirect to arbitrary hosts or
send auth headers, activity/session IDs, route coordinates or the viewport.
List all published regions for manual selection; no nearby suggestions.
Show size, provenance, coverage and “the host receives the region you
choose and normal connection information” before **Download map**.
Avoid event counts or downloads per user; use minimal host access logging
and source-retention policy set before launch. No map downloads on launch,
resume, route open or analytics.

Exact JSON pack schema example (coordinates are [longitude, latitude] in
decimal WGS84; this example is illustrative and not a distributable map):

```json
{"format":"tabs-osm-vector-1","source":"OpenStreetMap","license":"ODbL-1.0","region":"Example","bbox":[7.40,43.72,7.45,43.76],"features":[{"kind":"building","closed":true,"rings":[[[7.42,43.73],[7.421,43.73],[7.421,43.731]]],"heightMeters":12}]}
```

The first ring is a polyline or polygon exterior, later rings are holes for
closed polygons. Supported kinds: park, water, street, mainRoad, path, building.
Height is optional, only copied from an explicit numeric metre source tag.
The region bbox is west, south, east, north without antimeridian wrapping.
Rendering does not modify the map data or merge user tracks
with OpenStreetMap records. Keep attribution in the map view.
