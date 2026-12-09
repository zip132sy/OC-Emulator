// ============================================================
// hosted.js - launcher for the hosted (server) mode.
//
// The server keeps nothing: the page uploads disk images, starts the
// session VM, and after the VM stops the user downloads the disks.
// Ending the session deletes the server-side temp directory.
// ============================================================

const HostedUI = (() => {
  let current = null;          // last /api/hosted/state payload
  let launcher = null;
  let finished = null;
  let stopBtn = null;
  let busy = false;
  let lastVmState = null;

  const esc = (s) => String(s == null ? '' : s)
    .replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');

  function api(path, opts) {
    return window.App.api(path, opts);
  }

  async function uploadImage(slot, file, onProgress) {
    return new Promise((resolve, reject) => {
      const xhr = new XMLHttpRequest();
      xhr.open('POST', `/api/hosted/upload?slot=${encodeURIComponent(slot)}&name=${encodeURIComponent(file.name)}`);
      xhr.setRequestHeader('Content-Type', 'application/octet-stream');
      xhr.upload.onprogress = (e) => {
        if (e.lengthComputable && onProgress) onProgress(e.loaded / e.total);
      };
      xhr.onload = () => {
        let body = null;
        try { body = JSON.parse(xhr.responseText || '{}'); } catch (e) { body = {}; }
        if (xhr.status >= 200 && xhr.status < 300 && body.ok) resolve(body);
        else reject(new Error(body.error || ('HTTP ' + xhr.status)));
      };
      xhr.onerror = () => reject(new Error('网络错误'));
      xhr.send(file);
    });
  }

  function statusLine(text, isError) {
    const el = document.getElementById('hosted-status');
    if (!el) return;
    el.textContent = text || '';
    el.className = 'hosted-status' + (isError ? ' err' : '');
  }

  function hideLauncher() {
    if (launcher) launcher.classList.add('hidden');
  }

  function showLauncher() {
    if (launcher) launcher.classList.remove('hidden');
  }

  function hideFinished() {
    if (finished) finished.classList.add('hidden');
  }

  function ensureStopButton(visible) {
    if (!stopBtn) {
      stopBtn = document.createElement('button');
      stopBtn.id = 'hosted-stop';
      stopBtn.className = 'hosted-stop-btn';
      stopBtn.textContent = '停止并下载';
      stopBtn.addEventListener('click', async () => {
        stopBtn.disabled = true;
        stopBtn.textContent = '正在停止…';
        try {
          await api('hosted/stop', { method: 'POST' });
        } catch (e) {
          statusLine('停止失败: ' + e.message, true);
        }
        setTimeout(poll, 500);
      });
      document.body.appendChild(stopBtn);
    }
    stopBtn.classList.toggle('hidden', !visible);
    stopBtn.disabled = false;
    stopBtn.textContent = '停止并下载';
  }

  // ---------- Launcher ----------

  function buildLauncher(state) {
    if (launcher) launcher.remove();
    const disks = (state.defaults && state.defaults.disks) || [];
    const options = disks.map((d) => `<option value="${esc(d.name)}"${d.name === state.defaults.disk ? ' selected' : ''}>${esc(d.label)} (${esc(d.name)})</option>`).join('');
    launcher = document.createElement('div');
    launcher.className = 'hosted-overlay';
    launcher.innerHTML = `
      <div class="hosted-card">
        <div class="hosted-title">OC Emulator <span class="hosted-badge">Server</span></div>
        <p class="hosted-hint">服务器不会长期保存你的磁盘。停止后请下载镜像，然后结束会话；否则下次将使用服务器内置的默认镜像。</p>
        <div class="hosted-row">
          <label class="hosted-label">默认启动磁盘</label>
          <select id="hosted-default" class="hosted-select">${options || '<option value="">（没有可用磁盘）</option>'}</select>
        </div>
        <div class="hosted-uploads">
          <label class="hosted-file">
            <span>disk1 (.ocd)</span>
            <input type="file" id="hosted-file-disk1" accept=".ocd">
          </label>
          <label class="hosted-file">
            <span>disk2 (.ocd，可选)</span>
            <input type="file" id="hosted-file-disk2" accept=".ocd">
          </label>
          <label class="hosted-file">
            <span>软盘 (.ocf，可选)</span>
            <input type="file" id="hosted-file-floppy" accept=".ocf">
          </label>
        </div>
        <details class="hosted-import">
          <summary>导入整台 VM 导出文件（.json，可选）</summary>
          <input type="file" id="hosted-file-import" accept=".json,application/json">
        </details>
        <div class="hosted-passwords">
          <input type="password" id="hosted-pw-disk1" class="hosted-input" placeholder="disk1 密码（锁定镜像才需要）">
          <input type="password" id="hosted-pw-disk2" class="hosted-input" placeholder="disk2 密码（锁定镜像才需要）">
        </div>
        <button id="hosted-start" class="hosted-primary">启动</button>
        <div id="hosted-status" class="hosted-status"></div>
        <div class="hosted-foot">上传上限 ${esc(state.session.maxUploadMB)} MB · 空闲 ${esc(state.session.idleTtlMinutes)} 分钟后自动清理</div>
      </div>`;
    document.body.appendChild(launcher);
    document.getElementById('hosted-start').addEventListener('click', startSession);
  }

  async function startSession() {
    if (busy) return;
    busy = true;
    const btn = document.getElementById('hosted-start');
    btn.disabled = true;
    statusLine('正在准备…');
    try {
      const importFile = document.getElementById('hosted-file-import').files[0];
      if (importFile) {
        statusLine('正在导入 VM 导出…');
        const text = await importFile.text();
        const resp = await fetch('/api/hosted/import', {
          method: 'POST',
          cache: 'no-store',
          headers: { 'Content-Type': 'application/json' },
          body: text,
        });
        const r = await resp.json().catch(() => ({}));
        if (!resp.ok || !r.ok) throw new Error(r.error || ('导入失败 (HTTP ' + resp.status + ')'));
        statusLine('导入完成');
      }

      const slots = [
        ['disk1', document.getElementById('hosted-file-disk1').files[0]],
        ['disk2', document.getElementById('hosted-file-disk2').files[0]],
        ['floppy', document.getElementById('hosted-file-floppy').files[0]],
      ];
      for (const [slot, file] of slots) {
        if (!file) continue;
        statusLine(`正在上传 ${file.name}…`);
        await uploadImage(slot, file, (p) => statusLine(`正在上传 ${file.name}… ${Math.round(p * 100)}%`));
      }

      const passwords = {};
      const pw1 = document.getElementById('hosted-pw-disk1').value;
      const pw2 = document.getElementById('hosted-pw-disk2').value;
      if (pw1) passwords.disk1 = pw1;
      if (pw2) passwords.disk2 = pw2;

      statusLine('正在启动…');
      const r = await api('hosted/start', { method: 'POST', body: { passwords } });
      if (!r || r.error) throw new Error((r && r.error) || '启动失败');
      current = r;
      hideLauncher();
      openConsole();
      poll();
    } catch (e) {
      statusLine('启动失败: ' + e.message, true);
      btn.disabled = false;
    } finally {
      busy = false;
    }
  }

  // ---------- Finished ----------

  function buildFinished(state) {
    if (finished) finished.remove();
    const disks = (state.vm && state.vm.disks) || [];
    const rows = disks.map((d) => `
      <div class="hosted-disk-row">
        <div class="hosted-disk-meta">
          <strong>${esc(d.filename)}</strong>
          <span>${esc(d.label)} · ${(d.size / 1024).toFixed(0)} KB${d.locked ? ' · 已锁定' : ''}</span>
        </div>
        <a class="hosted-download" href="${esc(d.downloadUrl)}" download="${esc(d.filename)}">下载</a>
      </div>`).join('') || '<p class="hosted-hint">没有可下载的磁盘。</p>';

    finished = document.createElement('div');
    finished.className = 'hosted-overlay';
    finished.innerHTML = `
      <div class="hosted-card">
        <div class="hosted-title">VM 已停止</div>
        <p class="hosted-hint">请在结束会话前下载需要的磁盘。结束会话后服务器上的临时文件会被立即删除。</p>
        <div class="hosted-disks">${rows}</div>
        <div class="hosted-actions">
          <button id="hosted-export" class="hosted-secondary">导出 VM (JSON)</button>
          <button id="hosted-end" class="hosted-danger">结束会话并删除</button>
        </div>
        <div id="hosted-status" class="hosted-status"></div>
      </div>`;
    document.body.appendChild(finished);
    document.getElementById('hosted-export').addEventListener('click', exportVm);
    document.getElementById('hosted-end').addEventListener('click', endSession);
  }

  async function exportVm() {
    try {
      const r = await fetch('/api/hosted/export', { cache: 'no-store' });
      if (!r.ok) throw new Error('HTTP ' + r.status);
      const blob = await r.blob();
      const a = document.createElement('a');
      a.href = URL.createObjectURL(blob);
      a.download = 'oc-vm-export.json';
      a.click();
      setTimeout(() => URL.revokeObjectURL(a.href), 2000);
    } catch (e) {
      statusLine('导出失败: ' + e.message, true);
    }
  }

  async function endSession() {
    if (!confirm('结束会话后服务器上的临时磁盘会被删除，确定继续？')) return;
    try {
      await api('hosted/end', { method: 'POST' });
      window.location.reload();
    } catch (e) {
      statusLine('结束失败: ' + e.message, true);
    }
  }

  // ---------- State machine ----------

  function openConsole() {
    if (!window.App) return;
    App.openVMTab('vm');
    App.wsSubscribe('vm');
  }

  function render(state) {
    current = state;
    const vm = state.vm || { state: 'idle' };
    document.body.classList.add('hosted');

    if (vm.state === 'running' || vm.state === 'starting' || vm.state === 'paused') {
      hideLauncher();
      hideFinished();
      ensureStopButton(true);
      openConsole();
    } else if (vm.state === 'stopped' && vm.started) {
      hideLauncher();
      ensureStopButton(false);
      if (!finished || lastVmState !== 'stopped') buildFinished(state);
      if (finished) finished.classList.remove('hidden');
    } else {
      // idle
      ensureStopButton(false);
      hideFinished();
      if (!launcher) buildLauncher(state);
      showLauncher();
    }
    lastVmState = vm.state;
  }

  async function poll() {
    try {
      const state = await api('hosted/state');
      if (state && state.mode === 'hosted') render(state);
    } catch (e) {
      // Server restarting / session gone: leave the current screen alone.
    }
  }

  function init() {
    document.body.classList.add('hosted');
    poll();
    setInterval(poll, 2000);
  }

  return { init, poll };
})();

window.HostedUI = HostedUI;
