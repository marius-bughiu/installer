[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Inputs,
    [Parameter(Mandatory)][string]$Stage,
    [switch]$RequireSigning,
    [switch]$CheckRegisteredDisplayName
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$version = '8.0.134-forever.1160'
$runtime = '8.0.1160'
$files = Join-Path $Stage 'files'
$reference = Join-Path $env:RUNNER_TEMP 'extracted-windows-sdk'
$checks = [ordered]@{}
$toolsRoot = (Get-Location).Path
$pins = Get-Content -Raw '.github/fork-release/windows-candidate.json' | ConvertFrom-Json -AsHashtable
function Get-SoleFile([string]$dir, [string]$name) {
    $matches = @(Get-ChildItem -LiteralPath $dir -Recurse -File -Filter $name)
    if ($matches.Count -ne 1) { throw "Expected one $name in $dir, found $($matches.Count)." }
    return $matches[0].FullName
}
function Invoke-Dotnet([string]$hostPath, [string[]]$Arguments) {
    $output = @(& $hostPath @Arguments)
    if ($LASTEXITCODE) { $output | Write-Host; throw "dotnet $($Arguments -join ' ') failed: $LASTEXITCODE" }
    return $output
}
function Get-PayloadHash([string]$archive, [string]$member) {
    $z = [IO.Compression.ZipFile]::OpenRead($archive)
    try {
        $entry = $z.GetEntry($member)
        if (-not $entry) { throw "Missing $member in $archive" }
        $stream = $entry.Open()
        try { return (Get-FileHash -InputStream $stream -Algorithm SHA256).Hash } finally { $stream.Dispose() }
    } finally { $z.Dispose() }
}
$toolReceipt = Get-Content -Raw -LiteralPath (Get-SoleFile (Join-Path $Inputs 'sdk') 'toolset-receipt.json') | ConvertFrom-Json -AsHashtable
if ($toolReceipt.sdkSource -ne $pins.sdk.source -or $toolReceipt.sdk -ne $version) { throw 'SDK source or version receipt mismatch.' }
$sdkVerification = Join-Path $toolsRoot 'candidate-helper/.github/fork-release/verify-sdk-payloads.py'
$trustFormatPath = Join-Path $Inputs 'sdk/sdk-trust-format.json'
$trustFormat = if (Test-Path -LiteralPath $trustFormatPath) {
    Get-Content -Raw -LiteralPath $trustFormatPath | ConvertFrom-Json -AsHashtable
} else { $null }
$expected = [ordered]@{}
$runtimeZip = Get-SoleFile (Join-Path $Inputs 'runtime') "dotnet-runtime-$runtime-win-x64.zip"
$aspnetZip = Get-SoleFile (Join-Path $Inputs 'aspnet') "aspnetcore-runtime-$runtime-win-x64.zip"
foreach ($dll in @('System.Private.CoreLib','System.Net.Security','System.Security.Cryptography','System.Net.Http','System.Net.Quic')) {
    $path = "shared/Microsoft.NETCore.App/$runtime/$dll.dll"; $expected[$path] = Get-PayloadHash $runtimeZip $path
}
foreach ($dll in @('Microsoft.AspNetCore.Server.Kestrel.Core','Microsoft.AspNetCore.Components.Server','Microsoft.AspNetCore.SignalR.Core','Microsoft.AspNetCore.Identity','Microsoft.AspNetCore.Mvc.Core','Microsoft.AspNetCore.Mvc.Formatters.Xml')) {
    $path = "shared/Microsoft.AspNetCore.App/$runtime/$dll.dll"; $expected[$path] = Get-PayloadHash $aspnetZip $path
}
$fxr = "host/fxr/$runtime/hostfxr.dll"; $expected[$fxr] = Get-PayloadHash $runtimeZip $fxr
foreach ($arch in @('x64','x86','arm64')) {
    $component = if ($arch -eq 'x64') { 'runtime' } else { "apphost-$arch" }
    $id = "Microsoft.NETCore.App.Host.win-$arch"
    $package = Get-SoleFile (Join-Path $Inputs $component) "$id.$runtime.nupkg"
    $asset = "runtimes/win-$arch/native/apphost.exe"
    $expected["packs/$id/$runtime/$asset"] = Get-PayloadHash $package $asset
}
foreach ($dll in $toolReceipt.assemblies.Keys) { $expected["sdk/$version/$dll"] = $toolReceipt.assemblies[$dll].sha256 }
$desktopVersion = '8.0.34'
if ($pins.ContainsKey('windowsdesktop')) {
    $desktopVersion = $runtime
    $desktopZip = Get-SoleFile (Join-Path $Inputs 'windowsdesktop') "windowsdesktop-runtime-$desktopVersion-win-x64.zip"
    $desktopRoot = "shared/Microsoft.WindowsDesktop.App/$desktopVersion"
    foreach ($member in @('System.Windows.Forms.dll', 'Microsoft.WindowsDesktop.App.deps.json', 'Microsoft.WindowsDesktop.App.runtimeconfig.json')) {
        $path = "$desktopRoot/$member"
        $expected[$path] = Get-PayloadHash $desktopZip $path
    }
}
$templates = "Microsoft.DotNet.Web.ProjectTemplates.8.0.$runtime.nupkg"
$templateHash = (Get-FileHash -LiteralPath (Get-SoleFile (Join-Path $Inputs 'webTemplates') $templates)).Hash
function Test-Layout([string]$layout, [string]$label) {
    $hostPath = Join-Path $layout 'dotnet.exe'
    foreach ($path in $expected.Keys) {
        if ((Get-FileHash -Algorithm SHA256 -LiteralPath (Join-Path $layout $path)).Hash -ne $expected[$path]) { throw "$label binary hash mismatch for $path" }
    }
    $bundledTemplates = Get-SoleFile (Join-Path $layout 'templates') $templates
    if ((Get-FileHash -LiteralPath $bundledTemplates).Hash -ne $templateHash) {
        throw "$label embedded web template package differs from the verified input"
    }
    $desktop = Join-Path $layout "shared/Microsoft.WindowsDesktop.App/$desktopVersion/Microsoft.WindowsDesktop.App.deps.json"
    if (-not (Test-Path -LiteralPath $desktop)) { throw "$label missing Windows Desktop $desktopVersion" }
    $sdkPath = Join-Path $layout "sdk/$version"
    # Visual Studio's insertion packages build separately from the redistributed SDK.
    if (@(Get-ChildItem -LiteralPath $sdkPath -Recurse -File -Filter 'hostfxr.dll').Count -ne 0) {
        throw "$label SDK contains an additional hostfxr binary outside the serviced host layout"
    }
    $stamps = @(Get-Content -LiteralPath (Join-Path $sdkPath '.toolsetversion'))
    if ($stamps[0] -ne $pins.sdk.source -or $stamps[1] -ne $version) { throw "$label SDK source/version mismatch" }
    foreach ($pack in @('Microsoft.NETCore.App.Ref','Microsoft.AspNetCore.App.Ref','Microsoft.NETCore.App.Host.win-x64')) {
        if (-not (Test-Path -LiteralPath (Join-Path $layout "packs/$pack/$runtime"))) { throw "$label missing $pack/$runtime" }
    }
    $project = New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP "forever-sdk-smoke-$label")
    Push-Location $project.FullName
    try {
        @{sdk=@{version=$version;rollForward='disable';allowPrerelease=$true}} | ConvertTo-Json | Set-Content global.json
        '<configuration><packageSources><clear/></packageSources></configuration>' | Set-Content NuGet.Config
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'ServicingChecks.cs') -Destination ServicingChecks.cs
        @"
<Project Sdk="Microsoft.NET.Sdk.Web"><PropertyGroup><TargetFramework>net8.0</TargetFramework><RuntimeFrameworkVersion>$runtime</RuntimeFrameworkVersion><ImplicitUsings>enable</ImplicitUsings><NuGetAudit>false</NuGetAudit></PropertyGroup></Project>
"@ | Set-Content Smoke.csproj
        @'
using System.Net;
using Microsoft.AspNetCore.Hosting.Server;
using Microsoft.AspNetCore.Hosting.Server.Features;
var builder = WebApplication.CreateBuilder(args);
builder.WebHost.ConfigureKestrel(k => k.Listen(IPAddress.Loopback, 0));
await using var app = builder.Build();
app.MapGet("/", () => "Forever CLR Windows SDK");
await app.StartAsync();
var features = app.Services.GetRequiredService<IServer>().Features;
using var client = new HttpClient();
var url = features.Get<IServerAddressesFeature>()!.Addresses.Single();
if (await client.GetStringAsync(url) != "Forever CLR Windows SDK") throw new Exception("Unexpected response");
if (Environment.Version.ToString() != "8.0.1160") throw new Exception($"Unexpected runtime {Environment.Version}");
ServicingChecks.Run(Environment.GetEnvironmentVariable("DOTNET_ROOT")!);
Console.WriteLine("Kestrel assembly: " + typeof(Microsoft.AspNetCore.Server.Kestrel.Core.KestrelServerOptions).Assembly.Location);
await app.StopAsync();
'@ | Set-Content Program.cs
        $env:DOTNET_ROOT = $layout
        $env:DOTNET_MULTILEVEL_LOOKUP = '0'
        $env:DOTNET_CLI_HOME = $project.FullName
        $env:NUGET_PACKAGES = Join-Path $project.FullName 'cache'
        $selected = @(Invoke-Dotnet $hostPath @('--version'))[-1]
        if ($selected -ne $version) { throw "$label selected $selected instead of $version" }
        Invoke-Dotnet $hostPath @('--list-runtimes') | Out-Host
        Invoke-Dotnet $hostPath @('restore','Smoke.csproj','--configfile','NuGet.Config') | Out-Host
        Invoke-Dotnet $hostPath @('format','whitespace','Smoke.csproj','--no-restore','--include','Program.cs') | Out-Host
        Invoke-Dotnet $hostPath @('build','Smoke.csproj','-c','Release','--no-restore') | Out-Host
        Invoke-Dotnet $hostPath @('run','--project','Smoke.csproj','-c','Release','--no-build','--no-restore') | Out-Host
        if ($pins.ContainsKey('windowsdesktop')) {
            New-Item -ItemType Directory -Path Desktop | Out-Null
            @"
<Project Sdk="Microsoft.NET.Sdk"><PropertyGroup><TargetFramework>net8.0-windows</TargetFramework><UseWindowsForms>true</UseWindowsForms><RuntimeFrameworkVersion>$runtime</RuntimeFrameworkVersion><OutputType>Exe</OutputType></PropertyGroup></Project>
"@ | Set-Content Desktop/SmokeDesktop.csproj
            @'
using System;
using System.IO;
using System.Windows.Forms;

DataObject store = new();
store.SetData(DataFormats.Text, true, "Forever CLR");
if (store.GetData(DataFormats.UnicodeText) is not string text || text != "Forever CLR")
    throw new InvalidOperationException("The serviced clipboard data store did not preserve text.");
string assembly = typeof(DataObject).Assembly.Location;
string expected = Path.GetFullPath(args[0]);
if (!string.Equals(assembly, expected, StringComparison.OrdinalIgnoreCase))
    throw new InvalidOperationException($"Unexpected WinForms assembly: {assembly}");
Console.WriteLine(assembly);
'@ | Set-Content Desktop/Program.cs
            Invoke-Dotnet $hostPath @('restore','Desktop/SmokeDesktop.csproj','--configfile','NuGet.Config') | Out-Host
            Invoke-Dotnet $hostPath @('run','--project','Desktop/SmokeDesktop.csproj','-c','Release','--no-restore','--',
                (Join-Path $layout "shared/Microsoft.WindowsDesktop.App/$desktopVersion/System.Windows.Forms.dll")) | Out-Host
        }
        foreach ($sample in @(@('webapp','SingleOrg'), @('mvc','SingleOrg'), @('webapi','SingleOrg'), @('webapp','None'))) {
            $template = $sample[0]
            $authentication = $sample[1]
            $destination = "$template-$authentication"
            $newArgs = @('new',$template,'--auth',$authentication,'--framework','net8.0','--language','C#','--no-restore','-o',$destination)
            if ($authentication -eq 'SingleOrg') { $newArgs += '--calls-graph' }
            Invoke-Dotnet $hostPath $newArgs | Out-Host
            $projectFile = Get-SoleFile $destination '*.csproj'
            [xml]$templateProject = Get-Content -Raw -LiteralPath $projectFile
            $expectedReferences = if ($authentication -eq 'SingleOrg') {
                $values = @{
                    'Microsoft.Identity.Web' = '3.16.0'
                    'Microsoft.Identity.Web.GraphServiceClient' = '3.16.0'
                    'Microsoft.Identity.Web.DownstreamApi' = '3.16.0'
                    'System.Security.Cryptography.Pkcs' = '9.0.21'
                }
                if ($template -ne 'webapi') { $values['Microsoft.Identity.Web.UI'] = '3.16.0' }
                $values
            } else { @{} }

            $references = @($templateProject.SelectNodes('//PackageReference') |
                Where-Object { $_.Include -like 'Microsoft.Identity.Web*' -or $_.Include -eq 'System.Security.Cryptography.Pkcs' })
            if ($references.Count -ne $expectedReferences.Count) { throw "$label $destination dependency set differs from the reviewed templates." }
            foreach ($reference in $references) {
                if ($expectedReferences[$reference.Include] -ne $reference.Version) {
                    throw "$label $destination has unexpected $($reference.Include) version $($reference.Version)."
                }
            }

            Invoke-Dotnet $hostPath @('restore',$projectFile,'--source','https://api.nuget.org/v3/index.json') | Out-Host
            $assetsPath = Join-Path (Split-Path $projectFile) 'obj/project.assets.json'
            $assets = Get-Content -Raw -LiteralPath $assetsPath | ConvertFrom-Json -AsHashtable
            foreach ($id in $expectedReferences.Keys) {
                if (-not $assets.targets['net8.0'].ContainsKey("$id/$($expectedReferences[$id])")) {
                    throw "$label $destination did not resolve $id $($expectedReferences[$id])."
                }
            }
        }
        if ($trustFormat) {
            python $sdkVerification $layout --expected-format-sha256 $trustFormat.formatter_sha256
            if ($LASTEXITCODE) { throw "$label SDK trust bundle or formatter verification failed." }
        }
        $checks[$label] = 'Pinned layouts, offline build, Kestrel, and installed web template restores passed.'
    } finally { Pop-Location }
}
$zip = Join-Path $files "dotnet-sdk-$version-win-x64.zip"
$zipFile = [IO.Compression.ZipFile]::OpenRead($zip)
try {
    $hostEntries = @($zipFile.Entries | Where-Object Name -eq 'hostfxr.dll')
    if ($hostEntries.Count -ne 1 -or $hostEntries[0].FullName -ne $fxr) { throw 'Unexpected hostfxr layout in the Windows SDK ZIP.' }
} finally { $zipFile.Dispose() }
[IO.Compression.ZipFile]::ExtractToDirectory($zip, $reference)
if ((Get-FileHash (Join-Path $reference 'dotnet.exe')).Hash -ne (Get-PayloadHash $runtimeZip 'dotnet.exe')) { throw 'Archived dotnet muxer differs from the runtime candidate.' }
foreach ($fx in @(@('Microsoft.NETCore.App', $pins.runtime.source), @('Microsoft.AspNetCore.App', $pins.aspnet.source))) {
    $metadata = @(Get-Content -LiteralPath (Join-Path $reference "shared/$($fx[0])/$runtime/.version"))
    if ($metadata.Count -lt 2 -or $metadata[0] -ne $fx[1] -or $metadata[1] -ne $runtime) {
        throw "$($fx[0]) archive source or version stamp mismatch."
    }
}
Test-Layout $reference 'zip'
$installed = Join-Path $env:ProgramFiles 'dotnet'
if (Test-Path -LiteralPath (Join-Path $installed "sdk/$version")) { throw 'The worker already has this SDK, before native installation.' }
$installer = Join-Path $files "dotnet-sdk-$version-win-x64.exe"
$signature = Get-AuthenticodeSignature -LiteralPath $installer
$signer = if ($signature.SignerCertificate) { $signature.SignerCertificate.Subject } else { $null }
Write-Host "Windows installer Authenticode status: $($signature.Status), signer: $signer"
$sourceCommit = git rev-parse HEAD
if ($LASTEXITCODE -ne 0) { throw 'Expected an installer source checkout.' }
$authenticode = @{status=$signature.Status.ToString(); signer=$signer}
if ($RequireSigning) {
    $evidence = Get-Content -LiteralPath (Join-Path $Stage 'evidence/installer-signing.json') -Raw | ConvertFrom-Json -AsHashtable
    if ($evidence.source -cne $sourceCommit -or $signature.Status -ne 'Valid' -or
        $evidence.authenticode.status -cne 'Valid' -or $signer -cne $evidence.authenticode.signer -or
        -not $signature.TimeStamperCertificate -or $signature.TimeStamperCertificate.Subject -cne $evidence.authenticode.timestamp -or
        (Get-FileHash -LiteralPath $installer -Algorithm SHA256).Hash -ine $evidence.authenticode.sha256) {
        throw 'The installer selected for testing does not match the verified signing evidence.'
    }
    $authenticode = $evidence.authenticode
}

$bundleId = python .github/fork-release/verify-burn.py $installer $version $runtime --registration-id
$nativeRegistration = [Guid]::Empty
if ($LASTEXITCODE -ne 0 -or -not [Guid]::TryParse($bundleId, [ref]$nativeRegistration)) { throw 'Native installer identity check failed.' }
Write-Host "Validated native Burn registration $bundleId for SDK $version with .NET and ASP.NET Core $runtime."
$process = Start-Process -FilePath $installer -ArgumentList @('/install','/quiet','/norestart','/log', "$env:RUNNER_TEMP\forever-sdk-install.log") -Wait -PassThru
if ($process.ExitCode -notin @(0,3010)) { Get-Content "$env:RUNNER_TEMP/forever-sdk-install.log" -Tail 100; throw "WiX Burn returned $($process.ExitCode)" }
if ($RequireSigning -or $CheckRegisteredDisplayName) {
    $registrationId = $nativeRegistration.ToString('B')
    $uninstallKeys = @(
        "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\$registrationId"
        "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\$registrationId"
    )
    $keys = @($uninstallKeys | Where-Object { Test-Path -LiteralPath $_ })
    if ($keys.Count -ne 1) { throw 'Expected one Apps and Features entry for the installed SDK bundle.' }
    $registered = Get-ItemProperty -LiteralPath $keys[0] -Name DisplayName, Publisher
    if ($registered.DisplayName -cne "Forever CLR .NET SDK $version (x64)" -or $registered.Publisher -cne 'Forever CLR') {
        throw "Unexpected SDK Apps and Features display name or publisher: $($registered.DisplayName) / $($registered.Publisher)"
    }
    Write-Host "Verified Apps and Features entry '$($registered.DisplayName)' by '$($registered.Publisher)'."
    $checks['bundleRegistration'] = @{displayName=$registered.DisplayName; publisher=$registered.Publisher}
}
Test-Layout $installed 'installer'
if ($pins.ContainsKey('windowsdesktop')) {
    $project = New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP 'forever-sdk-self-contained')
    $packSource = (Resolve-Path -LiteralPath (Join-Path $Stage 'packages')).Path
    $encodedSource = [Security.SecurityElement]::Escape($packSource)
    $hostPath = Join-Path $installed 'dotnet.exe'
    Push-Location $project.FullName
    try {
        @{sdk=@{version=$version;rollForward='disable';allowPrerelease=$true}} | ConvertTo-Json | Set-Content global.json
        "<configuration><packageSources><clear/><add key='forever-packs' value='$encodedSource'/></packageSources></configuration>" | Set-Content NuGet.Config
        @'
<Project Sdk="Microsoft.NET.Sdk.Web">
  <PropertyGroup>
    <TargetFramework>net8.0-windows</TargetFramework>
    <UseWindowsForms>true</UseWindowsForms>
    <ImplicitUsings>enable</ImplicitUsings>
    <NuGetAudit>false</NuGetAudit>
  </PropertyGroup>
</Project>
'@ | Set-Content SelfContained.csproj
        @'
using System.Windows.Forms;
using Microsoft.AspNetCore.Server.Kestrel.Core;

if (Environment.Version.ToString() != args[0])
    throw new InvalidOperationException($"Unexpected self-contained runtime {Environment.Version}");
DataObject store = new();
store.SetData(DataFormats.Text, true, "Forever CLR");
if (store.GetData(DataFormats.UnicodeText) is not string text || text != "Forever CLR")
    throw new InvalidOperationException("The self-contained WinForms app did not preserve text.");
foreach (Type product in new [] { typeof(object), typeof(KestrelServerOptions), typeof(DataObject) })
{
    string path = product.Assembly.Location;
    if (!Path.GetFullPath(path).StartsWith(AppContext.BaseDirectory, StringComparison.OrdinalIgnoreCase))
        throw new InvalidOperationException($"{path} was loaded outside the app directory.");
    Console.WriteLine(path);
}
'@ | Set-Content Program.cs
        $env:DOTNET_CLI_HOME = $project.FullName
        $env:NUGET_PACKAGES = Join-Path $project.FullName 'cache'
        Invoke-Dotnet $hostPath @('restore','SelfContained.csproj','-r','win-x64','-p:SelfContained=true','--configfile','NuGet.Config') | Out-Host
        $assets = Get-Content -Raw 'obj/project.assets.json' | ConvertFrom-Json -AsHashtable
        $downloads = @($assets['project']['frameworks'].Values | ForEach-Object { $_['downloadDependencies'] })
        Invoke-Dotnet $hostPath @('publish','SelfContained.csproj','-r','win-x64','--self-contained','true',
            '-c','Release','--no-restore','-o','published') | Out-Host

        $packAssemblies = @{
            'Microsoft.NETCore.App.Runtime.win-x64' = 'System.Private.CoreLib.dll'
            'Microsoft.AspNetCore.App.Runtime.win-x64' = 'Microsoft.AspNetCore.Server.Kestrel.Core.dll'
            'Microsoft.WindowsDesktop.App.Runtime.win-x64' = 'System.Windows.Forms.dll'
        }
        $packChecks = [ordered]@{}
        foreach ($id in ($packAssemblies.Keys | Sort-Object)) {
            $matching = @($downloads | Where-Object { $_.name -eq $id -and $_.version -eq "[$runtime, $runtime]" })
            if ($matching.Count -ne 1) { throw "Expected one $id $runtime download in the self-contained restore." }
            $name = $packAssemblies[$id]
            $source = Join-Path $packSource "$id.$runtime.nupkg"
            $embedded = Get-PayloadHash $source "runtimes/win-x64/lib/net8.0/$name"
            $published = (Get-FileHash -LiteralPath "published/$name").Hash
            if ($embedded -ne $published) { throw "Self-contained binary differs from $id for $name." }
            $packChecks[$id] = @{version=$runtime;packageSha256=(Get-FileHash -LiteralPath $source).Hash;assembly=$name;assemblySha256=$published}
        }
        & .\published\SelfContained.exe $runtime
        if ($LASTEXITCODE) { throw "The self-contained Windows app failed: $LASTEXITCODE." }
        $checks['selfContainedWinX64'] = @{offlineRestore=$true;executed=$true;runtimePacks=$packChecks}
    } finally { Pop-Location }
}
$receipt = [ordered]@{sdk=$version;runtime=$runtime;source=$sourceCommit;inputs=$pins;authenticode=$authenticode;bundleId=$bundleId;runtimeIdentifier='win-x64';apphostTargets=@('win-x64','win-x86','win-arm64');windowsDesktop=$desktopVersion;checkedBinaries=$expected;webProjectTemplateSha256=$templateHash;checks=$checks}
$receipt | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $env:RUNNER_TEMP 'installer-receipt.json')
