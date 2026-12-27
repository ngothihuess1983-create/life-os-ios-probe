#!/usr/bin/env node
/**
 * Pre-push & CI privacy gate for the desensitized public ios/ repository.
 * Fails with exit code 1 if any tracked or candidate file contains personal
 * emails, Windows user paths, bearer tokens, private databases, or APK binaries.
 * Run with `--self-test` to verify deliberate negative cases are blocked.
 */
import { execFileSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';

const FORBIDDEN_EXTENSIONS = /\.(sqlite|sqlite3|db|token|ipa|apk|mobileprovision|p12|cer|key|pem)$/i;
const FORBIDDEN_PATTERNS = [
  { name: 'personal_email', re: /\b(?:haolongxv3|ngothihuess1983|yu\w{3,}|sa\w{3,})@(?:gmail|163|qq)\.com\b/i },
  { name: 'windows_abs_path', re: /(?:^|[\s"'`(])[A-Za-z]:\\(?:Users|AI)\\/i },
  { name: 'bearer_secret', re: /Bearer\s+[A-Za-z0-9_-]{24,}/ },
  { name: 'private_key_block', re: /-----BEGIN [A-Z ]*PRIVATE KEY-----/ },
  { name: 'raw_api_key', re: /\b(?:sk-[A-Za-z0-9]{20,}|ghp_[A-Za-z0-9]{20,}|AIza[0-9A-Za-z_-]{30,})\b/ },
];

export function scanContent(relPath, content) {
  const hits = [];
  if (FORBIDDEN_EXTENSIONS.test(relPath)) {
    hits.push({ file: relPath, line: 0, rule: 'forbidden_extension' });
    return hits;
  }
  const lines = content.split(/\r?\n/);
  for (let i = 0; i < lines.length; i++) {
    for (const rule of FORBIDDEN_PATTERNS) {
      if (rule.re.test(lines[i])) {
        hits.push({ file: relPath, line: i + 1, rule: rule.name });
      }
    }
  }
  return hits;
}

function selfTest() {
  const cases = [
    ['src/a.swift', 'let x = "haolongxv3@gmail.com"', 'personal_email'],
    ['src/b.swift', 'let p = "D:\\AI\\Projects\\life-os"', 'windows_abs_path'],
    ['src/c.swift', 'Authorization: Bearer AbCdEfGhIjKlMnOpQrStUvWxYz012345', 'bearer_secret'],
    ['hub.sqlite', 'binary', 'forbidden_extension'],
    ['src/clean.swift', 'let host = "192.168.31.86"', null],
  ];
  for (const [file, text, expected] of cases) {
    const found = scanContent(file, text);
    if (expected === null) {
      if (found.length !== 0) throw new Error(`False positive on ${file}: ${JSON.stringify(found)}`);
    } else if (!found.some(h => h.rule === expected)) {
      throw new Error(`Missed negative case ${expected} on ${file}`);
    }
  }
  console.log('[privacy-gate] self-test passed (4/4 negative cases blocked, 1/1 clean allowed)');
}

function scanRepo(repoDir) {
  const raw = execFileSync('git', ['-C', repoDir, 'ls-files', '-z'], { encoding: 'utf8' });
  const files = raw.split('\0').filter(Boolean);
  const violations = [];
  for (const rel of files) {
    if (rel === 'scripts/pre-push-privacy-check.mjs') continue;
    const full = resolve(repoDir, rel);
    let content = '';
    if (!FORBIDDEN_EXTENSIONS.test(rel)) {
      const buf = readFileSync(full);
      if (buf.includes(0)) continue; // skip PNG/binary assets
      content = buf.toString('utf8');
    }
    violations.push(...scanContent(rel, content));
  }
  if (violations.length > 0) {
    console.error('[privacy-gate] BLOCKED push due to potential privacy/secret leaks:');
    for (const v of violations) {
      console.error(`  - ${v.file}:${v.line} (${v.rule})`);
    }
    process.exit(1);
  }
  console.log(`[privacy-gate] OK (${files.length} tracked files clean)`);
}

if (process.argv.includes('--self-test')) {
  selfTest();
} else {
  const repoDir = resolve(import.meta.dirname, '..');
  scanRepo(repoDir);
}
