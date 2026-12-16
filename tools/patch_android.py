#!/usr/bin/env python3
"""Chèn quyền vị trí, khai báo mở URL và Google Maps API key vào AndroidManifest.xml
sau khi chạy `flutter create --platforms=android .`

Dùng: GOOGLE_MAPS_API_KEY=xxxx python3 tools/patch_android.py
"""
import os
import re
import sys

PATH = "android/app/src/main/AndroidManifest.xml"
key = os.environ.get("GOOGLE_MAPS_API_KEY") or (sys.argv[1] if len(sys.argv) > 1 else "")
if not key:
    print("CẢNH BÁO: chưa có GOOGLE_MAPS_API_KEY, nền Google sẽ không hiển thị.")
    key = "YOUR_API_KEY_HERE"

with open(PATH, encoding="utf-8") as f:
    s = f.read()

if "ACCESS_FINE_LOCATION" not in s:
    perms = (
        '\n    <uses-permission android:name="android.permission.ACCESS_FINE_LOCATION"/>'
        '\n    <uses-permission android:name="android.permission.ACCESS_COARSE_LOCATION"/>'
        '\n    <uses-permission android:name="android.permission.INTERNET"/>\n'
    )
    s = re.sub(r"(<manifest[^>]*>)", lambda m: m.group(1) + perms, s, count=1)

intents = (
    '\n        <intent><action android:name="android.intent.action.VIEW"/>'
    '<data android:scheme="https"/></intent>'
    '\n        <intent><action android:name="android.intent.action.VIEW"/>'
    '<data android:scheme="geo"/></intent>'
)
if 'android:scheme="geo"' not in s:
    if "<queries>" in s:
        s = s.replace("<queries>", "<queries>" + intents, 1)
    else:
        s = s.replace("</manifest>", "    <queries>" + intents + "\n    </queries>\n</manifest>", 1)

meta = f'\n        <meta-data android:name="com.google.android.geo.API_KEY" android:value="{key}"/>\n    '
if "com.google.android.geo.API_KEY" not in s:
    s = s.replace("</application>", meta + "</application>", 1)

s = re.sub(r'android:label="[^"]*"', 'android:label="Bản đồ thửa đất"', s, count=1)

with open(PATH, "w", encoding="utf-8") as f:
    f.write(s)
print("Đã cập nhật", PATH)
