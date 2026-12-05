# Copyright Mondoo, Inc. 2025, 2026
# SPDX-License-Identifier: BUSL-1.1

param([Parameter(Mandatory)][string]$Version,
      [Parameter(Mandatory)][ValidateSet('x64','arm64')][string]$Arch,
      [Parameter(Mandatory)][string]$AppPath)
$ErrorActionPreference = 'Stop'
if ($Version -notmatch '^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(-(alpha|beta|rc)\.(0|[1-9]\d*))?$') { throw 'Invalid version' }
$productVersion = ($Version -split '-')[0]
$parts = @($productVersion.Split('.') | ForEach-Object { [int]$_ })
if ($parts[0] -gt 255 -or $parts[1] -gt 255 -or $parts[2] -gt 65535) { throw 'Version exceeds MSI limits' }
$app = (Resolve-Path $AppPath).Path
if (-not (Test-Path "$app/mondoo-desktop.exe") -or -not (Test-Path "$app/resources/app.asar")) { throw 'Expected a packaged Electron app' }
$binaries = @(Get-ChildItem $app -File -Recurse | Where-Object { $_.Extension -in '.exe','.dll','.node' })
foreach ($file in $binaries) {
  $signature = Get-AuthenticodeSignature $file.FullName
  if ($signature.Status -ne 'Valid') { throw "App must be signed before packaging: $($file.FullName)" }
}
$wix = 'C:/Program Files (x86)/WiX Toolset v3.14/bin'
if (-not (Test-Path "$wix/heat.exe")) { throw 'WiX 3.14 is required' }
$out = Join-Path (Get-Location) 'dist/desktop'
New-Item -ItemType Directory -Force $out | Out-Null
& "$wix/heat.exe" dir $app -nologo -ag -srd -sreg -sfrag -dr INSTALLFOLDER -cg AppFiles -var var.SourceDir -out "$out/Files.wxs"
if ($LASTEXITCODE -ne 0) { throw 'WiX heat failed' }
# Own the main executable explicitly so its advertised shortcut has a file keypath.
# Remove that one component (and its reference) from the otherwise automatic harvest.
[xml]$harvest = Get-Content "$out/Files.wxs" -Raw
$ns = [System.Xml.XmlNamespaceManager]::new($harvest.NameTable)
$ns.AddNamespace('w', 'http://schemas.microsoft.com/wix/2006/wi')
$mainFiles = @($harvest.SelectNodes('//w:File', $ns) | Where-Object { $_.GetAttribute('Source') -eq '$(var.SourceDir)\mondoo-desktop.exe' })
if ($mainFiles.Count -ne 1) { throw 'Expected one harvested main executable' }
$component = $mainFiles[0].ParentNode
$componentId = $component.GetAttribute('Id')
foreach ($reference in @($harvest.SelectNodes('//w:ComponentRef', $ns))) {
  if ($reference.GetAttribute('Id') -eq $componentId) { $reference.ParentNode.RemoveChild($reference) | Out-Null }
}
$component.ParentNode.RemoveChild($component) | Out-Null
$harvest.Save("$out/Files.wxs")
& "$wix/candle.exe" -nologo -arch $Arch "-dSourceDir=$app" "-dProductVersion=$productVersion" "-dArch=$Arch" -out "$out/" "$PSScriptRoot/Product.wxs" "$out/Files.wxs"
if ($LASTEXITCODE -ne 0) { throw 'WiX candle failed' }
& "$wix/light.exe" -nologo -out "$out/mondoo-desktop_${Version}_windows_${Arch}.msi" "$out/Product.wixobj" "$out/Files.wixobj"
if ($LASTEXITCODE -ne 0) { throw 'WiX light failed' }
