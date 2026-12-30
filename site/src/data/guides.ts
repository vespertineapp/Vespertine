// The English-only guide pages: each has one URL, no other-language versions (so no hreflang beyond English) and no
// entry in the translated strings. Their words live in src/data/<page>.ts, not src/i18n, because scripts/check-i18n.mjs
// would require every one of the 45 languages to translate them. The sitemap, llms.txt and the English footer read
// this list. `updated` is the page's own last real edit (the sitemap's lastmod): change it when its words change.
export type Guide = { path: string; updated: string; linkText: string; summary: string; /** Listed in the English footer (default yes). */ footer?: boolean };

import { rivals } from './compare';

export const guides: Guide[] = [
  {
    path: '/hi-res-audio-player-for-mac/',
    updated: '2026-12-30',
    linkText: 'Hi-res audio player for Mac',
    summary: 'what hi-res playback takes on a Mac, the formats Vespertine plays, how to check playback is bit-perfect, and install',
  },
  {
    path: '/compare/',
    updated: '2026-11-03',
    linkText: 'Vespertine compared with other Mac players',
    summary: 'one page per player (Audirvana, Roon, Colibri, Cog, foobar2000, Apple Music), each from the vendor\'s own documentation',
  },
  {
    // The post's publish date. `updated` is a placeholder (2027-01-05) until it goes out with app version 1.4.8: change it
    // here, and nowhere else (the sitemap's lastmod and the page's JSON-LD dateModified both read it).
    path: '/blog/playing-ac-4-and-dolby-atmos-on-a-mac/',
    updated: '2027-01-05',
    linkText: 'Playing AC-4 and Dolby Atmos on a Mac',
    summary: 'a post on how Vespertine plays Dolby AC-4 and Atmos music: what works, what is only an estimate, and what has not been tested yet',
    footer: false,
  },
  ...rivals.map((r) => ({
    path: `/compare/${r.slug}/`,
    updated: ['roon', 'apple-music'].includes(r.slug) ? '2026-12-30' : '2026-11-03',
    linkText: `Vespertine compared with ${r.name}`,
    summary: r.description,
    footer: false,
  })),
];
