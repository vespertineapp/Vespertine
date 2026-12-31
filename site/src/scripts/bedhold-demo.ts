// The Bedhold demo timeline (src/components/BedholdDemo.astro): a scrubber over the measured levels, a dot for where
// the sound sits, and the playhead following the optional audio. The audio only plays when the visitor presses play.
// Without JavaScript the figure is complete and static; with reduced motion nothing animates on its own.
import demo from '../data/bedhold-demo.json';

const fmt = (db: number) => `${db.toFixed(1).replace('-', '−')} dBFS`;
const segment = (s: number) => (s < demo.fault ? 'objects' : s < demo.back ? 'bed' : 'objects');
const where = (p: number) => (p < 0.4 ? 'left' : p > 0.6 ? 'right' : 'center');

for (const fig of document.querySelectorAll<HTMLElement>('[data-bh-demo]')) {
  const scrub = fig.querySelector<HTMLInputElement>('.bh-scrub')!;
  const head = fig.querySelector<HTMLElement>('.bh-playhead')!;
  const dot = fig.querySelector<HTMLElement>('.bh-dot')!;
  const readout = fig.querySelector<HTMLElement>('.bh-readout')!;
  const audio = fig.querySelector<HTMLAudioElement>('audio');
  const n = demo.left.length;

  const show = (i: number) => {
    i = Math.max(0, Math.min(n - 1, Math.round(i)));
    const s = i / 100;
    const seg = segment(s);
    head.style.setProperty('--t', String((i + 0.5) / n));
    dot.style.setProperty('--x', String(demo.place[i]));
    scrub.value = String(i);
    const text = `${s.toFixed(2)} s, ${seg === 'bed' ? 'on the bed' : 'on objects'}, sound ${where(demo.place[i])}`;
    scrub.setAttribute('aria-valuetext', `${text}. Left ${fmt(demo.left[i])}, right ${fmt(demo.right[i])}`);
    readout.innerHTML = `<b>${s.toFixed(2)} s</b><span class="seg">${seg === 'bed' ? 'Bed' : 'Objects'}</span><span>Left ${fmt(demo.left[i])}</span><span>Right ${fmt(demo.right[i])}</span><span>Sound ${where(demo.place[i])}</span>`;
  };

  scrub.addEventListener('input', () => {
    const i = Number(scrub.value);
    show(i);
    if (audio && audio.readyState > 0) audio.currentTime = i / 100;
  });

  if (audio) {
    let raf = 0;
    const follow = () => {
      show(audio.currentTime * 100);
      if (!audio.paused && !audio.ended) raf = requestAnimationFrame(follow);
    };
    audio.addEventListener('play', () => { cancelAnimationFrame(raf); raf = requestAnimationFrame(follow); });
    audio.addEventListener('seeked', () => show(audio.currentTime * 100));
    audio.addEventListener('pause', () => cancelAnimationFrame(raf));
    audio.addEventListener('ended', () => { cancelAnimationFrame(raf); show(n - 1); });
  }

  show(0);
  fig.dataset.ready = '';

  // Draw the two lines in once, when the figure first comes into view (motion only; the CSS checks the preference).
  if (document.documentElement.classList.contains('motion') && 'IntersectionObserver' in window) {
    const box = fig.getBoundingClientRect();
    if (box.top > innerHeight) {
      fig.dataset.armed = '';
      const io = new IntersectionObserver((entries) => {
        if (entries.some((e) => e.isIntersecting)) {
          fig.classList.add('is-in');
          io.disconnect();
        }
      }, { threshold: 0.35 });
      io.observe(fig);
    }
  }
}
