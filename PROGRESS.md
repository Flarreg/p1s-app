# PrintDeck progress

Working list set by the owner on Dec 23, 2026. An item is checked only after its tests pass. Items that need a real iPad or P1S are marked "needs device test". Rust core and slicer are tested on Linux; Macs are used only for app screens and final builds.

## Carried over
- [ ] Round 8 freeze fix: one navigation stack in the detail column again (5b3b5bf). Waiting on a Mac build and a UI tour to confirm.

## 1. Rust core: bugs in connection, uploads, queue, history, file conversion (a test for each fix)
- [ ] Printer connection (bambu-mqtt, bambu-tls, p1s-core)
- [ ] Uploads (bambu-ftps)
- [ ] Queue (p1s-library)
- [ ] History (p1s-library)
- [ ] File conversion (meshconv, threemf)

## 2. Fake printer tests (p1s-mock)
- [ ] Wi-Fi drops mid-print
- [ ] Wrong access code
- [ ] Failed upload
- [ ] Full SD card
- [ ] App closing mid-upload

## 3. Slicer tests (p1s-slicer, toolpath, threemf)
- [ ] Huge files
- [ ] Broken meshes
- [ ] Multi-color
- [ ] Many copies on one plate

## 4. Model sites (p1s-explore)
- [ ] Check search and downloads on each site and fix what's broken

## 5. Then
- [ ] Improve print failure detection (p1s-watch)
- [ ] CAD tab

## Log
