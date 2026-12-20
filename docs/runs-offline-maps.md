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
  credit link or printed URL on any map view or exported image/video that uses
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
  new SDK/dependencies and keeps the same projected geometry for exports.

## Maintainer conversion from a local extract

Choose a documented source extract for a small area to share. Process the
public extract only, never a user's route or points:

```sh
osmium tags-filter source.osm.pbf w/highway w/building r/building w/leisure r/leisure w/landuse r/landuse w/natural r/natural w/waterway -o filtered.osm.pbf
osmium export filtered.osm.pbf -o filtered.geojson
python3 tools/build_run_map_pack.py filtered.geojson Tabs-Area.offline-map.json \
  --region 'Example civil region' --bbox WEST SOUTH EAST NORTH
```

Use the pack and source receipt as the distributable database. Check source
coverage before choosing the bbox. The converter keeps buildings, parks,
water and road/path classes and discards names and other attributes, apart
from documented height. A vendor GeoJSON/OSM file is not accepted directly
in app; filtering, bounding and license metadata are required for a safe
mobile install. No source or map pack is bundled with the app.
