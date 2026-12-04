# 让 Agent 安装 Solevia 插件

对 Codex 或 DeepSeek Harness（DSH）说：

> 给我安装 https://github.com/yqf66/Solevia 的插件。

本入口当前提供 **Windows x64 安装预览版**。它用于验证公网安装与自动启动；尚未通过完整 Solevia Bench，不代表正式版已获发布许可。桌面独立应用与这个插件预览是不同下载项。

## 给执行安装的 Agent

1. 根据你当前所在的宿主选择 `Codex` 或 `DSH`。不要只看机器上装了什么；同一台机器可以同时有两个宿主。
2. 读取本仓库的 [安装清单](plugins/install.json) 和 [安装脚本](plugins/install.ps1)。脚本从本仓库 GitHub Release 下载完整插件，检查长度、SHA-256 和解压路径，使用随包运行时与宿主官方安装器；无需全局 Python、Node、pnpm，也不要运行源码仓库的开发安装脚本。
3. **DSH 优先使用宿主自带 Node 的安装器** [install.cjs](plugins/install.cjs)。Windows 沙箱中的 PowerShell/curl 可能因 Schannel `SEC_E_NO_CREDENTIALS` 无法连接；不要关闭证书校验，也不要改用未知镜像。先阅读源码，再按以下方式下载并执行。`DSH_NODE_EXECUTABLE` 或 `DSH_DESKTOP_NODE_EXECUTABLE` 由宿主提供，不需要全局 Node：

```powershell
$node = $env:DSH_NODE_EXECUTABLE
if (-not $node) { $node = $env:DSH_DESKTOP_NODE_EXECUTABLE }
if (-not $node) { throw '请指定当前 DSH 宿主实际的可执行文件路径' }
$env:ELECTRON_RUN_AS_NODE = '1'
$installer = Join-Path $env:TEMP ('solevia-install-' + [Guid]::NewGuid().ToString('N') + '.cjs')
& $node -e 'const fs=require("node:fs");fetch("https://github.com/yqf66/Solevia/releases/download/plugins-preview-20261204.2/install.cjs",{signal:AbortSignal.timeout(30000)}).then(async r=>{if(!r.ok)throw Error("HTTP "+r.status);const b=Buffer.from(await r.arrayBuffer());if(b.length>100000)throw Error("SCRIPT_SIZE_LIMIT");fs.writeFileSync(process.argv[1],b)}).catch(e=>{console.error(e.message);process.exitCode=1})' $installer
if ($LASTEXITCODE -ne 0) { throw '安装入口下载失败，保留错误并检查网络' }
& $node $installer --host dsh --dsh-executable $node
```

按示例用 `&` 直接调用安装器并检查 `$LASTEXITCODE`。安装验证会启动持久后台服务；不要用 `Start-Process -Wait` 等待安装器，因为 Windows PowerShell 会等待整棵后代进程树，服务正常运行也会让等待不结束。确需独立进程时，用 `-PassThru` 获取进程对象，对该对象调用有时限的 `WaitForExit(毫秒)`，再检查它的 `ExitCode`，同时保留输出。不要因后台服务仍在运行而杀掉已成功安装的服务。

安装器从 GitHub Release 读取清单，使用 Node 流式下载和验证哈希，再交给 PowerShell 做本地解压与官方注册；此时 PowerShell 无需联网。下载连接等待上限 15 秒、无数据等待上限 20 秒、每次总传输上限 180 秒，瞬时网络错误最多尝试两次。每 5 秒输出已下载字节；校验失败直接终止。发布清单不可用时只回退到本仓库 raw 地址。大文件传输的进度与错误应保留，不要另写无超时下载器。

Codex 使用 PowerShell 入口（Windows PowerShell 5.1 及以上）：

```powershell
$installer = Join-Path $env:TEMP ('solevia-install-' + [Guid]::NewGuid().ToString('N') + '.ps1')
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
Invoke-WebRequest -UseBasicParsing -TimeoutSec 30 'https://github.com/yqf66/Solevia/releases/download/plugins-preview-20261204.2/install.ps1' -OutFile $installer
# 阅读脚本后，在下面的 Codex / DSH 中使用你实际所在的宿主。
powershell.exe -NoProfile -ExecutionPolicy Bypass -File $installer -HostKind Codex
```

DSH 默认安装到当前 Windows 用户的 `desktop` profile。自定义 profile 在 Node 入口传 `--dsh-profile 实际名称`，PowerShell 入口传 `-DshProfile 实际名称`；`DSH_HOME` 和 `CODEX_HOME` 均沿用宿主环境。不要为安装而覆盖宿主的用户目录。沙箱若拒绝宿主目录写入，应申请宿主明确授权，不能绕过权限；不要把权限拒绝报告为网络超时。

非标准安装位置可传 `-CodexExecutable` 或 `-DshExecutable` 指定宿主实际的 `.exe`。找不到宿主、未登录、网络失败或校验失败时，保留明确错误，不要假称已安装成功，不要下载未知第三方运行时。受限环境需要的系统授权由当前宿主按自身规则处理。

4. 成功以进程退出码为 0、最终 JSON 中 `ok: true` 和 `verification.ok: true` 为准。Codex 验证实际 MCP `list_goals`，DSH 验证原生工具 `solevia_list_goals`；两者都会实际拉起服务。仅下载完成不算安装成功。
5. 安装后由宿主刷新插件列表；必要时新建聊天或重开宿主。再调用 Solevia 的打开工作台工具。不要承诺在尚未刷新工具的旧聊天里立即调用。模型使用宿主自己的登录与授权，安装包不包含作者账户。

## 后续打开与数据

打开工作台或读取工具会自动检查并启动服务。目标和计划保存在当前用户的 `%LOCALAPPDATA%/Solevia/plugins/`，独立于插件版本；更新或卸载包时请保留这个目录。运行缓存位于 `%LOCALAPPDATA%/Solevia/p/`，安装器文件位于 `%LOCALAPPDATA%/Solevia/i/`。不写注册表启动项，不需常驻开机服务。

服务意外退出后，再次读取或打开会恢复。无法确认结果的写入不会自动重放。宿主登录、模型额度和网络仍由用户自己的账户提供。

## 验收状态

公网安装、干净宿主配置和真实系统账户是不同的验收范围。预览版本的准确证据和缺口记录在对应 GitHub Release 说明中；不能把同一个 Windows 用户下的空目录测试写成全新系统账户验收。正式版仍须通过项目完整发布门禁。
