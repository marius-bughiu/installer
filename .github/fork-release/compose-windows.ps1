[CmdletBinding()]
param([Parameter(Mandatory)][string]$Inputs,[Parameter(Mandatory)][string]$Stage)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$version = '8.0.134-forever.1160'
$runtime = '8.0.1160'
$root = (Get-Location).Path
$pins = Get-Content -Raw '.github/fork-release/windows-candidate.json' | ConvertFrom-Json -AsHashtable
if ($pins['apphost-x86'].source -ne $pins.runtime.source -or $pins['apphost-arm64'].source -ne $pins.runtime.source) {
    throw 'Windows runtime and each native apphost must come from the same source revision.'
}
if ($pins.aspnetMsi.source -ne $pins.aspnet.source) {
    throw 'The Windows ASP.NET Core framework and its native installers have different source revisions.'
}
foreach ($key in @('aspnet', 'aspnetMsi')) {
    $component = Join-Path $Inputs $key
    $manifest = Get-Content -Raw (Join-Path $component 'manifest.json') | ConvertFrom-Json -AsHashtable
    if ($manifest.source_commit -ne $pins[$key].source -or $manifest.product_version -ne $runtime -or $manifest.rid -ne 'win-x64') {
        throw "Unexpected $key source, version or architecture"
    }
    foreach ($entry in $manifest.files) {
        $product = Get-Item -LiteralPath (Join-Path $component $entry.name)
        if ($product.Length -ne $entry.bytes -or (Get-FileHash $product.FullName).Hash -ne $entry.sha256) { throw "Invalid $key receipt entry: $($entry.name)" }
    }
}
$local = (New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP 'installer-components')).FullName
$feed = (New-Item -ItemType Directory -Path (Join-Path $local 'feed')).FullName
foreach ($file in (Get-ChildItem -LiteralPath $Inputs -Recurse -File -Filter '*.nupkg')) {
    $destination = Join-Path $feed $file.Name
    if (Test-Path -LiteralPath $destination) {
        if ((Get-FileHash $destination).Hash -ne (Get-FileHash $file.FullName).Hash) { throw "Conflicting input packages named $($file.Name)" }
    } else { Copy-Item -LiteralPath $file.FullName -Destination $destination }
}
function Save-Input([string]$Component, [string]$Name, [string]$DestinationName = $Name) {
    $matches = @(Get-ChildItem -LiteralPath (Join-Path $Inputs $Component) -Recurse -File -Filter $Name)
    if ($matches.Count -ne 1) { throw "Expected one $Component/$Name, found $($matches.Count)." }
    Copy-Item -LiteralPath $matches[0].FullName -Destination (Join-Path $local $DestinationName)
}
Save-Input sdk "dotnet-toolset-internal-$version.zip"
Save-Input runtime "dotnet-runtime-$runtime-win-x64.zip"
foreach ($prefix in @('dotnet-runtime','dotnet-host','dotnet-hostfxr','dotnet-targeting-pack','dotnet-apphost-pack')) {
    Save-Input runtime "$prefix-$runtime-win-x64.msi"
}
foreach ($arch in @('x86','arm64')) { Save-Input "apphost-$arch" "dotnet-apphost-pack-$runtime-win-x64`_$arch.msi" }
Save-Input aspnet "aspnetcore-runtime-$runtime-win-x64.zip"
$companionName = "aspnetcore-ancm-$runtime-win-x64.zip"
Save-Input aspnet $companionName
# Arcade appends its servicing build stamp to both MSI transport filenames. The signed
# or unsigned MSI bytes and the embedded WiX payload stay exactly as produced upstream.
foreach ($prefix in @('aspnetcore-runtime', 'aspnetcore-targeting-pack')) {
    Save-Input aspnetMsi "$prefix-$runtime*-win-x64.msi" "$prefix-$runtime-win-x64.msi"
}
Save-Input aspnetMsi "aspnetcore-runtime-internal-$runtime-win-x64.wixlib"
foreach ($id in @('Microsoft.NETCore.App.Ref','Microsoft.NETCore.App.Host.win-x64','Microsoft.NETCore.App.Host.win-x86','Microsoft.NETCore.App.Host.win-arm64','Microsoft.AspNetCore.App.Ref')) {
    if (-not (Test-Path -LiteralPath (Join-Path $feed "$id.$runtime.nupkg"))) { throw "Missing source-built $id.$runtime.nupkg" }
}
$webTemplatePackage = Join-Path $feed "Microsoft.DotNet.Web.ProjectTemplates.8.0.$runtime.nupkg"
if (-not (Test-Path -LiteralPath $webTemplatePackage -PathType Leaf)) { throw "Missing $webTemplatePackage" }
$configPath = Join-Path $root 'NuGet.config'
$originalConfig = [IO.File]::ReadAllBytes($configPath)
[xml]$config = Get-Content -Raw -LiteralPath $configPath
$source = $config.CreateElement('add'); $source.SetAttribute('key', 'forever-clr-candidate'); $source.SetAttribute('value', $feed)
$config.configuration.packageSources.AppendChild($source) | Out-Null
# Keep independent workload manifests at the upstream baseline. Only the local, pinned
# host, runtimes, targeting packs and toolset are substituted in the native build.
$properties = @("/p:ForeverWindowsInputs=$local", "/p:Version=$version", '/p:DotNetUseShippingVersions=true', '/p:PreReleaseVersionLabel=forever', '/p:PreReleaseVersionIteration=1160',
    "/p:MicrosoftDotnetToolsetInternalPackageVersion=$version", "/p:MicrosoftNETCoreAppRuntimewinx64PackageVersion=$runtime",
    "/p:MicrosoftNETCoreAppHostwinx64PackageVersion=$runtime", "/p:MicrosoftNETCoreAppRefPackageVersion=$runtime",
    '/p:MicrosoftDotNetCliUtilsPackageVersion=8.0.134-servicing.26528.8', "/p:MicrosoftAspNetCoreAppRuntimewinx64PackageVersion=$runtime",
    "/p:MicrosoftAspNetCoreAppRefPackageVersion=$runtime", "/p:VSRedistCommonAspNetCoreSharedFrameworkx6480PackageVersion=$runtime",
    "/p:MicrosoftAspNetCoreAppRefInternalPackageVersion=$runtime", '/p:MonoWorkloadManifestVersion=8.0.34',
    '/p:AspNetCorePackageVersionFor80Templates=8.0.34',
    "/p:ForeverWebProjectTemplatesVersion=$runtime", '/p:DISABLE_CROSSGEN=1',
    '/p:SdkBrandName=Forever%20CLR%20.NET%20SDK%208.0.134-forever.1160')
if ($pins.ContainsKey('windowsdesktop')) {
    $manifestPath = Join-Path $Inputs 'windowsdesktop/manifest.json'
    $desktopManifest = Get-Content -Raw -LiteralPath $manifestPath | ConvertFrom-Json -AsHashtable
    if ($desktopManifest.source -ne $pins.windowsdesktop.source -or $desktopManifest.version -ne $runtime) {
        throw 'Unexpected Windows Desktop source or version.'
    }
    foreach ($entry in $desktopManifest.files) {
        $product = Get-Item -LiteralPath (Join-Path (Split-Path $manifestPath) $entry.file)
        if ($product.Length -ne $entry.bytes -or (Get-FileHash $product.FullName).Hash -ne $entry.sha256) {
            throw "Invalid Windows Desktop receipt entry: $($entry.file)"
        }
    }
    Save-Input windowsdesktop "windowsdesktop-runtime-$runtime-win-x64.zip"
    foreach ($prefix in @('windowsdesktop-runtime','windowsdesktop-targeting-pack')) {
        Save-Input windowsdesktop "$prefix-$runtime-win-x64.msi"
    }
    foreach ($id in @('Microsoft.WindowsDesktop.App.Ref','Microsoft.WindowsDesktop.App.Runtime.win-x64')) {
        if (-not (Test-Path -LiteralPath (Join-Path $feed "$id.$runtime.nupkg"))) { throw "Missing $id.$runtime.nupkg." }
    }
    $properties += @('/p:ForeverWindowsDesktop=true', "/p:MicrosoftWindowsDesktopAppRuntimewinx64PackageVersion=$runtime",
        "/p:MicrosoftWindowsDesktopAppRuntimePackageVersion=$runtime", "/p:MicrosoftWindowsDesktopAppRefPackageVersion=$runtime")
}
try {
    $config.Save($configPath)
    & .\build.cmd -configuration Release -architecture x64 -pack @properties
    if ($LASTEXITCODE) { throw "Windows native installer build failed with $LASTEXITCODE" }
} finally { [IO.File]::WriteAllBytes($configPath, $originalConfig) }
$output = New-Item -ItemType Directory -Path (Join-Path $Stage 'files') -Force
foreach ($ext in @('zip','exe')) {
    $name = "dotnet-sdk-$version-win-x64.$ext"
    Copy-Item -LiteralPath (Join-Path 'artifacts/packages/Release/Shipping' $name) -Destination $output.FullName
}

if ($pins.ContainsKey('windowsdesktop')) {
    # These are SDK-resolved runtime packs. Stage their producer nupkgs with the
    # original IDs for GitHub Packages, alongside the Windows distribution files.
    $packageStage = New-Item -ItemType Directory -Path (Join-Path $Stage 'packages')
    $windowsPacks = @(
        'Microsoft.NETCore.App.Host.win-x64',
        'Microsoft.NETCore.App.Runtime.win-x64',
        'Microsoft.NETCore.App.Crossgen2.win-x64',
        'Microsoft.AspNetCore.App.Runtime.win-x64',
        'Microsoft.WindowsDesktop.App.Ref',
        'Microsoft.WindowsDesktop.App.Runtime.win-x64'
    )
    foreach ($id in $windowsPacks) {
        $package = Join-Path $feed "$id.$runtime.nupkg"
        if (-not (Test-Path -LiteralPath $package -PathType Leaf)) { throw "Missing $id.$runtime.nupkg for self-contained Windows publish." }
        Copy-Item -LiteralPath $package -Destination $packageStage.FullName
    }
}

$companion = Join-Path $output.FullName $companionName
Copy-Item -LiteralPath (Join-Path $local $companionName) -Destination $companion
$companionZip = [IO.Compression.ZipFile]::Open($companion, [IO.Compression.ZipArchiveMode]::Update)
try {
    [IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
        $companionZip, (Join-Path $PSScriptRoot 'iis-hosting.md'), 'README.md'
    ) | Out-Null
} finally {
    $companionZip.Dispose()
}
