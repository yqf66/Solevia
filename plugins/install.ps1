[CmdletBinding()]
param(
    [ValidateSet('Auto','Codex','DSH')][string]$HostKind = 'Auto',
    [string]$CodexExecutable,
    [string]$DshExecutable,
    [string]$DshProfile = 'desktop',
    [string]$ManifestUrl = 'https://github.com/yqf66/Solevia/releases/download/plugins-preview-20261204.2/install.json',
    [string]$ManifestFile,
    [string]$ArchiveFile
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)

function Download([string]$Url, [string]$Destination) {
    $uri = [Uri]$Url
    if ($uri.Scheme -ne 'https' -or $uri.Host -notin @('github.com','raw.githubusercontent.com') -or
        $uri.AbsolutePath -notlike '/yqf66/Solevia/*') { throw 'UNTRUSTED_DOWNLOAD_URL' }
    $request = [Net.HttpWebRequest]::Create($uri)
    $request.UserAgent = 'Solevia-plugin-installer'
    $request.Timeout = 15000; $request.ReadWriteTimeout = 20000
    $response = $null; $stream = $null; $output = $null; $done = $false
    $clock = [Diagnostics.Stopwatch]::StartNew(); $count = 0L; $last = 0L
    try {
        $response = $request.GetResponse(); $stream = $response.GetResponseStream()
        $output = [IO.File]::Open($Destination + '.partial', [IO.FileMode]::Create)
        $buffer = [byte[]]::new(65536)
        while (($read = $stream.Read($buffer, 0, $buffer.Length)) -gt 0) {
            $count += $read
            if ($count -gt 200000000) { throw 'DOWNLOAD_SIZE_LIMIT' }
            if ($clock.Elapsed.TotalSeconds -gt 180) { throw 'DOWNLOAD_TOTAL_TIMEOUT' }
            $output.Write($buffer, 0, $read)
            if ($clock.ElapsedMilliseconds - $last -ge 5000) {
                Write-Host ('Download: {0} bytes, {1:N1}s' -f $count, $clock.Elapsed.TotalSeconds)
                $last = $clock.ElapsedMilliseconds
            }
        }
        $output.Dispose(); $output = $null
        Move-Item -LiteralPath ($Destination + '.partial') -Destination $Destination
        $done = $true
    } finally {
        if ($output) { $output.Dispose() }; if ($stream) { $stream.Dispose() }; if ($response) { $response.Dispose() }
        if (-not $done) { [IO.File]::Delete($Destination + '.partial') }
    }
}
try {
    if (-not [Environment]::Is64BitOperatingSystem -or $env:PROCESSOR_ARCHITECTURE -eq 'ARM64') {
        throw 'This plugin package requires Windows x64.'
    }
    if ($HostKind -eq 'Auto') {
        if ($env:CODEX_THREAD_ID) { $HostKind = 'Codex' }
        elseif ($env:DSH_PRIMARY_RUNTIME -or $env:DSH_DESKTOP_NODE_EXECUTABLE) { $HostKind = 'DSH' }
        else { throw 'HOST_CONTEXT_REQUIRED: the Agent must pass -HostKind Codex or -HostKind DSH for its own host.' }
    }
    $base = Join-Path $env:LOCALAPPDATA 'Solevia/i'
    [void][IO.Directory]::CreateDirectory($base)
    $work = Join-Path $base ([Guid]::NewGuid().ToString('N').Substring(0,12))
    [void][IO.Directory]::CreateDirectory($work)
    if ([bool]$ManifestFile -ne [bool]$ArchiveFile) { throw 'OFFLINE_INPUTS_REQUIRE_MANIFEST_AND_ARCHIVE' }
    if (-not $ManifestFile) {
        $ManifestFile = Join-Path $work 'install.json'
        Download $ManifestUrl $ManifestFile
    }
    $manifest = Get-Content -Raw -LiteralPath $manifestFile -Encoding UTF8 | ConvertFrom-Json
    if ($manifest.format -ne 1 -or $manifest.platform -ne 'windows-x64') { throw 'UNSUPPORTED_INSTALL_MANIFEST' }
    $hostKey = $HostKind.ToLowerInvariant()
    $asset = $manifest.hosts.$hostKey
    if (-not $asset -or $asset.sha256 -notmatch '^[a-f0-9]{64}$' -or $asset.bytes -lt 1 -or $asset.bytes -gt 200000000) {
        throw 'INVALID_INSTALL_ASSET'
    }
    Write-Host ('Downloading Solevia {0} {1} ({2})' -f $HostKind, $asset.version, $manifest.channel)
    if ($ArchiveFile) { $archive = $ArchiveFile }
    else { $archive = Join-Path $work 'plugin.zip'; Download $asset.url $archive }
    $hashStream = [IO.File]::OpenRead($archive)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $actualHash = ([BitConverter]::ToString($sha.ComputeHash($hashStream))).Replace('-','').ToLowerInvariant() }
    finally { $hashStream.Dispose(); $sha.Dispose() }
    if ((Get-Item -LiteralPath $archive).Length -ne $asset.bytes -or $actualHash -ne $asset.sha256) {
        throw 'PACKAGE_CHECKSUM_MISMATCH'
    }
    # Extract the checked ZIP with explicit path and link checks. This does not
    # require Python, Node, pnpm, administrator access, or global PATH changes.
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $destination = Join-Path $work 'unpacked'
    [void][IO.Directory]::CreateDirectory($destination)
    $root = [IO.Path]::GetFullPath($destination) + [IO.Path]::DirectorySeparatorChar
    $zip = [IO.Compression.ZipFile]::OpenRead($archive)
    try {
        $total = 0L
        $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($entry in $zip.Entries) {
            $name = $entry.FullName
            $total += $entry.Length
            if ($total -gt 600000000 -or $name.Contains('\') -or $name.Contains(':') -or
                $name -match '(^|/)\.\.(/|$)' -or (($entry.ExternalAttributes -shr 16) -band 0xF000) -eq 0xA000) {
                throw 'UNSAFE_ARCHIVE_ENTRY'
            }
            $target = [IO.Path]::GetFullPath((Join-Path $destination $name))
            if (-not $target.StartsWith($root, [StringComparison]::OrdinalIgnoreCase) -or -not $names.Add($target)) {
                throw 'UNSAFE_ARCHIVE_PATH'
            }
            if ($name.EndsWith('/')) { [void][IO.Directory]::CreateDirectory($target); continue }
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
            [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $target, $false)
        }
    } finally { $zip.Dispose() }
    $plugin = Join-Path $destination 'plugin'
    $python = Join-Path $plugin 'runtime/python.exe'
    $arguments = @('-X','utf8',(Join-Path $plugin 'install.py'),'--host',$hostKey,'--dsh-profile',$DshProfile)
    if ($CodexExecutable) { $arguments += @('--codex-executable',$CodexExecutable) }
    if ($DshExecutable) { $arguments += @('--dsh-executable',$DshExecutable) }
    & $python @arguments
    if ($LASTEXITCODE -ne 0) { throw ('PLUGIN_INSTALL_FAILED: exit ' + $LASTEXITCODE) }
} catch {
    Write-Error $_
    exit 1
}
