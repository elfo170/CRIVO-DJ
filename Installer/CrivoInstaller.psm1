Set-StrictMode -Version Latest

# Funções da build do instalador .msi do CRIVO DJ (WiX Toolset 5.0.2, licença MS-RL).
# O pacote junta os arquivos do app versionados no git com os programas que só são distribuídos
# na release v0.9.9 (yt-dlp, spotDL, FFmpeg, TagLibSharp, fpcalc, ODT-RekordboxDirect e a
# recuperação USB). Esses binários vêm do cache de build, fora do git, e nunca são commitados.
# A instalação é por usuário, em %LOCALAPPDATA%\Programs\CRIVO DJ, sem administrador. Os dados do
# usuário (%LOCALAPPDATA%\CRIVO DJ e Config\settings.local.json) nunca fazem parte do pacote, então
# instalar, atualizar e desinstalar não os apagam nem sobrescrevem.

$script:UpgradeCode = '{104C43AD-7489-439F-8709-A3C1479719AB}'
$script:Manufacturer = 'MANELZ0RD'
$script:ProductName = 'CRIVO DJ'
$script:RegistryKey = 'Software\CRIVO DJ Instalador'

$script:ReleaseUrl = 'https://github.com/manelz0rd2/CRIVO-DJ/releases/download/v0.9.9/CRIVO-DJ-v0.9.9-Windows.zip'
$script:ReleaseFile = 'CRIVO-DJ-v0.9.9-Windows.zip'
$script:ReleaseSha256 = '58A613BC96376ED44802910E5C912C94B6DC89B6D63DC75B3538C943C40C30BA'
$script:ReleaseFolder = 'CRIVO DJ/'

$script:WixUrl = 'https://api.nuget.org/v3-flatcontainer/wix/5.0.2/wix.5.0.2.nupkg'
$script:WixFile = 'wix.5.0.2.nupkg'
$script:WixSha512 = 'z+fu1deTcaV+TRCo4+6HrJ48Sdnj+yeQjjMStTI3GW7NxFEPaknYCdxrf0qEvgdXrjYdjLnkZKCsNSqTTOo2OA=='

# Arquivos do app que entram no pacote (o mesmo conjunto da pasta da release para Windows).
$script:AppEntries = @('ODT.ps1', 'ODT.exe', 'ODT.vbs', 'CRIVO DJ.exe', 'CRIVO DJ.vbs', 'CRIVO DJ - modo diagnóstico.cmd', 'ODT - modo diagnóstico.cmd',
    'README.md', 'CHANGELOG.md', 'SECURITY.md', 'THIRD-PARTY.md', 'Assets', 'Config', 'Modules', 'UI', 'docs', 'Tools')
# Binários que só existem na release (ignorados pelo git).
$script:ReleaseEntries = @('lib/', 'Tools/ffmpeg.exe', 'Tools/spotdl.exe', 'Tools/yt-dlp.exe', 'Tools/ODT-RekordboxDirect/', 'Tools/CRIVO-UsbRecovery/')
# O pacote não é aceito sem estes arquivos.
$script:RequiredFiles = @('CRIVO DJ.exe', 'ODT.ps1', 'Config\settings.json', 'Assets\CRIVO-DJ.ico', 'Tools\yt-dlp.exe', 'Tools\spotdl.exe', 'Tools\ffmpeg.exe',
    'lib\TagLibSharp.dll', 'lib\Chromaprint\fpcalc.exe', 'Tools\ODT-RekordboxDirect\ODT-RekordboxDirect.exe', 'Tools\ODT-RekordboxDirect\_internal\base_library.zip',
    'Tools\CRIVO-UsbRecovery\CRIVO-UsbRecovery.exe', 'Tools\CRIVO-UsbRecovery\_internal\base_library.zip')
# Nunca entram no pacote: dados e configuração local do usuário, caches de Python.
$script:ExcludedNames = @('settings.local.json')
$script:ExcludedFolders = @('__pycache__')

function Get-CrivoInstallerConstants {
    [pscustomobject]@{ UpgradeCode = $script:UpgradeCode; Manufacturer = $script:Manufacturer; ProductName = $script:ProductName; RegistryKey = $script:RegistryKey; RequiredFiles = $script:RequiredFiles; ReleaseSha256 = $script:ReleaseSha256 }
}

function Get-CrivoAppVersion {
    # A versão do app é a de ODT.ps1 ($script:AppVersion); o .msi usa a mesma.
    param([Parameter(Mandatory)][string]$Source)
    $match = [regex]::Match($Source, "(?m)^\`$script:AppVersion\s*=\s*'(\d{1,3}\.\d{1,3}\.\d{1,5})'")
    if (-not $match.Success) { throw 'Não foi possível ler a versão do app ($script:AppVersion em ODT.ps1).' }
    return $match.Groups[1].Value
}

function Test-CrivoMsiVersion {
    param([Parameter(Mandatory)][string]$Version)
    $parts = $Version.Split('.')
    return ($parts.Count -eq 3 -and [int]$parts[0] -le 255 -and [int]$parts[1] -le 255 -and [int]$parts[2] -le 65535)
}

function Get-CrivoFileHash {
    param([Parameter(Mandatory)][string]$Path, [ValidateSet('SHA256', 'SHA512')][string]$Algorithm = 'SHA256', [switch]$Base64)
    $hasher = if ($Algorithm -eq 'SHA512') { [Security.Cryptography.SHA512]::Create() } else { [Security.Cryptography.SHA256]::Create() }
    $stream = [IO.File]::OpenRead($Path)
    try { $bytes = $hasher.ComputeHash($stream) } finally { $stream.Dispose(); $hasher.Dispose() }
    if ($Base64) { return [Convert]::ToBase64String($bytes) }
    return ([BitConverter]::ToString($bytes)).Replace('-', '')
}

function Get-CrivoVerifiedDownload {
    # Baixa uma vez para o cache e sempre confere o hash antes de usar.
    param([Parameter(Mandatory)][string]$Url, [Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Expected, [ValidateSet('SHA256', 'SHA512')][string]$Algorithm = 'SHA256')
    $base64 = ($Algorithm -eq 'SHA512')
    if (-not [IO.File]::Exists($Path)) {
        [IO.Directory]::CreateDirectory((Split-Path -Parent $Path)) | Out-Null
        $partial = $Path + '.download'
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        $client = New-Object Net.WebClient
        try { $client.DownloadFile($Url, $partial) } finally { $client.Dispose() }
        Move-Item -LiteralPath $partial -Destination $Path -Force
    }
    $actual = Get-CrivoFileHash -Path $Path -Algorithm $Algorithm -Base64:$base64
    if ($actual -cne $Expected) { throw "O arquivo $([IO.Path]::GetFileName($Path)) do cache não confere com o hash esperado. Apague-o do cache e rode a build de novo." }
    return $Path
}

function Get-CrivoReleaseArchive {
    param([Parameter(Mandatory)][string]$CacheRoot)
    return Get-CrivoVerifiedDownload -Url $script:ReleaseUrl -Path (Join-Path $CacheRoot $script:ReleaseFile) -Expected $script:ReleaseSha256
}

function Get-CrivoWixTool {
    # WiX Toolset 5.0.2 (MS-RL, sem taxa de manutenção): pacote NuGet "wix" conferido por SHA-512 e
    # executado com o runtime do .NET (6.0 ou mais novo); não precisa do SDK nem de administrador.
    param([Parameter(Mandatory)][string]$ToolsRoot)
    $package = Get-CrivoVerifiedDownload -Url $script:WixUrl -Path (Join-Path $ToolsRoot $script:WixFile) -Expected $script:WixSha512 -Algorithm SHA512
    $folder = Join-Path $ToolsRoot 'wix-5.0.2'
    $dll = Join-Path $folder 'tools\net6.0\any\wix.dll'
    if (-not [IO.File]::Exists($dll)) {
        if (Test-Path -LiteralPath $folder) { Remove-Item -LiteralPath $folder -Recurse -Force }
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [IO.Compression.ZipFile]::ExtractToDirectory($package, $folder)
    }
    $dotnet = Get-Command dotnet -ErrorAction SilentlyContinue
    if (-not $dotnet) { throw 'O runtime do .NET (6.0 ou mais novo) é necessário para gerar o .msi. Instale o ".NET Desktop Runtime" e rode a build de novo.' }
    return [pscustomobject]@{ Dotnet = $dotnet.Source; Dll = $dll }
}

function Test-CrivoStageExcluded {
    param([Parameter(Mandatory)][string]$RelativePath)
    $segments = $RelativePath.Replace('/', '\').Split('\')
    foreach ($segment in $segments) { if ($segment -in $script:ExcludedFolders) { return $true } }
    return ($segments[-1] -in $script:ExcludedNames)
}

function Expand-CrivoZipEntries {
    # Extrai só as entradas aceitas por $Filter (caminho relativo com "/"), sobrescrevendo.
    param([Parameter(Mandatory)][string]$ZipPath, [Parameter(Mandatory)][string]$Destination, [Parameter(Mandatory)][scriptblock]$Filter, [string]$Prefix = '')
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [IO.Compression.ZipFile]::OpenRead($ZipPath)
    $count = 0
    try {
        foreach ($entry in $zip.Entries) {
            if ([string]::IsNullOrEmpty($entry.Name)) { continue }
            $name = $entry.FullName.Replace('\', '/')
            if ($Prefix) { if (-not $name.StartsWith($Prefix, [StringComparison]::Ordinal)) { continue }; $name = $name.Substring($Prefix.Length) }
            if ($name.Contains('../') -or $name.StartsWith('/')) { throw 'Um arquivo do pacote tem um caminho inválido.' }
            if (-not (& $Filter $name)) { continue }
            if (Test-CrivoStageExcluded -RelativePath $name) { continue }
            $target = Join-Path $Destination ($name.Replace('/', '\'))
            [IO.Directory]::CreateDirectory((Split-Path -Parent $target)) | Out-Null
            [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $target, $true)
            $count++
        }
    } finally { $zip.Dispose() }
    return $count
}

function New-CrivoInstallerStage {
    # Monta a pasta do pacote: binários da release e, por cima, os arquivos do app no commit $Ref.
    param([Parameter(Mandatory)][string]$RepoRoot, [Parameter(Mandatory)][string]$Ref, [Parameter(Mandatory)][string]$ReleaseArchive, [Parameter(Mandatory)][string]$StageRoot)
    if (Test-Path -LiteralPath $StageRoot) { Remove-Item -LiteralPath $StageRoot -Recurse -Force }
    [IO.Directory]::CreateDirectory($StageRoot) | Out-Null
    $releaseEntries = $script:ReleaseEntries
    $binaries = Expand-CrivoZipEntries -ZipPath $ReleaseArchive -Destination $StageRoot -Prefix $script:ReleaseFolder -Filter {
        param($name) foreach ($entry in $releaseEntries) { if ($entry.EndsWith('/')) { if ($name.StartsWith($entry, [StringComparison]::Ordinal)) { return $true } } elseif ($name -ceq $entry) { return $true } }; return $false
    }.GetNewClosure()
    $appZip = Join-Path (Split-Path -Parent $StageRoot) ('app-' + [guid]::NewGuid().ToString('N') + '.zip')
    try {
        & git -C $RepoRoot archive --format=zip -o $appZip $Ref
        if ($LASTEXITCODE -ne 0) { throw "O git não conseguiu exportar o commit $Ref." }
        $appEntries = $script:AppEntries
        $files = Expand-CrivoZipEntries -ZipPath $appZip -Destination $StageRoot -Filter {
            param($name) $top = $name.Split('/')[0]; return ($top -cin $appEntries)
        }.GetNewClosure()
    } finally { if (Test-Path -LiteralPath $appZip) { Remove-Item -LiteralPath $appZip -Force } }
    $missing = @($script:RequiredFiles | Where-Object { -not [IO.File]::Exists((Join-Path $StageRoot $_)) })
    if ($missing.Count) { throw "O pacote ficou incompleto; faltam: $($missing -join ', ')." }
    return [pscustomobject]@{ StageRoot = $StageRoot; ReleaseFiles = $binaries; AppFiles = $files }
}

function Get-CrivoStableId {
    param([Parameter(Mandatory)][string]$Prefix, [Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    $sha = [Security.Cryptography.SHA1]::Create()
    try { $bytes = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Text.ToLowerInvariant())) } finally { $sha.Dispose() }
    return $Prefix + ([BitConverter]::ToString($bytes, 0, 12)).Replace('-', '')
}

function Get-CrivoStableGuid {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    $md5 = [Security.Cryptography.MD5]::Create()
    try { $bytes = $md5.ComputeHash([Text.Encoding]::UTF8.GetBytes('CRIVO DJ|componente|' + $Text.ToLowerInvariant())) } finally { $md5.Dispose() }
    return '{' + ([guid]::new($bytes)).ToString().ToUpperInvariant() + '}'
}

function ConvertTo-CrivoXml {
    param([AllowEmptyString()][string]$Text)
    return [Security.SecurityElement]::Escape($Text)
}

function New-CrivoInstallerWxs {
    # Gera o .wxs a partir da pasta do pacote: uma pasta = um componente, com chave no HKCU (regra
    # de instalação por usuário) e RemoveFolder só nas pastas do CRIVO (removidas se ficarem vazias).
    param([Parameter(Mandatory)][string]$StageRoot, [Parameter(Mandatory)][string]$Version, [Parameter(Mandatory)][string]$OutFile)
    if (-not (Test-CrivoMsiVersion -Version $Version)) { throw "Versão inválida para o instalador: $Version" }
    $root = [IO.Path]::GetFullPath($StageRoot).TrimEnd('\')
    $directories = [Collections.Generic.List[string]]::new(); $directories.Add('')
    foreach ($dir in [IO.Directory]::GetDirectories($root, '*', [IO.SearchOption]::AllDirectories)) {
        $relative = $dir.Substring($root.Length + 1)
        if (-not (Test-CrivoStageExcluded -RelativePath ($relative + '\x'))) { $directories.Add($relative) }
    }
    $directories.Sort([StringComparer]::OrdinalIgnoreCase)
    $dirIds = @{}
    foreach ($relative in $directories) { $dirIds[$relative] = $(if ($relative -eq '') { 'INSTALLFOLDER' } else { Get-CrivoStableId -Prefix 'd' -Text $relative }) }

    $tree = [Text.StringBuilder]::new()
    $writeTree = $null
    $writeTree = {
        param([string]$Parent, [int]$Depth)
        $children = @($directories | Where-Object { $_ -ne '' -and [IO.Path]::GetDirectoryName($_) -eq $Parent } )
        foreach ($child in $children) {
            $indent = ' ' * (8 + 2 * $Depth)
            [void]$tree.AppendLine("$indent<Directory Id=`"$($dirIds[$child])`" Name=`"$(ConvertTo-CrivoXml ([IO.Path]::GetFileName($child)))`">")
            & $writeTree $child ($Depth + 1)
            [void]$tree.AppendLine("$indent</Directory>")
        }
    }
    & $writeTree '' 0

    $components = [Text.StringBuilder]::new(); $fileCount = 0
    foreach ($relative in $directories) {
        $componentId = Get-CrivoStableId -Prefix 'c' -Text $relative
        $full = if ($relative -eq '') { $root } else { Join-Path $root $relative }
        [void]$components.AppendLine("      <Component Id=`"$componentId`" Directory=`"$($dirIds[$relative])`" Guid=`"$(Get-CrivoStableGuid -Text $relative)`">")
        if ($relative -eq '') {
            [void]$components.AppendLine("        <RegistryKey Root=`"HKCU`" Key=`"$script:RegistryKey`" ForceDeleteOnUninstall=`"yes`">")
            [void]$components.AppendLine("          <RegistryValue Name=`"$componentId`" Type=`"integer`" Value=`"1`" KeyPath=`"yes`" />")
            [void]$components.AppendLine('        </RegistryKey>')
            # %LOCALAPPDATA%\Programs só é removida se ficar vazia (nenhum outro programa instalado lá).
            [void]$components.AppendLine('        <RemoveFolder Id="rCrivoUserPrograms" Directory="CrivoUserPrograms" On="uninstall" />')
        } else {
            [void]$components.AppendLine("        <RegistryValue Root=`"HKCU`" Key=`"$script:RegistryKey`" Name=`"$componentId`" Type=`"integer`" Value=`"1`" KeyPath=`"yes`" />")
        }
        [void]$components.AppendLine("        <RemoveFolder Id=`"$(Get-CrivoStableId -Prefix 'r' -Text $relative)`" On=`"uninstall`" />")
        $files = @([IO.Directory]::GetFiles($full) | Sort-Object -Property @{ Expression = { $_.ToLowerInvariant() } })
        foreach ($file in $files) {
            $fileRelative = $file.Substring($root.Length + 1)
            if (Test-CrivoStageExcluded -RelativePath $fileRelative) { continue }
            [void]$components.AppendLine("        <File Id=`"$(Get-CrivoStableId -Prefix 'f' -Text $fileRelative)`" Source=`"$(ConvertTo-CrivoXml $file)`" />")
            $fileCount++
        }
        [void]$components.AppendLine('      </Component>')
    }

    $icon = ConvertTo-CrivoXml (Join-Path $root 'Assets\CRIVO-DJ.ico')
    $xml = @"
<?xml version="1.0" encoding="utf-8"?>
<!-- Gerado por Installer\Build-Installer.ps1. Não edite à mão. -->
<Wix xmlns="http://wixtoolset.org/schemas/v4/wxs">
  <Package Name="$script:ProductName" Manufacturer="$script:Manufacturer" Version="$Version" UpgradeCode="$script:UpgradeCode" Scope="perUser" Language="1046" Codepage="1252" Compressed="yes">
    <SummaryInformation Description="$script:ProductName $Version" Manufacturer="$script:Manufacturer" />
    <MajorUpgrade Schedule="afterInstallInitialize" AllowSameVersionUpgrades="yes" DowngradeErrorMessage="Uma versão mais nova do CRIVO DJ já está instalada. Nada foi alterado." />
    <MediaTemplate EmbedCab="yes" CompressionLevel="high" />
    <Icon Id="CrivoIcon.ico" SourceFile="$icon" />
    <Property Id="ARPPRODUCTICON" Value="CrivoIcon.ico" />
    <Property Id="ARPNOMODIFY" Value="1" />
    <StandardDirectory Id="LocalAppDataFolder">
      <Directory Id="CrivoUserPrograms" Name="Programs">
        <Directory Id="INSTALLFOLDER" Name="$script:ProductName">
$($tree.ToString().TrimEnd())
        </Directory>
      </Directory>
    </StandardDirectory>
    <StandardDirectory Id="ProgramMenuFolder" />
    <Feature Id="CrivoMain" Title="$script:ProductName" Level="1">
      <ComponentGroupRef Id="CrivoFiles" />
      <ComponentRef Id="CrivoStartMenuShortcut" />
    </Feature>
  </Package>
  <Fragment>
    <ComponentGroup Id="CrivoFiles">
$($components.ToString().TrimEnd())
    </ComponentGroup>
    <Component Id="CrivoStartMenuShortcut" Directory="ProgramMenuFolder" Guid="$(Get-CrivoStableGuid -Text '|atalho-menu-iniciar')">
      <Shortcut Id="CrivoStartMenu" Name="$script:ProductName" Description="$script:ProductName" Target="[INSTALLFOLDER]CRIVO DJ.exe" WorkingDirectory="INSTALLFOLDER" Icon="CrivoIcon.ico" />
      <RegistryValue Root="HKCU" Key="$script:RegistryKey" Name="AtalhoMenuIniciar" Type="integer" Value="1" KeyPath="yes" />
    </Component>
  </Fragment>
</Wix>
"@
    [IO.Directory]::CreateDirectory((Split-Path -Parent $OutFile)) | Out-Null
    [IO.File]::WriteAllText($OutFile, $xml, [Text.UTF8Encoding]::new($false))
    return [pscustomobject]@{ Path = $OutFile; Directories = $directories.Count; Files = $fileCount }
}

function Invoke-CrivoWixBuild {
    param([Parameter(Mandatory)]$Wix, [Parameter(Mandatory)][string]$WxsPath, [Parameter(Mandatory)][string]$MsiPath, [Parameter(Mandatory)][string]$IntermediateFolder)
    [IO.Directory]::CreateDirectory((Split-Path -Parent $MsiPath)) | Out-Null
    [IO.Directory]::CreateDirectory($IntermediateFolder) | Out-Null
    if (Test-Path -LiteralPath $MsiPath) { Remove-Item -LiteralPath $MsiPath -Force }
    & $Wix.Dotnet $Wix.Dll build $WxsPath -arch x64 -intermediatefolder $IntermediateFolder -pdbtype none -o $MsiPath | Out-Host
    if ($LASTEXITCODE -ne 0 -or -not [IO.File]::Exists($MsiPath)) { throw 'O WiX não conseguiu gerar o .msi. Veja as mensagens acima.' }
    # Validação ICE do Windows Installer. ICE61: AllowSameVersionUpgrades é intencional (reinstalar a
    # mesma versão por cima). ICE91: alerta para instalação "para todos os usuários", que este pacote
    # não oferece (é sempre por usuário).
    & $Wix.Dotnet $Wix.Dll msi validate -sice ICE61 -sice ICE91 -intermediatefolder $IntermediateFolder $MsiPath | Out-Host
    if ($LASTEXITCODE -ne 0) { throw 'O .msi gerado não passou na validação ICE do Windows Installer. Veja as mensagens acima.' }
    return $MsiPath
}

function Get-CrivoMsiRows {
    param([Parameter(Mandatory)]$Database, [Parameter(Mandatory)][string]$Query, [int]$Columns = 1)
    $view = $Database.GetType().InvokeMember('OpenView', 'InvokeMethod', $null, $Database, @($Query))
    [void]$view.GetType().InvokeMember('Execute', 'InvokeMethod', $null, $view, $null)
    $rows = [Collections.Generic.List[object]]::new()
    while ($true) {
        $record = $view.GetType().InvokeMember('Fetch', 'InvokeMethod', $null, $view, $null)
        if ($null -eq $record) { break }
        $values = @(for ($c = 1; $c -le $Columns; $c++) { $record.GetType().InvokeMember('StringData', 'GetProperty', $null, $record, @($c)) })
        $rows.Add($values)
        [void][Runtime.InteropServices.Marshal]::ReleaseComObject($record)
    }
    [void]$view.GetType().InvokeMember('Close', 'InvokeMethod', $null, $view, $null)
    [void][Runtime.InteropServices.Marshal]::ReleaseComObject($view)
    return ,$rows
}

function Test-CrivoMsi {
    # Confere o .msi gerado (tabelas do Windows Installer, só leitura): versão, UpgradeCode, instalação
    # por usuário sem administrador, pasta em %LOCALAPPDATA%\Programs, binários presentes e nenhum
    # arquivo ou remoção que alcance os dados do usuário.
    param([Parameter(Mandatory)][string]$MsiPath, [Parameter(Mandatory)][string]$Version)
    $installer = New-Object -ComObject WindowsInstaller.Installer
    $database = $installer.GetType().InvokeMember('OpenDatabase', 'InvokeMethod', $null, $installer, @($MsiPath, 0))
    $problems = [Collections.Generic.List[string]]::new()
    try {
        $properties = @{}; foreach ($row in (Get-CrivoMsiRows -Database $database -Query 'SELECT `Property`, `Value` FROM `Property`' -Columns 2)) { $properties[$row[0]] = $row[1] }
        if ($properties['ProductVersion'] -ne $Version) { $problems.Add("versão $($properties['ProductVersion']) em vez de $Version") }
        if ($properties['UpgradeCode'] -ne $script:UpgradeCode) { $problems.Add('UpgradeCode diferente do fixo') }
        if ($properties.ContainsKey('ALLUSERS')) { $problems.Add('ALLUSERS definido (instalação para todos exige administrador)') }
        $summary = $database.GetType().InvokeMember('SummaryInformation', 'GetProperty', $null, $database, @(0))
        $wordCount = [int]$summary.GetType().InvokeMember('Property', 'GetProperty', $null, $summary, @(15))
        if (($wordCount -band 8) -eq 0) { $problems.Add('o pacote pede privilégios elevados') }
        $directories = @{}; foreach ($row in (Get-CrivoMsiRows -Database $database -Query 'SELECT `Directory`, `Directory_Parent`, `DefaultDir` FROM `Directory`' -Columns 3)) { $directories[$row[0]] = $row }
        $chain = @(); $current = 'INSTALLFOLDER'; while ($current -and $directories.ContainsKey($current)) { $chain += $current; $current = $directories[$current][1] }
        if (($chain -join '>') -ne 'INSTALLFOLDER>CrivoUserPrograms>LocalAppDataFolder>TARGETDIR') { $problems.Add("pasta de instalação fora de %LOCALAPPDATA%\Programs: $($chain -join '>')") }
        $names = [Collections.Generic.List[string]]::new(); foreach ($row in (Get-CrivoMsiRows -Database $database -Query 'SELECT `FileName` FROM `File`')) { $names.Add(([string]$row[0]).Split('|')[-1]) }
        foreach ($required in $script:RequiredFiles) { if ($names -notcontains [IO.Path]::GetFileName($required)) { $problems.Add("falta $required") } }
        if ($names -contains 'settings.local.json') { $problems.Add('settings.local.json não pode estar no pacote') }
        foreach ($row in (Get-CrivoMsiRows -Database $database -Query 'SELECT `FileName`, `DirProperty`, `InstallMode` FROM `RemoveFile`' -Columns 3)) {
            if ($row[0]) { $problems.Add("remoção de arquivos na desinstalação: $($row[0])") }
            if ($row[1] -notin $directories.Keys -or $row[1] -in @('LocalAppDataFolder', 'TARGETDIR', 'ProgramMenuFolder')) { $problems.Add("remoção de pasta fora do CRIVO: $($row[1])") }
        }
        $tables = [Collections.Generic.List[string]]::new(); foreach ($row in (Get-CrivoMsiRows -Database $database -Query 'SELECT `Name` FROM `_Tables`')) { $tables.Add([string]$row[0]) }
        if ($tables -contains 'Wix4RemoveFolderEx') { $problems.Add('RemoveFolderEx não é permitido') }
        [void][Runtime.InteropServices.Marshal]::ReleaseComObject($summary)
    } finally {
        [void][Runtime.InteropServices.Marshal]::ReleaseComObject($database)
        [void][Runtime.InteropServices.Marshal]::ReleaseComObject($installer)
    }
    if ($problems.Count) { throw "O .msi gerado não passou na conferência: $($problems -join '; ')." }
    return [pscustomobject]@{ Files = $names.Count; Version = $Version }
}

function Get-CrivoDefaultOutputFolder {
    # O .msi sai no cache da build, fora do repositório: assim ele não fica numa pasta sincronizada
    # na nuvem nem atrás de uma junção que o usuário use para chegar ao repositório.
    param([Parameter(Mandatory)][string]$CacheRoot)
    return (Join-Path $CacheRoot 'dist')
}

function Resolve-CrivoRealPath {
    # Troca as junções e os links simbólicos do caminho pelo destino real. O Windows Installer recusa
    # abrir um .msi por uma junção criada sem administrador ("ponto de montagem não confiável"): o
    # duplo clique termina no erro 1620, "Este pacote de instalação não pôde ser aberto".
    param([Parameter(Mandatory)][string]$Path)
    $full = [IO.Path]::GetFullPath($Path)
    for ($round = 0; $round -lt 32; $round++) {
        $changed = $false
        $current = $full
        while ($current) {
            $item = Get-Item -LiteralPath $current -Force -ErrorAction SilentlyContinue
            if ($null -ne $item -and @('Junction', 'SymbolicLink') -contains [string]$item.LinkType) {
                $target = [string]@($item.Target)[0]
                if ($target.StartsWith('\??\')) { $target = $target.Substring(4) }
                if (-not [IO.Path]::IsPathRooted($target)) { $target = Join-Path (Split-Path -Parent $current) $target }
                $rest = $full.Substring($current.Length).TrimStart('\')
                $full = [IO.Path]::GetFullPath($(if ($rest) { Join-Path $target $rest } else { $target }))
                $changed = $true
                break
            }
            $parent = Split-Path -Parent $current
            if (-not $parent -or $parent -eq $current) { break }
            $current = $parent
        }
        if (-not $changed) { return $full }
    }
    throw 'O caminho de saída tem junções ou links em ciclo.'
}

Export-ModuleMember -Function Get-CrivoInstallerConstants, Get-CrivoAppVersion, Test-CrivoMsiVersion, Get-CrivoFileHash, Get-CrivoReleaseArchive, Get-CrivoWixTool, New-CrivoInstallerStage, New-CrivoInstallerWxs, Invoke-CrivoWixBuild, Test-CrivoMsi, Get-CrivoDefaultOutputFolder, Resolve-CrivoRealPath
