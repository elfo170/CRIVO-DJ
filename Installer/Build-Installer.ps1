#requires -Version 5.1
<#
.SYNOPSIS
    A build do CRIVO DJ: monta o pacote e gera o instalador .msi.

.DESCRIPTION
    1. Lê a versão do app em ODT.ps1 ($script:AppVersion) no commit escolhido.
    2. Baixa (uma vez) e confere por SHA-256 o pacote para Windows da release v0.9.9, de onde vêm
       os programas que não ficam no git: yt-dlp, spotDL, FFmpeg, TagLibSharp, fpcalc,
       ODT-RekordboxDirect e a recuperação USB.
    3. Monta a pasta do pacote: esses binários e, por cima, os arquivos do app no commit (git archive).
    4. Baixa (uma vez) e confere por SHA-512 o WiX Toolset 5.0.2 (NuGet "wix", licença MS-RL).
    5. Gera o .wxs, compila o .msi e confere o resultado (versão, instalação por usuário, binários,
       nada que alcance os dados do usuário).

    O cache (release, WiX, pasta do pacote) fica em %LOCALAPPDATA%\CRIVO-DJ-Build, fora do git.
    O .msi sai em %LOCALAPPDATA%\CRIVO-DJ-Build\dist\CRIVO-DJ-<versão>.msi, fora do repositório, de
    pastas sincronizadas na nuvem e de junções. O caminho mostrado no fim é sempre o caminho real.
    Não precisa de administrador; precisa do git e do runtime do .NET 6.0 ou mais novo.
    Só entra no pacote o que está commitado em -Ref.

.PARAMETER Ref
    Commit, branch ou tag do app a empacotar. Padrão: HEAD.

.PARAMETER OutputFolder
    Pasta do .msi. Padrão: %LOCALAPPDATA%\CRIVO-DJ-Build\dist. Se o caminho passar por uma junção ou
    link, o .msi vai para o caminho real, que é o que o Windows Installer aceita abrir.

.PARAMETER Version
    Só para testar a atualização por cima: força outra versão no .msi. Na build normal fica vazio e
    a versão é a do app.
#>
[CmdletBinding()]
param(
    [string]$Ref = 'HEAD',
    [string]$OutputFolder = '',
    [string]$CacheRoot = (Join-Path $env:LOCALAPPDATA 'CRIVO-DJ-Build'),
    [string]$Version = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $PSScriptRoot 'CrivoInstaller.psm1') -Force
if (-not $OutputFolder) { $OutputFolder = Get-CrivoDefaultOutputFolder -CacheRoot $CacheRoot }
$requestedOutput = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputFolder)
$OutputFolder = Resolve-CrivoRealPath -Path $requestedOutput
if ($OutputFolder -ne [IO.Path]::GetFullPath($requestedOutput)) {
    Write-Warning "A pasta de saída passa por uma junção ou link. O .msi vai para o caminho real: $OutputFolder. O Windows Installer não abre um .msi por junção criada sem administrador (erro 1620)."
}

$git = Get-Command git -ErrorAction SilentlyContinue
if (-not $git) { throw 'O git é necessário para montar o pacote a partir do commit.' }
$commit = (& git -C $repo rev-parse --verify "$Ref^{commit}").Trim()
if ($LASTEXITCODE -ne 0) { throw "Commit não encontrado: $Ref" }
$pending = @(& git -C $repo status --porcelain --untracked-files=no)
if ($pending.Count) { Write-Warning 'Há alterações não commitadas; elas não entram no pacote.' }

$appSource = (& git -C $repo show "${commit}:ODT.ps1") -join "`n"
$appVersion = Get-CrivoAppVersion -Source $appSource
if (-not $Version) { $Version = $appVersion } elseif ($Version -ne $appVersion) { Write-Warning "Versão $Version forçada só para teste de atualização (a do app é $appVersion)." }
if (-not (Test-CrivoMsiVersion -Version $Version)) { throw "Versão inválida para o instalador: $Version" }

Write-Output "CRIVO DJ $Version • commit $($commit.Substring(0, 7))"
Write-Output '1/4 Conferindo o pacote da release v0.9.9 (binários)...'
$release = Get-CrivoReleaseArchive -CacheRoot (Join-Path $CacheRoot 'cache')
Write-Output '2/4 Montando a pasta do pacote...'
$stage = New-CrivoInstallerStage -RepoRoot $repo -Ref $commit -ReleaseArchive $release -StageRoot (Join-Path $CacheRoot 'stage\CRIVO DJ')
Write-Output "    $($stage.AppFiles) arquivo(s) do app e $($stage.ReleaseFiles) da release"
Write-Output '3/4 Gerando o .msi com o WiX Toolset 5.0.2...'
$wix = Get-CrivoWixTool -ToolsRoot (Join-Path $CacheRoot 'tools')
$wxs = New-CrivoInstallerWxs -StageRoot $stage.StageRoot -Version $Version -OutFile (Join-Path $CacheRoot 'obj\CRIVO-DJ.wxs')
$msi = Join-Path $OutputFolder "CRIVO-DJ-$Version.msi"
[void](Invoke-CrivoWixBuild -Wix $wix -WxsPath $wxs.Path -MsiPath $msi -IntermediateFolder (Join-Path $CacheRoot 'obj\wix'))
Write-Output '4/4 Conferindo o .msi...'
$check = Test-CrivoMsi -MsiPath $msi -Version $Version
$hash = Get-CrivoFileHash -Path $msi
Write-Output "    $($check.Files) arquivo(s), $($wxs.Directories) pasta(s), instalação por usuário em %LOCALAPPDATA%\Programs\CRIVO DJ"
Write-Output "INSTALADOR PRONTO: $([IO.Path]::GetFullPath($msi))"
Write-Output "SHA-256: $hash"
