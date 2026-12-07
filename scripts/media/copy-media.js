'use strict';
// Copies the Movies and Shows folders from this PC to the server. Safe to run again: complete files
// are skipped, half-copied ones continue, and nothing is ever deleted or renamed.
// Usage: node copy-media.js "<folder holding Movies and Shows>" user@server [--dry-run]
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');

const WANTED = ['Movies', 'Shows'];
const SKIP = /\.(part|partial|tmp|crdownload)$|^(desktop\.ini|thumbs\.db)$/i;
const SPARE = 50e9; // bytes to leave free: a full system drive stops the server's apps

function listLocal(root) {
  const files = [];
  const walk = (rel) => {
    for (const entry of fs.readdirSync(path.join(root, rel), { withFileTypes: true })) {
      const child = `${rel}/${entry.name}`;
      if (entry.isDirectory()) walk(child);
      else if (entry.isFile() && !SKIP.test(entry.name)) files.push({ rel: child, size: fs.statSync(path.join(root, child)).size });
    }
  };
  WANTED.filter((name) => fs.existsSync(path.join(root, name))).forEach(walk);
  const dirs = new Set();
  for (const { rel } of files) {
    const parts = rel.split('/');
    for (let i = 1; i < parts.length; i++) dirs.add(parts.slice(0, i).join('/'));
  }
  files.sort((a, b) => (a.rel < b.rel ? -1 : 1));
  return { dirs: [...dirs].sort(), files };
}

// First line: "df -Pk" of the media folder. Then one NUL-ended record per file or folder.
function readRemote(text) {
  const end = text.indexOf('\n');
  const free = Number(text.slice(0, end).trim().split(/\s+/)[3]) * 1024;
  const entries = new Map();
  for (const record of text.slice(end + 1).split('\0').filter(Boolean)) {
    const [type, mode, size, ...name] = record.split('\t');
    entries.set(name.join('\t'), { dir: type === 'd', mode: parseInt(mode, 8), size: Number(size) });
  }
  return { free, entries };
}

function makePlan(local, remote) {
  const plan = { mkdir: [], fix: [], send: [], bytes: 0, there: 0, extra: [] };
  for (const rel of local.dirs) {
    const old = remote.entries.get(rel);
    if (!old) plan.mkdir.push(rel);
    else if ((old.mode & 0o005) !== 0o005) plan.fix.push(['755', rel]);
  }
  for (const { rel, size } of local.files) {
    const old = remote.entries.get(rel);
    if (old && old.size === size) {
      plan.there++;
      if (!(old.mode & 0o004)) plan.fix.push(['644', rel]);
      continue;
    }
    const resume = Boolean(old) && old.size > 0 && old.size < size;
    plan.send.push({ how: resume ? 'reput' : 'put', rel });
    plan.bytes += resume ? size - old.size : size;
  }
  const mine = new Set(local.files.map((f) => f.rel));
  plan.extra = [...remote.entries].filter(([rel, e]) => !e.dir && !mine.has(rel)).map(([rel]) => rel);
  return plan;
}

const quote = (text) => `"${text.replace(/["\\]/g, '\\$&')}"`;

function makeBatch(plan, localRoot, remoteRoot) {
  const there = (rel) => quote(`${remoteRoot}/${rel}`);
  const here = (rel) => quote(`${localRoot.replace(/\\/g, '/')}/${rel}`);
  return [
    'progress',
    ...plan.mkdir.flatMap((rel) => [`-mkdir ${there(rel)}`, `chmod 755 ${there(rel)}`]),
    ...plan.fix.map(([mode, rel]) => `chmod ${mode} ${there(rel)}`),
    ...plan.send.flatMap(({ how, rel }) => [`${how} ${here(rel)} ${there(rel)}`, `chmod 644 ${there(rel)}`]),
    '',
  ].join('\n');
}

const gb = (bytes) => `${(bytes / 1e9).toFixed(1)} GB`;

function main(argv, env) {
  const stop = (message) => { console.error(`STOP: ${message}`); return 1; };
  const [folder, host] = argv.filter((a) => !a.startsWith('--'));
  if (!folder || !host) return stop('Usage: node copy-media.js "<folder holding Movies and Shows>" user@server [--dry-run]');
  const local = listLocal(folder);
  if (!local.files.length) return stop(`No files in a Movies or Shows folder inside ${folder}`);

  const remoteRoot = env.MEDIA_DIR || '/srv/library/media';
  const ssh = env.SSH_CMD ? JSON.parse(env.SSH_CMD) : ['ssh'];
  const sftp = env.SFTP_CMD ? JSON.parse(env.SFTP_CMD) : ['sftp'];
  console.log('Looking at what the server already has...');
  const listed = spawnSync(ssh[0], [...ssh.slice(1), host,
    `cd '${remoteRoot}' && df -Pk . | tail -n 1 && find . -mindepth 1 -printf '%y\\t%m\\t%s\\t%P\\0'`],
  { encoding: 'utf8', stdio: ['inherit', 'pipe', 'inherit'], maxBuffer: 50e6 });
  if (listed.status !== 0) return stop(`Could not read ${remoteRoot} on the server.`);
  const remote = readRemote(listed.stdout);
  const plan = makePlan(local, remote);

  console.log(`To copy: ${plan.send.length} file(s), ${gb(plan.bytes)}. Already there: ${plan.there}.`
    + (plan.fix.length ? ` Permissions to repair: ${plan.fix.length}.` : ''));
  if (plan.extra.length) console.log(`Only on the server, left alone:\n  ${plan.extra.join('\n  ')}`);
  if (!plan.send.length && !plan.fix.length) { console.log('Everything is already on the server.'); return 0; }
  if (plan.bytes > remote.free - SPARE) return stop(`Not enough room: ${gb(remote.free)} free, ${gb(SPARE)} must stay free.`);
  if (argv.includes('--dry-run')) { console.log('Dry run: nothing was copied.'); return 0; }

  console.log(`About ${Math.ceil(plan.bytes / 110e6 / 60)} minutes over a network cable. Keep the PC awake.`);
  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'copy-media-'));
  const batch = path.join(work, 'batch.txt');
  fs.writeFileSync(batch, makeBatch(plan, path.resolve(folder), remoteRoot));
  // BatchMode=no comes first so that the key passphrase can still be asked for.
  const sent = spawnSync(sftp[0], [...sftp.slice(1), '-oBatchMode=no', '-b', batch, host], { stdio: 'inherit' });
  fs.rmSync(work, { recursive: true, force: true });
  if (sent.status !== 0) return stop('The copy ended early. Run the same command again: it continues where it stopped.');
  console.log('Copied. Run the same command again to check: it should say everything is already there.');
  return 0;
}

if (require.main === module) process.exitCode = main(process.argv.slice(2), process.env);

module.exports = { listLocal, readRemote, makePlan, makeBatch };
