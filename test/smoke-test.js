/*
 * Smoke test for the compiled extension, without starting Electron or Arduino IDE.
 * It mocks the vscode API and child_process.spawn, then invokes the update command.
 *
 * Run from the project root:
 *   node test\smoke-test.js
 */
'use strict';

const fs = require('fs');
const path = require('path');
const Module = require('module');
const { EventEmitter } = require('events');
const { prepareTestEnvironment } = require('./helpers');

const env = prepareTestEnvironment();
const repo = env.repo;

const events = [];
const commands = {};
let statusItem;
let confirmation = '继续并更新';
let spawnCalls = [];

const mockVscode = {
  env: {
    appRoot: env.appRoot,
  },
  StatusBarAlignment: { Right: 2 },
  Uri: {
    file: (p) => ({ fsPath: p, path: p, toString: () => 'file:///' + p.replace(/\\/g, '/') }),
  },
  window: {
    createOutputChannel: () => ({ appendLine: () => {}, dispose: () => {}, show: () => {} }),
    createStatusBarItem: () => {
      statusItem = {
        text: '',
        tooltip: '',
        command: '',
        shown: false,
        show() { this.shown = true; events.push('status.show'); },
        dispose() {},
      };
      return statusItem;
    },
    showWarningMessage: async (message, options, ...items) => {
      events.push({ type: 'warning', message, options, items });
      return confirmation;
    },
    showInformationMessage: async (...args) => {
      events.push({ type: 'info', args });
      return undefined;
    },
    showErrorMessage: async (...args) => {
      events.push({ type: 'error', args });
      return undefined;
    },
    showTextDocument: async () => {
      events.push('showTextDocument');
    },
  },
  commands: {
    registerCommand: (id, fn) => {
      commands[id] = fn;
      events.push('register:' + id);
      return { dispose() {} };
    },
    executeCommand: async (id, ...args) => {
      events.push({ type: 'execute', id, args });
      return undefined;
    },
  },
  workspace: {
    getConfiguration: () => ({
      get: (key, fallback) => {
        if (key === 'retries') return 2;
        if (key === 'attemptTimeoutSec') return 120;
        if (key === 'updateIndexFirst') return true;
        return fallback;
      },
    }),
    openTextDocument: async () => ({}),
  },
};

const mockChildProcess = {
  spawn: (exe, args, options) => {
    spawnCalls.push({ exe, args, options });
    events.push({ type: 'spawn', exe, args, options });
    const child = new EventEmitter();
    child.pid = 4242;
    child.exitCode = null;
    child.unref = () => { events.push('child.unref'); };
    child.kill = () => { events.push('child.kill'); };
    // Simulate the launcher opening the helper: helper writes ready, then the
    // tiny launcher process exits with code 0.
    const idx = args.indexOf('-ReadyFile');
    if (idx >= 0 && args[idx + 1]) {
      const ready = args[idx + 1];
      fs.mkdirSync(path.dirname(ready), { recursive: true });
      fs.writeFileSync(ready, '4242', 'utf8');
    }
    setTimeout(() => {
      child.exitCode = 0;
      child.emit('exit', 0, null);
    }, 300);
    return child;
  },
};

const originalLoad = Module._load;
Module._load = function (request, parent, isMain) {
  if (request === 'vscode') return mockVscode;
  if (request === 'child_process') return mockChildProcess;
  return originalLoad.apply(this, arguments);
};

function assert(condition, message) {
  if (!condition) {
    console.error('ASSERT FAILED: ' + message);
    process.exitCode = 1;
  } else {
    console.log('ok - ' + message);
  }
}

(async () => {
  const ext = require(path.join(repo, 'out', 'extension.js'));
  const subscriptions = [];
  ext.activate({
    subscriptions,
    extensionPath: repo,
    extensionUri: mockVscode.Uri.file(repo),
  });

  assert(!!commands['arduinoLibUpdater.updateAll'], 'update command registered');
  assert(!!commands['arduinoLibUpdater.openLog'], 'open-log command registered');
  assert(!!statusItem && statusItem.shown, 'status bar item shown');
  assert(statusItem.command === 'arduinoLibUpdater.updateAll', 'status bar item triggers update command');
  assert(statusItem.text.includes('更新库'), 'status bar label is set');

  await commands['arduinoLibUpdater.updateAll']();
  await new Promise((r) => setTimeout(r, 1300));

  assert(spawnCalls.length === 1, 'helper spawned exactly once');
  if (spawnCalls.length === 1) {
    const args = spawnCalls[0].args;
    const joined = args.join(' ');
    assert(args.includes('-Retries') && args[args.indexOf('-Retries') + 1] === '2', 'retries setting passed');
    assert(args.includes('-AttemptTimeoutSec') && args[args.indexOf('-AttemptTimeoutSec') + 1] === '120', 'timeout setting passed');
    assert(args.includes('-ReadyFile'), 'ready file passed');
    assert(!args.includes('-SkipIndexUpdate'), 'index update not skipped');
    assert(joined.includes('launch-helper.ps1'), 'launcher script path passed');
    assert(spawnCalls[0].options.detached === false, 'launcher is not detached (helper survives via Start-Process)');
    assert(spawnCalls[0].options.windowsHide === true, 'launcher window is hidden');
    assert(spawnCalls[0].options.stdio === 'ignore', 'launcher stdio is ignored');
  }

  const execs = events.filter((e) => e && e.type === 'execute').map((e) => e.id);
  assert(execs.includes('workbench.action.files.saveAll'), 'saveAll executed');
  assert(!execs.includes('workbench.action.quit'), 'does not rely on the unavailable quit command');

  const errors = events.filter((e) => e && e.type === 'error');
  assert(errors.length === 0, 'no error notifications fired');
  assert(events.some((e) => e && e.type === 'warning' && e.options && e.options.modal === true), 'confirmation used a modal dialog');

  console.log('\nEvents:');
  for (const e of events) {
    if (typeof e === 'string') console.log('  ' + e);
    else if (e.type === 'execute' || e.type === 'spawn') console.log('  ' + JSON.stringify(e));
    else if (e.type === 'warning') console.log('  warning: ' + e.message);
  }

  await new Promise((r) => setTimeout(r, 100));
  process.exit(process.exitCode || 0);
})().catch((err) => {
  console.error(err);
  process.exit(1);
});
