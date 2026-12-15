/*
 * End-to-end-ish test of the real extension spawn path:
 *   extension -> hidden launch-helper.ps1 -> Start-Process -> dummy helper
 * No real Arduino IDE is closed; vscode.commands.executeCommand('workbench.action.quit')
 * is mocked, and the dummy helper does not touch the IDE.
 *
 * Run from the project root:
 *   node test\live-spawn-test.js
 *
 * It is fully self-contained: the IDE installation, config and data directory
 * are fake, and only a dummy helper is launched.
 */
'use strict';

const fs = require('fs');
const path = require('path');
const Module = require('module');
const { prepareTestEnvironment } = require('./helpers');

const env = prepareTestEnvironment();
const repo = env.repo;
const extRoot = path.join(env.base, 'extension');
fs.mkdirSync(path.join(extRoot, 'resources'), { recursive: true });

// Production launcher + a dummy helper that only records its arguments and
// writes the ready file (never closes the IDE).
fs.copyFileSync(
  path.join(repo, 'resources', 'launch-helper.ps1'),
  path.join(extRoot, 'resources', 'launch-helper.ps1')
);
const dummyHelper = String.raw`[CmdletBinding()]
param(
  [Parameter(Mandatory=$true)][string]$IdeExe,
  [Parameter(Mandatory=$true)][string]$Cli,
  [Parameter(Mandatory=$true)][string]$Config,
  [Parameter(Mandatory=$true)][string]$LogFile,
  [Parameter(Mandatory=$true)][string]$ResultFile,
  [Parameter(Mandatory=$true)][string]$ReadyFile,
  [int]$Retries = 3,
  [int]$AttemptTimeoutSec = 300,
  [int]$CloseTimeoutSec = 45,
  [switch]$SkipIndexUpdate,
  [switch]$DryRun
)
$dir = Split-Path -Parent $PSCommandPath
@(
  "IdeExe=$IdeExe",
  "Cli=$Cli",
  "Config=$Config",
  "LogFile=$LogFile",
  "ResultFile=$ResultFile",
  "ReadyFile=$ReadyFile",
  "Retries=$Retries",
  "AttemptTimeoutSec=$AttemptTimeoutSec",
  "CloseTimeoutSec=$CloseTimeoutSec",
  "SkipIndexUpdate=$($SkipIndexUpdate.IsPresent)",
  "DryRun=$($DryRun.IsPresent)"
) | Set-Content -LiteralPath (Join-Path $dir 'received-args.txt') -Encoding UTF8
[System.IO.File]::WriteAllText($ReadyFile, [string]$PID, (New-Object System.Text.UTF8Encoding($false)))
Start-Sleep -Milliseconds 400
`;
fs.writeFileSync(path.join(extRoot, 'resources', 'update-libs.ps1'), dummyHelper, 'utf8');

const events = [];
let confirm = '继续并更新';
const commands = {};
const mockVscode = {
  env: { appRoot: env.appRoot },
  StatusBarAlignment: { Right: 2 },
  Uri: { file: (p) => ({ fsPath: p, path: p, toString: () => 'file:///' + p.replace(/\\/g, '/') }) },
  window: {
    createOutputChannel: () => ({ appendLine: () => {}, dispose: () => {}, show: () => {} }),
    createStatusBarItem: () => ({ text: '', tooltip: '', command: '', show() {}, dispose() {} }),
    showWarningMessage: async (message, options, ...items) => {
      events.push({ type: 'warning', message, options, items });
      return confirm;
    },
    showInformationMessage: async (...args) => { events.push({ type: 'info', args }); return undefined; },
    showErrorMessage: async (...args) => { events.push({ type: 'error', args }); return undefined; },
    showTextDocument: async () => {},
  },
  commands: {
    registerCommand: (id, fn) => { commands[id] = fn; return { dispose() {} }; },
    executeCommand: async (id, ...args) => {
      events.push({ type: 'execute', id, args });
      return undefined;
    },
  },
  workspace: {
    getConfiguration: () => ({
      get: (key, fallback) => {
        if (key === 'retries') return 2;
        if (key === 'attemptTimeoutSec') return 60;
        if (key === 'updateIndexFirst') return true;
        return fallback;
      },
    }),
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

(async () => {
  const ext = require(path.join(repo, 'out', 'extension.js'));
  const subscriptions = [];
  ext.activate({ subscriptions, extensionPath: extRoot });

  console.log('runtime=' + process.execPath + ' ELECTRON_RUN_AS_NODE=' + process.env.ELECTRON_RUN_AS_NODE);
  await commands['arduinoLibUpdater.updateAll']();
  await new Promise((r) => setTimeout(r, 1000));

  const errors = events.filter((e) => e.type === 'error');
  const quit = events.find((e) => e.type === 'execute' && e.id === 'workbench.action.quit');
  const receivedFile = path.join(extRoot, 'resources', 'received-args.txt');
  const received = fs.existsSync(receivedFile)
    ? fs.readFileSync(receivedFile, 'utf8').replace(/^\uFEFF/, '')
    : '';
  console.log('\nreceived args:\n' + received);

  assert(!quit, 'plugin does not call the unregistered workbench.action.quit command');
  assert(errors.length === 0, 'no error notification');
  assert(received.includes('IdeExe=' + env.ideExe), 'IDE path with spaces passed intact');
  assert(received.includes('Retries=2'), 'retries setting passed');
  assert(received.includes('AttemptTimeoutSec=60'), 'timeout setting passed');
  assert(received.includes('SkipIndexUpdate=False'), 'index update flag passed');
  const plog = path.join(env.dataDir, 'plugin.log');
  const plogText = fs.existsSync(plog) ? fs.readFileSync(plog, 'utf8') : '';
  console.log('\nplugin.log tail:\n' + plogText.split(/\r?\n/).slice(-8).join('\n'));
  assert(plogText.includes('Starting updater launcher:'), 'launcher was started by the plugin');
  assert(plogText.includes('Helper ready'), 'helper ready file observed by plugin');

  process.exit(process.exitCode || 0);
})().catch((err) => {
  console.error(err);
  process.exit(1);
});
