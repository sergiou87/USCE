param([string]$SdkArchive)

$ErrorActionPreference = 'Stop'
$version = '1.0.4402.50'
$sha256 = 'CE932A5FC2E49A050839434EEC3D31F8FF0B7CB8E2FFCC79CB541B256F4B1F2B'
$work = Join-Path ([System.IO.Path]::GetTempPath()) ('usce-webview2-' + [guid]::NewGuid().ToString('N'))
$game = Join-Path $PSScriptRoot '../../game'
$output = Join-Path $game 'runtime/catalog-account'
New-Item $work -ItemType Directory | Out-Null
try {
    $archive = Join-Path $work 'sdk.zip'
    if ($SdkArchive) {
        Copy-Item -LiteralPath $SdkArchive -Destination $archive
    } else {
        $url = "https://api.nuget.org/v3-flatcontainer/microsoft.web.webview2/$version/microsoft.web.webview2.$version.nupkg"
        curl.exe --fail --location --retry 3 --max-time 120 --output $archive $url
        if ($LASTEXITCODE) { throw 'WebView2 SDK download failed' }
    }
    if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne $sha256) {
        throw 'WebView2 SDK checksum mismatch'
    }
    $sdk = Join-Path $work 'sdk'
    Expand-Archive -LiteralPath $archive -DestinationPath $sdk
    $core = Join-Path $sdk 'lib/net462/Microsoft.Web.WebView2.Core.dll'
    $forms = Join-Path $sdk 'lib/net462/Microsoft.Web.WebView2.WinForms.dll'
    $exe = Join-Path $work 'usce-catalog-account.exe'
    $compiler = Join-Path $env:WINDIR 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'
    $script = Join-Path $PSScriptRoot 'catalog_account_windows.js'
    $source = Join-Path $PSScriptRoot 'catalog_account_windows.cs'
    & $compiler /nologo /target:exe /platform:x64 /optimize+ "/out:$exe" `
        /reference:System.Web.Extensions.dll "/reference:$core" "/reference:$forms" `
        "/resource:$script,catalog_account.js" $source
    if ($LASTEXITCODE) { throw 'Catalog account helper compilation failed' }
    New-Item $output -ItemType Directory -Force | Out-Null
    Copy-Item -LiteralPath $exe,$core,$forms,(Join-Path $sdk 'runtimes/win-x64/native/WebView2Loader.dll'),`
        (Join-Path $sdk 'LICENSE.txt'),(Join-Path $sdk 'NOTICE.txt') -Destination $output -Force
} finally {
    Remove-Item -LiteralPath $work -Recurse -Force
}
