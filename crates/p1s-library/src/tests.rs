use super::*;
use bambu_proto::PrintError;

fn sliced(plates: &[u32], with_thumb: bool) -> Vec<u8> {
    let mut info = String::from("<config>");
    for n in plates {
        info.push_str(&format!(
            r##"<plate><metadata key="index" value="{n}"/><metadata key="prediction" value="3600"/>
            <metadata key="weight" value="12.5"/>
            <filament id="1" type="PLA" color="#00AE42" used_g="12.5"/></plate>"##
        ));
    }
    info.push_str("</config>");
    let mut buf = std::io::Cursor::new(Vec::new());
    {
        let mut z = zip::ZipWriter::new(&mut buf);
        let o = zip::write::SimpleFileOptions::default();
        z.start_file("Metadata/slice_info.config", o).unwrap();
        z.write_all(info.as_bytes()).unwrap();
        for n in plates {
            z.start_file(format!("Metadata/plate_{n}.gcode"), o).unwrap();
            z.write_all(b"G28\n").unwrap();
            if with_thumb {
                z.start_file(format!("Metadata/plate_{n}.png"), o).unwrap();
                z.write_all(b"\x89PNG fake").unwrap();
            }
        }
        z.finish().unwrap();
    }
    buf.into_inner()
}

fn status(state: &str, job: &str, percent: u8) -> PrinterStatus {
    PrinterStatus {
        state: Some(GcodeState::parse(state)),
        gcode_file: Some(job.to_string()),
        percent: Some(percent),
        ..Default::default()
    }
}

#[test]
fn models_persist_with_favorites_and_search() {
    let dir = tempfile::tempdir().unwrap();
    let mut lib = Library::open(dir.path()).unwrap();
    let a = lib
        .add_model(&sliced(&[1], true), "Benchy.gcode.3mf", Some("MakerWorld".into()), None)
        .unwrap();
    let b = lib
        .add_model(&sliced(&[1, 2], false), "Cable clip", None, None)
        .unwrap();
    assert_eq!(a.name, "Benchy");
    assert!(a.has_thumbnail && !b.has_thumbnail);
    assert_eq!(a.plates[0].print_minutes, Some(60));
    assert_eq!(b.plates.len(), 2);
    lib.set_favorite(&b.id, true).unwrap();

    let lib = Library::open(dir.path()).unwrap();
    assert_eq!(lib.models(false, "").len(), 2);
    assert_eq!(lib.models(false, "")[0].id, b.id, "newest first");
    assert_eq!(lib.models(true, "").len(), 1);
    assert_eq!(lib.models(false, "makerworld")[0].id, a.id);
    assert_eq!(lib.model_bytes(&a.id).unwrap(), sliced(&[1], true));
    assert!(lib.thumbnail(&a.id).is_some());
}

#[test]
fn unsliced_files_are_refused() {
    let dir = tempfile::tempdir().unwrap();
    let mut lib = Library::open(dir.path()).unwrap();
    assert!(matches!(
        lib.add_model(&sliced(&[], false), "x", None, None),
        Err(Error::NotSliced(_))
    ));
    assert!(lib.add_model(b"nope", "x", None, None).is_err());
    assert!(lib.models(false, "").is_empty());
}

#[test]
fn queue_runs_in_order_and_waits_for_a_clear_plate() {
    let dir = tempfile::tempdir().unwrap();
    let mut lib = Library::open(dir.path()).unwrap();
    let m = lib.add_model(&sliced(&[1, 2], false), "Part", None, None).unwrap();
    let first = lib.enqueue(&m.id, 1, 2, QueueOptions::default()).unwrap();
    let second = lib.enqueue(&m.id, 2, 1, QueueOptions::default()).unwrap();
    assert!(
        lib.enqueue(&m.id, 3, 1, QueueOptions::default()).is_err(),
        "plate 3 isn't sliced"
    );

    // A finished job from before is still on the plate's status.
    let idle = status("FINISH", "old.3mf", 100);
    assert_eq!(lib.next_step(&PrinterStatus::default()), NextStep::PrinterUnknown);
    assert_eq!(
        lib.next_step(&idle),
        NextStep::Ready {
            item_id: first.id.clone()
        }
    );

    lib.mark_started(&first.id, "Part.3mf").unwrap();
    // The old FINISH must not count as this job finishing.
    assert!(lib.observe(&idle).unwrap().is_empty());
    assert_eq!(
        lib.next_step(&idle),
        NextStep::Printing {
            item_id: first.id.clone()
        }
    );
    assert_eq!(
        lib.observe(&status("RUNNING", "Part.3mf", 10)).unwrap(),
        vec![QueueEvent::Started {
            item_id: first.id.clone()
        }]
    );
    let ev = lib.observe(&status("FINISH", "Part.3mf", 100)).unwrap();
    assert_eq!(
        ev,
        vec![QueueEvent::Finished {
            item_id: first.id.clone(),
            copies_left: 1
        }]
    );

    // Second copy of the first item is next, but only after the plate is cleared.
    let done = status("FINISH", "Part.3mf", 100);
    assert_eq!(
        lib.next_step(&done),
        NextStep::ClearPlate {
            next_item_id: first.id.clone()
        }
    );
    assert!(lib.next_ready(&done).is_none());
    lib.confirm_plate_clear().unwrap();
    assert_eq!(lib.next_ready(&done).unwrap().id, first.id);

    lib.mark_started(&first.id, "Part.3mf").unwrap();
    lib.observe(&status("PREPARE", "Part.3mf", 0)).unwrap();
    lib.observe(&status("FINISH", "Part.3mf", 100)).unwrap();
    lib.confirm_plate_clear().unwrap();
    assert_eq!(
        lib.next_step(&done),
        NextStep::Ready {
            item_id: second.id.clone()
        }
    );
    assert!(matches!(lib.queue()[0].state, ItemState::Done { .. }));
    assert_eq!(lib.model(&m.id).unwrap().print_count, 2);

    // Busy printer, nothing starts.
    assert_eq!(lib.next_step(&status("RUNNING", "other.3mf", 5)), NextStep::PrinterBusy);
}

#[test]
fn stopped_and_failed_prints_are_reported_and_can_be_retried() {
    let dir = tempfile::tempdir().unwrap();
    let mut lib = Library::open(dir.path()).unwrap();
    let m = lib.add_model(&sliced(&[1], false), "Part", None, None).unwrap();
    let item = lib.enqueue(&m.id, 1, 1, QueueOptions::default()).unwrap();
    lib.mark_started(&item.id, "Part.3mf").unwrap();
    lib.observe(&status("RUNNING", "Part.3mf", 30)).unwrap();
    let mut stopped = status("IDLE", "Part.3mf", 30);
    stopped.print_error = Some(PrintError(0x0300_400C));
    let ev = lib.observe(&stopped).unwrap();
    assert_eq!(
        ev,
        vec![QueueEvent::Failed {
            item_id: item.id.clone(),
            reason: "stopped".into()
        }]
    );
    assert!(lib.plate_needs_clearing());
    assert_eq!(lib.next_step(&stopped), NextStep::Empty);

    lib.retry_item(&item.id).unwrap();
    assert_eq!(
        lib.next_step(&stopped),
        NextStep::ClearPlate {
            next_item_id: item.id.clone()
        }
    );
    lib.clear_finished().unwrap();
    assert_eq!(lib.queue().len(), 1, "the retried item stays");
}

#[test]
fn a_foreign_print_finishing_also_needs_a_clear_plate() {
    let dir = tempfile::tempdir().unwrap();
    let mut lib = Library::open(dir.path()).unwrap();
    let m = lib.add_model(&sliced(&[1], false), "Part", None, None).unwrap();
    let item = lib.enqueue(&m.id, 1, 1, QueueOptions::default()).unwrap();
    lib.observe(&status("RUNNING", "from_studio.3mf", 50)).unwrap();
    lib.observe(&status("FINISH", "from_studio.3mf", 100)).unwrap();
    assert_eq!(
        lib.next_step(&status("FINISH", "from_studio.3mf", 100)),
        NextStep::ClearPlate { next_item_id: item.id }
    );
}

#[test]
fn reorder_remove_and_delete_model() {
    let dir = tempfile::tempdir().unwrap();
    let mut lib = Library::open(dir.path()).unwrap();
    let m = lib.add_model(&sliced(&[1], false), "A", None, None).unwrap();
    let n = lib.add_model(&sliced(&[1], false), "B", None, None).unwrap();
    let a = lib.enqueue(&m.id, 1, 1, QueueOptions::default()).unwrap();
    let b = lib.enqueue(&n.id, 1, 1, QueueOptions::default()).unwrap();
    lib.move_item(&b.id, 0).unwrap();
    assert_eq!(lib.queue()[0].id, b.id);
    lib.remove_item(&a.id).unwrap();
    assert!(lib.remove_item(&a.id).is_err());

    lib.mark_started(&b.id, "B.3mf").unwrap();
    assert!(lib.remove_model(&n.id).is_err(), "printing");
    lib.remove_model(&m.id).unwrap();
    assert!(lib.model(&m.id).is_err());
    assert!(!dir.path().join("models").join(format!("{}.3mf", m.id)).exists());
}

#[test]
fn damaged_library_file_is_kept_aside() {
    let dir = tempfile::tempdir().unwrap();
    fs::write(state_file(dir.path()), b"{ not json").unwrap();
    assert!(matches!(Library::open(dir.path()), Err(Error::Corrupt(_))));
    // The damaged copy is kept and a fresh library opens.
    let kept = fs::read_dir(dir.path())
        .unwrap()
        .filter_map(std::result::Result::ok)
        .any(|e| e.file_name().to_string_lossy().starts_with("library.damaged-"));
    assert!(kept);
    assert!(Library::open(dir.path()).unwrap().models(false, "").is_empty());
}

#[test]
fn print_now_goes_ahead_of_waiting_items_but_not_the_running_one() {
    let dir = tempfile::tempdir().unwrap();
    let mut lib = Library::open(dir.path()).unwrap();
    let m = lib.add_model(&sliced(&[1], false), "a", None, None).unwrap();
    let running = lib.enqueue(&m.id, 1, 1, QueueOptions::default()).unwrap();
    let waiting = lib.enqueue(&m.id, 1, 1, QueueOptions::default()).unwrap();
    lib.mark_started(&running.id, "a.3mf").unwrap();
    let now = lib.enqueue_next(&m.id, 1, 1, QueueOptions::default()).unwrap();
    let order: Vec<_> = lib.queue().into_iter().map(|q| q.id).collect();
    assert_eq!(order, [running.id.clone(), now.id.clone(), waiting.id.clone()]);
    assert_eq!(lib.waiting_position(&now.id), Some(0));
    assert_eq!(lib.waiting_position(&waiting.id), Some(1));
    assert_eq!(lib.waiting_position(&running.id), None);

    // With nothing waiting it just goes last.
    let dir = tempfile::tempdir().unwrap();
    let mut lib = Library::open(dir.path()).unwrap();
    let m = lib.add_model(&sliced(&[1], false), "a", None, None).unwrap();
    let only = lib.enqueue_next(&m.id, 1, 1, QueueOptions::default()).unwrap();
    assert_eq!(lib.queue()[0].id, only.id);
}

// ---- Round 13: undo for queue removals, and the bug sweep.

#[test]
fn removed_items_come_back_where_they_were_with_their_settings() {
    let dir = tempfile::tempdir().unwrap();
    let mut lib = Library::open(dir.path()).unwrap();
    let m = lib.add_model(&sliced(&[1, 2], false), "A", None, None).unwrap();
    let a = lib.enqueue(&m.id, 1, 1, QueueOptions::default()).unwrap();
    let opts = QueueOptions {
        timelapse: true,
        ..QueueOptions::default()
    };
    let b = lib.enqueue(&m.id, 2, 3, opts.clone()).unwrap();
    let c = lib.enqueue(&m.id, 1, 1, QueueOptions::default()).unwrap();

    lib.remove_item(&b.id).unwrap();
    assert_eq!(lib.queue().len(), 2);
    assert_eq!(lib.restore_items(std::slice::from_ref(&b.id)).unwrap(), 1);
    let q = lib.queue();
    assert_eq!(
        q.iter().map(|i| i.id.as_str()).collect::<Vec<_>>(),
        [&a.id, &b.id, &c.id]
    );
    assert_eq!((q[1].plate, q[1].copies, &q[1].options), (2, 3, &opts));
    // It's saved, not only in memory.
    let reopened = Library::open(dir.path()).unwrap();
    assert_eq!(reopened.queue()[1].id, b.id);
    // A second restore of the same item finds nothing.
    assert!(matches!(
        lib.restore_items(std::slice::from_ref(&b.id)),
        Err(Error::NoItem(_))
    ));

    // Removing two and restoring both keeps the original order.
    lib.remove_item(&a.id).unwrap();
    lib.remove_item(&c.id).unwrap();
    assert_eq!(lib.restore_items(&[c.id.clone(), a.id.clone()]).unwrap(), 2);
    let order: Vec<_> = lib.queue().into_iter().map(|q| q.id).collect();
    assert_eq!(order, [a.id.clone(), b.id.clone(), c.id.clone()]);
}

#[test]
fn restore_skips_items_whose_model_was_deleted() {
    let dir = tempfile::tempdir().unwrap();
    let mut lib = Library::open(dir.path()).unwrap();
    let m = lib.add_model(&sliced(&[1], false), "A", None, None).unwrap();
    let a = lib.enqueue(&m.id, 1, 1, QueueOptions::default()).unwrap();
    lib.remove_item(&a.id).unwrap();
    lib.remove_model(&m.id).unwrap();
    assert!(
        lib.restore_items(std::slice::from_ref(&a.id)).is_err(),
        "dropped from the trash with its model"
    );
    assert!(lib.queue().is_empty());
}

#[test]
fn clear_finished_returns_ids_that_can_be_restored() {
    let dir = tempfile::tempdir().unwrap();
    let mut lib = Library::open(dir.path()).unwrap();
    let m = lib.add_model(&sliced(&[1], false), "A", None, None).unwrap();
    let done = lib.enqueue(&m.id, 1, 1, QueueOptions::default()).unwrap();
    let waiting = lib.enqueue(&m.id, 1, 1, QueueOptions::default()).unwrap();
    let failed = lib.enqueue(&m.id, 1, 1, QueueOptions::default()).unwrap();
    lib.state.queue[0].state = ItemState::Done { finished_unix: 1 };
    lib.state.queue[2].state = ItemState::Failed { reason: "x".into() };
    let ids = lib.clear_finished().unwrap();
    assert_eq!(ids, [done.id.clone(), failed.id.clone()]);
    assert_eq!(lib.queue().len(), 1);
    assert!(lib.clear_finished().unwrap().is_empty());
    assert_eq!(lib.restore_items(&ids).unwrap(), 2);
    let order: Vec<_> = lib.queue().into_iter().map(|q| q.id).collect();
    assert_eq!(order, [done.id, waiting.id, failed.id]);
}

#[test]
fn a_running_print_restored_after_another_started_comes_back_failed() {
    let dir = tempfile::tempdir().unwrap();
    let mut lib = Library::open(dir.path()).unwrap();
    let m = lib.add_model(&sliced(&[1], false), "A", None, None).unwrap();
    let a = lib.enqueue(&m.id, 1, 1, QueueOptions::default()).unwrap();
    let b = lib.enqueue(&m.id, 1, 1, QueueOptions::default()).unwrap();
    lib.mark_started(&a.id, "a.3mf").unwrap();
    lib.remove_item(&a.id).unwrap();
    lib.mark_started(&b.id, "b.3mf").unwrap();
    lib.restore_items(std::slice::from_ref(&a.id)).unwrap();
    let q = lib.queue();
    let back = q.iter().find(|i| i.id == a.id).unwrap();
    assert!(matches!(back.state, ItemState::Failed { .. }), "{:?}", back.state);
    // Only one print is tracked as running.
    assert_eq!(
        q.iter()
            .filter(|i| matches!(i.state, ItemState::Printing { .. }))
            .count(),
        1
    );
}

#[test]
fn a_print_the_printer_never_starts_fails_after_the_timeout() {
    let dir = tempfile::tempdir().unwrap();
    let mut lib = Library::open(dir.path()).unwrap();
    let m = lib.add_model(&sliced(&[1], false), "A", None, None).unwrap();
    let a = lib.enqueue(&m.id, 1, 1, QueueOptions::default()).unwrap();
    lib.mark_started(&a.id, "a.3mf").unwrap();
    // Idle, a minute later: still waiting for the printer to take it.
    assert!(lib.observe(&status("IDLE", "", 0)).unwrap().is_empty());
    // Sixteen minutes later: given up on, instead of blocking the queue for ever.
    if let ItemState::Printing { started_unix, .. } = &mut lib.state.queue[0].state {
        *started_unix -= 16 * 60;
    }
    let events = lib.observe(&status("IDLE", "", 0)).unwrap();
    assert!(matches!(events.as_slice(), [QueueEvent::Failed { .. }]), "{events:?}");
    assert!(matches!(lib.queue()[0].state, ItemState::Failed { .. }));
}

#[test]
fn names_lose_extensions_in_any_case() {
    assert_eq!(clean_name("Benchy.GCODE.3MF"), "Benchy");
    assert_eq!(clean_name("Clip.3Mf"), "Clip");
    assert_eq!(clean_name("Würfel.3mf"), "Würfel");
    assert_eq!(clean_name("3mf"), "3mf");
}

#[test]
fn thumbnails_are_only_read_for_ids_in_the_library() {
    let dir = tempfile::tempdir().unwrap();
    let lib = Library::open(dir.path()).unwrap();
    fs::write(dir.path().join("secret.png"), b"x").unwrap();
    assert!(lib.thumbnail("../secret").is_none());
    assert!(lib.thumbnail("../../etc/passwd").is_none());
}

#[test]
fn a_failed_save_leaves_memory_as_it_was() {
    let dir = tempfile::tempdir().unwrap();
    let mut lib = Library::open(dir.path()).unwrap();
    let m = lib.add_model(&sliced(&[1], false), "A", None, None).unwrap();
    let a = lib.enqueue(&m.id, 1, 1, QueueOptions::default()).unwrap();
    // A non-empty directory where the state file goes: the rename fails.
    let state = state_file(dir.path());
    fs::remove_file(&state).unwrap();
    fs::create_dir(&state).unwrap();
    fs::write(state.join("block"), b"x").unwrap();
    assert!(lib.remove_item(&a.id).is_err());
    assert_eq!(lib.queue().len(), 1, "the item is still there, as on disk");
    assert!(lib.set_favorite(&m.id, true).is_err());
    assert!(!lib.model(&m.id).unwrap().favorite);
    assert!(
        lib.restore_items(std::slice::from_ref(&a.id)).is_err(),
        "nothing was thrown away"
    );
}

#[test]
fn a_confirmed_clear_plate_stays_confirmed_while_the_printer_still_shows_finish() {
    // A P1S stays in FINISH until the next job, and the app calls observe on
    // every report: the same finished job must not ask for a clear plate
    // again right after the person confirmed it.
    let dir = tempfile::tempdir().unwrap();
    let mut lib = Library::open(dir.path()).unwrap();
    let m = lib.add_model(&sliced(&[1], false), "Part", None, None).unwrap();
    let item = lib.enqueue(&m.id, 1, 1, QueueOptions::default()).unwrap();
    let finished = status("FINISH", "from_studio.3mf", 100);
    lib.observe(&finished).unwrap();
    assert!(lib.plate_needs_clearing());
    lib.confirm_plate_clear().unwrap();
    for _ in 0..3 {
        lib.observe(&finished).unwrap();
    }
    assert!(!lib.plate_needs_clearing(), "not asked again for the same job");
    assert_eq!(lib.next_step(&finished), NextStep::Ready { item_id: item.id });
}

#[test]
fn our_own_finished_print_does_not_ask_twice_either() {
    let dir = tempfile::tempdir().unwrap();
    let mut lib = Library::open(dir.path()).unwrap();
    let m = lib.add_model(&sliced(&[1], false), "Part", None, None).unwrap();
    let item = lib.enqueue(&m.id, 1, 2, QueueOptions::default()).unwrap();
    lib.mark_started(&item.id, "Part.3mf").unwrap();
    lib.observe(&status("RUNNING", "Part.3mf", 10)).unwrap();
    let done = status("FINISH", "Part.3mf", 100);
    lib.observe(&done).unwrap();
    lib.confirm_plate_clear().unwrap();
    lib.observe(&done).unwrap();
    assert_eq!(lib.next_step(&done), NextStep::Ready { item_id: item.id });
}

#[test]
fn the_same_file_printed_again_elsewhere_asks_again() {
    let dir = tempfile::tempdir().unwrap();
    let mut lib = Library::open(dir.path()).unwrap();
    let m = lib.add_model(&sliced(&[1], false), "Part", None, None).unwrap();
    lib.enqueue(&m.id, 1, 1, QueueOptions::default()).unwrap();
    lib.observe(&status("FINISH", "bracket.3mf", 100)).unwrap();
    lib.confirm_plate_clear().unwrap();
    // Someone prints the same file again from Bambu Studio.
    lib.observe(&status("RUNNING", "bracket.3mf", 20)).unwrap();
    lib.observe(&status("FINISH", "bracket.3mf", 100)).unwrap();
    assert!(lib.plate_needs_clearing(), "a new part is on the plate");
}

#[test]
fn a_similar_file_name_is_not_mistaken_for_our_job() {
    let mut s = status("RUNNING", "cube_v2.gcode.3mf", 10);
    assert!(!job_matches(&s, "cube.gcode.3mf"), "cube_v2 isn't cube");
    assert!(job_matches(&s, "cube_v2.3mf"));
    s.gcode_file = Some("/sdcard/Cube.gcode.3mf".into());
    assert!(job_matches(&s, "cube.3mf"), "path and case don't matter");
    s.gcode_file = None;
    s.job_name = Some("cube".into());
    assert!(job_matches(&s, "cube.gcode.3mf"), "job name alone");
    assert!(!job_matches(&s, ".3mf"), "an empty stem matches nothing");
}
