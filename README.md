# TELLA — Native Android Novel Mention Extractor (Flutter + Rust)

A native Android app built with **Flutter (GPU-rendered UI)** and a **Rust native core engine (`dart:ffi`)** for instant multi-arc `.epub`, `.txt`, and `.html` extraction.

## Features
- **Native Rust Search Engine:** Compiled to `arm64-v8a` & `armeabi-v7a` (`.so`). Unpacks EPUB archives in exact spine order, detects Arc & Chapter names, and extracts every match with **3-paragraph context** (1 before + matched + 1 after) with automatic overlap merging.
- **Clean OLED Dark Default:** Matte dark editorial layout—zero neon clutter, crisp typography, native haptics, and 120fps scrolling.
- **Optional Picture Theme (Settings):** Off by default. Upload any picture from your phone gallery to use as a live blurred/dimmed background theme—with automatic **Material You color extraction** so accents match your wallpaper.
- **Feed + Focus Deck Modes:** Switch between vertical Feed (swipe right to save, swipe left to dismiss) and horizontal Focus Deck.
- **One-Tap Export:** Copy formatted scenes straight to clipboard for Google Docs, or share as `.doc` / `.txt`.

## Build Your `.apk` Directly From Your Phone (No PC Needed)
1. Create a free repository on [GitHub](https://github.com/new) (e.g., `tella-extractor`).
2. Upload all files from this ZIP into the repository, keeping `.github/workflows/build_apk.yml` in place.
3. Open the **Actions** tab in your GitHub repo.
4. Tap **Build Tella Android APK** → **Run workflow** (also runs automatically on push).
5. Wait ~4–6 minutes for the green checkmark.
6. Scroll to **Artifacts** and download **`tella-android-apks`**.
7. Unzip and install **`app-arm64-v8a-release.apk`** on your Android phone.
