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

# --- Consultas puras (FEAT 2) -------------------------------------------------------------
# Leem a curadoria já carregada (Get-CrivoCuration) e não gravam nada. Os índices são montados
# uma vez por objeto de curadoria, para que filtros recalculados a cada tecla fiquem rápidos.

$script:CurationIndexSource = $null
$script:CurationIndex = $null
$script:CurationSearchCompare = [Globalization.CultureInfo]::InvariantCulture.CompareInfo
$script:CurationSearchOptions = [Globalization.CompareOptions]::IgnoreCase -bor [Globalization.CompareOptions]::IgnoreNonSpace

function Get-CurationItems {
    # Lista vazia, um item ou vários: sempre devolve um array.
    param($Curation, [Parameter(Mandatory)][string]$Name)
    if ($null -eq $Curation) { return ,@() }
    $value = $null
    if ($Curation -is [Collections.IDictionary]) { if ($Curation.Contains($Name)) { $value = $Curation[$Name] } }
    elseif ($Curation.PSObject.Properties[$Name]) { $value = $Curation.$Name }
    if ($null -eq $value) { return ,@() }
    return ,@($value)
}

function Get-CurationField {
    param($Record, [Parameter(Mandatory)][string]$Name)
    if ($null -eq $Record) { return $null }
    if ($Record -is [Collections.IDictionary]) { if ($Record.Contains($Name)) { return $Record[$Name] }; return $null }
    if ($Record.PSObject.Properties[$Name]) { return $Record.$Name }
    return $null
}

function Get-CurationIndex {
    param([Parameter(Mandatory)]$Curation)
    if ($null -ne $script:CurationIndex -and [object]::ReferenceEquals($script:CurationIndexSource, $Curation)) { return $script:CurationIndex }
    $ordinal = [StringComparer]::Ordinal
    $tracks = New-Object 'Collections.Generic.Dictionary[string,object]' ($ordinal)
    foreach ($track in (Get-CurationItems $Curation 'faixas')) { $tracks[[string](Get-CurationField $track 'id')] = $track }
    $researches = New-Object 'Collections.Generic.Dictionary[string,object]' ($ordinal)
    foreach ($research in (Get-CurationItems $Curation 'pesquisas')) { $researches[[string](Get-CurationField $research 'id')] = $research }
    $categories = New-Object 'Collections.Generic.Dictionary[string,object]' ($ordinal)
    foreach ($category in (Get-CurationItems $Curation 'categorias')) { $categories[[string](Get-CurationField $category 'id')] = $category }
    # Decisões por pesquisa e por faixa; classificações por "pesquisa|faixa" e por faixa.
    $decisionsByResearch = New-Object 'Collections.Generic.Dictionary[string,object]' ($ordinal)
    $decisionsByTrack = New-Object 'Collections.Generic.Dictionary[string,object]' ($ordinal)
    foreach ($decision in (Get-CurationItems $Curation 'decisoes')) {
        $researchId = [string](Get-CurationField $decision 'pesquisaId'); $trackId = [string](Get-CurationField $decision 'faixaId')
        if (-not $decisionsByResearch.ContainsKey($researchId)) { $decisionsByResearch[$researchId] = New-Object Collections.Generic.List[object] }
        if (-not $decisionsByTrack.ContainsKey($trackId)) { $decisionsByTrack[$trackId] = New-Object Collections.Generic.List[object] }
        $decisionsByResearch[$researchId].Add($decision); $decisionsByTrack[$trackId].Add($decision)
    }
    $categoriesByResearchTrack = New-Object 'Collections.Generic.Dictionary[string,object]' ($ordinal)
    $categoriesByTrack = New-Object 'Collections.Generic.Dictionary[string,object]' ($ordinal)
    foreach ($link in (Get-CurationItems $Curation 'classificacoes')) {
        $categoryId = [string](Get-CurationField $link 'categoriaId')
        if (-not $categories.ContainsKey($categoryId)) { continue }
        $trackId = [string](Get-CurationField $link 'faixaId'); $key = '{0}|{1}' -f (Get-CurationField $link 'pesquisaId'), $trackId
        if (-not $categoriesByResearchTrack.ContainsKey($key)) { $categoriesByResearchTrack[$key] = New-Object 'Collections.Generic.HashSet[string]' ($ordinal) }
        if (-not $categoriesByTrack.ContainsKey($trackId)) { $categoriesByTrack[$trackId] = New-Object 'Collections.Generic.HashSet[string]' ($ordinal) }
        [void]$categoriesByResearchTrack[$key].Add($categoryId); [void]$categoriesByTrack[$trackId].Add($categoryId)
    }
    $script:CurationIndex = [pscustomobject]@{
        Tracks = $tracks; Researches = $researches; Categories = $categories
        DecisionsByResearch = $decisionsByResearch; DecisionsByTrack = $decisionsByTrack
        CategoriesByResearchTrack = $categoriesByResearchTrack; CategoriesByTrack = $categoriesByTrack
    }
    $script:CurationIndexSource = $Curation
    return $script:CurationIndex
}

function Get-CurationTrackUrl {
    # Só a URL normalizada de faixa (fontes.url). urlRecusada nunca é usada nem exibida.
    param($Track)
    foreach ($fonte in @(Get-CurationField $Track 'fontes')) {
        if ($null -eq $fonte) { continue }
        $url = [string](Get-CurationField $fonte 'url')
        if ([string]::IsNullOrWhiteSpace($url)) { continue }
        $normalized = ConvertTo-NormalizedSoundCloudUrl -Url $url
        if ($null -ne $normalized -and $normalized -ceq $url) { return $url }
    }
    return $null
}

function Test-CurationSearchMatch {
    # Busca em título + artista, sem diferenciar maiúsculas nem acentos.
    param($Track, [string]$Search)
    if ([string]::IsNullOrWhiteSpace($Search)) { return $true }
    $text = '{0} {1}' -f (Get-CurationField $Track 'titulo'), (Get-CurationField $Track 'artista')
    return $script:CurationSearchCompare.IndexOf($text, $Search.Trim(), $script:CurationSearchOptions) -ge 0
}

function Test-CurationHasAllCategories {
    param($Assigned, [string[]]$CategoryIds)
    foreach ($categoryId in @($CategoryIds | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })) {
        if ($null -eq $Assigned -or -not $Assigned.Contains([string]$categoryId)) { return $false }
    }
    return $true
}

function Get-CurationCategoryNames {
    param($Index, $Assigned)
    if ($null -eq $Assigned) { return '' }
    $names = New-Object Collections.Generic.List[string]
    foreach ($categoryId in $Assigned) { $names.Add([string](Get-CurationField $Index.Categories[$categoryId] 'nome')) }
    $names.Sort([StringComparer]::CurrentCultureIgnoreCase)
    return ($names -join ' • ')
}

function ConvertTo-CurationTrackRow {
    param($Index, $Track, [string]$TrackId, $Decision, $Assigned, [string]$DecisionText, [bool]$InConflict)
    $conflicts = @(Get-CurationField $Track 'conflitos' | Where-Object { $null -ne $_ })
    $provisional = [bool](Get-CurationField $Track 'provisoria')
    $conflict = $InConflict -or $conflicts.Count -gt 0
    return [pscustomobject]@{
        FaixaId = $TrackId
        Titulo = [string](Get-CurationField $Track 'titulo')
        Artista = [string](Get-CurationField $Track 'artista')
        Capa = (Get-CurationField $Track 'capa')
        Categorias = (Get-CurationCategoryNames -Index $Index -Assigned $Assigned)
        Provisoria = $provisional
        ProvisoriaTexto = $(if ($provisional) { 'PROVISÓRIA' } else { '' })
        EmConflito = $conflict
        ConflitoTexto = $(if ($conflict) { 'EM CONFLITO' } else { '' })
        Decisao = $DecisionText
        DecisaoEm = [string](Get-CurationField $Decision 'atualizadoEm')
        Url = (Get-CurationTrackUrl -Track $Track)
        Aquisicao = ''
    }
}

function Get-CurationResearchSummary {
    # Por pesquisa: aprovadas, rejeitadas e pendentes de classificação (aprovadas sem nenhuma
    # categoria naquela pesquisa). Arquivadas só com -IncludeArchived, sempre depois das ativas.
    param([Parameter(Mandatory)][AllowNull()]$Curation, [switch]$IncludeArchived)
    if ($null -eq $Curation) { return ,@() }
    $index = Get-CurationIndex -Curation $Curation
    $rows = New-Object Collections.Generic.List[object]
    foreach ($research in (Get-CurationItems $Curation 'pesquisas')) {
        $archived = [bool](Get-CurationField $research 'arquivada')
        if ($archived -and -not $IncludeArchived) { continue }
        $researchId = [string](Get-CurationField $research 'id')
        $approved = 0; $rejected = 0; $pending = 0
        if ($index.DecisionsByResearch.ContainsKey($researchId)) {
            foreach ($decision in $index.DecisionsByResearch[$researchId]) {
                if (-not [bool](Get-CurationField $decision 'aprovada')) { $rejected++; continue }
                $approved++
                if (-not $index.CategoriesByResearchTrack.ContainsKey(('{0}|{1}' -f $researchId, (Get-CurationField $decision 'faixaId')))) { $pending++ }
            }
        }
        $name = [string](Get-CurationField $research 'nome')
        $rows.Add([pscustomobject]@{ Id = $researchId; Nome = $name; NomeExibido = $(if ($archived) { "$name (arquivada)" } else { $name }); Arquivada = $archived; Aprovadas = $approved; Rejeitadas = $rejected; Pendentes = $pending })
    }
    $sorted = @($rows | Sort-Object -Property @{ Expression = { $_.Arquivada } }, @{ Expression = { $_.Nome } })
    return ,$sorted
}

function Get-CurationResearchTracks {
    # Faixas de uma pesquisa numa aba. Com -CategoryIds, a faixa precisa ter todas as categorias
    # marcadas naquela pesquisa. Ordem: decisão mais recente primeiro (comparação ordinal).
    param(
        [Parameter(Mandatory)][AllowNull()]$Curation,
        [Parameter(Mandatory)][string]$ResearchId,
        [ValidateSet('Aprovadas','Rejeitadas','Pendentes')][string]$Tab = 'Aprovadas',
        [string[]]$CategoryIds = @(),
        [string]$Search = ''
    )
    if ($null -eq $Curation) { return ,@() }
    $index = Get-CurationIndex -Curation $Curation
    if (-not $index.DecisionsByResearch.ContainsKey($ResearchId)) { return ,@() }
    $selected = New-Object Collections.Generic.List[object]
    foreach ($decision in $index.DecisionsByResearch[$ResearchId]) {
        $approved = [bool](Get-CurationField $decision 'aprovada')
        $trackId = [string](Get-CurationField $decision 'faixaId')
        $key = '{0}|{1}' -f $ResearchId, $trackId
        $assigned = $null; if ($index.CategoriesByResearchTrack.ContainsKey($key)) { $assigned = $index.CategoriesByResearchTrack[$key] }
        if ($Tab -eq 'Aprovadas' -and -not $approved) { continue }
        if ($Tab -eq 'Rejeitadas' -and $approved) { continue }
        if ($Tab -eq 'Pendentes' -and (-not $approved -or $null -ne $assigned)) { continue }
        if (-not (Test-CurationHasAllCategories -Assigned $assigned -CategoryIds $CategoryIds)) { continue }
        if (-not $index.Tracks.ContainsKey($trackId)) { continue }
        $track = $index.Tracks[$trackId]
        if (-not (Test-CurationSearchMatch -Track $track -Search $Search)) { continue }
        $selected.Add([pscustomobject]@{ Decision = $decision; Track = $track; TrackId = $trackId; Assigned = $assigned; Approved = $approved; DecidedAt = [string](Get-CurationField $decision 'atualizadoEm') })
    }
    $sorted = ConvertTo-CurationLatestOrder -Items $selected
    $rows = New-Object Collections.Generic.List[object]
    foreach ($entry in $sorted) {
        $text = if ($entry.Approved) { 'Aprovada' } else { 'Rejeitada' }
        $rows.Add((ConvertTo-CurationTrackRow -Index $index -Track $entry.Track -TrackId $entry.TrackId -Decision $entry.Decision -Assigned $entry.Assigned -DecisionText $text -InConflict ([bool](Get-CurationField $entry.Decision 'emConflito'))))
    }
    return ,$rows.ToArray()
}

function ConvertTo-CurationLatestOrder {
    # Decisão mais recente primeiro; empate pelo id da faixa. Sempre comparação ordinal.
    param([Parameter(Mandatory)][AllowEmptyCollection()]$Items)
    $array = [object[]]$Items.ToArray()
    $keys = New-Object 'string[]' $array.Length
    # Chave com a data invertida (mais recente primeiro), o id da faixa e a posição original.
    # Só as chaves são ordenadas (ordinal); a posição no fim remonta a lista na nova ordem.
    for ($i = 0; $i -lt $array.Length; $i++) {
        $date = [string]$array[$i].DecidedAt
        $inverted = -join ($date.ToCharArray() | ForEach-Object { [char](0xFFFF - [int]$_) })
        $keys[$i] = '{0}{1}|{2}|{3:D9}' -f $(if ($date) { '0' } else { '1' }), $inverted, $array[$i].TrackId, $i
    }
    [Array]::Sort($keys, [StringComparer]::Ordinal)
    $ordered = New-Object 'object[]' $array.Length
    for ($i = 0; $i -lt $keys.Length; $i++) { $ordered[$i] = $array[[int]$keys[$i].Substring($keys[$i].Length - 9)] }
    return ,$ordered
}

function Get-CurationAllTracks {
    # Todas as faixas importadas, com a decisão de cada pesquisa visível. Com -CategoryIds, a faixa
    # precisa ter todas as categorias marcadas (em qualquer pesquisa).
    param(
        [Parameter(Mandatory)][AllowNull()]$Curation,
        [string[]]$CategoryIds = @(),
        [string]$Search = '',
        [switch]$IncludeArchived
    )
    if ($null -eq $Curation) { return ,@() }
    $index = Get-CurationIndex -Curation $Curation
    $ordinal = [StringComparer]::Ordinal
    $selected = New-Object Collections.Generic.List[object]
    foreach ($track in (Get-CurationItems $Curation 'faixas')) {
        $trackId = [string](Get-CurationField $track 'id')
        $assigned = $null; if ($index.CategoriesByTrack.ContainsKey($trackId)) { $assigned = $index.CategoriesByTrack[$trackId] }
        if (-not (Test-CurationHasAllCategories -Assigned $assigned -CategoryIds $CategoryIds)) { continue }
        if (-not (Test-CurationSearchMatch -Track $track -Search $Search)) { continue }
        $latest = $null; $parts = New-Object Collections.Generic.List[string]; $inConflict = $false
        if ($index.DecisionsByTrack.ContainsKey($trackId)) {
            foreach ($decision in $index.DecisionsByTrack[$trackId]) {
                $research = $null; $researchId = [string](Get-CurationField $decision 'pesquisaId')
                if ($index.Researches.ContainsKey($researchId)) { $research = $index.Researches[$researchId] }
                if ($null -eq $research -or ([bool](Get-CurationField $research 'arquivada') -and -not $IncludeArchived)) { continue }
                $parts.Add(('{0}: {1}' -f (Get-CurationField $research 'nome'), $(if ([bool](Get-CurationField $decision 'aprovada')) { 'aprovada' } else { 'rejeitada' })))
                if ([bool](Get-CurationField $decision 'emConflito')) { $inConflict = $true }
                if ($null -eq $latest -or $ordinal.Compare([string](Get-CurationField $decision 'atualizadoEm'), [string](Get-CurationField $latest 'atualizadoEm')) -gt 0) { $latest = $decision }
            }
        }
        $parts.Sort([StringComparer]::CurrentCultureIgnoreCase)
        $selected.Add([pscustomobject]@{ Track = $track; TrackId = $trackId; Assigned = $assigned; Latest = $latest; Text = ($parts -join ' • '); InConflict = $inConflict; DecidedAt = [string](Get-CurationField $latest 'atualizadoEm') })
    }
    $sorted = ConvertTo-CurationLatestOrder -Items $selected
    $rows = New-Object Collections.Generic.List[object]
    foreach ($entry in $sorted) {
        $rows.Add((ConvertTo-CurationTrackRow -Index $index -Track $entry.Track -TrackId $entry.TrackId -Decision $entry.Latest -Assigned $entry.Assigned -DecisionText $entry.Text -InConflict $entry.InConflict))
    }
    return ,$rows.ToArray()
}

function Get-CurationCategoryList {
    # Categorias para o filtro, em ordem alfabética.
    param([Parameter(Mandatory)][AllowNull()]$Curation)
    if ($null -eq $Curation) { return ,@() }
    $rows = New-Object Collections.Generic.List[object]
    foreach ($category in (Get-CurationItems $Curation 'categorias')) { $rows.Add([pscustomobject]@{ Id = [string](Get-CurationField $category 'id'); Nome = [string](Get-CurationField $category 'nome') }) }
    $sorted = @($rows | Sort-Object -Property Nome)
    return ,$sorted
}

Export-ModuleMember -Function Get-CrivoUuidV5, Get-CrivoTrackId, ConvertTo-NormalizedSoundCloudUrl, Get-CurationSettings, Get-CrivoCurationFolder, Get-CrivoCurationPath, Write-CurationJsonAtomic, ConvertTo-CurationJson, Get-CrivoCuration, Save-CrivoCuration, Clear-CrivoCuration, Get-CurationResearchSummary, Get-CurationResearchTracks, Get-CurationAllTracks, Get-CurationCategoryList, Get-CurationTrackUrl
