import assert from 'node:assert/strict';
import { spawnSync, execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';

const macOS = { skip: process.platform !== 'darwin' };
const appName = 'Codex Automatic Account Switcher.app';
const dmgName = 'Codex-Automatic-Account-Switcher-macos-arm64.dmg';
const resourceBundle = 'CodexAccountSwitcher_CodexAccountSwitcher.bundle';
const toolStub = `#!/usr/bin/env node
const fs = require('node:fs'), path = require('node:path'), cp = require('node:child_process');
const tool = path.basename(process.argv[1]), args = process.argv.slice(2);
fs.appendFileSync(process.env.TOOL_LOG, JSON.stringify({ tool, args }) + '\\n');
const stageCopy = tool === 'ditto' && args[0].endsWith('.app');
const stageSign = tool === 'codesign' && args.at(-1).includes('/stage/');
if (process.env.FAIL_TOOL === tool || (process.env.FAIL_TOOL === 'stage-ditto' && stageCopy)
    || (process.env.FAIL_TOOL === 'stage-codesign' && stageSign)) {
  if (tool === 'hdiutil') fs.writeFileSync(args.at(-1), 'incomplete image');
  process.exit(9);
}
if (tool === 'swift') {
  if (args.includes('--show-bin-path')) console.log(process.env.BUILD_DIR);
  else {
    fs.cpSync(process.env.RESOURCE_SOURCE, path.join(process.env.BUILD_DIR, ${JSON.stringify(resourceBundle)}), { recursive: true, verbatimSymlinks: true });
    console.log('Build complete!');
  }
}
if (tool === 'xcode-select') console.log('/Library/Developer/CommandLineTools');
if (tool === 'lipo') console.log(process.env.BINARY_ARCH || 'arm64');
if (tool === 'codesign') console.log('Signature checked.');
if (tool === 'ditto' || tool === 'shasum') {
  const result = cp.spawnSync('/usr/bin/' + tool, args, { stdio: 'inherit' });
  process.exit(result.status ?? 1);
}
if (tool === 'hdiutil') {
  const stage = args[args.indexOf('-srcfolder') + 1];
  const app = path.join(stage, ${JSON.stringify(appName)});
  const resources = path.join(app, 'Contents/Resources', ${JSON.stringify(resourceBundle)});
  fs.writeFileSync(args.at(-1), JSON.stringify({
    entries: fs.readdirSync(stage).sort(), applications: fs.readlinkSync(path.join(stage, 'Applications')),
    executableMode: fs.statSync(path.join(app, 'Contents/MacOS/CodexAccountSwitcher')).mode & 0o777,
    resourceLink: fs.readlinkSync(path.join(resources, 'bridge-link')),
    staleLogoPresent: fs.existsSync(path.join(resources, 'account-switcher-logo.png')),
    license: fs.readFileSync(path.join(app, 'Contents/Resources/LICENSE.txt'), 'utf8'),
    upstream: fs.readFileSync(path.join(app, 'Contents/Resources/UPSTREAM.md'), 'utf8'),
    temporaryMode: fs.statSync(path.dirname(stage)).mode & 0o777,
  }));
}
`;

function fixture(t) {
  const directory = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'switcher packaging ')));
  t.after(() => fs.rmSync(directory, { recursive: true, force: true }));
  const root = path.join(directory, 'project with spaces');
  const bin = path.join(directory, 'mock tools');
  const build = path.join(root, '.build/arm64-apple-macosx/release');
  for (const dir of [path.join(root, 'scripts'), path.join(root, 'assets'), bin, build]) {
    fs.mkdirSync(dir, { recursive: true });
  }
  for (const script of ['package-local-app.sh', 'package-dmg.sh']) {
    fs.copyFileSync(path.join('scripts', script), path.join(root, 'scripts', script));
  }
  fs.writeFileSync(path.join(root, 'assets/AppIcon.icns'), 'fixture icon');
  fs.writeFileSync(path.join(root, 'LICENSE'), 'MIT attribution fixture');
  fs.writeFileSync(path.join(root, 'UPSTREAM.md'), 'Upstream attribution fixture');
  fs.writeFileSync(path.join(root, '.env'), 'DO_NOT_PACKAGE');
  fs.writeFileSync(path.join(build, 'CodexAccountSwitcher'), 'fixture executable', { mode: 0o755 });
  const resources = path.join(build, resourceBundle);
  fs.mkdirSync(resources);
  fs.writeFileSync(path.join(resources, 'account-switcher-logo.png'), 'stale logo');
  fs.writeFileSync(path.join(build, 'cache-marker'), 'keep cached build output');
  const declaredResources = path.join(root, 'declared resources');
  fs.mkdirSync(declaredResources);
  fs.writeFileSync(path.join(declaredResources, 'codex_bridge.py'), 'fixture bridge');
  fs.writeFileSync(path.join(declaredResources, 'menu-bar-logo.pdf'), 'current logo');
  fs.symlinkSync('codex_bridge.py', path.join(declaredResources, 'bridge-link'));
  for (const tool of ['swift', 'xcode-select', 'codesign', 'lipo', 'hdiutil', 'ditto', 'shasum']) {
    fs.writeFileSync(path.join(bin, tool), toolStub, { mode: 0o755 });
  }
  const log = path.join(directory, 'tools.jsonl');
  const env = { ...process.env, PATH: `${bin}:${process.env.PATH}`, BUILD_DIR: build, RESOURCE_SOURCE: declaredResources, TOOL_LOG: log };
  for (const key of ['RELEASE_VERSION', 'SWIFT_BUILD_ARCH', 'CODESIGN_IDENTITY', 'FAIL_TOOL', 'BINARY_ARCH']) delete env[key];
  return {
    root, build, env,
    run: (script = 'package-dmg.sh', overrides = {}) => spawnSync('/bin/zsh', [path.join(root, 'scripts', script)], {
      env: { ...env, ...overrides }, encoding: 'utf8', timeout: 15_000,
    }),
    calls: () => fs.existsSync(log) ? fs.readFileSync(log, 'utf8').trim().split('\n').map(line => JSON.parse(line)) : [],
  };
}

test('local app packaging rebuilds declared resources, preserves cached output, and records release metadata', macOS, t => {
  const f = fixture(t);
  const result = f.run('package-local-app.sh');
  assert.equal(result.status, 0, result.stderr);
  const app = path.join(f.build, appName);
  assert.equal(result.stdout, `${app}\n`);
  const resources = path.join(app, 'Contents/Resources', resourceBundle);
  assert.equal(fs.existsSync(path.join(resources, 'account-switcher-logo.png')), false);
  assert.equal(fs.readFileSync(path.join(resources, 'menu-bar-logo.pdf'), 'utf8'), 'current logo');
  assert.equal(fs.readFileSync(path.join(f.build, 'cache-marker'), 'utf8'), 'keep cached build output');
  const readPlist = key => execFileSync('/usr/bin/plutil', ['-extract', key, 'raw', '-o', '-', path.join(app, 'Contents/Info.plist')], { encoding: 'utf8' }).trim();
  assert.equal(readPlist('CFBundleShortVersionString'), '0.3.0');
  assert.equal(readPlist('CFBundleVersion'), '0.3.0');
  assert.equal(readPlist('LSMinimumSystemVersion'), '14.0');
  assert.match(readPlist('NSHumanReadableCopyright'), /BroskiLabz.*MIT/);
  assert.ok(f.calls().some(({ tool, args }) => tool === 'codesign' && args.includes('--sign') && args.includes('-')));
  assert.ok(f.calls().some(({ tool, args }) => tool === 'swift' && args.includes('--build-system') && args.includes('native')));
});

test('DMG contains only the app and Applications shortcut, with a portable SHA-256 checksum', macOS, t => {
  const f = fixture(t);
  const result = f.run();
  assert.equal(result.status, 0, result.stderr);
  const output = path.join(f.root, 'dist/0.3.0');
  const dmg = path.join(output, dmgName);
  assert.equal(result.stdout, `${dmg}\n${dmg}.sha256\n`);
  assert.deepEqual(JSON.parse(fs.readFileSync(dmg, 'utf8')), {
    entries: ['Applications', appName], applications: '/Applications', executableMode: 0o755,
    resourceLink: 'codex_bridge.py', staleLogoPresent: false, license: 'MIT attribution fixture', upstream: 'Upstream attribution fixture', temporaryMode: 0o700,
  });
  assert.match(execFileSync('/usr/bin/shasum', ['-a', '256', '-c', `${dmgName}.sha256`], { cwd: output, encoding: 'utf8' }), /OK/);
  const calls = f.calls();
  assert.ok(calls.filter(({ tool }) => tool === 'swift').every(({ args }) => args.includes('--arch') && args.includes('arm64')));
  assert.ok(calls.some(({ tool, args }) => tool === 'hdiutil' && args.includes('UDZO')));
  assert.deepEqual(fs.readdirSync(path.join(f.root, 'dist')), ['0.3.0']);
});

test('invalid versions and conflicting architectures fail before invoking build tools', macOS, t => {
  const f = fixture(t);
  for (const version of ['../outside', '0.03.0', '0.3', '0.3.0\n', '0.3.0-rc1']) {
    const result = f.run('package-local-app.sh', { RELEASE_VERSION: version });
    assert.notEqual(result.status, 0);
    assert.match(result.stderr, /RELEASE_VERSION must/);
  }
  assert.notEqual(f.run('package-dmg.sh', { SWIFT_BUILD_ARCH: 'x86_64' }).status, 0);
  assert.deepEqual(f.calls(), []);
});

test('an incorrectly built architecture never produces a DMG', macOS, t => {
  const f = fixture(t);
  const result = f.run('package-dmg.sh', { BINARY_ARCH: 'x86_64' });
  assert.notEqual(result.status, 0);
  assert.match(result.stderr, /Expected an arm64/);
  assert.equal(fs.existsSync(path.join(f.root, 'dist')), false);
});

test('failed staging, signature verification, image creation, or checksum leaves no partial release', macOS, async t => {
  for (const fail of ['stage-ditto', 'stage-codesign', 'hdiutil', 'shasum']) {
    await t.test(fail, t => {
      const f = fixture(t);
      const result = f.run('package-dmg.sh', { FAIL_TOOL: fail });
      assert.notEqual(result.status, 0);
      assert.deepEqual(fs.readdirSync(path.join(f.root, 'dist')), []);
    });
  }
});

test('packaging preserves existing artifacts and rejects build paths outside the checkout', macOS, t => {
  const f = fixture(t);
  const output = path.join(f.root, 'dist/0.3.0');
  fs.mkdirSync(output, { recursive: true });
  fs.writeFileSync(path.join(output, dmgName), 'keep this release');
  assert.notEqual(f.run().status, 0);
  assert.equal(fs.readFileSync(path.join(output, dmgName), 'utf8'), 'keep this release');
  assert.deepEqual(fs.readdirSync(path.join(f.root, 'dist')), ['0.3.0']);
  const outside = path.join(path.dirname(f.root), 'outside');
  fs.mkdirSync(path.join(outside, resourceBundle), { recursive: true });
  fs.writeFileSync(path.join(outside, resourceBundle, 'keep-resource.txt'), 'keep this resource');
  fs.writeFileSync(path.join(outside, 'CodexAccountSwitcher'), 'outside executable');
  const app = path.join(outside, appName);
  fs.mkdirSync(app);
  fs.writeFileSync(path.join(app, 'keep.txt'), 'keep this app');
  const result = f.run('package-local-app.sh', { BUILD_DIR: outside });
  assert.notEqual(result.status, 0);
  assert.match(result.stderr, /Expected app build outputs under/);
  assert.equal(fs.readFileSync(path.join(app, 'keep.txt'), 'utf8'), 'keep this app');
  assert.equal(fs.readFileSync(path.join(outside, resourceBundle, 'keep-resource.txt'), 'utf8'), 'keep this resource');
});
