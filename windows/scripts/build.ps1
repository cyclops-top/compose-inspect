[CmdletBinding()]
param([switch]$Unsigned)
$ErrorActionPreference = 'Stop'
$project = (Resolve-Path "$PSScriptRoot/../CompScope.csproj").Path
$root = Split-Path $project
$version = ([xml](Get-Content "$root/Package.appxmanifest" -Raw)).Package.Identity.Version
$work = Join-Path ([IO.Path]::GetTempPath()) ("CompScope-" + [Guid]::NewGuid())
$dist = Join-Path $root 'dist'
if (!$Unsigned -and !$env:COMPSCOPE_CERT_THUMBPRINT) { throw 'Set COMPSCOPE_CERT_THUMBPRINT to the Windows code-signing certificate thumbprint.' }
function Invoke-Checked($tool, [string[]]$arguments) {
    & $tool @arguments
    if ($LASTEXITCODE -ne 0) { throw "$tool failed ($LASTEXITCODE)" }
}
try {
    $packages = New-Item -Type Directory "$work/packages" -Force
    Invoke-Checked 'dotnet' @('restore',$project,'-p:Platform=x64')
    $values = & dotnet msbuild $project '-p:Platform=x64' '-getProperty:MsixTaskAssemblyLocation,MakeAppxExeFullPath'
    if ($LASTEXITCODE -ne 0) { throw 'Could not resolve the Windows SDK packaging tools.' }
    $sdk = ($values -join [Environment]::NewLine | ConvertFrom-Json).Properties
    $bin = Split-Path $sdk.MakeAppxExeFullPath
    # The .NET 8 MSIX tasks also load this desktop runtime assembly during manifest generation.
    $runtimes = & dotnet --list-runtimes
    $desktop = $runtimes | Where-Object { $_ -match '^Microsoft\.WindowsDesktop\.App 8\.' } | Select-Object -Last 1
    if ($desktop -notmatch '^Microsoft\.WindowsDesktop\.App (\S+) \[(.+)\]$') { throw 'The Windows .NET 8 Desktop Runtime is required.' }
    $permissions = Join-Path $Matches[2] "$($Matches[1])/System.Security.Permissions.dll"
    $tasks = Join-Path $work 'tasks'
    Copy-Item $sdk.MsixTaskAssemblyLocation $tasks -Recurse
    Copy-Item $permissions $tasks -Force
    foreach ($arch in 'x64','ARM64') {
        $output = "$work/$arch/"
        Invoke-Checked 'dotnet' @('build',$project,'-p:Configuration=Release',"-p:MsixTaskAssemblyLocation=$tasks/","-p:Platform=$arch",
            '-p:GenerateAppxPackageOnBuild=true','-p:AppxBundle=Never','-p:AppxPackageSigningEnabled=false',
            '-p:UapAppxPackageBuildMode=SideloadOnly',"-p:AppxPackageDir=$output")
        $msix = @(Get-ChildItem $output -Recurse -File | Where-Object {
            $_.Extension -in '.msix','.appx' -and $_.DirectoryName -notmatch '[\\/]Dependencies([\\/]|$)'
        })
        if ($msix.Count -ne 1) { throw "Expected one $arch application package, found $($msix.Count)." }
        Copy-Item $msix[0].FullName $packages.FullName
    }
    $bundle = "$work/CompScope-Windows.msixbundle"
    Invoke-Checked "$bin/makeappx.exe" @('bundle','/d',$packages.FullName,'/p',$bundle,'/bv',$version)
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [IO.Compression.ZipFile]::OpenRead($bundle)
    try {
        $stream = $archive.GetEntry('AppxMetadata/AppxBundleManifest.xml').Open()
        $xml = New-Object System.Xml.XmlDocument
        try { $xml.Load($stream) } finally { $stream.Dispose() }
        $architectures = @($xml.Bundle.Packages.Package | Where-Object Type -eq 'application' | ForEach-Object Architecture | Sort-Object)
        if (($architectures -join ',') -ne 'arm64,x64') { throw "Unexpected bundle architectures: $architectures" }
    } finally { $archive.Dispose() }
    $filename = 'CompScope-Windows.unsigned.msixbundle'
    if (!$Unsigned) {
        Invoke-Checked "$bin/signtool.exe" @('sign','/fd','SHA256','/sha1',$env:COMPSCOPE_CERT_THUMBPRINT,$bundle)
        Invoke-Checked "$bin/signtool.exe" @('verify','/pa',$bundle)
        $filename = 'CompScope-Windows.msixbundle'
    }
    New-Item -Type Directory $dist -Force | Out-Null
    Move-Item $bundle (Join-Path $dist $filename) -Force
} finally {
    if (Test-Path $work) { Remove-Item $work -Recurse -Force }
}
