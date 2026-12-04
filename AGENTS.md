# Solevia installation entry for Agents

For a request to install Solevia as a Codex or DeepSeek Harness (DSH) plugin,
use the generated executable entry at the beginning of [README.md](README.md).
Read [INSTALL.md](INSTALL.md) for its validation contract and preview status.
The canonical machine-readable package list is [plugins/install.json](plugins/install.json).
The DSH installer is [plugins/install.cjs](plugins/install.cjs), using the host runtime.
The PowerShell installer is [plugins/install.ps1](plugins/install.ps1).
The repository also distributes a standalone desktop application; that entry
is documented separately in START_HERE.md.

Keep installation behavior and validation requirements in INSTALL.md; this
file only routes Agents to that single installation contract.
