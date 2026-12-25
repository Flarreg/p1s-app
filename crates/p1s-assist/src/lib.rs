//! Small helpers around a print that only need the printer's reports:
//! the plate cooled alert, learned time estimates and the start-later
//! rules. Pure logic, no I/O, so every case is tested here.

pub mod estimate;
pub mod live;
pub mod plate;
pub mod spoolman;
pub mod start;
