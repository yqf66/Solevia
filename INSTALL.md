<!-- solevia-install-entry:start -->
## Agent 安装入口：在当前 Codex / DSH 中执行

用户要求安装本仓库插件时，执行下面同一段 PowerShell。它自动选择当前 DSH 宿主 Node 或 Codex 入口，完成可信下载、校验、官方注册、服务启动及原生工具验证。DSH 入口会自行尝试 Release、raw 和 GitHub API 三个官方地址；错误已包含恢复动作，无需另找镜像或编写下载器。此为 Windows x64 **安装预览**，完整 Solevia Bench 尚未通过。

```powershell
$soleviaNode = $env:DSH_NODE_EXECUTABLE
if (-not $soleviaNode) { $soleviaNode = $env:DSH_DESKTOP_NODE_EXECUTABLE }
if ($soleviaNode) {
    $env:ELECTRON_RUN_AS_NODE = '1'
    $soleviaLoader = Join-Path $env:TEMP ('solevia-entry-' + [Guid]::NewGuid().ToString('N') + '.cjs')
    [IO.File]::WriteAllText($soleviaLoader, @'
const https = require('node:https'); const fs = require('node:fs'); const path = require('node:path'); const os = require('node:os'); const crypto = require('node:crypto'); const { spawn } = require('node:child_process'); const expected = '7f2269944ad1cbe47c1b64b14c6c94dec1cc6de535d8cb45e42887e11cef50fa'; const sources = [ 'https://github.com/yqf66/Solevia/releases/download/plugins-preview-20261204.4/install.cjs', 'https://raw.githubusercontent.com/yqf66/Solevia/main/plugins/install.cjs', 'https://api.github.com/repos/yqf66/Solevia/contents/plugins/install.cjs?ref=main' ]; function allowed(value, redirect) { const u = new URL(value); const repo = ['github.com', 'raw.githubusercontent.com'].includes(u.hostname) && u.pathname.startsWith('/yqf66/Solevia/'); const api = u.hostname === 'api.github.com' && u.pathname === '/repos/yqf66/Solevia/contents/plugins/install.cjs'; const asset = redirect && ['release-assets.githubusercontent.com', 'objects.githubusercontent.com'].includes(u.hostname); if (u.protocol !== 'https:' || u.username || u.password || u.port || !(repo || api || asset)) throw Error('ENTRY_UNTRUSTED_URL'); return u; } function read(value, request = https.request) { return new Promise((resolve, reject) => { let active; const timer = setTimeout(() => { active?.destroy(); reject(Error('ENTRY_NETWORK_TIMEOUT')); }, 20000); const finish = (error, data) => { clearTimeout(timer); error ? reject(error) : resolve(data); }; function open(url, hops = 0) { let u; try { u = allowed(url, hops > 0); if (hops > 5) throw Error('ENTRY_REDIRECT_LIMIT'); } catch (e) { return finish(e); } active = request(u, { headers: { 'User-Agent': 'Solevia-install-entry', 'Accept': 'application/vnd.github.raw+json' } }, res => { if ([301, 302, 303, 307, 308].includes(res.statusCode)) { const next = new URL(res.headers.location, u).href; res.destroy(); return open(next, hops + 1); } if (res.statusCode !== 200) { res.destroy(); return finish(Error('ENTRY_HTTP_' + res.statusCode)); } const chunks = []; let size = 0; res.on('data', b => { size += b.length; if (size > 100000) { res.destroy(); finish(Error('ENTRY_SIZE_LIMIT')); } else chunks.push(b); }); res.on('error', finish); res.on('end', () => { try { let data = Buffer.concat(chunks); if (u.hostname === 'api.github.com' && data[0] === 123) { const item = JSON.parse(data.toString()); if (item.encoding !== 'base64' || item.path !== 'plugins/install.cjs' || item.type !== 'file') throw Error('ENTRY_INVALID_CONTENT'); data = Buffer.from(item.content, 'base64'); } finish(null, data); } catch (e) { finish(e); } }); }); active.on('error', finish); active.end(); } open(value); }); } async function retrieve(request) { for (let i = 0; i < sources.length; i++) { let data; try { data = await read(sources[i], request); } catch (e) { process.stderr.write(JSON.stringify({ event: 'entry_source_error', source: i + 1, code: e.message }) + '\n'); if (/UNTRUSTED|SIZE_LIMIT|INVALID_CONTENT|REDIRECT_LIMIT/.test(e.message)) throw e; if (i < sources.length - 1) continue; throw Error('ENTRY_NETWORK_UNAVAILABLE: retry the same entry after restoring GitHub access'); } if (crypto.createHash('sha256').update(data).digest('hex') !== expected) throw Error('ENTRY_CHECKSUM_MISMATCH'); process.stderr.write(JSON.stringify({ event: 'entry_verified', source: i + 1, sha256: expected }) + '\n'); return data; } } async function main() { const data = await retrieve(); const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'solevia-entry-')); const file = path.join(directory, 'install.cjs'); fs.writeFileSync(file, data, { flag: 'wx', mode: 0o600 }); const args = [file, '--host', 'dsh', '--dsh-executable', process.execPath]; if (process.env.DSH_PROFILE) args.push('--dsh-profile', process.env.DSH_PROFILE); await new Promise((resolve, reject) => { const child = spawn(process.execPath, args, { stdio: 'inherit', windowsHide: true }); child.once('error', reject); child.once('exit', code => { fs.unlinkSync(file); fs.rmdirSync(directory); code === 0 ? resolve() : reject(Error('INSTALL_EXIT_' + code)); }); }); } module.exports = { allowed, read, retrieve, main }; if (require.main === module) main().catch(e => { process.stderr.write(JSON.stringify({ ok: false, code: e.message }) + '\n'); process.exitCode = 1; });
'@, [Text.UTF8Encoding]::new($false))
    & $soleviaNode $soleviaLoader | Out-Host
    $soleviaExit = $LASTEXITCODE
    Remove-Item -LiteralPath $soleviaLoader -ErrorAction SilentlyContinue
    if ($soleviaExit -ne 0) { throw 'Solevia installation failed; retain the JSON error and retry this same entry after fixing connectivity.' }
} else {
    $soleviaInstaller = Join-Path $env:TEMP ('solevia-' + [Guid]::NewGuid().ToString('N') + '.ps1')
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    Invoke-WebRequest -UseBasicParsing -TimeoutSec 30 'https://github.com/yqf66/Solevia/releases/download/plugins-preview-20261204.4/install.ps1' -OutFile $soleviaInstaller
    & (Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe') -NoProfile -ExecutionPolicy Bypass -File $soleviaInstaller -HostKind Codex
    if ($LASTEXITCODE -ne 0) { throw 'Solevia installation failed; retain the error.' }
}
```

详细安装合同与成功条件见 [INSTALL.md](INSTALL.md)。
<!-- solevia-install-entry:end -->

# 让 Agent 安装 Solevia 插件

对 Codex 或 DeepSeek Harness（DSH）说：

> 给我安装 https://github.com/yqf66/Solevia 的插件。

本入口当前提供 **Windows x64 安装预览版**。它用于验证公网安装与自动启动；尚未通过完整 Solevia Bench，不代表正式版已获发布许可。桌面独立应用与这个插件预览是不同下载项。

## 安装合同

首页与本页顶部的入口由同一模板生成。先阅读再直接执行所示完整 PowerShell，保留 stderr JSON 进度与最终 stdout JSON。DSH 使用环境提供的宿主 Node，入口依次尝试本仓库 Release、raw、GitHub API；固定 SHA-256 一致才执行安装器。不要克隆源码、另写下载器、复用其他目录里的包或使用第三方镜像。

安装器连接/响应头上限 15 秒，无数据等待 20 秒，每次传输 180 秒，瞬时错误最多两次。完整包中断后从按 SHA-256 隔离的安装器缓存续传；本次失败后重跑同一入口也能继续。缓存加锁防止并发写，完整缓存复用前重新校验大小和 SHA-256；服务器忽略 Range 时重新下载。所有官方来源不可用时返回明确错误，恢复网络后重跑同一入口。错误大小、哈希、重定向或范围直接拒绝并清理半成品。

直接调用并检查退出码。安装会启动持久后台服务，`Start-Process -Wait` 等待整棵后代树，不能用于等待安装完成；如需分离进程，只对安装进程对象有时限地 `WaitForExit()`，保留输出并检查该进程的退出码。不要因为后台服务仍运行而结束已成功安装的服务。

DSH 默认安装到当前 Windows 用户的 `desktop` profile。自定义 profile 在 Node 入口传 `--dsh-profile 实际名称`，PowerShell 入口传 `-DshProfile 实际名称`；`DSH_HOME` 和 `CODEX_HOME` 均沿用宿主环境。不要为安装而覆盖宿主的用户目录。沙箱若拒绝宿主目录写入，应申请宿主明确授权，不能绕过权限；不要把权限拒绝报告为网络超时。

非标准安装位置可传 `-CodexExecutable` 或 `-DshExecutable` 指定宿主实际的 `.exe`。找不到宿主、未登录、网络失败或校验失败时，保留明确错误，不要假称已安装成功，不要下载未知第三方运行时。受限环境需要的系统授权由当前宿主按自身规则处理。

成功以进程退出码为 0、最终 JSON 中 `ok: true` 和 `verification.ok: true` 为准。Codex 验证实际 MCP `list_goals`，DSH 验证原生工具 `solevia_list_goals`；两者都会实际拉起服务。仅下载完成不算安装成功。
安装后由宿主刷新插件列表；必要时新建聊天或重开宿主。再调用 Solevia 的打开工作台工具。不要承诺在尚未刷新工具的旧聊天里立即调用。模型使用宿主自己的登录与授权，安装包不包含作者账户。

## 后续打开与数据

打开工作台或读取工具会自动检查并启动服务。目标和计划保存在当前用户的 `%LOCALAPPDATA%/Solevia/plugins/`，独立于插件版本；更新或卸载包时请保留这个目录。运行缓存位于 `%LOCALAPPDATA%/Solevia/p/`，安装器文件位于 `%LOCALAPPDATA%/Solevia/i/`。不写注册表启动项，不需常驻开机服务。

服务意外退出后，再次读取或打开会恢复。无法确认结果的写入不会自动重放。宿主登录、模型额度和网络仍由用户自己的账户提供。

## 验收状态

公网安装、干净宿主配置和真实系统账户是不同的验收范围。预览版本的准确证据和缺口记录在对应 GitHub Release 说明中；不能把同一个 Windows 用户下的空目录测试写成全新系统账户验收。正式版仍须通过项目完整发布门禁。
