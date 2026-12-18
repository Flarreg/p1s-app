// Shared by the fuzz smoke tests of several crates (they include! it).

#[allow(dead_code)]
pub struct Rng(u64);
impl Rng {
    pub fn next_u64(&mut self) -> u64 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        self.0
    }
    pub fn below(&mut self, n: usize) -> usize {
        (self.next_u64() % n as u64) as usize
    }
}

pub const TOKENS: &[&str] =
    &["nan", "inf", "-inf", "1e39", "-1", "0", "4294967295", "18446744073709551616", "-0", "1e-45", " ", "\n", "\"", "<", ">", "}", "{", ",", "\u{20ac}"];

pub fn mangle(rng: &mut Rng, seed: &[u8]) -> Vec<u8> {
    let mut v = seed.to_vec();
    for _ in 0..=rng.below(6) {
        match rng.below(5) {
            0 if !v.is_empty() => {
                let i = rng.below(v.len());
                v[i] = rng.next_u64() as u8;
            }
            1 if !v.is_empty() => v.truncate(rng.below(v.len())),
            2 => {
                let i = rng.below(v.len() + 1);
                let t = TOKENS[rng.below(TOKENS.len())];
                v.splice(i..i, t.bytes());
            }
            3 if v.len() > 2 => {
                let a = rng.below(v.len());
                let b = (a + rng.below(16)).min(v.len());
                v.drain(a..b);
            }
            _ => {
                let i = rng.below(v.len() + 1);
                let n = rng.below(8);
                let junk: Vec<u8> = (0..n).map(|_| rng.next_u64() as u8).collect();
                v.splice(i..i, junk);
            }
        }
    }
    v
}


/// `n` scaled by `FUZZ_ROUNDS` (default 1), for a longer run by hand:
/// `FUZZ_ROUNDS=50 cargo test --release --test fuzz_smoke`.
#[allow(dead_code)]
pub fn rounds(n: usize) -> usize {
    n * std::env::var("FUZZ_ROUNDS").ok().and_then(|v| v.parse().ok()).unwrap_or(1)
}
