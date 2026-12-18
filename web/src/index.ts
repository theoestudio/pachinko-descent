/**
 * pachinko.twinspear.com
 *
 *   GET  /*            the Godot web build (static assets, see scripts/stage.ts)
 *   GET  /music/*      music tracks, cut to byte ranges here (src/ranged.ts)
 *   GET  /ambient/*    ambience beds, plain static assets under hashed names
 *   GET  /index.wasm   the engine, stored pre-gzipped: at ~40 MB it is over the
 *                      25 MiB per-asset limit, ~10 MB compressed is under it
 *   POST /api/run      one coarse, identifier-free row per finished run; the reply
 *                      is that run's leaderboard (src/board.ts) with its rank
 *   POST /api/promo    one row per tap on a "More from Twinspear" link (src/promo.ts)
 *   POST /api/arrive   the studio funnel's arrival (src/source.ts): reduces the referrer
 *                      and UTM tags to a source bucket, counts it, and answers the bucket
 *   POST /api/step     a funnel step (play, goal, tap) for that source, counted per UTC day
 *
 * Every /api/ route is limited per client address (API_LIMIT), refuses bodies over
 * MAX_BODY, and only answers the page's own origin.
 *
 * Every row written carries `owner`: 1 when the request came from one of Nate's addresses
 * (src/owner.ts, looked up in the dashboard's database as STUDIO_DB), so his own play
 * doesn't count as players. The address itself is never stored.
 *
 * The studio dashboard (internal.twinspear.com) reads the `pachinko` D1 database
 * directly. The only numbers served back out are the leaderboard's payouts and waves.
 */
import { parseRunRow } from './run_row.ts';
import { parsePromo } from './promo.ts';
import { BOARD_SIZE, boardKey, boardScope, dailyNumber, runDay, type Board, type BoardEntry } from './board.ts';
import { ranged } from './ranged.ts';
import { FUNNEL_UPSERT, parseArrival, parseStep, sourceOf } from './source.ts';
import { checkOwner } from './owner.ts';

interface RateLimit {
  limit(options: { key: string }): Promise<{ success: boolean }>;
}

export interface Env {
  ASSETS: Fetcher;
  DB: D1Database;
  /** The dashboard's database (twinspear-internal), only read for `owner_ips`. */
  STUDIO_DB: D1Database;
  API_LIMIT: RateLimit;
}

const HOST = 'pachinko.twinspear.com';
const ORIGIN = `https://${HOST}`;
const MAX_BODY = 1024;
const today = () => new Date().toISOString().slice(0, 10);

/** 1 when the request came from an owner address, else 0. Never fails the request. */
const owner = async (request: Request, env: Env) =>
  (await checkOwner(env.STUDIO_DB, request.headers.get('CF-Connecting-IP'), today())) ? 1 : 0;

const empty = (status: number) => new Response(null, { status, headers: { 'Cache-Control': 'no-store' } });

/** The checks every /api/ POST shares. Returns the parsed JSON body, or the Response that refuses the request. */
async function accept(request: Request, env: Env): Promise<{ body: unknown } | Response> {
  if (request.method !== 'POST') return empty(405);
  // Only the page on this origin sends rows. Not a security boundary (anyone can
  // set the header), just a filter for stray traffic; the rate limit is what stops a flood.
  if (request.headers.get('Origin') !== ORIGIN) return empty(403);
  const { success } = await env.API_LIMIT.limit({ key: request.headers.get('CF-Connecting-IP') ?? 'unknown' });
  if (!success) return empty(429);
  const raw = await request.text();
  if (raw.length > MAX_BODY) return empty(413);
  try {
    return { body: JSON.parse(raw) };
  } catch {
    return empty(400);
  }
}

async function ingest(request: Request, env: Env): Promise<Response> {
  const got = await accept(request, env);
  if (got instanceof Response) return got;
  const row = parseRunRow(got.body);
  if (!row) return empty(400);
  const day = runDay(row.mode, row.daily, today());
  if (!day) return empty(400);
  const own = await owner(request, env);
  const insert = env.DB.prepare(
    `INSERT INTO runs (id, day, mode, outcome, waves, payout, peak, shots, kills, hits, spins, fevers, pocketed, caught, official,
       rules, floor, bought, owner)
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
  )
    .bind(
      crypto.randomUUID(), day, row.mode, row.outcome, row.waves, row.payout,
      row.peak, row.shots, row.kills, row.hits, row.spins, row.fevers, row.pocketed, row.caught, row.official ? 1 : 0,
      row.rules, row.floor, row.bought ?? null, own,
    );
  const placed = row.official && row.outcome === 'cashed';
  const scope = boardScope(row.mode, row.rules, day);
  const key = boardKey(row.mode, row.rules, day);
  // Every read is an index range: the top ten, the cash-outs above this one, and the
  // board's total from its counter rows (one per owner flag; the board counts both).
  const writes = placed
    ? [insert, env.DB.prepare(
      `INSERT INTO boards (rules, mode, day, owner, total) VALUES (?, ?, ?, ?, 1)
       ON CONFLICT (rules, mode, day, owner) DO UPDATE SET total = total + 1`,
    ).bind(...key, own)]
    : [insert];
  const results = await env.DB.batch([
    ...writes,
    env.DB.prepare(`SELECT payout, waves FROM runs WHERE ${scope.where} ORDER BY payout DESC, waves DESC LIMIT ${BOARD_SIZE}`)
      .bind(...scope.binds),
    env.DB.prepare(`SELECT COUNT(*) AS above FROM runs WHERE ${scope.where} AND payout > ?`)
      .bind(...scope.binds, row.payout),
    env.DB.prepare('SELECT SUM(total) AS total FROM boards WHERE rules = ? AND mode = ? AND day = ?').bind(...key),
  ]);
  const [top, count, totals] = results.slice(writes.length);
  const { above } = count.results[0] as { above: number };
  const total = (totals.results[0] as { total: number | null } | undefined)?.total ?? 0;
  const board: Board = {
    mode: row.mode,
    daily: row.mode === 'daily' ? dailyNumber(day) : 0,
    top: top.results as unknown as BoardEntry[],
    total,
    rank: placed ? above + 1 : null,
  };
  return Response.json(board, { headers: { 'Cache-Control': 'no-store' } });
}

async function promo(request: Request, env: Env): Promise<Response> {
  const got = await accept(request, env);
  if (got instanceof Response) return got;
  const row = parsePromo(got.body);
  if (!row) return empty(400);
  await env.DB.prepare('INSERT INTO promo (id, day, target, place, owner) VALUES (?, ?, ?, ?, ?)')
    .bind(crypto.randomUUID(), today(), row.to, row.where, await owner(request, env))
    .run();
  return empty(204);
}

/**
 * The funnel's first step (docs/funnel.md in twinspear-internal): the game booted here. The
 * page sends the referrer's host and the UTM tags; only their bucket is stored (with the site's
 * host name when no bucket knows it), and it goes back so the page can name it on each later step.
 */
async function arrive(request: Request, env: Env): Promise<Response> {
  const got = await accept(request, env);
  if (got instanceof Response) return got;
  const arrival = parseArrival(got.body);
  if (!arrival) return empty(400);
  const source = sourceOf(arrival, HOST);
  await env.DB.prepare(FUNNEL_UPSERT)
    .bind(today(), 'arrive', source.src, source.med, source.cmp, await owner(request, env))
    .run();
  return Response.json(source, { headers: { 'Cache-Control': 'no-store' } });
}

/** A later funnel step (play, goal or tap) for the source the arrival answered. */
async function step(request: Request, env: Env): Promise<Response> {
  const got = await accept(request, env);
  if (got instanceof Response) return got;
  const s = parseStep(got.body);
  if (!s) return empty(400);
  await env.DB.prepare(FUNNEL_UPSERT)
    .bind(today(), s.step, s.src, s.med, s.cmp, await owner(request, env))
    .run();
  return empty(204);
}

async function wasm(request: Request, env: Env): Promise<Response> {
  const headers = new Headers();
  const inm = request.headers.get('If-None-Match');
  if (inm) headers.set('If-None-Match', inm);
  const asset = await env.ASSETS.fetch(new URL('/index.wasm.gz', request.url), { headers });
  if (asset.status === 304) return new Response(null, { status: 304, headers: { ETag: asset.headers.get('ETag') ?? '' } });
  if (!asset.ok) return asset;
  return new Response(asset.body, {
    // The bytes are already gzip; tell the runtime not to touch them.
    encodeBody: 'manual',
    headers: {
      'Content-Type': 'application/wasm',
      'Content-Encoding': 'gzip',
      'Cache-Control': 'public, max-age=0, must-revalidate',
      ETag: asset.headers.get('ETag') ?? '',
    },
  });
}

export default {
  async fetch(request, env): Promise<Response> {
    const { pathname } = new URL(request.url);
    if (pathname === '/api/run') return ingest(request, env);
    if (pathname === '/api/promo') return promo(request, env);
    if (pathname === '/api/arrive') return arrive(request, env);
    if (pathname === '/api/step') return step(request, env);
    if (pathname === '/index.wasm') return wasm(request, env);
    if (pathname.startsWith('/music/')) return ranged(request, await env.ASSETS.fetch(request));
    return env.ASSETS.fetch(request);
  },
} satisfies ExportedHandler<Env>;
