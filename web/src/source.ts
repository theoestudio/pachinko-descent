/**
 * Where a page load came from, reduced to a coarse bucket (docs/funnel.md in twinspear-internal).
 * Identical in every Twinspear game Worker: copy this file, don't fork it. Pure, so it is
 * tested under Node. A known site is stored as its bucket; an unknown one as `other` with the
 * site's host name (never the page's address), so a new link to a game can be found.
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
export const GAME_IDS = ['coterie', 'bulwark', 'pachinko', 'kepler452b', 'oddseed', 'jackpot', 'bnb', 'escapement', 'apocrypha', 'oakroot'] as const;

const TAG = /^[a-z0-9-]{0,24}$/;
/** `med` of an arrival from a site no bucket names; `cmp` is then that site's host. */
export const REF = 'ref';
const HOST_MAX = 60;
const HOST = /^[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z][a-z0-9-]*[a-z0-9]$/;
/** Names that only resolve inside someone's own network. */
const PRIVATE = /(^|\.)(local|localhost|localdomain|lan|home|internal|intranet|corp|private|test|invalid|arpa)$/;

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
  for (const k of STEP_KEYS) if (typeof o[k] !== 'string') return null;
  if (!TAG.test(o.src as string) || !TAG.test(o.med as string)) return null;
  const site = o.src === 'other' && o.med === REF;
  if (site ? siteHost(o.cmp as string) !== o.cmp || o.cmp === '' : !TAG.test(o.cmp as string)) return null;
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

const bare = (rawHost: string) => rawHost.trim().toLowerCase().replace(/^www\./, '');

/**
 * The public host name to store for an unknown referrer: no port, no path, no IP address and no
 * name from a private network, which answer ''. A long one keeps its end, where the domain is.
 */
export function siteHost(rawHost: string): string {
  const host = bare(rawHost);
  if (!HOST.test(host) || PRIVATE.test(host)) return '';
  let h = host;
  while (h.length > HOST_MAX && h.includes('.')) h = h.slice(h.indexOf('.') + 1);
  return h.length <= HOST_MAX && h.includes('.') ? h : '';
}

/** The referrer host's bucket. `self` is the game's own host. */
export function bucket(rawHost: string, self: string): string {
  const host = bare(rawHost);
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
  if (is(host, 'roguebasin.com')) return 'roguebasin';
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
  const from = bucket(a.ref, self);
  const site = from === 'other' ? siteHost(a.ref) : '';
  return { src: from, med: site ? REF : '', cmp: site };
}

/** The upsert both routes use. Bind: day, step, src, med, cmp, owner. */
export const FUNNEL_UPSERT = `INSERT INTO funnel (day, step, src, med, cmp, owner, n) VALUES (?, ?, ?, ?, ?, ?, 1)
  ON CONFLICT (day, step, src, med, cmp, owner) DO UPDATE SET n = n + 1`;
