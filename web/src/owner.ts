/**
 * Whether a request came from Nate (docs/funnel.md in twinspear-internal). Identical in every
 * Twinspear game Worker: copy this file, don't fork it. `owner_ips` in the dashboard's database
 * (bound as STUDIO_DB) holds every address that opened internal.twinspear.com; an address seen in
 * the last OWNER_DAYS days is the owner's. IPv4 matches exactly, IPv6 on its first 64 bits, since
 * privacy addresses rotate inside a /64. The address is never stored, only the resulting flag.
 */

export const OWNER_DAYS = 30;

/** The part of an address that identifies a household: all of an IPv4, the /64 of an IPv6. */
export function ownerKey(ip: string): string {
  const a = ip.trim().toLowerCase();
  if (!a.includes(':')) return a;
  const [head, tail] = a.includes('::') ? a.split('::') : [a, null];
  const left = head ? head.split(':') : [];
  const right = tail ? tail.split(':') : [];
  const groups = tail === null ? left : [...left, ...Array(Math.max(0, 8 - left.length - right.length)).fill('0'), ...right];
  return groups
    .slice(0, 4)
    .map((g) => g.replace(/^0+(?=.)/, ''))
    .join(':');
}

export function isOwner(ip: string, owners: string[]): boolean {
  const key = ownerKey(ip);
  return owners.some((o) => ownerKey(o) === key);
}

/** The slice of D1Database this needs, so the module stays testable under Node. */
export interface OwnerDb {
  prepare(query: string): { bind(...values: unknown[]): { all(): Promise<{ results: unknown[] }> } };
}

/** True when the request came from an owner address. Any failure counts as not the owner. */
export async function checkOwner(db: OwnerDb | undefined, ip: string | null, today: string): Promise<boolean> {
  if (!db || !ip) return false;
  try {
    const since = new Date(Date.parse(`${today}T00:00:00Z`) - OWNER_DAYS * 86400000).toISOString().slice(0, 10);
    const { results } = await db.prepare('SELECT ip FROM owner_ips WHERE last_seen >= ?').bind(since).all();
    return isOwner(ip, results.map((r) => String((r as { ip: unknown }).ip)));
  } catch {
    return false;
  }
}
