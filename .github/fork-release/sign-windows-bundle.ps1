[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('inspect', 'detach', 'reattach', 'stage', 'maintenance')][string]$Operation,
    [Parameter(Mandatory)][string]$Stage,
    [Parameter(Mandatory)][string]$SigningDirectory,
    [string]$ExpectedSigner
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function Get-BundleMetadata([string]$Path, [string]$SdkVersion) {
    $version = (Get-Item -LiteralPath $Path).VersionInfo
    if ($version.ProductName -cne "Forever CLR .NET SDK $SdkVersion (x64)" -or
        $version.CompanyName -cne 'Forever CLR' -or
        $version.LegalCopyright -cne 'Copyright (c) Microsoft Corporation. All rights reserved.' -or
        $version.ProductVersion -notmatch '^8\.[0-9]+\.[0-9]+\.[0-9]+$') {
        throw "Unexpected Forever CLR Burn product metadata in $Path."
    }
    return $version.ProductVersion
}

function Get-VerifiedSignature([string]$Path) {
    $signature = Get-AuthenticodeSignature -LiteralPath $Path
    if ($signature.Status -ne 'Valid' -or $signature.SignatureType -ne 'Authenticode' -or
        -not $signature.SignerCertificate -or -not $signature.TimeStamperCertificate -or
        $signature.SignerCertificate.Subject -cne $ExpectedSigner -or
        $signature.SignerCertificate.GetNameInfo('SimpleName', $false) -ine 'SignPath Foundation') {
        throw "Expected a valid, timestamped SignPath Foundation signature on $Path. Windows reported $($signature.Status)."
    }
    $sdk = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits/10/bin'
    $signTool = Get-ChildItem -LiteralPath $sdk -Directory | Where-Object {
        $_.Name -match '^10\.0\.[0-9]+\.[0-9]+$' -and (Test-Path -LiteralPath (Join-Path $_.FullName 'x64/signtool.exe'))
    } | Sort-Object { [version]$_.Name } -Descending | Select-Object -First 1
    if (-not $signTool) { throw 'Windows SDK SignTool was not found.' }
    & (Join-Path $signTool.FullName 'x64/signtool.exe') verify /pa /all /tw /v $Path | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "SignTool did not verify every signature and timestamp on $Path." }
    return [ordered]@{
        status = $signature.Status.ToString()
        signer = $signature.SignerCertificate.Subject
        timestamp = $signature.TimeStamperCertificate.Subject
        sha256 = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
    }
}

$bundles = @(Get-ChildItem -LiteralPath (Join-Path $Stage 'files') -File -Filter 'dotnet-sdk-*-win-x64.exe')
if ($bundles.Count -ne 1 -or $bundles[0].Name -notmatch '^dotnet-sdk-(8\.0\.[0-9]+-forever\.([0-9]{4}))-win-x64\.exe$') {
    throw 'Expected exactly one Forever CLR Windows x64 SDK bundle.'
}
$sdkVersion = $Matches[1]
$trainSuffix = $Matches[2]
$bundle = $bundles[0].FullName
if ($Operation -ne 'inspect' -and $trainSuffix -eq '1160') {
    throw 'The 8.0.1160 installer is already published. Use a new release revision for signing.'
}
$version = Get-BundleMetadata $bundle $sdkVersion
if ($Operation -eq 'inspect') {
    Write-Host "Verified Forever CLR .NET SDK $sdkVersion (x64) PE name, publisher and copyright for native product version $version."
    return
}
$insignia = Join-Path $SigningDirectory 'wix/insignia.exe'
$signedEngine = Join-Path $SigningDirectory 'engine-signed/engine.exe'
$signedBundle = Join-Path $SigningDirectory 'bundle-signed/installer.exe'
$evidence = Join-Path $Stage 'evidence/installer-signing.json'

if ($Operation -ne 'detach' -and [string]::IsNullOrWhiteSpace($ExpectedSigner)) {
    throw 'Configure the exact Windows certificate subject for the SignPath Foundation signing profile.'
}

switch ($Operation) {
    'detach' {
        # Pin the complete portable distribution so the signer only runs reviewed WiX tools.
        New-Item -ItemType Directory -Path $SigningDirectory | Out-Null
        $wixArchive = Join-Path $SigningDirectory 'wix314-binaries.zip'
        Invoke-WebRequest 'https://github.com/wixtoolset/wix3/releases/download/wix3141rtm/wix314-binaries.zip' -OutFile $wixArchive
        if ((Get-FileHash -LiteralPath $wixArchive -Algorithm SHA256).Hash -ine '6ac824e1642d6f7277d0ed7ea09411a508f6116ba6fae0aa5f2c7daa2ff43d31') {
            throw 'The WiX v3.14.1 binaries archive did not match its pinned SHA-256.'
        }
        Expand-Archive -LiteralPath $wixArchive -DestinationPath (Split-Path -Parent $insignia)
        $engineDirectory = New-Item -ItemType Directory -Path (Join-Path $SigningDirectory 'engine-input')
        $engine = Join-Path $engineDirectory.FullName 'engine.exe'
        & $insignia -nologo -ib $bundle -o $engine
        if ($LASTEXITCODE -ne 0 -or (Get-BundleMetadata $engine $sdkVersion) -cne $version) {
            throw 'WiX could not detach the matching Forever CLR Burn engine.'
        }
        "version=$version", "sdk-version=$sdkVersion" >> $env:GITHUB_OUTPUT
    }
    'reattach' {
        if ((Get-BundleMetadata $signedEngine $sdkVersion) -cne $version) { throw 'Signed engine PE version changed.' }
        $null = Get-VerifiedSignature $signedEngine
        $bundleDirectory = New-Item -ItemType Directory -Path (Join-Path $SigningDirectory 'bundle-input')
        $reattached = Join-Path $bundleDirectory.FullName 'installer.exe'
        & $insignia -nologo -ab $signedEngine $bundle -o $reattached
        if ($LASTEXITCODE -ne 0 -or (Get-BundleMetadata $reattached $sdkVersion) -cne $version) {
            throw 'WiX could not reattach the signed Forever CLR Burn engine.'
        }
    }
    'stage' {
        if ((Get-BundleMetadata $signedBundle $sdkVersion) -cne $version) { throw 'Signed bundle PE version changed.' }
        $signature = Get-VerifiedSignature $signedBundle
        $signature['engine'] = Get-VerifiedSignature $signedEngine
        $source = git rev-parse HEAD
        if ($LASTEXITCODE -ne 0 -or $source -cne $env:GITHUB_SHA) { throw 'Wrong installer source checkout.' }
        Copy-Item -LiteralPath $signedBundle -Destination $bundle
        New-Item -ItemType Directory -Path (Split-Path -Parent $evidence) | Out-Null
        [ordered]@{source=$source; authenticode=$signature} | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $evidence
    }
    'maintenance' {
        $record = Get-Content -LiteralPath $evidence -Raw | ConvertFrom-Json -AsHashtable
        $receiptPath = Join-Path $env:RUNNER_TEMP 'installer-receipt.json'
        $receipt = Get-Content -LiteralPath $receiptPath -Raw | ConvertFrom-Json -AsHashtable
        $registration = '{' + ([Guid]$receipt.bundleId).ToString() + '}'
        $uninstallKeys = @(
            "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\$registration"
            "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\$registration"
        )
        $keys = @($uninstallKeys | Where-Object { Test-Path -LiteralPath $_ })
        if ($keys.Count -ne 1) { throw 'Expected one native Burn registration for the freshly installed SDK.' }
        $engine = Get-ItemPropertyValue -LiteralPath $keys[0] -Name BundleCachePath
        # Burn restores its engine's certificate table before caching the executable.
        $cached = Get-VerifiedSignature $engine
        if ($cached.sha256 -cne $record.authenticode.engine.sha256) {
            throw 'Windows did not cache the exact signed Burn engine returned by SignPath.'
        }
        foreach ($action in @('repair', 'uninstall')) {
            $log = Join-Path $env:RUNNER_TEMP "forever-sdk-$action.log"
            $process = Start-Process -FilePath $engine -ArgumentList @("/$action", '/quiet', '/norestart', '/log', ('"{0}"' -f $log)) -Wait -PassThru
            if ($process.ExitCode -notin @(0, 3010)) {
                if (Test-Path -LiteralPath $log) { Get-Content -LiteralPath $log -Tail 100 }
                throw "Signed cached Burn engine $action exited with $($process.ExitCode)."
            }
        }
        if (Test-Path -LiteralPath $keys[0]) { throw 'The SDK bundle was still registered after uninstall.' }
        $receipt.checks['cachedEngine'] = @{sha256=$cached.sha256; repair=$true; uninstall=$true}
        $receipt | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $receiptPath
    }
}
