'use strict';
// Adds a "Find this when" section and aliases to cyber pages, and builds the "I have ..." entry pages.
// Claude gets no tools: it receives page text and answers with words. This script checks the words and
// does all the writing, so no existing line can change.
// Usage: node search-index.js [--dry-run] [--sample]
const fs = require('fs');
const path = require('path');
const { spawnSync } = require('child_process');

const SECTION = '## Find this when';
const MAP = '00 Start Here/Vault Map.md';
const MAP_SECTION = '## Search entry pages';
const HUB_DIR = '01 Cyber/I have';
const HUBS = [
  { title: 'I have a hash', words: /hash|crack|john|wordlist/i },
  { title: 'I have an open port', words: /nmap|\bports?\b|banner|ftp|netcat|enumerat/i },
  { title: 'I found a login page', words: /login|brute|password|burp|credential|auth(?!or)/i },
  { title: 'I have a shell', words: /shell|privilege|linpeas|pspy|linenum/i },
];
const SAMPLE = [
  '01 Cyber/Concepts/Cryptography basics.md',
  '01 Cyber/Active recon/Nmap.md',
  '01 Cyber/All-Tools/Nikto.md',
  '01 Cyber/All-Tools/revshells.md',
  '01 Cyber/Web Application Penetration Testing/Browser developer tools.md',
];
const MIN_BODY = 150;

const baseName = (rel) => rel.split('/').pop().replace(/\.md$/i, '');
const hubPath = (title) => `${HUB_DIR}/${title}.md`;
const readFile = (vault, rel) => fs.readFileSync(path.join(vault, rel), 'utf8');
const fileExists = (vault, rel) => fs.existsSync(path.join(vault, rel));
const hasSection = (text) => /^## Find this when[ \t]*\r?$/m.test(text);

function markdownFiles(root, dir = '', found = []) {
  const here = path.join(root, dir);
  if (!fs.existsSync(here)) return found;
  for (const entry of fs.readdirSync(here, { withFileTypes: true })) {
    if (entry.name.startsWith('.')) continue;
    const rel = dir ? `${dir}/${entry.name}` : entry.name;
    if (entry.isDirectory()) markdownFiles(root, rel, found);
    else if (entry.isFile() && /\.md$/i.test(entry.name)) found.push(rel);
  }
  return found.sort();
}

// Index of the line that closes the frontmatter, or -1.
function frontmatterEnd(lines) {
  if (!/^\uFEFF?---[ \t]*\r?$/.test(lines[0] ?? '')) return -1;
  return lines.findIndex((line, i) => i > 0 && /^---[ \t]*\r?$/.test(line));
}

const withoutFrontmatter = (text) => {
  const lines = text.split('\n');
  return lines.slice(frontmatterEnd(lines) + 1).join('\n');
};

// Cyber pages that still need the section, and the ones left out with a reason.
function targets(vault) {
  const result = { todo: [], short: [], broken: [] };
  for (const rel of markdownFiles(vault, '01 Cyber')) {
    if (rel.startsWith('01 Cyber/Cyber Notes/') || rel.startsWith(`${HUB_DIR}/`)) continue;
    if (/\/(creating note taking system|claude)\.md$/i.test(rel)) continue;
    const text = readFile(vault, rel);
    if (hasSection(text)) continue;
    const words = withoutFrontmatter(text).replace(/^#.*$/gm, '').replace(/\s+/g, ' ').trim();
    const fences = (text.match(/^[ \t]*(```|~~~)/gm) ?? []).length;
    if (words.length < MIN_BODY) result.short.push(rel);
    else if (fences % 2) result.broken.push(rel); // the section would end up inside a code block
    else result.todo.push(rel);
  }
  return result;
}

function batches(pages, maxCount = 6, maxSize = 40000) {
  const groups = [];
  let size = 0;
  for (const page of pages) {
    const last = groups[groups.length - 1];
    if (!last || last.length >= maxCount || size + page.size > maxSize) {
      groups.push([page]);
      size = page.size;
    } else {
      last.push(page);
      size += page.size;
    }
  }
  return groups;
}

function readAnswer(out) {
  const from = out.indexOf('{');
  const to = out.lastIndexOf('}');
  if (from === -1 || to < from) return null;
  try { return JSON.parse(out.slice(from, to + 1)); } catch { return null; }
}

// Wikilinks in a text that point to no page.
function missingLinks(text, names) {
  const links = [...text.matchAll(/\[\[([^\]|#]+)(?:[#|][^\]]*)?\]\]/g)];
  return links.map((m) => m[1].trim()).filter((target) => !names.has(baseName(target).toLowerCase()));
}

const strings = (value) => (Array.isArray(value) ? value.filter((item) => typeof item === 'string') : []);

// Keeps only safe, useful words. Returns null if fewer than three search lines survive.
function checkEntry(answer, ownName, names, taken = new Set()) {
  const aliases = [];
  const used = new Set([ownName.toLowerCase()]);
  for (const raw of strings(answer?.aliases)) {
    const alias = raw.trim();
    const key = alias.toLowerCase();
    if (alias.length < 2 || alias.length > 60 || /[\r\n[\]#|^:"\\]/.test(alias)) continue;
    if (used.has(key) || names.has(key) || taken.has(key)) continue;
    used.add(key);
    aliases.push(alias);
  }
  const find = [];
  const seen = new Set();
  for (const raw of strings(answer?.find)) {
    const line = raw.replace(/^\s*[-*]\s+/, '').trim();
    if (line.length < 6 || line.length > 140 || /[\r\n]/.test(line) || line.startsWith('#')) continue;
    if (/https?:\/\//i.test(line) || missingLinks(line, names).length || seen.has(line.toLowerCase())) continue;
    seen.add(line.toLowerCase());
    find.push(line);
  }
  return find.length < 3 ? null : { aliases: aliases.slice(0, 5), find: find.slice(0, 8) };
}

const ADDRESS = /https?:\/\/[^\s`"'()\]|]+/gi;
const LAB_HOST = /^(10|127)(\.\d{1,3}){3}$|^192\.168(\.\d{1,3}){2}$|^172\.(1[6-9]|2\d|3[01])(\.\d{1,3}){2}$|\.(htb|thm|local|test)$|^(www\.)?example\.(com|org)$/i;

const addresses = (text) => (text.match(ADDRESS) ?? []).map((url) => url.replace(/[.,;:!?*]+$/, ''));

// A placeholder (TARGET, <ip>) or a lab address: it cannot lead to a website.
function isLabAddress(url) {
  const host = url.replace(/^https?:\/\//i, '').split(/[/?#]/)[0].replace(/:(\d+|<[^<>]*>|[A-Z_]+)$/, '');
  return !host.replace(/<[^<>]*>|\$?\{[^{}]*\}/g, '').includes('.') || LAB_HOST.test(host);
}

// Returns '' if the entry page is acceptable, otherwise why not. `source` is the text Claude was given.
function checkHub(answer, title, names, source = '') {
  if (answer?.title !== title) return 'wrong or missing title';
  const body = typeof answer.body === 'string' ? answer.body.trim() : '';
  if (body.length < 200 || body.length > 6000) return 'the page is too short or too long';
  if (body.startsWith('---') || hasSection(body)) return 'the page has parts the script adds itself';
  const known = new Set(addresses(source));
  const outside = addresses(body).filter((url) => !isLabAddress(url) && !known.has(url));
  if (outside.length) return `the page has an address that is not in your wiki: ${outside.join(', ')}`;
  const missing = missingLinks(body, names);
  if (missing.length) return `links to missing pages: ${missing.join(', ')}`;
  return checkEntry(answer, title, names) ? '' : 'too few search lines';
}

// Only adds: aliases at the end of the frontmatter, the section at the end of the page.
function addIndex(text, aliases, find) {
  const eol = text.includes('\r\n') ? '\r\n' : '\n';
  const aliasLines = aliases.length ? ['aliases:', ...aliases.map((a) => `  - ${JSON.stringify(a)}`)] : [];
  let out = text;
  if (aliasLines.length) {
    const lines = text.split('\n');
    const end = frontmatterEnd(lines);
    if (end === -1) {
      out = ['---', ...aliasLines, '---', '', ''].join(eol) + text;
    } else if (!lines.slice(1, end).some((line) => /^alias(es)?\s*:/.test(line))) {
      lines.splice(end, 0, ...aliasLines.map((line) => (eol === '\r\n' ? `${line}\r` : line)));
      out = lines.join('\n');
    }
  }
  return [out.replace(/(\r?\n)+$/, ''), '', SECTION, ...find.map((line) => `- ${line}`), ''].join(eol);
}

function addToMap(text, titles) {
  const missing = titles.filter((title) => !text.includes(`[[${title}]]`));
  if (!missing.length) return text;
  const eol = text.includes('\r\n') ? '\r\n' : '\n';
  const links = missing.map((title) => `- [[${title}]]`).join(eol);
  const heading = new RegExp(`^${MAP_SECTION}[ \\t]*$`, 'm');
  if (heading.test(text)) return text.replace(heading, (found) => `${found.trimEnd()}${eol}${links}`);
  return `${text.replace(/(\r?\n)+$/, '')}${eol}${eol}${MAP_SECTION}${eol}${links}${eol}`;
}

function hubFile(title, body, find, today) {
  const text = body.trim().replace(/^# .*\r?\n+/, '');
  return `---\ntitle: ${title}\ncreated: ${today}\ntags: [index]\ncategory: I have\n---\n\n# ${title}\n\n${text}\n\n`
    + `${SECTION}\n${find.map((line) => `- ${line}`).join('\n')}\n`;
}

const pageBlock = (rel, text) => `=== PAGE: ${rel} ===\n${text}\n=== END PAGE ===\n`;

function pagesInput(originals, names) {
  return `Page names you may link to:\n${[...names].join('; ')}\n\n`
    + [...originals].map(([rel, text]) => pageBlock(rel, text)).join('\n');
}

// Pages about this subject, best first: a match in the path, then the most matches for their length.
function relevant(vault, pages, words) {
  const every = new RegExp(words.source, 'gi');
  return pages.map((rel) => {
    const text = readFile(vault, rel);
    return { rel, text, named: words.test(rel), density: (text.match(every)?.length ?? 0) / (text.length || 1) };
  }).filter((page) => page.named || page.density)
    .sort((a, b) => b.named - a.named || b.density - a.density);
}

function hubInput(vault, hub, done) {
  const pages = markdownFiles(vault, '01 Cyber').filter((rel) => !rel.startsWith(`${HUB_DIR}/`));
  const empty = new Set(targets(vault).short);
  const fresh = new Map(done.map((d) => [d.path, d.find]));
  const list = pages.map((rel) => {
    if (empty.has(rel)) return `- [[${baseName(rel)}]]: EMPTY page, covers nothing yet`;
    const old = readFile(vault, rel).split(/^## Find this when[ \t]*\r?$/m)[1] ?? '';
    const lines = fresh.get(rel) ?? old.split('\n').map((l) => l.replace(/^- /, '').trim()).filter(Boolean);
    return `- [[${baseName(rel)}]]: ${lines.join('; ')}`;
  });
  let size = 0;
  const related = [];
  for (const { rel, text } of relevant(vault, pages.filter((rel) => !empty.has(rel)), hub.words)) {
    if (size + text.length > 80000) continue;
    size += text.length;
    related.push(pageBlock(rel, text));
  }
  return `=== HUB: ${hub.title} ===\nPages in the wiki and what they answer:\n${list.join('\n')}\n\nRelated pages:\n${related.join('\n')}`;
}

function ask(o, instructions, input) {
  const result = o.claude(instructions, input);
  const answer = result.code === 0 ? readAnswer(result.out) : null;
  if (answer) return { answer };
  if (/safety (classifier|filter|system)|usage polic/i.test(result.out)) {
    return { error: 'safety stop: not retried and not reworded' };
  }
  const tail = result.out.trim().slice(-200).replace(/\s+/g, ' ');
  // A limit or a lost sign-in would fail every following call too.
  const halt = result.code !== 0 && /usage limit|rate limit|limit reached|hit your .*limit|not logged in|\/login|authentication/i.test(result.out);
  return { error: result.code === 0 ? 'Claude returned no usable answer' : `Claude stopped (exit ${result.code}): ${tail}`, halt };
}

const fenced = (title, text) => `### ${title}\n\n\`\`\`\`markdown\n${text.trimEnd()}\n\`\`\`\``;

function buildReport(o, done, made, skipped, rejected, found, summary) {
  const out = [`---\ntitle: "${o.today} Search Index${o.dry ? ' (dry run)' : ''}"\ncreated: ${o.today}\ntags: [report]\ntype: log\n---`,
    `# Search Index ${o.today}${o.dry ? ' (dry run)' : ''}`,
    o.dry ? `**Dry run.** Nothing was changed. This is what would be added. ${summary}` : summary];
  if (skipped.length) out.push('## Not done', skipped.map((s) => `- \`${s.path}\`: ${s.reason}`).join('\n'));
  if (found.short.length) out.push('## Too short to describe (worth filling)', found.short.map((p) => `- \`${p}\``).join('\n'));
  if (found.broken.length) out.push('## Left alone: a code block is not closed', found.broken.map((p) => `- \`${p}\``).join('\n'));
  if (made.length) out.push('## Entry pages', ...made.map((m) => fenced(m.title, m.text)));
  if (rejected.length) out.push('## Rejected entry pages', ...rejected.map((r) => fenced(r.title, r.text)));
  if (done.length) {
    out.push('## Pages', ...done.map((d) => `### \`${d.path}\`\nAliases: ${d.aliases.join(', ') || 'none'}\n${d.find.map((l) => `- ${l}`).join('\n')}`));
  }
  return `${out.join('\n\n')}\n`;
}

function run(o) {
  const stop = (message) => { console.log(message); o.alert('Search index needs you', message); return 1; };
  if (!o.syncOk()) return stop('Vault sync is not running. Nothing was changed.');
  const { vault, dry, sample } = o;
  const found = targets(vault);
  const todo = sample ? found.todo.filter((rel) => SAMPLE.includes(rel)) : found.todo;
  const hubs = HUBS.filter((hub) => !fileExists(vault, hubPath(hub.title)));
  if (!dry && (todo.length || hubs.length) && !o.snapshot()) return stop('Snapshot failed. Nothing was changed.');

  const names = new Set([...markdownFiles(vault).map((rel) => baseName(rel).toLowerCase()),
    ...HUBS.map((hub) => hub.title.toLowerCase())]);
  const taken = new Set();
  const done = [];
  const made = [];
  const skipped = [];
  const rejected = [];
  const skip = (rel, reason) => skipped.push({ path: rel, reason });
  let halted = '';

  for (const batch of batches(todo.map((rel) => ({ path: rel, size: readFile(vault, rel).length })))) {
    if (halted) { batch.forEach((page) => skip(page.path, halted)); continue; }
    const originals = new Map(batch.map((page) => [page.path, readFile(vault, page.path)]));
    const result = ask(o, o.prompts.pages, pagesInput(originals, names));
    if (result.error) {
      batch.forEach((page) => skip(page.path, result.error));
      if (result.halt) halted = result.error;
      continue;
    }
    const answers = new Map((Array.isArray(result.answer.pages) ? result.answer.pages : []).map((e) => [e?.path, e]));
    for (const [rel, before] of originals) {
      const good = checkEntry(answers.get(rel), baseName(rel), names, taken);
      if (!good) skip(rel, 'no usable search lines in the answer');
      else if (!dry && readFile(vault, rel) !== before) skip(rel, 'the page changed while Claude worked');
      else {
        if (!dry) o.write(rel, addIndex(before, good.aliases, good.find));
        good.aliases.forEach((alias) => taken.add(alias.toLowerCase()));
        done.push({ path: rel, ...good });
      }
    }
  }

  for (const hub of hubs) {
    const rel = hubPath(hub.title);
    if (halted) { skip(rel, halted); continue; }
    const input = hubInput(vault, hub, done);
    const result = ask(o, o.prompts.hub, input);
    const problem = result.error ?? checkHub(result.answer, hub.title, names, input);
    if (result.halt) halted = result.error;
    if (problem) {
      skip(rel, problem);
      if (typeof result.answer?.body === 'string') rejected.push({ title: hub.title, text: result.answer.body });
      continue;
    }
    if (!dry && fileExists(vault, rel)) { skip(rel, 'the page appeared while Claude worked'); continue; }
    const text = hubFile(hub.title, result.answer.body, checkEntry(result.answer, hub.title, names).find, o.today);
    if (!dry) o.write(rel, text);
    made.push({ title: hub.title, text });
  }

  if (!dry && made.length && fileExists(vault, MAP)) {
    const map = readFile(vault, MAP);
    const updated = addToMap(map, made.map((m) => m.title));
    if (updated !== map) o.write(MAP, updated);
  }

  const summary = `${done.length} page(s), ${made.length} entry page(s), ${skipped.length} not done.`;
  let report = `Life/Reports/${o.today} Search Index${dry ? ' (dry run)' : ''}.md`;
  for (let n = 2; fileExists(vault, report); n++) report = report.replace(/( \d+)?\.md$/, ` ${n}.md`);
  o.write(report, buildReport(o, done, made, skipped, rejected, found, summary));
  console.log(summary);
  const title = skipped.length ? 'Search index needs you' : dry ? 'Search index dry run ready' : 'Search index done';
  o.alert(title, `${summary} Open the report in your vault.`);
  return skipped.length ? 1 : 0;
}

// The real server: Claude as the limited jobs user, writes as the sync user.
function serverOptions(argv, env) {
  const command = (name, fallback) => (env[name] ? JSON.parse(env[name]) : fallback);
  const claude = command('CLAUDE_CMD', ['runuser', '-u', 'claude-notes', '--', 'env', 'HOME=/home/claude-notes',
    'ENABLE_CLAUDEAI_MCP_SERVERS=false', 'timeout', '900', '/home/claude-notes/.local/bin/claude']);
  const asVault = command('VAULT_CMD', ['runuser', '-u', 'vault', '--']);
  const sync = command('SYNC_CMD', ['systemctl', 'is-active', '--quiet', 'obsidian-sync']);
  const sender = command('ALERT_CMD', ['curl', '-fsS', '--max-time', '30']);
  const vault = env.VAULT_DIR || '/srv/vault';
  const now = new Date();
  const two = (n) => String(n).padStart(2, '0');
  const today = env.TODAY || `${now.getFullYear()}-${two(now.getMonth() + 1)}-${two(now.getDate())}`;
  const start = (cmd, args, extra) => spawnSync(cmd[0], [...cmd.slice(1), ...args], { encoding: 'utf8', maxBuffer: 20e6, ...extra });

  return {
    vault,
    today,
    dry: argv.includes('--dry-run'),
    sample: argv.includes('--sample'),
    prompts: {
      pages: fs.readFileSync(path.join(__dirname, 'prompt.md'), 'utf8'),
      hub: fs.readFileSync(path.join(__dirname, 'hub-prompt.md'), 'utf8'),
    },
    claude(instructions, input) {
      const done = start(claude, ['-p', instructions, '--tools', '', '--strict-mcp-config', '--permission-mode', 'dontAsk'],
        { input, cwd: env.RUN_DIR || '/var/lib/homeserver', timeout: 960000 });
      const code = done.status ?? 1;
      const out = code === 0 ? done.stdout ?? '' : `${done.stdout ?? ''}${done.stderr ?? ''}${done.error?.message ?? ''}`;
      return { code, out };
    },
    write(rel, text) {
      const dest = path.join(vault, rel);
      const tmp = path.join(path.dirname(dest), '.search-tmp'); // hidden, so it never syncs
      if (!asVault.length) {
        fs.mkdirSync(path.dirname(dest), { recursive: true });
        fs.writeFileSync(tmp, text);
        fs.renameSync(tmp, dest);
        return;
      }
      const done = start(asVault, ['sh', '-c', 'mkdir -p "$(dirname "$2")" && cat > "$1" && mv -f "$1" "$2"', '_', tmp, dest], { input: text });
      if (done.status !== 0) throw new Error(`Could not write ${rel}: ${done.stderr}`);
    },
    snapshot() {
      const dir = env.SNAP_DIR || '/var/backups/vault-snapshots';
      fs.mkdirSync(dir, { recursive: true });
      const file = path.join(dir, `vault-${today}-${two(now.getHours())}${two(now.getMinutes())}${two(now.getSeconds())}-search.tar.gz`);
      const done = spawnSync('tar', ['-czf', file, '-C', vault, '.']);
      return done.status === 0 || done.status === 1; // 1: a file changed while it was read
    },
    syncOk: () => start(sync, []).status === 0,
    alert(title, message) {
      let url = '';
      try {
        url = /^NTFY_URL=["']?([^"'\r\n]+)/m.exec(fs.readFileSync(env.ALERTS_ENV || '/etc/homeserver/alerts.env', 'utf8'))?.[1] ?? '';
      } catch { /* reported below */ }
      if (!url || start(sender, ['-H', `Title: ${title}`, '--data-raw', message, url]).status !== 0) {
        console.error('The phone alert could not be sent.');
      }
    },
  };
}

if (require.main === module) {
  let options;
  try {
    options = serverOptions(process.argv.slice(2), process.env);
    process.exitCode = run(options);
  } catch (error) {
    console.error(`FAILED: ${error.message}`);
    options?.alert('Search index FAILED', error.message);
    process.exitCode = 1;
  }
}

module.exports = { targets, batches, readAnswer, checkEntry, checkHub, addIndex, addToMap, run };
