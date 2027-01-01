// The words on the format guide pages (English only): one page per thing people search for, such as "play Dolby Atmos
// music files on Mac" or "SACD ISO player Mac". Each page answers the question in its first two sentences, then gives
// what is needed, the steps in the app, a table, the limits, other tools and a FAQ. Every claim follows docs/FEATURES.md
// and docs/DEVICES.md for the released version, and the menu names are the app's own; other tools are described only
// from their makers' pages, linked beside them. If a fact changes, change it here and bump the page's `updated` in
// guides.ts. Strings are trusted HTML. The view is src/views/FormatGuide.astro.
import { links } from './app';

export type Row = { format: string; files: string; plays: string; receiver: string; headphones: string };
export type Other = { name: string; text: string; source: { text: string; url: string } };

export type FormatGuide = {
  path: string;
  title: string;
  description: string;
  crumb: string;
  /** One line for llms.txt and the guides list: what the page answers. */
  summary: string;
  /** A short, factual answer for llms.txt and llms-full.txt (plain text, no Markdown headings). */
  answer: string;
  ogAlt: string;
  eyebrow: string;
  h1: string;
  /** The first two sentences answer the question, so they can be quoted on their own. */
  lede: string;
  need: { title: string; paragraphs: string[] };
  steps: { title: string; items: string[] };
  shot?: { name: string; alt: string; caption?: string };
  table: { title: string; caption: string; rows: Row[]; note?: string };
  limits: { title: string; items: string[] };
  others: { title: string; lead: string; items: Other[] };
  faqTitle: string;
  faq: { q: string; a: string }[];
  /** Other pages on the site that answer the next question (paths of guides, the AC-4 post or /compare/). */
  related: string[];
};

const apple = {
  passthrough: { text: 'Apple: About HDMI passthrough (Mac User Guide)', url: 'https://support.apple.com/guide/mac-help/mchle3a1461c/mac' },
  atmos: { text: 'Apple: Spatial Audio in Dolby Atmos in Music on Mac', url: 'https://support.apple.com/guide/music/play-spatial-audio-mus877f146ac/mac' },
};
/** The social card every guide uses is the home page's (public/og/home.jpg); its alt text says what is on it. */
const ogAlt = 'Vespertine: surround and hi-res music on your Mac. SACD and DVD-Video images, DSD, Dolby Atmos, TrueHD and DTS in one library, with a signal path showing a 24-bit / 96 kHz FLAC playing bit-perfect.';
const infuse = { text: 'Infuse (Firecore): features and technical specifications', url: 'https://firecore.com/infuse' };
const vlc = { text: 'VLC features and codecs (VideoLAN)', url: 'https://www.videolan.org/vlc/features.html' };
const cog = { text: 'Cog', url: 'https://cog.losno.co/' };

const atmos: FormatGuide = {
  path: '/dolby-atmos-music-player-for-mac/',
  title: 'Play your own Dolby Atmos music files on a Mac · Vespertine',
  description: 'How to play Dolby Atmos music files you own on a Mac: Dolby Digital Plus with Atmos (.ec3, .m4a, .mp4) through macOS’s renderer or rendered to 7.1.4, TrueHD Atmos and AC-4, on AirPods, speakers or a receiver.',
  crumb: 'Dolby Atmos music on a Mac',
  summary: 'how to play Dolby Atmos music files you own on a Mac: Dolby Digital Plus with Atmos, TrueHD Atmos and AC-4, on AirPods, speakers or an AV receiver, and the limits',
  answer: 'To play Dolby Atmos music files you own on a Mac, you need a player that opens them: Apple documents Dolby Atmos in the Music app for the Apple Music catalog. Vespertine (free, open source, macOS 14.4 or later) plays Dolby Digital Plus with Atmos (.ec3, .m4a, .mp4) either through macOS’s own object renderer (Spatial Audio on AirPods, height channels on a multichannel device) or rendered by Vespertine itself to 7.1.4 with OpenJOC (supported 48 kHz streams); it plays the lossless channel bed of Dolby TrueHD Atmos (rendering its objects locally arrives in 1.5), and plays Dolby AC-4 experimentally. Choose the renderer in Settings › Playback › Surround formats › Dolby Atmos. With "Send Dolby and DTS to a receiver (bitstream)" on, Dolby Digital Plus goes to an HDMI receiver untouched; an Onkyo TX-NR717 and a Pioneer SC-81 both recognized Dolby Digital Plus 5.1 in 1.5 test builds. DRM-protected files, such as Apple Music downloads, do not play.',
  ogAlt,
  eyebrow: 'Dolby Atmos on a Mac',
  h1: 'Play your own Dolby Atmos music on a Mac.',
  lede: 'To play Dolby Atmos music files you own on a Mac, you need a player that opens them: Apple documents Dolby Atmos in the Music app for the Apple Music catalog. Vespertine, a free and open-source Mac music player, plays Dolby Digital Plus with Atmos through macOS’s own object renderer or renders it to 7.1.4 itself, plays the lossless bed of TrueHD Atmos, and plays Dolby AC-4 experimentally.',

  need: {
    title: 'What you need',
    paragraphs: [
      `<strong>The file, unprotected.</strong> Dolby Atmos music comes as Dolby Digital Plus with Atmos (also called E-AC-3 JOC: <span class="mono">.ec3</span>, or inside <span class="mono">.m4a</span> and <span class="mono">.mp4</span>), as Dolby TrueHD with Atmos (<span class="mono">.thd</span>, <span class="mono">.mka</span>, or a stream in a Blu-ray <span class="mono">.m2ts</span>), or as Dolby AC-4. DRM-protected files, such as Apple Music downloads, don’t play in Vespertine.`,
      `<strong>Something to hear it on.</strong> With macOS rendering the objects, as Apple Music does, AirPods get Apple’s Spatial Audio renderer (head-tracked where macOS provides it) and a multichannel device gets height channels. An AV receiver on HDMI can also be sent the Dolby Digital Plus frames untouched, to decode itself.`,
      `<strong>A Mac with macOS 14.4 or later</strong>, Apple silicon or Intel, and Vespertine, which is free.`,
    ],
  },

  steps: {
    title: 'Step by step in Vespertine',
    items: [
      'Add the folder with your Atmos files: <strong>File › Add Folder to Library…</strong> (⌘O). Files stay where they are.',
      'Choose where it plays: click the output chip at the bottom right of the window and pick your AirPods, DAC, interface or receiver.',
      'Choose who renders the objects: <strong>Settings › Playback › Surround formats › Dolby Atmos</strong>. <strong>Rendered by macOS (objects)</strong> uses the same renderer as Apple Music; <strong>Vespertine</strong> renders supported 48 kHz streams to 7.1.4 itself with OpenJOC, before speaker routing or headphone processing.',
      'Play a song. Now Playing shows the DOLBY ATMOS badge, and the signal path says which renderer is in use (for example OBJECTS RENDERED BY MACOS).',
      'For an AV receiver or soundbar on HDMI, turn on <strong>Send Dolby and DTS to a receiver (bitstream)</strong> in the output chip’s panel if the device decodes the format. Other outputs can play loud noise. Dolby Digital Plus needs HDMI.',
    ],
  },

  shot: {
    name: 'atmos-macos-rendered-zd3',
    alt: 'Vespertine playing Elton John’s Too Low for Zero, Dolby Digital Plus with Atmos, on a Fosi Audio ZD3: the DOLBY ATMOS badge, the badge Objects rendered by macOS, and a signal path that ends with the frames handed to macOS untouched.',
  },

  table: {
    title: 'What plays, and where',
    caption: 'Dolby Atmos formats in Vespertine: file types, what plays, over HDMI to a receiver and in headphones',
    rows: [
      {
        format: 'Dolby Digital Plus with Atmos (E-AC-3 JOC)',
        files: '.ec3 .m4a .mp4',
        plays: 'Objects rendered by macOS, or by Vespertine to 7.1.4 (OpenJOC, supported 48 kHz streams), or the decoded channel bed',
        receiver: 'Rendered PCM or the original frames over HDMI. The 1.5 receiver tests covered standard Dolby Digital Plus 5.1',
        headphones: 'AirPods: Apple’s Spatial Audio renderer, head-tracked where macOS provides it',
      },
      {
        format: 'Dolby TrueHD with Atmos',
        files: '.thd .mka, streams in .m2ts',
        plays: 'The public download plays the lossless bed. Local rendering of supported objects arrives in 1.5',
        receiver: 'PCM or the original TrueHD stream on compatible outputs. In a 1.5 test the Pioneer reported TrueHD 7.1',
        headphones: 'The bed through Spatial Audio on AirPods, or a stereo downmix',
      },
      {
        format: 'Dolby AC-4 (experimental)',
        files: '.ac4, AC-4 in .mp4 .m4a',
        plays: 'A-JOC mixes rendered to 7.1.4; Immersive Stereo (IMS) as stereo, with an optional 7.1.4 estimate',
        receiver: 'Decoded PCM. In 1.5 tests, each channel reached its speaker on the Onkyo',
        headphones: 'IMS as stereo; Spatialize stereo with Spatial Audio for the estimate',
      },
    ],
    note: `The full list of formats is on the <a href="/#formats">home page</a>. For AC-4 playback details, see <a href="${links.ac4Post}">Playing AC-4 and Dolby Atmos on a Mac</a>.`,
  },

  limits: {
    title: 'Limits, stated plainly',
    items: [
      'The current release plays the lossless channel bed of TrueHD Atmos and DTS:X. Local rendering of supported TrueHD Atmos objects arrives in 1.5.',
      'Vespertine’s own render covers supported 48 kHz Dolby Digital Plus streams and goes to 7.1.4. If the object decode is unavailable, the channel decoder still plays.',
      `In <a href="${links.receivers}">1.5 HDMI tests</a>, the Onkyo TX-NR717 and Pioneer SC-81 recognized Dolby Digital, Dolby Digital Plus and TrueHD. The Pioneer reported TrueHD 7.1 for a file with damaged object data. These tests did not verify receiver rendering of Atmos objects.`,
      'AC-4 is experimental: encrypted tracks, fragmented MP4, streams at 29.97 frames a second and some object profiles are refused. The IMS estimate can’t recover the original object positions.',
      'While macOS renders the objects, the channel meters and spectrum show the bed from a second decode that never touches what you hear.',
      'Vespertine is not made, certified or endorsed by Dolby, and shows no Dolby logos.',
    ],
  },

  others: {
    title: 'Other ways to do it',
    lead: 'Each of these is described from its maker’s own page.',
    items: [
      { name: 'Apple Music', text: 'Plays Dolby Atmos for tracks in the Apple Music catalog, with Spatial Audio on supported headphones.', source: apple.atmos },
      { name: 'Apple’s HDMI passthrough', text: 'Apple Music, QuickTime Player and the Apple TV app pass Dolby Digital, Dolby Digital Plus and Dolby Atmos (E-AC-3 JOC) bitstreams to a receiver over HDMI, on Macs with Apple silicon.', source: apple.passthrough },
      { name: 'Infuse', text: 'A video player for Apple devices, including the Mac (macOS 15 or later), with Dolby Atmos (E-AC-3) passthrough to a compatible receiver. Paid Pro tier.', source: infuse },
    ],
  },

  faqTitle: 'Questions about Dolby Atmos on a Mac',
  faq: [
    {
      q: 'Can Vespertine play Dolby Atmos from Apple Music?',
      a: 'No. Vespertine plays music files you own, and Apple Music downloads are DRM-protected, so only Apple’s apps can play them. Unprotected Dolby Digital Plus with Atmos, TrueHD and AC-4 files play.',
    },
    {
      q: 'Does Vespertine render the Atmos objects itself?',
      a: 'Vespertine renders supported 48 kHz Dolby Digital Plus Atmos streams to 7.1.4 with OpenJOC. You can also choose the macOS renderer. Local rendering of supported TrueHD Atmos objects arrives in 1.5, along with Bedhold recovery when object data is damaged.',
    },
    {
      q: 'Will Atmos be head-tracked on my AirPods?',
      a: 'With Dolby Atmos set to Rendered by macOS (objects), AirPods get Apple’s Spatial Audio renderer, head-tracked where macOS provides it.',
    },
    {
      q: 'Can it send Atmos to my AV receiver?',
      a: `<strong>Send Dolby and DTS to a receiver</strong> lets compatible outputs carry the original Dolby Digital Plus or TrueHD stream. Support for the TrueHD link listed as <code>mtat</code> arrives in 1.5. The receiver needs an Atmos decoder to play objects. See the <a href="${links.receivers}">input readings</a>.`,
    },
    {
      q: 'Does it play Dolby AC-4?',
      a: `Experimentally. Vespertine is one of the first Mac music players to play AC-4 and render Dolby Atmos objects locally. A-JOC mixes render to 7.1.4 and Immersive Stereo plays as stereo. <a href="${links.ac4Post}">AC-4 formats and limits</a>.`,
    },
    {
      q: 'Is Vespertine made or licensed by Dolby?',
      a: 'No. It names Dolby formats only to say what it plays, and isn’t certified, licensed or endorsed by Dolby.',
    },
  ],
  related: ['/truehd-dts-hd-player-for-mac/', '/surround-music-player-for-mac/', links.ac4Post, '/compare/'],
};

const truehd: FormatGuide = {
  path: '/truehd-dts-hd-player-for-mac/',
  title: 'Dolby TrueHD and DTS-HD Master Audio player for Mac · Vespertine',
  description: 'Play Dolby TrueHD and DTS-HD Master Audio music on a Mac, lossless: .thd, .mka, .dts, .dtshd and Blu-ray .m2ts streams, to a receiver over HDMI, a stereo DAC or AirPods. Free and open source.',
  crumb: 'TrueHD and DTS-HD on a Mac',
  summary: 'how to play Dolby TrueHD and DTS-HD Master Audio files on a Mac losslessly, from .thd, .mka, .dts and Blu-ray .m2ts files, to a receiver, a DAC or AirPods, and the limits',
  answer: 'To play Dolby TrueHD or DTS-HD Master Audio music on a Mac, you need a player that decodes them: Apple’s HDMI passthrough list for the Mac names Dolby Digital, Dolby Digital Plus and Dolby Atmos in E-AC-3, and neither TrueHD nor DTS. Vespertine (free, open source, macOS 14.4 or later) decodes Dolby TrueHD, MLP and DTS-HD Master Audio losslessly from .thd, .mlp, .mka, .dts and .dtshd files and from selectable streams in Blu-ray .m2ts files, and plays them as multichannel PCM to an AV receiver over HDMI, as Spatial Audio on AirPods, or as a stereo downmix; lossless playback can be bit-perfect. TrueHD Atmos and DTS:X play their channel bed; rendering supported TrueHD Atmos objects arrives in 1.5. TrueHD can go to a receiver untouched where macOS offers a TrueHD format, and 1.5 adds the mtat format. In test builds, an Onkyo TX-NR717 and a Pioneer SC-81 both recognized it; DTS-HD Master Audio passthrough is not supported. No Blu-ray menus or playlists.',
  ogAlt,
  eyebrow: 'TrueHD and DTS-HD on a Mac',
  h1: 'Dolby TrueHD and DTS-HD Master Audio on a Mac, lossless.',
  lede: 'To play Dolby TrueHD or DTS-HD Master Audio music on a Mac, you need a player that decodes them: Apple’s HDMI passthrough list for the Mac names Dolby Digital, Dolby Digital Plus and Atmos in Dolby Digital Plus, and neither TrueHD nor DTS. Vespertine, a free and open-source Mac music player, decodes both losslessly from .thd, .mka, .dts and .dtshd files and from Blu-ray .m2ts streams, and plays every channel to a receiver, a DAC or AirPods.',

  need: {
    title: 'What you need',
    paragraphs: [
      `<strong>Unencrypted files.</strong> TrueHD comes as <span class="mono">.thd</span> or inside Matroska (<span class="mono">.mka</span>, <span class="mono">.mkv</span>), DTS-HD as <span class="mono">.dts</span> or <span class="mono">.dtshd</span>, and both as streams inside Blu-ray transport files (<span class="mono">.m2ts</span>, <span class="mono">.mts</span>). Vespertine plays your own unencrypted rips; it doesn’t decrypt discs.`,
      `<strong>An output for the channels.</strong> An AV receiver or TV can take multichannel PCM over HDMI. On AirPods, surround plays through Apple’s Spatial Audio renderer; on a stereo DAC or the Mac’s speakers, it folds down to stereo by channel layout.`,
      `<strong>A Mac with macOS 14.4 or later</strong>, Apple silicon or Intel, and Vespertine, which is free.`,
    ],
  },

  steps: {
    title: 'Step by step in Vespertine',
    items: [
      'Add the folder: <strong>File › Add Folder to Library…</strong> (⌘O). A Matroska or transport file with several audio streams lists a track for each; streams with different layouts become versions of one song.',
      'Click the output chip at the bottom right and choose your receiver, DAC or AirPods. For a receiver, keep <strong>Exclusive access</strong> on in the same panel.',
      'In that panel, <strong>Spatial Audio</strong> set to <strong>Off</strong> sends every channel to a multichannel device’s speakers. On AirPods, choose <strong>Head Tracked</strong> or <strong>Fixed</strong>.',
      'Play. The signal path names the decoder and the layout, and shows BIT-PERFECT when the rate is native and nothing changes the samples.',
      'For a receiver that decodes TrueHD, turn on <strong>Send Dolby and DTS to a receiver (bitstream)</strong>. Support for HDMI outputs that macOS lists as <code>mtat</code> arrives in 1.5. If the link lacks the required format, the signal path explains why Vespertine decoded the track.',
    ],
  },

  table: {
    title: 'What plays, and where',
    caption: 'Dolby TrueHD and DTS-HD formats in Vespertine: file types, what plays, over HDMI to a receiver and in headphones',
    rows: [
      {
        format: 'Dolby TrueHD, MLP',
        files: '.thd .mlp .mka, streams in .m2ts',
        plays: 'Lossless channel decode. Local rendering of supported TrueHD Atmos objects arrives in 1.5',
        receiver: 'Multichannel PCM or untouched TrueHD where supported. Support for mtat arrives in 1.5',
        headphones: 'Spatial Audio on AirPods, or a stereo downmix',
      },
      {
        format: 'DTS-HD Master Audio',
        files: '.dts .dtshd .mka, streams in .m2ts',
        plays: 'Lossless decode, can be bit-perfect. DTS:X plays its channel bed',
        receiver: 'Multichannel PCM. DTS-HD MA passthrough is not supported',
        headphones: 'Spatial Audio on AirPods, or a stereo downmix',
      },
      {
        format: 'DTS-HD High Resolution, DTS',
        files: '.dts .dtshd .mka',
        plays: 'Decoded (lossy)',
        receiver: 'Multichannel PCM',
        headphones: 'Spatial Audio on AirPods, or a stereo downmix',
      },
      {
        format: 'Blu-ray LPCM',
        files: '.m2ts .mts .ts',
        plays: '24-bit LPCM streams, chosen from the file’s streams',
        receiver: 'Multichannel PCM',
        headphones: 'Spatial Audio on AirPods, or a stereo downmix',
      },
    ],
    note: 'TrueHD decoder fixtures are compared sample for sample with their source; DTS output is compared with FFmpeg’s decoder on a real disc rip. The full list of formats is on the <a href="/#formats">home page</a>.',
  },

  limits: {
    title: 'Limits, stated plainly',
    items: [
      'The current release plays the channel bed of TrueHD Atmos and DTS:X. Local rendering of supported TrueHD Atmos objects arrives in 1.5.',
      'DTS-HD Master Audio can’t be sent to a receiver untouched; it is decoded on the Mac and sent as PCM.',
      `<a href="${links.receivers}">Both receivers recognized TrueHD in 1.5 test builds</a> before the final output fixes. The Onkyo display and light showed TrueHD. The Pioneer reported TrueHD 5.1 at 44.1, 48, 96 and 192 kHz.`,
      'Blu-ray transport files play as single files: no disc menus, no playlists. Hardware confirmation for these containers is pending.',
      `An earlier Onkyo test captured the samples at the Mac. The Pioneer tests use the receiver’s input report and a microphone at the left earcup. Multichannel USB DACs are untested. <a href="${links.dacReport}">Reports are welcome</a>.`,
      'Vespertine is not made, certified or endorsed by Dolby or DTS.',
    ],
  },

  others: {
    title: 'Other ways to do it',
    lead: 'Each of these is described from its maker’s own page.',
    items: [
      { name: 'VLC', text: 'Free and open-source media player for the Mac and other systems; VideoLAN’s codec list includes MLP / TrueHD and DTS.', source: vlc },
      { name: 'Cog', text: 'Free, open-source audio player for the Mac whose list of formats includes TrueHD and DTS.', source: cog },
      { name: 'Infuse', text: 'Video player for Apple devices, including the Mac (macOS 15 or later), whose specifications list Dolby TrueHD and DTS-HD MA. Paid Pro tier.', source: infuse },
    ],
  },

  faqTitle: 'Questions about TrueHD and DTS-HD on a Mac',
  faq: [
    {
      q: 'Is TrueHD and DTS-HD Master Audio playback really lossless?',
      a: 'Yes. Both are decoded losslessly; TrueHD decoder fixtures are compared sample for sample with their source, and DTS output is compared with FFmpeg’s decoder on a real disc rip. The signal path shows BIT-PERFECT when the rate is native, nothing changes the samples and the output has exclusive access.',
    },
    {
      q: 'Can I bitstream TrueHD or DTS-HD Master Audio to my receiver?',
      a: `TrueHD can pass through on compatible links. Support for <code>mtat</code> arrives in 1.5. <a href="${links.receivers}">Both receivers recognized TrueHD in test builds</a>. DTS-HD Master Audio goes out as decoded PCM.`,
    },
    {
      q: 'Does Vespertine render Dolby Atmos or DTS:X objects from Blu-ray audio?',
      a: 'The current release plays the lossless bed for TrueHD Atmos and DTS:X. Local rendering of supported 48 kHz TrueHD Atmos objects arrives in 1.5. macOS or Vespertine can render Dolby Digital Plus with Atmos.',
    },
    {
      q: 'Can it play a Blu-ray disc?',
      a: 'It plays the audio streams in unencrypted .m2ts files from your own rips, as single files. It has no disc menus or playlists, and it doesn’t decrypt discs.',
    },
    {
      q: 'Can I listen in headphones?',
      a: 'Yes. On AirPods the surround mix plays through Apple’s Spatial Audio renderer, head-tracked or fixed; on a stereo DAC it folds down to stereo. Export for Spatial Audio can also make binaural stereo or multichannel ALAC copies for Apple devices.',
    },
  ],
  related: ['/dolby-atmos-music-player-for-mac/', '/surround-music-player-for-mac/', '/dvd-audio-player-for-mac/', '/compare/'],
};

const sacd: FormatGuide = {
  path: '/sacd-iso-dsd-player-for-mac/',
  title: 'SACD ISO and DSD player for Mac: DSF, DFF and DoP · Vespertine',
  description: 'Play SACD ISO images and DSD files on a Mac: straight from the image, stereo and multichannel, DSF and DFF from DSD64 to DSD512, as DoP to your DAC or converted to PCM. Free and open source.',
  crumb: 'SACD ISO and DSD on a Mac',
  summary: 'how to play SACD ISO images and DSF and DFF files on a Mac, stereo and multichannel, as DoP or PCM, with the DACs it has been tried on',
  answer: 'To play SACD ISO images and DSD files on a Mac, you need a player that reads them and a way to get DSD to your DAC: packed as DoP if the DAC decodes it, otherwise converted to PCM. Vespertine (free, open source, macOS 14.4 or later) plays SACD ISO images straight from the image, stereo and multichannel areas, DST-compressed or plain, each song listed once with its stereo and 5.1 versions; DSF and DSDIFF (.dff) files from DSD64 to DSD512; and DSD in WavPack. DoP is turned on per DAC ("DSD over PCM (DoP)" in the output panel; on from the start for DACs on its known list). DoP works up to DSD256 on a Fosi Audio ZD3 and a FiiO KA15 and up to DSD128 on a FiiO K11 (developer reports, plus a USB readback on the KA15). Over HDMI, DSD goes out as PCM: a Pioneer SC-81 reported 176.4 kHz for a DSD64 5.1 file; DSD512 over DoP is untested on hardware. SACD images are tested with synthesized images.',
  ogAlt,
  eyebrow: 'SACD ISO and DSD on a Mac',
  h1: 'SACD ISO and DSD on a Mac, straight from the image.',
  lede: 'To play SACD ISO images and DSD files on a Mac, you need a player that reads them and a way to get DSD to your DAC: packed as DoP if the DAC decodes it, otherwise converted to PCM. Vespertine, a free and open-source Mac music player, plays SACD images straight from the image, stereo and multichannel, and DSF and DFF files from DSD64 to DSD512.',

  need: {
    title: 'What you need',
    paragraphs: [
      `<strong>The files.</strong> SACD disc images (<span class="mono">.iso</span>) you have made from discs you own, or DSD files: <span class="mono">.dsf</span>, <span class="mono">.dff</span> (DSDIFF, plain or DST-compressed) and DSD in WavPack (<span class="mono">.wv</span>). Vespertine plays images; it doesn’t rip discs.`,
      `<strong>A DAC, ideally one that decodes DoP.</strong> On a Mac, DSD reaches a USB DAC as DoP: DSD packed into PCM frames that the DAC unpacks. A DAC that doesn’t decode DoP would play it as noise, so DoP stays off until you turn it on for that DAC, and DSD is converted to high-rate PCM instead. The FiiO K11, FiiO KA15, Fosi Audio ZD3 and iBasso DC07 Pro start with it on.`,
      `<strong>A Mac with macOS 14.4 or later</strong>, Apple silicon or Intel, and Vespertine, which is free.`,
    ],
  },

  steps: {
    title: 'Step by step in Vespertine',
    items: [
      'Add the folder with your images and DSD files: <strong>File › Add Folder to Library…</strong> (⌘O). An image is read in place and never written to; each song is listed once, titled from the disc’s own text.',
      'Click the output chip at the bottom right and choose your DAC. If it decodes DoP, turn on <strong>DSD over PCM (DoP)</strong> in the same panel.',
      'Choose stereo or surround: <strong>Settings › Playback › Surround formats › Stereo and surround versions</strong>: <strong>Match the output</strong>, <strong>Always stereo</strong> or <strong>Always surround</strong>.',
      'Play. The badge reads <span class="mono">NATIVE DSD · DoP</span> when DSD goes out as DoP; otherwise the signal path shows the DSD to PCM conversion.',
    ],
  },

  shot: {
    name: 'sacd-iso',
    alt: 'Dark Side Of The Moon by Pink Floyd playing straight from its SACD disc image: stereo DSD64 over DoP to a Fosi Audio ZD3, with the NATIVE DSD · DoP badge and the decoder reading SACD image, lossless.',
  },

  table: {
    title: 'What plays, and where',
    caption: 'SACD and DSD formats in Vespertine: file types, what plays, over HDMI to a receiver and in headphones',
    rows: [
      {
        format: 'SACD images',
        files: '.iso',
        plays: 'Stereo and multichannel areas, DST or plain, DSD64; DST is decoded to the original DSD',
        receiver: 'Converted to PCM. The 1.5 receiver checks used a DSD64 5.1 file in DSF',
        headphones: 'Through a DAC as DoP or PCM; the 5.1 area through Spatial Audio on AirPods',
      },
      {
        format: 'DSF, DSDIFF',
        files: '.dsf .dff',
        plays: 'DSD64 to DSD512, plain or DST-compressed',
        receiver: 'Converted to PCM. The Pioneer reported 176.4 kHz for DSD64 5.1 with packing off in a 1.5 test',
        headphones: 'DoP when the DAC supports the carrier rate, otherwise PCM',
      },
      {
        format: 'DSD in WavPack',
        files: '.wv',
        plays: 'The 1-bit stream as stored (tested at DSD64 and DSD128, stereo and 5.1)',
        receiver: 'Converted to PCM',
        headphones: 'DoP, or the same PCM conversion as DSDIFF',
      },
    ],
    note: `See the <a href="${links.receivers}">receiver and DAC tables</a> for the HDMI input readings and the <a href="${links.receivers}#fiio-ka15">KA15 USB carriers</a>. The <a href="/hi-res-audio-player-for-mac/">hi-res guide</a> covers PCM and file analysis.`,
  },

  limits: {
    title: 'Limits, stated plainly',
    items: [
      'DSD goes out as DoP or is converted to PCM; there is no other DSD transport. A conversion is shown in the signal path and is not bit-perfect.',
      'A 1.5 test build ran the DSD64, DSD128 and DSD256 carriers on the FiiO KA15. Core Audio reported stereo at 176.4, 352.8 and 705.6 kHz. Earlier listening reports cover DSD256 on the KA15 and Fosi Audio ZD3 and DSD128 on the FiiO K11. DSD512 over DoP remains untested on hardware.',
      'A FiiO K11 doesn’t play DoP at the 192 and 384 kHz carriers, so DSD that would need them is converted to PCM for it.',
      'SACD images are tested with synthesized images, including 5.0, multichannel-only and DSD128+ discs.',
      `<a href="${links.dacReport}">Report another DAC</a>.`,
    ],
  },

  others: {
    title: 'Other ways to do it',
    lead: 'Each of these is described from its maker’s own page.',
    items: [
      { name: 'Audirvana', text: 'Paid Mac and Windows player whose format list includes DSF, DFF and ISO.', source: { text: 'Audirvana: supported formats (help center)', url: 'https://help.audirvana.com/en/support/solutions/articles/202000050817-which-audio-file-formats-are-compatible-with-audirv%C4%81na-' } },
      { name: 'Pine Player', text: 'Free Mac App Store player whose description lists DSF, DFF, WavPack DSD and SACD ISO images, with DoP output for DSD.', source: { text: 'Pine Player on the Mac App Store', url: 'https://apps.apple.com/us/app/pine-player/id1112075769?mt=12' } },
      { name: 'Roon', text: 'Paid player and library whose supported-formats FAQ lists DSD as DSF and DFF files.', source: { text: 'Roon supported formats FAQ', url: 'https://help.roonlabs.com/portal/en/kb/articles/faq-what-audio-file-formats-does-roon-support' } },
    ],
  },

  faqTitle: 'Questions about SACD ISO and DSD on a Mac',
  faq: [
    {
      q: 'Do I have to extract an SACD ISO to DSF files first?',
      a: 'No. Vespertine plays the image itself, stereo and multichannel areas, DST-compressed or plain, and lists each song once with both versions. Extracted DSF or DFF tracks play too.',
    },
    {
      q: 'Does my DAC get native DSD?',
      a: 'If it decodes DoP and supports the carrier rate, DSD goes to it packed as DoP, bit for bit, and the badge reads NATIVE DSD · DoP. Otherwise it is converted to high-rate PCM, and the signal path shows the conversion.',
    },
    {
      q: 'Does it play the 5.1 area of a multichannel SACD?',
      a: 'Yes. With Stereo and surround versions set to Match the output, the 5.1 version plays on a multichannel device or with Spatial Audio on, and stereo on a stereo DAC. You can also always pick one.',
    },
    {
      q: 'Which DSD rates play?',
      a: 'Vespertine reads DSF and DSDIFF from DSD64 to DSD512. The FiiO KA15 ran all three DoP carriers through DSD256 in a 1.5 test build. DSD512 over DoP remains unverified on hardware.',
    },
    {
      q: 'What happens with a DAC that doesn’t decode DoP?',
      a: 'DoP stays off for it, and DSD is converted to high-rate PCM. A DAC that doesn’t decode DoP would play the DoP carrier as noise, which is why DoP is turned on per DAC.',
    },
  ],
  related: ['/hi-res-audio-player-for-mac/', '/surround-music-player-for-mac/', '/compare/audirvana/', '/compare/roon/'],
};

const surround: FormatGuide = {
  path: '/surround-music-player-for-mac/',
  title: 'Surround music player for Mac: 5.1 FLAC, SACD and DTS CDs · Vespertine',
  description: 'Play 5.1 and 7.1 music on a Mac: multichannel FLAC, WAV and ALAC, SACD 5.1, DTS CDs and Blu-ray audio, to an AV receiver over HDMI, a multichannel interface, or AirPods with Spatial Audio. Free and open source.',
  crumb: 'Surround music on a Mac',
  summary: 'how to play 5.1 and 7.1 music on a Mac (multichannel FLAC, SACD 5.1, DTS CDs) to an AV receiver, a multichannel interface or AirPods with Spatial Audio, and what has been tested',
  answer: 'To play 5.1 or 7.1 music on a Mac, you need a player that keeps every channel and sends each one to its speaker, or renders the mix for headphones. Vespertine (free, open source, macOS 14.4 or later) plays multichannel FLAC, WAV, ALAC and AIFF, SACD 5.1, DTS CDs and DTS-WAV (detected and decoded to 5.1), Dolby Digital, TrueHD and DTS-HD; it sends each channel to its own output channel on an AV receiver or multichannel interface, renders surround as Apple Spatial Audio on AirPods (head-tracked where macOS provides it), or folds it to stereo on a stereo DAC. Channel-for-channel output over HDMI was checked with a capture on one AV receiver (Onkyo TX-NR717, 5.1, unchanged samples at matched rates to 192 kHz) and a Pioneer SC-81 named the right input for all 18 test files in each of three settings (1.5 test builds). Multichannel USB DACs are untested. Dolby Digital, Dolby Digital Plus and DTS-CD can be sent to a receiver as a bitstream.',
  ogAlt,
  eyebrow: 'Surround music on a Mac',
  h1: 'Surround music on a Mac: to a receiver, speakers or AirPods.',
  lede: 'To play 5.1 or 7.1 music on a Mac, you need a player that keeps every channel and sends each one to its speaker, or renders the mix for headphones. Vespertine, a free and open-source Mac music player, plays multichannel FLAC, SACD 5.1, DTS CDs, TrueHD and DTS-HD, sends every channel to an AV receiver or multichannel interface, and plays surround as Spatial Audio on AirPods.',

  need: {
    title: 'What you need',
    paragraphs: [
      `<strong>Multichannel files.</strong> 5.1 or 7.1 FLAC, WAV, ALAC or AIFF; SACD images or extracted 5.1 DSF and DFF; DTS CD rips (a <span class="mono">.wav</span> or <span class="mono">.flac</span> that is really a DTS stream); Dolby Digital, TrueHD and DTS-HD files.`,
      `<strong>An output.</strong> An AV receiver or TV on the Mac’s HDMI port, a multichannel audio interface, AirPods for Spatial Audio, or any stereo DAC or speaker for a standard stereo downmix. With Speaker Groups (beta, off by default), two or more USB DACs can play as one multichannel system.`,
      `<strong>A Mac with macOS 14.4 or later</strong>, Apple silicon or Intel, and Vespertine, which is free.`,
    ],
  },

  steps: {
    title: 'Step by step in Vespertine',
    items: [
      'Add your music: <strong>File › Add Folder to Library…</strong> (⌘O). On Albums, the <strong>Multichannel</strong> chip shows only your surround albums.',
      'Click the output chip at the bottom right and choose the receiver, interface or AirPods. For a receiver, keep <strong>Exclusive access</strong> on.',
      'In that panel, <strong>Spatial Audio</strong> set to <strong>Off</strong> sends every channel to a multichannel device’s speakers; on AirPods, <strong>Head Tracked</strong> or <strong>Fixed</strong> renders the mix with Apple’s Spatial Audio renderer.',
      'If an album has both a stereo and a surround version, choose which plays: <strong>Settings › Playback › Surround formats › Stereo and surround versions</strong>.',
      'DTS CDs need nothing: Vespertine detects the DTS stream and decodes it to 5.1. To let a receiver decode Dolby Digital, Dolby Digital Plus or DTS CDs itself, turn on <strong>Send Dolby and DTS to a receiver (bitstream)</strong> in the output panel, only with a receiver connected.',
      'To take surround to other devices, Control-click an album (or use its ⋯ button) and choose <strong>Export for Spatial Audio…</strong>: binaural stereo for headphones, or multichannel ALAC for Apple devices. The originals stay as they are.',
    ],
  },

  shot: {
    name: 'multichannel-albums',
    alt: 'Vespertine’s albums filtered with the Multichannel chip: SACD and DSD64 5.1 albums, 5.1 and 7.1 FLAC and a quad FLAC album, several with more than one edition.',
  },

  table: {
    title: 'What plays, and where',
    caption: 'Surround formats in Vespertine: file types, what plays, over HDMI to a receiver and in headphones',
    rows: [
      {
        format: 'Multichannel FLAC, WAV, ALAC, AIFF',
        files: '.flac .wav .m4a .aiff, CUE sheets',
        plays: '5.1 and 7.1 at the file’s own rate and depth',
        receiver: 'Multichannel PCM. The Mac capture for the Onkyo showed unchanged samples at matched rates up to 192 kHz with processing off',
        headphones: 'Spatial Audio on AirPods, or a stereo downmix',
      },
      {
        format: 'SACD 5.1, DSD 5.1',
        files: '.iso .dsf .dff',
        plays: 'The multichannel area or file, DSD64',
        receiver: 'PCM. On the Pioneer, a DSD64 5.1 file produced 176.4 kHz PCM with packing off',
        headphones: 'Spatial Audio on AirPods, or the stereo version',
      },
      {
        format: 'DTS CDs, DTS-WAV',
        files: '.wav .flac, with optional .cue',
        plays: 'Detected and decoded to 5.1, including CUE-split albums',
        receiver: 'Decoded PCM, or the DTS stream as stored with bitstream on (the Onkyo showed DTS for DTS-WAV)',
        headphones: 'Spatial Audio on AirPods, or a stereo downmix',
      },
      {
        format: 'Dolby Digital, Dolby Digital Plus',
        files: '.ac3 .ec3, Dolby in .m4a .mp4',
        plays: 'Decoded by macOS',
        receiver: 'PCM or the original frames. Both receivers recognized both formats in 1.5 tests',
        headphones: 'Spatial Audio on AirPods, or a stereo downmix',
      },
      {
        format: 'TrueHD, DTS-HD Master Audio',
        files: '.thd .mka .dts .dtshd .m2ts',
        plays: 'Lossless decode; see the <a href="/truehd-dts-hd-player-for-mac/">TrueHD and DTS-HD guide</a>',
        receiver: 'Multichannel PCM or TrueHD passthrough on compatible HDMI outputs. Support for mtat arrives in 1.5',
        headphones: 'Spatial Audio on AirPods, or a stereo downmix',
      },
    ],
    note: 'Disc music (DVD-Video LPCM and DVD-Audio) is on the <a href="/dvd-audio-player-for-mac/">DVD-Audio guide</a>; the full list of formats is on the <a href="/#formats">home page</a>.',
  },

  limits: {
    title: 'Limits, stated plainly',
    items: [
      `In <a href="${links.receivers}">tests before the final 1.5 output fixes</a>, the Onkyo played 5.1 in the right speakers on 5 of 12 PCM starts and 13 of 13 starts with TrueHD encoded in advance. On the Pioneer, 24-bit PCM swapped left and right on 10 of 36 starts. Packed stereo kept both channels in place on all 36.`,
      'Keep speakers in place arrives in 1.5. It packs eligible PCM into TrueHD with a speaker map. On the Pioneer, packed 5.1 at 176.4 and 192 kHz played at 88.2 and 96 kHz. A 7.1 file stayed PCM. A matched 16-bit stereo request bypasses packing.',
      `The Pioneer matched the expected link and input after <a href="${links.receivers}#switching-tracks-and-seeking">60 of 60 random track changes</a> with packing enabled. This test did not run with packing disabled. A separate timing test measured 0.0 ms of drift across 105 sweeps in 312 seconds.`,
      `Multichannel USB DACs remain untested. <a href="${links.dacReport}">Reports are welcome</a>.`,
      'On the Onkyo, 384 and 768 kHz files were resampled to 192 kHz, its highest rate, and badged RESAMPLED.',
      'Vespertine folds 7.1 down on a six-channel output. With eight HDMI slots and 5.1 speakers, check how the receiver mixes the back channels.',
      'With a receiver’s Audio TV Out, HDMI CEC or HDMI Through on, the receiver sometimes renegotiated the link to 2 channels; with all three off it stayed at 8.',
      'Spatial Audio on AirPods is Apple’s renderer: it changes the samples by design, so it is never labelled BIT-PERFECT.',
      'Speaker Groups are a beta, off by default; only the leading DAC’s channels can be bit-perfect.',
    ],
  },

  others: {
    title: 'Other ways to do it',
    lead: 'Each of these is described from its maker’s own page.',
    items: [
      { name: 'Cog', text: 'Free, open-source audio player for the Mac that spatializes surround tracks on headphones and speakers with Apple’s renderer.', source: cog },
      { name: 'Roon', text: 'Paid player and library with multichannel playback to supported outputs.', source: { text: 'Roon: multichannel', url: 'https://help.roonlabs.com/portal/en/kb/articles/multichannel' } },
      { name: 'VLC', text: 'Free, open-source media player for video and music, on the Mac and other systems.', source: vlc },
    ],
  },

  faqTitle: 'Questions about surround music on a Mac',
  faq: [
    {
      q: 'Can I hear 5.1 music on AirPods?',
      a: 'Yes. Choose your AirPods as the output and set Spatial Audio to Head Tracked or Fixed in the output panel: the surround mix plays through Apple’s Spatial Audio renderer, head-tracked where macOS provides it.',
    },
    {
      q: 'Does it send every channel to my AV receiver over HDMI?',
      a: `Vespertine maps each channel to its HDMI slot. Speaker order can still change when PCM starts. We tested the upcoming 1.5 option <strong>Keep speakers in place</strong> on the Pioneer. The <a href="${links.receivers}">Onkyo runs</a> used TrueHD encoded in advance.`,
    },
    {
      q: 'What is a DTS CD, and why does it play as noise elsewhere?',
      a: 'A DTS CD stores a DTS 5.1 stream in what looks like stereo PCM, so a player that treats it as PCM plays noise. Vespertine detects the stream and decodes it to 5.1, including CUE-split albums, or sends it as stored to a receiver that decodes DTS.',
    },
    {
      q: 'Which version plays when I have an album in stereo and in 5.1?',
      a: 'With Stereo and surround versions set to Match the output, surround plays on a multichannel device or with Spatial Audio on, and stereo on a stereo DAC; upcoming songs switch when you change outputs. You can also choose Always stereo or Always surround.',
    },
    {
      q: 'Can two stereo DACs play quad or 5.1?',
      a: 'With Speaker Groups (beta, off by default in Settings › Playback), two or more USB DACs play as one multichannel system. One DAC leads and the others follow its clock, so only the leader’s channels can be bit-perfect.',
    },
  ],
  related: ['/truehd-dts-hd-player-for-mac/', '/sacd-iso-dsd-player-for-mac/', '/dolby-atmos-music-player-for-mac/', '/compare/cog/'],
};

const dvd: FormatGuide = {
  path: '/dvd-audio-player-for-mac/',
  title: 'DVD-Audio and DVD-Video music player for Mac: MLP and LPCM · Vespertine',
  description: 'Play the music from DVD-Audio and concert DVDs you own on a Mac: unencrypted MLP from AUDIO_TS folders and ISO images, and DVD-Video LPCM bit for bit, one track per chapter. Free and open source.',
  crumb: 'DVD-Audio on a Mac',
  summary: 'how to play the music from DVD-Audio and DVD-Video discs you own on a Mac: unencrypted MLP and LPCM from AUDIO_TS or VIDEO_TS folders and ISO images, and the limits',
  answer: 'To play the music from a DVD-Audio or concert DVD on a Mac, you need a player that reads the disc’s own structure from an unencrypted copy: an AUDIO_TS or VIDEO_TS folder or an ISO image. Vespertine (free, open source, macOS 14.4 or later) plays DVD-Video LPCM straight from the image or VIDEO_TS folder, bit for bit (16, 20 and 24-bit, 48 and 96 kHz, 1 to 8 channels within DVD-Video’s limit), one album per title and one track per chapter; and unencrypted DVD-Audio MLP from UDF or ISO 9660 images and AUDIO_TS folders, listed by program. Nothing is mounted, extracted or written. No disc menus, no DVD-Audio chapter navigation, no packed DVD-Audio PCM, and no encrypted (CSS-scrambled) content.',
  ogAlt,
  eyebrow: 'DVD-Audio on a Mac',
  h1: 'DVD-Audio and concert DVD music on a Mac.',
  lede: 'To play the music from a DVD-Audio or concert DVD on a Mac, you need a player that reads the disc’s own structure from an unencrypted copy: an AUDIO_TS or VIDEO_TS folder or an ISO image. Vespertine, a free and open-source Mac music player, plays DVD-Video LPCM bit for bit, one track per chapter, and unencrypted DVD-Audio MLP, listed by program.',

  need: {
    title: 'What you need',
    paragraphs: [
      `<strong>An unencrypted copy of the disc.</strong> A disc image (<span class="mono">.iso</span>, UDF or ISO 9660) or the disc’s <span class="mono">VIDEO_TS</span> or <span class="mono">AUDIO_TS</span> folder. Vespertine doesn’t decrypt: CSS-scrambled sectors and encrypted DVD-Audio are refused.`,
      `<strong>An output.</strong> Any DAC or speaker for stereo; an AV receiver or multichannel interface for multichannel discs; AirPods for Spatial Audio.`,
      `<strong>A Mac with macOS 14.4 or later</strong>, Apple silicon or Intel, and Vespertine, which is free.`,
    ],
  },

  steps: {
    title: 'Step by step in Vespertine',
    items: [
      'Add the image, or the whole folder that holds <span class="mono">VIDEO_TS</span> or <span class="mono">AUDIO_TS</span>: <strong>File › Add Folder to Library…</strong> (⌘O). Adding the whole folder keeps the title information.',
      'A DVD-Video disc becomes one album per title and one track per chapter. Menus and short navigation previews are left out.',
      'A DVD-Audio disc is listed by program: numbered AOB parts are read as one continuous stream and split into titles. A program can hold several songs.',
      'Choose the output with the output chip at the bottom right, and play. DVD-Video LPCM is decoded exactly, so the signal path can show BIT-PERFECT.',
    ],
  },

  table: {
    title: 'What plays, and where',
    caption: 'DVD formats in Vespertine: file types, what plays, over HDMI to a receiver and in headphones',
    rows: [
      {
        format: 'DVD-Video LPCM',
        files: 'DVD .iso, VIDEO_TS folder',
        plays: '16, 20 and 24-bit at 48 and 96 kHz, 1 to 8 channels within DVD-Video’s limit, bit for bit',
        receiver: 'Multichannel PCM. Check the speaker order after an HDMI link change',
        headphones: 'Stereo as is; multichannel through Spatial Audio on AirPods, or a downmix',
      },
      {
        format: 'DVD-Audio MLP',
        files: 'UDF or ISO 9660 .iso, AUDIO_TS folder',
        plays: 'Unencrypted MLP, lossless, listed by program',
        receiver: 'Multichannel PCM',
        headphones: 'Spatial Audio on AirPods, or a downmix',
      },
      {
        format: 'DVD audio files',
        files: '.aob .vob .mpg .mpeg',
        plays: 'Unencrypted MLP, LPCM and supported compressed streams, file by file',
        receiver: 'PCM',
        headphones: 'Spatial Audio on AirPods, or a downmix',
      },
    ],
    note: `How the DVD-Video reader finds chapters and keeps every sample: <a href="${links.dvd}">DVD-Video LPCM, in detail</a>.`,
  },

  limits: {
    title: 'Limits, stated plainly',
    items: [
      'No encrypted content: CSS-scrambled sectors and encrypted DVD-Audio are refused. Discs must be unencrypted copies.',
      'No disc menus, and no DVD-Audio chapter navigation. Packed DVD-Audio PCM is unsupported.',
      'Only the first LPCM stream of a DVD-Video title set plays, and only the first angle of a multi-angle block.',
      'A DVD-Video title set whose audio is Dolby Digital, DTS or MPEG adds no LPCM tracks; supported compressed mixes in a VIDEO_TS folder are listed file by file instead.',
      'DVD-Video LPCM carries no speaker assignment: channels are taken as stored, with the usual layout for the count.',
    ],
  },

  others: {
    title: 'Other ways to do it',
    lead: 'Described from its maker’s own page.',
    items: [
      { name: 'VLC', text: 'Free, open-source media player that plays DVD-Video, with LPCM and MLP / TrueHD in VideoLAN’s codec list.', source: vlc },
    ],
  },

  faqTitle: 'Questions about DVD-Audio and DVD-Video music on a Mac',
  faq: [
    {
      q: 'Can Vespertine play a DVD-Audio disc?',
      a: 'It plays unencrypted DVD-Audio MLP from a disc image (UDF or ISO 9660) or an AUDIO_TS folder, listed by program. Encrypted DVD-Audio, chapter navigation and menus are not supported.',
    },
    {
      q: 'Is DVD-Video LPCM played bit for bit?',
      a: 'Yes. Every sample is decoded exactly, and 24-bit samples fit the player’s Float32 path exactly, so the signal path can show BIT-PERFECT when nothing else changes the samples.',
    },
    {
      q: 'Will each song on a concert DVD be its own track?',
      a: 'On DVD-Video, yes: one album per title and one track per chapter, each an exact sample range of the disc’s audio, timed from the disc’s own time stamps. Tracks that share a VOB join gaplessly.',
    },
    {
      q: 'My concert DVD has only Dolby Digital or DTS audio. Does it play?',
      a: 'Its title set adds no LPCM tracks. When you add a VIDEO_TS folder, supported compressed mixes from the title VOBs are listed file by file, separately.',
    },
  ],
  related: ['/surround-music-player-for-mac/', '/truehd-dts-hd-player-for-mac/', '/sacd-iso-dsd-player-for-mac/', '/hi-res-audio-player-for-mac/'],
};

export const formatGuides: FormatGuide[] = [atmos, truehd, sacd, surround, dvd];
export const formatGuide = (path: string) => {
  const g = formatGuides.find((x) => x.path === path);
  if (!g) throw new Error(`no format guide at ${path}`);
  return g;
};
