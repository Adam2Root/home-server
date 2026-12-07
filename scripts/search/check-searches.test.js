'use strict';
// Run: node --test check-searches.test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const c = require('./check-searches.js');

const pages = [
  { name: 'hashid', text: 'hashid\nIdentify what kind of HASH this is, like $2y$' },
  { name: 'Nmap', text: 'Nmap\nscan an open port' },
];

test('finds pages that contain every word, in any order and case', () => {
  assert.deepEqual(c.search(pages, 'hash identify'), ['hashid']);
  assert.deepEqual(c.search(pages, '$2y$'), ['hashid']);
  assert.deepEqual(c.search(pages, 'hash port'), []);
});

test('keeps a quoted phrase together', () => {
  assert.deepEqual(c.search(pages, '"open port"'), ['Nmap']);
  assert.deepEqual(c.search(pages, '"port open"'), []);
});

test('reads searches with their expected pages and skips comments', () => {
  assert.deepEqual(c.parse('# note\n\nopen port => Nmap | I have an open port\n'),
    [{ query: 'open port', expected: ['Nmap', 'I have an open port'] }]);
});

test('counts a search as found only when an expected page comes up', () => {
  const rows = c.check(pages, c.parse('open port => Nmap\nidentify hash => Nmap\n'));
  assert.deepEqual(rows.map((r) => [r.found, r.results]), [[true, 1], [false, 1]]);
});
