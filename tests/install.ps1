# Tests install.ps1 with a made-up release on disk. Needs neither the network nor a build.
# For Windows PowerShell 5.1; most of it also runs in PowerShell 7 on Linux
$ErrorActionPreference = 'Stop'
$windows = $env:OS -eq 'Windows_NT'
$shell = (Get-Process -Id $PID).Path
$script = Join-Path (Split-Path $PSScriptRoot) 'install.ps1'
$work = Join-Path ([System.IO.Path]::GetTempPath()) "puyvisor-test-$([Guid]::NewGuid())"
$env:PUYVISOR_RELEASES_URL = "$work/releases"
$env:PUYVISOR_INSTALL_DIR = Join-Path $work "it's my bin"
$env:PUYVISOR_VERSION = ''
if (-not $windows) { $env:PROCESSOR_ARCHITECTURE = 'AMD64' }
$exe = Join-Path $env:PUYVISOR_INSTALL_DIR 'puyvisor.exe'
Add-Type -AssemblyName System.IO.Compression.FileSystem

function Check([bool] $Condition, [string] $What) {
    if (-not $Condition) { throw "FAILED: $What`n$script:log" }
}

function New-Release([string] $Folder, [string] $Version) {
    $files = Join-Path $work "files-$Version"
    $program = Join-Path $files 'puyvisor-windows-x64/puyvisor.exe'
    New-Item -ItemType Directory -Force -Path (Split-Path $program), "$work/releases/$Folder" | Out-Null
    if ($windows) {
        # With an argument other than `version` it stays, like a program that runs a VM
        Add-Type -OutputType ConsoleApplication -OutputAssembly $program -TypeDefinition @"
public class Program$($Version.Replace('.', '')) {
    public static void Main(string[] args) {
        if (args[0] == "version") System.Console.WriteLine("puyvisor $Version");
        else System.Threading.Thread.Sleep(600000);
    }
}
"@
    } else {
        [System.IO.File]::WriteAllText($program, "#!/bin/sh`necho 'puyvisor $Version'`n")
        chmod +x $program
    }
    $zip = "$work/releases/$Folder/puyvisor-windows-x64.zip"
    Remove-Item $zip -ErrorAction SilentlyContinue
    [System.IO.Compression.ZipFile]::CreateFromDirectory($files, $zip)
    $hash = (Get-FileHash -Algorithm SHA256 $zip).Hash.ToLowerInvariant()
    [System.IO.File]::WriteAllText("$work/releases/$Folder/SHA256SUMS", "$hash  puyvisor-windows-x64.zip`n")
}

# As users run it, with the policy that Windows has by default. True if it succeeds
function Install {
    $policy = if ($windows) { @('-ExecutionPolicy', 'Restricted') } else { @() }
    $command = "[System.IO.File]::ReadAllText('$script') | Invoke-Expression"
    # Windows PowerShell 5.1 makes an error of each line on the redirected standard error
    $ErrorActionPreference = 'Continue'
    $script:log = & $shell -NoProfile @policy -Command $command 2>&1 | Out-String -Width 1000
    return $LASTEXITCODE -eq 0
}

$running = $null
try {
    New-Release 'latest/download' '2.0.0'
    New-Release 'download/v1.0.0' '1.0.0'

    $env:PUYVISOR_VERSION = '1.0.0'
    Check (Install) 'install a version'
    Check ((& $exe version) -eq 'puyvisor 1.0.0') 'the version asked for is installed'
    Check ($log.Contains('$env:Path += ' + "';" + $env:PUYVISOR_INSTALL_DIR.Replace("'", "''") + "'")) 'show how to change PATH'

    if ($windows) { $running = Start-Process -FilePath $exe -ArgumentList run -PassThru -WindowStyle Hidden }
    $env:PUYVISOR_VERSION = ''
    $path = $env:Path
    $env:Path = "$path;$env:PUYVISOR_INSTALL_DIR"
    Check (Install) 'update to the latest, also while the old one runs'
    $env:Path = $path
    Check ((& $exe version) -eq 'puyvisor 2.0.0') 'the latest version is installed'
    Check (-not $log.Contains('$env:Path')) 'say nothing of PATH when it is right'
    if ($windows) {
        Check (-not $running.HasExited) 'the old program still runs'
        $running.Kill()
        $running.WaitForExit()
    }
    Check (Install) 'install the same version again'
    Check (@(Get-ChildItem -LiteralPath $env:PUYVISOR_INSTALL_DIR).Count -eq 1) 'the old programs are gone'

    New-Release 'latest/download' '3.0.0'
    [System.IO.File]::AppendAllText("$work/releases/latest/download/puyvisor-windows-x64.zip", 'broken')
    Check (-not (Install)) 'refuse a wrong hash'
    Check ($log.Contains('nothing was installed')) 'say that the hash is wrong'
    $env:PUYVISOR_VERSION = '9.9.9'
    Check (-not (Install)) 'refuse a version that does not exist'
    Check ((& $exe version) -eq 'puyvisor 2.0.0') 'keep the old version after a failure'
} finally {
    if ($running -and -not $running.HasExited) { $running.Kill() }
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Host 'install.ps1: all passed'
