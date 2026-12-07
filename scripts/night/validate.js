'use strict';
// Compares the vault before and after Claude worked on a copy, and decides what may be applied.
// Usage: node validate.js <original dir> <staged dir> <daily note, relative path> [changes file]
// Prints a JSON verdict. Exit 0: safe to apply. Exit 1: rejected. Exit 2: could not check.
const fs = require('fs');
const path = require('path');

const VAULT_MAP = '00 Start Here/Vault Map.md';

// Where the night job may write. Rules files, projects and reports stay out of reach.
function allowed(rel) {
  const lower = rel.toLowerCase();
  const name = lower.split('/').pop();
  if (/[\u0000-\u001f]/.test(rel)) return false;
  if (!name.endsWith('.md') || name === 'claude.md') return false;
  if (rel === VAULT_MAP) return true;
  if (rel.startsWith('01 Cyber/')) return true;
  return rel.startsWith('Life/') && !lower.startsWith('life/reports/');
}

// Hidden files are skipped: they are never applied to the vault.
function walk(root, dir = '', found = new Map()) {
  for (const entry of fs.readdirSync(path.join(root, dir), { withFileTypes: true })) {
    if (entry.name.startsWith('.')) continue;
    const rel = dir ? `${dir}/${entry.name}` : entry.name;
    if (entry.isDirectory()) walk(root, rel, found);
    else found.set(rel, entry.isFile() ? 'file' : 'other');
  }
  return found;
}

const lines = (text) => text.split(/\r\n|\r|\n/).map((l) => l.trimEnd()).filter((l) => l !== '');

// Original lines that no longer appear, in order, in the new text.
function missingLines(before, after) {
  let from = 0;
  return before.filter((line) => {
    const at = after.indexOf(line, from);
    if (at === -1) return true;
    from = at + 1;
    return false;
  });
}

function removedFrom(rel, before, after) {
  if (rel !== VAULT_MAP) {
    return missingLines(lines(before).filter((l) => !/^updated:\s/.test(l)), lines(after));
  }
  // The map keeps lists on one line, so links may be added to a line but never lost.
  const links = (text) => text.match(/\[\[[^\]]+\]\]/g) ?? [];
  const kept = new Set(links(after));
  const plain = lines(before).filter((l) => !l.includes('[[') && !/^updated:\s/.test(l));
  return [...missingLines(plain, lines(after)), ...links(before).filter((link) => !kept.has(link))];
}

function check(origDir, stagedDir, noteRel) {
  const note = fs.readFileSync(path.join(origDir, noteRel), 'utf8');
  // Removing lines is allowed only if a line addressed to the AI asks for it.
  const mayRemove = lines(note).some((l) => /\bAI\b/i.test(l) && /\b(delete|remove)\b/i.test(l));

  const before = walk(origDir);
  const after = walk(stagedDir);
  const violations = [];
  const changes = [];

  for (const rel of before.keys()) {
    if (!after.has(rel)) violations.push(`deleted file: ${rel}`);
  }
  for (const [rel, type] of after) {
    if (type !== 'file') {
      if (before.get(rel) !== type) violations.push(`not a normal file: ${rel}`);
      continue;
    }
    const text = fs.readFileSync(path.join(stagedDir, rel));
    const isNew = !before.has(rel);
    const original = isNew ? null : fs.readFileSync(path.join(origDir, rel));
    if (original && original.equals(text)) continue;
    if (!allowed(rel)) {
      violations.push(`not allowed to write: ${rel}`);
      continue;
    }
    if (isNew) {
      changes.push({ path: rel, kind: 'new' });
      continue;
    }
    const removed = removedFrom(rel, original.toString('utf8'), text.toString('utf8'));
    if (removed.length && !mayRemove) {
      violations.push(`removed or rewrote lines in ${rel}: ${removed.slice(0, 5).join(' | ')}`);
    }
    changes.push({ path: rel, kind: 'edit', removed });
  }
  return { ok: violations.length === 0, violations, changes };
}

if (require.main === module) {
  try {
    const [origDir, stagedDir, noteRel, listFile] = process.argv.slice(2);
    const verdict = check(origDir, stagedDir, noteRel);
    if (listFile) {
      const list = verdict.ok ? verdict.changes.map((c) => `${c.kind}\t${c.path}\n`).join('') : '';
      fs.writeFileSync(listFile, list);
    }
    console.log(JSON.stringify(verdict, null, 1));
    process.exitCode = verdict.ok ? 0 : 1;
  } catch (error) {
    console.error(`validate: ${error.message}`);
    process.exitCode = 2;
  }
}

module.exports = { allowed, check };
