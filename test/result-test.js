/*
 * Tests the post-update notification by simulating the result JSON that
 * update-libs.ps1 writes before the IDE is reopened.
 */
'use strict';

const fs = require('fs');
const path = require('path');
const Module = require('module');
const { prepareTestEnvironment } = require('./helpers');

const env = prepareTestEnvironment();
const repo = env.repo;
const dataDir = env.dataDir;
fs.mkdirSync(dataDir, { recursive: true });

const events = [];
let commands = {};
const mockVscode = {
  env: { appRoot: env.appRoot },
  StatusBarAlignment: { Right: 2 },
  Uri: { file: (p) => ({ fsPath: p, path: p, toString: () => 'file:///' + p.replace(/\\/g, '/') }) },
  window: {
    createOutputChannel: () => ({ appendLine: () => {}, dispose: () => {}, show: () => {} }),
    createStatusBarItem: () => ({ text: '', tooltip: '', command: '', show() {}, dispose() {} }),
    showWarningMessage: async (...args) => { events.push({ type: 'warning', args }); return undefined; },
    showInformationMessage: async (...args) => { events.push({ type: 'info', args }); return undefined; },
    showErrorMessage: async (...args) => { events.push({ type: 'error', args }); return undefined; },
    showTextDocument: async () => {},
  },
  commands: {
    registerCommand: (id, fn) => { commands[id] = fn; return { dispose() {} }; },
    executeCommand: async () => undefined,
  },
  workspace: {
    getConfiguration: () => ({ get: (_k, d) => d }),
    openTextDocument: async () => ({}),
  },
};

const originalLoad = Module._load;
Module._load = function (request, parent, isMain) {
  if (request === 'vscode') return mockVscode;
  return originalLoad.apply(this, arguments);
};

function assert(cond, msg) {
  if (!cond) {
    console.error('ASSERT FAILED: ' + msg);
    process.exitCode = 1;
  } else {
    console.log('ok - ' + msg);
  }
}

async function runCase(name, result, expectedType) {
  events.length = 0;
  const resultPath = path.join(dataDir, 'last-result.json');
  const logPath = path.join(dataDir, 'update-test.log');
  fs.writeFileSync(logPath, 'test log\r\n', 'utf8');
  result.log = logPath;
  fs.writeFileSync(resultPath, JSON.stringify(result), 'utf8');

  const modPath = path.join(repo, 'out', 'extension.js');
  delete require.cache[require.resolve(modPath)];
  const ext = require(modPath);
  const subscriptions = [];
  ext.activate({ subscriptions, extensionPath: repo });
  await new Promise((r) => setTimeout(r, 1700));

  const note = events.find((e) => e.type === expectedType);
  assert(!!note, name + ': notification shown');
  if (note) {
    const msg = String(note.args[0]);
    console.log('  message: ' + msg);
    if (result.ok) {
      assert(msg.includes('更新完成'), name + ': success wording');
      assert(msg.includes('索引刷新失败'), name + ': index warning included');
      assert(note.args.includes('打开日志'), name + ': log action offered');
    } else {
      assert(msg.includes('更新失败'), name + ': failure wording');
      assert(msg.includes('已尝试 3 次'), name + ': attempts included');
      assert(note.args.includes('打开日志'), name + ': log action offered');
    }
  }
  assert(!fs.existsSync(resultPath), name + ': result file consumed');
}

(async () => {
  const now = new Date().toISOString();
  await runCase(
    'success',
    { ok: true, startedAt: now, finishedAt: now, attempts: 2, retries: 3, indexOk: false, log: '', summary: '', error: '' },
    'warning'
  );
  await runCase(
    'failure',
    { ok: false, startedAt: now, finishedAt: now, attempts: 3, retries: 3, indexOk: true, log: '', summary: '', error: 'arduino-cli lib upgrade failed after 3 attempt(s).' },
    'error'
  );
  process.exit(process.exitCode || 0);
})().catch((err) => {
  console.error(err);
  process.exit(1);
});
