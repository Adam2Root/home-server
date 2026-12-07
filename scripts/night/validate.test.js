'use strict';
// Tests for validate.js, the gate between Claude's draft changes and the real vault.
// Run: node --test validate.test.js
const test = require('node:test');
const assert = require('node:assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { execFileSync } = require('child_process');

const script = path.join(__dirname, 'validate.js');
const NOTE = 'Daily Notes/2026-11-24.md';

function write(root, rel, text) {
  const file = path.join(root, rel);
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, text);
}

// Builds an original vault, copies it, lets "edit" change the copy, and returns the verdict.
function verdict(edit, note = 'idor notes\n') {
  const base = fs.mkdtempSync(path.join(os.tmpdir(), 'val-'));
  const orig = path.join(base, 'orig');
  const staged = path.join(base, 'staged');
  write(orig, NOTE, note);
  write(orig, '01 Cyber/All-Tools/curl.md', '---\ntitle: curl\nupdated: 2026-11-01\n---\n\n# curl\nfirst line\nsecond line\n');
  write(orig, '00 Start Here/Vault Map.md', '# Map\nCyber:\n- [[curl]], [[Nmap]] (All-Tools)\n');
  write(orig, '00 Start Here/AI README.md', 'rules\n');
  write(orig, '00 Start Here/Profile.md', 'profile\n');
  write(orig, 'CLAUDE.md', 'rules\n');
  fs.cpSync(orig, staged, { recursive: true });
  edit(staged);
  let out;
  try {
    out = execFileSync('node', [script, orig, staged, NOTE], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] });
  } catch (error) {
    if (error.status !== 1) throw error;
    out = error.stdout;
  }
  fs.rmSync(base, { recursive: true, force: true });
  return JSON.parse(out);
}

const edit = (rel, change) => (root) => {
  const file = path.join(root, rel);
  fs.writeFileSync(file, change(fs.readFileSync(file, 'utf8')));
};
const create = (rel, text = 'new\n') => (root) => write(root, rel, text);
const CURL = '01 Cyber/All-Tools/curl.md';
const MAP = '00 Start Here/Vault Map.md';

test('accepts a new page under 01 Cyber and under Life', () => {
  const result = verdict((root) => {
    create('01 Cyber/Web Application Penetration Testing/IDOR.md')(root);
    create('Life/Personal Development/Home lab.md')(root);
  });
  assert.strictEqual(result.ok, true);
  assert.deepStrictEqual(result.changes.map((c) => c.kind), ['new', 'new']);
});

test('accepts added lines and a new updated date', () => {
  const result = verdict(edit(CURL, (t) => `${t.replace('2026-11-01', '2026-11-25').replace('first line\n', 'first line\nadded\n')}more\n`));
  assert.strictEqual(result.ok, true);
  assert.deepStrictEqual(result.changes, [{ path: CURL, kind: 'edit', removed: [] }]);
});

test('ignores a change of line endings', () => {
  const result = verdict(edit(CURL, (t) => `${t.replace(/\n/g, '\r\n')}added\r\n`));
  assert.strictEqual(result.ok, true);
});

test('rejects a removed line', () => {
  const result = verdict(edit(CURL, (t) => t.replace('second line\n', '')));
  assert.strictEqual(result.ok, false);
  assert.match(result.violations.join('\n'), /second line/);
});

test('rejects a rewritten line', () => {
  assert.strictEqual(verdict(edit(CURL, (t) => t.replace('first line', 'First line, improved'))).ok, false);
});

test('allows removal when an AI line in the note asks for it, and lists the lines', () => {
  const result = verdict(edit(CURL, (t) => t.replace('second line\n', '')), '(AI note) delete the second line in curl\n');
  assert.strictEqual(result.ok, true);
  assert.deepStrictEqual(result.changes[0].removed, ['second line']);
});

test('the word delete alone does not allow removal', () => {
  assert.strictEqual(verdict(edit(CURL, (t) => t.replace('second line\n', '')), 'rm will delete files\n').ok, false);
});

test('never allows a whole file to disappear', () => {
  const result = verdict((root) => fs.rmSync(path.join(root, CURL)), '(AI note) delete the curl page\n');
  assert.strictEqual(result.ok, false);
});

test('never allows the daily note to be changed', () => {
  assert.strictEqual(verdict(edit(NOTE, (t) => `${t}x\n`)).ok, false);
});

for (const rel of [
  'CLAUDE.md', '00 Start Here/AI README.md', '00 Start Here/Profile.md',
  'Store/new.md', 'Blog/new.md', 'my-home-server/new.md', 'new-at-root.md',
  'Life/Reports/fake.md', '01 Cyber/CLAUDE.md', '01 Cyber/claude.md',
  '01 Cyber/run.sh', 'Daily Notes/Archive/new.md',
]) {
  test(`rejects writing ${rel}`, () => {
    const result = verdict((root) => write(root, rel, 'changed by agent\n'));
    assert.strictEqual(result.ok, false);
  });
}

test('rejects file names with tabs or newlines, which could confuse the apply step', () => {
  const { allowed } = require('./validate.js');
  assert.strictEqual(allowed('01 Cyber/plain.md'), true);
  assert.strictEqual(allowed('01 Cyber/a\tb.md'), false);
  assert.strictEqual(allowed('01 Cyber/a\nb.md'), false);
});

test('writes the list of changes for the apply step', () => {
  const base = fs.mkdtempSync(path.join(os.tmpdir(), 'val-'));
  write(path.join(base, 'orig'), NOTE, 'n\n');
  fs.cpSync(path.join(base, 'orig'), path.join(base, 'staged'), { recursive: true });
  write(path.join(base, 'staged'), '01 Cyber/New page.md', 'x\n');
  const list = path.join(base, 'changes.tsv');
  execFileSync('node', [script, path.join(base, 'orig'), path.join(base, 'staged'), NOTE, list]);
  assert.strictEqual(fs.readFileSync(list, 'utf8'), 'new\t01 Cyber/New page.md\n');
  fs.rmSync(base, { recursive: true, force: true });
});

test('does not report hidden files the tool itself creates', () => {
  const result = verdict(create('.claude/settings.local.json', '{}'));
  assert.strictEqual(result.ok, true);
  assert.deepStrictEqual(result.changes, []);
});

test('Vault Map: a link may be appended to a list line', () => {
  const result = verdict(edit(MAP, (t) => t.replace('[[Nmap]]', '[[Nmap]], [[IDOR]]')));
  assert.strictEqual(result.ok, true);
});

test('Vault Map: a link may not disappear', () => {
  assert.strictEqual(verdict(edit(MAP, (t) => t.replace(', [[Nmap]]', ''))).ok, false);
});

test('Vault Map: an ordinary line may not disappear', () => {
  assert.strictEqual(verdict(edit(MAP, (t) => t.replace('Cyber:\n', ''))).ok, false);
});
