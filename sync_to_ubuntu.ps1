# Sync this Windows project to the Ubuntu VM (MIRROR mode: deletions are propagated).
# Run in Windows PowerShell:
#   cd D:\CppProject\Http_epoll
#   powershell -ExecutionPolicy Bypass -File .\sync_to_ubuntu.ps1
#
# NOTE: keep this file ASCII-only. Windows PowerShell 5.1 reads .ps1 as ANSI(GBK)
# unless the file carries a UTF-8 BOM, so non-ASCII comments/strings can break parsing.

$ErrorActionPreference = 'Stop'
$src    = 'D:\CppProject\Http_epoll'
$remote = 'dabing66@192.168.42.129'
$pkg    = Join-Path $env:TEMP 'Http_epoll_sync.tgz'

# Whole-tree sync, excluding build outputs and local caches only.
# New files / dirs (src/, include/, www/, .github/, new modules) are picked up automatically.
$excludes = @(
    '--exclude=./bin',
    '--exclude=./obj',
    '--exclude=./.vs',
    '--exclude=./build',
    '--exclude=./build-asan',
    '--exclude=./build-tsan',
    '--exclude=./.git',
    '--exclude=./.workbuddy'
)

Write-Host '[1/3] packing local project ...'
& tar.exe -czf $pkg -C $src @excludes .
if ($LASTEXITCODE -ne 0) { throw 'tar failed' }

Write-Host '[2/3] uploading to Ubuntu (you will be asked for the password) ...'
& scp.exe $pkg "${remote}:projects/Http_epoll_sync.tgz"
if ($LASTEXITCODE -ne 0) { throw 'scp failed - check VM ip / network / password' }

Write-Host '[3/3] mirroring onto Ubuntu (files deleted on Windows are deleted there too) ...'
# MIRROR instead of OVERLAY. Plain "tar -xzf" only adds/overwrites: anything removed
# or moved on Windows stays on the VM forever. That is exactly how the pre-T01b flat
# layout (main.cpp, http_server.cpp, index.html, bin/, obj/) survived on the VM and
# made integration_test.sh run a stale binary.
#
# Order matters: unpack to a staging dir FIRST, wipe the target, then copy the staged
# tree in. If the upload/unpack fails, the live tree is still untouched.
# ".git" is preserved so this keeps working after T04 turns the VM into a git clone.
$remoteCmd = "set -e; " +
    "mkdir -p ~/projects/Http_epoll; " +
    "rm -rf ~/projects/.hep_stage; mkdir -p ~/projects/.hep_stage; " +
    "tar -xzf ~/projects/Http_epoll_sync.tgz -C ~/projects/.hep_stage; " +
    "rm -f ~/projects/Http_epoll_sync.tgz; " +
    "cd ~/projects/Http_epoll; " +
    "find . -mindepth 1 -maxdepth 1 ! -name .git -exec rm -rf {} +; " +
    "cp -a ~/projects/.hep_stage/. .; " +
    "rm -rf ~/projects/.hep_stage; " +
    "echo '=== sync done (mirror mode) ==='; ls -la; echo '--- tests/ ---'; ls -la tests/"
& ssh.exe $remote $remoteCmd
if ($LASTEXITCODE -ne 0) { throw 'remote mirror failed - re-run once the cause is fixed' }

Remove-Item $pkg -ErrorAction SilentlyContinue
Write-Host ''
Write-Host 'OK: ~/projects/Http_epoll on Ubuntu is now a MIRROR of this folder (deletions included).'
Write-Host 'NOTE: the mirror step removes the remote build/ directory. Rebuild with:'
Write-Host '      cd ~/projects/Http_epoll && cmake -S . -B build -DCMAKE_BUILD_TYPE=Release && cmake --build build -j4'
Write-Host 'Tip: Build Solution in Visual Studio also syncs, but it does NOT verify CMakeLists.txt.'
