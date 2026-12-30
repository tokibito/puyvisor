# Installs puyvisor from the releases on GitHub, on Windows (x64):
#
#     irm https://raw.githubusercontent.com/tokibito/puyvisor/main/install.ps1 | iex
#
# Environment variables:
#   PUYVISOR_VERSION       the version to install, such as `0.1.0`; the latest by default
#   PUYVISOR_INSTALL_DIR   where to put the program; `%LOCALAPPDATA%\Programs\puyvisor` by default
#   PUYVISOR_RELEASES_URL  where to download from instead of GitHub (a URL or a folder), for tests
#
# Run it again to update. It needs no administrator, and changes nothing outside that folder.
# Works in Windows PowerShell 5.1 and PowerShell 7.

# In a block, as `iex` would leave the variables and functions in the user's session
& {
    $ErrorActionPreference = 'Stop'
    # The progress bar makes downloads very slow in Windows PowerShell 5.1
    $ProgressPreference = 'SilentlyContinue'

    function Say([string] $Message) {
        Write-Host "puyvisor-install: $Message"
    }

    # Not `exit`, which would close the user's terminal
    function Fail([string] $Message) {
        throw "puyvisor-install: error: $Message"
    }

    function Get-File([string] $From, [string] $To) {
        try {
            if ($From -match '^https?://') {
                Invoke-WebRequest -UseBasicParsing -Uri $From -OutFile $To
            } else {
                Copy-Item -LiteralPath $From -Destination $To
            }
        } catch {
            Fail "cannot download ${From}: $($_.Exception.Message)"
        }
    }

    function Get-Sha256([string] $Path) {
        $sha = [System.Security.Cryptography.SHA256]::Create()
        $stream = [System.IO.File]::OpenRead($Path)
        try {
            return [BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-', '').ToLowerInvariant()
        } finally {
            $stream.Dispose()
            $sha.Dispose()
        }
    }

    # An emulated x64 process on Arm sees AMD64 in its environment, but not in the registry
    $arch = $env:PROCESSOR_ARCHITECTURE
    try {
        $key = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Environment'
        $arch = (Get-ItemProperty -LiteralPath $key -Name PROCESSOR_ARCHITECTURE).PROCESSOR_ARCHITECTURE
    } catch {
    }
    if ($arch -ne 'AMD64') { Fail "there is no release for Windows on '$arch'" }

    # GitHub needs TLS 1.2, which Windows PowerShell 5.1 may not offer by default
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

    $url = if ($env:PUYVISOR_RELEASES_URL) { $env:PUYVISOR_RELEASES_URL } else { 'https://github.com/tokibito/puyvisor/releases' }
    $url += if ($env:PUYVISOR_VERSION) { '/download/v' + ($env:PUYVISOR_VERSION -replace '^v', '') } else { '/latest/download' }
    $bin = if ($env:PUYVISOR_INSTALL_DIR) { $env:PUYVISOR_INSTALL_DIR } else { Join-Path $env:LOCALAPPDATA 'Programs\puyvisor' }
    $name = 'puyvisor-windows-x64'
    $archive = "$name.zip"

    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) "puyvisor-install-$([Guid]::NewGuid())"
    New-Item -ItemType Directory -Path $tmp | Out-Null
    try {
        Say "downloading $url/$archive"
        $sums = Join-Path $tmp 'SHA256SUMS'
        $zip = Join-Path $tmp $archive
        Get-File "$url/SHA256SUMS" $sums
        Get-File "$url/$archive" $zip
        $want = ''
        foreach ($line in [System.IO.File]::ReadAllLines($sums)) {
            $hash, $file = $line -split '\s+', 2
            if ($file -eq $archive) { $want = $hash }
        }
        if (-not $want) { Fail "SHA256SUMS of the release does not list $archive" }
        $got = Get-Sha256 $zip
        if ($got -ne $want) { Fail "the SHA-256 of $archive is '$got' instead of '$want'; nothing was installed, try again" }

        # Expand-Archive and Get-FileHash are scripts, which Windows does not run by default
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [System.IO.Compression.ZipFile]::ExtractToDirectory($zip, (Join-Path $tmp 'unpacked'))

        $bin = (New-Item -ItemType Directory -Force -Path $bin).FullName
        $exe = Join-Path $bin 'puyvisor.exe'
        Copy-Item -LiteralPath (Join-Path $tmp "unpacked/$name/puyvisor.exe") -Destination "$exe.new" -Force
        if (Test-Path -LiteralPath $exe) {
            # A program that runs a VM cannot be overwritten or deleted, but it can be renamed
            Move-Item -LiteralPath $exe -Destination "$exe.$([Guid]::NewGuid()).old"
        }
        Move-Item -LiteralPath "$exe.new" -Destination $exe
        # Those still in use stay until the next update
        Get-ChildItem -LiteralPath $bin -Filter 'puyvisor.exe.*.old' | Remove-Item -Force -ErrorAction SilentlyContinue
    } finally {
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }

    $version = & $exe version
    if ($LASTEXITCODE -ne 0) { Fail "installed $exe, but it does not run on this computer" }
    Say "installed $version in $bin"

    $folders = "$env:Path;$([Environment]::GetEnvironmentVariable('Path', 'User'))" -split ';' | ForEach-Object { $_.TrimEnd('\') }
    if ($folders -notcontains $bin.TrimEnd('\')) {
        $quoted = "';" + $bin.Replace("'", "''") + "'"
        Say "$bin is not in PATH; run these two lines to add it, for this terminal and for new ones:"
        Write-Host ''
        Write-Host "    `$env:Path += $quoted"
        Write-Host "    [Environment]::SetEnvironmentVariable('Path', [Environment]::GetEnvironmentVariable('Path', 'User') + $quoted, 'User')"
        Write-Host ''
    }
    Say 'next, check what this computer needs to run VMs: puyvisor doctor'
}
