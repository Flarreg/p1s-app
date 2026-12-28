#!/usr/bin/env bash
# Runs on the emulator: installs the test build, takes the picture tour in
# dark mode at the Razr's inside-screen size and at a cover-screen size, and
# copies the pictures to android/build/shots.
set -uo pipefail
cd "$(dirname "$0")/.."
apk=android/app/build/outputs/apk/debug/app-debug.apk
test_apk=android/app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk
out=android/build/shots
mkdir -p "$out"
adb install -r -g "$apk"
adb install -r -g "$test_apk"
adb shell cmd uimode night yes
adb shell settings put global window_animation_scale 0
adb shell settings put global transition_animation_scale 0
adb shell settings put global animator_duration_scale 0
# A just-booted emulator can raise "Pixel Launcher isn't responding" over the
# app mid-test; system error dialogs stay hidden for these runs.
adb shell settings put global hide_error_dialogs 1 || true
adb shell am broadcast -a android.intent.action.CLOSE_SYSTEM_DIALOGS >/dev/null 2>&1 || true
status=0
adb logcat -c || true
# A p1s-server on this machine for the pairing test, as on the user's PC. The
# emulator reaches the host at 10.0.2.2; nothing leaves the machine.
pcs_bin="target/release/p1s-server"
pcs_data="$(mktemp -d)"
if [ -x "$pcs_bin" ]; then
  nohup "$pcs_bin" serve --no-slicer --data "$pcs_data" --listen 0.0.0.0:8766 > "$out/pc-server.log" 2>&1 &
  sleep 3
fi
# A fresh pairing code (it works once, for 10 minutes) as instrumentation arguments.
pc_args() {
  [ -x "$pcs_bin" ] || return 0
  local code
  code=$("$pcs_bin" pair --data "$pcs_data" 2>/dev/null | awk '$1 == "Code" {print $2}')
  [ -n "$code" ] && echo "-e pcCode $code -e pcAddress 10.0.2.2:8766"
}
# ONLY=CadTest,LibraryPrintsTest runs just those classes and skips the rest of the tour.
if [ -n "${ONLY:-}" ]; then
  IFS=',' read -ra classes <<< "$ONLY"
  for c in "${classes[@]}"; do
    adb shell wm size 1224x2992
    adb shell wm density 480
    adb shell pm clear com.printdeck.android >/dev/null
    sleep 2
    extra=""
    [ "$c" = "PcPairingTest" ] && extra="$(pc_args)"
    # shellcheck disable=SC2086
    adb shell am instrument -w -e class "com.printdeck.android.$c" $extra \
      com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-only-$c.log"
    if ! grep -q "^OK (" "$out/instrument-only-$c.log"; then
      status=1
      adb logcat -d -b crash > "$out/crash-only-$c.log"
      adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL|cadkernel|jna" | tail -120 >> "$out/crash-only-$c.log"
    fi
    adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true
  done
  exit $status
fi
run() {
  adb logcat -c || true
  local size=$1 res=$2 density=$3
  adb shell wm size "$res"
  adb shell wm density "$density"
  adb shell pm clear com.printdeck.android >/dev/null
  sleep 3
  adb shell am instrument -w -e size "$size" -e class com.printdeck.android.TourTest \
    com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-$size.log"
  if ! grep -q "^OK (" "$out/instrument-$size.log"; then
    status=1
    adb logcat -d -b crash > "$out/crash-$size.log"
    adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL|rust|panick" | tail -120 >> "$out/crash-$size.log"
  fi
  adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true
}
# A fresh install, using the real setup buttons.
adb shell wm size 1224x2992
adb shell wm density 480
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.FreshInstallTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-fresh.log"
if ! grep -q "^OK (" "$out/instrument-fresh.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-fresh.log"
fi

# Printing start to finish, checked step by step, from a fresh install.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.PrintFlowTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-flow.log"
if ! grep -q "^OK (" "$out/instrument-flow.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-flow.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# Every other screen used on the demo printer: Device, timelapses, maintenance,
# firmware, camera, Settings, Prints and Models.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.ScreensTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-screens.log"
if ! grep -q "^OK (" "$out/instrument-screens.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-screens.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL|rust|panick" | tail -120 >> "$out/crash-screens.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# Every Playground tool and the camera in full screen.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.PlaygroundCameraTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-playground.log"
if ! grep -q "^OK (" "$out/instrument-playground.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-playground.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-playground.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# Heaters, preheat, fans, speed, light; nozzle size, unload, maintenance.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.ControlsDeviceTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-controls2.log"
if ! grep -q "^OK (" "$out/instrument-controls2.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-controls2.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-controls2.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# Settings that change the app: units, dashboard, keep awake, offline, alerts, reset.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.SettingsActionsTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-settings2.log"
if ! grep -q "^OK (" "$out/instrument-settings2.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-settings2.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-settings2.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# Print screen checks: two plates, View in 3D, different material, wrong nozzle.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.PrintScreenTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-print2.log"
if ! grep -q "^OK (" "$out/instrument-print2.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-print2.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-print2.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# The SD card: save to library, print again, delete.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.SdCardTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-sdcard.log"
if ! grep -q "^OK (" "$out/instrument-sdcard.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-sdcard.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-sdcard.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# The Printer tab panels: camera, filament, conditions, details, Follow in 3D.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.DashboardTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-dashboard.log"
if ! grep -q "^OK (" "$out/instrument-dashboard.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-dashboard.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-dashboard.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# Device switches checked against the printer, and loading a slot.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.DeviceOptionsTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-device2.log"
if ! grep -q "^OK (" "$out/instrument-device2.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-device2.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-device2.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# Explore with no token (no site is contacted): sites listed, settings.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.ExploreTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-explore.log"
if ! grep -q "^OK (" "$out/instrument-explore.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-explore.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-explore.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# A printer at a documentation address nothing answers: waiting view, trust again, remove.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.PrinterSetupTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-setup2.log"
if ! grep -q "^OK (" "$out/instrument-setup2.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-setup2.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-setup2.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# Banners and a serious alert with its fix steps.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.AlertsTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-alerts.log"
if ! grep -q "^OK (" "$out/instrument-alerts.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-alerts.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-alerts.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# A file shared in from another app opens to print.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.ShareInTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-share.log"
if ! grep -q "^OK (" "$out/instrument-share.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-share.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-share.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# Library, queue and history.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.LibraryPrintsTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-library.log"
if ! grep -q "^OK (" "$out/instrument-library.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-library.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-library.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# Queue states, Start the next print, Try again, Clear finished; history filter and select many.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.QueueHistoryTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-queue.log"
if ! grep -q "^OK (" "$out/instrument-queue.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-queue.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-queue.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# Connection strip states against the demo printer: wrong code, new certificate, reconnecting, closed.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.ConnectionTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-connection.log"
if ! grep -q "^OK (" "$out/instrument-connection.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-connection.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-connection.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# Notifications: failure detection, and the due-to-finish reminder.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.NotificationsTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-notify.log"
if ! grep -q "^OK (" "$out/instrument-notify.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-notify.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-notify.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# Maintenance due levels and the critical print gate.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.MaintenanceTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-maintenance.log"
if ! grep -q "^OK (" "$out/instrument-maintenance.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-maintenance.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-maintenance.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# Saved printers: add, switch, forget; Printer details.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.SavedPrintersTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-printers.log"
if ! grep -q "^OK (" "$out/instrument-printers.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-printers.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-printers.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# Motion, jog pad and extruder.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.MotionTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-motion.log"
if ! grep -q "^OK (" "$out/instrument-motion.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-motion.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-motion.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# Camera settings, page and an unreachable camera.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.CameraTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-camera.log"
if ! grep -q "^OK (" "$out/instrument-camera.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-camera.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-camera.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# Filament rolls: the roll editor and a low roll.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.FilamentRollsTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-rolls.log"
if ! grep -q "^OK (" "$out/instrument-rolls.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-rolls.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-rolls.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# Library layout: tile size and favorites first.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.LibraryLayoutTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-library2.log"
if ! grep -q "^OK (" "$out/instrument-library2.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-library2.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-library2.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# Playground: draw on the bed, undo, clear, trace, stop.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.PlaygroundDrawTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-draw.log"
if ! grep -q "^OK (" "$out/instrument-draw.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-draw.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-draw.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# Every registry setting: change it from its row, then Reset to default.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.RegistrySettingsTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-registry.log"
if ! grep -q "^OK (" "$out/instrument-registry.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-registry.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-registry.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# CAD designs, history, export and Print.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.CadDesignsTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-cad2.log"
if ! grep -q "^OK (" "$out/instrument-cad2.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-cad2.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL|cadkernel" | tail -120 >> "$out/crash-cad2.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# The system file picker: Import, Choose a file, Choose another.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.FilePickerTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-picker.log"
if ! grep -q "^OK (" "$out/instrument-picker.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-picker.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-picker.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# 3D model and layer views, and Follow in 3D while printing.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.ViewerTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-viewer.log"
if ! grep -q "^OK (" "$out/instrument-viewer.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-viewer.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-viewer.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# Search everything and the list search.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.SearchTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-search.log"
if ! grep -q "^OK (" "$out/instrument-search.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-search.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-search.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# Appearance: preview, choices, Restore appearance defaults.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.AppearanceTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-appearance.log"
if ! grep -q "^OK (" "$out/instrument-appearance.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-appearance.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-appearance.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# Settings pages with their own actions: storage, history, print defaults, demo pace, open on.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.SettingsPagesTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-pages.log"
if ! grep -q "^OK (" "$out/instrument-pages.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-pages.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-pages.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# CAD: chamfer, shell, hole, mirror, pattern and a box.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.CadFeaturesTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-cad3.log"
if ! grep -q "^OK (" "$out/instrument-cad3.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-cad3.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL|cadkernel" | tail -120 >> "$out/crash-cad3.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# Failure detection: settings, pause on an alert, resume, stop.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.FailureWatchTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-watch.log"
if ! grep -q "^OK (" "$out/instrument-watch.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-watch.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-watch.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# Purge and cold pull helpers.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.FilamentHelpersTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-helpers.log"
if ! grep -q "^OK (" "$out/instrument-helpers.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-helpers.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-helpers.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# What needs attention: a printer error code and Device's section.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.AttentionTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-attention.log"
if ! grep -q "^OK (" "$out/instrument-attention.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-attention.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-attention.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# The Ready to print sheet: Not now and Print.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.ReadyToPrintTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-ready.log"
if ! grep -q "^OK (" "$out/instrument-ready.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-ready.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-ready.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# The SD card list when it can't be read and when it's empty.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.SdStatesTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-sdstates.log"
if ! grep -q "^OK (" "$out/instrument-sdstates.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-sdstates.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-sdstates.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# Haptics: buzzes where the iPad does, none when turned off.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.HapticsTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-haptics.log"
if ! grep -q "^OK (" "$out/instrument-haptics.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-haptics.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-haptics.log"
fi

# The demo printer page: Try the alerts and an event row.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.DemoPageTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-demopage.log"
if ! grep -q "^OK (" "$out/instrument-demopage.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-demopage.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-demopage.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# Library tiles: file type badge and times printed.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.LibraryTilesTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-tiles.log"
if ! grep -q "^OK (" "$out/instrument-tiles.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-tiles.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-tiles.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# Pairing with a PC running p1s-server: a wrong code, then pair, Check again, Unpair.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
# shellcheck disable=SC2046
adb shell am instrument -w -e class com.printdeck.android.PcPairingTest $(pc_args) \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-pcpair.log"
if ! grep -q "^OK (" "$out/instrument-pcpair.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-pcpair.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-pcpair.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# Playground: shake test, motor music, speed run.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.PlaygroundSoundTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-sound.log"
if ! grep -q "^OK (" "$out/instrument-sound.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-sound.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-sound.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# Playground: photo lithophane and quick image print from a picture in Files.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.PlaygroundPictureTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-picture.log"
if ! grep -q "^OK (" "$out/instrument-picture.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-picture.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-picture.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# CAD: push/pull, draft, move, sheet metal, primitives and a thread.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.CadMoreFeaturesTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-cad4.log"
if ! grep -q "^OK (" "$out/instrument-cad4.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-cad4.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL|cadkernel|jna" | tail -120 >> "$out/crash-cad4.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# CAD drawing: title block, export PDF and DXF.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.CadDrawingTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-cad5.log"
if ! grep -q "^OK (" "$out/instrument-cad5.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-cad5.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL|cadkernel|jna" | tail -120 >> "$out/crash-cad5.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# CAD: find tool, interference, body color and hide, history edits, STEP import, viewport.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.CadBodiesTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-cad6.log"
if ! grep -q "^OK (" "$out/instrument-cad6.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-cad6.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL|cadkernel|jna" | tail -120 >> "$out/crash-cad6.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# Sketch editor tools: shapes, constraint, dimension, construction, pattern.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.SketchToolsTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-sketch.log"
if ! grep -q "^OK (" "$out/instrument-sketch.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-sketch.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL|cadkernel|jna" | tail -120 >> "$out/crash-sketch.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# The 3D preview of a model too big for the printer.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.ModelPreviewTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-preview.log"
if ! grep -q "^OK (" "$out/instrument-preview.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-preview.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-preview.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# The camera's first picture taking long: why, and Try again.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.CameraSlowTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-camslow.log"
if ! grep -q "^OK (" "$out/instrument-camslow.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-camslow.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-camslow.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# Reports the demo can't make: a firmware update, an external spool.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.StatusExtrasTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-extras.log"
if ! grep -q "^OK (" "$out/instrument-extras.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-extras.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-extras.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# CAD on its own sketches: construction plane, split, revolve, loft, flat pattern.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.CadAdvancedTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-cad7.log"
if ! grep -q "^OK (" "$out/instrument-cad7.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-cad7.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL|cadkernel|jna" | tail -120 >> "$out/crash-cad7.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# Controls beyond the basics and every Settings page.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.ControlsSettingsTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-controls.log"
if ! grep -q "^OK (" "$out/instrument-controls.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-controls.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL" | tail -120 >> "$out/crash-controls.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# The CAD tab: sketch, extrude, fillet, parameters and a drawing sheet.
adb shell pm clear com.printdeck.android >/dev/null
sleep 2
adb shell am instrument -w -e class com.printdeck.android.CadTest \
  com.printdeck.android.test/androidx.test.runner.AndroidJUnitRunner | tee "$out/instrument-cad.log"
if ! grep -q "^OK (" "$out/instrument-cad.log"; then
  status=1
  adb logcat -d -b crash > "$out/crash-cad.log"
  adb logcat -d -t 400 | grep -iE "printdeck|AndroidRuntime|FATAL|cadkernel|jna" | tail -120 >> "$out/crash-cad.log"
fi
adb exec-out run-as com.printdeck.android tar c files/shots 2>/dev/null | tar x -C "$out" --strip-components=2 || true

# Inside screen open: 1224 pixels wide (Motorola's "Super HD (1224p)").
run main 1224x2992 480
# Folded: a small, nearly square window like the cover screen.
run cover 1080x1272 420
# The .apk people install is the minified release build, not the test build
# above: check that it starts on the demo printer and draws the Dashboard.
release=android/app/build/outputs/apk/release/app-release.apk
adb shell wm size 1224x2992
adb shell wm density 480
adb uninstall com.printdeck.android >/dev/null 2>&1 || true
adb install -r -g "$release"
adb shell am start -W -n com.printdeck.android/.MainActivity --ez demo true
sleep 25
if adb shell pidof com.printdeck.android >/dev/null; then
  echo "Release build is running."
else
  echo "Release build is not running: it crashed or closed."; status=1
  adb logcat -d -b crash | tail -60 | tee "$out/release-crash.log"
fi
adb exec-out screencap -p > "$out/android-main-dark-99-release-build.png"
adb shell wm size reset
adb shell wm density reset
ls -la "$out"
exit $status
