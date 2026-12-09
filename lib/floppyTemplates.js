// lib/floppyTemplates.js
// Floppy disk templates for the OC Emulator.
// All templates use official OpenComputers source code from the loot directory.
// Run scripts/downloadFloppies.js to download/refresh floppy files.
//
// The cache/ directory is not tracked by git, so a fresh clone or release zip
// has no template files. floppies/templates.json ships the same official tree
// with the repository and is used whenever the cache is missing or empty;
// a populated cache always takes priority so it can be refreshed on its own.

const fs = require('fs');
const path = require('path');

const OPENOS_CACHE = path.join(__dirname, '..', 'cache', 'openos-download');
const FLOPPY_CACHE = path.join(__dirname, '..', 'cache', 'floppy-download');
const BUNDLED_TEMPLATES = path.join(__dirname, '..', 'floppies', 'templates.json');

let bundledCache = null;
function bundled() {
  if (bundledCache) return bundledCache;
  try {
    bundledCache = JSON.parse(fs.readFileSync(BUNDLED_TEMPLATES, 'utf8'));
  } catch (e) {
    bundledCache = {};
  }
  return bundledCache;
}

function loadFilesFromDir(baseDir, prefix = '') {
  const files = {};
  if (!fs.existsSync(baseDir)) return files;
  const walk = (absPath, relPath) => {
    const items = fs.readdirSync(absPath);
    for (const item of items) {
      const itemAbs = path.join(absPath, item);
      const itemRel = (relPath === '/' ? '' : relPath) + '/' + item;
      const stat = fs.statSync(itemAbs);
      if (stat.isDirectory()) {
        walk(itemAbs, itemRel);
      } else {
        files[itemRel] = fs.readFileSync(itemAbs, 'utf8');
      }
    }
  };
  walk(baseDir, prefix);
  return files;
}

function loadTemplate(name, opts = {}) {
  const dir = path.join(FLOPPY_CACHE, name);
  let files = loadFilesFromDir(dir);
  if (Object.keys(files).length === 0) files = bundled()[name] || {};
  const template = {
    label: opts.label || name,
    files: files,
  };
  if (opts.locked) template.locked = true;
  if (opts.disabled) {
    template.disabled = true;
    template.disabledReason = opts.disabledReason || 'Requires robot component';
  }
  if (opts.fromDir) {
    template.fromDir = opts.fromDir;
  }
  return template;
}

// The OpenOS cache folder is also where the disk builder writes its own artifacts
// (files_data.json, build_disk.lua) and where install bundles such as the MineOS
// installer land, so copying the whole folder would put those files on a floppy.
// Only the canonical OpenOS tree is taken: the two root files plus these folders.
const OPENOS_ROOT_FILES = ['.prop', 'init.lua'];
const OPENOS_DIRS = ['bin', 'boot', 'etc', 'home', 'lib', 'usr'];

function loadOpenOSFiles() {
  const files = {};
  for (const name of OPENOS_ROOT_FILES) {
    const abs = path.join(OPENOS_CACHE, name);
    if (fs.existsSync(abs) && fs.statSync(abs).isFile()) files['/' + name] = fs.readFileSync(abs, 'utf8');
  }
  for (const dir of OPENOS_DIRS) {
    Object.assign(files, loadFilesFromDir(path.join(OPENOS_CACHE, dir), '/' + dir));
  }
  if (Object.keys(files).length === 0) return Object.assign({}, bundled().OpenOS || {});
  return files;
}

// Version of the cached OpenOS tree, shown in the floppy label (e.g. "OpenOS 1.8.10")
function openosCachedVersion() {
  try {
    const boot = fs.readFileSync(path.join(OPENOS_CACHE, 'lib', 'core', 'boot.lua'), 'utf8');
    const m = /_OSVERSION = "OpenOS ([\d.]+)"/.exec(boot);
    if (m) return m[1];
  } catch (e) { /* cache not populated yet */ }
  return '';
}

// The bundled tree carries the same boot.lua, so the label stays versioned
// on a fresh clone where the cache is absent.
function openosFilesVersion(files) {
  const boot = files && files['/lib/core/boot.lua'];
  const m = boot && /_OSVERSION = "OpenOS ([\d.]+)"/.exec(boot);
  return m ? m[1] : '';
}

const OPENOS_FILES = loadOpenOSFiles();
const OPENOS_VERSION = openosCachedVersion() || openosFilesVersion(OPENOS_FILES);

const templates = {
  OpenOS: {
    label: OPENOS_VERSION ? 'OpenOS ' + OPENOS_VERSION : 'OpenOS',
    locked: true,
    files: OPENOS_FILES,
  },
  OpenLoader: loadTemplate('OpenLoader', { label: 'OpenLoader', locked: true }),
  Plan9k: loadTemplate('Plan9k', { label: 'Plan9k', locked: true }),
  Network: loadTemplate('Network', { label: 'Network', fromDir: '/data/', locked: true }),
  OPPM: loadTemplate('OPPM', { label: 'OPPM', locked: true }),
  OpenIRC: loadTemplate('OpenIRC', { label: 'OpenIRC', locked: true }),
  Data: loadTemplate('Data', { label: 'Data Card Software', locked: true }),
  Builder: loadTemplate('Builder', {
    label: 'Builder',
    locked: true,
    disabled: true,
    disabledReason: 'Requires robot component',
  }),
  Dig: loadTemplate('Dig', {
    label: 'Digger',
    locked: true,
    disabled: true,
    disabledReason: 'Requires robot component',
  }),
  Maze: loadTemplate('Maze', {
    label: 'Mazer',
    locked: true,
    disabled: true,
    disabledReason: 'Requires robot component',
  }),
  Generator: loadTemplate('Generator', {
    label: 'Generator Upgrade Software',
    locked: true,
    disabled: true,
    disabledReason: 'Requires generator upgrade (robot)',
  }),
};

module.exports = templates;
