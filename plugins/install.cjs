// Run with the host's own Node runtime; TLS verification stays enabled.
const https = require('node:https');
const fs = require('node:fs');
const fsp = require('node:fs/promises');
const path = require('node:path');
const crypto = require('node:crypto');
const { spawn } = require('node:child_process');
const { pipeline } = require('node:stream/promises');
const { Transform } = require('node:stream');

const TAG = 'plugins-preview-20261204.5';
const RELEASE = `https://github.com/yqf66/Solevia/releases/download/${TAG}/`;
const log = value => process.stderr.write(JSON.stringify(value) + '\n');
const failure = code => Object.assign(new Error(code), { code });

function createRequest(proxyEnv = process.env) {
  let agent;
  return (url, options, callback) => {
    try {
      agent ??= new https.Agent({ proxyEnv });
      return https.request(url, { ...options, agent }, callback);
    } catch { throw failure('DOWNLOAD_TRANSPORT_CONFIGURATION_INVALID'); }
  };
}
const systemRequest = createRequest();

function trusted(value, redirect = false) {
  const u = new URL(value);
  const repository = ['github.com', 'raw.githubusercontent.com'].includes(u.hostname) && u.pathname.startsWith('/yqf66/Solevia/');
  const asset = redirect && ['release-assets.githubusercontent.com', 'objects.githubusercontent.com'].includes(u.hostname);
  if (u.protocol !== 'https:' || u.username || u.password || u.port || (!repository && !asset)) throw failure('UNTRUSTED_DOWNLOAD_URL');
  return u;
}

async function downloadOnce(url, destination, options = {}) {
  trusted(url);
  const { connectMs = 15000, idleMs = 20000, totalMs = 180000, maxBytes = 200000000,
    bytes, sha256, request = systemRequest, emit = log, resume = false } = options;
  const partial = destination + '.partial';
  const resumable = resume && Number.isSafeInteger(bytes) && bytes > 0 && /^[a-f0-9]{64}$/.test(sha256 || '');
  let offset = 0;
  if (resumable) {
    try {
      const stat = await fsp.lstat(partial);
      if (stat.isFile() && stat.size > 0 && stat.size < bytes) offset = stat.size;
    } catch (error) { if (error.code !== 'ENOENT') throw error; }
  }
  if (!offset) await fsp.rm(partial, { force: true });
  const started = Date.now();
  let active, response, sink, connectTimer, idleTimer, received = 0, lastProgress = 0;
  const abort = new AbortController();
  const fail = code => abort.abort(failure(code));
  const totalTimer = setTimeout(() => fail('DOWNLOAD_TOTAL_TIMEOUT'), totalMs);
  const armIdle = () => { clearTimeout(idleTimer); idleTimer = setTimeout(() => fail('DOWNLOAD_IDLE_TIMEOUT'), idleMs); };
  try {
    emit({ event: 'download_start', host: new URL(url).hostname, total_limit_ms: totalMs });
    async function open(value, hops = 0) {
      const u = trusted(value, hops > 0);
      if (hops > 5) throw failure('DOWNLOAD_REDIRECT_LIMIT');
      connectTimer = setTimeout(() => fail('DOWNLOAD_CONNECT_TIMEOUT'), connectMs);
      const res = await new Promise((resolve, reject) => {
        active = request(u, { headers: { 'User-Agent': 'Solevia-plugin-installer', 'Accept-Encoding': 'identity',
          ...(offset ? { Range: `bytes=${offset}-` } : {}) }, signal: abort.signal }, resolve);
        active.once('error', reject); active.end();
      });
      clearTimeout(connectTimer);
      response = res;
      if ([301, 302, 303, 307, 308].includes(res.statusCode)) {
        const next = new URL(res.headers.location, u).href;
        res.destroy(); return open(next, hops + 1);
      }
      if (res.statusCode === 206 && offset) {
        const range = res.headers['content-range'];
        if (range !== `bytes ${offset}-${bytes - 1}/${bytes}`) { res.destroy(); throw failure('DOWNLOAD_RANGE_MISMATCH'); }
      } else if (res.statusCode === 200) {
        // A server may ignore Range. Restart cleanly instead of appending twice.
        offset = 0;
      } else { res.destroy(); throw failure('DOWNLOAD_HTTP_' + res.statusCode); }
      const length = Number(res.headers['content-length']);
      if (length > maxBytes || (bytes != null && Number.isFinite(length) && res.headers['content-length'] && length !== bytes - offset)) {
        res.destroy(); throw failure('DOWNLOAD_SIZE_MISMATCH');
      }
      emit({ event: 'download_headers', host: u.hostname, expected_bytes: bytes ?? (length || null) });
      return res;
    }
    const source = await open(url);
    armIdle();
    const hash = crypto.createHash('sha256');
    if (offset) {
      for await (const chunk of fs.createReadStream(partial)) hash.update(chunk);
      received = offset;
      emit({ event: 'download_resume', bytes: offset, expected_bytes: bytes });
    }
    const meter = new Transform({ transform(chunk, encoding, callback) {
      received += chunk.length; armIdle();
      if (received > maxBytes || (bytes != null && received > bytes)) return callback(failure('DOWNLOAD_SIZE_MISMATCH'));
      hash.update(chunk);
      if (Date.now() - lastProgress >= 5000) {
        lastProgress = Date.now(); emit({ event: 'download_progress', bytes: received, expected_bytes: bytes ?? null, seconds: (Date.now() - started) / 1000 });
      }
      callback(null, chunk);
    }});
    sink = fs.createWriteStream(partial, { flags: offset ? 'a' : 'w', mode: 0o600 });
    await pipeline(source, meter, sink, { signal: abort.signal });
    const actual = hash.digest('hex');
    if ((bytes != null && received !== bytes) || (sha256 && actual !== sha256)) throw failure('PACKAGE_CHECKSUM_MISMATCH');
    await fsp.rename(partial, destination);
    emit({ event: 'download_complete', bytes: received, sha256: actual, seconds: (Date.now() - started) / 1000 });
    return { bytes: received, sha256: actual };
  } catch (error) {
    active?.destroy(); response?.destroy(); sink?.destroy();
    if (sink && !sink.closed) await new Promise(resolve => sink.once('close', resolve));
    const cause = abort.signal.aborted ? abort.signal.reason : error;
    if (!resumable || /UNTRUSTED|CHECKSUM|SIZE_MISMATCH|RANGE_MISMATCH|HTTP_4|REDIRECT/.test(cause.code || '')) {
      await fsp.rm(partial, { force: true });
    }
    throw cause;
  } finally {
    clearTimeout(totalTimer); clearTimeout(connectTimer); clearTimeout(idleTimer);
  }
}

async function download(url, destination, options = {}) {
  for (let attempt = 1; ; attempt++) {
    try { return await downloadOnce(url, destination, options); }
    catch (error) {
      const code = error.code || 'DOWNLOAD_FAILED';
      (options.emit || log)({ event: 'download_error', attempt, code });
      if (attempt >= 2 || /UNTRUSTED|CHECKSUM|SIZE_MISMATCH|RANGE_MISMATCH|HTTP_4|REDIRECT/.test(code)) {
        if (!options.preservePartial || /UNTRUSTED|CHECKSUM|SIZE_MISMATCH|RANGE_MISMATCH|HTTP_4|REDIRECT/.test(code)) {
          await fsp.rm(destination + '.partial', { force: true });
        } else (options.emit || log)({ event: 'download_saved', code, next_action: 'retry_same_entry_to_resume' });
        throw error;
      }
      await new Promise(resolve => setTimeout(resolve, 500));
    }
  }
}

async function cachedDownload(asset, cache, options = {}) {
  if (!/^[a-f0-9]{64}$/.test(asset.sha256 || '') || !Number.isSafeInteger(asset.bytes) || asset.bytes < 1) throw failure('INVALID_INSTALL_ASSET');
  await fsp.mkdir(cache, { recursive: true });
  const file = path.join(cache, asset.sha256 + '.zip'), lock = file + '.lock';
  let lease;
  try { lease = await fsp.open(lock, 'wx', 0o600); }
  catch (error) {
    if (error.code !== 'EEXIST') throw error;
    let owner;
    try { owner = JSON.parse(await fsp.readFile(lock, 'utf8')); } catch { throw failure('DOWNLOAD_CACHE_BUSY'); }
    if (!Number.isSafeInteger(owner.pid) || owner.pid < 1) throw failure('DOWNLOAD_CACHE_BUSY');
    let gone = false;
    try { process.kill(owner.pid, 0); } catch (e) { gone = e.code === 'ESRCH'; }
    if (!gone) throw failure('DOWNLOAD_CACHE_BUSY');
    await fsp.unlink(lock);
    try { lease = await fsp.open(lock, 'wx', 0o600); } catch { throw failure('DOWNLOAD_CACHE_BUSY'); }
  }
  try {
    await lease.writeFile(JSON.stringify({ pid: process.pid }));
    try {
      const stat = await fsp.lstat(file);
      if (stat.isFile() && stat.size === asset.bytes) {
        const hash = crypto.createHash('sha256'); for await (const b of fs.createReadStream(file)) hash.update(b);
        if (hash.digest('hex') === asset.sha256) {
          (options.emit || log)({ event: 'download_cache_verified', bytes: stat.size, sha256: asset.sha256 }); return file;
        }
      }
      await fsp.rm(file, { force: true });
    } catch (e) { if (e.code !== 'ENOENT') throw e; }
    await download(asset.url, file, { ...asset, ...options, resume: true, preservePartial: true });
    return file;
  } finally { await lease.close(); await fsp.unlink(lock); }
}

async function main(argv) {
  if (process.platform !== 'win32' || process.arch !== 'x64') throw failure('WINDOWS_X64_REQUIRED');
  const args = {};
  const keys = new Set(['host', 'dsh-executable', 'codex-executable', 'dsh-profile']);
  for (let i = 0; i < argv.length; i += 2) {
    const key = argv[i].replace(/^--/, '');
    if (!keys.has(key) || !argv[i + 1]) throw failure('INVALID_INSTALL_ARGUMENT');
    args[key] = argv[i + 1];
  }
  const host = (args.host || (process.env.DSH_NODE_EXECUTABLE || process.env.DSH_DESKTOP_NODE_EXECUTABLE ? 'dsh' : process.env.CODEX_THREAD_ID ? 'codex' : '')).toLowerCase();
  if (!['dsh', 'codex'].includes(host)) throw failure('HOST_CONTEXT_REQUIRED');
  const work = path.join(process.env.LOCALAPPDATA, 'Solevia', 'i', crypto.randomBytes(6).toString('hex'));
  await fsp.mkdir(work, { recursive: true });
  const manifestFile = path.join(work, 'install.json');
  // Release entry avoids raw.githubusercontent.com on networks where it resets.
  try { await download(RELEASE + 'install.json', manifestFile, { maxBytes: 100000, totalMs: 30000 }); }
  catch (error) {
    log({ event: 'manifest_fallback', code: error.code || 'DOWNLOAD_FAILED' });
    await download('https://raw.githubusercontent.com/yqf66/Solevia/main/plugins/install.json', manifestFile, { maxBytes: 100000, totalMs: 30000 });
  }
  const manifest = JSON.parse(await fsp.readFile(manifestFile, 'utf8'));
  if (manifest.format !== 1 || manifest.platform !== 'windows-x64') throw failure('UNSUPPORTED_INSTALL_MANIFEST');
  const asset = manifest.hosts?.[host], script = manifest.bootstrap;
  for (const row of [asset, script]) {
    if (!row || !Number.isSafeInteger(row.bytes) || row.bytes < 1 || row.bytes > 200000000 || !/^[a-f0-9]{64}$/.test(row.sha256)) throw failure('INVALID_INSTALL_ASSET');
    trusted(row.url);
  }
  const installer = path.join(work, 'install.ps1');
  await download(script.url, installer, { ...script, maxBytes: 100000, totalMs: 30000 });
  const archive = await cachedDownload(asset, path.join(process.env.LOCALAPPDATA, 'Solevia', 'i', 'downloads'));
  const command = path.join(process.env.SystemRoot, 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe');
  const psArgs = ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', installer, '-HostKind', host,
    '-ManifestFile', manifestFile, '-ArchiveFile', archive];
  const dsh = args['dsh-executable'] || process.env.DSH_DESKTOP_NODE_EXECUTABLE || process.env.DSH_NODE_EXECUTABLE;
  if (dsh) psArgs.push('-DshExecutable', dsh);
  if (args['codex-executable']) psArgs.push('-CodexExecutable', args['codex-executable']);
  // The interactive desktop is the default target; headless is a custom profile.
  psArgs.push('-DshProfile', args['dsh-profile'] || 'desktop');
  log({ event: 'host_registration_start', host });
  const childEnv = { ...process.env }; delete childEnv.ELECTRON_RUN_AS_NODE;
  await new Promise((resolve, reject) => {
    const child = spawn(command, psArgs, { env: childEnv, stdio: 'inherit', windowsHide: true });
    const timer = setTimeout(() => {
      // Stop our entire installer tree; never terminate unrelated host processes.
      const killer = spawn('taskkill.exe', ['/PID', String(child.pid), '/T', '/F'], { windowsHide: true, stdio: 'ignore' });
      killer.on('error', () => child.kill()); reject(failure('HOST_INSTALL_TIMEOUT'));
    }, 240000);
    child.once('error', error => { clearTimeout(timer); reject(error); });
    child.once('exit', code => { clearTimeout(timer); code === 0 ? resolve() : reject(failure('HOST_INSTALL_FAILED_' + code)); });
  });
}

module.exports = { trusted, downloadOnce, download, cachedDownload, createRequest };
if (require.main === module) main(process.argv.slice(2)).catch(error => {
  log({ ok: false, code: error.code || 'INSTALL_FAILED', message: error.message }); process.exitCode = 1;
});
