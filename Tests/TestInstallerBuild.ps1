#requires -Version 5.1
[CmdletBinding()]
param()

# Confere a geração do instalador sem baixar nada nem chamar o WiX: versão lida do app, instalação por
# usuário em %LOCALAPPDATA%\Programs, UpgradeCode fixo com atualização por cima, ids estáveis e nenhum
# arquivo ou remoção que alcance os dados do usuário (%LOCALAPPDATA%\CRIVO DJ e settings.local.json).

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$app = Split-Path -Parent $PSScriptRoot
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('CRIVO-Installer-' + [guid]::NewGuid().ToString('N'))

function Assert-True { param([bool]$Condition, [string]$Message) if (-not $Condition) { throw "FALHOU: $Message" } }

try {
    Import-Module (Join-Path $app 'Installer\CrivoInstaller.psm1') -Force
    $constants = Get-CrivoInstallerConstants

    # Versão: a mesma de ODT.ps1, a do lançador e válida para o Windows Installer.
    $odt = [IO.File]::ReadAllText((Join-Path $app 'ODT.ps1'))
    $version = Get-CrivoAppVersion -Source $odt
    Assert-True ($version -match '^\d+\.\d+\.\d+$' -and (Test-CrivoMsiVersion -Version $version)) 'a versão do app deve servir para o .msi'
    Assert-True ([IO.File]::ReadAllText((Join-Path $app 'Tools\Launcher.cs')).Contains("AssemblyVersion(`"$version.0`")")) 'o lançador deve ter a mesma versão do app'
    Assert-True (-not (Test-CrivoMsiVersion -Version '0.9.70000') -and (Test-CrivoMsiVersion -Version '0.9.10')) 'versões fora do limite do Windows Installer são recusadas'
    $failed = $false; try { [void](Get-CrivoAppVersion -Source 'sem versão') } catch { $failed = $true }
    Assert-True $failed 'sem $script:AppVersion a build deve parar'

    # Pasta de pacote sintética, com um settings.local.json e um __pycache__ que nunca podem entrar.
    $stage = Join-Path $testRoot 'stage\CRIVO DJ'
    foreach ($file in @('CRIVO DJ.exe', 'ODT.ps1', 'Config\settings.json', 'Config\settings.local.json', 'Assets\CRIVO-DJ.ico', 'Tools\yt-dlp.exe', 'Tools\ODT-RekordboxDirect\_internal\base_library.zip', 'Tools\__pycache__\x.pyc', 'lib\Chromaprint\fpcalc.exe', 'docs\Guia & notas.md')) {
        $path = Join-Path $stage $file; [IO.Directory]::CreateDirectory((Split-Path -Parent $path)) | Out-Null; [IO.File]::WriteAllText($path, $file)
    }
    $first = New-CrivoInstallerWxs -StageRoot $stage -Version $version -OutFile (Join-Path $testRoot 'a.wxs')
    $second = New-CrivoInstallerWxs -StageRoot $stage -Version $version -OutFile (Join-Path $testRoot 'b.wxs')
    $text = [IO.File]::ReadAllText($first.Path)
    Assert-True ($text -ceq [IO.File]::ReadAllText($second.Path)) 'a geração deve ser reproduzível (mesmos ids e GUIDs)'
    [xml]$wxs = $text
    $ns = New-Object Xml.XmlNamespaceManager $wxs.NameTable; $ns.AddNamespace('w', 'http://wixtoolset.org/schemas/v4/wxs')
    $package = $wxs.SelectSingleNode('/w:Wix/w:Package', $ns)
    Assert-True ($package.Scope -eq 'perUser' -and $package.Version -eq $version -and $package.UpgradeCode -eq $constants.UpgradeCode) 'pacote por usuário, com a versão do app e o UpgradeCode fixo'
    $upgrade = $wxs.SelectSingleNode('//w:MajorUpgrade', $ns)
    Assert-True ($null -ne $upgrade -and $upgrade.DowngradeErrorMessage.Contains('mais nova')) 'a versão nova deve atualizar por cima e recusar rebaixar'
    $install = $wxs.SelectSingleNode("//w:StandardDirectory[@Id='LocalAppDataFolder']/w:Directory[@Name='Programs']/w:Directory[@Id='INSTALLFOLDER']", $ns)
    Assert-True ($null -ne $install -and $install.Name -eq 'CRIVO DJ') 'a instalação deve ficar em %LOCALAPPDATA%\Programs\CRIVO DJ'
    $localAppDirs = @($wxs.SelectNodes("//w:StandardDirectory[@Id='LocalAppDataFolder']/w:Directory", $ns))
    Assert-True ($localAppDirs.Count -eq 1 -and $localAppDirs[0].Name -eq 'Programs') 'nada pode ser instalado direto em %LOCALAPPDATA% (lá ficam os dados do usuário)'
    $sources = @($wxs.SelectNodes('//w:File', $ns) | ForEach-Object { $_.Source })
    Assert-True ($sources.Count -eq 8) "o pacote sintético deve ter 8 arquivos, teve $($sources.Count)"
    Assert-True (@($sources | Where-Object { $_ -like '*settings.local.json' -or $_ -like '*__pycache__*' }).Count -eq 0) 'settings.local.json e __pycache__ nunca entram no pacote'
    Assert-True (@($sources | Where-Object { $_ -like '*Guia & notas.md' }).Count -eq 1) 'nomes com caracteres especiais devem ser preservados'
    Assert-True ($text -notmatch 'RemoveFolderEx|RemoveFile ' -and $text -notmatch 'NeverOverwrite="no"') 'a desinstalação nunca remove arquivos fora dos que instalou'
    $removeFolders = @($wxs.SelectNodes('//w:RemoveFolder', $ns))
    $components = @($wxs.SelectNodes('//w:ComponentGroup/w:Component', $ns))
    Assert-True ($removeFolders.Count -eq ($components.Count + 1) -and @($removeFolders | Where-Object { $_.On -ne 'uninstall' -or ($_.HasAttribute('Directory') -and $_.Directory -ne 'CrivoUserPrograms') }).Count -eq 0) 'só as pastas do CRIVO (e Programs, se vazia) são removidas, e só se ficarem vazias'
    Assert-True (@($wxs.SelectNodes('//w:RegistryValue', $ns) | Where-Object { $_.GetAttribute('Root') -ne 'HKCU' -and $_.ParentNode.GetAttribute('Root') -ne 'HKCU' }).Count -eq 0) 'as chaves do instalador ficam no HKCU'
    $guids = @($wxs.SelectNodes('//w:Component', $ns) | ForEach-Object { $_.Guid })
    Assert-True ($guids.Count -eq (@($guids | Select-Object -Unique)).Count -and @($guids | Where-Object { $_ -notmatch '^\{[0-9A-F-]{36}\}$' }).Count -eq 0) 'os GUIDs dos componentes devem ser únicos e fixos'
    $shortcut = $wxs.SelectSingleNode('//w:Shortcut', $ns)
    Assert-True ($null -ne $shortcut -and $shortcut.Target -eq '[INSTALLFOLDER]CRIVO DJ.exe' -and $shortcut.ParentNode.Directory -eq 'ProgramMenuFolder') 'atalho do CRIVO DJ no Menu Iniciar'
    $failed = $false; try { [void](New-CrivoInstallerWxs -StageRoot $stage -Version '1.2' -OutFile (Join-Path $testRoot 'c.wxs')) } catch { $failed = $true }
    Assert-True $failed 'uma versão inválida deve parar a geração'

    # Local do .msi: fora do repositório por padrão e sempre pelo caminho real. O Windows Installer recusa
    # abrir um .msi por uma junção criada sem administrador (erro 1620 no duplo clique).
    $cache = Join-Path $testRoot 'cache'
    $defaultOutput = Get-CrivoDefaultOutputFolder -CacheRoot $cache
    Assert-True ($defaultOutput -eq (Join-Path $cache 'dist')) 'o .msi deve sair no cache da build'
    Assert-True (-not $defaultOutput.StartsWith($app, [StringComparison]::OrdinalIgnoreCase)) 'o .msi não pode sair dentro do repositório por padrão'
    $buildScript = [IO.File]::ReadAllText((Join-Path $app 'Installer\Build-Installer.ps1'))
    Assert-True ($buildScript.Contains('Get-CrivoDefaultOutputFolder -CacheRoot $CacheRoot') -and $buildScript.Contains('Resolve-CrivoRealPath -Path')) 'a build deve usar a pasta padrão e o caminho real'
    $real = Join-Path $testRoot 'real'
    [IO.Directory]::CreateDirectory((Join-Path $real 'dist')) | Out-Null
    $junction = Join-Path $testRoot 'atalho com espaço'
    New-Item -ItemType Junction -Path $junction -Target $real | Out-Null
    Assert-True ((Resolve-CrivoRealPath -Path (Join-Path $junction 'dist\CRIVO-DJ.msi')) -eq (Join-Path $real 'dist\CRIVO-DJ.msi')) 'um caminho por junção deve virar o caminho real'
    Assert-True ((Resolve-CrivoRealPath -Path (Join-Path $junction 'nova\pasta')) -eq (Join-Path $real 'nova\pasta')) 'uma pasta ainda inexistente atrás da junção também deve virar o caminho real'
    Assert-True ((Resolve-CrivoRealPath -Path $junction) -eq $real) 'a própria junção deve virar o caminho real'
    Assert-True ((Resolve-CrivoRealPath -Path (Join-Path $real 'dist')) -eq (Join-Path $real 'dist')) 'um caminho sem junção não muda'
    [IO.Directory]::Delete($junction)

    # O pacote e os binários nunca vão para o git.
    $ignore = [IO.File]::ReadAllText((Join-Path $app '.gitignore'))
    foreach ($pattern in @('*.msi', '*.wixpdb', 'dist/', 'Tools/yt-dlp.exe', 'Tools/ODT-RekordboxDirect/', 'lib/*.dll')) { Assert-True ($ignore.Contains($pattern)) "o .gitignore deve ignorar $pattern" }
    $required = @($constants.RequiredFiles)
    foreach ($binary in @('Tools\yt-dlp.exe', 'Tools\spotdl.exe', 'Tools\ffmpeg.exe', 'lib\TagLibSharp.dll', 'lib\Chromaprint\fpcalc.exe', 'Tools\ODT-RekordboxDirect\ODT-RekordboxDirect.exe')) { Assert-True ($required -contains $binary) "o pacote deve exigir $binary" }

    Write-Output "INSTALADOR OK: versão $version, por usuário, atualização por cima, ids estáveis, .msi fora do repositório pelo caminho real e dados do usuário fora do pacote"
} finally {
    # Remove a junção sozinha antes da pasta, para não apagar nada pelo link.
    $leftover = Join-Path $testRoot 'atalho com espaço'
    if (Test-Path -LiteralPath $leftover) { [IO.Directory]::Delete($leftover) }
    if (Test-Path -LiteralPath $testRoot) { Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue }
}
