# First day with the real P1S (Dec 25)

Everything below was tested against the fake printer only. These are the
things only the real printer can prove, in the order to try them.

1. Printer setup: join Wi-Fi (2.4 GHz), Settings > WLAN > LAN Only Mode on,
   then Developer Mode on, then switch the printer off and on. Copy the access
   code last (it changes whenever either switch changes).
2. Connect in PrintDeck with IP, serial and access code. Expect the Dashboard
   to fill within a few seconds. This is the first test of the certificate
   fix: if it fails with a certificate error, send the Diagnostics log.
3. Live status: temperatures, AMS slots and colours, Wi-Fi strength. The
   chamber temperature row is hidden on purpose (the P1S has no sensor).
4. Light on and off, then heat the bed to 140 °F and turn it off: the first
   commands. If they're ignored and "The printer is turning down commands"
   appears, Developer Mode isn't applied yet: restart the printer.
5. Camera: start it on the Dashboard. Close the camera in Bambu Studio first;
   the printer serves one viewer at a time.
6. SD card screen: the file list loads (needs a microSD card in the printer).
7. First print: a small sliced file for a 0.4 mm nozzle (P1S profile). Upload
   progress, then Preparing within about a minute. If nothing starts after 90
   seconds the app says so.
8. Pause, resume and stop during that print.
9. Wrong access code on purpose: the message should say it changes with the
   LAN switches.

Fixes behind these (Dec 24): v1 certificate handshake (bambu-tls), Developer
Mode warning (alerts.rs, DEVELOPER_MODE_CODE), print error words
(print_errors.rs), nozzle and printer-model check before upload
(p1s-core fits_printer), 120 s save wait (bambu-ftps SAVE_TIMEOUT), firmware
update note, calibration runs kept out of History.
