// schema.org nodes for the technology pages: each project as SoftwareSourceCode (the page's `about`), joined to the
// author and the app by the @ids in seo.ts. The BreadcrumbList comes from innerGraph (seo.ts) through `parent`.
import { SITE } from '../data/app';
import { repos, techPaths } from '../data/technology';
import { ids } from './seo';

const released = '2026-12-31';

export const projectIds = {
  bedhold: `${SITE}${techPaths.bedhold}#code`,
  ac4: `${SITE}${techPaths.ac4}#code`,
};

export const bedholdCode = {
  '@type': 'SoftwareSourceCode',
  '@id': projectIds.bedhold,
  name: 'Bedhold',
  alternateName: 'BedHold™',
  description: 'A C11 library with a Swift wrapper that keeps object audio playing on the channel bed when the object data in a stream is damaged: it fades to the bed at the same sample position, at a gain measured before the fault, and can fade back after a level check.',
  url: `${SITE}${techPaths.bedhold}`,
  codeRepository: repos.bedhold,
  programmingLanguage: ['C', 'Swift'],
  license: 'https://www.apache.org/licenses/LICENSE-2.0',
  version: '0.1.0',
  datePublished: released,
  author: { '@id': ids.author },
  keywords: 'Dolby Atmos fallback, object audio, channel bed, damaged metadata, crossfade, audio player library',
};

export const ac4Code = {
  '@type': 'SoftwareSourceCode',
  '@id': projectIds.ac4,
  name: 'Vespertine AC-4',
  alternateName: 'Vespertine AC-4 Decoder',
  description: 'An independent AC-4 decoder and speaker renderer written from the published ETSI TS 103 190 standard, with a C11 interface, a C++20 engine, a Swift package and the ac4 command line.',
  url: `${SITE}${techPaths.ac4}`,
  codeRepository: repos.ac4,
  programmingLanguage: ['C++', 'C', 'Swift'],
  runtimePlatform: ['macOS', 'Linux'],
  license: 'https://www.gnu.org/licenses/gpl-3.0.html',
  version: '0.1.0',
  datePublished: released,
  author: { '@id': ids.author },
  keywords: 'AC-4 decoder, open-source AC-4 decoder, ETSI TS 103 190, A-JOC, Dolby Atmos, object audio renderer',
};
