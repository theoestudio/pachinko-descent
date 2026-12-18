import { test } from 'node:test';
import assert from 'node:assert/strict';
import { bucket, clean, parseArrival, parseStep, siteHost, sourceOf } from './source.ts';
import { checkOwner, isOwner, ownerKey } from './owner.ts';

const SELF = 'kepler452b.twinspear.com';
const arrival = (ref: string, s = '', m = '', c = '') => ({ ref, utm_source: s, utm_medium: m, utm_campaign: c });

test('utm tags win over the referrer and are cleaned', () => {
  assert.deepEqual(sourceOf(arrival('reddit.com', 'Blog', 'site', 'Ability Icon_UX'), SELF), { src: 'blog', med: 'site', cmp: 'ability-icon-ux' });
  assert.equal(clean('a'.repeat(40)), 'a'.repeat(24));
  assert.equal(clean('<script>'), 'script');
});

test('referrer buckets', () => {
  const cases: [string, string][] = [
    ['', 'direct'], [SELF, 'direct'], ['nathanielinman.com', 'blog'], ['www.nathanielinman.com', 'blog'],
    ['twinspear.com', 'twinspear'], ['coterie.twinspear.com', 'coterie'], ['internal.twinspear.com', 'twinspear'],
    ['det-33.com', 'det33site'], ['d20.plainsofsedia.com', 'plos'], ['nate.itch.io', 'itch'], ['html-classic.itch.zone', 'itch'],
    ['old.reddit.com', 'reddit'], ['store.steampowered.com', 'steam'], ['news.ycombinator.com', 'hn'],
    ['roguebasin.com', 'roguebasin'], ['www.roguebasin.com', 'roguebasin'],
    ['discord.com', 'discord'], ['youtu.be', 'youtube'], ['t.co', 'social'], ['bsky.app', 'social'],
    ['www.google.co.uk', 'search'], ['duckduckgo.com', 'search'], ['example.org', 'other'], ['notreddit.com', 'other'],
  ];
  for (const [host, want] of cases) assert.equal(bucket(host, SELF), want, host);
});

test('an unknown site keeps its host name, and a step carries it back', () => {
  const got = sourceOf(arrival('www.Some-Forum.example.org'), SELF);
  assert.deepEqual(got, { src: 'other', med: 'ref', cmp: 'some-forum.example.org' });
  assert.deepEqual(parseStep({ step: 'play', ...got }), { step: 'play', ...got });
  // A known bucket, a direct visit and a tagged link store no host.
  assert.deepEqual(sourceOf(arrival('roguebasin.com'), SELF), { src: 'roguebasin', med: '', cmp: '' });
  assert.deepEqual(sourceOf(arrival(''), SELF), { src: 'direct', med: '', cmp: '' });
  assert.deepEqual(sourceOf(arrival('example.org', 'x'), SELF), { src: 'x', med: '', cmp: '' });
});

test('only public host names are stored', () => {
  for (const h of ['', 'localhost', 'nas.local', 'wiki.corp', '192.168.1.5', '[::1]', 'example.org:8080', 'example.org/page', 'a b.com', '<b>.com']) {
    assert.equal(siteHost(h), '', h);
    if (h) assert.deepEqual(sourceOf(arrival(h), SELF), { src: 'other', med: '', cmp: '' }, h);
  }
  const long = siteHost(`${'a'.repeat(50)}.${'b'.repeat(30)}.example.org`);
  assert.equal(long, `${'b'.repeat(30)}.example.org`);
  for (const cmp of ['', 'nas.local', 'Example.org', 'example.org/page', 'x'.repeat(70)]) {
    assert.equal(parseStep({ step: 'play', src: 'other', med: 'ref', cmp }), null, cmp);
  }
  assert.equal(parseStep({ step: 'play', src: 'blog', med: 'site', cmp: 'example.org' }), null);
});

test('arrival and step bodies are exact', () => {
  assert.ok(parseArrival(arrival('x')));
  assert.equal(parseArrival({ ...arrival('x'), extra: '' }), null);
  assert.equal(parseArrival(arrival('x'.repeat(201))), null);
  assert.ok(parseStep({ step: 'play', src: 'blog', med: '', cmp: '' }));
  assert.equal(parseStep({ step: 'arrive', src: 'blog', med: '', cmp: '' }), null);
  assert.equal(parseStep({ step: 'goal', src: '', med: '', cmp: '' }), null);
  assert.equal(parseStep({ step: 'tap', src: 'Blog', med: '', cmp: '' }), null);
});

test('owner addresses: IPv4 exact, IPv6 by /64', () => {
  assert.equal(ownerKey('2601:0db8:0000:0001:aaaa::1'), '2601:db8:0:1');
  assert.equal(ownerKey('2601:db8::1'), '2601:db8:0:0');
  assert.ok(isOwner('2601:db8:0:1:ffff:1:2:3', ['2601:db8:0:1:aaaa::1']));
  assert.ok(!isOwner('2601:db8:0:2::1', ['2601:db8:0:1::1']));
  assert.ok(isOwner('216.106.94.148', ['216.106.94.148']));
  assert.ok(!isOwner('216.106.94.149', ['216.106.94.148']));
});

test('a failing owner lookup is not the owner', async () => {
  const broken = { prepare: () => { throw new Error('no table'); } };
  assert.equal(await checkOwner(broken as never, '1.2.3.4', '2026-11-30'), false);
  const db = { prepare: () => ({ bind: () => ({ all: async () => ({ results: [{ ip: '1.2.3.4' }] }) }) }) };
  assert.equal(await checkOwner(db, '1.2.3.4', '2026-11-30'), true);
  assert.equal(await checkOwner(db, null, '2026-11-30'), false);
});
