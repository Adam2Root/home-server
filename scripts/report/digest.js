'use strict';
// Turns the downloaded security feeds into a short text list of recent items.
// Usage: node digest.js <YYYY-MM-DD> <kev.json> <bleepingcomputer.xml> <thehackernews.xml>
const fs = require('fs');

const [today, kevFile, ...feedFiles] = process.argv.slice(2);
const DAY = 24 * 60 * 60 * 1000;
const start = Date.parse(`${today}T00:00:00Z`);

const read = (file) => {
  try { return fs.readFileSync(file, 'utf8'); } catch { return null; }
};

const NAMED = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: ' ' };
const clean = (text) => String(text ?? '')
  .replace(/<!\[CDATA\[([\s\S]*?)\]\]>/g, '$1')
  .replace(/<[^>]*>/g, ' ')
  .replace(/&(#x?[0-9a-f]+|[a-z]+);/gi, (whole, name) => {
    if (name[0] !== '#') return NAMED[name.toLowerCase()] ?? whole;
    const hex = name[1].toLowerCase() === 'x';
    const code = parseInt(name.slice(hex ? 2 : 1), hex ? 16 : 10);
    return code <= 0x10ffff ? String.fromCodePoint(code) : whole;
  })
  .replace(/\s+/g, ' ')
  .trim()
  .slice(0, 200);

const section = (title, lines) => console.log(`## ${title}\n${lines.join('\n')}\n`);

function exploited() {
  let list;
  try { list = JSON.parse(read(kevFile)).vulnerabilities; } catch { /* handled below */ }
  if (!Array.isArray(list)) return ['not available'];
  const lines = list
    .filter((v) => Date.parse(`${v.dateAdded}T00:00:00Z`) >= start - 3 * DAY)
    .filter((v) => /^CVE-\d{4}-\d+$/.test(v.cveID))
    .slice(-15)
    .map((v) => `- ${v.cveID} | ${clean(v.vendorProject)} ${clean(v.product)} | ${clean(v.vulnerabilityName)}`
      + ` | added ${v.dateAdded} | https://nvd.nist.gov/vuln/detail/${v.cveID}`);
  return lines.length ? lines : ['none'];
}

function news(file) {
  const xml = read(file);
  if (xml === null) return ['not available'];
  const field = (item, name) => clean(item.match(new RegExp(`<${name}[^>]*>([\\s\\S]*?)</${name}>`))?.[1]);
  const lines = (xml.match(/<item\b[\s\S]*?<\/item>/g) ?? [])
    .map((item) => ({
      title: field(item, 'title'),
      link: field(item, 'link'),
      date: Date.parse(field(item, 'pubDate')),
    }))
    .filter((n) => n.date >= start - 2 * DAY && /^https:\/\/\S+$/.test(n.link))
    .slice(0, 10)
    .map((n) => `- ${n.title} (${n.link})`);
  return lines.length ? lines : ['none'];
}

section('Actively exploited vulnerabilities added in the last 3 days (CISA KEV)', exploited());
['BleepingComputer', 'The Hacker News'].forEach((name, i) => section(`News: ${name}`, news(feedFiles[i])));
