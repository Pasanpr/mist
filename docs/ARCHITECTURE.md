# Mist — Architecture

> Real-world fog of war. The map starts shrouded; moving through the world clears it.
> Your neighbourhood is a garden you tend; the wider world is where you leave footprints.

Status: v0.2 (2026-12-13). M0–M3 are built; the rest is the plan.

**Name:** Mist is the internal code name. The working product name is **Haunts** (haunts.city), since the app is about the places you keep going back to as much as new ones. No trademarks were found in a US search; domains aren't registered yet.

---

## 1. Product rules this architecture serves

1. **Every mode of travel reveals fog**, but how long it stays clear depends on how deliberate your presence was: driving < cycling < walking < lingering.
2. **Repeat visits keep places clear longer.**
3. **Fog returns faster near home** and slower (eventually never) far away.
4. **Fog returns gradually** as a thickening haze, not a binary flip.
5. **Home** is set by the user, or detected automatically and confirmed by the user. When you move, decay is computed from the *new* home, so old neighbourhoods become "far" and stay clear as a memory.
6. **Lifetime stats never decay.** Coverage (what's clear now) and history (where you've been, how often) are separate.
7. **Personal, not competitive.** No check-ins or mayorships. Stats read like a journal the app writes for you.
8. **Private by default.** Data stays on device; raw GPS tracks are not kept long-term.
9. **Later:** badges, social, quests, sponsored discoveries. The design leaves room for them without building them.

Platform: iOS 17+, SwiftUI, SwiftData, App Store distribution.

---

## 2. System overview

```
 ┌───────────────┐   ┌────────────────┐
 │ LocationSource│   │ MotionSource   │   CoreLocation / CoreMotion
 └──────┬────────┘   └──────┬─────────┘
        │ samples           │ activity (walk/run/cycle/auto/still)
        ▼                   ▼
 ┌──────────────────────────────────────┐
 │ SampleProcessor                      │  filter, de-noise, classify mode,
 │                                      │  interpolate, score trust
 └──────┬───────────────────────────────┘
        │ TrackSegments (mode, points, trust)
        ▼
 ┌──────────────────┐      ┌──────────────────┐
 │ RevealEngine     │─────▶│ FogStore         │  chunked per-cell state
 └──────┬───────────┘      └──────┬───────────┘
        │ visit events            │ cell state
        ▼                         ▼
 ┌──────────────────┐      ┌──────────────────┐      ┌──────────────┐
 │ StatsEngine      │      │ DecayModel       │◀─────│ HomeService  │
 └──────────────────┘      └──────┬───────────┘      └──────────────┘
                                  │ clarity (0…1) per cell
                                  ▼
                           ┌──────────────────┐
                           │ FogRenderer      │  map overlay
                           └──────────────────┘
```

The core logic (grid, decay, reveal, trust) is pure Swift with no UIKit/MapKit dependencies, so it can be unit-tested and tuned without running around outside.

---

## 3. The grid

Everything is stored and computed on a fixed world grid.

**Choice: Web Mercator (slippy map) tile coordinates at zoom 20.**

- One cell ≈ 38 m on a side at the equator, ≈ 27 m at 45° latitude (e.g. Toronto). That's about the size of a building or a short stretch of street, which suits a 30–60 m sight radius.
- It lines up exactly with map tiles. A tile at any lower zoom `z` holds a `2^(20−z) × 2^(20−z)` block of cells, so building fog tiles is just bit-shifting.
- A cell ID is `(x, y)` as two `UInt32`s, packed into one `UInt64` key.
- Cells cover less ground near the poles. That's acceptable; almost nobody lives there.

Alternatives considered: geohash (cells don't line up with map tiles), H3 hexagons (nicer geometry, but no native Swift library and a poor fit with map tiles). We can revisit if hexagons become part of the art direction.

### Chunks

Cells are grouped into **chunks**: one zoom-14 tile = 64 × 64 = 4,096 cells ≈ 2.4 km × 2.4 km at the equator. A chunk is the unit of storage, loading and render caching. Most chunks are sparse; only touched cells are stored.

---

## 4. Data model

### 4.1 Per-cell state (inside a chunk)

```swift
struct CellState {                    // ~20 bytes, packed
    var firstVisitDay: UInt16         // days since 2000-01-01 (UTC, 1-based; 0 = never). 2000 leaves room for imported history
    var lastVisitDayByTier: (UInt16, UInt16, UInt16, UInt16) // transit, cycle, foot, dwell; 0 = never
    var lastSeen: UInt32              // minutes since epoch; for visit debouncing
    var visitCount: UInt16            // debounced visits
    var trust: UInt8                  // lowest trust level that contributed (anti-cheat, see §10)
}
```

Why a last-visit date for each **tier** instead of one "expires at" date:
- Expiry depends on the *current* home (rule 5), so it has to be computed when read, not stored when written.
- If you walked a street last month and drove it yesterday, the drive must not shorten how long the walk keeps it clear. Keeping each tier separately lets the decay model take the best one (§5).

**Tiers** (from least to most deliberate): `transit` (car, bus, train), `cycle`, `foot` (walk or run), `dwell` (stationary for ≥ N minutes, from a visit).

### 4.2 Storage

| Data | Store | Why |
|---|---|---|
| Fog chunks | One binary file per chunk in Application Support/Fog (`FogStore` actor), sparse cell map | Per-cell rows would be slow. Files rather than SwiftData blobs: always read and written whole, writable in the background while locked (`completeUntilFirstUserAuthentication`), and no main-actor model-context friction. CloudKit sync can upload them as assets |
| Home history | SwiftData `HomePeriod { coordinate, start, end?, source: .user/.detected, confirmed }` | Small, relational |
| Places and visits (stats) | SwiftData `PlaceStat { kind: city/country/region, id, name, visitCount, firstVisit, lastVisit }` | Small, queryable |
| Daily summary | SwiftData `DaySummary { date, newCells, distanceByMode, places }` | Powers the journal and timeline features |
| Raw samples | In memory plus a rolling on-disk buffer (≤ 48 h), then deleted | Privacy (rule 8); used only for crash recovery and anti-cheat checks |

All tuning values live in one `MistConfig` struct (§12), not scattered through the code.

CloudKit sync (private database) is planned for later. SwiftData + CloudKit needs optional/defaulted properties and no unique constraints; the models above should follow those rules from the start so sync is easy to switch on later.

---

## 5. Decay model

For each cell, at read time:

```
for each tier t with a visit:
    duration_t = base(t) × distanceMultiplier(d) × repeatBonus(visitCount)
    expiry_t   = lastVisitDay[t] + duration_t
expiry = max over tiers of expiry_t

age      = now − (lastVisitDay of the tier that produced expiry)
progress = age / duration                    // 0 = fresh, 1 = fully expired
clarity  = 1                                  if progress ≤ hold
         = 1 − smoothstep(hold, 1, progress)  otherwise
```

- `d` = distance from the cell to the **current** home. If no home is set, the multiplier is 1×.
- `hold` (e.g. 0.6) keeps a cell fully clear for most of its life, then it hazes over. That haze is the visual nudge to go back.
- `clarity` drives fog opacity: `fogAlpha = 1 − clarity`.

Starting values (all in `MistConfig`, all to be tuned by feel):

| base(tier) | |
|---|---|
| transit | 180 days |
| cycle | 365 days |
| foot | 730 days |
| dwell | 1,095 days |

| distanceMultiplier(d) | |
|---|---|
| < 2 km | 0.5× |
| 2–25 km | 1× |
| 25–300 km | 3× |
| > 300 km | ∞ (never decays) |

Values are interpolated between the bands so there's no visible edge at a band boundary.

`repeatBonus(n) = min(3, 1 + 0.35 × log2(n))`, so 1 visit → 1×, 4 → 1.7×, 16 → 2.4×, and it caps at 3× from about 50 visits.

**Moving house:** a new `HomePeriod` becomes current, and every cell is re-evaluated from the new home on the next render. The old neighbourhood is now "far", gets a long or infinite duration, and stays clear. No data needs to be migrated.

---

## 6. Location and motion pipeline

### 6.1 Sources (iOS 17 APIs)

- **`CLLocationUpdate.liveUpdates(_:)`** (async sequence) for foreground and active tracking. The configuration switches between `.fitness`, `.otherNavigation` and `.automotiveNavigation` depending on the detected mode.
- **`CLBackgroundActivitySession`** to keep updates running in the background (with `UIBackgroundModes: location`).
- **`CLLocationUpdate.isStationary`** to tell when the user has stopped, which starts resting (§6.2).
- **`CLMonitor`** (iOS 17) geofences: one around the rest spot, to turn GPS back on when the user leaves.
- **Visit monitoring and significant-change monitoring** (`CLLocationManager`) as cheap "wake up" triggers that relaunch the app after the system terminates it, and to detect dwells.
- **`CMMotionActivityManager`** to classify walking, running, cycling, automotive or stationary. **`CMPedometer`** for step counts (used for trust scoring).

### 6.2 Battery strategy

Tracking alternates between **moving** and **resting** on its own. It used to keep a background session open all the time, so GPS stayed ready and the location indicator stayed on even while the user sat at home for hours.

| State | What's running |
|---|---|
| Resting (the usual state at home, work, anywhere the user stops) | No GPS and no background session. A `CLMonitor` geofence (150 m) around the rest spot, plus visits + significant-change monitoring. Close to zero cost |
| Moving on foot / by bike | `.fitness` live updates in a `CLBackgroundActivitySession` |
| Moving by vehicle | `.automotiveNavigation`; reveals a thin strip only |
| Recording (manual) | Live updates stay on until the user taps Stop, even through short stops |
| > 150 km/h (flight) | Ignore samples; nothing is revealed |

- **Moving → resting:** iOS reports the user stationary for 3 minutes, or the sample processor sees a dwell (10 min within 30 m). The path so far is saved, GPS stops and the geofence is placed. Only with Always permission, since the app has to turn GPS back on from the background.
- **Resting → moving:** the geofence reports an exit, a visit at the rest spot gets a departure, or a significant-change reading is clearly outside the spot (distance minus its accuracy > 150 m). The rest spot is saved, so a relaunch by any of these keeps GPS off until then.
- **The gap:** an exit arrives 100–200 m after leaving. The first good fix is joined to the rest spot with a straight segment (transit tier, low trust), up to 600 m; further than that the gap stays open. The spot itself is already cleared as a dwell.
- **Recording:** a Record button in the map toolbar keeps GPS on until Stop, then shows the distance and time. A Lock Screen Live Activity needs a widget extension target (not built yet).
- Pausing (Settings) stops live updates and clears the rest spot; visits and significant changes keep running so the app wakes to resume.

Target: **< 5% battery per day** for a typical commuter. Measure this with Instruments' energy log before beta, and check on a real device how quickly the geofence fires.

### 6.3 SampleProcessor

1. **Filter:** drop samples with `horizontalAccuracy > 50 m` or impossible jumps.
2. **Source check:** read `sourceInformation.isSimulatedBySoftware` / `isProducedByAccessory` and pass it on to trust scoring.
3. **Classify:** pair each sample with the most recent confident motion activity to get its tier.
4. **Interpolate:** fill gaps between samples (up to a limit) so fast or sparse movement doesn't leave dotted trails.
5. **Segment:** produce a `TrackSegment { tier, points, trust }`.

---

## 7. RevealEngine

For each segment, mark every cell within `sightRadius(tier)` of the path (sweep a circle along each line segment and rasterise onto the grid):

| tier | sight radius |
|---|---|
| foot / dwell | 40 m |
| cycle | 30 m |
| transit | 15 m (roughly the width of the road) |

Updating a cell:
- Set `lastVisitDayByTier[tier] = today`, and set `firstVisitDay` if this is the first visit.
- **Visit debounce:** if `now − lastSeen > 3 h`, increment `visitCount`. Always update `lastSeen`.
- `trust = min(trust, segment.trust)`.

A cell is revealed if its center is within the radius of the path **or** the path passes through it, so radii smaller than half a cell (driving) never leave holes. Consecutive points further apart than a per-tier `maxGapMeters` are treated as a GPS gap and not joined.

Each changed chunk is written once per batch, and the renderer is told which tiles are now out of date.

**Dwells** (from a `CLVisit`, or stationary for ≥ 10 min) reveal at the `dwell` tier within a slightly larger radius.

---

## 8. Rendering

SwiftUI's iOS 17 `Map` doesn't support custom tile overlays, so the map view is an **`MKMapView` wrapped in `UIViewRepresentable`**.

**v1 (built in M3):** `FogTileRenderer` turns stored cells into 512 px tile images, independent of the map SDK:
- Paint a grayscale clarity mask (one square per revealed cell, gray = hazing over), with a margin of neighbouring cells.
- Gaussian-blur it (≈0.6 cell, 1.5–28 px) so cell edges and diagonal stair-steps melt into soft shapes, then use it to cut a fog layer. Core Image runs with color management off, because the mask holds clarity values, not colors.
- `FogTileOverlay` (`MKTileOverlay`) serves the tiles to an `MKMapView` (muted style, points of interest hidden, fog above labels).
- **MapKit quirk:** `MKTileOverlayRenderer.reloadData()` drops tiles but never re-requests them from a custom `loadTile`. When the fog changes, `FogMapView` adds a new overlay and removes the old one 0.6 s later.
- **Level of detail:** for now each tile scans the stored chunks in range, which is fine for a few hundred thousand cells. Build the downsampled pyramid when profiling says so.

**Cloud shading (built):** the fog isn't a flat tint. `FogTileRenderer` shades each pixel from the blurred mask plus `CloudNoise`, a tileable fractal noise sampled in world pixel coordinates (two layers with unrelated periods, so it lines up across tiles and doesn't visibly repeat):
- Density and light/shade follow the noise, so the fog reads as cloud.
- Edges and haze break up along the noise into wisps (`wispiness`), with a brighter rim.
- The fog casts a faint shadow south-east onto cleared ground (`shadowOpacity`), so it seems to float above the map.

**Mapbox trial (built, behind a debug switch):** `MapboxFogMapView` shows the same fog tiles on Mapbox Maps v11 through a `CustomRasterSource`, above the Standard style. `MapLook` holds trial looks (Standard style colours, light preset and font, each with its own fog colour); switching looks reloads the style. The access token comes from the git-ignored `Config/Secrets.xcconfig` via `MBXAccessToken`.
- The **Toy** look tilts the camera and turns on 3D buildings, trees and landmarks. To stop them sticking up through the fog, `FogOutline` traces the cleared cells into polygons and a Mapbox `ClipLayer` removes 3D content everywhere except cleared areas, refreshed when the map comes to rest.
- The map stays north-up with a fixed tilt per look; rotate and tilt gestures are off.
- The Apple map (`FogMapView`) is kept for comparison until a look is chosen.

**Later: Metal fog layer**, kept behind a `FogRenderer` protocol. If the art direction wants animated, drifting, volumetric fog, a Metal layer synced to the map camera can replace the tile overlay without touching the data layer.

---

## 9. Home detection

1. If the user set a home, use it.
2. Otherwise, collect visits. A place where the user dwelt overnight (roughly 22:00–06:00) on ≥ 5 of the last 10 nights becomes a **candidate**.
3. Ask the user to confirm ("Is this home?"); they can accept, adjust the pin, or say no.
4. Detecting a new candidate far from the confirmed home ("Have you moved?") prompts the user. If they confirm, the current `HomePeriod` is closed and a new one opened.

Home coordinates never leave the device. Any future social feature must hide the home area (e.g. by fogging a radius around it for others).

---

## 10. Anti-cheat hooks (built now, enforced later)

Each segment gets a **trust score**:
- `isSimulatedBySoftware` or `isProducedByAccessory` → untrusted
- Motion doesn't match GPS (moving on foot with 0 steps, stationary activity while the location moves) → low
- Teleports, impossible speeds, suspiciously perfect smoothness or constant accuracy → low

Low-trust movement **still clears the user's own fog** (cheating only hurts the cheater), but is stored in `CellState.trust`. Badges, leaderboards and sponsored rewards will later require high-trust data, plus proof at the venue (QR code, NFC tag, iBeacon, staff code) for anything with real value. App Attest will be used once there's a server.

---

## 11. Stats (journal)

`StatsEngine` turns visits and new cells into lifetime records that never decay:
- Countries / regions / cities visited, with a visit count each (a visit = entered the area after being away ≥ 12 h)
- Area explored (current and lifetime), new cells per day
- Distance by mode
- "Firsts": first new country this year, a new neighbourhood, etc.

**Boundary data:** bundle offline boundaries (Natural Earth for countries and states is public domain; cities need a source with a compatible licence, TBD). Don't rely on `CLGeocoder` for this; it's rate-limited and needs a network connection.

**Deferred:** street-level counts ("walked Queen St W 43 times") need snapping GPS points to street segments using OpenStreetMap data. Planned for v2.

---

## 12. Configuration

```swift
struct MistConfig {
    var baseDuration: [Tier: TimeInterval]
    var distanceBands: [(maxKm: Double, multiplier: Double)]
    var repeatBonusSlope: Double, repeatBonusCap: Double
    var holdFraction: Double
    var sightRadius: [Tier: Double]
    var visitDebounce: TimeInterval
    var maxAccuracy: Double, flightSpeedCutoff: Double
}
```

The DEBUG build gets a hidden tuning screen to change these values live and a **"time travel" slider** to preview decay months into the future.

---

## 13. Module layout

```
mist/
  App/            MistApp, root navigation, dependency wiring
  Core/           pure Swift, unit tested
    Grid/         CellID, ChunkID, Mercator math, rasterisation
    Fog/          CellState, chunk encoding, DecayModel, RevealEngine
    Trust/        trust scoring
    Config/       MistConfig
  Services/
    Location/     LocationSource, background session, SampleProcessor
    Motion/       MotionSource, pedometer
    Home/         HomeService, detection
    Stats/        StatsEngine, boundary lookup
  Persistence/    SwiftData models, FogStore
  Map/            MKMapView wrapper, FogTileOverlay, LOD pyramid
  Features/       SwiftUI screens: Map, Journal, Settings, Onboarding
mistTests/        Core/ is tested here (grid, decay, reveal, trust)
```

`Core` could later become a local Swift package if build times or reuse (watchOS, widgets) call for it.

---

## 14. Permissions, privacy and App Store

- Info.plist: `NSLocationWhenInUseUsageDescription`, `NSLocationAlwaysAndWhenInUseUsageDescription`, `NSMotionUsageDescription`, `UIBackgroundModes = [location]`.
- **Tracking is always on.** There's no switch to forget (the main failure of similar apps). `Tracker.start()` runs at every launch, including background relaunches. On first open the app asks for When-In-Use, then immediately for Always; if the user ends up without Always, or turns off Precise Location, a banner explains what's missing and links to Settings (the system prompts can't be shown twice).
- App Review (guideline 2.5.4) checks that background location is justified. Onboarding (M6) should explain why before the first prompt, which also raises the Always acceptance rate.
- Add a privacy manifest (`PrivacyInfo.xcprivacy`) and accurate App Store privacy labels. Location is collected but not linked to the user's identity and not used for tracking, as long as nothing leaves the device.
- Add a "Delete all my data" option in Settings.

---

## 15. Project setup (M0, done)

- Deployment target is iOS 17.0; Swift 6 language mode; iPhone only.
- Bundle ID `com.pasanpremaratnepersonalteam.mist` (same pattern as other projects; can change before the App Store record is created).
- Location and motion usage descriptions are set via `INFOPLIST_KEY_*` build settings.
- `UIBackgroundModes = [location]` lives in `Config/Info.plist`, which is merged with the generated Info.plist (Xcode has no build setting for it).
- `mistTests` unit test target (Swift Testing).
- Entry point renamed to `MistApp`; the `Playgrounds` import was removed.

---

## 16. Milestones

| # | Milestone | Done when |
|---|---|---|
| M0 | Project setup | §15 done; app builds on iOS 17 |
| M1 ✅ | Core logic | Grid, CellState encoding, DecayModel and RevealEngine with unit tests; feeding a fake GPX track produces the expected cells |
| M2 ✅ (battery not yet measured) | Tracking | Foreground and background tracking with motion classification; debug map draws raw cells; battery measured |
| M3 ✅ | Fog | `FogTileOverlay` with soft edges, gradual haze and LOD; time-travel debug slider |
| M4 | Home | Manual and detected home, confirmation flow, decay relative to home, moving house |
| M5 | Journal | Basic stats: area, countries/cities with visit counts, new cells per day |
| M6 | Ship-ready | Onboarding, permissions flow, privacy manifest, data deletion, TestFlight |
| M4.5 | Settings | Units, home, privacy zones, pause, battery-saver mode, delete all data |
| M5.5 | Import | One pipeline for Apple Health workout routes, photo locations and GPX (later Google Timeline). Imported areas get a lower trust tier: they clear your map but don't count toward competitive or sponsored rewards. Photos: own camera photos only, a small circle per photo, photo date as visit date |
| Later | | Badges, notifications ("your old haunt is fading"), widgets, Watch, iCloud backup, art direction pass, cloud drift, Metal fog, social, quests and sponsors, street stats |

---

## 17. Open questions

1. Sight radius and decay values: start with the numbers above and tune them on real walks.
2. City boundary data source and licence.
3. Opt-in timeline: should users be able to keep full timestamped tracks for replay? (Privacy tradeoff; off by default.)
4. Should GPX / Google Takeout import come earlier (M5/M6)? It makes day one much better.
5. Should fog decay daily or continuously? (Daily keeps tile caching simple.)
6. Which map look ships, and do we keep the Apple map at all?

---

## 18. Backend and social (later)

Nothing here is built; these are the decisions so far, so local work doesn't paint us into a corner.

- **No account needed to explore.** Accounts only unlock social features. Sign in with Apple is the main login (App Store rules require an equally private option if other logins are offered, and in-app account deletion).
- **Raw location never leaves the device.** The server only gets what social features need: totals, badges, cities visited, maybe a coarse blurred footprint. Home areas are always hidden from others.
- **Backup first, social later.** iCloud (CloudKit) private database for backup and sync needs no account of our own. Social features (friends, leaderboards, sponsored campaigns) need a real backend; Supabase (Postgres, with location queries) plus Sign in with Apple is the likely start.
- **Anti-cheat that matters runs on the server**: trust tiers from §10, App Attest, and proof at the venue for anything with real value.
- The data model is ready: stable cell and chunk IDs, visit dates and a trust byte on every cell.
