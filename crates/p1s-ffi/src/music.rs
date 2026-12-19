//! Music on the motors. A stepper motor hums at its step rate, so moving an
//! axis at the right speed plays a note: speed (mm/s) = frequency / steps per
//! millimetre.
//!
//! The P1S doesn't publish its steps per millimetre and doesn't report the
//! toolhead's position, so pitch is an estimate (80 steps/mm, the usual
//! value for a 1.8° motor, 16 microsteps and a 20-tooth GT2 pulley). The
//! printer's acceleration also bends the start of each note. Treat it as a
//! party trick, not an instrument.
//!
//! MIDI files map straight to notes. Other audio is reduced to one melody
//! line by pitch detection, which is an approximation: chords, drums and
//! vocals over loud backing come out rough.

use crate::P1sError;

/// Assumed steps per millimetre on X (see the module notes).
pub const STEPS_PER_MM: f32 = 80.0;
/// Notes are moved by whole octaves into this range, where the motors sound
/// like notes rather than clicks or a whine.
pub const LOWEST_HZ: f32 = 110.0;
pub const HIGHEST_HZ: f32 = 1760.0;
/// The toolhead stays within this many millimetres of the bed centre.
pub const SWING_MM: f32 = 60.0;
pub const MAX_NOTES: usize = 3000;
pub const MAX_LENGTH_MS: u64 = 10 * 60 * 1000;

/// One note, or a rest when `frequency_hz` is 0.
#[derive(Debug, Clone, Copy, PartialEq, uniffi::Record)]
pub struct TuneNote {
    pub frequency_hz: f32,
    pub duration_ms: u32,
}

/// A melody ready to play on the motors.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct MotorTune {
    pub notes: Vec<TuneNote>,
    pub total_ms: u64,
    /// True when the notes came from pitch detection rather than a MIDI file.
    pub approximate: bool,
    /// Notes dropped or shortened to fit the limits, for the app to mention.
    pub trimmed: bool,
}

impl MotorTune {
    fn new(mut notes: Vec<TuneNote>, approximate: bool) -> Self {
        // Merge rests, drop zero-length notes.
        let mut merged: Vec<TuneNote> = Vec::with_capacity(notes.len());
        for n in notes.drain(..) {
            if n.duration_ms == 0 || !n.frequency_hz.is_finite() || n.frequency_hz < 0.0 {
                continue;
            }
            match merged.last_mut() {
                Some(last) if last.frequency_hz == 0.0 && n.frequency_hz == 0.0 => last.duration_ms += n.duration_ms,
                _ => merged.push(n),
            }
        }
        while merged.first().is_some_and(|n| n.frequency_hz == 0.0) {
            merged.remove(0);
        }
        while merged.last().is_some_and(|n| n.frequency_hz == 0.0) {
            merged.pop();
        }
        let mut trimmed = false;
        if merged.len() > MAX_NOTES {
            merged.truncate(MAX_NOTES);
            trimmed = true;
        }
        let mut total: u64 = 0;
        let mut keep = merged.len();
        for (i, n) in merged.iter().enumerate() {
            if total + n.duration_ms as u64 > MAX_LENGTH_MS {
                keep = i;
                trimmed = true;
                break;
            }
            total += n.duration_ms as u64;
        }
        merged.truncate(keep);
        Self {
            notes: merged,
            total_ms: total,
            approximate,
            trimmed,
        }
    }
}

fn midi_to_hz(note: u8) -> f32 {
    440.0 * 2f32.powf((note as f32 - 69.0) / 12.0)
}

/// Move a frequency by whole octaves into the playable range.
pub fn fold_into_range(hz: f32) -> f32 {
    if hz <= 0.0 || !hz.is_finite() {
        return 0.0;
    }
    let mut f = hz;
    while f < LOWEST_HZ {
        f *= 2.0;
    }
    while f > HIGHEST_HZ {
        f /= 2.0;
    }
    f
}

/// The G-code that plays a tune: centre the toolhead, then one move per
/// note, back and forth so it never strays more than [`SWING_MM`] from the
/// centre. Soft limits stay on throughout.
pub fn tune_gcode(tune: &MotorTune) -> Result<String, String> {
    if tune.notes.iter().all(|n| n.frequency_hz == 0.0) {
        return Err("this tune has no notes to play".into());
    }
    if tune.notes.len() > MAX_NOTES || tune.total_ms > MAX_LENGTH_MS {
        return Err("this tune is too long to play".into());
    }
    let mut g = String::from("M211 S\nM211 X1 Y1 Z1\nM1002 push_ref_mode\nG90\nG1 X128 Y128 F6000\nG91\n");
    let mut offset = 0.0f32;
    let mut dir = 1.0f32;
    for n in &tune.notes {
        if n.frequency_hz == 0.0 {
            g.push_str(&format!("G4 P{}\n", n.duration_ms));
            continue;
        }
        let f = fold_into_range(n.frequency_hz);
        let mm_s = f / STEPS_PER_MM;
        let feed = (mm_s * 60.0)
            .round()
            .clamp(1.0, bambu_proto::limits::MAX_FEED_MM_MIN as f32);
        let dist = (mm_s * n.duration_ms as f32 / 1000.0).min(2.0 * SWING_MM);
        if (offset + dir * dist).abs() > SWING_MM {
            dir = -dir;
        }
        offset += dir * dist;
        g.push_str(&format!("G1 X{:.3} F{}\n", dir * dist, feed as u32));
    }
    g.push_str("M400\nM1002 pop_ref_mode\nM211 R\n");
    Ok(g)
}

// ------------------------------------------------------------------ MIDI

struct Reader<'a> {
    b: &'a [u8],
    i: usize,
}

impl<'a> Reader<'a> {
    fn u8(&mut self) -> Option<u8> {
        let v = *self.b.get(self.i)?;
        self.i += 1;
        Some(v)
    }
    fn u16(&mut self) -> Option<u16> {
        Some(u16::from_be_bytes([self.u8()?, self.u8()?]))
    }
    fn u32(&mut self) -> Option<u32> {
        Some(u32::from_be_bytes([self.u8()?, self.u8()?, self.u8()?, self.u8()?]))
    }
    fn var(&mut self) -> Option<u32> {
        let mut v: u32 = 0;
        for _ in 0..4 {
            let b = self.u8()?;
            v = (v << 7) | u32::from(b & 0x7F);
            if b & 0x80 == 0 {
                return Some(v);
            }
        }
        None
    }
    fn take(&mut self, n: usize) -> Option<&'a [u8]> {
        let end = self.i.checked_add(n)?;
        let s = self.b.get(self.i..end)?;
        self.i = end;
        Some(s)
    }
}

#[derive(Clone, Copy)]
enum MidiEvent {
    On(u8),
    Off(u8),
    Tempo(u32),
}

fn parse_midi(bytes: &[u8]) -> Option<(Vec<(u64, MidiEvent)>, u16)> {
    let mut r = Reader { b: bytes, i: 0 };
    if r.take(4)? != b"MThd" {
        return None;
    }
    let hlen = r.u32()? as usize;
    let start = r.i;
    let _format = r.u16()?;
    let tracks = r.u16()?;
    let division = r.u16()?;
    r.i = start.checked_add(hlen)?;
    let mut events = Vec::new();
    for _ in 0..tracks.min(256) {
        if r.i + 8 > bytes.len() {
            break;
        }
        let id = r.take(4)?;
        let len = r.u32()? as usize;
        let body = r.take(len.min(bytes.len().saturating_sub(r.i)))?;
        if id != b"MTrk" {
            continue;
        }
        let mut t = Reader { b: body, i: 0 };
        let mut tick: u64 = 0;
        let mut running: u8 = 0;
        while t.i < body.len() {
            let Some(delta) = t.var() else { break };
            tick += u64::from(delta);
            let Some(mut status) = t.u8() else { break };
            if status < 0x80 {
                // Running status: this byte is the first data byte.
                if running == 0 {
                    break;
                }
                t.i -= 1;
                status = running;
            }
            match status {
                0xFF => {
                    let Some(kind) = t.u8() else { break };
                    let Some(len) = t.var() else { break };
                    let Some(data) = t.take(len as usize) else { break };
                    if kind == 0x51 && data.len() == 3 {
                        let us = (u32::from(data[0]) << 16) | (u32::from(data[1]) << 8) | u32::from(data[2]);
                        events.push((tick, MidiEvent::Tempo(us.max(1))));
                    }
                    if kind == 0x2F {
                        break;
                    }
                }
                0xF0 | 0xF7 => {
                    let Some(len) = t.var() else { break };
                    if t.take(len as usize).is_none() {
                        break;
                    }
                }
                _ => {
                    running = status;
                    let kind = status & 0xF0;
                    let channel = status & 0x0F;
                    let data_len = if matches!(kind, 0xC0 | 0xD0) { 1 } else { 2 };
                    let Some(data) = t.take(data_len) else { break };
                    // Channel 10 is drums: no pitch to play.
                    if channel == 9 {
                        continue;
                    }
                    match (kind, data) {
                        (0x90, [n, v]) if *v > 0 => events.push((tick, MidiEvent::On(*n))),
                        (0x90, [n, _]) | (0x80, [n, _]) => events.push((tick, MidiEvent::Off(*n))),
                        _ => {}
                    }
                }
            }
        }
    }
    // Stable sort keeps note-offs before note-ons at the same tick when they
    // were written in that order; put offs first anyway so repeated notes
    // restart cleanly.
    events.sort_by_key(|(t, e)| (*t, !matches!(e, MidiEvent::Off(_))));
    Some((events, division))
}

/// Read a MIDI file into one melody line: whenever several notes sound at
/// once, the highest plays. Drums are left out.
#[uniffi::export]
pub fn tune_from_midi(bytes: Vec<u8>) -> Result<MotorTune, P1sError> {
    let bad = || P1sError::Invalid {
        message: "this isn't a MIDI file the app can read".into(),
    };
    let (events, division) = parse_midi(&bytes).ok_or_else(bad)?;
    let ms_per_tick = |tempo_us: u32| -> f64 {
        if division & 0x8000 != 0 {
            // SMPTE: frames per second × ticks per frame.
            let fps = f64::from(-(((division >> 8) as i8) as i32)).max(1.0);
            let tpf = f64::from(division & 0xFF).max(1.0);
            1000.0 / (fps * tpf)
        } else {
            f64::from(tempo_us) / 1000.0 / f64::from(division.max(1))
        }
    };
    let mut tempo = 500_000u32;
    let mut active: Vec<u8> = Vec::new();
    let mut notes = Vec::new();
    let mut last_tick = 0u64;
    let mut now_ms = 0f64;
    let mut emitted_ms = 0f64;
    let mut current: Option<u8> = None;
    for (tick, e) in events {
        now_ms += (tick - last_tick) as f64 * ms_per_tick(tempo);
        last_tick = tick;
        match e {
            MidiEvent::Tempo(t) => tempo = t,
            MidiEvent::On(n) => {
                if !active.contains(&n) {
                    active.push(n);
                }
            }
            MidiEvent::Off(n) => active.retain(|&a| a != n),
        }
        let top = active.iter().copied().max();
        if top != current {
            let dur = (now_ms - emitted_ms).round();
            if dur >= 1.0 {
                notes.push(TuneNote {
                    frequency_hz: current.map(midi_to_hz).unwrap_or(0.0),
                    duration_ms: dur.min(u32::MAX as f64) as u32,
                });
                emitted_ms = now_ms;
            }
            current = top;
        }
        if now_ms > (MAX_LENGTH_MS * 2) as f64 {
            break;
        }
    }
    let tune = MotorTune::new(notes, false);
    if tune.notes.is_empty() {
        return Err(P1sError::Invalid {
            message: "this MIDI file has no notes outside the drum channel".into(),
        });
    }
    Ok(tune)
}

// ------------------------------------------------------------ audio files

/// Find the melody in decoded audio (mono samples, any rate) with the YIN
/// pitch detector. An approximation: see the module notes.
#[uniffi::export]
pub fn tune_from_samples(samples: Vec<f32>, sample_rate: u32) -> Result<MotorTune, P1sError> {
    if sample_rate < 8000 || samples.len() < sample_rate as usize / 4 {
        return Err(P1sError::Invalid {
            message: "this recording is too short to find a tune in".into(),
        });
    }
    // Work at about 11 kHz: plenty for melodies, four times less work.
    let factor = (sample_rate / 11_025).max(1) as usize;
    let rate = sample_rate as f32 / factor as f32;
    let max_samples = (MAX_LENGTH_MS as f32 / 1000.0 * sample_rate as f32) as usize;
    let x: Vec<f32> = samples[..samples.len().min(max_samples)]
        .chunks(factor)
        .map(|c| {
            let s: f32 = c.iter().map(|v| if v.is_finite() { *v } else { 0.0 }).sum();
            s / c.len() as f32
        })
        .collect();
    let frame = 1024usize;
    let hop = 256usize;
    let hop_ms = hop as f32 / rate * 1000.0;
    let peak = x.iter().fold(0f32, |m, v| m.max(v.abs())).max(1e-6);
    let gate = (peak * 0.05).powi(2);
    let mut pitches: Vec<Option<u8>> = Vec::new();
    let mut i = 0;
    while i + frame <= x.len() {
        let w = &x[i..i + frame];
        let rms = w.iter().map(|v| v * v).sum::<f32>() / frame as f32;
        pitches.push(if rms < gate { None } else { yin(w, rate) });
        i += hop;
    }
    // Median of five frames removes single-frame octave jumps.
    let smooth: Vec<Option<u8>> = (0..pitches.len())
        .map(|k| {
            let lo = k.saturating_sub(2);
            let hi = (k + 3).min(pitches.len());
            let mut v: Vec<u8> = pitches[lo..hi].iter().flatten().copied().collect();
            if v.len() * 2 <= hi - lo {
                return None;
            }
            v.sort_unstable();
            Some(v[v.len() / 2])
        })
        .collect();
    let mut notes = Vec::new();
    let mut k = 0;
    while k < smooth.len() {
        let p = smooth[k];
        let mut j = k;
        while j < smooth.len() && smooth[j] == p {
            j += 1;
        }
        let ms = ((j - k) as f32 * hop_ms).round() as u32;
        // Notes shorter than 60 ms are usually detector noise.
        let note = if ms < 60 { None } else { p };
        notes.push(TuneNote {
            frequency_hz: note.map(midi_to_hz).unwrap_or(0.0),
            duration_ms: ms,
        });
        k = j;
    }
    // Fold the short blips into what came before.
    let mut cleaned: Vec<TuneNote> = Vec::new();
    for n in notes {
        match cleaned.last_mut() {
            Some(last) if n.frequency_hz == 0.0 && n.duration_ms < 60 => last.duration_ms += n.duration_ms,
            Some(last) if last.frequency_hz == n.frequency_hz => last.duration_ms += n.duration_ms,
            _ => cleaned.push(n),
        }
    }
    let tune = MotorTune::new(cleaned, true);
    if tune.notes.is_empty() {
        return Err(P1sError::Invalid {
            message: "couldn't hear a clear tune in this recording".into(),
        });
    }
    Ok(tune)
}

/// YIN pitch estimate for one frame, as the nearest MIDI note, or `None`
/// when the frame has no clear pitch.
fn yin(w: &[f32], rate: f32) -> Option<u8> {
    let min_lag = (rate / 1500.0) as usize;
    let max_lag = ((rate / 60.0) as usize).min(w.len() / 2);
    if min_lag < 2 || max_lag <= min_lag + 2 {
        return None;
    }
    let n = w.len() - max_lag;
    let mut d = vec![0f32; max_lag + 1];
    for (tau, slot) in d.iter_mut().enumerate().skip(1) {
        let mut s = 0f32;
        for j in 0..n {
            let diff = w[j] - w[j + tau];
            s += diff * diff;
        }
        *slot = s;
    }
    // Cumulative mean normalised difference.
    let mut cmnd = vec![1f32; max_lag + 1];
    let mut running = 0f32;
    for tau in 1..=max_lag {
        running += d[tau];
        cmnd[tau] = if running > 0.0 {
            d[tau] * tau as f32 / running
        } else {
            1.0
        };
    }
    let mut tau = min_lag;
    while tau < max_lag {
        if cmnd[tau] < 0.15 {
            while tau + 1 < max_lag && cmnd[tau + 1] < cmnd[tau] {
                tau += 1;
            }
            break;
        }
        tau += 1;
    }
    if tau >= max_lag || cmnd[tau] >= 0.15 {
        return None;
    }
    // Parabolic interpolation around the dip.
    let (a, b, c) = (cmnd[tau - 1], cmnd[tau], cmnd[tau + 1]);
    let denom = a - 2.0 * b + c;
    let shift = if denom.abs() > 1e-9 { 0.5 * (a - c) / denom } else { 0.0 };
    let period = tau as f32 + shift.clamp(-1.0, 1.0);
    let hz = rate / period;
    let midi = 69.0 + 12.0 * (hz / 440.0).log2();
    (midi.is_finite() && (21.0..=108.0).contains(&midi)).then(|| midi.round() as u8)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn smf(track: &[u8]) -> Vec<u8> {
        let mut v = b"MThd".to_vec();
        v.extend_from_slice(&6u32.to_be_bytes());
        v.extend_from_slice(&0u16.to_be_bytes());
        v.extend_from_slice(&1u16.to_be_bytes());
        v.extend_from_slice(&480u16.to_be_bytes());
        v.extend_from_slice(b"MTrk");
        v.extend_from_slice(&(track.len() as u32).to_be_bytes());
        v.extend_from_slice(track);
        v
    }

    #[test]
    fn midi_scale_and_rest() {
        // A4 for a quarter, rest a quarter, then C5 and E5 together (E5 wins).
        let track = [
            0x00, 0x90, 69, 100, // on A4
            0x83, 0x60, 0x80, 69, 0, // 480 ticks later off
            0x83, 0x60, 0x90, 72, 100, // rest 480, on C5
            0x00, 0x90, 76, 100, // on E5 at once (no running status test here)
            0x83, 0x60, 0x80, 72, 0, //
            0x00, 0x80, 76, 0, //
            0x00, 0xFF, 0x2F, 0x00,
        ];
        let t = tune_from_midi(smf(&track)).unwrap();
        assert!(!t.approximate);
        assert_eq!(t.notes.len(), 3, "{:?}", t.notes);
        assert!((t.notes[0].frequency_hz - 440.0).abs() < 0.5);
        assert_eq!(t.notes[0].duration_ms, 500);
        assert_eq!(t.notes[1].frequency_hz, 0.0);
        assert!((t.notes[2].frequency_hz - 659.26).abs() < 0.5, "{:?}", t.notes[2]);
        assert_eq!(t.total_ms, 1500);
    }

    #[test]
    fn midi_running_status_tempo_and_drums() {
        let track = [
            0x00, 0xFF, 0x51, 0x03, 0x0F, 0x42, 0x40, // 1,000,000 us per quarter
            0x00, 0x99, 36, 100, // drum: ignored
            0x00, 0x90, 60, 90, // C4 on
            0x83, 0x60, 60, 0, // running status note-on velocity 0 = off
            0x00, 0xFF, 0x2F, 0x00,
        ];
        let t = tune_from_midi(smf(&track)).unwrap();
        assert_eq!(t.notes.len(), 1, "{:?}", t.notes);
        assert_eq!(t.notes[0].duration_ms, 1000);
    }

    #[test]
    fn midi_junk_is_refused_not_a_crash() {
        assert!(tune_from_midi(vec![]).is_err());
        assert!(tune_from_midi(b"MThd\0\0\0\x06\0\0\0\x01\x01\xe0MTrk\xff\xff\xff\xff".to_vec()).is_err());
        let mut x = 12345u32;
        for len in [10usize, 100, 1000, 5000] {
            let mut b = b"MThd\0\0\0\x06\0\x01\0\x02\x01\xe0MTrk".to_vec();
            for _ in 0..len {
                x ^= x << 13;
                x ^= x >> 17;
                x ^= x << 5;
                b.push(x as u8);
            }
            let _ = tune_from_midi(b);
        }
    }

    #[test]
    fn audio_sine_melody_is_found() {
        let rate = 44_100u32;
        let mut s = Vec::new();
        for (hz, secs) in [(440.0f32, 0.5f32), (0.0, 0.25), (523.25, 0.5)] {
            for i in 0..(rate as f32 * secs) as usize {
                s.push(if hz == 0.0 {
                    0.0
                } else {
                    0.5 * (i as f32 * hz * std::f32::consts::TAU / rate as f32).sin()
                });
            }
        }
        let t = tune_from_samples(s, rate).unwrap();
        assert!(t.approximate);
        let pitched: Vec<&TuneNote> = t.notes.iter().filter(|n| n.frequency_hz > 0.0).collect();
        assert_eq!(pitched.len(), 2, "{:?}", t.notes);
        assert!((pitched[0].frequency_hz - 440.0).abs() < 1.0);
        assert!((pitched[1].frequency_hz - 523.25).abs() < 1.0);
        assert!((pitched[0].duration_ms as i64 - 500).abs() < 120, "{:?}", pitched[0]);
    }

    #[test]
    fn audio_silence_and_noise_are_refused() {
        assert!(tune_from_samples(vec![0.0; 44_100], 44_100).is_err());
        assert!(tune_from_samples(vec![0.1; 100], 44_100).is_err());
        assert!(tune_from_samples(vec![f32::NAN; 44_100], 44_100).is_err());
    }

    #[test]
    fn gcode_stays_inside_the_swing() {
        let notes: Vec<TuneNote> = (0..200)
            .map(|i| TuneNote {
                frequency_hz: 200.0 + (i % 12) as f32 * 80.0,
                duration_ms: 400,
            })
            .collect();
        let tune = MotorTune::new(notes, false);
        let g = tune_gcode(&tune).unwrap();
        let mut x = 0f32;
        for line in g.lines().filter(|l| l.starts_with("G1 X") && !l.contains("Y128")) {
            let v: f32 = line[4..].split(' ').next().unwrap().parse().unwrap();
            x += v;
            assert!(x.abs() <= SWING_MM + 1e-3, "{line} took it to {x}");
        }
        assert!(g.contains("M211 X1 Y1 Z1"), "soft limits on");
        assert!(!g.contains(" E"), "never extrudes");
        assert!(g
            .lines()
            .filter_map(|l| l.split(" F").nth(1))
            .all(|f| f.parse::<u32>().unwrap() <= 12_000));
    }

    #[test]
    fn limits_trim_long_tunes() {
        let notes = vec![
            TuneNote {
                frequency_hz: 440.0,
                duration_ms: 1000
            };
            5000
        ];
        let t = MotorTune::new(notes, false);
        assert!(t.trimmed);
        assert!(t.total_ms <= MAX_LENGTH_MS);
        assert!(tune_gcode(&MotorTune::new(
            vec![TuneNote {
                frequency_hz: 0.0,
                duration_ms: 500
            }],
            false
        ))
        .is_err());
        assert_eq!(fold_into_range(55.0), 110.0);
        assert_eq!(fold_into_range(7040.0), 1760.0);
    }
}
