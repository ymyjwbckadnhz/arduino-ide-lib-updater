import * as vscode from 'vscode';
import * as fs from 'fs';
import * as path from 'path';
import * as os from 'os';
import * as net from 'net';
import { spawn, ChildProcess } from 'child_process';

const CMD_UPDATE = 'arduinoLibUpdater.updateAll';
const CMD_OPEN_LOG = 'arduinoLibUpdater.openLog';
const STATUS_TEXT = '$(cloud-download) 更新库';
const STATUS_BUSY_TEXT = '$(sync~spin) 更新库';
const STATUS_TOOLTIP = '点击：关闭 Arduino IDE → arduino-cli 更新全部库（失败自动重试）→ 自动重开';
const DATA_DIR = path.join(process.env.LOCALAPPDATA || os.tmpdir(), 'ArduinoLibUpdater');
const RESULT_FILE = path.join(DATA_DIR, 'last-result.json');
const LOCK_FILE = path.join(DATA_DIR, 'updater.lock');
const READY_FILE = path.join(DATA_DIR, 'helper.ready');
const PLUGIN_LOG = path.join(DATA_DIR, 'plugin.log');

let channel: vscode.OutputChannel | undefined;
let statusItem: vscode.StatusBarItem | undefined;
let busy = false;
let lastLogPath = '';

interface UpdateResult {
  ok: boolean;
  startedAt?: string;
  finishedAt?: string;
  attempts?: number;
  retries?: number;
  indexOk?: boolean;
  log?: string;
  summary?: string;
  error?: string;
}

// ---------------------------------------------------------------- helpers

function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function clamp(value: number, min: number, max: number): number {
  if (!Number.isFinite(value)) return min;
  return Math.min(max, Math.max(min, value));
}

function ensureDataDir(): void {
  try {
    if (!fs.existsSync(DATA_DIR)) {
      fs.mkdirSync(DATA_DIR, { recursive: true });
    }
  } catch {
    /* ignore */
  }
}

function logPlugin(message: string): void {
  const line = `[${new Date().toISOString()}] ${message}`;
  try {
    ensureDataDir();
    fs.appendFileSync(PLUGIN_LOG, line + '\r\n', 'utf8');
  } catch {
    /* ignore */
  }
  channel?.appendLine(message);
}

function pad2(n: number): string {
  return n < 10 ? '0' + n : String(n);
}

function formatStamp(d: Date): string {
  return (
    String(d.getFullYear()) +
    pad2(d.getMonth() + 1) +
    pad2(d.getDate()) +
    '-' +
    pad2(d.getHours()) +
    pad2(d.getMinutes()) +
    pad2(d.getSeconds())
  );
}

function readText(filePath: string): string {
  return fs.readFileSync(filePath, 'utf8').replace(/^\uFEFF/, '');
}

function readTail(filePath: string, maxChars: number): string {
  try {
    const text = readText(filePath);
    return text.length > maxChars ? text.slice(-maxChars) : text;
  } catch {
    return '';
  }
}

function setStatus(updating: boolean): void {
  if (!statusItem) return;
  statusItem.text = updating ? STATUS_BUSY_TEXT : STATUS_TEXT;
  statusItem.tooltip = updating ? '正在关闭 Arduino IDE 并更新库…' : STATUS_TOOLTIP;
}

function getAppRoots(): string[] {
  const roots: string[] = [];
  const appRoot: string | undefined = (vscode.env as any).appRoot;
  if (typeof appRoot === 'string' && appRoot) roots.push(appRoot);

  const exec = process.execPath || '';
  if (/Arduino IDE\.exe$/i.test(exec)) {
    roots.push(path.join(path.dirname(exec), 'resources', 'app'));
  }

  const unique: string[] = [];
  for (const root of roots) {
    if (root && !unique.includes(root)) unique.push(root);
  }
  return unique;
}

function findCli(): string | undefined {
  for (const root of getAppRoots()) {
    const candidate = path.join(root, 'lib', 'backend', 'resources', 'arduino-cli.exe');
    try {
      if (fs.existsSync(candidate)) return candidate;
    } catch {
      /* ignore */
    }
  }
  return undefined;
}

function findIdeExe(): string | undefined {
  const exec = process.execPath || '';
  if (/Arduino IDE\.exe$/i.test(exec)) return exec;

  for (const appRoot of getAppRoots()) {
    const candidate = path.resolve(appRoot, '..', '..', 'Arduino IDE.exe');
    try {
      if (fs.existsSync(candidate)) return candidate;
    } catch {
      /* ignore */
    }
  }
  return undefined;
}

function getPowerShellExe(): string {
  const root = process.env.SystemRoot;
  if (root) {
    const candidate = path.join(root, 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe');
    try {
      if (fs.existsSync(candidate)) return candidate;
    } catch {
      /* ignore */
    }
  }
  return 'powershell.exe';
}

interface ProxyInfo {
  raw: string;
  host: string;
  port: number;
}

function readProxy(configPath: string): ProxyInfo | null {
  try {
    const text = readText(configPath);
    const m = text.match(/^\s*proxy:\s*["']?([^"'\s#]+)["']?/m);
    if (!m) return null;
    const raw = m[1];
    try {
      const u = new URL(raw);
      if (u.hostname && u.port) {
        return { raw, host: u.hostname, port: Number(u.port) };
      }
    } catch {
      /* ignore */
    }
  } catch {
    /* ignore */
  }
  return null;
}

function isTcpReachable(host: string, port: number, timeoutMs = 1500): Promise<boolean> {
  return new Promise((resolve) => {
    let done = false;
    const socket = net.connect({ host, port });
    const finish = (ok: boolean) => {
      if (done) return;
      done = true;
      try {
        socket.destroy();
      } catch {
        /* ignore */
      }
      resolve(ok);
    };
    socket.setTimeout(timeoutMs);
    socket.once('connect', () => finish(true));
    socket.once('timeout', () => finish(false));
    socket.once('error', () => finish(false));
  });
}

function readLockPid(): number | undefined {
  try {
    if (!fs.existsSync(LOCK_FILE)) return undefined;
    const txt = readText(LOCK_FILE).trim();
    if (!/^\d+$/.test(txt)) return undefined;
    return Number(txt);
  } catch {
    return undefined;
  }
}

function isUpdaterRunning(): boolean {
  const pid = readLockPid();
  if (!pid) return false;
  try {
    process.kill(pid, 0);
    return true;
  } catch {
    return false;
  }
}

function listLogs(): string[] {
  try {
    if (!fs.existsSync(DATA_DIR)) return [];
    return fs
      .readdirSync(DATA_DIR)
      .filter((name) => /^update-.*\.log$/.test(name))
      .map((name) => path.join(DATA_DIR, name))
      .sort((a, b) => {
        try {
          return fs.statSync(b).mtimeMs - fs.statSync(a).mtimeMs;
        } catch {
          return 0;
        }
      });
  } catch {
    return [];
  }
}

function pruneLogs(): void {
  try {
    const logs = listLogs();
    for (const old of logs.slice(20)) {
      try {
        fs.unlinkSync(old);
      } catch {
        /* ignore */
      }
    }
  } catch {
    /* ignore */
  }
}

async function openLogFile(filePath?: string, allowFallback = true): Promise<void> {
  let target = filePath || '';
  if ((!target || !fs.existsSync(target)) && allowFallback) {
    const logs = listLogs();
    target = logs.length > 0 ? logs[0] : '';
  }
  if (!target || !fs.existsSync(target)) {
    if (filePath) {
      vscode.window.showInformationMessage(`没有找到这次更新的日志：${filePath}`);
    } else {
      vscode.window.showInformationMessage('还没有可打开的更新日志。');
    }
    return;
  }
  lastLogPath = target;
  try {
    const doc = await vscode.workspace.openTextDocument(vscode.Uri.file(target));
    await vscode.window.showTextDocument(doc, { preview: true });
  } catch (err: any) {
    vscode.window.showErrorMessage(`打开日志失败：${err?.message ?? err}`);
  }
}

async function notifyLastResult(): Promise<void> {
  if (isUpdaterRunning()) {
    logPlugin('Updater is still running; skip the previous result notification.');
    return;
  }
  if (!fs.existsSync(RESULT_FILE)) return;

  let result: UpdateResult | undefined;
  try {
    const raw = readText(RESULT_FILE);
    result = JSON.parse(raw) as UpdateResult;
  } catch (err: any) {
    logPlugin(`Cannot parse result file: ${err?.message ?? err}`);
    try {
      fs.unlinkSync(RESULT_FILE);
    } catch {
      /* ignore */
    }
    return;
  }

  // Consume the result so it is only announced once.
  try {
    fs.unlinkSync(RESULT_FILE);
  } catch {
    /* ignore */
  }

  if (!result) return;
  if (result.log) lastLogPath = result.log;
  logPlugin(
    `Result notification: ok=${result.ok}, attempts=${result.attempts ?? 0}, indexOk=${result.indexOk ?? 'n/a'}, log=${result.log || '(none)'}`
  );

  const finishedMs = result.finishedAt ? Date.parse(result.finishedAt) : NaN;
  if (Number.isFinite(finishedMs)) {
    const age = Date.now() - finishedMs;
    if (age < 0 || age > 24 * 60 * 60 * 1000) {
      logPlugin('Ignoring a stale update result.');
      return;
    }
  }

  const attempts = typeof result.attempts === 'number' ? result.attempts : undefined;
  let message: string;
  let action: string | undefined;

  if (result.ok) {
    message = 'Arduino 库更新完成';
    if (attempts && attempts > 1) message += `（第 ${attempts} 次尝试成功）`;
    message += '。';
    if (result.indexOk === false) {
      message += ' 注意：索引刷新失败，升级使用了本地缓存。';
    }
    action = await vscode.window.showWarningMessage(message, '打开日志');
  } else {
    const detail = (result.error || '详见日志').trim();
    message = 'Arduino 库更新失败';
    if (attempts && attempts > 0) message += `（已尝试 ${attempts} 次）`;
    message += `：${detail}`;
    action = await vscode.window.showErrorMessage(message, '打开日志');
  }

  if (action === '打开日志') {
    await openLogFile(result.log, false);
  }
}

// ---------------------------------------------------------------- main command

async function updateAll(context: vscode.ExtensionContext): Promise<void> {
  if (busy) {
    vscode.window.showInformationMessage('库更新正在进行中，请稍候…');
    return;
  }
  if (process.platform !== 'win32') {
    vscode.window.showErrorMessage('这个插件目前只支持 Windows。');
    return;
  }

  if (isUpdaterRunning()) {
    vscode.window.showWarningMessage('上一次库更新仍在后台运行，请等待它完成后再试。');
    return;
  }

  const ideExe = findIdeExe();
  const cli = findCli();
  const config = path.join(os.homedir(), '.arduinoIDE', 'arduino-cli.yaml');
  const script = path.join(context.extensionPath, 'resources', 'update-libs.ps1');
  const launcher = path.join(context.extensionPath, 'resources', 'launch-helper.ps1');

  if (!ideExe) {
    vscode.window.showErrorMessage('找不到 Arduino IDE.exe，无法自动重开 IDE。');
    return;
  }
  if (!cli) {
    vscode.window.showErrorMessage('找不到 Arduino IDE 自带的 arduino-cli.exe。');
    return;
  }
  if (!fs.existsSync(config)) {
    vscode.window.showErrorMessage(`找不到 arduino-cli 配置文件：${config}`);
    return;
  }
  if (!fs.existsSync(script)) {
    vscode.window.showErrorMessage(`找不到更新助手脚本：${script}`);
    return;
  }
  if (!fs.existsSync(launcher)) {
    vscode.window.showErrorMessage(`找不到更新启动器脚本：${launcher}`);
    return;
  }

  const cfg = vscode.workspace.getConfiguration('arduinoLibUpdater');
  const retries = clamp(Number(cfg.get('retries', 3)), 1, 6);
  const attemptTimeoutSec = clamp(Number(cfg.get('attemptTimeoutSec', 300)), 30, 1800);
  const updateIndexFirst = cfg.get<boolean>('updateIndexFirst', true) !== false;

  const details: string[] = [
    '未保存的内容请先保存；IDE 会关闭、更新、再自动打开。',
    '更新期间请不要关闭弹出的黑色控制台窗口。',
    '如果重开的 IDE 在 60 秒内没有就绪，助手会尝试关闭它并重开一次；仍无法关闭时会强制结束卡住的 IDE。',
  ];
  const proxy = readProxy(config);
  if (proxy) {
    const reachable = await isTcpReachable(proxy.host, proxy.port);
    if (!reachable) {
      details.push(`检测到代理 ${proxy.raw} 当前不可达，更新很可能失败。建议先启动 Clash 再试。`);
    }
  }

  const choice = await vscode.window.showWarningMessage(
    '关闭 Arduino IDE，并用 arduino-cli 更新全部库？',
    { modal: true, detail: details.join('\n') },
    '继续并更新',
    '取消'
  );
  if (choice !== '继续并更新') return;

  busy = true;
  setStatus(true);
  let spawned = false;
  try {
    // Best effort: save every dirty editor before the window is closed.
    try {
      await vscode.commands.executeCommand('workbench.action.files.saveAll');
    } catch (err: any) {
      logPlugin(`saveAll failed (continuing): ${err?.message ?? err}`);
    }

    ensureDataDir();
    pruneLogs();

    const stamp = formatStamp(new Date());
    const logFile = path.join(DATA_DIR, `update-${stamp}.log`);
    const runResultFile = RESULT_FILE;
    for (const stale of [READY_FILE, runResultFile]) {
      try {
        if (fs.existsSync(stale)) fs.unlinkSync(stale);
      } catch {
        /* ignore */
      }
    }

    const psExe = getPowerShellExe();
    const psArgs = [
      '-NoProfile',
      '-ExecutionPolicy',
      'Bypass',
      '-File',
      launcher,
      '-IdeExe',
      ideExe,
      '-Cli',
      cli,
      '-Config',
      config,
      '-LogFile',
      logFile,
      '-ResultFile',
      runResultFile,
      '-ReadyFile',
      READY_FILE,
      '-Retries',
      String(retries),
      '-AttemptTimeoutSec',
      String(attemptTimeoutSec),
      '-CloseTimeoutSec',
      '45',
    ];
    if (!updateIndexFirst) psArgs.push('-SkipIndexUpdate');

    logPlugin(`Starting updater launcher: ${psExe} ${psArgs.join(' ')}`);

    let spawnError = '';
    let launcherExitCode: number | null = null;
    let child: ChildProcess | undefined;
    try {
      child = spawn(psExe, psArgs, { detached: false, stdio: 'ignore', windowsHide: true });
      child.on('error', (err) => {
        spawnError = err?.message || String(err);
        logPlugin(`Launcher spawn error: ${spawnError}`);
      });
      child.on('exit', (code) => {
        launcherExitCode = code;
        logPlugin(`Launcher exited with code ${code}.`);
      });
    } catch (err: any) {
      spawnError = err?.message || String(err);
      logPlugin(`Launcher spawn threw: ${spawnError}`);
    }
    spawned = true;

    // The launcher exits immediately after opening the real helper in its own
    // console window. Wait for the helper's ready file, and do NOT treat the
    // launcher's exit as a failure.
    const deadline = Date.now() + 15000;
    let ready = false;
    while (Date.now() < deadline) {
      if (fs.existsSync(READY_FILE)) {
        ready = true;
        break;
      }
      if (spawnError) break;
      if (launcherExitCode !== null && launcherExitCode !== 0) {
        await sleep(500);
        if (fs.existsSync(READY_FILE)) ready = true;
        break;
      }
      await sleep(150);
    }

    if (!ready) {
      try {
        child?.kill();
      } catch {
        /* ignore */
      }
      // If the helper did start and acquired the lock but failed before writing
      // ready, stop it so it does not wait for an IDE that will never close.
      const stuckPid = readLockPid();
      if (stuckPid) {
        try {
          process.kill(stuckPid);
        } catch {
          /* ignore */
        }
      }
      const tail = readTail(logFile, 2000);
      const lastLine = tail
        .split(/\r?\n/)
        .map((s) => s.trim())
        .filter(Boolean)
        .slice(-1)[0];
      const detail =
        spawnError ||
        lastLine ||
        `更新助手没有在 15 秒内启动（启动器退出码 ${launcherExitCode ?? '未知'}）。`;
      const logExists = fs.existsSync(logFile);
      const action = logExists
        ? await vscode.window.showErrorMessage(`无法启动更新助手：${detail}`, '打开日志')
        : await vscode.window.showErrorMessage(`无法启动更新助手：${detail}`);
      if (action === '打开日志' && logExists) {
        await openLogFile(logFile, false);
      }
      busy = false;
      setStatus(false);
      return;
    }

    // Let the tiny launcher process finish exiting before we close the IDE.
    if (launcherExitCode === null && child) {
      await Promise.race([
        new Promise<void>((resolve) => child!.once('exit', () => resolve())),
        sleep(2000),
      ]);
    }

    const helperPid = readLockPid();
    logPlugin(
      `Helper ready (helperPid=${helperPid ?? '?'}, launcherPid=${child?.pid ?? '?'}, launcherExit=${launcherExitCode ?? 'pending'}). Closing Arduino IDE.`
    );
    try {
      child?.unref();
    } catch {
      /* ignore */
    }

    // If the window somehow stays open, allow a retry after a while.
    setTimeout(() => {
      if (busy) {
        busy = false;
        setStatus(false);
      }
    }, 20000);

    // The helper closes the IDE window itself a couple of seconds after it has
    // reported ready. 'workbench.action.quit' is not registered in this IDE, so
    // do not rely on it here.
    logPlugin('Helper is ready; it will close the IDE and reopen it when the update finishes.');
    await sleep(250);
  } catch (err: any) {
    if (!spawned) {
      busy = false;
      setStatus(false);
    }
    logPlugin(`Update command failed: ${err?.message ?? err}`);
    vscode.window.showErrorMessage(`启动更新失败：${err?.message ?? err}`);
  }
}

// ---------------------------------------------------------------- lifecycle

export function activate(context: vscode.ExtensionContext): void {
  ensureDataDir();
  channel = vscode.window.createOutputChannel('Arduino Lib Updater');
  logPlugin('Arduino Lib Updater activated.');
  logPlugin(`IDE exe: ${findIdeExe() || '(not found)'}`);
  logPlugin(`CLI: ${findCli() || '(not found)'}`);
  logPlugin(`Extension path: ${context.extensionPath}`);

  statusItem = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Right, 95);
  statusItem.command = CMD_UPDATE;
  statusItem.text = STATUS_TEXT;
  statusItem.tooltip = STATUS_TOOLTIP;
  statusItem.show();

  context.subscriptions.push(
    statusItem,
    channel,
    vscode.commands.registerCommand(CMD_UPDATE, () => updateAll(context)),
    vscode.commands.registerCommand(CMD_OPEN_LOG, () => openLogFile())
  );

  pruneLogs();
  setTimeout(() => {
    void notifyLastResult();
  }, 1200);
}

export function deactivate(): void {
  statusItem?.dispose();
  statusItem = undefined;
}
