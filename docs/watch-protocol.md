# iPhone → watch route messages (v1)

Wear Engine on iOS sends short P2P messages, so a route is split into JSON messages of at most 900 bytes. They are sent in order.

Coordinates are integer metres relative to the origin `o` (the route start): x points east, y points north. Projection: `x = (lon - lon0) * cos(lat0) * 111320`, `y = (lat - lat0) * 110540`.

| t | fields | meaning |
|---|--------|---------|
| `start` | `v` format version, `id` route id, `o` [lat, lon], `m` total metres, `s` seconds, `n` number of body messages, optional `dst` destination name (≤ 40 characters), `md` travel mode moto/car | Resets the watch's route buffer. |
| `turns` | `k` chunk index, `d` list of `[direction, metres, at, "street"]` | `direction`: left, right, sharp_left, sharp_right, straight, uturn, arrive. Drive `metres` from the previous turn, then turn onto `street`. `at` is the index into the route points. |
| `route` | `k`, `p` flat list `x,y,x,y,...` | Route polyline; chunks are joined in `k` order. |
| `roads` | `k`, `r` list of `[class, x,y, x,y, ...]` | Surrounding roads; class 1 = major, 0 = minor. A long road may arrive as several overlapping pieces. |
| `reroute` (watch → phone) | `id`, `at` [lat, lon] | The watch is off the route; the phone should compute a new route from `at` and send it again. |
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
