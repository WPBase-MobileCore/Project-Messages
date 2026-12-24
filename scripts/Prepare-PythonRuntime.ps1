[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$tag = 'v0.1.0.1-20261101'
$appxName = 'PythonTerminal_0.1.0.1_ARM.appx'
$sumsName = 'Project-AlterGate-v0.1.0.1-20261101-SHA256SUMS.txt'
$base = "https://github.com/MoonlightLabCN/Project-AlterGate/releases/download/$tag"
$work = Join-Path $env:RUNNER_TEMP 'altgate'
$runtime = Join-Path $work 'runtime'

Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
[void][IO.Directory]::CreateDirectory($work)
$appx = Join-Path $work $appxName
$sums = Join-Path $work $sumsName
& curl.exe --fail --location --silent --show-error --retry 3 --retry-delay 2 --connect-timeout 20 --max-time 300 -o $appx "$base/$appxName"
if ($LASTEXITCODE -ne 0) { throw "Download failed: $appxName" }
& curl.exe --fail --location --silent --show-error --retry 3 --retry-delay 2 --connect-timeout 20 --max-time 300 -o $sums "$base/$sumsName"
if ($LASTEXITCODE -ne 0) { throw "Download failed: $sumsName" }

$match = Get-Content -LiteralPath $sums |
  Where-Object { $_ -match ([regex]::Escape($appxName) + '$') } |
  Select-Object -First 1
if (!$match) { throw "No SHA256 entry for $appxName" }
$expected = ($match.Trim() -split '\s+')[0].ToLowerInvariant()
$actual = (Get-FileHash -LiteralPath $appx -Algorithm SHA256).Hash.ToLowerInvariant()
if ($actual -ne $expected) { throw "SHA256 mismatch: expected $expected, got $actual" }

Add-Type -AssemblyName System.IO.Compression.FileSystem
[IO.Compression.ZipFile]::ExtractToDirectory($appx, $runtime)
if (!(Test-Path -LiteralPath (Join-Path $runtime 'Lib') -PathType Container)) {
  throw 'AlterGate runtime does not contain Lib/.'
}
"PYUWP_RUNTIME_DIR=$runtime" | Add-Content -LiteralPath $env:GITHUB_ENV -Encoding utf8
Write-Host "Verified AlterGate runtime: $runtime"
