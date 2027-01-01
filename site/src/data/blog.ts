// The blog's posts, newest first (English only). /blog/ lists them; each post's words live in its own file
// (src/data/ac4-post.ts …), and its publish date is `published` here. The index page is views/Blog.astro.
import { ac4Post } from './ac4-post';

export type BlogEntry = { path: string; headline: string; summary: string; published: string };

export const blog = {
  path: '/blog/',
  title: 'Blog · Vespertine',
  description: 'Posts by the developer of Vespertine, the free and open-source Mac music player: how its surround and Dolby Atmos playback works, and what has and hasn’t been tested.',
  h1: 'Blog.',
  lede: 'Notes from the developer on how Vespertine works, what it plays, and what still needs testing.',
};

export const posts: BlogEntry[] = [
  {
    path: ac4Post.path,
    headline: ac4Post.crumb,
    summary: 'Vespertine is one of the first Mac music players to play Dolby AC-4 and render Dolby Atmos objects locally. What works, what is only an estimate, and what nobody has been able to test yet, with credit to the open-source decoders it is built on.',
    published: '2026-12-30',
  },
];
