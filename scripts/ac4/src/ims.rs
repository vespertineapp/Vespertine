// SPDX-License-Identifier: GPL-3.0-or-later
// Experimental IMS speaker estimate. ID 18 supplies the control clock. Its
// coefficient coding is unknown. Estimate directionality from Lo/Ro itself.
// All state belongs to one presentation on the decode worker.
use std::collections::BTreeSet;
use std::f32::consts::{FRAC_1_SQRT_2, TAU};

const BANDS: usize = 6;
type Pair = [f32; 2];

#[derive(Default)]
struct Band {
    ll: f32,
    rr: f32,
    lr: f32,
    center: f32,
    ambient: f32,
}

impl Band {
    fn route(&mut self, [l, r]: Pair, high: f32, enabled: bool, dst: &mut [f32]) {
        // 20 ms covariance. For a balanced coherent source the normalised
        // cross-power is one. A one-sided source has no diffuse component.
        let alpha = 1. / 960.;
        self.ll += alpha * (l * l - self.ll);
        self.rr += alpha * (r * r - self.rr);
        self.lr += alpha * (l * r - self.lr);
        let total = self.ll + self.rr + 1e-12;
        let common = (2. * self.lr / total).clamp(0., 1.);
        let diffuse =
            (4. * (self.ll * self.rr - self.lr * self.lr).max(0.) / (total * total)).clamp(0., 1.);
        let (c, a) = if enabled {
            (0.66 * common * common, 0.54 * diffuse)
        } else {
            (0., 0.)
        };
        // Slew the matrix over ~10 ms, including loss and recovery of control.
        self.center += (c - self.center) / 480.;
        self.ambient += (a - self.ambient) / 480.;
        let mid = (l + r) * 0.5 * self.center;
        dst[2] += mid * std::f32::consts::SQRT_2;
        for (side, s) in [l, r].into_iter().enumerate() {
            let residual = s - mid;
            let ambient = residual * self.ambient;
            let floor = ambient * (1. - high);
            dst[6 + side] += floor * 0.62;
            dst[4 + side] += floor * 0.38;
            dst[8 + side] += ambient * high * 0.45;
            dst[10 + side] += ambient * high * 0.55;
            // Complementary front path. The defined -3 dB stereo matrix
            // sums to the input even while steering or crossing a boundary.
            dst[side] += residual - ambient * FRAC_1_SQRT_2;
        }
    }
}

pub struct Estimate {
    pending: BTreeSet<i64>,
    until: i64,
    alpha: [f32; BANDS - 1],
    low: [Pair; BANDS - 1],
    bands: [Band; BANDS],
}

impl Default for Estimate {
    fn default() -> Self {
        Self {
            pending: BTreeSet::new(),
            until: i64::MIN,
            alpha: [140., 450., 1300., 3600., 8000.].map(|f| 1. - (-TAU * f / 48000.).exp()),
            low: Default::default(),
            bands: Default::default(),
        }
    }
}

impl Estimate {
    pub fn control(&mut self, start: i64) {
        // Bound even malicious future offsets. Stale controls fade to stereo.
        if self.pending.len() < 64 {
            self.pending.insert(start);
        }
    }
    pub fn render(&mut self, start: i64, stereo: &[f32], out: &mut Vec<f32>) -> Option<()> {
        let base = out.len();
        out.resize(base + stereo.len() * 6, 0.);
        for (i, (s, dst)) in stereo
            .chunks_exact(2)
            .zip(out[base..].chunks_exact_mut(12))
            .enumerate()
        {
            let now = start.checked_add(i as i64)?;
            while let Some(&at) = self.pending.first() {
                if at > now {
                    break;
                }
                self.pending.pop_first();
                // Permit two 4096-sample updates with a small timing margin.
                self.until = at.saturating_add(9600);
            }
            let enabled = now < self.until;
            let mut previous = [0.; 2];
            // Complementary differences telescope. Bass stays on the original
            // pair. No synthetic LFE or delay, and no inferred vertical objects.
            for (b, band) in self.bands.iter_mut().enumerate() {
                let mut x = [s[0], s[1]];
                if b < BANDS - 1 {
                    for ch in 0..2 {
                        self.low[b][ch] += self.alpha[b] * (s[ch] - self.low[b][ch]);
                    }
                    x = self.low[b];
                }
                if b == 0 {
                    dst[..2].copy_from_slice(&x);
                } else {
                    band.route(
                        [x[0] - previous[0], x[1] - previous[1]],
                        [0., 0., 0.10, 0.24, 0.40, 0.50][b],
                        enabled,
                        dst,
                    );
                }
                previous = x;
            }
            if !dst.iter().all(|v| v.is_finite()) {
                return None;
            }
        }
        Some(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn fold_and_control_clock() {
        let mut e = Estimate::default();
        let mut stereo = Vec::new();
        for i in 0..24000 {
            stereo.push((i as f32 * 0.37).sin());
            stereo.push((i as f32 * 0.43).cos());
        }
        e.control(4096);
        let mut out = Vec::new();
        e.render(0, &stereo[..4000], &mut out).unwrap();
        e.render(2000, &stereo[4000..], &mut out).unwrap();
        for (i, d) in out.chunks_exact(12).enumerate() {
            assert_eq!(d[3], 0.);
            for c in 0..2 {
                let fold =
                    d[c] + FRAC_1_SQRT_2 * (d[2] + d[4 + c] + d[6 + c] + d[8 + c] + d[10 + c]);
                assert!((fold - stereo[2 * i + c]).abs() < 1e-6);
            }
            if i < 4096 || i > 23000 {
                assert!(d[2..].iter().all(|x| x.abs() < 1e-6));
            }
        }
        for ch in 4..12 {
            assert!(out.chunks_exact(12).any(|d| d[ch].abs() > 0.01));
        }
    }
    #[test]
    fn mono_and_hard_left() {
        for right in [0., 1.] {
            let mut e = Estimate::default();
            e.control(0);
            let mut out = Vec::new();
            for i in 0..8192 {
                let x = (i as f32 * 0.4).sin();
                e.render(i, &[x, x * right], &mut out).unwrap();
            }
            assert!(
                out.chunks_exact(12)
                    .all(|d| d[3..].iter().all(|&v| v == 0.))
            );
            assert_eq!(out.chunks_exact(12).any(|d| d[2].abs() > 0.1), right == 1.);
        }
    }
}
