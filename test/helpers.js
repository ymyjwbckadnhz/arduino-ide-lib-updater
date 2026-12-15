'use strict';

const fs = require('fs');
const path = require('path');

/**
 * Prepare a completely fake Arduino IDE installation, home directory and
 * LocalAppData tree for the unit tests. No real IDE, CLI, config or user
 * profile is touched.
 */
function prepareTestEnvironment() {
  const repo = path.resolve(__dirname, '..');
  const base = path.join(repo, '_test', 'sandbox');
  fs.rmSync(base, { recursive: true, force: true });

  const fakeHome = path.join(base, 'home');
  const localAppData = path.join(base, 'localappdata');
  const installRoot = path.join(base, 'Arduino IDE');
  const appRoot = path.join(installRoot, 'resources', 'app');
  const cliPath = path.join(appRoot, 'lib', 'backend', 'resources', 'arduino-cli.exe');
  const ideExe = path.join(installRoot, 'Arduino IDE.exe');
  const configPath = path.join(fakeHome, '.arduinoIDE', 'arduino-cli.yaml');

  fs.mkdirSync(path.join(appRoot, 'lib', 'backend', 'resources'), { recursive: true });
  fs.mkdirSync(path.join(fakeHome, '.arduinoIDE'), { recursive: true });
  fs.mkdirSync(localAppData, { recursive: true });
  fs.writeFileSync(ideExe, '');
  fs.writeFileSync(cliPath, '');
  fs.writeFileSync(configPath, 'locale: en\n', 'utf8');

  // os.homedir() reads USERPROFILE on Windows; LOCALAPPDATA selects the
  // plugin's data directory. Set both before the extension module is loaded.
  process.env.USERPROFILE = fakeHome;
  process.env.HOME = fakeHome;
  process.env.LOCALAPPDATA = localAppData;

  return {
    repo,
    base,
    fakeHome,
    localAppData,
    installRoot,
    appRoot,
    cliPath,
    ideExe,
    configPath,
    dataDir: path.join(localAppData, 'ArduinoLibUpdater'),
  };
}

module.exports = { prepareTestEnvironment };
