// The text behind /llms.txt (https://llmstxt.org) and /llms-full.txt: what Vespertine is, how to install it and
// where everything lives, written for language models and AI assistants. Built from the same data as the pages,
// so it can't drift from them.
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { SITE, app, latest, releases, links, longDate, megabytes, releaseSummary } from '../data/app';
import { description, hero, pillars, scenes, formats, compare, faq } from '../data/content';
import { markdownish, plain } from './text';
import { CODES, pagePath } from '../i18n';
import { guides } from '../data/guides';
import { formatGuides } from '../data/format-guides';
import { techLlms } from '../data/technology';

const install = [
  `- [Download Vespertine ${latest.version} for Mac](${latest.dmg.url}) (${latest.dmg.name}, ${megabytes(latest.dmg.size)}, released ${longDate(latest.date)}). Open the DMG and move Vespertine to Applications. Signed with a Developer ID and notarized by Apple; it updates itself, and every update is EdDSA-signed.`,
  `- Homebrew: \`${app.brew}\` (update with \`${app.brewUpgrade}\` or the app's own updates).`,
  `- Requires macOS ${app.minMacOS} (${app.minMacOSName}) or later, on ${app.arch}. The Intel build has run under Rosetta; real Intel Macs are untested.`,
  `- Price: free. License: ${app.licenseName} (${app.license}). No account, subscription, ads or telemetry.`,
].join('\n');

const keyLinks = [
  `- [Home page](${SITE}/): features, formats, comparison, what's new, FAQ`,
  ...guides.map((g) => `- [${g.linkText}](${SITE}${g.path}): ${g.summary}`),
  `- [Press kit](${SITE}/press.html): fact sheet, logos, key art, screenshots, trailer, press contact`,
  `- [Privacy](${SITE}/privacy.html): Vespertine collects nothing; what the app and website connect to`,
  `- [Terms](${SITE}/terms.html): GPL-3.0-or-later, no warranty, trademarks`,
  `- The site in the app's ${app.languages} other languages: ${CODES.filter((c) => c !== 'en').map((c) => `[${c}](${SITE}${pagePath(c, 'home')})`).join(', ')}; each page links its other-language versions as hreflang alternates`,
  `- [Source code on GitHub](${links.repo})`,
  `- [Release notes](${links.releases})`,
  `- [All features, in detail](${links.features})`,
  `- [How to verify bit-perfect playback](${links.verification})`,
  `- [Comparison sources and scope](${links.comparison})`,
  `- [Receiver and USB DAC results by file](${links.receivers})`,
  `- [How the hi-res analysis works](${links.analysis})`,
  `- [Loopback test](${links.loopback})`,
  `- [DVD-Video LPCM](${links.dvd})`,
  `- [Architecture](${links.architecture})`,
  `- [Sponsor on GitHub](${links.sponsors})`,
  `- [Report a DAC or receiver](${links.dacReport})`,
].join('\n');

export function llmsTxt() {
  return `# Vespertine

> ${app.tagline} Current version: ${latest.version} (${longDate(latest.date)}). Free and open source (GPL-3.0-or-later), for macOS ${app.minMacOS} or later on ${app.arch}.

${plain(hero.lede).replace(app.tagline, '').trim()} ${hero.fine}

${hero.news} How it works, and its limits: [Playing AC-4 and Dolby Atmos on a Mac](${SITE}${links.ac4Post}).

Vespertine plays music you own (local drives and SMB, NFS or WebDAV shares). Its only streaming service is TIDAL, as an optional, unofficial beta that plays your own subscription; it does not stream from Qobuz or Apple Music, and it cannot play DRM-protected files. It was called ${app.formerName} until version 0.6.0. Developer: ${app.author.name} (${app.author.url}).

## Install

${install}

## Coming in Vespertine 1.5

The public download does not include Bedhold, local rendering of supported TrueHD Atmos objects, Eclipsa Audio (IAMF), expanded receiver passthrough (mtat, listed Dolby links and raw or Matroska DTS cores) or Keep speakers in place (TrueHD packing).

[Receiver and DAC tests](${links.receivers}) used test builds before the final 1.5 output fixes. The Onkyo TX-NR717 and Pioneer SC-81 recognized Dolby Digital, Dolby Digital Plus and TrueHD over HDMI. The Pioneer SC-81 matched 18 of 18 inputs in each of three settings and 60 of 60 random changes with packing enabled. The FiiO KA15 matched PCM rates from 44.1 to 768 kHz and ran the DoP carriers for DSD64, DSD128 and DSD256 over USB.

## What it does

${scenes.map((s) => `- ${s.kicker}: ${plain(s.lede)}`).join('\n')}

## Playing specific formats on a Mac

The guides distinguish the download from upcoming changes in 1.5.

${formatGuides.map((g) => `- ${g.crumb} (${SITE}${g.path}): ${g.answer}`).join('\n')}

## Links

${keyLinks}

## Optional

- [llms-full.txt](${SITE}/llms-full.txt): everything on the site in one file, with the full feature guide, formats, comparison, FAQ and recent release notes
`;
}

const table = (head: string[], rows: string[][]) =>
  [`| ${head.join(' | ')} |`, `|${head.map(() => '---').join('|')}|`, ...rows.map((r) => `| ${r.join(' | ')} |`)].join('\n');

/** One format guide as plain text with Markdown headings: the same words as its page. */
const guideText = (g: (typeof formatGuides)[number]) => [
  `### ${g.crumb}`,
  `${SITE}${g.path}`,
  plain(g.lede),
  `${g.need.title}:`,
  ...g.need.paragraphs.map((p) => `- ${plain(p)}`),
  `${g.steps.title}:`,
  ...g.steps.items.map((p, i) => `${i + 1}. ${plain(p)}`),
  table(['Format', 'Files', 'What plays', 'To a receiver (HDMI)', 'In headphones'], g.table.rows.map((r) => [r.format, r.files, plain(r.plays), r.receiver, r.headphones])),
  `${g.limits.title}:`,
  ...g.limits.items.map((p) => `- ${plain(p)}`),
  `Other tools (from their makers' pages):`,
  ...g.others.items.map((o) => `- ${o.name}: ${o.text} Source: ${o.source.url}`),
  ...g.faq.map((f) => `Q: ${plain(f.q)}\nA: ${plain(f.a)}`),
].join('\n\n');

export function llmsFullTxt() {
  // The repository's own feature guide, with its relative links made absolute.
  const features = readFileSync(join(process.cwd(), '../docs/FEATURES.md'), 'utf8')
    .replace(/^# .*\n/, '')
    .replace(/\]\((?!https?:|#)([^)]+)\)/g, (_, p: string) => `](${p.startsWith('screenshots/') ? `${links.raw}/docs/${p}` : `${links.repo}/blob/main/docs/${p}`.replace('/docs/../', '/')})`)
    .replace(/<p align="center"><img src="screenshots\/([^"]+)"[^>]*alt="([^"]*)"[^>]*><\/p>/g, (_, f, alt) => `![${alt}](${links.raw}/docs/screenshots/${f})`)
    .trim();

  return `${llmsTxt()}
---

# Vespertine, in full

${description}

## Why Vespertine

${pillars.map((p) => `- **${p.title}.** ${p.text}`).join('\n')}

## Features

${scenes
  .map((s) => [
    `### ${s.kicker}: ${s.title}`,
    plain(s.lede),
    ...s.body.map(markdownish),
    ...(s.list ?? []).map((li) => `- ${markdownish(li)}`),
    ...(s.note ? [s.note] : []),
    ...(s.links ?? []).map((l) => `- [${l.text}](${l.href})`),
  ].join('\n\n'))
  .join('\n\n')}

## Formats

${table(['Format', 'How it plays', 'Files'], formats.map((f) => [f.name, f.text, f.ext]))}

## Compared with other Mac players

${compare.intro}

${table(['Feature', ...compare.players], compare.rows)}

${compare.notes.map(markdownish).join('\n\n')}

[Comparison sources and scope](${links.comparison}).

## Guides: playing specific formats on a Mac

${formatGuides.map(guideText).join('\n\n')}

## FAQ

${faq.map((f) => `### ${f.q}\n\n${markdownish(f.a)}`).join('\n\n')}

## Latest release: ${latest.name} (${longDate(latest.date)})

${latest.body}

## Earlier releases

${releases.slice(1).map((r) => `- [${r.version}](${r.url}), ${longDate(r.date)}: ${releaseSummary(r)}`).join('\n')}

All releases: ${links.releases}

## Privacy, in short

The Vespertine app has no accounts, analytics, telemetry, crash reporting or advertising, and the developer receives no information about you or your music. It goes online only to check GitHub for updates (about once a day, can be turned off), and, when you ask it to, to look up MusicBrainz and the Cover Art Archive, scrobble to ListenBrainz or Last.fm, fetch lyrics from LRCLIB, sign in to TIDAL, or find album covers for the optional Discord status; it also connects to the network shares you add. The website counts visits with self-hosted, cookieless statistics (no cookies, no IP address kept; the app never contacts them). The full policy: ${SITE}/privacy.html

## Tested hardware

${app.tested.map((t) => `- ${t}`).join('\n')}

[Speaker checks](${links.receivers}) on the Onkyo used TrueHD files encoded in advance. With Keep speakers in place in a 1.5 test build, stereo stayed in order on 36 of 36 Pioneer starts. Multichannel USB DACs remain untested. [Report a device](${links.dacReport}).

## The feature guide (docs/FEATURES.md)

The feature guide follows the code on the main branch, so parts of it describe features that arrive after ${latest.version}; the release notes say what each version has.

${features}

${techLlms()}

## Trademarks

Dolby, Dolby Atmos, Dolby Digital, Dolby Digital Plus and Dolby TrueHD are trademarks of Dolby Laboratories. DTS, DTS-HD Master Audio and DTS:X are trademarks of DTS, Inc. Apple, AirPods, AirPods Max, Mac, macOS and Spatial Audio are trademarks of Apple Inc. TIDAL is a trademark of its owner. Vespertine names them only to describe what it plays and where; it isn't certified, licensed or endorsed by Dolby, DTS, Apple or TIDAL.
`;
}
