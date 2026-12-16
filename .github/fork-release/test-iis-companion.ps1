[CmdletBinding()]
param([Parameter(Mandatory)][string]$Inputs, [Parameter(Mandatory)][string]$Stage)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$version = '8.0.1160'
$archiveName = "aspnetcore-ancm-$version-win-x64.zip"
$archive = Join-Path $Stage "files/$archiveName"
$originals = @(Get-ChildItem -LiteralPath (Join-Path $Inputs 'aspnet') -Recurse -File -Filter $archiveName)
if ($originals.Count -ne 1) { throw 'Expected the reviewed ASP.NET Core IIS archive.' }
$originalZip = [IO.Compression.ZipFile]::OpenRead($originals[0].FullName)
$releaseZip = [IO.Compression.ZipFile]::OpenRead($archive)
try {
    foreach ($entry in $originalZip.Entries) {
        $released = $releaseZip.GetEntry($entry.FullName)
        if (-not $released -or $released.Length -ne $entry.Length) {
            throw "Release companion entry differs from its pinned input: $($entry.FullName)"
        }
        $original = $entry.Open()
        $copy = $released.Open()
        try {
            if ((Get-FileHash -InputStream $original).Hash -ne (Get-FileHash -InputStream $copy).Hash) {
                throw "Release companion entry hash differs from its pinned input: $($entry.FullName)"
            }
        } finally { $original.Dispose(); $copy.Dispose() }
    }
} finally { $originalZip.Dispose(); $releaseZip.Dispose() }

# Install the IIS role and use Microsoft's module installer to register the standard configuration schema.
$feature = Install-WindowsFeature Web-Server
if (-not $feature.Success -or $feature.RestartNeeded.ToString() -eq 'Yes') { throw 'IIS role installation failed.' }
$bootstrap = Join-Path $env:RUNNER_TEMP 'iis-schema-hosting.exe'
Invoke-WebRequest -Uri 'https://builds.dotnet.microsoft.com/dotnet/aspnetcore/Runtime/8.0.34/dotnet-hosting-8.0.34-win.exe' -OutFile $bootstrap
$expected = '01da542f27ba9ef8ccceac508704968362926060fb6e535738888653663a361841d684e2bfe0d10d6b00d300a90d0546b97abad59288fd326427378a696e103b'
if ((Get-FileHash -LiteralPath $bootstrap -Algorithm SHA512).Hash -ne $expected) {
    throw 'The Microsoft IIS schema bootstrap checksum did not match the published release metadata.'
}
$process = Start-Process -FilePath $bootstrap -ArgumentList @('/install', '/quiet', '/norestart', 'OPT_NO_RUNTIME=1', 'OPT_NO_SHAREDFX=1', 'OPT_NO_X86=1') -Wait -PassThru
if ($process.ExitCode -notin @(0, 3010)) { throw "IIS schema bootstrap failed: $($process.ExitCode)" }
Start-Service W3SVC

$site = 'ForeverClrIisCandidate'
$moduleName = 'ForeverAspNetCoreModuleV2'
$moduleRoot = Join-Path $env:ProgramFiles "Forever CLR/IIS/$version"
$source = Join-Path $env:SystemDrive 'inetpub/forever-iis-source'
$appRoot = Join-Path $env:SystemDrive 'inetpub/forever-iis-candidate'
$appcmd = Join-Path $env:SystemRoot 'System32/inetsrv/appcmd.exe'
$dotnet = Join-Path $env:ProgramFiles 'dotnet/dotnet.exe'

function Invoke-AppCmd([string[]]$Arguments) {
    $result = & $appcmd @Arguments
    if ($LASTEXITCODE) { $result | Write-Host; throw "appcmd $($Arguments -join ' ') failed." }
    return $result
}
function Invoke-Build([string[]]$Arguments) {
    & $dotnet @Arguments
    if ($LASTEXITCODE) { throw "dotnet $($Arguments -join ' ') failed." }
}

[IO.Compression.ZipFile]::ExtractToDirectory($archive, $moduleRoot)
$handlerDirectory = (New-Item -ItemType Directory -Path (Join-Path $moduleRoot $version)).FullName
$handler = Join-Path $handlerDirectory 'aspnetcorev2_outofprocess.dll'
Move-Item -LiteralPath (Join-Path $moduleRoot 'aspnetcorev2_outofprocess.dll') -Destination $handler
$shim = Join-Path $moduleRoot 'aspnetcorev2.dll'

New-Item -ItemType Directory -Path $source | Out-Null
Push-Location $source
try {
    '{"sdk":{"version":"8.0.134-forever.1160","rollForward":"disable","allowPrerelease":true}}' | Set-Content global.json
    '<configuration><packageSources><clear/></packageSources></configuration>' | Set-Content NuGet.Config
    @"
<Project Sdk="Microsoft.NET.Sdk.Web">
  <PropertyGroup>
    <TargetFramework>net8.0</TargetFramework>
    <RuntimeFrameworkVersion>$version</RuntimeFrameworkVersion>
    <RollForward>Disable</RollForward>
  </PropertyGroup>
</Project>
"@ | Set-Content Candidate.csproj
    @'
using Microsoft.AspNetCore.Builder;

var app = WebApplication.Create(args);
app.MapGet("/", () => "Forever CLR " + System.Environment.Version);
app.Run();
'@ | Set-Content Program.cs
    Invoke-Build @('restore', '--configfile', 'NuGet.Config')
    Invoke-Build @('publish', '--no-restore', '-c', 'Release', '-o', $appRoot)
} finally { Pop-Location }

$encodedDotnet = [Security.SecurityElement]::Escape($dotnet)
@"
<configuration>
  <system.webServer>
    <handlers>
      <add name="aspNetCore" path="*" verb="*" modules="$moduleName" resourceType="Unspecified" />
    </handlers>
    <aspNetCore processPath="$encodedDotnet" arguments=".\\Candidate.dll" hostingModel="outofprocess" />
  </system.webServer>
</configuration>
"@ | Set-Content -LiteralPath (Join-Path $appRoot 'web.config')
& icacls.exe $appRoot '/grant' '*S-1-5-32-568:(OI)(CI)(RX)'
if ($LASTEXITCODE) { throw 'IIS workers require read access to the isolated test app.' }

$listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
$listener.Start()
try { $port = $listener.LocalEndpoint.Port } finally { $listener.Stop() }
Invoke-AppCmd @('install', 'module', "/name:$moduleName", "/image:$shim", '/add:false') | Out-Host
try {
    Invoke-AppCmd @('add', 'apppool', "/name:$site", '/enable32BitAppOnWin64:false', '/managedRuntimeVersion:') | Out-Host
    try {
        Invoke-AppCmd @('add', 'site', "/name:$site", "/bindings:http/127.0.0.1:$($port):", "/physicalPath:$appRoot") | Out-Host
        try {
            Invoke-AppCmd @('set', 'app', "$site/", "/applicationPool:$site") | Out-Host
            Invoke-AppCmd @('add', 'module', "/name:$moduleName", "/app.name:$site/") | Out-Host
            $response = Invoke-WebRequest -Uri "http://127.0.0.1:$port/" -TimeoutSec 60 -SkipHttpErrorCheck
            if ($response.StatusCode -ne 200 -or $response.Content -ne "Forever CLR $version") {
                Write-Host "IIS status $($response.StatusCode): $($response.Content)"
                Get-WinEvent -FilterHashtable @{LogName='Application'; ProviderName='IIS AspNetCore Module V2'} -MaxEvents 5 -ErrorAction SilentlyContinue |
                    Format-List TimeCreated, Id, Message | Out-Host
                throw 'The Windows IIS out-of-process candidate did not respond as expected.'
            }
            [xml]$workers = (Invoke-AppCmd @('list', 'wp', "/apppool.name:$site", '/xml') -join "`n")
            $worker = $workers.SelectSingleNode('/appcmd/WP')
            if (-not $worker) { throw 'IIS did not start the candidate worker process.' }
            $workerId = [int]$worker.GetAttribute('WP.NAME')
            $loaded = @(Get-Process -Id $workerId -Module | Where-Object ModuleName -eq 'aspnetcorev2_outofprocess.dll')
            if ($loaded.Count -ne 1 -or $loaded[0].FileName -ne $handler) { throw 'IIS did not load the reviewed out-of-process handler.' }
            $receipt = @{
                archive = $archiveName
                archiveSha256 = (Get-FileHash -LiteralPath $archive).Hash.ToLowerInvariant()
                moduleSha256 = (Get-FileHash -LiteralPath $handler).Hash.ToLowerInvariant()
                response = $response.Content
            }
            $receipt | ConvertTo-Json | Set-Content (Join-Path $env:RUNNER_TEMP 'iis-companion-receipt.json')
        } finally { Invoke-AppCmd @('delete', 'site', $site) | Out-Host }
    } finally { Invoke-AppCmd @('delete', 'apppool', $site) | Out-Host }
} finally { Invoke-AppCmd @('uninstall', 'module', $moduleName) | Out-Host }
