// ============================================================
// Hosted (server) mode sessions.
//
// Every browser gets an isolated, cookie-scoped session with its own
// temporary VM directory. Nothing is kept once the session ends: the
// temp root is wiped on explicit end, idle timeout, shutdown and at
// startup (stale owners from a previous crash).
//
// Layout for one session:
//   <tempRoot>/<sid>/owner.json
//   <tempRoot>/<sid>/uploads/disk1.ocd|disk2.ocd|floppy.ocf
//   <tempRoot>/<sid>/vms/vm/                      (spawned VM)
// ============================================================

const fs = require('fs');
const os = require('os');
const path = require('path');
const crypto = require('crypto');
const { VMManager } = require('./vmManager');
const { ModemHub } = require('./modemHub');

const COOKIE_NAME = 'oc_sid';
const SID_RE = /^[a-f0-9]{64}$/;
const VM_NAME = 'vm';
const SLOTS = {
  disk1: { file: 'disk1.ocd', ext: '.ocd' },
  disk2: { file: 'disk2.ocd', ext: '.ocd' },
  floppy: { file: 'floppy.ocf', ext: '.ocf' },
};
const ACTIVE_STATES = new Set(['starting', 'running', 'paused']);

function parseCookies(header) {
  const out = {};
  for (const part of String(header || '').split(';')) {
    const i = part.indexOf('=');
    if (i < 0) continue;
    const k = part.slice(0, i).trim();
    if (!k) continue;
    out[k] = decodeURIComponent(part.slice(i + 1).trim());
  }
  return out;
}

function pidAlive(pid) {
  if (!pid || !Number.isFinite(pid)) return false;
  try {
    process.kill(pid, 0);
    return true;
  } catch (e) {
    return e.code === 'EPERM';
  }
}

class HostedSessionManager {
  constructor({ projectDir, luaExe, emuScript, diskIO, internetProxy, logger, config, disksDir }) {
    this.projectDir = projectDir;
    this.luaExe = luaExe;
    this.emuScript = emuScript;
    this.diskIO = diskIO;
    this.internetProxy = internetProxy;
    this.logger = logger || console;
    this.disksDir = disksDir || path.join(projectDir, 'disks');

    const c = config || {};
    this.defaultDisk = c.defaultDisk || 'openos.ocd';
    this.defaultFloppy = c.defaultFloppy || null;
    this.idleTtlMs = Math.max(5, Number(c.idleTtlMinutes) || 120) * 60 * 1000;
    this.maxSessions = Math.max(1, Number(c.maxSessions) || 8);
    this.maxUploadBytes = Math.max(1, Number(c.maxDiskMB) || 16) * 1024 * 1024;
    this.vmDefaults = c.vm || {};
    const root = c.tempRoot || path.join(os.tmpdir(), 'oc-emulator-hosted');
    this.tempRoot = path.resolve(root);

    this.sessions = new Map(); // sid -> session
    this._diskCache = null;    // { at, list } for the packaged disk catalog
    this._timer = setInterval(() => this._sweepExpired(), 60 * 1000);
    if (this._timer.unref) this._timer.unref();
  }

  // ---------- Cookies / sessions ----------

  _tokenFrom(req) {
    const token = parseCookies(req.headers && req.headers.cookie)[COOKIE_NAME];
    return token && SID_RE.test(token) ? token : null;
  }

  _setCookie(res, token) {
    if (!res || !res.setHeader) return;
    const maxAge = Math.floor(this.idleTtlMs / 1000);
    res.setHeader('Set-Cookie',
      `${COOKIE_NAME}=${token}; Path=/; HttpOnly; SameSite=Lax; Max-Age=${maxAge}`);
  }

  clearCookie(res) {
    if (!res || !res.setHeader) return;
    res.setHeader('Set-Cookie', `${COOKIE_NAME}=; Path=/; HttpOnly; SameSite=Lax; Max-Age=0`);
  }

  resolve(req) {
    const token = this._tokenFrom(req);
    if (!token) return null;
    const session = this.sessions.get(token);
    if (!session) return null;
    this.touch(session);
    return session;
  }

  resolveForWebSocket(req) {
    return this.resolve(req);
  }

  getOrCreate(req, res) {
    let token = this._tokenFrom(req);
    let session = token ? this.sessions.get(token) : null;
    if (session) {
      this.touch(session);
      return session;
    }

    token = crypto.randomBytes(32).toString('hex');
    if (this.sessions.size >= this.maxSessions && !this._evictOne()) {
      const err = new Error('Too many active sessions');
      err.status = 503;
      throw err;
    }
    session = this._createSession(token);
    this._setCookie(res, token);
    return session;
  }

  _createSession(sid) {
    const dir = path.join(this.tempRoot, sid);
    const uploadsDir = path.join(dir, 'uploads');
    const vmsDir = path.join(dir, 'vms');
    fs.mkdirSync(uploadsDir, { recursive: true });
    fs.mkdirSync(vmsDir, { recursive: true });
    fs.writeFileSync(path.join(dir, 'owner.json'), JSON.stringify({
      pid: process.pid,
      startedAt: new Date().toISOString(),
    }));

    const session = {
      sid,
      dir,
      uploadsDir,
      vmsDir,
      vmName: VM_NAME,
      manager: new VMManager({
        projectDir: this.projectDir,
        luaExe: this.luaExe,
        emuScript: this.emuScript,
        modemHub: new ModemHub(),
        internetProxy: this.internetProxy,
        diskIO: this.diskIO,
        deviceBus: null,
        logger: this.logger,
        logLevel: 'error',
        vmsDir,
        kind: 'vm',
        skipProjectInfo: true,
      }),
      uploads: {}, // slot -> { file, name, info }
      passwords: {},
      started: false,
      createdAt: Date.now(),
      lastSeen: Date.now(),
    };
    this.sessions.set(sid, session);
    this.logger.log(`[hosted] session created ${sid.slice(0, 8)} (${this.sessions.size}/${this.maxSessions})`);
    return session;
  }

  touch(session) {
    session.lastSeen = Date.now();
  }

  _evictOne() {
    let victim = null;
    for (const s of this.sessions.values()) {
      if (this._isActive(s)) continue;
      if (!victim || s.lastSeen < victim.lastSeen) victim = s;
    }
    if (!victim) return false;
    this.logger.log(`[hosted] evicting idle session ${victim.sid.slice(0, 8)}`);
    this._deleteSessionNow(victim);
    return true;
  }

  _isActive(session) {
    return ACTIVE_STATES.has(this._vmState(session));
  }

  _vmState(session) {
    try {
      return session.manager.getState(VM_NAME).state || 'stopped';
    } catch (e) {
      return 'stopped';
    }
  }

  // ---------- Uploads ----------

  beginUpload(session, slot) {
    const def = SLOTS[slot];
    if (!def) {
      const e = new Error('Invalid slot');
      e.status = 400;
      throw e;
    }
    if (this._isActive(session) || session.started) {
      const e = new Error('VM already started');
      e.status = 409;
      throw e;
    }
    fs.mkdirSync(session.uploadsDir, { recursive: true });
    return path.join(session.uploadsDir, `.${slot}-${process.pid}-${Date.now()}.part`);
  }

  finishUpload(session, slot, tempPath, originalName) {
    const def = SLOTS[slot];
    const dest = path.join(session.uploadsDir, def.file);
    try {
      fs.renameSync(tempPath, dest);
    } catch (e) {
      try { fs.copyFileSync(tempPath, dest); fs.unlinkSync(tempPath); } catch (_) { /* ignore */ }
    }
    // getInfo picks the parser from the extension, so validate after the file
    // has its final .ocd/.ocf name.
    delete session.uploads[slot];
    let info;
    try {
      info = this.diskIO.getInfo(dest);
    } catch (e) {
      try { fs.unlinkSync(dest); } catch (_) { /* ignore */ }
      const err = new Error('Invalid disk image: ' + e.message);
      err.status = 400;
      throw err;
    }
    session.uploads[slot] = {
      file: def.file,
      name: String(originalName || def.file).slice(0, 128),
      info,
    };
    return info;
  }

  // ---------- VM lifecycle ----------

  _resolveDefaultDisk() {
    const name = String(this.defaultDisk || '');
    if (!/^[A-Za-z0-9][A-Za-z0-9._-]*\.ocd$/.test(name)) return null;
    const full = path.join(this.disksDir, name);
    return fs.existsSync(full) ? full : null;
  }

  _prepareVm(session) {
    const vmDir = path.join(session.vmsDir, VM_NAME);
    const cfgPath = path.join(vmDir, 'config.json');
    if (fs.existsSync(cfgPath)) return;

    fs.mkdirSync(vmDir, { recursive: true });

    // disk1: uploaded image, else the packaged default
    const up1 = session.uploads.disk1;
    if (up1) {
      fs.copyFileSync(path.join(session.uploadsDir, SLOTS.disk1.file), path.join(vmDir, SLOTS.disk1.file));
    } else {
      const def = this._resolveDefaultDisk();
      if (!def) {
        const e = new Error(`Default disk "${this.defaultDisk}" is missing`);
        e.status = 500;
        throw e;
      }
      fs.copyFileSync(def, path.join(vmDir, SLOTS.disk1.file));
    }

    if (session.uploads.disk2) {
      fs.copyFileSync(path.join(session.uploadsDir, SLOTS.disk2.file), path.join(vmDir, SLOTS.disk2.file));
    }
    if (session.uploads.floppy) {
      fs.copyFileSync(path.join(session.uploadsDir, SLOTS.floppy.file), path.join(vmDir, SLOTS.floppy.file));
    }

    // Disks downloaded from the image repository may ship an EEPROM boot
    // program ("EFI", e.g. Fuchas / MineOS); copy it next to the disk.
    let eeprom = 'built-in';
    if (!up1 && this.defaultDisk) {
      const base = this.defaultDisk.replace(/\.ocd$/i, '');
      if (/^[A-Za-z0-9._-]+$/.test(base)) {
        const efi = path.join(this.disksDir, 'eeprom', base + '.efi');
        if (fs.existsSync(efi)) {
          fs.copyFileSync(efi, path.join(vmDir, base + '.efi'));
          eeprom = base + '.efi';
        }
      }
    }

    const d = this.vmDefaults || {};
    session.manager.create({
      name: VM_NAME,
      hardware: {
        apu: d.apu || { tier: 'creative' },
        memory: Array.isArray(d.memory) ? d.memory : [2048, 0],
        disk1: SLOTS.disk1.file,
        disk2: session.uploads.disk2 ? SLOTS.disk2.file : null,
        floppy: session.uploads.floppy ? SLOTS.floppy.file : null,
        eeprom,
        expansion: Array.isArray(d.expansion) && d.expansion.length ? d.expansion : [null, null, null],
        modemStrength: null,
      },
      screen: { tier: Number(d.screenTier) || 3 },
    });
  }

  start(session, passwords) {
    if (this._isActive(session)) {
      const e = new Error('VM is already running');
      e.status = 409;
      throw e;
    }
    if (session.started) {
      const e = new Error('Session already finished; download the disks and end the session');
      e.status = 409;
      throw e;
    }
    this._prepareVm(session);
    session.passwords = passwords || {};
    session.started = true;
    session.manager.start(VM_NAME, { diskPasswords: session.passwords });
    this.touch(session);
    return this.stateFor(session);
  }

  stop(session) {
    session.manager.stop(VM_NAME);
    this.touch(session);
  }

  vmInfo(session) {
    const state = session.started ? this._vmState(session) : 'idle';
    return {
      name: VM_NAME,
      state,
      started: session.started,
      canDownload: session.started && state === 'stopped',
    };
  }

  _diskFiles(session) {
    const vmDir = path.join(session.vmsDir, VM_NAME);
    const out = [];
    for (const [slot, def] of Object.entries(SLOTS)) {
      const p = path.join(vmDir, def.file);
      if (!fs.existsSync(p)) continue;
      let info = null;
      try { info = this.diskIO.getInfo(p); } catch (e) { /* unreadable image */ }
      out.push({
        slot,
        filename: def.file,
        label: (info && info.label) || def.file,
        size: fs.statSync(p).size,
        locked: !!(info && info.locked),
        downloadUrl: `/api/hosted/download?slot=${slot}`,
      });
    }
    return out;
  }

  _disksAvailable() {
    // Reading labels spawns Lua, so keep the catalog for a minute.
    if (this._diskCache && Date.now() - this._diskCache.at < 60 * 1000) {
      return this._diskCache.list;
    }
    const out = [];
    try {
      for (const name of fs.readdirSync(this.disksDir)) {
        if (!/\.ocd$/i.test(name)) continue;
        const full = path.join(this.disksDir, name);
        let st;
        try { st = fs.statSync(full); } catch (e) { continue; }
        if (!st.isFile()) continue;
        let label = name.replace(/\.ocd$/i, '');
        try {
          const info = this.diskIO.getInfo(full);
          if (info && info.label) label = info.label;
        } catch (e) { /* keep file name */ }
        out.push({ name, label, size: st.size, isDefault: name === this.defaultDisk });
      }
    } catch (e) { /* no disks dir */ }
    out.sort((a, b) => (a.isDefault === b.isDefault ? a.name.localeCompare(b.name) : (a.isDefault ? -1 : 1)));
    this._diskCache = { at: Date.now(), list: out };
    return out;
  }

  stateFor(session) {
    return {
      mode: 'hosted',
      session: {
        id: session.sid.slice(0, 8),
        idleTtlMinutes: Math.round(this.idleTtlMs / 60000),
        maxUploadMB: Math.round(this.maxUploadBytes / (1024 * 1024)),
      },
      vm: Object.assign(this.vmInfo(session), { disks: this._diskFiles(session) }),
      defaults: {
        disk: this.defaultDisk,
        disks: this._disksAvailable(),
      },
      uploads: Object.keys(session.uploads).map((slot) => ({
        slot,
        filename: session.uploads[slot].name,
        label: (session.uploads[slot].info && session.uploads[slot].info.label) || session.uploads[slot].name,
        locked: !!(session.uploads[slot].info && session.uploads[slot].info.locked),
      })),
    };
  }

  downloadPath(session, slot) {
    const def = SLOTS[slot];
    if (!def) return null;
    if (ACTIVE_STATES.has(this._vmState(session))) return null;
    const p = path.join(session.vmsDir, VM_NAME, def.file);
    return fs.existsSync(p) ? { path: p, filename: def.file } : null;
  }

  // ---------- VM export / import (existing oc-vm-export JSON) ----------

  exportData(session) {
    const vmDir = path.join(session.vmsDir, VM_NAME);
    const config = session.manager.getConfig(VM_NAME);
    if (!config) {
      const e = new Error('VM has not been started yet');
      e.status = 409;
      throw e;
    }
    const exportData = {
      manifest: {
        format: 'oc-vm-export',
        version: 1,
        exportedAt: new Date().toISOString(),
        vmName: config.name,
        config,
        includesKeys: false,
      },
      files: [{
        path: 'config.json',
        content: Buffer.from(JSON.stringify(config, null, 2)).toString('base64'),
      }],
    };
    for (const def of Object.values(SLOTS)) {
      const p = path.join(vmDir, def.file);
      if (!fs.existsSync(p)) continue;
      exportData.files.push({
        path: def.file,
        content: fs.readFileSync(p).toString('base64'),
        binary: true,
      });
    }
    return exportData;
  }

  importExport(session, data) {
    if (!data || !data.manifest || data.manifest.format !== 'oc-vm-export') {
      const e = new Error('Invalid export format');
      e.status = 400;
      throw e;
    }
    const allowed = new Set(Object.values(SLOTS).map((d) => d.file));
    const imported = [];
    for (const file of data.files || []) {
      const name = path.basename(String(file.path || ''));
      if (!allowed.has(name) || typeof file.content !== 'string') continue;
      const buf = Buffer.from(file.content, 'base64');
      if (buf.length > this.maxUploadBytes) {
        const e = new Error(`${name} is too large`);
        e.status = 413;
        throw e;
      }
      const slot = Object.keys(SLOTS).find((s) => SLOTS[s].file === name);
      const dest = path.join(session.uploadsDir, name);
      fs.writeFileSync(dest, buf);
      let info = null;
      try { info = this.diskIO.getInfo(dest); } catch (e) { info = null; }
      session.uploads[slot] = { file: name, name, info };
      imported.push(slot);
    }
    return imported;
  }

  // ---------- Cleanup ----------

  async endSession(session) {
    const sid = session.sid;
    if (this._isActive(session)) {
      try { session.manager.stop(VM_NAME); } catch (e) { /* ignore */ }
      const deadline = Date.now() + 5000;
      while (Date.now() < deadline && this._isActive(session)) {
        await new Promise((r) => setTimeout(r, 100));
      }
    }
    this._deleteSessionNow(session);
    this.logger.log(`[hosted] session ended ${sid.slice(0, 8)}`);
  }

  _deleteSessionNow(session) {
    this.sessions.delete(session.sid);
    try {
      fs.rmSync(session.dir, { recursive: true, force: true });
    } catch (e) {
      this.logger.error(`[hosted] cannot remove ${session.dir}: ${e.message}`);
    }
  }

  _sweepExpired() {
    const now = Date.now();
    for (const session of Array.from(this.sessions.values())) {
      if (now - session.lastSeen <= this.idleTtlMs) continue;
      this.logger.log(`[hosted] idle timeout ${session.sid.slice(0, 8)}`);
      this.endSession(session).catch(() => { /* ignore */ });
    }
  }

  // Remove temp dirs left by a previous (crashed) process.
  sweepOnBoot() {
    try {
      if (!fs.existsSync(this.tempRoot)) return;
      for (const name of fs.readdirSync(this.tempRoot)) {
        const dir = path.join(this.tempRoot, name);
        let st;
        try { st = fs.statSync(dir); } catch (e) { continue; }
        if (!st.isDirectory()) continue;
        let owner = null;
        try { owner = JSON.parse(fs.readFileSync(path.join(dir, 'owner.json'), 'utf8')); } catch (e) { /* none */ }
        if (owner && pidAlive(owner.pid)) continue;
        try {
          fs.rmSync(dir, { recursive: true, force: true });
          this.logger.log(`[hosted] removed stale session dir ${name.slice(0, 8)}`);
        } catch (e) { /* ignore */ }
      }
    } catch (e) {
      this.logger.error(`[hosted] sweep failed: ${e.message}`);
    }
  }

  async destroyAll() {
    for (const session of Array.from(this.sessions.values())) {
      await this.endSession(session);
    }
    try {
      if (fs.existsSync(this.tempRoot)) fs.rmSync(this.tempRoot, { recursive: true, force: true });
    } catch (e) { /* ignore */ }
    if (this._timer) clearInterval(this._timer);
  }

  // Best-effort synchronous cleanup for process exit handlers.
  forceCleanupSync() {
    for (const session of Array.from(this.sessions.values())) {
      try { session.manager.stop(VM_NAME); } catch (e) { /* ignore */ }
      try { fs.rmSync(session.dir, { recursive: true, force: true }); } catch (e) { /* ignore */ }
    }
    this.sessions.clear();
    try {
      if (fs.existsSync(this.tempRoot)) fs.rmSync(this.tempRoot, { recursive: true, force: true });
    } catch (e) { /* ignore */ }
  }
}

module.exports = { HostedSessionManager, COOKIE_NAME };
