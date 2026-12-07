'use strict';
// Tests for copy-media.js on throwaway folders. No network, no server.
// The last test copies for real through a local sftp server, if one is installed.
// Run: node --test copy-media.test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');
const m = require('./copy-media.js');

function folder(files) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'media-'));
  for (const [rel, text] of Object.entries(files)) {
    fs.mkdirSync(path.dirname(path.join(dir, rel)), { recursive: true });
    fs.writeFileSync(path.join(dir, rel), text);
  }
  return dir;
}
const listing = (...rows) => rows.map(([type, mode, size, rel]) => `${type}\t${mode}\t${size}\t${rel}\0`).join('');
const remoteOf = (text) => m.readRemote(`/dev/x 1000 10 900000000 1% /\n${text}`);

test('takes only the Movies and Shows folders, and no half-downloaded files', () => {
  const dir = folder({
    'Movies/A (2000)/A (2000).mkv': '12345', 'Shows/B (2001)/Season 01/B (2001) S01E01.mp4': '1',
    'Movies/C (2002)/C (2002).mkv.part': 'x', 'Movies/desktop.ini': 'x', 'rename-log.csv': 'x', 'Other/d.mkv': 'x',
  });
  const found = m.listLocal(dir);
  assert.deepEqual(found.files.map((f) => [f.rel, f.size]),
    [['Movies/A (2000)/A (2000).mkv', 5], ['Shows/B (2001)/Season 01/B (2001) S01E01.mp4', 1]]);
  assert.deepEqual(found.dirs,
    ['Movies', 'Movies/A (2000)', 'Shows', 'Shows/B (2001)', 'Shows/B (2001)/Season 01']);
});

test('reads the server listing and the free space', () => {
  const remote = remoteOf(listing(['d', '755', 4096, 'Movies'], ['f', '644', 7, "Movies/It's (2000).mkv"]));
  assert.equal(remote.free, 900000000 * 1024);
  assert.deepEqual(remote.entries.get("Movies/It's (2000).mkv"), { dir: false, mode: 0o644, size: 7 });
});

test('copies what is missing, resumes what is partial, skips what is complete, deletes nothing', () => {
  const local = { dirs: ['Movies', 'Movies/N'], files: [
    { rel: 'Movies/done.mkv', size: 10 }, { rel: 'Movies/half.mkv', size: 10 },
    { rel: 'Movies/N/new.mkv', size: 10 }, { rel: 'Movies/bigger.mkv', size: 10 }] };
  const remote = remoteOf(listing(['d', '755', 0, 'Movies'], ['f', '644', 10, 'Movies/done.mkv'],
    ['f', '644', 4, 'Movies/half.mkv'], ['f', '644', 12, 'Movies/bigger.mkv'], ['f', '644', 3, 'Movies/old.mkv']));
  const plan = m.makePlan(local, remote);
  assert.deepEqual(plan.mkdir, ['Movies/N']);
  assert.deepEqual(plan.send.map((s) => [s.how, s.rel]),
    [['reput', 'Movies/half.mkv'], ['put', 'Movies/N/new.mkv'], ['put', 'Movies/bigger.mkv']]);
  assert.equal(plan.bytes, 6 + 10 + 10);
  assert.equal(plan.there, 1);
  assert.deepEqual(plan.extra, ['Movies/old.mkv']);
  const batch = m.makeBatch(plan, 'C:\\films', '/srv/m');
  assert.doesNotMatch(batch, /^-?(rm|rmdir|rename)\b/m);
  assert.match(batch, /^progress\n/);
  assert.match(batch, /^reput "C:\/films\/Movies\/half\.mkv" "\/srv\/m\/Movies\/half\.mkv"\nchmod 644 "\/srv\/m\/Movies\/half\.mkv"$/m);
  assert.match(batch, /^-mkdir "\/srv\/m\/Movies\/N"\nchmod 755 "\/srv\/m\/Movies\/N"$/m);
});

test('repairs files and folders Jellyfin cannot read', () => {
  const local = { dirs: ['Movies'], files: [{ rel: 'Movies/a.mkv', size: 1 }] };
  const plan = m.makePlan(local, remoteOf(listing(['d', '700', 0, 'Movies'], ['f', '600', 1, 'Movies/a.mkv'])));
  assert.deepEqual(plan.fix, [['755', 'Movies'], ['644', 'Movies/a.mkv']]);
  assert.equal(plan.send.length, 0);
});

const find = (paths) => paths.find((p) => fs.existsSync(p));
const sftpServer = find(['C:/Program Files/Git/usr/lib/ssh/sftp-server.exe', '/usr/lib/openssh/sftp-server', '/usr/lib/ssh/sftp-server']);

test('copies, resumes and then finds nothing left, through a real sftp', { skip: !sftpServer && 'no local sftp server' }, () => {
  const names = ["Movies/It's A & B [1] (2000)/It's A & B [1] (2000).mkv", 'Movies/Two Words (2001)/Two Words (2001).mkv',
    'Shows/S (2002)/Season 01/S (2002) S01E01.mp4'];
  const from = folder(Object.fromEntries(names.map((n, i) => [n, `content ${i} `.repeat(5000)])));
  const to = folder({});
  const half = path.join(to, names[1]);
  fs.mkdirSync(path.dirname(half), { recursive: true });
  fs.writeFileSync(half, fs.readFileSync(path.join(from, names[1])).subarray(0, 1000));
  const tools = fs.mkdtempSync(path.join(os.tmpdir(), 'media-tools-'));
  const ssh = path.join(tools, 'ssh.js');
  // Stands in for "ssh host find": lists the target folder the same way.
  fs.writeFileSync(ssh, `const fs=require('fs'),path=require('path');const root=${JSON.stringify(to)};
    let out='/dev/x 1 1 900000000 1% /\\n';(function walk(d){for(const e of fs.readdirSync(path.join(root,d),{withFileTypes:true})){
    const rel=d?d+'/'+e.name:e.name;const size=fs.statSync(path.join(root,rel)).size;
    out+=(e.isDirectory()?'d\\t755':'f\\t644')+'\\t'+size+'\\t'+rel+'\\0';if(e.isDirectory())walk(rel);}})('');process.stdout.write(out);`);
  // On Windows, test the sftp that really runs on the PC. It needs the server's path without spaces,
  // and Git's libraries on the PATH to start Git's server.
  const windows = find(['C:/Windows/System32/OpenSSH/sftp.exe']);
  const command = windows ? [windows, '-D', sftpServer.replace('Program Files', 'PROGRA~1')] : ['sftp', '-D', `"${sftpServer}"`];
  const pathKey = Object.keys(process.env).find((k) => k.toUpperCase() === 'PATH');
  const searchPath = windows ? `${process.env[pathKey]}${path.delimiter}C:\\Program Files\\Git\\usr\\bin` : process.env[pathKey];
  const go = (...extra) => spawnSync(process.execPath, [path.join(__dirname, 'copy-media.js'), from, 'someone@server', ...extra], {
    // Git's sftp server on Windows wants /c/... for the target folder.
    encoding: 'utf8', env: { ...process.env, MEDIA_DIR: to.replace(/^(\w):/, (all, drive) => `/${drive.toLowerCase()}`).replace(/\\/g, '/'),
      [pathKey]: searchPath, SSH_CMD: JSON.stringify([process.execPath, ssh]), SFTP_CMD: JSON.stringify(command) } });

  const dry = go('--dry-run');
  assert.equal(dry.status, 0, dry.stdout + dry.stderr);
  assert.ok(!fs.existsSync(path.join(to, names[0])));
  const first = go();
  assert.equal(first.status, 0, first.stdout + first.stderr);
  for (const n of names) assert.equal(fs.readFileSync(path.join(to, n), 'utf8'), fs.readFileSync(path.join(from, n), 'utf8'), n);
  assert.match(go().stdout, /Everything is already on the server/);
});

test('stops without a server name or without films', () => {
  const run = (...args) => spawnSync(process.execPath, [path.join(__dirname, 'copy-media.js'), ...args], { encoding: 'utf8' });
  assert.equal(run(folder({ 'Movies/a.mkv': '1' })).status, 1);
  const empty = run(folder({ 'x.txt': '1' }), 'someone@server');
  assert.equal(empty.status, 1);
  assert.match(empty.stderr, /Movies/);
});
