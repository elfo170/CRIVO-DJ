#requires -Version 5.1
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$app=Split-Path -Parent $PSScriptRoot
$fixture=Join-Path $PSScriptRoot 'Fixtures\CuePoint\backup-valido.json'
$testRoot=Join-Path ([IO.Path]::GetTempPath()) ('CRIVO-Curation-UI-'+[guid]::NewGuid().ToString('N'))

try{
    $env:ODT_DATA_ROOT=Join-Path $testRoot 'Dados'
    $hashBefore=(Get-FileHash -LiteralPath $fixture -Algorithm SHA256).Hash
    $windowsPowerShell=Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $output=@(& $windowsPowerShell -NoLogo -NoProfile -ExecutionPolicy Bypass -STA -File (Join-Path $app 'ODT.ps1') -ValidateOnly -ValidationCuePointBackup $fixture 2>&1)
    if($LASTEXITCODE -ne 0){throw ($output -join [Environment]::NewLine)}
    $text=$output -join "`n"
    if($text -notmatch 'CURATION FLOW OK: 5(\D|$)'){throw "O fluxo visual da aba Pesquisas não confirmou importação, abas, filtros, arquivadas, curadoria ilegível e esquecer: $text"}
    if($text -notmatch 'VALIDATION OK'){throw "A validação geral da janela não terminou: $text"}
    if((Get-FileHash -LiteralPath $fixture -Algorithm SHA256).Hash -ne $hashBefore){throw 'O backup usado na validação não pode mudar.'}
    # A validação importa numa pasta temporária própria e não deixa curadoria nos dados do CRIVO.
    if(Test-Path -LiteralPath (Join-Path $env:ODT_DATA_ROOT 'Curadoria\curadoria.json')){throw 'A validação deixou uma curadoria importada nos dados do CRIVO.'}
    Write-Output 'CURADORIA UI FLOW OK: estado vazio, importação, abas, categorias, busca, arquivadas, rodapé, curadoria ilegível e esquecer'
}finally{
    Remove-Item Env:ODT_DATA_ROOT -ErrorAction SilentlyContinue
    [GC]::Collect();[GC]::WaitForPendingFinalizers()
    if(Test-Path -LiteralPath $testRoot){Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue}
}
