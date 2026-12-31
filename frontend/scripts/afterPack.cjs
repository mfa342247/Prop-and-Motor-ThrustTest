const { execFileSync } = require('child_process');
const fs = require('fs');
const path = require('path');

function collectMachOBinaries(dir, results = []) {
  if (!fs.existsSync(dir)) return results;
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) {
      collectMachOBinaries(full, results);
    } else if (
      entry.isFile() &&
      (entry.name === 'thrust-backend' ||
        entry.name.endsWith('.dylib') ||
        entry.name.endsWith('.so'))
    ) {
      results.push(full);
    }
  }
  return results;
}

exports.default = async function afterPack(context) {
  if (context.electronPlatformName !== 'darwin') return;

  const appName = context.packager.appInfo.productFilename;
  const appPath = path.join(context.appOutDir, `${appName}.app`);
  const backendDir = path.join(appPath, 'Contents', 'Resources', 'backend');
  const mainBin = path.join(backendDir, 'thrust-backend');

  // Strip Finder info / resource-fork detritus that causes macOS codesign to reject the bundle
  execFileSync('xattr', ['-cr', appPath], { stdio: 'inherit' });

  if (fs.existsSync(mainBin)) {
    fs.chmodSync(mainBin, 0o755);
  }

  // Re-sign nested PyInstaller Mach-O binaries ad-hoc before outer @electron/osx-sign
  for (const binPath of collectMachOBinaries(backendDir)) {
    execFileSync('codesign', ['--force', '--sign', '-', binPath], { stdio: 'inherit' });
  }
};
