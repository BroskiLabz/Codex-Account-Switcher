import assert from 'node:assert/strict';
import test from 'node:test';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { validateReleaseTag } from '../validate-release-tag.mjs';

test('release tags match both supported macOS version sources', () => {
  const version = fs.readFileSync('Sources/SwitcherCore/Models.swift', 'utf8')
    .match(/public static let current = "([^"]+)"/)[1];
  assert.equal(validateReleaseTag(`v${version}`), version);
  for (const tag of [`macos-v${version}`, `windows-v${version}`, 'v01.1.0', 'v0.1', 'v0.1.0-rc1', 'v999.0.0']) {
    assert.throws(() => validateReleaseTag(tag));
  }
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'switcher-version-'));
  try {
    for (const file of ['Sources/SwitcherCore/Models.swift', 'scripts/package-local-app.sh']) {
      fs.mkdirSync(path.dirname(path.join(root, file)), { recursive: true });
      fs.copyFileSync(file, path.join(root, file));
    }
    const script = path.join(root, 'scripts/package-local-app.sh');
    fs.writeFileSync(script, fs.readFileSync(script, 'utf8').replace(`RELEASE_VERSION:-${version}`, 'RELEASE_VERSION:-999.0.0'));
    assert.throws(() => validateReleaseTag(`v${version}`, root), /macOS version sources/);
  } finally { fs.rmSync(root, { recursive: true }); }
});

test('CI verifies and packages the supported app without publishing an upstream update', () => {
  const workflow = fs.readFileSync('.github/workflows/ci.yml', 'utf8');
  for (const check of ['scripts/run-tests.sh', 'test_bridge.py', 'scripts/package-local-app.sh', 'scripts/tests/*.test.mjs']) {
    assert.ok(workflow.includes(check), `Missing supported check: ${check}`);
  }
  assert.doesNotMatch(workflow, /gh release create|prepare-feeds|windows\//);
  const packageScript = fs.readFileSync('scripts/package-local-app.sh', 'utf8');
  assert.doesNotMatch(packageScript, /SUFeedURL|SUPublicEDKey|liuzhao1225/);
});


test('the extracted release surface needs neither omitted projects nor upstream signing keys', () => {
  for (const file of ['scripts/package-windows.ps1', 'scripts/prepare-feeds.mjs',
    'scripts/sign-windows-update.mjs', 'scripts/sparkle-public-key.txt', 'scripts/tests/site-language.test.mjs']) {
    assert.equal(fs.existsSync(file), false, `Unsupported upstream surface remains: ${file}`);
  }
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'switcher-sha256-'));
  try {
    execFileSync('git', ['init', '--quiet', directory], { env: { ...process.env, GIT_DEFAULT_HASH: 'sha256' } });
    assert.equal(execFileSync('git', ['-C', directory, 'rev-parse', '--show-object-format'], { encoding: 'utf8' }).trim(), 'sha256');
  } finally { fs.rmSync(directory, { recursive: true }); }
  const workflow = fs.readFileSync('.github/workflows/ci.yml', 'utf8');
  assert.match(workflow, /GIT_DEFAULT_HASH: sha256/);
  assert.match(workflow, /DEVELOPER_DIR: \/Applications\/Xcode_26\.2\.app/);
  assert.match(workflow, /ditto -c -k --sequesterRsrc --keepParent/);
});
