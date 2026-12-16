#!/usr/bin/env bash
# Chạy 1 lần trên máy đã cài Flutter: ./setup_local.sh <GOOGLE_MAPS_API_KEY>
set -e
flutter create --platforms=android --org vn.mapviewer --project-name map_viewer .
GOOGLE_MAPS_API_KEY="$1" python3 tools/patch_android.py
# Cần Rust + Android NDK để có DWG/DGN (bỏ qua dòng dưới nếu chỉ cần SHP/DXF):
./tools/build_cadkit.sh || echo 'Bỏ qua: chưa build được thư viện DWG/DGN'
flutter pub get
echo "Xong. Cắm điện thoại và chạy:  flutter run   |  Build APK:  flutter build apk --release"
