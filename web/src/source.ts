/**
 * Where a page load came from, reduced to a coarse bucket (docs/funnel.md in twinspear-internal).
 * Identical in every Twinspear game Worker: copy this file, don't fork it. Pure, so it is
 * tested under Node. The raw referrer host is never stored, only the bucket.
 */

export interface Arrival {
  ref: string;
  utm_source: string;
  utm_medium: string;
  utm_campaign: string;
}

export interface Source {
  src: string;
  med: string;
  cmp: string;
}

export type StepName = 'play' | 'goal' | 'tap';

export interface Step extends Source {
  step: StepName;
}

export const ARRIVE_KEYS = ['ref', 'utm_source', 'utm_medium', 'utm_campaign'] as const;
export const STEP_KEYS = ['step', 'src', 'med', 'cmp'] as const;
export const STEPS: readonly StepName[] = ['play', 'goal', 'tap'];
/** The web games' ids in nathanielinman.com/games/index.json, which are also their subdomains. */
export const GAME_IDS = ['coterie', 'bulwark', 'pachinko', 'kepler452b', 'oddseed', 'jackpot', 'bnb'] as const;

const TAG = /^[a-z0-9-]{0,24}$/;

function exactKeys(body: unknown, keys: readonly string[]): Record<string, unknown> | null {
  if (typeof body !== 'object' || body === null || Array.isArray(body)) return null;
  const o = body as Record<string, unknown>;
  if (Object.keys(o).length !== keys.length || !keys.every((k) => k in o)) return null;
  return o;
}

export function parseArrival(body: unknown): Arrival | null {
  const o = exactKeys(body, ARRIVE_KEYS);
  if (!o) return null;
  for (const k of ARRIVE_KEYS) if (typeof o[k] !== 'string' || (o[k] as string).length > 200) return null;
  return o as unknown as Arrival;
}

export function parseStep(body: unknown): Step | null {
  const o = exactKeys(body, STEP_KEYS);
  if (!o) return null;
  if (!STEPS.includes(o.step as StepName)) return null;
  for (const k of ['src', 'med', 'cmp'] as const) if (typeof o[k] !== 'string' || !TAG.test(o[k] as string)) return null;
  if ((o.src as string).length === 0) return null;
  return o as unknown as Step;
}

/** A UTM value as a tag: lowercase, spaces and underscores to hyphens, nothing outside [a-z0-9-], 24 long. */
export function clean(v: string): string {
  return v
    .toLowerCase()
    .replace(/[\s_+.]+/g, '-')
    .replace(/[^a-z0-9-]/g, '')
    .replace(/-+/g, '-')
    .replace(/^-|-$/g, '')
    .slice(0, 24)
    .replace(/-$/, '');
}

const is = (host: string, domain: string) => host === domain || host.endsWith(`.${domain}`);

/** The referrer host's bucket. `self` is the game's own host. */
export function bucket(rawHost: string, self: string): string {
  const host = rawHost.trim().toLowerCase().replace(/^www\./, '');
  if (host === '' || host === self) return 'direct';
  if (host === 'nathanielinman.com') return 'blog';
  if (host === 'twinspear.com') return 'twinspear';
  if (host.endsWith('.twinspear.com')) {
    const sub = host.slice(0, -'.twinspear.com'.length);
    return (GAME_IDS as readonly string[]).includes(sub) ? sub : 'twinspear';
  }
  if (is(host, 'det-33.com')) return 'det33site';
  if (is(host, 'plainsofsedia.com')) return 'plos';
  if (is(host, 'itch.io') || host.endsWith('.itch.zone')) return 'itch';
  if (is(host, 'reddit.com') || host === 'redd.it') return 'reddit';
  if (is(host, 'steampowered.com') || is(host, 'steamcommunity.com')) return 'steam';
  if (host === 'news.ycombinator.com') return 'hn';
  if (is(host, 'discord.com') || is(host, 'discordapp.com')) return 'discord';
  if (is(host, 'youtube.com') || host === 'youtu.be') return 'youtube';
  const social = ['t.co', 'x.com', 'twitter.com', 'bsky.app', 'facebook.com', 'instagram.com', 'threads.net', 'linkedin.com', 'tiktok.com'];
  if (social.some((d) => is(host, d))) return 'social';
  if (/(^|\.)google\.[a-z.]+$/.test(host) || /(^|\.)yandex\.[a-z.]+$/.test(host)) return 'search';
  if (['bing.com', 'duckduckgo.com', 'search.brave.com', 'yahoo.com', 'ecosia.org', 'kagi.com'].some((d) => is(host, d))) return 'search';
  return 'other';
}

export function sourceOf(a: Arrival, self: string): Source {
  const src = clean(a.utm_source);
  if (src) return { src, med: clean(a.utm_medium), cmp: clean(a.utm_campaign) };
  return { src: bucket(a.ref, self), med: '', cmp: '' };
}

/** The upsert both routes use. Bind: day, step, src, med, cmp, owner. */
export const FUNNEL_UPSERT = `INSERT INTO funnel (day, step, src, med, cmp, owner, n) VALUES (?, ?, ?, ?, ?, ?, 1)
  ON CONFLICT (day, step, src, med, cmp, owner) DO UPDATE SET n = n + 1`;
