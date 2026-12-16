# Bản đồ thửa đất (MVP)

Ứng dụng Flutter mở file **SHP** (kèm .dbf, .prj), **DXF**, **DWG** và **DGN (v7, v8)** (hoặc cả .zip) trực tiếp trên điện thoại:

- Đọc SHP/DBF và DXF ASCII bằng Dart thuần (không cần thư viện native), hỗ trợ điểm, đường, vùng (có lỗ).
- **DWG / DGN v7 / DGN v8** đọc bằng thư viện native [cadkit](https://crates.io/crates/cadkit) (Rust, giấy phép MIT hoặc Apache-2.0, không dùng SDK trả phí, không cần server). DWG hỗ trợ R2000–R2018; tự bung block (INSERT); polyline có cung bulge; nhãn TEXT/MTEXT gắn vào thửa kín.
- DXF: LINE, LWPOLYLINE, POLYLINE, CIRCLE, ARC, POINT, INSERT; TEXT/MTEXT được gắn thành "Nhãn" của thửa (đa giác kín) chứa nó; layer hiện trong bảng thuộc tính.
- Đổi **VN-2000 → WGS84** (PROJ/proj4dart, 7 tham số) và hiển thị trên **nền Google** (vệ tinh, vệ tinh + nhãn, đường, địa hình).
- Định vị người dùng (GPS), nút "Vị trí của tôi".
- Chạm vào thửa đất → bảng **thuộc tính** (.dbf) + nút **Chỉ đường**.
- Chỉ đường theo **cách 1**: mở Google Maps / Apple Maps / app bản đồ khác có sẵn (miễn phí, không cần Directions API).
- Thanh "Độ mờ" chỉnh độ trong suốt lớp bản vẽ để đối chiếu với ảnh vệ tinh.

## 1. Lấy Google Maps API key (miễn phí cho Maps SDK trên di động)
1. Vào Google Cloud Console, tạo project, bật thanh toán (bắt buộc dù dùng phần miễn phí).
2. Bật **Maps SDK for Android** (và **Maps SDK for iOS** nếu làm iOS).
3. Tạo API key. Khi thử nghiệm, chỉ cần giới hạn theo API (Maps SDK for Android).
   Nếu giới hạn theo tên gói + SHA-1 thì SHA-1 phải khớp keystore ký APK
   (APK build trên GitHub Actions dùng keystore debug khác nhau mỗi lần, nên nền sẽ trắng).

## 2A. Build APK miễn phí bằng GitHub Actions (không cần cài Flutter, không cần cài Rust)
1. Tạo repo GitHub (private cũng được), đẩy toàn bộ thư mục này lên nhánh `main`.
2. Repo → Settings → Secrets and variables → Actions → New secret: `GOOGLE_MAPS_API_KEY`.
3. Tab Actions → "Build APK" → Run workflow (hoặc chỉ cần push).
4. Tải file `map-viewer-apk` ở mục Artifacts, giải nén ra `app-release.apk`, chép sang điện thoại Android và cài (cho phép "cài từ nguồn không rõ").

## 2B. Build trên máy có Flutter
```bash
./setup_local.sh <GOOGLE_MAPS_API_KEY>
flutter run                    # chạy thử trên điện thoại cắm cáp
flutter build apk --release    # file ở build/app/outputs/flutter-apk/
```

## 3. Thử nhanh
Chép `sample/mau_ha_noi_vn2000.zip` (SHP) hoặc `sample/mau_ha_noi_vn2000.dxf` (DXF), hoặc file DWG/DGN của bạn vào điện thoại, mở app → biểu tượng thư mục → chọn file.
Dữ liệu mẫu: 6 thửa (1 thửa có lỗ) và 1 đoạn đường gần Hồ Gươm, Hà Nội, hệ VN-2000 kinh tuyến trục 105°00', múi 3°.
Chạm vào thửa để xem thuộc tính, bấm "Chỉ đường".

## Hạn chế hiện tại (cần biết)
- **DWG / DGN:** cadkit là dự án còn rất mới (2026). Mình đã thử đọc được file DWG R2000/2004/2013/2018, DGN v7 và DGN v8 công khai, nhưng **chưa thử trên bản đồ địa chính thật của Việt Nam**. Hãy đối chiếu vài điểm có toạ độ đã biết trước khi tin dùng. Hatch, dimension, mesh, 3D chưa được vẽ; DWG/DGN không có hệ toạ độ nên vẫn phải chọn múi VN-2000 thủ công; DGN v7/v8 phụ thuộc đơn vị trong file (kiểm tra lệch tỉ lệ).
- Thư viện DWG/DGN chỉ build cho **Android** (workflow GitHub Actions làm sẵn); iOS chưa có. Build lần đầu mất vài phút vì phải biên dịch Rust.
- **DXF:** chỉ đọc DXF dạng văn bản (không đọc DXF nhị phân); bỏ qua cung bulge trong polyline, SPLINE, ELLIPSE, HATCH và nội dung bên trong block; TEXT không nằm trong thửa kín nào sẽ không hiển thị.
- **Bảng mã .dbf:** đọc tốt UTF-8. File TCVN3 hoặc Windows-1258 sẽ lỗi font, hãy chuyển sang UTF-8 bằng QGIS (Layer → Save As → Encoding UTF-8).
- Mỗi lần mở dùng một hệ toạ độ chung cho mọi lớp trong lần mở đó.
- Tham số 7 chiều VN-2000 → WGS84 là bộ tham số quốc gia dùng chung; công trình cần độ chính xác cao nên dùng tham số của địa phương (sửa trong `lib/crs.dart`).
- Hiển thị tối đa 1500 đối tượng trong khung nhìn để mượt; phóng to để xem đủ.
- Mã nguồn **chưa được biên dịch/kiểm thử trên thiết bị** trong môi trường tạo ra nó; lần build đầu có thể cần chỉnh nhỏ theo phiên bản Flutter hiện hành.
- Phần iOS chưa cấu hình (cần thêm key vào AppDelegate và quyền vị trí trong Info.plist).
