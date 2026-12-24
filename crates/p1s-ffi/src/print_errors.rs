//! Plain words for the printer's `print_error` codes, the ones a P1S shows
//! when a job stops or won't start. Rewritten from the messages on Bambu's
//! error-code page (wiki.bambulab.com/en/hms/error-code); codes for parts a
//! P1S doesn't have (lidar, door sensor) are left out. An unknown code gets
//! no text and the screen shows the code alone.

/// What happened and what to do, for a code such as `0500_4038`.
pub fn print_error_text(id: &str) -> Option<&'static str> {
    // AMS codes come per unit (0700-0703) and for the external spool (07FF):
    // the message is the same, so match on the last word.
    let ams = id.len() == 9 && id.starts_with("07");
    let tail = id.get(5..).unwrap_or("");
    if ams {
        return Some(match tail {
            "8001" => "The AMS couldn't cut the filament. Check the cutter on the toolhead moves freely, then retry on the printer.",
            "8002" => "The filament cutter is stuck. Pull the cutter handle out, then retry on the printer.",
            "8003" => "The filament couldn't be pulled out of the extruder. It may be clogged, or the filament may have snapped inside.",
            "8004" => "The AMS couldn't pull the filament back. A spool may be stuck, or the end of the filament caught in the tube.",
            "8005" => "The AMS couldn't feed the filament out. Cut the end flat and push it back in; if it keeps happening, check the tubes.",
            "8006" => "Filament couldn't be fed into the toolhead. Check for tangled filament or a stuck spool.",
            "8007" => "Filament wouldn't come out of the nozzle. The extruder may be clogged.",
            "8010" => "The AMS motor is straining. Check for tangled filament or a spool that won't turn.",
            "8011" => "The AMS slot ran out of filament. Load a new spool in the same slot, then retry on the printer.",
            "8012" => "The printer couldn't match the file's filaments to AMS slots. Retry on the printer, or choose slots by hand and send it again.",
            "8013" => "Purging the old filament timed out. Check for a stuck spool or a clogged extruder.",
            "4001" => "The AMS is turned off for this print, but AMS filament is still loaded. Unload it and load from the spool holder.",
            _ => return None,
        });
    }
    Some(match id {
        // Printing and motion (0300)
        "0300_4000" => "Printing stopped because homing the Z axis failed. Check nothing is under the nozzle or on the bed.",
        "0300_4001" => "The nozzle didn't cool down in time for homing. Let it cool and try again.",
        "0300_4002" => "Printing stopped because bed levelling failed. Clean the bed and the nozzle tip, then try again.",
        "0300_4005" => "The nozzle fan speed is wrong. Check the fan for filament caught in it.",
        "0300_4006" => "The nozzle is clogged.",
        "0300_4008" => "The AMS couldn't change filament.",
        "0300_4009" => "Homing the X and Y axes failed. Check nothing blocks the toolhead.",
        "0300_400A" => "The printer's vibration check failed. Restart the printer and try again.",
        "0300_400B" => "The printer had an internal communication error. Restart it and try again.",
        "0300_400D" => "Resuming after a power cut failed.",
        "0300_400E" => "The motor self-check failed. Restart the printer; if it keeps failing, contact Bambu Lab support.",
        "0300_8000" => "The print paused for no stated reason. Resume when ready.",
        "0300_8001" | "0300_8013" => "The print was paused on the printer.",
        "0300_8003" => "The printer thinks the print may have come loose (spaghetti). Check it before resuming.",
        "0300_8004" | "0300_8015" => "The filament ran out. Load new filament, then resume.",
        "0300_8005" => "The toolhead's front cover came off. Put it back and check the print.",
        "0300_8006" => "The printer couldn't find the build plate's marker. Check the plate is seated with all four corners lined up.",
        "0300_8007" => "A print was left unfinished by a power cut. Resume only if the part is still stuck to the plate.",
        "0300_8008" => "Printing stopped because of a nozzle temperature problem.",
        "0300_8009" => "Printing stopped because of a bed temperature problem.",
        "0300_800A" => "Purged filament is piling up in the chute at the back. Clear it.",
        "0300_800B" => "The filament cutter is stuck. Pull the cutter handle out.",
        "0300_800C" => "The motors skipped steps; the printer recovered. Resume and check the print for a shifted layer.",
        "0300_800D" => "A part may have fallen over, or the extruder isn't pushing filament. Check before resuming.",
        "0300_800E" | "0500_8013" => "The print file isn't there any more. Check the microSD card is still in.",
        "0300_8010" => "Printing stopped because the hotend fan speed is wrong. Check the fan.",
        "0300_8011" => "The build plate doesn't match the file. Use the plate the file was sliced for, or slice it again.",
        "0300_8014" | "0300_8016" => "The nozzle may be clogged or covered with filament. Cancel and clean it, or resume if it looks fine.",
        "0300_8017" => "There's something on the bed. Clear it, then resume.",
        "0300_8018" => "Printing stopped because of a chamber temperature problem.",
        "0300_8019" => "There's no build plate on the bed.",
        // System, storage and files (0500)
        "0500_4002" => "The printer can't use this file's name or folder. Send it again.",
        "0500_4003" => "The printer couldn't read the file. Send it again.",
        "0500_4004" => "The printer can't take a new job while it's printing.",
        "0500_4005" => "The printer is updating its firmware and won't take a job until that's done.",
        "0500_4006" => "There isn't enough space on the printer for this job.",
        "0500_4007" => "The printer needs a firmware update before it takes jobs.",
        "0500_4008" => "Starting the print failed. Switch the printer off and on, then send it again.",
        "0500_4009" => "The printer is saving its logs and won't take a job until that's done.",
        "0500_400A" => "The printer can't use this file name. Rename the file and send it again.",
        "0500_400B" => "Getting the file onto the printer failed. Check the Wi-Fi and send it again.",
        "0500_400C" => "There's no microSD card in the printer. Put one in and send the job again.",
        "0500_400D" => "The printer wants a self-test first. Run it from the printer's screen, then send the job again.",
        "0500_4014" => "Slicing for this job failed. Check the settings and send it again.",
        "0500_4015" => "The microSD card is full. Delete files on the SD card screen and send it again.",
        "0500_4016" => "The microSD card is write-protected. Use another card.",
        "0500_402D" => "The printer had a system error. Restart it.",
        "0500_402E" => "The printer can't read this microSD card's format. Format it as FAT32 or use another card.",
        "0500_402F" => "The microSD card is damaged. Format it on the printer or use another card.",
        "0500_4037" => "This file was sliced for another kind of printer. Slice it again for the P1S.",
        "0500_4038" => "This file was sliced for a different nozzle size from the one in the printer. Slice it again.",
        "0500_403A" => "It's too cold for the printer to run. Move it somewhere above 10 °C (50 °F).",
        "0500_8036" => "This file was sliced for a different printer model. The printer asks on its screen whether to carry on.",
        "0500_C010" => "The printer couldn't read or write the microSD card. Take it out and put it back, or use another card.",
        // Camera checks (0C00)
        "0C00_8001" | "0C00_C003" => "The printer spotted possible problems with the first layer. Check it before resuming.",
        "0C00_8002" | "0C00_C004" => "The printer spotted what looks like a failed print (spaghetti). Check it before resuming.",
        "0C00_8005" | "0C00_C006" => "Purged filament is piling up in the chute at the back. Clear it.",
        "0C00_8009" => "The printer couldn't find the build plate's marker.",
        "0C00_800A" => "The build plate doesn't match the file.",
        _ => return None,
    })
}

#[cfg(test)]
mod tests {
    use super::print_error_text;

    #[test]
    fn day_one_codes_have_words() {
        for id in [
            "0500_4038",
            "0500_400C",
            "0500_C010",
            "0700_8012",
            "0701_8011",
            "07FF_8006",
            "0300_8004",
            "0500_4005",
        ] {
            assert!(print_error_text(id).is_some(), "{id}");
        }
        assert!(print_error_text("0500_4038").unwrap().contains("nozzle"));
        assert_eq!(
            print_error_text("0700_8012"),
            print_error_text("0703_8012"),
            "same for every AMS unit"
        );
        assert_eq!(print_error_text("1234_5678"), None);
        assert_eq!(print_error_text(""), None);
    }

    #[test]
    fn every_message_is_a_sentence() {
        let ids = (0..=0xFFFFu32)
            .map(|n| format!("0300_{n:04X}"))
            .chain((0..=0xFFFFu32).map(|n| format!("0500_{n:04X}")));
        for id in ids.chain(["0700_8001", "0C00_8001"].iter().map(|s| s.to_string())) {
            if let Some(t) = print_error_text(&id) {
                assert!(
                    t.ends_with('.') && t.chars().next().unwrap().is_uppercase(),
                    "{id}: {t}"
                );
            }
        }
    }
}
