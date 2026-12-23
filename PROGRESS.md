# PrintDeck progress

Working list set by the owner on Dec 23, 2026. An item is checked only after its tests pass. Items that need a real iPad or P1S are marked "needs device test". Rust core and slicer are tested on Linux; Macs are used only for app screens and final builds.

## Carried over
- [x] Round 8 freeze fix: one navigation stack in the detail column again (5b3b5bf). The dark main-screen tour now reaches all 12 screens with no stalls (it froze after CAD before). Needs device test on the iPad.

## 1. Rust core: bugs in connection, uploads, queue, history, file conversion (a test for each fix)
- [ ] Printer connection (bambu-mqtt, bambu-tls, p1s-core)
- [ ] Uploads (bambu-ftps)
- [ ] Queue (p1s-library)
- [ ] History (p1s-library)
- [ ] File conversion (meshconv, threemf)

## 2. Fake printer tests (p1s-mock)
- [x] Wi-Fi drops mid-print: reconnects, the print carries on, a pause tried while offline is refused and never sent later (`p1s-core/tests/faults.rs`)
- [x] Wrong access code: fails once with a clear reason and stops logging in again
- [x] Failed upload: no print starts, the partial file is removed from the card, a retry works
- [x] Full SD card: reported as "microSD card is full", partial file removed, other files kept. Needs device test: which FTP reply a real P1S gives on a full card (assumed vsftpd's 451)
- [x] App closing mid-upload: no print starts, the printer stays idle, the next upload of the same name replaces the leftover. Known gap: the leftover half file stays on the card until then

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
- Dec 23: fake printer can now fill its SD card and cut an upload part way (`set_sd_capacity`, `cut_next_upload_after`), keeping the partial file like the real FTP server.
- Dec 23: fixed: a command sent just as the link dropped could be sent on the next connection seconds later (bambu-mqtt `discard_queued`, test). `send` can no longer hang waiting for room in the request queue.
- Dec 23: fixed: a failed or cut-off upload left a half file on the SD card that looked printable; it's now removed, and a full card gets its own message (p1s-core, bambu-ftps, tests).
- Dec 23: made `wake_recovers_a_link_that_died_silently` wait out a report already in flight (flaky under load).
