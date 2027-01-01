// The words of the English-only technology pages: /technology/, /technology/bedhold/ and /technology/ac-4-decoder/.
// Recording measurements are from the 0.1.0 project reports. API and container support describe current source.
// Keep these two kinds of evidence separate when updating the pages.
// Strings are trusted HTML. Listed in guides.ts (one spread), so the sitemap, llms.txt and the English footer read them.
import { links } from './app';
import type { Guide } from './guides';
import { markdownish } from '../lib/text';

/**
 * Release day: set to true when the Vespertine with Bedhold is out. Every page, the English home page line and
 * llms.txt read `bedholdStatus`, so this is the only change needed.
 */
export const BEDHOLD_IN_RELEASED_APP = false;
export const bedholdStatus = BEDHOLD_IN_RELEASED_APP
  ? { short: 'In Vespertine 1.5', long: 'Bedhold is part of Vespertine since version 1.5.' }
  : { short: 'Arrives in Vespertine 1.5', long: 'Bedhold arrives in Vespertine 1.5. The version you can download today does not include it yet.' };

export const repos = {
  bedhold: 'https://github.com/vespertineapp/bedhold',
  ac4: 'https://github.com/vespertineapp/ac4-decoder',
};
const bh = (p: string) => `${repos.bedhold}/blob/main/${p}`;
const ac = (p: string) => `${repos.ac4}/blob/main/${p}`;

export const techPaths = {
  index: '/technology/',
  bedhold: '/technology/bedhold/',
  ac4: '/technology/ac-4-decoder/',
};

/** The pages, for guides.ts: the hub in the footer, the two project pages in the sitemap and llms.txt only. */
export const techGuides: Guide[] = [
  {
    path: techPaths.index,
    updated: '2027-01-01',
    linkText: 'Technology · Bedhold and Stageweft',
    summary: 'two open-source audio projects from Vespertine, Bedhold for object audio recovery and Stageweft for AC-4 decoding',
  },
  {
    path: techPaths.bedhold,
    updated: '2027-01-01',
    linkText: `BedHold™ recovery for object audio (${bedholdStatus.short})`,
    summary: 'a measured demo of the switch to the channel bed when object data is damaged, with results, limits and code for players',
    footer: false,
  },
  {
    path: techPaths.ac4,
    updated: '2027-01-01',
    linkText: 'Stageweft, an open-source AC-4 decoder',
    summary: 'an independent AC-4 decoder and speaker renderer (GPL-3.0-or-later), with a quick start, C and Swift examples, measurements and limits',
    footer: false,
  },
];

/** One line on the English home page, under the formats table (English only, like the footer's guide links). */
export const techHomeLine = `<a href="${techPaths.bedhold}">BedHold™</a> keeps Atmos music playing on its channel bed when the object data is damaged (${bedholdStatus.short.replace(/^\S/, (c) => c.toLowerCase())}). Source builds can also use <a href="${techPaths.ac4}">Stageweft</a>, Vespertine’s independent AC-4 decoder and speaker renderer. <a href="${techPaths.index}">Explore both open-source <span class="nowrap">projects <span aria-hidden="true">→</span></span></a>`;

/** After the AC-4 blog post (outside its approved words, which stay as they are in ac4-post.ts). */
export const techPostAside = `Since this post, the developer of Vespertine has published <a href="${techPaths.ac4}">Stageweft</a>, an independent AC-4 decoder, and <a href="${techPaths.bedhold}">BedHold™</a>, which keeps object audio playing on the channel bed when position data is damaged. ${bedholdStatus.long} The download uses MacinDecode-AC4-Core. A listener heard each decoded AC-4 5.1 channel at the right speaker on the Onkyo TX-NR717. See the <a href="${links.receivers}">prerelease HDMI results</a>. <a href="${techPaths.index}">About both projects</a>.`;

const ac4Status = `<strong>The Vespertine download uses MacinDecode-AC4-Core.</strong> See the <a href="${links.notices}">decoder credits</a>. You can enable Stageweft when you <a href="https://github.com/vespertineapp/Vespertine/blob/main/docs/DEVELOPMENT.md#stageweft">build Vespertine from source</a>.`;

const playbackCheck = `In a 1.5 test build with Stageweft, Vespertine played <a href="${links.receivers}#switching-tracks-and-seeking">22 AC-4 stereo tracks through a Pioneer SC-81 over HDMI</a>. It reported zero underruns at startup and after 44 seeks. The receiver was muted. This check measured playback continuity. The separate Onkyo listening check used the decoder in the public download.`;

/** Under each technology page. */
export const techTrademarks = {
  bedhold: 'Dolby, Dolby Atmos, Dolby TrueHD and Dolby Digital Plus are trademarks of Dolby Laboratories. Vespertine is independent of Dolby Laboratories and is not affiliated with, certified, licensed or endorsed by Dolby. Bedhold is not a Dolby technology.',
  ac4: 'Dolby, Dolby Atmos and AC-4 are trademarks of Dolby Laboratories. Stageweft is independent of Dolby and is not affiliated with, certified, licensed or endorsed by Dolby. Implementing a published standard does not grant patent rights. Check your own position before using or distributing the software.',
  both: 'Dolby, Dolby Atmos, Dolby TrueHD, Dolby Digital Plus and AC-4 are trademarks of Dolby Laboratories. Vespertine and both projects are independent of Dolby and are not affiliated with, certified, licensed or endorsed by Dolby. Implementing a published standard does not grant patent rights.',
};

export const hub = {
  path: techPaths.index,
  title: 'Bedhold and Stageweft · Vespertine technology',
  description: 'Explore two open-source projects made for Vespertine. Bedhold keeps object audio playing when position data is damaged. Stageweft decodes AC-4 music and broadcasts.',
  crumb: 'Technology',
  ogAlt: 'Two open-source projects from Vespertine for object audio recovery and AC-4 decoding.',
  eyebrow: 'Technology',
  h1: 'Made for Vespertine. Open to every player.',
  lede: 'Two pieces of audio technology came out of building Vespertine. Both are open source on GitHub, with their tests, their measurements and their limits written down.',
  bedhold: {
    meta: 'C11 · Swift · Apache 2.0',
    text: `When the data that places Dolby Atmos sounds in the room is damaged, most of the music is still there, in the stream’s own channel mix: the <strong>bed</strong>. Bedhold fades to that mix at the same sample position, in 5 milliseconds, at a level measured before the fault. When a fresh render passes a level check, it fades back.`,
    alt: 'Bedhold’s demo: two output levels that part as the sound drifts left, meet on the centered bed from 1 to 3 seconds, then part again as the sound returns on the right.',
  },
  ac4: {
    meta: 'C11 · C++20 · Swift · GPL-3.0-or-later',
    text: `Stageweft decodes AC-4 music and broadcasts. Choose a language, save a channel mix or place moving sounds on up to 16 speakers. In the original recording tests, <strong>73 selections from 50 files</strong> reproduced the decoder’s exact baseline byte for byte. That checks repeatability. Nobody has listened to the output yet, and there is no conformance certificate.`,
    alt: 'AC-4 packets become a presentation, then channel or object signals, then timed audio for each speaker.',
  },
  note: `${ac4Status} ${playbackCheck}`,
};

export const bedhold = {
  path: techPaths.bedhold,
  title: 'BedHold™: Dolby Atmos fallback to the bed when object metadata is damaged',
  description: 'When a Dolby Atmos stream’s object data is damaged, Bedhold fades to the intact channel bed at the same sample position and can fade back after a level check. Open source (Apache 2.0), in C11 and Swift, made for Vespertine.',
  crumb: 'BedHold™',
  ogAlt: 'BedHold™ by Vespertine: when object data is damaged, keep playing the channel bed. Open source, C11 and Swift, Apache 2.0.',
  eyebrow: 'Technology · Open source',
  lede: 'When the data that places Dolby Atmos sounds in the room is damaged, most of the music is still there. Bedhold keeps it playing.',
  joke: 'The ™ is mostly a joke. The engineering isn’t.',
  problem: {
    title: 'Two mixes, one stream.',
    paragraphs: [
      `An object mix carries its sounds with data that says where each one belongs in the room. The same stream may also carry an intact channel mix of the music, called the <strong>bed</strong>.`,
      `If the placement data is damaged, a player can’t put the objects anywhere. Going silent throws away a song that is mostly still there. Bedhold hands playback to the bed instead, without a jump in time or a jump in level, and hands it back when the objects can be trusted again.`,
    ],
  },
  does: {
    title: 'Fade to the bed. Come back only when it checks out.',
    items: [
      `<strong>Same moment.</strong> It pairs the rendered scene and the bed frame by frame, on one sample clock, so a fault preserves source positions: the bed picks up at the same sample.`,
      `<strong>The fade ends at the fault.</strong> It keeps the last 240 good pairs, so the 5 millisecond fade to the bed can finish at the missing frame.`,
      `<strong>Same loudness.</strong> The bed plays at a gain measured from both mixes before the fault, kept between 0.5 and 2.`,
      `<strong>A checked return.</strong> After a fresh render warms up, a 138 millisecond level check decides whether to fade back. A quiet passage can postpone it. By default, a fault after a return stays on channels.`,
      `<strong>More than one return.</strong> With retries on, a track gets three attempts to come back. Each later one needs a second on channels and a closer match. Vespertine 1.5 uses this.`,
      `<strong>Safe in an audio path.</strong> One allocation when it is created. No allocation, locks or files while it processes.`,
    ],
    prior: `Switching to a compatible mix when an extension fails isn’t new: <a href="https://ffmpeg.org/doxygen/trunk/dcadec_8c_source.html">FFmpeg’s DTS decoder</a> does it, for example. Bedhold is one careful way to do it for object audio, with the method, the tests and the measurements published. Know of earlier work? The project <a href="${bh('CONTRIBUTING.md')}#earlier-examples">would like to credit it</a>.`,
  },
  demo: {
    title: 'Four seconds, measured.',
    lead: `This is the project’s own demo, <code>make demo</code>: a synthetic 500 Hz test tone in stereo. The sound drifts to the left. At <strong>1 second</strong> the player reports a fault and Bedhold fades to a centered bed. At <strong>3 seconds</strong> a fresh render passes the check and the sound comes back, now on the right. The lines are each output channel’s level every 10 ms, measured from the demo’s output file.`,
    caption: 'Measured from <code>build/demo/out.wav</code>: RMS level of each channel over 480 frames (10 ms), in dBFS, as the project’s plot script measures it. Bed gain measured by Bedhold: 1.25.',
    audio: 'The same output file, compressed to AAC. A plain test tone: turn your volume down first. It plays only when you press play.',
  },
  measured: {
    title: 'What was measured, and what wasn’t.',
    lead: `From the project’s <a href="${bh('docs/measurements.md')}">measurements</a>. The library tests use synthetic signals only. The player figures come from Vespertine’s own tests on deliberately damaged copies.`,
    facts: [
      ['Library tests', `4,825 timelines in the C suite, including all 4,096 allowed block sizes in mono, and layouts up to 24 channels. Stateful fuzzing: 512 seeds, 41,472 calls.`],
      ['Coverage', `232 of 232 lines, 16 of 16 functions and 219 of 222 branch outcomes in <code>bedhold.c</code>.`],
      ['Matches the player', `All 37 damaged copies matched Vespertine’s own recovery sample for sample, fades included.`],
      ['Cost', `0.382 ms of CPU per second of stereo audio while on objects, 1.034 ms at 12 channels, on an Apple silicon Mac.`],
      ['Memory', `One allocation: 171,656 bytes requested for stereo, 1,029,256 for 12 channels.`],
      ['Returns', `In Vespertine’s tests, <strong>25 of 37</strong> damaged copies returned to objects and <strong>12 stayed on channels</strong>.`],
      ['Repeated damage', `On three-minute tracks with five faults spread out, retries raised time on objects from about <strong>54 to 130 seconds</strong>. Every return matched the clean render after the fade.`],
      ['Loudness', `With the frozen gain, drift from the clean render reached <strong>0.62 LU</strong> over ten seconds (Dolby Digital Plus 7.1.4, repeated material).`],
    ] as [string, string][],
    limits: [
      'Bedhold can’t repair a damaged bed, detect a missed update or check that objects are in the right place.',
      'It needs both mixes. A stream without an intact bed gives it nothing to fall back on.',
      '<strong>Nobody has done a listening test.</strong> Timing, level and sample comparisons can’t establish what you would hear.',
    ],
  },
  use: {
    title: 'Use it in your player.',
    lead: `Feed both mixes as interleaved floats in the same speaker order. Your player checks integrity and reports faults; Bedhold does the handoff. Put it on the decode worker, before the playback queue. Both examples hold two stereo frames, then report a fault. The output is <code>(0.5, 0.5)</code> followed by <code>(1, 0)</code>.`,
    c: `Run <code>make -j 4</code>, include <code>bedhold.h</code> and link <code>build/libbedhold.a</code> and <code>-lm</code>. CMake, pkg-config and SwiftPM work too.`,
    swift: `Add the package from GitHub with Swift Package Manager.`,
    more: [
      { text: 'Player guide', href: bh('docs/integration.md') },
      { text: 'API', href: bh('docs/api.md') },
      { text: 'How it works', href: bh('docs/method.md') },
      { text: 'Measurements', href: bh('docs/measurements.md') },
    ],
  },
  license: {
    title: 'License and credit.',
    paragraphs: [
      `Apache License 2.0. Use Bedhold in open and closed players, and change it. When you ship it, include the <a href="${bh('LICENSE')}">license</a>, pass on the <a href="${bh('NOTICE')}">NOTICE</a> with your credits, and mark the files you changed.`,
    ],
    credit: 'Bedhold, by Alexander Szeremeta (Vespertine)',
  },
};

// From the Bedhold README, exactly ("Use it in a player").
export const bedholdC = `#include "bedhold.h"
#include <stdio.h>

int main(void)
{
    bh *track;
    if (bh_create(&track, 2, -1) != BH_OK) return 1;
    float bed[] = {0, 1, 1, 0}, scene[] = {1, 0, 0, 1}, out[4];
    size_t n;
    bh_error e = bh_process(track, BH_AUDIO, bed, 2, scene, 2, out, 2, &n);
    if (e == BH_OK)
        e = bh_process(track, BH_FAULT, NULL, 0, NULL, 0, out, 2, &n);
    if (e == BH_OK) {
        for (size_t i = 0; i < n; ++i)
            printf("%g %g\\n", out[2*i], out[2*i + 1]);
        e = bh_process(track, BH_END, NULL, 0, NULL, 0, out, 2, &n);
    }
    bh_destroy(track);
    return e != BH_OK;
}`;

export const bedholdSwift = `import Bedhold

let track = try Bedhold(channels: 2)
let bed: [Float] = [0, 1, 1, 0]
let scene: [Float] = [1, 0, 0, 1]
var output = [Float](repeating: 0, count: 4)
try output.withUnsafeMutableBufferPointer { out in
    try bed.withUnsafeBufferPointer { mix in
        try scene.withUnsafeBufferPointer { objects in
            _ = try track.process(.audio, bed: mix, scene: objects, into: out)
        }
    }
    let n = try track.process(.fault, into: out)
    print(Array(out.prefix(n * track.channels)))
    _ = try track.process(.end, into: out)
}`;

export const bedholdDemoCmd = `git clone https://github.com/vespertineapp/bedhold
cd bedhold
make -j 4 demo`;

export const ac4 = {
  path: techPaths.ac4,
  title: 'Stageweft · Open-source AC-4 decoder and speaker renderer',
  description: 'Stageweft decodes AC-4 music and broadcasts from raw streams, clear MP4 and MPEG-TS. Explore the C and Swift libraries, command line, measurements and limits.',
  crumb: 'Stageweft AC-4 decoder',
  ogAlt: 'An independent open-source AC-4 decoder with a C11 interface, C++20 engine, Swift package and command line.',
  eyebrow: 'Open-source AC-4 decoder',
  h1: 'Stageweft',
  lede: `Stageweft is an independent AC-4 decoder and speaker renderer built from the published ETSI TS 103 190 standard. Pick a language in a broadcast, save a channel mix as a float WAV or follow a sound from the center speaker to the ceiling.`,
  today: `${ac4Status} ${playbackCheck}`,
  what: {
    title: 'What it plays.',
    lead: 'Decoder paths describe the current source. The recording checks and measurements come from the original 0.1.0 report.',
    readerTest: `A separate <a href="${ac('spectral-tests/movie_reader.cpp')}">test with generated packets</a> simulates two MP4 files, one conventional and one fragmented. Each has a 4 GiB gap the reader can’t access. The test checks the audio sample by sample, including a silent lead-in, repeated passages and six seeks in each file.`,
    rows: [
      ['Containers', 'Raw AC-4, clear MP4 with fragments and edits, MPEG-TS by program and optional language or by PID', '47 MP4, 2 raw and 24 transport selections'],
      ['Channels', 'Mono, stereo, surround, wide and height modes. Stereo fold-down', '23 stereo, 39 six-channel and 6 twelve-column presentations, including 5.1.4 with silent rears'],
      ['Objects', 'Direct objects, beds and A-JOC to 5.1, 7.1.4 or 9.1.6 speakers', '5 presentations rendered to 7.1.4, plus an isolated move in two rooms'],
      ['Frame rate', 'All 14 header rate indices, including fractional clocks and 2,048-sample frames', '23.4375, 25, 29.97 and 50 fps at 48 kHz'],
      ['Access', 'Exact replay with optional checkpoints, or approximate pre-roll for previews', '219 exact rereads and 66 preview positions across ten pre-roll lengths'],
    ] as [string, string, string][],
  },
  close: {
    title: 'How close is it?',
    headline: [
      ['73', 'selections from 50 files reproduced the exact-mode baseline byte for byte, across 6.53 GB of float samples. That checks repeatability.'],
      ['−115.05 to −99.31 dB', 'aligned error below 20 kHz on eight converted surround pairs, relative to total reference power, in a separate black-box comparison.'],
      ['47 ms', 'median for a fast preview seek after indexing, 120 ms at the 95th percentile.'],
    ] as [string, string][],
    details: [
      `The black-box comparison used 28 excerpts, 13 distinct after matching both sides by digest. <strong>Above 21 kHz the levels diverge</strong>: at 22.125 kHz the reference is about 1.73 dB lower. That slope disappears in a native-clock control.`,
      `During one move, the published linear gain ramp gives −11.77 dB error on the two changing speakers. The optional <code>--fade linear-power</code> gives −121.43 dB on that interval. Linear gain remains the default.`,
      `For preview, <code>--fast</code> requests eight settling units by default and reports the actual count. One of 66 calls took 181 ms. The worst cut had −33.47 dB error relative to its signal. Use exact mode for export.`,
    ],
    honest: '<strong>Nobody has listened to this output yet. There is no conformance certificate.</strong> A readable header, a successful decode, a numerical comparison, a listening test and formal conformance each establish different things.',
  },
  start: {
    title: 'Quick start.',
    lead: `You need CMake 3.20 or later, a C++20 compiler, Python 3.10 or later and Poppler’s <code>pdftotext</code>. The first command fetches four pinned ETSI files and checks their SHA-256 digests. Rights to redistribute the standard’s numeric data are uncertain, so every build generates its own copy locally. Already have the publications? Use <code>python3 tools/books.py --offline /path/to/publications</code> instead.`,
    after: 'No command opens an audio device. Use a new output path for each file you write.',
  },
  use: {
    title: 'Library and command line.',
    cli: `<code>verify</code> checks a full decode and three seeks without writing audio. <code>render</code> writes a WAV for your speaker layout. For a broadcast, run <code>info</code> to list programs, languages and packet IDs. Substitute your recording’s values for <code>42</code> and <code>eng</code>. If several streams match, use <code>--pid</code> to pick one.`,
    c: `The C and Swift libraries can read a seekable MP4 in pieces and apply its edits without loading the whole file. Call <code>vac4_catalogue</code> to list the first frame’s presentations, including IDs and language tags when available. This needs no numeric tables. To follow a channel mix even when its position in the list changes, open it by its unique ID.`,
    worker: `Keep the reader alive until <code>vac4_close</code>. Use one worker to open, seek and decode. Before routing, check <code>vac4_active_columns</code> and <code>vac4_speaker</code>. Stageweft can save up to eight extra checkpoints during playback so exact seeks can reuse earlier decoder state.`,
    swift: `Choose the <code>Stageweft</code> Swift package product. This example finds a channel mix by language and previews the middle of the file. Use <code>seek(to:)</code> for an exact cut.`,
    more: [
      { text: 'Commands', href: ac('docs/commands.md') },
      { text: 'How it works', href: ac('docs/tour.md') },
      { text: 'Player guide', href: ac('docs/integration.md') },
      { text: 'C API', href: ac('docs/api.md') },
      { text: 'Measurements', href: ac('docs/measurements.md') },
      { text: 'Interpretation record', href: ac('docs/PROVENANCE.md') },
    ],
  },
  limits: {
    title: 'Limits.',
    items: [
      'The command line reads large raw streams and clear MP4 files directly from disk. The MP4 reader accepts one AC-4 track and up to one million samples. In-memory opens and joined command-line inputs have a 256 MiB limit.',
      'The command line reads 188-, 192- and 204-byte transport packets in captures up to 64 GiB. Selected audio must fit in 256 MiB and one million sync frames. There is no live capture, clock recovery, parity repair or decryption.',
      'A valid but uncommon combination can still return <code>VAC4_UNSUPPORTED</code>. General speech interoperability is unverified.',
      'The moving-object comparison isolates one trajectory. It can’t validate an arbitrary scene, room acoustics or a perceptual match.',
      'Where the ETSI editions disagree, the choices are recorded clause by clause in the interpretation record and still need independent test vectors.',
    ],
    more: `Full list: <a href="${ac('docs/limits.md')}">coverage and limits</a>.`,
  },
  license: {
    title: 'License.',
    paragraphs: [
      `GPL-3.0-or-later. Alexander Szeremeta (Vespertine). <a href="${ac('CITATION.cff')}">Citation</a> · <a href="${ac('CONTRIBUTING.md')}">Contribute</a> · <a href="${ac('SECURITY.md')}">Report a security problem</a>.`,
    ],
  },
};

export const ac4Start = `python3 tools/books.py --fetch
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release -DAC4_TABLES="$PWD/.build"
cmake --build build -j 4
build/ac4 info programme.mp4
build/ac4 decode programme.mp4 mix.wav`;

export const ac4Cli = `build/ac4 info programme.mp4 --json
build/ac4 verify programme.mp4 --index 1
build/ac4 render objects.ac4 room.wav --layout 7.1.4
build/ac4 info broadcast.m2ts --json
build/ac4 extract broadcast.m2ts audio.ac4 --program 42 --language eng`;

export const ac4C = `#include "vespertine_ac4.h"

VAC4Status open_channels(const VAC4Reader *file, const char *tables,
                         uint32_t id, VAC4Decoder **out) {
    VAC4Options options = { .presentation_index = id };
    VAC4Playback playback = { .flags = VAC4_BY_ID, .seek_points = 4 };
    return vac4_open_playback(file, VAC4_MP4, tables, &options, &playback, out);
}`;

export const ac4Swift = `import Foundation
import Stageweft

func preview(_ file: URL, tables: URL, language: String) throws -> [Float] {
    let source = try Decoder.Source(file: file, container: .mp4)
    let tracks = try Decoder.presentations(in: source)
    guard let mix = tracks.first(where: {
        $0.enabled && $0.language == language && $0.hasChannels &&
        !$0.directObjects && !$0.ajoc
    }) else { return [] }

    let choice = mix.id.map(Decoder.Selection.id) ?? .index(mix.index)
    let decoder = try Decoder(source: source, tables: tables, selection: choice)
    guard let cut = try decoder.seekFast(to: decoder.frames / 2) else { return [] }
    print(cut.approximate, cut.settlingFrames)
    var samples = [Float](repeating: 0, count: 512 * decoder.channels)
    let frames = try decoder.read(into: &samples)
    return Array(samples.prefix(frames * decoder.channels))
}`;

/** The section in /llms-full.txt (src/lib/llms.ts), from the same words as the pages. */
export function techLlms() {
  const site = 'https://vespertineapp.com';
  return `## Open-source technology from Vespertine

${markdownish(hub.lede)} Overview: ${site}${techPaths.index}

### Bedhold (BedHold™)

${site}${techPaths.bedhold} · code: ${repos.bedhold} · Apache-2.0 · C11 and Swift · version 0.1.0. ${bedholdStatus.long}

${markdownish(hub.bedhold.text)}

${bedhold.does.items.map((li) => `- ${markdownish(li)}`).join('\n')}

Measured: ${bedhold.measured.facts.map(([k, v]) => `${k}: ${markdownish(v)}`).join(' ')}

Limits: ${bedhold.measured.limits.map(markdownish).join(' ')} ${markdownish(bedhold.does.prior)}

### Stageweft AC-4 decoder

${site}${techPaths.ac4} · code: ${repos.ac4} · GPL-3.0-or-later · C11 interface, C++20 engine, Stageweft Swift product and ac4 command line.

${markdownish(ac4.lede)} ${markdownish(ac4.today)}

${ac4.what.lead}

${ac4.what.rows.map(([a, b, r]) => `- ${a}: ${b}. Checked on recordings: ${r}.`).join('\n')}

${markdownish(ac4.what.readerTest)}

How close: ${ac4.close.headline.map(([n, t]) => `${n} ${t}`).join(' ')} ${ac4.close.details.map(markdownish).join(' ')} ${markdownish(ac4.close.honest)}

${markdownish(ac4.use.c)} ${markdownish(ac4.use.worker)}

Limits: ${ac4.limits.items.map(markdownish).join(' ')}

${techTrademarks.both}`;
}
