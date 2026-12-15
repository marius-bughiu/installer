[CmdletBinding()]
param([Parameter(Mandatory)][string]$Inputs,[Parameter(Mandatory)][string]$Stage)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$version = '8.0.134-forever.116'
$runtime = '8.0.116'
$root = (Get-Location).Path
$local = (New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP 'installer-components')).FullName
$feed = (New-Item -ItemType Directory -Path (Join-Path $local 'feed')).FullName
foreach ($file in (Get-ChildItem -LiteralPath $Inputs -Recurse -File -Filter '*.nupkg')) {
    if (-not (Test-Path -LiteralPath (Join-Path $feed $file.Name))) { Copy-Item -LiteralPath $file.FullName -Destination $feed }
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
Save-Input aspnetMsi "aspnetcore-runtime-$runtime-win-x64.msi"
Save-Input aspnetMsi "aspnetcore-targeting-pack-$runtime-win-x64.msi"
Save-Input aspnetMsi "aspnetcore-runtime-internal-$runtime-win-x64.wixlib"
foreach ($id in @('Microsoft.NETCore.App.Ref','Microsoft.NETCore.App.Host.win-x64','Microsoft.NETCore.App.Host.win-x86','Microsoft.NETCore.App.Host.win-arm64','Microsoft.AspNetCore.App.Ref')) {
    if (-not (Test-Path -LiteralPath (Join-Path $feed "$id.$runtime.nupkg"))) { throw "Missing source-built $id.$runtime.nupkg" }
}
[xml]$config = Get-Content -Raw -LiteralPath 'NuGet.config'
$source = $config.CreateElement('add'); $source.SetAttribute('key', 'forever-clr-candidate'); $source.SetAttribute('value', $feed)
$config.configuration.packageSources.AppendChild($source) | Out-Null
$config.Save((Join-Path $root 'NuGet.config'))
# Keep independent workload manifests at the upstream baseline. Only the local, pinned
# host, runtimes, targeting packs and toolset are substituted in the native build.
$properties = @("/p:ForeverWindowsInputs=$local", "/p:Version=$version", '/p:PreReleaseVersionLabel=forever', '/p:PreReleaseVersionIteration=116',
    "/p:MicrosoftDotnetToolsetInternalPackageVersion=$version", "/p:MicrosoftNETCoreAppRuntimewinx64PackageVersion=$runtime",
    "/p:MicrosoftNETCoreAppHostwinx64PackageVersion=$runtime", "/p:MicrosoftNETCoreAppRefPackageVersion=$runtime",
    "/p:MicrosoftNETCoreDotNetHostResolverPackageVersion=$runtime", "/p:MicrosoftAspNetCoreAppRuntimewinx64PackageVersion=$runtime",
    "/p:MicrosoftAspNetCoreAppRefPackageVersion=$runtime", "/p:VSRedistCommonAspNetCoreSharedFrameworkx6480PackageVersion=$runtime",
    "/p:MicrosoftAspNetCoreAppRefInternalPackageVersion=$runtime", '/p:MonoWorkloadManifestVersion=8.0.34', '/p:DISABLE_CROSSGEN=1',
    '/p:SdkBrandName=Forever%20CLR%20.NET%20SDK%208.0.134-forever.116')
try {
    & .\build.cmd -configuration Release -architecture x64 -pack @properties
    if ($LASTEXITCODE) { throw "Windows native installer build failed with $LASTEXITCODE" }
} finally { git restore --worktree -- NuGet.config }
$output = New-Item -ItemType Directory -Path (Join-Path $Stage 'files') -Force
foreach ($ext in @('zip','exe')) {
    $name = "dotnet-sdk-$version-win-x64.$ext"
    Copy-Item -LiteralPath (Join-Path 'artifacts/packages/Release/Shipping' $name) -Destination $output.FullName
}
