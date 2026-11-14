# iPhone → watch route messages (v1)

Wear Engine on iOS sends short P2P messages, so a route is split into JSON messages of at most 900 bytes. They are sent in order.

Coordinates are integer metres relative to the origin `o` (the route start): x points east, y points north. Projection: `x = (lon - lon0) * cos(lat0) * 111320`, `y = (lat - lat0) * 110540`.

| t | fields | meaning |
|---|--------|---------|
| `start` | `v` format version, `id` route id, `o` [lat, lon], `m` total metres, `s` seconds, `n` number of body messages, optional `dst` destination name (≤ 40 characters), `md` travel mode moto/car | Resets the watch's route buffer. |
| `turns` | `k` chunk index, `d` list of `[direction, metres, at, "street"]` | `direction`: left, right, sharp_left, sharp_right, straight, uturn, arrive. Drive `metres` from the previous turn, then turn onto `street`. `at` is the index into the route points. |
| `route` | `k`, `p` flat list `x,y,x,y,...` | Route polyline; chunks are joined in `k` order. |
| `roads` | `k`, `r` list of `[class, x,y, x,y, ...]` | Surrounding roads; class 1 = major, 0 = minor. A long road may arrive as several overlapping pieces. |
| `reroute` (watch → phone) | `id`, `at` [lat, lon], optional `h` (heading °, 0 = north), `v` (m/s) | The watch is off the route (sent at once, then at most every 25 s). The phone computes a new route from `at` that starts in direction `h` (OSRM `bearings`, ±60°), and sends it. Requests for an older `id`, or repeats while a reroute is still running, are ignored. |
| `ended` (watch → phone) | `id` | The user stopped navigation on the watch; the phone stops its background GPS. |
| `ack` (watch → phone) | `id` | The watch received the whole route. |
| `started` (watch → phone) | `id` | The user started navigation on the watch. |
| `arrived` (watch → phone) | `id` | The watch reached the destination. |
| `end` | `id` | All body messages sent; the watch checks it received `n` of them and starts navigating. |

Example:
```
{"t":"start","v":1,"id":3,"o":[21.024500,105.841200],"m":2310,"s":1660,"n":9}
{"t":"turns","k":0,"d":[["right",180,4,"Trần Xuân Soạn"],["right",420,11,"Phố Huế"]]}
{"t":"route","k":0,"p":[0,0,12,-35,...]}
{"t":"roads","k":0,"r":[[1,-120,40,-80,42],[0,10,5,14,60]]}
{"t":"end","id":3}
```

The watch app's side of this format is documented in the GoVia repository, docs/route-format.md. Never send malformed JSON: on lite wearables `JSON.parse` of a broken string can crash the app.

## Opening a place from Google Maps

The GoVia share extension (Google Maps or Apple Maps > Share > GoVia) opens the app with
`govia://open?text=<shared text>`. `SharedLink` follows short links such as maps.app.goo.gl and reads
the coordinates (`!3dLAT!4dLON`, `@LAT,LON` or `q=LAT,LON`). If there are none, it searches the
shared name and address with Photon. A Google Maps link pasted into the search box works the same way.

## Format v2 (current)

The phone sends `start` (`"v":2`), `turns`, `route`, `end`, and then `roads`. `start.n` counts the
turns and route messages only. The watch shows the preview as soon as `end` arrives, and draws the
roads as they come in. The watch still accepts v1.

- `{"t":"route","k":0,"z":"<encoded>"}`: for each point, `enc(dx) enc(dy)`. The previous point
  starts at (0,0) in each message, so the first point of each message is absolute.
- `{"t":"roads","id":N,"k":0,"z":"<encoded>"}`: for each road, `enc(class) enc(count)` and then
  `count` × `enc(dx) enc(dy)`. A single running position starts at (0,0) in each message and carries
  over from one road to the next.
- `enc(v)`:
  1. zigzag: `z = v >= 0 ? 2v : -2v-1`.
  2. 5-bit varint: while `z >= 32`, emit `z%32+32` and set `z = z/32`; then emit `z`.
  3. Each emitted value maps to a character of
     `0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz-_`.
  4. Examples: 1000 → `m-1`, -43 → `r2`, and the route [[-2,0],[-3,-43],[-72,-40]] → `301r2f46`.
- Roads are taken within 80 m of the route and simplified with Douglas-Peucker at 8 m. Each road is
  split into pieces of 30 points or fewer.

## Map detail (sent after `end`, all optional)

- In `roads.z`, the road class is 0..3: 0 = service or minor, 1 = residential, unclassified or living_street, 2 = secondary or tertiary, 3 = primary, trunk or motorway. Each class includes its `_link` roads.
- `{"t":"names","id":N,"k":0,"d":[["Trần Phú",cls,"<z>"],...]}` holds street names drawn along their road. `z` is a stretch of that road about 400 m long, 2 to 10 points, written as `enc(dx) enc(dy)` from (0,0), so the first point is absolute. Stretches are spaced about every 450 m along each street (OSM ways with the same name are joined end to end first), and two with the same name are at least 300 m apart. Smaller (`kiệt`/`hẻm`) roads with names are included. There are at most 60 per route, bigger roads first.
- `{"t":"water","id":N,"k":0,"z":"..."}` gives river and lake rings. Each ring is `enc(count)` followed by count × `enc(dx) enc(dy)`. The running position carries over between rings within a message, as for roads. Rings are closed implicitly, clipped to the route's box plus 400 m, simplified from 10 m, at most 140 points each, and at most 600 points in total.

- `{"t":"spd","id":N,"k":0,"d":[[0,50],[820,60],[2400,0]]}` lists speed limits along the route as `[metres, km/h]`. Metres are measured along the `route` polyline from its first point. A value holds until the next entry, and 0 means unknown (show no sign). Only changes are listed. Limits come from the OSM `maxspeed` tag of the road under the route, sampled every 20 m; a new value must hold for 40 m. These messages are sent right after `end`, before roads.
- `{"t":"green","id":N,"k":0,"z":"..."}` gives parks, grass and woods, in the same format as `water`. They are clipped to the route's box plus 250 m, with at most 500 points in total. Draw them under the roads.
- `{"t":"places","id":N,"k":0,"d":[["a",x,y,"Hàng Bạc"],...]}` gives at most 8 small labels (at most 3 of them areas), nearest to the route first. The kind is `a` area (phường, khu), `h` hospital, `f` fuel, `s` school, `m` market, `p` park, `l` landmark. Areas are taken within 600 m of the route and the rest within 200 m. Names are at most 24 characters.

The watch ignores any type it does not know, so older watch builds keep working.

## Watch settings (`cfg`)

`{"t":"cfg","as":1,"vb":1,"ks":1,"zm":0,"th":"dark","lg":"vi","ck":1,"cr":[775,46],"cc":[700,200]}` carries the watch app's settings, which are edited on the iPhone:

- `as`: start navigating automatically when a route arrives (1/0).
- `vb`: vibrate before turns (1/0).
- `ks`: keep the screen on while navigating (1/0).
- `zm`: map zoom, 0 = near, 1 = medium, 2 = far.
- `th`: map theme, `dark` or `light`.
- `lg`: language chosen in the iPhone app, `vi` or `en`. The watch uses it instead of its system language once received.
- `ck`: show the time of day on the navigation screen (1) or not (0).
- `cr`, `cc`: centre of the 76 × 30 px time pill on rectangular / round faces, in ‰ of screen width and height, dragged by the user in the iPhone settings. The watch uses the one for its shape and clamps it so the whole pill stays in the right-hand strip (x ≥ 0.66 W) inside the face (6 px margin; rect corner radius 0.18 W). Defaults `[775,46]` and `[700,200]`.

The phone sends it as the first message of every route, before `start`. The watch stores the values and applies them right away. Watches that do not know `cfg` ignore it.
