//! Saved models, favorites and the print queue, for Swift.

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};

use p1s_library::{ItemState, Library, NextStep, QueueEvent, QueueOptions};

use crate::{on_runtime, sanitize_file_name, CommandResult, P1sError, PrintRequest, PrinterSession, ProgressObserver};

impl From<p1s_library::Error> for P1sError {
    fn from(e: p1s_library::Error) -> Self {
        use p1s_library::Error as E;
        let message = e.to_string();
        match e {
            E::NotSliced(_) | E::ThreeMf(_) => Self::NotPrintable { message },
            _ => Self::Invalid { message },
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct PlateSummary {
    pub index: u32,
    pub print_minutes: Option<u32>,
    pub weight_grams: Option<f32>,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct SavedModel {
    pub id: String,
    pub name: String,
    pub favorite: bool,
    pub source_site: Option<String>,
    pub source_url: Option<String>,
    pub added_unix: u64,
    pub file_size: u64,
    pub plates: Vec<PlateSummary>,
    pub print_count: u32,
    pub last_printed_unix: Option<u64>,
    pub has_thumbnail: bool,
}

impl From<p1s_library::Model> for SavedModel {
    fn from(m: p1s_library::Model) -> Self {
        Self {
            id: m.id,
            name: m.name,
            favorite: m.favorite,
            source_site: m.source_site,
            source_url: m.source_url,
            added_unix: m.added_unix,
            file_size: m.file_size,
            plates: m
                .plates
                .into_iter()
                .map(|p| PlateSummary {
                    index: p.index,
                    print_minutes: p.print_minutes,
                    weight_grams: p.weight_grams,
                })
                .collect(),
            print_count: m.print_count,
            last_printed_unix: m.last_printed_unix,
            has_thumbnail: m.has_thumbnail,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum QueueState {
    Waiting,
    Printing,
    Done,
    Failed { reason: String },
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct QueueEntry {
    pub id: String,
    pub model_id: String,
    pub model_name: String,
    pub plate: u32,
    /// Copies still to print, including one in progress.
    pub copies: u32,
    pub print_minutes: Option<u32>,
    pub state: QueueState,
    /// The settings it prints with, as it was queued.
    pub request: PrintRequest,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum QueueNext {
    Empty,
    Printing {
        item_id: String,
    },
    /// The printer is busy with a job from elsewhere.
    PrinterBusy,
    PrinterUnknown,
    /// A print just ended: ask the person to clear the plate, then call
    /// `confirm_plate_clear`.
    ClearPlate {
        next_item_id: String,
    },
    Ready {
        item_id: String,
    },
}

/// What `print_now` did.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum PrintNowResult {
    /// Uploaded and started.
    Started { item_id: String, result: CommandResult },
    /// The last print may still be on the plate: ask the person to clear it,
    /// then call `confirm_plate_clear` and `start_next`.
    NeedsClearPlate { item_id: String },
    /// The printer is busy or not reporting yet: it's first in the queue and
    /// starts after the current print (once the plate is cleared).
    Queued {
        item_id: String,
        ahead: u32,
        reason: String,
    },
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum QueueNotice {
    Started {
        item_id: String,
        model_name: String,
    },
    Finished {
        item_id: String,
        model_name: String,
        copies_left: u32,
    },
    Failed {
        item_id: String,
        model_name: String,
        reason: String,
    },
}

/// The model library and print queue. Open one per app, at a folder in
/// Application Support.
#[derive(uniffi::Object)]
pub struct PrintLibrary {
    inner: Mutex<Library>,
    /// Set while a queue print uploads, so two taps can't send two prints.
    starting: AtomicBool,
}

impl PrintLibrary {
    fn lock(&self) -> MutexGuard<'_, Library> {
        self.inner.lock().unwrap_or_else(|e| e.into_inner())
    }
}

/// Clears `starting` however `start_next` ends, including a cancelled future.
struct StartGuard<'a>(&'a AtomicBool);

impl Drop for StartGuard<'_> {
    fn drop(&mut self) {
        self.0.store(false, Ordering::Release);
    }
}

fn options_from(r: &PrintRequest) -> QueueOptions {
    QueueOptions {
        use_ams: r.use_ams,
        trays: r.trays.clone(),
        timelapse: r.timelapse,
        bed_leveling: r.bed_leveling,
        flow_calibration: r.flow_calibration,
        vibration_calibration: r.vibration_calibration,
        layer_inspect: r.layer_inspect,
    }
}

fn request_from(plate: u32, o: &QueueOptions) -> PrintRequest {
    PrintRequest {
        plate,
        use_ams: o.use_ams,
        trays: o.trays.clone(),
        timelapse: o.timelapse,
        bed_leveling: o.bed_leveling,
        flow_calibration: o.flow_calibration,
        vibration_calibration: o.vibration_calibration,
        layer_inspect: o.layer_inspect,
    }
}

#[uniffi::export(async_runtime = "tokio")]
impl PrintLibrary {
    /// Open the library stored in `directory`, creating it if needed. A
    /// damaged index is set aside and the error says so; opening again
    /// starts fresh.
    #[uniffi::constructor]
    pub fn open(directory: String) -> Result<Arc<Self>, P1sError> {
        Ok(Arc::new(Self {
            inner: Mutex::new(Library::open(directory)?),
            starting: AtomicBool::new(false),
        }))
    }

    /// Save a sliced 3MF, e.g. one picked in Files or downloaded from a site.
    pub fn add_model(
        &self,
        bytes: Vec<u8>,
        name: String,
        source_site: Option<String>,
        source_url: Option<String>,
    ) -> Result<SavedModel, P1sError> {
        Ok(self.lock().add_model(&bytes, &name, source_site, source_url)?.into())
    }

    pub fn models(&self, favorites_only: bool, search: String) -> Vec<SavedModel> {
        self.lock()
            .models(favorites_only, &search)
            .into_iter()
            .map(Into::into)
            .collect()
    }

    pub fn model_bytes(&self, id: String) -> Result<Vec<u8>, P1sError> {
        Ok(self.lock().model_bytes(&id)?)
    }

    /// The shape of a saved model's plate, for the 3D preview. Read without
    /// holding the library, so the queue isn't held up by a big model.
    ///
    /// The prepared shape is kept on disk, so a second open reads two
    /// buffers instead of unzipping and parsing the 3MF again.
    pub fn shape(&self, id: String, plate: u32) -> Result<Option<crate::shape::ModelShape>, P1sError> {
        let cache = self.lock().shape_cache(&id, plate);
        if let Some((path, len, modified)) = &cache {
            if let Some(shape) = crate::shape_cache::load(path, *len, *modified) {
                return Ok(Some(shape));
            }
        }
        let bytes = self.lock().model_bytes(&id)?;
        let shape = crate::shape::read("model.gcode.3mf", &bytes, plate)?;
        if let (Some((path, len, modified)), Some(s)) = (&cache, &shape) {
            crate::shape_cache::save(path, s, *len, *modified);
        }
        Ok(shape)
    }

    /// The print path of a saved model's plate, for the layer-by-layer
    /// view. `None` when the model isn't sliced.
    pub fn print_path(&self, id: String, plate: u32) -> Result<Option<crate::print_path::PrintPath>, P1sError> {
        let bytes = self.lock().model_bytes(&id)?;
        crate::print_path::read("model.gcode.3mf", &bytes, plate)
    }

    /// Whether a saved model's plate has a print path to show.
    pub fn has_print_path(&self, id: String, plate: u32) -> bool {
        match self.lock().model_bytes(&id) {
            Ok(bytes) => toolpath::has_print_path("model.gcode.3mf", &bytes, plate),
            Err(_) => false,
        }
    }

    pub fn thumbnail(&self, id: String) -> Option<Vec<u8>> {
        self.lock().thumbnail(&id)
    }

    pub fn set_favorite(&self, id: String, favorite: bool) -> Result<(), P1sError> {
        Ok(self.lock().set_favorite(&id, favorite)?)
    }

    pub fn rename_model(&self, id: String, name: String) -> Result<(), P1sError> {
        Ok(self.lock().rename_model(&id, &name)?)
    }

    pub fn remove_model(&self, id: String) -> Result<(), P1sError> {
        Ok(self.lock().remove_model(&id)?)
    }

    /// Add a print to the end of the queue. Empty `trays` in the request means
    /// "match trays when it starts".
    pub fn enqueue(&self, model_id: String, request: PrintRequest, copies: u32) -> Result<QueueEntry, P1sError> {
        let mut lib = self.lock();
        let item = lib.enqueue(&model_id, request.plate, copies, options_from(&request))?;
        Ok(entry(&lib, item))
    }

    pub fn queue(&self) -> Vec<QueueEntry> {
        let lib = self.lock();
        lib.queue().into_iter().map(|q| entry(&lib, q)).collect()
    }

    /// Remove a queue item. `restore_items` puts it back, settings and all,
    /// until the app quits.
    pub fn remove_item(&self, id: String) -> Result<(), P1sError> {
        Ok(self.lock().remove_item(&id)?)
    }

    /// Put removed queue items back where they were. Returns how many came
    /// back; items whose model has since been deleted can't.
    pub fn restore_items(&self, ids: Vec<String>) -> Result<u32, P1sError> {
        let n = self.lock().restore_items(&ids)?;
        Ok(u32::try_from(n).unwrap_or(u32::MAX))
    }

    pub fn move_item(&self, id: String, to_index: u32) -> Result<(), P1sError> {
        Ok(self
            .lock()
            .move_item(&id, usize::try_from(to_index).unwrap_or(usize::MAX))?)
    }

    pub fn retry_item(&self, id: String) -> Result<(), P1sError> {
        Ok(self.lock().retry_item(&id)?)
    }

    /// Remove finished and failed items. Returns their ids, for
    /// `restore_items`.
    pub fn clear_finished(&self) -> Result<Vec<String>, P1sError> {
        Ok(self.lock().clear_finished()?)
    }

    pub fn confirm_plate_clear(&self) -> Result<(), P1sError> {
        Ok(self.lock().confirm_plate_clear()?)
    }

    /// What the queue can do now with this printer.
    pub fn next(&self, session: Arc<PrinterSession>) -> QueueNext {
        let status = session.printer.current_status();
        match self.lock().next_step(&status) {
            NextStep::Empty => QueueNext::Empty,
            NextStep::Printing { item_id } => QueueNext::Printing { item_id },
            NextStep::PrinterBusy => QueueNext::PrinterBusy,
            NextStep::PrinterUnknown => QueueNext::PrinterUnknown,
            NextStep::ClearPlate { next_item_id } => QueueNext::ClearPlate { next_item_id },
            NextStep::Ready { item_id } => QueueNext::Ready { item_id },
        }
    }

    /// Update the queue from the printer's latest status. Call on every status
    /// change; returns what happened, for notifications.
    pub fn observe(&self, session: Arc<PrinterSession>) -> Result<Vec<QueueNotice>, P1sError> {
        let status = session.printer.current_status();
        let mut lib = self.lock();
        let events = lib.observe(&status)?;
        let name_of = |lib: &Library, item_id: &str| {
            lib.queue()
                .into_iter()
                .find(|q| q.id == item_id)
                .and_then(|q| lib.model(&q.model_id).ok().map(|m| m.name.clone()))
                .unwrap_or_default()
        };
        Ok(events
            .into_iter()
            .map(|e| match e {
                QueueEvent::Started { item_id } => QueueNotice::Started {
                    model_name: name_of(&lib, &item_id),
                    item_id,
                },
                QueueEvent::Finished { item_id, copies_left } => QueueNotice::Finished {
                    model_name: name_of(&lib, &item_id),
                    item_id,
                    copies_left,
                },
                QueueEvent::Failed { item_id, reason } => QueueNotice::Failed {
                    model_name: name_of(&lib, &item_id),
                    item_id,
                    reason,
                },
            })
            .collect())
    }

    /// "Print this now": put the model at the front of the queue and start it
    /// if the printer is free and the plate is confirmed clear. Never skips
    /// the clear-plate check.
    pub async fn print_now(
        &self,
        model_id: String,
        request: PrintRequest,
        session: Arc<PrinterSession>,
        progress: Option<Arc<dyn ProgressObserver>>,
    ) -> Result<PrintNowResult, P1sError> {
        let (item_id, step) = {
            let mut lib = self.lock();
            let item = lib.enqueue_next(&model_id, request.plate, 1, options_from(&request))?;
            let status = session.printer.current_status();
            (item.id, lib.next_step(&status))
        };
        let ahead = |lib: &Library| {
            let running = lib
                .queue()
                .iter()
                .any(|q| matches!(q.state, ItemState::Printing { .. }));
            lib.waiting_position(&item_id).unwrap_or(0) as u32 + u32::from(running)
        };
        match step {
            NextStep::Ready { item_id: next } if next == item_id => {
                let result = self.start_next(session, progress).await?;
                Ok(PrintNowResult::Started { item_id, result })
            }
            NextStep::ClearPlate { .. } => Ok(PrintNowResult::NeedsClearPlate { item_id }),
            NextStep::Printing { .. } | NextStep::PrinterBusy => Ok(PrintNowResult::Queued {
                ahead: ahead(&self.lock()),
                item_id,
                reason: "the printer is busy; it starts after the current print".into(),
            }),
            NextStep::Ready { .. } => Ok(PrintNowResult::Queued {
                ahead: ahead(&self.lock()),
                item_id,
                reason: "another queued print is ready to start first".into(),
            }),
            // Can't happen right after adding an item; answer sensibly anyway.
            NextStep::PrinterUnknown | NextStep::Empty => Ok(PrintNowResult::Queued {
                ahead: ahead(&self.lock()),
                item_id,
                reason: "the printer isn't reporting yet; it's first in the queue".into(),
            }),
        }
    }

    /// Upload and start the next item, if the queue is ready. The person must
    /// have confirmed a clear plate after the last print.
    pub async fn start_next(
        &self,
        session: Arc<PrinterSession>,
        progress: Option<Arc<dyn ProgressObserver>>,
    ) -> Result<CommandResult, P1sError> {
        if self.starting.swap(true, Ordering::AcqRel) {
            return Err(P1sError::Busy {
                message: "a print is already being sent to the printer".into(),
            });
        }
        let _guard = StartGuard(&self.starting);
        let (item, bytes, name) = {
            let lib = self.lock();
            let status = session.printer.current_status();
            let Some(item) = lib.next_ready(&status) else {
                return Err(P1sError::Busy {
                    message: match lib.next_step(&status) {
                        NextStep::ClearPlate { .. } => "confirm the build plate is clear first".into(),
                        NextStep::Empty => "the queue is empty".into(),
                        _ => "the printer isn't ready for the next print".into(),
                    },
                });
            };
            let model = lib.model(&item.model_id)?;
            (item.clone(), lib.model_bytes(&item.model_id)?, model.name.clone())
        };
        let sd_name = sanitize_file_name(&name);
        let request = request_from(item.plate, &item.options);
        let printer = session.printer.clone();
        let options = request.to_options(&sd_name);
        let upload_name = sd_name.clone();
        let result = on_runtime(async move {
            printer
                .upload_and_print(&bytes, &upload_name, options, |sent, total| {
                    if let Some(p) = &progress {
                        p.on_progress(sent, total);
                    }
                })
                .await
        })
        .await;
        let mut lib = self.lock();
        match result {
            Ok(outcome) => {
                // The print is running whatever the queue says now. If the
                // item was removed during the upload there is nothing to
                // mark; a failed save must not turn a started print into an
                // error either.
                let _ = lib.mark_started(&item.id, &sd_name);
                Ok(outcome.into())
            }
            Err(e) => {
                let err: P1sError = e.into();
                // A refusal from the printer or a network failure part way
                // may have left something on the printer, so the item is
                // marked failed and isn't sent again blindly. Errors found
                // before anything was sent (not printable, busy) leave it
                // waiting. The item may have been removed during the upload;
                // then there's nothing to mark, and the person still sees
                // the real error rather than "no such item".
                if matches!(err, P1sError::Refused { .. } | P1sError::Network { .. }) {
                    let _ = lib.mark_start_failed(&item.id, &err.to_string());
                }
                Err(err)
            }
        }
    }
}

fn entry(lib: &Library, q: p1s_library::QueueItem) -> QueueEntry {
    let model = lib.model(&q.model_id).ok();
    QueueEntry {
        model_name: model.map(|m| m.name.clone()).unwrap_or_default(),
        print_minutes: model
            .and_then(|m| m.plates.iter().find(|p| p.index == q.plate))
            .and_then(|p| p.print_minutes),
        id: q.id,
        model_id: q.model_id,
        request: request_from(q.plate, &q.options),
        plate: q.plate,
        copies: q.copies,
        state: match q.state {
            ItemState::Waiting => QueueState::Waiting,
            ItemState::Printing { .. } => QueueState::Printing,
            ItemState::Done { .. } => QueueState::Done,
            ItemState::Failed { reason } => QueueState::Failed { reason },
        },
    }
}
