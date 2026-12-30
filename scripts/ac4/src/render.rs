// SPDX-License-Identifier: GPL-3.0-or-later
// Full A-JOC scene to a labelled 7.1.4 or 9.1.6 bus. All mixing is on the decode worker.
use macindecode_ac4_scene::*;
use std::collections::HashMap;

// L R C LFE BL BR SL SR TFL TFR TBL TBR, then WL WR TML TMR on 9.1.6.
const N: usize = 16;
type Gains = [f32; N];
const ZERO: Gains = [0.; N];

fn split(p: f32) -> (f32, f32) {
    ((1. - p) * 0.5, (1. + p) * 0.5)
}

// Separable constant-power panning on the normalized room cube. Keep the centre
// speaker on the screen and low frequencies on the separate LFE element.
fn pan(
    x: f32,
    y: f32,
    z: f32,
    size: [f32; 3],
    zone: u8,
    snap: bool,
    gain: f32,
    wide: bool,
) -> Option<Gains> {
    if ![x, y, z, gain, size[0], size[1], size[2]]
        .iter()
        .all(|v| v.is_finite())
    {
        return None;
    }
    let [sx, sy, sz] = size.map(|v| v.clamp(0., 1.));
    let (l, r) = split(x);
    let (back, front) = split(y);
    let top = z.clamp(0., 1.);
    let floor = 1. - top;
    let mut weights = [
        (-x).max(0.) * y.max(0.) * floor,
        x.max(0.) * y.max(0.) * floor,
        (1. - x.abs()) * y.max(0.) * floor,
        0.,
        l * (-y).max(0.) * floor,
        r * (-y).max(0.) * floor,
        l * (1. - y.abs()) * floor,
        r * (1. - y.abs()) * floor,
        l * front * top,
        r * front * top,
        l * back * top,
        r * back * top,
        0.,
        0.,
        0.,
        0.,
    ];
    // Spread along the requested axes without sending signal to the LFE.
    for (a, b, s) in [
        (0, 1, sx),
        (4, 5, sx),
        (6, 7, sx),
        (8, 9, sx),
        (10, 11, sx),
        (0, 4, sy),
        (1, 5, sy),
        (8, 10, sy),
        (9, 11, sy),
        (0, 8, sz),
        (1, 9, sz),
        (4, 10, sz),
        (5, 11, sz),
    ] {
        let delta = (weights[a] - weights[b]) * s * 0.5;
        weights[a] -= delta;
        weights[b] += delta;
    }
    let spread = weights[2] * sx;
    weights[2] -= spread;
    weights[0] += spread * 0.5;
    weights[1] += spread * 0.5;
    // ETSI TS 103 190-2 table 104. Project excluded positions onto the
    // nearest available row, preserving left/right, rather than losing a voice.
    let (a, b, c) = match zone {
        0 => (1., 1., 1.),
        1 => (1., 0., 1.),
        2 => (1., 1., 0.),
        3 => (0., 1., 0.),
        4 | 6 => (1., 0., 0.),
        5 => (0., 1., 1.),
        _ => return None,
    };
    let tf = if matches!(zone, 0..=2 | 6) { 1. } else { 0. };
    let tr = if matches!(zone, 0..=2) { 1. } else { 0. };
    let allowed = [
        a,
        a,
        if zone == 5 { 0. } else { 1. },
        0.,
        b,
        b,
        c,
        c,
        tf,
        tf,
        tr,
        tr,
    ];
    for i in 0..allowed.len() {
        weights[i] *= allowed[i];
    }
    if weights.iter().sum::<f32>() == 0. {
        match zone {
            3 if y >= 0. => weights[2] = 1.,
            1 | 5 => {
                weights[6] = l;
                weights[7] = r;
            }
            2 | 3 if y < 0. => {
                weights[4] = l;
                weights[5] = r;
            }
            _ => {
                weights[0] = l;
                weights[1] = r;
            }
        }
    }
    // A wide or top-middle speaker lies between two anchors. Transfer
    // only the power they share, before snapping or ramp interpolation.
    if wide {
        for (a, b, mid) in [(0, 6, 12), (1, 7, 13), (8, 10, 14), (9, 11, 15)] {
            let shared = weights[a].min(weights[b]).max(0.);
            weights[a] -= shared;
            weights[b] -= shared;
            weights[mid] = 2. * shared;
        }
    }
    if snap {
        let mut best = 0;
        for i in 1..N {
            if weights[i] > weights[best] {
                best = i;
            }
        }
        weights = ZERO;
        weights[best] = 1.;
    }
    let sum: f32 = weights.iter().sum();
    Some(weights.map(|v| (v.max(0.) / sum).sqrt() * gain))
}

fn target(state: Option<SceneObjectState>, lfe: bool, wide: bool) -> Option<Gains> {
    let Some(state) = state else {
        // The LFE has a fixed destination. Its filter can produce samples in
        // the preroll frame before the first object metadata arrives.
        let mut out = ZERO;
        if lfe {
            out[3] = 1.;
        }
        return Some(out);
    };
    if !state.metadata_active() {
        return Some(ZERO);
    }
    if !state.semantic_complete(SemanticScope::Spatial) {
        return None;
    }
    let gain = state.linear_gain().unwrap_or(1.);
    if lfe {
        let mut out = ZERO;
        out[3] = gain;
        return Some(out);
    }
    let p = state.position()?;
    let mut extent = match state.extent() {
        Some(ObjectExtent::Uniform(w)) => [w; 3],
        Some(ObjectExtent::Cartesian { x, y, z }) => [x, y, z],
        _ => [0.; 3],
    };
    let zone = state.zone();
    let elevated = zone.is_none_or(|z| z.elevation());
    if !elevated {
        extent[2] = 0.;
    }
    pan(
        p.x(),
        p.y(),
        if elevated { p.z() } else { 0. },
        extent,
        zone.map_or(0, |z| z.mask()),
        zone.is_some_and(|z| z.snap()),
        gain,
        wide,
    )
}

#[derive(Clone, Default)]
struct Ramp {
    current: Gains,
    end: Gains,
    remaining: u32,
}
impl Ramp {
    fn set(&mut self, end: Gains, duration: u32) {
        self.end = end;
        self.remaining = duration;
        if duration == 0 {
            self.current = end;
        }
    }
    fn step(&mut self) -> Gains {
        if self.remaining > 0 {
            // Interpolate power so that a voice crossing between disjoint
            // speakers does not dip by 3 dB at the midpoint.
            for i in 0..N {
                let power = self.current[i] * self.current[i];
                let goal = self.end[i] * self.end[i];
                self.current[i] = (power + (goal - power) / self.remaining as f32)
                    .max(0.)
                    .sqrt();
            }
            self.remaining -= 1;
            if self.remaining == 0 {
                self.current = self.end;
            }
        }
        self.current
    }
}

#[derive(Default)]
pub struct Renderer {
    ramps: HashMap<SceneElementId, Ramp>,
}
impl Renderer {
    pub fn render(
        &mut self,
        frame: Ac4SceneFrame<'_>,
        wide: bool,
        out: &mut Vec<f32>,
    ) -> Option<()> {
        let count = frame.timeline().duration_samples() as usize;
        if !(1..=16384).contains(&count) || frame.objects().is_empty() {
            return None;
        }
        if frame.diagnostics().configuration_changed() || frame.diagnostics().discontinuity() {
            self.ramps.clear();
        }
        let channels = if wide { 16 } else { 12 };
        let base = out.len();
        out.resize(base + count * channels, 0.);
        let dst = &mut out[base..];
        let mut next = HashMap::new();
        let mut mix = |id: SceneElementId,
                       initial: Option<SceneObjectState>,
                       mono: &[f32],
                       lfe: bool|
         -> Option<()> {
            if mono.len() != count {
                return None;
            }
            let mut ramp = self.ramps.remove(&id).unwrap_or_default();
            let start = target(initial, lfe, wide)?;
            if ramp.end != start {
                ramp.set(start, 0);
            }
            let mut changes = frame
                .metadata_updates()
                .iter()
                .filter(|u| u.element_id() == id)
                .peekable();
            let mut known = lfe || initial.is_some();
            for (i, &s) in mono.iter().enumerate() {
                while let Some(update) = changes.next_if(|u| u.offset_samples() as usize == i) {
                    let end = target(Some(update.state()), lfe, wide)?;
                    if end != ramp.end {
                        ramp.set(end, update.ramp_duration_samples());
                    }
                    known = true;
                }
                // Preroll can contain empty planes before the first timed metadata.
                if !known && s != 0. {
                    return None;
                }
                let g = ramp.step();
                for (v, w) in dst[i * channels..(i + 1) * channels].iter_mut().zip(g) {
                    *v += s * w;
                }
            }
            if changes.next().is_some() || next.insert(id, ramp).is_some() {
                return None;
            }
            Some(())
        };
        for obj in frame.objects() {
            let [plane] = obj.pcm().planes() else {
                return None;
            };
            mix(
                obj.element_id(),
                obj.initial_state(),
                plane.samples(),
                false,
            )?;
        }
        for bed in frame.beds() {
            let [component] = bed.components() else {
                return None;
            };
            if bed.kind() != BedKind::AjocLfe || component.speaker() != SpeakerLabel::Lfe {
                return None;
            }
            mix(
                bed.element_id(),
                bed.initial_state(),
                component.plane().samples(),
                true,
            )?;
        }
        if !dst.iter().all(|s| s.is_finite()) {
            return None;
        }
        self.ramps = next;
        Some(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn anchors_and_energy() {
        for (x, y, z, ch) in [
            (-1., 1., 0., 0),
            (0., 1., 0., 2),
            (1., 0., 0., 7),
            (-1., -1., 0., 4),
            (1., -1., 1., 11),
            (-1., 1., 1., 8),
        ] {
            let gains = pan(x, y, z, [0.; 3], 0, false, 1., false).unwrap();
            assert_eq!(gains[ch], 1.);
        }
        for zone in 0..=6 {
            for snap in [false, true] {
                for i in -10..=10 {
                    let p = i as f32 / 10.;
                    let g = pan(p, -p, p.abs(), [0.3, 0.5, 0.2], zone, snap, 0.75, false).unwrap();
                    assert_eq!(g[3], 0.);
                    assert!((g.iter().map(|v| v * v).sum::<f32>() - 0.5625).abs() < 1e-5);
                    if snap {
                        assert_eq!(g.iter().filter(|&&v| v != 0.).count(), 1);
                    }
                    if zone == 4 {
                        assert_eq!(&g[3..], &[0.; N - 3]);
                    }
                }
            }
        }
        assert!(pan(f32::NAN, 0., 0., [0.; 3], 0, false, 1., false).is_none());
    }
    #[test]
    fn ramp_retarget() {
        let mut r = Ramp::default();
        r.set([1.; N], 4);
        assert_eq!(r.step()[0], 0.5);
        assert!((r.step()[0] - 0.5_f32.sqrt()).abs() < 1e-6);
        r.set(ZERO, 2);
        assert!((r.step()[0] - 0.5).abs() < 1e-6);
        assert_eq!(r.step()[0], 0.);
        assert_eq!(r.step()[0], 0.);
    }
}

#[cfg(test)]
#[test]
fn wide_and_top_middle_anchors() {
    for (p, index) in [
        ([-1., 0.5, 0.], 12),
        ([1., 0.5, 0.], 13),
        ([-1., 0., 1.], 14),
        ([1., 0., 1.], 15),
    ] {
        let [x, y, z] = p;
        let g = pan(x, y, z, [0.; 3], 0, false, 1., true).unwrap();
        assert_eq!(g[index], 1.);
        assert_eq!(g.iter().sum::<f32>(), 1.);
        for zone in 0..=6 {
            let g = pan(x, y, z, [0.3, 0.2, 0.4], zone, false, 1., true).unwrap();
            assert!((g.iter().map(|v| v * v).sum::<f32>() - 1.).abs() < 1e-5);
            assert_eq!(g[3], 0.);
        }
    }
}
