[CmdletBinding()]
param(
    [Parameter(Position = 0, Mandatory)][ValidateSet('ARM', 'x86', 'x64')][string]$Architecture,
    [Parameter(Position = 1, Mandatory)][ValidateSet('Debug', 'Release')][string]$Configuration,
    [Parameter(Position = 2, Mandatory)][string]$MSBuild,
    [Parameter(Position = 3, Mandatory)][string]$TargetSdk
)

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$projectDir = Join-Path $root 'src/Yanshuai.Messages'
$project = Join-Path $projectDir 'Yanshuai.Messages.csproj'
$manifestPath = Join-Path $projectDir 'Package.appxmanifest'
[xml]$sourceManifest = Get-Content -LiteralPath $manifestPath -Raw
$runtime = $env:PYUWP_RUNTIME_DIR
if ([string]::IsNullOrWhiteSpace($runtime) -or !(Test-Path -LiteralPath $runtime -PathType Container)) {
    throw 'PYUWP_RUNTIME_DIR is unavailable. Run scripts/Prepare-PythonRuntime.ps1 first.'
}

$options = @(
    $project, '/restore', '/t:Build', '/nologo', '/nr:false', '/v:minimal', '/m:1',
    "/p:Configuration=$Configuration",
    "/p:Platform=$Architecture",
    "/p:TargetPlatformVersion=$TargetSdk",
    '/p:AppxBundle=Never',
    '/p:AppxPackageSigningEnabled=false',
    '/p:GenerateAppxPackageOnBuild=true',
    "/p:PyUwpRuntimeDir=$runtime"
)
& $MSBuild @options
if ($LASTEXITCODE -ne 0) { throw "Build failed for $Architecture" }

Add-Type -AssemblyName System.IO.Compression.FileSystem
$packages = @(Get-ChildItem -LiteralPath $projectDir -Recurse -File -Filter '*.appx' |
    Where-Object { $_.FullName -match '\\AppPackages\\' -and $_.FullName -notmatch '[\\/]Dependencies[\\/]' })
$main = @($packages | Where-Object { $_.BaseName -like "Yanshuai.Messages_*_$Architecture.appx" })
if ($main.Count -ne 1) { throw "Expected one main $Architecture APPX, found $($main.Count)." }

$zip = [IO.Compression.ZipFile]::OpenRead($main[0].FullName)
try {
    $reader = [IO.StreamReader]::new($zip.GetEntry('AppxManifest.xml').Open())
    try { [xml]$manifest = $reader.ReadToEnd() } finally { $reader.Dispose() }
    $identity = $manifest.Package.Identity
    if ($identity.ProcessorArchitecture -ne $Architecture) { throw "Unexpected architecture: $($identity.ProcessorArchitecture)" }
    if ($identity.Name -cne $sourceManifest.Package.Identity.Name) { throw 'Unexpected package name.' }
    if ($identity.Publisher -cne $sourceManifest.Package.Identity.Publisher) {
        throw "Publisher '$($identity.Publisher)' does not match source manifest '$($sourceManifest.Package.Identity.Publisher)'."
    }
    if ($manifest.Package.Dependencies.TargetDeviceFamily.MinVersion -ne '10.0.14393.0') {
        throw 'Unexpected minimum device version.'
    }

    if ($Architecture -eq 'ARM') {
        foreach ($name in @('python-uwp.dll', 'z.dll')) {
            $entry = $zip.GetEntry($name)
            if (!$entry) { throw "Missing ARM runtime file: $name" }
            $stream = $entry.Open()
            $memory = [IO.MemoryStream]::new()
            try {
                $stream.CopyTo($memory)
                $bytes = $memory.ToArray()
                if ($bytes.Length -lt 64) { throw "Invalid PE file: $name" }
                $peOffset = [BitConverter]::ToInt32($bytes, 60)
                if ($peOffset + 4 -gt $bytes.Length -or [BitConverter]::ToUInt32($bytes, $peOffset) -ne 0x00004550) {
                    throw "Invalid PE header: $name"
                }
                $machine = [BitConverter]::ToUInt16($bytes, $peOffset + 4)
                if ($machine -ne 0x01C4) { throw "$name machine is 0x$($machine.ToString('X4')), expected ARM32 0x01C4." }
            } finally {
                $memory.Dispose()
                $stream.Dispose()
            }
        }

        $sourceLib = Join-Path $runtime 'Lib'
        foreach ($file in Get-ChildItem -LiteralPath $sourceLib -Recurse -File) {
            $relative = $file.FullName.Substring($sourceLib.Length + 1).Replace('\', '/')
            $entry = $zip.GetEntry("Lib/$relative")
            if (!$entry) { throw "Missing packaged runtime file: Lib/$relative" }
            $sourceHash = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
            $stream = $entry.Open()
            $sha = [Security.Cryptography.SHA256]::Create()
            try {
                $packagedHash = [Convert]::ToHexString($sha.ComputeHash($stream))
            } finally {
                $sha.Dispose()
                $stream.Dispose()
            }
            if ($sourceHash -ne $packagedHash) { throw "Runtime hash mismatch: Lib/$relative" }
        }
    }
} finally {
    $zip.Dispose()
}

Write-Host "Verified unsigned $Architecture package: $($main[0].FullName)"
