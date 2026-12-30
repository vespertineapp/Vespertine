// The words of the blog post "Playing AC-4 and Dolby Atmos on a Mac" (English only), exactly as approved (POST.md).
// Do not edit a sentence here without the author's say-so. Strings are trusted HTML. The page is views/Post.astro; its
// publish date is `updated` in guides.ts. Title, description, crumb and ogAlt are page metadata, not part of the post.
export type PostBlock = { p: string } | { ul: string[] };
export type PostSection = { title: string; blocks: PostBlock[] };

export const ac4Post = {
  path: '/blog/playing-ac-4-and-dolby-atmos-on-a-mac/',
  title: 'Playing AC-4 and Dolby Atmos on a Mac · Vespertine',
  description: 'How Vespertine, a free and open-source Mac music player, plays Dolby AC-4 and Atmos music from the same library as FLAC, SACD images and TrueHD rips: what works, what is only an estimate, and what has not been tested yet.',
  crumb: 'Playing AC-4 and Dolby Atmos on a Mac',
  ogAlt: 'Vespertine, the free, open-source Mac player for surround and hi-res music: its signal path shows a 24-bit / 96 kHz FLAC playing bit-perfect on a Fosi Audio ZD3.',
  h1: `Playing AC-4 and Dolby Atmos on a Mac`,
  byline: `<em>Alexander Szeremeta</em>`,
  intro: [`Some Dolby Atmos music now arrives as AC-4, and Mac music players mostly ignore it. Since version 1.4.7, Vespertine, my free and open-source music player, plays it from the same library as your FLACs, SACD images and TrueHD rips. It's experimental, so here is exactly what works, what is only an estimate, and what nobody has been able to test yet.`],
  sections: [
    {
      title: `Three terms, quickly`,
      blocks: [
        { p: `<strong>AC-4</strong> is Dolby's newer audio codec, published by ETSI as <a href="https://www.etsi.org/deliver/etsi_ts/103100_103199/10319002/01.03.01_60/ts_10319002v010301p.pdf">TS 103 190</a>.` },
        { p: `<strong>A-JOC</strong> is one way AC-4 carries an Atmos-style mix at a low bitrate. The file holds a smaller mix plus the information needed to rebuild the separate objects. What comes out is a reconstruction, not the studio's original tracks.` },
        { p: `<strong>IMS</strong>, immersive stereo, is made for headphones. It's a normal two-channel mix with extra timing and spatial data alongside it.` },
      ],
    },
    {
      title: `What plays today`,
      blocks: [
        { p: `Vespertine opens raw <code>.ac4</code> files and AC-4 inside ordinary MP4 and M4A. There is a gap I found by trying it on Dolby's own sample files: version 1.4.8 refuses AC-4 at 29.97 frames a second, and MP4s cut into fragments for streaming. I'm working on both.` },
        { ul: [
          `<strong>A-JOC mixes</strong> are rebuilt and placed in a 7.1.4 layout: twelve channels, four of them overhead. From there they behave like any other surround file. They can go straight to a 7.1.4 speaker setup, fold down to fewer speakers, or play as Spatial Audio on AirPods.`,
          `<strong>IMS files</strong> play in stereo unless you ask for more.`,
          `<strong>Dolby Digital Plus with Atmos</strong>, the more common format, can now be rendered to 7.1.4 by Vespertine as well as by macOS. You choose in Settings › Playback.`,
        ] },
        { p: `Some AC-4 files still won't play, including encrypted ones and a few kinds of object mix.` },
      ],
    },
    {
      title: `Who did the hard part`,
      blocks: [
        { p: `I didn't write the AC-4 decoder. Vespertine's AC-4 support is built on <a href="https://github.com/SakuzyPeng/MacinDecode-AC4-Core">MacinDecode-AC4-Core</a> by SakuzyPeng, and its own Atmos rendering for Dolby Digital Plus uses <a href="https://github.com/chyinan/OpenJOC">OpenJOC</a>. Both are open source, and neither is connected to Dolby. If any of this is useful to you, give them a star.` },
        { p: `They aren't alone, either. <a href="https://github.com/librempeg/librempeg">librempeg</a>, <a href="https://github.com/OxideAV/oxideav-ac4">oxideav-ac4</a> and <a href="https://github.com/xiaoliya07/spatial-audio-tools">spatial-audio-tools</a> are all working on AC-4 in the open.` },
      ],
    },
    {
      title: `What Vespertine adds`,
      blocks: [
        { p: `A decoder gives you sound and a list of positions. A music player has to do the rest:` },
        { ul: [
          `<strong>Putting sounds in the room.</strong> Each object's position becomes a level for each speaker, moves smoothly as the object moves, and keeps the subwoofer channel separate.`,
          `<strong>Seeking.</strong> Jumping to the middle of a song has to give you the same sound as playing up to that point. The tests compare the two.`,
          `<strong>The library.</strong> AC-4 files sit next to everything else, with their tags and artwork where the file has them, and queue like any other song.`,
          `<strong>Showing its work.</strong> The signal path tells you what was decoded, what was rendered, and what was only estimated.`,
        ] },
        { p: `The automated tests use a synthetic scene of eight tones in known positions, one of which moves. They show that sounds land where the file says. They don't show that the result matches Dolby's own renderer, and I'm not claiming it does.` },
      ],
    },
    {
      title: `The surround estimate is an estimate`,
      blocks: [
        { p: `Turn on <strong>Spatialize stereo</strong> and Vespertine will spread an IMS track across a 7.1.4 layout. It keeps the bass in front, steers what the two channels share toward the centre, and spreads the rest to the sides, back and ceiling. It can't recover where the mixing engineer put anything. It's a way to use all your speakers, not the original Atmos mix. It's off by default, and the signal path labels it as an estimate.` },
      ],
    },
    {
      title: `Can you help test HDMI?`,
      blocks: [
        { p: `This is the part I can't finish alone. Vespertine can also pass AC-4 untouched over HDMI, so a receiver could do the decoding. The data has been checked in software. <strong>No physical receiver has confirmed it.</strong> macOS also has to offer an AC-4 format on that HDMI output, and I haven't seen a Mac setup that does yet.` },
        { p: `If you have a receiver or TV that supports AC-4, I'd love to know what happens, even if the answer is "nothing". Connect it, run <code>swift scripts/check-ac4-hdmi.swift</code> from the <a href="https://github.com/vespertineapp/Vespertine">repository</a> (it only reads settings, and needs Apple's developer tools), and send the output in a <a href="https://github.com/vespertineapp/Vespertine/issues/new?template=dac_report.yml">device report</a>.` },
      ],
    },
    {
      title: `Try it`,
      blocks: [
        { p: `<a href="https://vespertineapp.com/">Download Vespertine</a>. It's free, with no account and no tracking in the app, for macOS 14.4 or later. If you have an AC-4 file that won't play, <a href="https://github.com/vespertineapp/Vespertine/issues">open an issue</a> and tell me where it came from.` },
      ],
    },
  ] as PostSection[],
  notice: `<em>Dolby, Dolby Atmos, Dolby AC-4, Dolby Digital Plus and Dolby TrueHD are trademarks of Dolby Laboratories. Vespertine names them only to describe what it plays. It isn't certified, licensed or endorsed by Dolby.</em>`,
};
