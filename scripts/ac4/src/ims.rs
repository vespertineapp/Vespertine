// SPDX-License-Identifier: GPL-3.0-or-later
// Experimental IMS reconstruction from the compatible stereo presentation.
// ID 18 gives us sync and control times. Its remaining coefficients are
// unknown. Estimate spatial gains from the measured complex stereo spectrum.
use rustfft::{Fft, FftPlanner, num_complex::Complex32 as C};
use std::collections::BTreeMap;
use std::f32::consts::{FRAC_1_SQRT_2, PI};
use std::sync::Arc;

const N: usize = 512;
const HOP: usize = N / 2;
// Upper bin boundaries, roughly 94 Hz/bin. Group high bins more broadly.
const EDGES: [usize; 24] = [
    2, 3, 4, 5, 6, 7, 8, 10, 12, 14, 17, 20, 24, 29, 35, 42, 51, 62, 76, 93, 115, 144, 181, 256,
];

#[derive(Default)]
struct Band {
    left: f32,
    right: f32,
    cross: C,
    center: f32,
    diffuse: f32,
}

impl Band {
    fn measure(&mut self, bins: &[[C; 2]]) {
        let mut ll = 0.;
        let mut rr = 0.;
        let mut lr = C::default();
        for &[l, r] in bins {
            ll += l.norm_sqr();
            rr += r.norm_sqr();
            lr += l * r.conj();
        }
        // Keep attacks in front while the spatial statistics settle.
        let onset = ((self.left + self.right) * 3. / (ll + rr + 1e-12)).min(1.);
        self.left += 0.23 * (ll - self.left);
        self.right += 0.23 * (rr - self.right);
        self.cross += (lr - self.cross) * 0.23;
        let sum = self.left + self.right + 1e-12;
        let coherent = (2. * self.cross.re / sum).clamp(0., 1.);
        // Normalized determinant of the Hermitian stereo covariance. Using
        // both parts of L*conj(R) keeps a phase-shifted point source compact.
        let spread =
            (4. * (self.left * self.right - self.cross.norm_sqr()) / (sum * sum)).clamp(0., 1.);
        self.center += (0.66 * coherent * coherent - self.center) * 0.42;
        self.diffuse += (0.60 * spread * onset - self.diffuse) * 0.45;
    }
}

#[derive(Default)]
struct Controls {
    pending: BTreeMap<i64, bool>,
    until: Option<i64>,
    gain: f32,
}
impl Controls {
    fn advance(&mut self, sample: i64) -> f32 {
        while let Some((&at, &independent)) = self.pending.first_key_value() {
            if at > sample {
                break;
            }
            self.pending.pop_first();
            // A dependent packet cannot start a scene after a gap. Permit
            // one lost update before requiring a fresh independent marker.
            if independent || self.until.is_some_and(|end| at < end) {
                self.until = Some(at.saturating_add(9600));
            }
        }
        let on = self.until.is_some_and(|end| sample < end);
        self.gain += (if on { 1. } else { 0. } - self.gain) / 480.;
        self.gain
    }
}

pub struct Estimate {
    controls: Controls,
    forward: Arc<dyn Fft<f32>>,
    inverse: Arc<dyn Fft<f32>>,
    scratch: Vec<C>,
    window: Vec<f32>,
    input: Vec<C>,
    spectrum: Vec<C>,
    stereo: Vec<[C; 2]>,
    bands: Vec<Band>,
    // One inverse transform per speaker pair. Centre uses the real half.
    buses: Vec<Vec<C>>,
    overlap: Vec<Vec<C>>,
    start: Option<i64>,
    received: i64,
    emitted: i64,
}

impl Estimate {
    pub fn new(wide: bool) -> Self {
        let mut planner = FftPlanner::new();
        let forward = planner.plan_fft_forward(N);
        let inverse = planner.plan_fft_inverse(N);
        let scratch = vec![
            C::default();
            forward
                .get_inplace_scratch_len()
                .max(inverse.get_inplace_scratch_len())
        ];
        let pairs = if wide { 7 } else { 5 };
        Self {
            controls: Default::default(),
            forward,
            inverse,
            scratch,
            window: (0..N)
                .map(|i| ((i as f32 + 0.5) * PI / N as f32).sin())
                .collect(),
            input: Vec::with_capacity(N),
            spectrum: vec![C::default(); N],
            stereo: vec![[C::default(); 2]; HOP],
            bands: (0..EDGES.len()).map(|_| Band::default()).collect(),
            buses: vec![vec![C::default(); N]; pairs],
            overlap: vec![vec![C::default(); HOP]; pairs],
            start: None,
            received: 0,
            emitted: 0,
        }
    }

    pub fn control(&mut self, at: i64, independent: bool) {
        if self.controls.pending.len() < 64 {
            self.controls
                .pending
                .entry(at)
                .and_modify(|flag| *flag |= independent)
                .or_insert(independent);
        }
    }

    // Pack a pair of conjugate-symmetric spectra into one complex transform.
    fn pair(&mut self, bus: usize, k: usize, l: C, r: C) {
        let ir = C::new(-r.im, r.re);
        self.buses[bus][k] = l + ir;
        self.buses[bus][N - k] = (l - ir).conj();
    }

    fn analyze(&mut self) {
        for i in 0..N {
            self.spectrum[i] = self.input[i] * self.window[i];
        }
        self.forward
            .process_with_scratch(&mut self.spectrum, &mut self.scratch);
        for k in 1..HOP {
            let a = self.spectrum[k];
            let b = self.spectrum[N - k].conj();
            self.stereo[k] = [(a + b) * 0.5, (a - b) * C::new(0., -0.5)];
        }
        for bus in &mut self.buses {
            bus.fill(C::default());
        }
        let wide = self.buses.len() == 7;
        let mut low = 1;
        for (index, high) in EDGES.into_iter().enumerate() {
            self.bands[index].measure(&self.stereo[low..high]);
            let Band {
                center, diffuse, ..
            } = self.bands[index];
            // No spatial steering at DC, below 187.5 Hz or at Nyquist.
            for k in low.max(2)..high {
                let [l, r] = self.stereo[k];
                let mid = (l + r) * (0.5 * center);
                self.pair(0, k, mid * std::f32::consts::SQRT_2, C::default());
                let a = (l - mid) * diffuse;
                let b = (r - mid) * diffuse;
                let height = ((k as f32 - 9.) / 96.).clamp(0., 0.54);
                let lateral = 1. - height;
                // Complementary phase offsets keep ambience from being
                // copied identically to adjacent speakers. Their sum is real.
                let q = if index % 2 == 0 { 0.17 } else { -0.17 };
                let rear = C::new(0.38, q) * lateral;
                let side = C::new(if wide { 0.44 } else { 0.62 }, -q) * lateral;
                let front = C::new(if wide { 0.31 } else { 0.45 }, -q) * height;
                let back = C::new(if wide { 0.39 } else { 0.55 }, q) * height;
                self.pair(1, k, a * rear, b * rear.conj());
                self.pair(2, k, a * side, b * side.conj());
                self.pair(3, k, a * front, b * front.conj());
                self.pair(4, k, a * back, b * back.conj());
                if wide {
                    self.pair(5, k, a * (lateral * 0.18), b * (lateral * 0.18));
                    self.pair(6, k, a * (height * 0.30), b * (height * 0.30));
                }
            }
            low = high;
        }
        for bus in &mut self.buses {
            self.inverse.process_with_scratch(bus, &mut self.scratch);
        }
    }

    fn hop(&mut self, out: &mut Vec<f32>) -> Option<()> {
        self.analyze();
        let start = self.start?;
        let channels = 2 + self.buses.len() * 2;
        for i in 0..HOP {
            let at = start.checked_add(i as i64)?;
            if at >= self.emitted && at < self.received {
                let gain = self.controls.advance(at);
                let base = out.len();
                out.resize(base + channels, 0.);
                let d = &mut out[base..];
                let mut fold = C::default();
                for (j, bus) in self.buses.iter().enumerate() {
                    let x = (self.overlap[j][i] + bus[i] * self.window[i]) * (gain / N as f32);
                    if j == 0 {
                        d[2] = x.re;
                        fold = C::new(x.re, x.re);
                    } else {
                        d[2 * j + 2] = x.re;
                        d[2 * j + 3] = x.im;
                        fold += x;
                    }
                }
                let front = self.input[i] - fold * FRAC_1_SQRT_2;
                d[0] = front.re;
                d[1] = front.im;
                if !d.iter().all(|v| v.is_finite()) {
                    return None;
                }
                self.emitted = at.checked_add(1)?;
            }
            for (j, bus) in self.buses.iter().enumerate() {
                self.overlap[j][i] = bus[HOP + i] * self.window[HOP + i];
            }
        }
        self.input.drain(..HOP);
        self.start = Some(start.checked_add(HOP as i64)?);
        Some(())
    }

    // Keep the overlap on an absolute sample grid across AU boundaries.
    // The decoder reads ahead by one hop. Zero padding never reaches the caller.
    pub fn render(&mut self, start: i64, stereo: &[f32], out: &mut Vec<f32>) -> Option<()> {
        if stereo.len() % 2 != 0 {
            return None;
        }
        if self.start.is_none() {
            let pad = HOP + start.rem_euclid(HOP as i64) as usize;
            self.start = Some(start.checked_sub(pad as i64)?);
            self.received = start;
            self.emitted = start;
            self.input.resize(pad, C::default());
        }
        if start != self.received {
            return None;
        }
        self.received = start.checked_add((stereo.len() / 2) as i64)?;
        for pair in stereo.chunks_exact(2) {
            self.input.push(C::new(pair[0], pair[1]));
            if self.input.len() == N {
                self.hop(out)?;
            }
        }
        Some(())
    }
    pub fn finish(&mut self, out: &mut Vec<f32>) -> Option<()> {
        if self.start.is_some() {
            while self.emitted < self.received {
                self.input.resize(N, C::default());
                self.hop(out)?;
            }
        }
        Some(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn test_signal(length: usize) -> Vec<f32> {
        let mut seed = 42u32;
        (0..length * 2)
            .map(|_| {
                seed = seed.wrapping_mul(1664525).wrapping_add(1013904223);
                (seed as i32 as f32) / 2147483648.
            })
            .collect()
    }

    fn render(source: &[f32], wide: bool, chunk: usize, start: i64) -> Vec<f32> {
        let mut e = Estimate::new(wide);
        e.control(start, true);
        let mut out = vec![];
        for (i, s) in source.chunks(chunk * 2).enumerate() {
            e.render(start + (i * chunk) as i64, s, &mut out).unwrap();
        }
        e.finish(&mut out).unwrap();
        out
    }

    #[test]
    fn exact_timeline_and_stereo_fold() {
        for wide in [false, true] {
            let channels = if wide { 16 } else { 12 };
            for len in [1, 255, 256, 511, 512, 2000, 2048, 8193] {
                let signal = test_signal(len);
                let whole = render(&signal, wide, len, 137);
                assert_eq!(whole.len(), len * channels);
                assert_eq!(whole, render(&signal, wide, 113, 137));
                for (i, d) in whole.chunks_exact(channels).enumerate() {
                    assert_eq!(d[3], 0.);
                    for c in 0..2 {
                        let fold = d[c]
                            + FRAC_1_SQRT_2 * (d[2] + d[4 + c..].iter().step_by(2).sum::<f32>());
                        assert!((fold - signal[2 * i + c]).abs() < 1e-6);
                    }
                }
                if len > 8000 {
                    for c in 4..channels {
                        assert!(whole.chunks_exact(channels).any(|d| d[c].abs() > 0.01));
                    }
                }
            }
        }
    }

    #[test]
    fn dependent_ims_markers_outlive_the_codec_preroll() {
        use crate::{Format, Unit, preroll_start};

        // Every audio unit can be decoded independently. Only the first
        // spatial control is independent, well over a second before the seek.
        let units: Vec<_> = (0..64)
            .map(|i| Unit {
                offset: i,
                size: 1,
                start: i * 2048,
                sync: true,
            })
            .collect();
        let target = 51 * 2048 + 123;
        let format = Format {
            rate: 48000,
            ims: 3,
            scene_channels: 16,
            ..Format::default()
        };
        let pcm = test_signal(units.len() * 2048);
        let history = |first: usize| {
            let mut estimate = Estimate::new(true);
            let mut out = Vec::new();
            for (index, unit) in units.iter().enumerate().skip(first) {
                estimate.control(unit.start as i64, index == 0);
                let pair = &pcm[index * 4096..(index + 1) * 4096];
                estimate.render(unit.start as i64, pair, &mut out).unwrap();
            }
            estimate.finish(&mut out).unwrap();
            let offset = (target - units[first].start) as usize * 16;
            out[offset..offset + 512 * 16].to_vec()
        };
        let first = preroll_start(&units, format, true, target, |_| Some(true)).unwrap();
        let reference = history(0);
        assert!(reference.chunks_exact(16).any(|d| d[6].abs() > 0.001));
        assert_eq!(history(first), reference);
        let compatible = Format {
            ims: 2,
            mask: 3,
            scene_channels: 0,
            ..format
        };
        let sync = preroll_start(&units, compatible, false, target, |_| Some(true)).unwrap();
        assert!(sync > 0);
        assert_ne!(history(sync), reference);
    }

    #[test]
    fn independent_anchor_recovery() {
        let mut e = Estimate::new(true);
        for (t, key) in [
            (0, false),
            (4096, true),
            (8192, false),
            (21000, false),
            (34000, true),
        ] {
            e.control(t, key);
        }
        let mut out = vec![];
        e.render(0, &test_signal(40960), &mut out).unwrap();
        e.finish(&mut out).unwrap();
        for (i, d) in out.chunks_exact(16).enumerate() {
            if i < 4096 || (29000..34000).contains(&i) {
                assert!(d[2..].iter().all(|s| s.abs() < 1e-6));
            }
        }
        for i in [6000, 14000, 37000] {
            assert!(
                out[16 * i..16 * (i + 256)]
                    .chunks_exact(16)
                    .any(|s| s[6].abs() > 0.01)
            );
        }
    }

    #[test]
    fn coherent_sources_stay_compact() {
        for mode in 0..4 {
            let mut s = vec![];
            for i in 0..8192 {
                let phase = 2. * PI * 32. * i as f32 / N as f32;
                let l = phase.sin();
                let r = match mode {
                    0 => 0.,
                    1 => l,
                    2 => -l,
                    _ => phase.cos(),
                };
                s.extend([l, r]);
            }
            let out = render(&s, false, 257, 0);
            let range = &out[12 * 4096..12 * 7680];
            let peak = range
                .chunks_exact(12)
                .flat_map(|d| d[4..].iter())
                .fold(0f32, |p, x| p.max(x.abs()));
            assert!(peak < 0.003, "mode={mode} surround peak={peak}");
            assert_eq!(range.chunks_exact(12).any(|d| d[2].abs() > 0.1), mode == 1);
        }
    }
}
