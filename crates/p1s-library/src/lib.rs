//! Saved models, favorites and the print queue.
//!
//! Everything lives in one directory on the device:
//!
//! ```text
//! library.json        models and queue
//! models/<id>.3mf     the saved files
//! thumbs/<id>.png     preview of the first sliced plate
//! ```
//!
//! The queue never starts a print by itself. A P1S can't tell whether the
//! build plate is clear, so after every finished print the person confirms
//! that it is before the next item starts ([`Library::next_ready`]).

use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use bambu_proto::{GcodeState, PrinterStatus};
use serde::{Deserialize, Serialize};
use threemf::Project;

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("library storage: {0}")]
    Io(#[from] std::io::Error),
    #[error("library file is damaged: {0}")]
    Corrupt(#[from] serde_json::Error),
    #[error("not a sliced 3MF: {0}")]
    NotSliced(String),
    #[error("3MF: {0}")]
    ThreeMf(#[from] threemf::Error),
    #[error("no saved model with id {0}")]
    NoModel(String),
    #[error("no queue item with id {0}")]
    NoItem(String),
    #[error("{0}")]
    Invalid(String),
}

pub type Result<T> = std::result::Result<T, Error>;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PlateSummary {
    pub index: u32,
    pub print_minutes: Option<u32>,
    pub weight_grams: Option<f32>,
    /// `MATERIAL #RRGGBB` per filament the plate uses.
    pub filaments: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Model {
    pub id: String,
    pub name: String,
    pub added_unix: u64,
    pub favorite: bool,
    /// Where it came from, e.g. "MakerWorld", and the page it was downloaded from.
    pub source_site: Option<String>,
    pub source_url: Option<String>,
    pub file_size: u64,
    /// Sliced plates, in order.
    pub plates: Vec<PlateSummary>,
    pub print_count: u32,
    pub last_printed_unix: Option<u64>,
    pub has_thumbnail: bool,
}

/// Print settings stored with a queue item.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct QueueOptions {
    pub use_ams: bool,
    /// Explicit tray per filament, or empty to match when the item starts.
    pub trays: Vec<i32>,
    pub timelapse: bool,
    pub bed_leveling: bool,
    pub flow_calibration: bool,
    pub vibration_calibration: bool,
    pub layer_inspect: bool,
}

impl Default for QueueOptions {
    fn default() -> Self {
        Self {
            use_ams: true,
            trays: Vec::new(),
            timelapse: false,
            bed_leveling: true,
            flow_calibration: true,
            vibration_calibration: true,
            layer_inspect: true,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum ItemState {
    Waiting,
    /// Sent to the printer as `sd_name`. `seen_active` turns true once the
    /// printer reports the job running, so a stale "finished" from the
    /// previous job isn't mistaken for this one.
    Printing {
        sd_name: String,
        started_unix: u64,
        seen_active: bool,
    },
    Done {
        finished_unix: u64,
    },
    Failed {
        reason: String,
    },
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct QueueItem {
    pub id: String,
    pub model_id: String,
    pub plate: u32,
    /// Copies still to print, including the one in progress.
    pub copies: u32,
    pub options: QueueOptions,
    pub state: ItemState,
}

/// What the queue can do next.
#[derive(Debug, Clone, PartialEq)]
pub enum NextStep {
    /// Nothing waiting.
    Empty,
    /// One of the queue's prints is running.
    Printing { item_id: String },
    /// The printer is busy with a job that isn't from the queue.
    PrinterBusy,
    /// The printer isn't reporting yet.
    PrinterUnknown,
    /// The printer has just finished: clear the plate, then confirm.
    ClearPlate { next_item_id: String },
    /// Ready to start this item.
    Ready { item_id: String },
}

/// Something the app may want to tell the person about.
#[derive(Debug, Clone, PartialEq)]
pub enum QueueEvent {
    Started { item_id: String },
    Finished { item_id: String, copies_left: u32 },
    Failed { item_id: String, reason: String },
}

#[derive(Debug, Default, Serialize, Deserialize)]
struct State {
    #[serde(default)]
    version: u32,
    #[serde(default)]
    models: Vec<Model>,
    #[serde(default)]
    queue: Vec<QueueItem>,
    /// Set when a print ends; cleared when the person confirms a clear plate.
    #[serde(default)]
    plate_needs_clearing: bool,
    #[serde(default)]
    next_id: u64,
}

pub struct Library {
    dir: PathBuf,
    state: State,
}

const STATE_FILE: &str = "library.json";
const MAX_NAME: usize = 120;

fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

impl Library {
    /// Open (or create) the library in `dir`.
    pub fn open(dir: impl Into<PathBuf>) -> Result<Self> {
        let dir = dir.into();
        fs::create_dir_all(dir.join("models"))?;
        fs::create_dir_all(dir.join("thumbs"))?;
        let path = dir.join(STATE_FILE);
        let state = match fs::read(&path) {
            Ok(bytes) => match serde_json::from_slice::<State>(&bytes) {
                Ok(s) => s,
                Err(e) => {
                    // Keep the damaged file for recovery rather than overwrite it.
                    let backup = dir.join(format!("library.damaged-{}.json", now()));
                    fs::rename(&path, &backup)?;
                    return Err(Error::Corrupt(e));
                }
            },
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => State::default(),
            Err(e) => return Err(e.into()),
        };
        Ok(Self { dir, state })
    }

    fn save(&self) -> Result<()> {
        let tmp = self.dir.join(format!("{STATE_FILE}.tmp"));
        {
            let mut f = fs::File::create(&tmp)?;
            f.write_all(&serde_json::to_vec_pretty(&self.state)?)?;
            f.sync_all()?;
        }
        fs::rename(tmp, self.dir.join(STATE_FILE))?;
        Ok(())
    }

    fn new_id(&mut self, prefix: &str) -> String {
        self.state.next_id += 1;
        format!("{prefix}{}-{}", now(), self.state.next_id)
    }

    // ------------------------------------------------------------ models

    /// Save a sliced 3MF. `name` defaults to the file name without extension.
    pub fn add_model(
        &mut self,
        bytes: &[u8],
        name: &str,
        source_site: Option<String>,
        source_url: Option<String>,
    ) -> Result<Model> {
        let project = Project::from_bytes(bytes)?;
        if !project.is_sliced() {
            return Err(Error::NotSliced(
                "export it from Bambu Studio or OrcaSlicer with \"Export plate sliced file\"".into(),
            ));
        }
        let id = self.new_id("m");
        let path = self.model_path(&id);
        fs::write(&path, bytes)?;
        let thumb = project.sliced_plates().find_map(|p| p.thumbnail_png.clone());
        if let Some(png) = &thumb {
            fs::write(self.thumb_path(&id), png)?;
        }
        let model = Model {
            id: id.clone(),
            name: clean_name(name),
            added_unix: now(),
            favorite: false,
            source_site: source_site.filter(|s| !s.trim().is_empty()),
            source_url: source_url.filter(|s| !s.trim().is_empty()),
            file_size: bytes.len() as u64,
            plates: summarize(&project),
            print_count: 0,
            last_printed_unix: None,
            has_thumbnail: thumb.is_some(),
        };
        self.state.models.push(model.clone());
        if let Err(e) = self.save() {
            self.state.models.pop();
            let _ = fs::remove_file(&path);
            let _ = fs::remove_file(self.thumb_path(&id));
            return Err(e);
        }
        Ok(model)
    }

    /// Models, newest first. `favorites_only` and a case-insensitive `search`
    /// over name and source narrow the list.
    pub fn models(&self, favorites_only: bool, search: &str) -> Vec<Model> {
        let needle = search.trim().to_lowercase();
        let mut out: Vec<Model> = self
            .state
            .models
            .iter()
            .filter(|m| !favorites_only || m.favorite)
            .filter(|m| {
                needle.is_empty()
                    || m.name.to_lowercase().contains(&needle)
                    || m.source_site.as_deref().unwrap_or("").to_lowercase().contains(&needle)
            })
            .cloned()
            .collect();
        out.sort_by(|a, b| b.added_unix.cmp(&a.added_unix).then(b.id.cmp(&a.id)));
        out
    }

    pub fn model(&self, id: &str) -> Result<&Model> {
        self.state
            .models
            .iter()
            .find(|m| m.id == id)
            .ok_or_else(|| Error::NoModel(id.into()))
    }

    fn model_mut(&mut self, id: &str) -> Result<&mut Model> {
        self.state
            .models
            .iter_mut()
            .find(|m| m.id == id)
            .ok_or_else(|| Error::NoModel(id.into()))
    }

    pub fn model_bytes(&self, id: &str) -> Result<Vec<u8>> {
        self.model(id)?;
        Ok(fs::read(self.model_path(id))?)
    }

    pub fn thumbnail(&self, id: &str) -> Option<Vec<u8>> {
        fs::read(self.thumb_path(id)).ok()
    }

    pub fn set_favorite(&mut self, id: &str, favorite: bool) -> Result<()> {
        self.model_mut(id)?.favorite = favorite;
        self.save()
    }

    pub fn rename_model(&mut self, id: &str, name: &str) -> Result<()> {
        let name = clean_name(name);
        if name.is_empty() {
            return Err(Error::Invalid("the name can't be empty".into()));
        }
        self.model_mut(id)?.name = name;
        self.save()
    }

    /// Delete a model, and any queue items that would print it but haven't started.
    pub fn remove_model(&mut self, id: &str) -> Result<()> {
        self.model(id)?;
        if self
            .state
            .queue
            .iter()
            .any(|q| q.model_id == id && matches!(q.state, ItemState::Printing { .. }))
        {
            return Err(Error::Invalid("this model is printing right now".into()));
        }
        self.state.models.retain(|m| m.id != id);
        self.state.queue.retain(|q| q.model_id != id);
        self.save()?;
        let _ = fs::remove_file(self.model_path(id));
        let _ = fs::remove_file(self.thumb_path(id));
        Ok(())
    }

    fn model_path(&self, id: &str) -> PathBuf {
        self.dir.join("models").join(format!("{id}.3mf"))
    }

    fn thumb_path(&self, id: &str) -> PathBuf {
        self.dir.join("thumbs").join(format!("{id}.png"))
    }

    // ------------------------------------------------------------ queue

    /// Add a print to the end of the queue.
    pub fn enqueue(&mut self, model_id: &str, plate: u32, copies: u32, options: QueueOptions) -> Result<QueueItem> {
        let model = self.model(model_id)?;
        if !model.plates.iter().any(|p| p.index == plate) {
            return Err(Error::Invalid(format!("plate {plate} isn't sliced in this file")));
        }
        if !(1..=50).contains(&copies) {
            return Err(Error::Invalid("copies must be between 1 and 50".into()));
        }
        let item = QueueItem {
            id: self.new_id("q"),
            model_id: model_id.into(),
            plate,
            copies,
            options,
            state: ItemState::Waiting,
        };
        self.state.queue.push(item.clone());
        self.save()?;
        Ok(item)
    }

    /// Add a print ahead of everything still waiting (behind a print that is
    /// running). For "print this now" from Explore.
    pub fn enqueue_next(
        &mut self,
        model_id: &str,
        plate: u32,
        copies: u32,
        options: QueueOptions,
    ) -> Result<QueueItem> {
        let item = self.enqueue(model_id, plate, copies, options)?;
        let first_waiting = self
            .state
            .queue
            .iter()
            .position(|q| q.state == ItemState::Waiting)
            .unwrap_or(self.state.queue.len() - 1);
        self.move_item(&item.id, first_waiting)?;
        Ok(item)
    }

    /// Position of an item among those still waiting, from 0.
    pub fn waiting_position(&self, id: &str) -> Option<usize> {
        self.state
            .queue
            .iter()
            .filter(|q| q.state == ItemState::Waiting)
            .position(|q| q.id == id)
    }

    /// Every item, in queue order.
    pub fn queue(&self) -> Vec<QueueItem> {
        self.state.queue.clone()
    }

    pub fn remove_item(&mut self, id: &str) -> Result<()> {
        let before = self.state.queue.len();
        self.state.queue.retain(|q| q.id != id);
        if self.state.queue.len() == before {
            return Err(Error::NoItem(id.into()));
        }
        self.save()
    }

    /// Move an item to `index` among all items.
    pub fn move_item(&mut self, id: &str, index: usize) -> Result<()> {
        let from = self
            .state
            .queue
            .iter()
            .position(|q| q.id == id)
            .ok_or_else(|| Error::NoItem(id.into()))?;
        let item = self.state.queue.remove(from);
        let to = index.min(self.state.queue.len());
        self.state.queue.insert(to, item);
        self.save()
    }

    /// Put a failed item back in line.
    pub fn retry_item(&mut self, id: &str) -> Result<()> {
        let item = self
            .state
            .queue
            .iter_mut()
            .find(|q| q.id == id)
            .ok_or_else(|| Error::NoItem(id.into()))?;
        if matches!(item.state, ItemState::Failed { .. }) {
            item.state = ItemState::Waiting;
            if item.copies == 0 {
                item.copies = 1;
            }
        }
        self.save()
    }

    /// Remove finished and failed items.
    pub fn clear_finished(&mut self) -> Result<()> {
        self.state
            .queue
            .retain(|q| matches!(q.state, ItemState::Waiting | ItemState::Printing { .. }));
        self.save()
    }

    pub fn plate_needs_clearing(&self) -> bool {
        self.state.plate_needs_clearing
    }

    /// The person confirmed the build plate is clear.
    pub fn confirm_plate_clear(&mut self) -> Result<()> {
        self.state.plate_needs_clearing = false;
        self.save()
    }

    /// What the queue can do now, given the printer's status.
    pub fn next_step(&self, status: &PrinterStatus) -> NextStep {
        if let Some(p) = self
            .state
            .queue
            .iter()
            .find(|q| matches!(q.state, ItemState::Printing { .. }))
        {
            return NextStep::Printing { item_id: p.id.clone() };
        }
        let Some(next) = self.state.queue.iter().find(|q| q.state == ItemState::Waiting) else {
            return NextStep::Empty;
        };
        match &status.state {
            None => NextStep::PrinterUnknown,
            Some(s) if s.is_active() => NextStep::PrinterBusy,
            Some(_) if self.state.plate_needs_clearing => NextStep::ClearPlate {
                next_item_id: next.id.clone(),
            },
            Some(_) => NextStep::Ready {
                item_id: next.id.clone(),
            },
        }
    }

    /// The item to start, if [`Self::next_step`] is `Ready`.
    pub fn next_ready(&self, status: &PrinterStatus) -> Option<QueueItem> {
        match self.next_step(status) {
            NextStep::Ready { item_id } => self.state.queue.iter().find(|q| q.id == item_id).cloned(),
            _ => None,
        }
    }

    /// Record that the app sent `item_id` to the printer as `sd_name`.
    pub fn mark_started(&mut self, item_id: &str, sd_name: &str) -> Result<()> {
        let item = self
            .state
            .queue
            .iter_mut()
            .find(|q| q.id == item_id)
            .ok_or_else(|| Error::NoItem(item_id.into()))?;
        item.state = ItemState::Printing {
            sd_name: sd_name.into(),
            started_unix: now(),
            seen_active: false,
        };
        self.state.plate_needs_clearing = false;
        self.save()
    }

    /// Starting failed before the printer took the job: put it back in line.
    pub fn mark_start_failed(&mut self, item_id: &str, reason: &str) -> Result<()> {
        let item = self
            .state
            .queue
            .iter_mut()
            .find(|q| q.id == item_id)
            .ok_or_else(|| Error::NoItem(item_id.into()))?;
        item.state = ItemState::Failed { reason: reason.into() };
        self.save()
    }

    /// A print that wasn't started from the queue finished: the plate needs
    /// clearing before the queue goes on. Call on every status update.
    pub fn observe(&mut self, status: &PrinterStatus) -> Result<Vec<QueueEvent>> {
        let mut events = Vec::new();
        let mut changed = false;
        let Some(state) = &status.state else {
            return Ok(events);
        };

        let printing = self
            .state
            .queue
            .iter()
            .position(|q| matches!(q.state, ItemState::Printing { .. }));
        match printing {
            Some(i) => {
                let ItemState::Printing {
                    sd_name, seen_active, ..
                } = self.state.queue[i].state.clone()
                else {
                    unreachable!()
                };
                let ours = job_matches(status, &sd_name);
                if state.is_active() && ours && !seen_active {
                    if let ItemState::Printing { seen_active, .. } = &mut self.state.queue[i].state {
                        *seen_active = true;
                    }
                    changed = true;
                    events.push(QueueEvent::Started {
                        item_id: self.state.queue[i].id.clone(),
                    });
                } else if seen_active && !state.is_active() {
                    let item_id = self.state.queue[i].id.clone();
                    let model_id = self.state.queue[i].model_id.clone();
                    let cancelled = status.print_error.is_some_and(|e| e.is_cancellation());
                    if *state == GcodeState::Finish {
                        let item = &mut self.state.queue[i];
                        item.copies = item.copies.saturating_sub(1);
                        let copies_left = item.copies;
                        item.state = if copies_left > 0 {
                            ItemState::Waiting
                        } else {
                            ItemState::Done { finished_unix: now() }
                        };
                        if let Ok(m) = self.model_mut(&model_id) {
                            m.print_count += 1;
                            m.last_printed_unix = Some(now());
                        }
                        events.push(QueueEvent::Finished { item_id, copies_left });
                    } else {
                        let reason = if cancelled {
                            "stopped".to_string()
                        } else if let Some(e) = status.print_error.filter(|e| e.0 != 0) {
                            format!("print error {}", e.id())
                        } else {
                            "the print ended without finishing".to_string()
                        };
                        self.state.queue[i].state = ItemState::Failed { reason: reason.clone() };
                        events.push(QueueEvent::Failed { item_id, reason });
                    }
                    self.state.plate_needs_clearing = true;
                    changed = true;
                }
            }
            None => {
                // A job from elsewhere ran and ended: its part is on the plate.
                if matches!(state, GcodeState::Finish | GcodeState::Failed) && !self.state.plate_needs_clearing {
                    let has_waiting = self.state.queue.iter().any(|q| q.state == ItemState::Waiting);
                    if has_waiting && status.percent.is_some_and(|p| p > 0) {
                        self.state.plate_needs_clearing = true;
                        changed = true;
                    }
                }
            }
        }
        if changed {
            self.save()?;
        }
        Ok(events)
    }
}

/// Whether the printer's current job is the file we sent. When the printer
/// doesn't say which file it runs, assume it is.
fn job_matches(status: &PrinterStatus, sd_name: &str) -> bool {
    let stem = sd_name
        .rsplit('/')
        .next()
        .unwrap_or(sd_name)
        .trim_end_matches(".3mf")
        .trim_end_matches(".gcode");
    let names = [status.gcode_file.as_deref(), status.job_name.as_deref()];
    if names.iter().all(|n| n.map_or(true, str::is_empty)) {
        return true;
    }
    names.iter().flatten().any(|n| n.contains(stem))
}

fn clean_name(name: &str) -> String {
    let name = name.trim();
    let name = name
        .strip_suffix(".3mf")
        .or_else(|| name.strip_suffix(".3MF"))
        .unwrap_or(name);
    let name = name.strip_suffix(".gcode").unwrap_or(name).trim();
    name.chars().filter(|c| !c.is_control()).take(MAX_NAME).collect()
}

fn summarize(project: &Project) -> Vec<PlateSummary> {
    project
        .sliced_plates()
        .map(|p| PlateSummary {
            index: p.index,
            print_minutes: p.print_seconds.map(|s| s.div_ceil(60)),
            weight_grams: p.weight_grams,
            filaments: p
                .filaments
                .iter()
                .map(|f| format!("{} {}", f.material, f.color))
                .collect(),
        })
        .collect()
}

/// The directory a library lives in, for tools that want to inspect it.
pub fn state_file(dir: &Path) -> PathBuf {
    dir.join(STATE_FILE)
}

#[cfg(test)]
mod tests;
