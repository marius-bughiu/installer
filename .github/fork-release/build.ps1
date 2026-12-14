$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT -or
    [Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString() -ne 'X64') {
    throw 'The SDK installer build requires a Windows x64 runner.'
}
$stage = $env:RELEASE_STAGE
if (-not $stage -or -not [IO.Path]::IsPathFullyQualified($stage) -or
    -not (Test-Path -LiteralPath $stage -PathType Container) -or
    @(Get-ChildItem -LiteralPath $stage -Force).Count -ne 0) {
    throw 'Expected an empty, absolute RELEASE_STAGE directory.'
}
$root = git rev-parse --show-toplevel
if ($LASTEXITCODE -ne 0) { throw 'Expected an installer checkout.' }
Set-Location -LiteralPath $root

# The repository pack target assembles the toolset, runtime and ASP.NET Core
# from its pinned component feeds. PowerShell 7 runs this wrapper; build.cmd
# invokes Windows PowerShell for the upstream WiX and MSBuild integration.
& .\build.cmd -configuration Release -architecture x64 -pack
if ($LASTEXITCODE -ne 0) { throw "Installer build failed ($LASTEXITCODE)." }

$shipping = Join-Path $root 'artifacts/packages/Release/Shipping'
$archives = @(Get-ChildItem -LiteralPath $shipping -File -Filter 'dotnet-sdk-8.0.*-win-x64.zip')
if ($archives.Count -ne 1) { throw "Expected one SDK archive, found $($archives.Count)." }
$archive = $archives[0]
$installer = [IO.Path]::ChangeExtension($archive.FullName, '.exe')
if (-not (Test-Path -LiteralPath $installer -PathType Leaf)) {
    throw "The matching native SDK installer is missing: $installer"
}

$scratch = (New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString()))).FullName
try {
    [IO.Compression.ZipFile]::ExtractToDirectory($archive.FullName, $scratch)
    Push-Location -LiteralPath $scratch
    try {
        $dotnet = Join-Path $scratch 'dotnet.exe'
        & $dotnet --info
        if ($LASTEXITCODE -ne 0) { throw 'The archived SDK host did not start.' }
        $version = & $dotnet --version
        if ($LASTEXITCODE -ne 0 -or $version -notmatch '^8\.0\.') { throw "Unexpected SDK version $version." }
        $runtimes = & $dotnet --list-runtimes
        if ($LASTEXITCODE -ne 0 -or
            -not ($runtimes -match '^Microsoft\.NETCore\.App 8\.0\.') -or
            -not ($runtimes -match '^Microsoft\.AspNetCore\.App 8\.0\.')) {
            throw 'The archive is missing a required .NET 8 shared framework.'
        }
    } finally { Pop-Location }
} finally {
    Remove-Item -LiteralPath $scratch -Recurse -Force
}

$files = New-Item -ItemType Directory -Path (Join-Path $stage 'files')
Copy-Item -LiteralPath $archive.FullName, $installer -Destination $files.FullName

$componentNotes = @(
    '### Windows x64 SDK bundle',
    '',
    "SDK in the extracted ZIP: $version.",
    'The installer assembles prebuilt dependency payloads. Runtime and ASP.NET Core fixes come from the component versions included in this archive.',
    '',
    'Shared frameworks in the extracted ZIP:'
)
foreach ($runtime in $runtimes) {
    $componentNotes += ('- ' + ($runtime -replace ' \[.*$', ''))
}
$componentNotes += @('', 'Declared component revisions in eng/Version.Details.xml:')
[xml]$manifest = Get-Content -LiteralPath 'eng/Version.Details.xml' -Raw
$selected = @('Microsoft.NET.Sdk', 'Microsoft.NETCore.App.Runtime.win-x64', 'Microsoft.AspNetCore.App.Runtime.win-x64', 'Microsoft.WindowsDesktop.App.Runtime.win-x64')
foreach ($pin in $manifest.Dependencies.ProductDependencies.Dependency) {
    if ($selected -contains $pin.Name) {
        $componentNotes += "- $($pin.Name) $($pin.Version) at $($pin.Sha)"
    }
}
$componentNotes | Write-Output
if ($env:GITHUB_STEP_SUMMARY) {
    $componentNotes | Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY -Encoding utf8
}
