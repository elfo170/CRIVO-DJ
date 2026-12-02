Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'Common.psm1')

# Namespace UUIDv5 do CuePoint (spec/ do CuePoint, com permissão do autor; ver THIRD-PARTY.md).
# Não alterar: os ids das faixas precisam coincidir com os do CuePoint.
$script:CrivoUuidNamespace = '6f2b8f5e-3c1a-4d7e-9a43-2f6c1b9e0d57'
$script:CurationVersion = 1
$script:SoundCloudHost = 'soundcloud.com'
$script:SoundCloudReservedRoots = @('you','discover','search','stream','upload','settings','charts','messages','notifications','pages','terms-of-use')
$script:SoundCloudReservedSubpaths = @('sets','likes','tracks','reposts','albums','followers','following','popular-tracks','comments')

function Get-CrivoUuidV5 {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Name)
    $namespaceHex = $script:CrivoUuidNamespace.Replace('-', '')
    $namespaceBytes = New-Object byte[] 16
    for ($i = 0; $i -lt 16; $i++) { $namespaceBytes[$i] = [Convert]::ToByte($namespaceHex.Substring($i * 2, 2), 16) }
    $nameBytes = [Text.Encoding]::UTF8.GetBytes($Name)
    $buffer = New-Object byte[] ($namespaceBytes.Length + $nameBytes.Length)
    [Array]::Copy($namespaceBytes, 0, $buffer, 0, $namespaceBytes.Length)
    [Array]::Copy($nameBytes, 0, $buffer, $namespaceBytes.Length, $nameBytes.Length)
    $sha = [Security.Cryptography.SHA1]::Create()
    try { $hash = $sha.ComputeHash($buffer) } finally { $sha.Dispose() }
    $bytes = New-Object byte[] 16
    [Array]::Copy($hash, 0, $bytes, 0, 16)
    $bytes[6] = ($bytes[6] -band 0x0F) -bor 0x50
    $bytes[8] = ($bytes[8] -band 0x3F) -bor 0x80
    # A string é montada pelos bytes na ordem da rede; [Guid] inverteria os três primeiros grupos.
    $hex = -join ($bytes | ForEach-Object { $_.ToString('x2') })
    return '{0}-{1}-{2}-{3}-{4}' -f $hex.Substring(0, 8), $hex.Substring(8, 4), $hex.Substring(12, 4), $hex.Substring(16, 4), $hex.Substring(20, 12)
}

function Get-CrivoTrackId {
    param([Parameter(Mandatory)][string]$Urn)
    return Get-CrivoUuidV5 -Name ("track:$Urn")
}

function ConvertTo-NormalizedSoundCloudUrl {
    # Mesmas regras de normalizeTrackUrl do CuePoint: https, host sem www./m., dois segmentos,
    # sem query nem fragmento, sem barra final e sem páginas reservadas. Devolve $null se não for faixa.
    param([AllowNull()][AllowEmptyString()][string]$Url)
    if ([string]::IsNullOrWhiteSpace($Url)) { return $null }
    $base = [Uri]'https://soundcloud.com/'
    $parsed = $null
    if (-not [Uri]::TryCreate($base, $Url.Trim(), [ref]$parsed)) { return $null }
    if (-not $parsed.IsAbsoluteUri) { return $null }
    $hostName = $parsed.Host.ToLowerInvariant() -replace '^(www\.|m\.)', ''
    if ($hostName -cne $script:SoundCloudHost) { return $null }
    $parts = @($parsed.AbsolutePath.Split('/') | Where-Object { $_ -ne '' })
    if ($parts.Count -ne 2) { return $null }
    if ($script:SoundCloudReservedRoots -ccontains $parts[0] -or $script:SoundCloudReservedSubpaths -ccontains $parts[1]) { return $null }
    return "https://$($script:SoundCloudHost)/$($parts[0])/$($parts[1])"
}

function Get-CurationSettings {
    # Lê a seção opcional Curadoria do settings.json e preenche os padrões quando ela não existe.
    param($Settings)
    if ($null -eq $Settings) {
        $settingsPath = Join-Path (Get-AppDataRoot) 'Config\settings.json'
        if (-not (Test-Path -LiteralPath $settingsPath -PathType Leaf)) { $settingsPath = Join-Path (Get-AppRoot) 'Config\settings.json' }
        $Settings = Read-JsonFile -Path $settingsPath
    }
    $result = [ordered]@{
        PastasBackup        = @('%LOCALAPPDATA%\CuePoint\backups', '%USERPROFILE%\Downloads\CuePoint\backups')
        SubpastaPorPesquisa = $true
        ModeloNomePlaylist  = 'CuePoint — {PESQUISA}'
        SufixoCategoria     = ' — {CATEGORIA}'
    }
    $section = $null
    if ($null -ne $Settings -and $Settings.PSObject.Properties['Curadoria']) { $section = $Settings.Curadoria }
    if ($null -ne $section) {
        foreach ($key in @($result.Keys)) {
            if ($section.PSObject.Properties[$key] -and $null -ne $section.$key) { $result[$key] = $section.$key }
        }
    }
    $result.PastasBackup = @(@($result.PastasBackup) | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } | ForEach-Object { [Environment]::ExpandEnvironmentVariables([string]$_) })
    $result.SubpastaPorPesquisa = [bool]$result.SubpastaPorPesquisa
    $result.ModeloNomePlaylist = [string]$result.ModeloNomePlaylist
    $result.SufixoCategoria = [string]$result.SufixoCategoria
    return [pscustomobject]$result
}

function Get-CrivoCurationFolder {
    return Join-Path (Get-AppDataRoot) 'Curadoria'
}

function Get-CrivoCurationPath {
    return Join-Path (Get-CrivoCurationFolder) 'curadoria.json'
}

function Write-CurationJsonAtomic {
    # Grava num arquivo temporário da mesma pasta e só então substitui o definitivo,
    # para que uma falha no meio nunca deixe um curadoria.json truncado.
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Json)
    $folder = Split-Path -Parent $Path
    if ($folder) { [IO.Directory]::CreateDirectory($folder) | Out-Null }
    $temporary = '{0}.{1}.tmp' -f $Path, [guid]::NewGuid().ToString('N')
    try {
        [IO.File]::WriteAllText($temporary, $Json, [Text.UTF8Encoding]::new($false))
        # [NullString]: o PowerShell converteria $null em '' e o Replace recusaria o caminho vazio.
        if ([IO.File]::Exists($Path)) { [IO.File]::Replace($temporary, $Path, [NullString]::Value) }
        else { [IO.File]::Move($temporary, $Path) }
    } finally {
        if ([IO.File]::Exists($temporary)) { Remove-Item -LiteralPath $temporary -Force -ErrorAction SilentlyContinue }
    }
}

function ConvertTo-CurationJson {
    param([Parameter(Mandatory)]$Value)
    if ($Value -is [Collections.IDictionary]) {
        Add-Type -AssemblyName System.Web.Extensions
        $serializer = New-Object System.Web.Script.Serialization.JavaScriptSerializer
        $serializer.MaxJsonLength = [int]::MaxValue
        $serializer.RecursionLimit = 100
        return $serializer.Serialize($Value)
    }
    return $Value | ConvertTo-Json -Depth 12 -Compress
}

function Get-CrivoCuration {
    # Sem curadoria importada devolve $null; um arquivo ilegível gera erro, para não ser
    # confundido com "nada importado".
    $path = Get-CrivoCurationPath
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    $curation = $null
    try { $curation = [IO.File]::ReadAllText($path, [Text.UTF8Encoding]::new($false, $true)) | ConvertFrom-Json } catch { $curation = $null }
    if ($null -eq $curation -or $curation -isnot [pscustomobject] -or $null -eq $curation.PSObject.Properties['versao']) {
        throw 'A curadoria importada está ilegível ou corrompida. Importe o backup do CuePoint de novo.'
    }
    return $curation
}

function Save-CrivoCuration {
    param([Parameter(Mandatory)]$Curation)
    $path = Get-CrivoCurationPath
    Write-CurationJsonAtomic -Path $path -Json (ConvertTo-CurationJson -Value $Curation)
    return $path
}

function Clear-CrivoCuration {
    # Esquece só a curadoria importada; os arquivos do CuePoint e os vínculos não são tocados.
    $path = Get-CrivoCurationPath
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $false }
    Remove-Item -LiteralPath $path -Force
    return $true
}

Export-ModuleMember -Function Get-CrivoUuidV5, Get-CrivoTrackId, ConvertTo-NormalizedSoundCloudUrl, Get-CurationSettings, Get-CrivoCurationFolder, Get-CrivoCurationPath, Write-CurationJsonAtomic, ConvertTo-CurationJson, Get-CrivoCuration, Save-CrivoCuration, Clear-CrivoCuration
