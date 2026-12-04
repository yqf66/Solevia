$soleviaNode = $env:DSH_NODE_EXECUTABLE
if (-not $soleviaNode) { $soleviaNode = $env:DSH_DESKTOP_NODE_EXECUTABLE }
if ($soleviaNode) {
    # Follow the current user's enabled Windows proxy when HTTPS_PROXY is absent.
    # This reads existing settings; it never changes Windows configuration.
    if (-not $env:HTTPS_PROXY) {
        $soleviaNetwork = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -ErrorAction SilentlyContinue
        if ($soleviaNetwork.ProxyEnable -eq 1 -and $soleviaNetwork.ProxyServer) {
            $soleviaProxy = [string]$soleviaNetwork.ProxyServer
            if ($soleviaProxy -match '(?:^|;)https=([^;]+)') { $soleviaProxy = $Matches[1] }
            elseif ($soleviaProxy -match '(?:^|;)http=([^;]+)') { $soleviaProxy = $Matches[1] }
            elseif ($soleviaProxy.Contains(';') -or $soleviaProxy.Contains('=')) { $soleviaProxy = '' }
            if ($soleviaProxy) {
                if ($soleviaProxy -notmatch '^https?://') { $soleviaProxy = 'http://' + $soleviaProxy }
                $env:HTTPS_PROXY = $soleviaProxy
                if (-not $env:NO_PROXY -and $soleviaNetwork.ProxyOverride) {
                    $env:NO_PROXY = (($soleviaNetwork.ProxyOverride -split ';' | Where-Object { $_ -and $_ -ne '<local>' }) -join ',')
                }
            }
        }
    }
    $env:ELECTRON_RUN_AS_NODE = '1'
    $soleviaLoader = Join-Path $env:TEMP ('solevia-entry-' + [Guid]::NewGuid().ToString('N') + '.cjs')
    [IO.File]::WriteAllText($soleviaLoader, @'
const https = require('node:https'); const fs = require('node:fs'); const path = require('node:path'); const os = require('node:os'); const crypto = require('node:crypto'); const { spawn } = require('node:child_process'); let networkAgent; function networkRequest(url, options, callback) { try { networkAgent ??= new https.Agent({ proxyEnv: process.env }); return https.request(url, { ...options, agent: networkAgent }, callback); } catch { throw Error('ENTRY_TRANSPORT_CONFIGURATION_INVALID'); } } const expected = '221bec35f76a2a26b871302684503cbe9d98b3ccb5f2ffdce400b91662fc857f'; const sources = [ 'https://github.com/yqf66/Solevia/releases/download/plugins-preview-20261204.5/install.cjs', 'https://raw.githubusercontent.com/yqf66/Solevia/main/plugins/install.cjs', 'https://api.github.com/repos/yqf66/Solevia/contents/plugins/install.cjs?ref=main' ]; function allowed(value, redirect) { const u = new URL(value); const repo = ['github.com', 'raw.githubusercontent.com'].includes(u.hostname) && u.pathname.startsWith('/yqf66/Solevia/'); const api = u.hostname === 'api.github.com' && u.pathname === '/repos/yqf66/Solevia/contents/plugins/install.cjs'; const asset = redirect && ['release-assets.githubusercontent.com', 'objects.githubusercontent.com'].includes(u.hostname); if (u.protocol !== 'https:' || u.username || u.password || u.port || !(repo || api || asset)) throw Error('ENTRY_UNTRUSTED_URL'); return u; } function read(value, request = networkRequest) { return new Promise((resolve, reject) => { let active; const timer = setTimeout(() => { active?.destroy(); reject(Error('ENTRY_NETWORK_TIMEOUT')); }, 20000); const finish = (error, data) => { clearTimeout(timer); error ? reject(error) : resolve(data); }; function open(url, hops = 0) { let u; try { u = allowed(url, hops > 0); if (hops > 5) throw Error('ENTRY_REDIRECT_LIMIT'); } catch (e) { return finish(e); } active = request(u, { headers: { 'User-Agent': 'Solevia-install-entry', 'Accept': 'application/vnd.github.raw+json' } }, res => { if ([301, 302, 303, 307, 308].includes(res.statusCode)) { const next = new URL(res.headers.location, u).href; res.destroy(); return open(next, hops + 1); } if (res.statusCode !== 200) { res.destroy(); return finish(Error('ENTRY_HTTP_' + res.statusCode)); } const chunks = []; let size = 0; res.on('data', b => { size += b.length; if (size > 100000) { res.destroy(); finish(Error('ENTRY_SIZE_LIMIT')); } else chunks.push(b); }); res.on('error', finish); res.on('end', () => { try { let data = Buffer.concat(chunks); if (u.hostname === 'api.github.com' && data[0] === 123) { const item = JSON.parse(data.toString()); if (item.encoding !== 'base64' || item.path !== 'plugins/install.cjs' || item.type !== 'file') throw Error('ENTRY_INVALID_CONTENT'); data = Buffer.from(item.content, 'base64'); } finish(null, data); } catch (e) { finish(e); } }); }); active.on('error', finish); active.end(); } open(value); }); } async function retrieve(request) { for (let i = 0; i < sources.length; i++) { let data; try { data = await read(sources[i], request); } catch (e) { process.stderr.write(JSON.stringify({ event: 'entry_source_error', source: i + 1, code: e.message }) + '\n'); if (/UNTRUSTED|SIZE_LIMIT|INVALID_CONTENT|REDIRECT_LIMIT/.test(e.message)) throw e; if (i < sources.length - 1) continue; throw Error('ENTRY_NETWORK_UNAVAILABLE: retry the same entry after restoring GitHub access'); } if (crypto.createHash('sha256').update(data).digest('hex') !== expected) throw Error('ENTRY_CHECKSUM_MISMATCH'); process.stderr.write(JSON.stringify({ event: 'entry_verified', source: i + 1, sha256: expected }) + '\n'); return data; } } async function main() { const data = await retrieve(); const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'solevia-entry-')); const file = path.join(directory, 'install.cjs'); fs.writeFileSync(file, data, { flag: 'wx', mode: 0o600 }); const args = [file, '--host', 'dsh', '--dsh-executable', process.execPath]; if (process.env.DSH_PROFILE) args.push('--dsh-profile', process.env.DSH_PROFILE); await new Promise((resolve, reject) => { const child = spawn(process.execPath, args, { stdio: 'inherit', windowsHide: true }); child.once('error', reject); child.once('exit', code => { fs.unlinkSync(file); fs.rmdirSync(directory); code === 0 ? resolve() : reject(Error('INSTALL_EXIT_' + code)); }); }); } module.exports = { allowed, read, retrieve, main }; if (require.main === module) main().catch(e => { process.stderr.write(JSON.stringify({ ok: false, code: e.message }) + '\n'); process.exitCode = 1; });
'@, [Text.UTF8Encoding]::new($false))
    & $soleviaNode $soleviaLoader | Out-Host
    $soleviaExit = $LASTEXITCODE
    Remove-Item -LiteralPath $soleviaLoader -ErrorAction SilentlyContinue
    if ($soleviaExit -ne 0) { throw 'Solevia installation failed; retain the JSON error and retry this same entry after fixing connectivity.' }
} else {
    $soleviaInstaller = Join-Path $env:TEMP ('solevia-' + [Guid]::NewGuid().ToString('N') + '.ps1')
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    Invoke-WebRequest -UseBasicParsing -TimeoutSec 30 'https://github.com/yqf66/Solevia/releases/download/plugins-preview-20261204.5/install.ps1' -OutFile $soleviaInstaller
    & (Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe') -NoProfile -ExecutionPolicy Bypass -File $soleviaInstaller -HostKind Codex
    if ($LASTEXITCODE -ne 0) { throw 'Solevia installation failed; retain the error.' }
}
