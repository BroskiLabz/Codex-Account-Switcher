import assert from 'node:assert/strict';
import test from 'node:test';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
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
