'use strict';
// Imitates Obsidian search over 01 Cyber (every word must be on the page, in the name or text)
// and says whether each search in searches.txt brings up an expected page. Changes nothing.
// Usage: node check-searches.js <vault folder> [searches file]
const fs = require('fs');
const path = require('path');

function search(pages, query) {
  const terms = [...query.matchAll(/"([^"]+)"|(\S+)/g)].map((m) => (m[1] ?? m[2]).toLowerCase());
  return pages.filter((p) => terms.every((t) => p.text.toLowerCase().includes(t))).map((p) => p.name);
}

function parse(text) {
  return text.split(/\r?\n/).filter((line) => line.includes('=>') && !line.startsWith('#')).map((line) => {
    const [query, expected] = line.split('=>');
    return { query: query.trim(), expected: expected.split('|').map((name) => name.trim()) };
  });
}

function check(pages, searches) {
  return searches.map((s) => {
    const hits = search(pages, s.query);
    return { ...s, found: s.expected.some((name) => hits.includes(name)), results: hits.length };
  });
}

function load(dir, found = []) {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    if (entry.name.startsWith('.')) continue;
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) load(full, found);
    else if (entry.name.endsWith('.md')) {
      const name = entry.name.slice(0, -3);
      found.push({ name, text: `${name}\n${fs.readFileSync(full, 'utf8')}` });
    }
  }
  return found;
}

if (require.main === module) {
  const [vault, list = path.join(__dirname, 'searches.txt')] = process.argv.slice(2);
  if (!vault) {
    console.error('Usage: node check-searches.js <vault folder> [searches file]');
    process.exit(2);
  }
  const rows = check(load(path.join(vault, '01 Cyber')), parse(fs.readFileSync(list, 'utf8')));
  for (const r of rows) console.log(`${r.found ? 'FOUND' : 'MISS '} (${r.results} results)  ${r.query}`);
  console.log(`${rows.filter((r) => r.found).length} of ${rows.length} searches bring up an expected page.`);
}

module.exports = { search, parse, check };
