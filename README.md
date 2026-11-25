# GoVia (iPhone)

GoVia cho iPhone, đi kèm app GoVia trên đồng hồ Huawei (HarmonyOS lite wearable): chọn điểm đến trên bản đồ, tìm đường, rồi gửi lộ trình sang đồng hồ.

Tất cả dịch vụ đều miễn phí và mã nguồn mở:
- Bản đồ: [MapLibre](https://maplibre.org) + vector tiles [OpenFreeMap](https://openfreemap.org), dữ liệu © OpenStreetMap.
- Tìm địa chỉ: [Photon](https://photon.komoot.io).
- Tìm đường: OSRM trên máy chủ FOSSGIS (routing.openstreetmap.de), dùng hồ sơ ô tô cho cả xe máy và ô tô.
- Đường xung quanh cho bản đồ đồng hồ: Overpass API.

## Cách dùng
- Gõ địa chỉ vào ô tìm kiếm, hoặc **nhấn giữ** trên bản đồ để chọn điểm đến.
- Chọn cách đi, xem quãng đường và thời gian.
- Bấm 👁 để xem trước bản đồ sẽ hiện trên đồng hồ.
- Bấm **Gửi sang đồng hồ**. Định dạng tin nhắn: `docs/watch-protocol.md`. Gửi thật dùng Huawei Wear Engine SDK (tải trong CI).

## Build (không cần Mac)
GitHub Actions dùng máy macOS để build mỗi lần push, xem `.github/workflows/ios-build.yml`. Dự án Xcode được tạo từ `project.yml` bằng XcodeGen.

Nếu có Mac:
```
brew install xcodegen
xcodegen generate
open GoVia.xcodeproj
```

## Tình trạng
Xem `docs/STATUS.md` trong repo đồng hồ [govia](https://github.com/nhavoquang/govia). Ghi chú cho Claude: `CLAUDE.md`.
