# WHEREONEARTH — alpha 0.2

EXPLORE. GUESS. COMPETE.

Private multiplayer geography guessing game. HTML/CSS/JavaScript + Supabase; no build step. Mapillary + KartaView imagery, MapLibre GL JS / OpenFreeMap, Natural Earth country polygons and geoBoundaries administrative polygons.

## Deployment
1. Upload the contents of this directory to the `main` branch of the dedicated public `whereonearth` repository (do not upload a ZIP as a single file).
2. GitHub → Settings → Pages → Build and deployment → Deploy from a branch → `main` / `(root)` → Save.
3. Create a free Supabase project. In its SQL Editor run `supabase/schema.sql` ONCE on the new project. The `woe` schema must remain unexposed. Enable anonymous sign-ins and email sign-ins in Auth; set Site URL and allowed redirect URL to the deployed app URL. Configure Auth abuse protection/CAPTCHA before broad public use. The current front end does not include a CAPTCHA widget yet.
4. Register a Mapillary developer application and obtain its client access token. No private application secret is needed. Set browser-public values in `config.js`: Supabase project URL, publishable (or legacy anon) key, and Mapillary client access token. Never commit a Supabase service_role/secret key, Mapillary client secret, personal password, or GitHub PAT. 
5. Test with two separate browser sessions. First test `engine.html` (requires token entry for Mapillary), then create a room, join, start, guess, verify shortened timer, results and final score. Try both providers on mobile and desktop. For test purposes choose a region with ample panorama coverage. 

## Status
- Settings: 5 rounds, 120 seconds, 15 seconds after first answer, max 10 people by default. Adjustable. No public matching or chat. New room codes are three digits (100–999); only active rooms reserve a code. Existing deployments must apply `supabase/migrations/20261211_three_digit_room_codes.sql` before creating new rooms. Codes are easily guessed and are not strong access control; abandoned active rooms are not automatically expired.
- Auth: anonymous and email/password; registered-user match history, not public profiles.
- Round state, timer, membership, results and score are computed by server RPC; anonymous/registered sessions both require membership. Realtime carries only room revision; polling reconciles timeouts. Scores use 5000 * exp(-distance/scale), rounded. Unanswered rounds score 0. The auto scale coefficient is an initial design assumption (world 2,000 km; otherwise 12% of region bounding-box diagonal, clamped), not a calibrated final formula.
- Region search: Natural Earth and geoBoundaries. Country, first- and second-level administration support is limited to data actually available. The world sample is not uniformly distributed: population-place probes interleaved with random interior points. Boundary simplification and country group definitions are approximate. Dateline and small-island cases need improvement.
- Both image providers are implemented but live API, CORS, panorama image formats, coverage, quotas, pagination and movement are NOT verified. KartaView movement is limited to retrieved 360-degree sequence frames; Mapillary's navigation can lead to non-panoramic images. No cross-provider navigation within a round. No guarantee of enough usable images in any area.
- Alpha: host browser prepares rounds, so host can inspect answers; clients may also inspect public imagery IDs or source links. This is not cheat-proof. No automated host transfer, lobby member removal, rematch or stale-room cleanup. Host region restoration is implemented but not live-tested. A player who closes the app remains in the room. Avoid unlimited-time matches with absent players. Do not claim production readiness.
- Supabase database SQL has not been executed against a live PostgreSQL instance. JS syntax, geometry, and a mocked mobile browser flow (guest, lobby, answer, shortened timer, results and final ranking) have local tests. Mock tests do not validate the real SQL or external services. No external secrets are bundled.

## Sources and attribution
- Mapillary https://www.mapillary.com/ and MapillaryJS https://mapillary.github.io/mapillary-js/ — keep source and image creator attribution.
- KartaView https://kartaview.org/ — keep source and image creator attribution, check applicable image license before release.
- MapLibre https://maplibre.org/; OpenFreeMap https://openfreemap.org/; OpenStreetMap contributors https://www.openstreetmap.org/copyright.
- Natural Earth https://www.naturalearthdata.com/ (public domain); geoBoundaries https://www.geoboundaries.org/ (gbOpen CC BY 4.0; see dataset metadata and original source attribution).

Local tests: `node --check app.js && node --check geo.js && node tests/geo.test.cjs`. Offline browser test: `python tests/browser_test.py` (requires Python Playwright, BeautifulSoup and Chromium).
