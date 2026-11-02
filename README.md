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
- Bấm **Gửi sang đồng hồ**. Hiện app mới đóng gói dữ liệu (xem `docs/watch-protocol.md`); gửi thật cần thêm Huawei Wear Engine SDK.

## Build (không cần Mac)
GitHub Actions dùng máy macOS để build mỗi lần push, xem `.github/workflows/ios-build.yml`. Dự án Xcode được tạo từ `project.yml` bằng XcodeGen.

Nếu có Mac:
```
brew install xcodegen
xcodegen generate
open GoVia.xcodeproj
```

## Việc tiếp theo
1. Thêm Huawei Wear Engine SDK cho iOS, thay `PreviewWatchLink` bằng bản gửi thật.
2. Đăng ký Apple Developer (99 USD/năm), ký app và cài qua TestFlight.
3. Khi có nhiều người dùng, tự chạy máy chủ OSRM/Photon hoặc dùng gói trả phí, vì máy chủ công cộng chỉ cho dùng ở mức vừa phải.
