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
# Leem a curadoria já carregada (Get-CrivoCuration) e não gravam nada. Tudo o que não depende dos
# filtros (linhas da tabela, texto de busca, URL, capa e ordem) é montado uma vez por curadoria;
# a cada tecla as consultas só percorrem listas prontas.

$script:CurationIndexSource = $null
$script:CurationIndex = $null
$script:CurationSearchCompare = [Globalization.CultureInfo]::InvariantCulture.CompareInfo
$script:CurationSearchOptions = [Globalization.CompareOptions]::IgnoreCase -bor [Globalization.CompareOptions]::IgnoreNonSpace
$script:CurationKeySeparator = [string][char]1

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

function Test-CurationCanonicalUrl {
    # Verdadeiro só para uma URL de faixa já normalizada (mesmas regras de ConvertTo-NormalizedSoundCloudUrl).
    # O formato canônico mais comum é conferido direto; qualquer outro passa pela normalização completa.
    param([string]$Url)
    if ($Url -cmatch '^https://soundcloud\.com/([A-Za-z0-9_-]+)/([A-Za-z0-9_-]+)$') {
        return -not ($script:SoundCloudReservedRoots -ccontains $Matches[1] -or $script:SoundCloudReservedSubpaths -ccontains $Matches[2])
    }
    $normalized = ConvertTo-NormalizedSoundCloudUrl -Url $Url
    return ($null -ne $normalized -and $normalized -ceq $Url)
}

function Get-CurationTrackUrl {
    # Só a URL normalizada de faixa (fontes.url). urlRecusada nunca é usada nem exibida.
    param($Track)
    foreach ($fonte in @(Get-CurationField $Track 'fontes')) {
        if ($null -eq $fonte) { continue }
        $url = [string](Get-CurationField $fonte 'url')
        if ([string]::IsNullOrWhiteSpace($url)) { continue }
        if (Test-CurationCanonicalUrl -Url $url) { return $url }
    }
    return $null
}

# --- Link efetivo da faixa ----------------------------------------------------------------
# Contorno temporário: o CuePoint do celular (MediaSession) pode gravar a faixa só com o URN, sem
# soundcloud_url. O CRIVO descobre o link pelo yt-dlp quando o usuário pede (CurationLinkResolver) e
# guarda o resultado em Curadoria\links-resolvidos.json, um dado do CRIVO fora do curadoria.json, que
# é reescrito a cada importação. Continua útil depois da correção no CuePoint, para as faixas antigas
# gravadas sem link. O backup do CuePoint continua só para leitura.

# \A e \z (não ^ e $) para recusar um "\n" no fim; [0-9] (não \d) para recusar dígitos Unicode.
$script:SoundCloudUrnPattern = '\Asoundcloud:tracks:([0-9]+)\z'

function Get-CurationTrackUrn {
    # URN de faixa do SoundCloud (soundcloud:tracks:<número>) de fontes, ou $null.
    param($Track)
    foreach ($fonte in @(Get-CurationField $Track 'fontes')) {
        if ($null -eq $fonte) { continue }
        $urn = [string](Get-CurationField $fonte 'urn')
        if ($urn -cmatch $script:SoundCloudUrnPattern) { return $urn }
    }
    return $null
}

function ConvertTo-SoundCloudApiTrackUrl {
    # soundcloud:tracks:123 → https://api.soundcloud.com/tracks/123 (endereço que o yt-dlp entende).
    param([AllowNull()][AllowEmptyString()][string]$Urn)
    if ($Urn -cmatch $script:SoundCloudUrnPattern) { return "https://api.soundcloud.com/tracks/$($Matches[1])" }
    return $null
}

function Get-CurationEffectiveLink {
    # Ponto único do "link efetivo da faixa" (ABRIR NO NAVEGADOR agora, download depois):
    #   1. a URL do CuePoint (fontes.url) sempre vence;
    #   2. sem ela, a URL resolvida pelo CRIVO para o URN (vale só enquanto soundcloud_url estiver vazio);
    #   3. sem as duas, o endereço derivado do URN, que serve só para download (não abre no navegador).
    # Track: a faixa da curadoria (com fontes) ou a linha da tabela (com Url e Urn).
    # ResolvedLinks: dicionário URN → URL (Get-CurationResolvedLinks); pode ser $null.
    param($Track, $ResolvedLinks = $null)
    $url = $null; $urn = $null
    if ($null -ne (Get-CurationField $Track 'fontes')) {
        $url = Get-CurationTrackUrl -Track $Track
        $urn = Get-CurationTrackUrn -Track $Track
    } elseif ($null -ne $Track) {
        $candidate = [string](Get-CurationField $Track 'Url')
        if (-not [string]::IsNullOrWhiteSpace($candidate) -and (Test-CurationCanonicalUrl -Url $candidate)) { $url = $candidate }
        $candidateUrn = [string](Get-CurationField $Track 'Urn')
        if ($candidateUrn -cmatch $script:SoundCloudUrnPattern) { $urn = $candidateUrn }
    }
    $origin = $null; $downloadUrl = $null
    if ($null -ne $url) { $origin = 'cuepoint' }
    elseif ($null -ne $urn) {
        $resolved = $null
        # O indexador devolve $null para chave ausente (Hashtable e Dictionary genérico).
        if ($null -ne $ResolvedLinks -and $ResolvedLinks -is [Collections.IDictionary]) { $resolved = [string]$ResolvedLinks[$urn] }
        if (-not [string]::IsNullOrWhiteSpace($resolved) -and (Test-CurationCanonicalUrl -Url $resolved)) { $url = $resolved; $origin = 'resolvida' }
        else { $downloadUrl = ConvertTo-SoundCloudApiTrackUrl -Urn $urn; $origin = 'urn' }
    }
    if ($null -ne $url) { $downloadUrl = $url }
    return [pscustomobject]@{ Url = $url; DownloadUrl = $downloadUrl; Urn = $urn; Origem = $origin }
}

function Get-CurationSafeCoverUrl {
    # A capa só é exibida a partir de um endereço https:// absoluto, sem usuário nem senha na URL.
    # Caminho de rede (UNC), file:, http: e endereço relativo viram "sem capa": exibir uma linha nunca
    # pode fazer o Windows abrir uma conexão de arquivos (SMB) com outro computador.
    param([AllowNull()]$Value)
    $text = [string]$Value
    if ([string]::IsNullOrWhiteSpace($text)) { return $null }
    $uri = $null
    if (-not [Uri]::TryCreate($text.Trim(), [UriKind]::Absolute, [ref]$uri)) { return $null }
    if ($uri.Scheme -cne 'https' -or $uri.IsFile -or $uri.IsUnc -or [string]::IsNullOrEmpty($uri.Host) -or -not [string]::IsNullOrEmpty($uri.UserInfo)) { return $null }
    return $uri.AbsoluteUri
}

function Get-CurationIndex {
    param([Parameter(Mandatory)]$Curation)
    if ($null -ne $script:CurationIndex -and [object]::ReferenceEquals($script:CurationIndexSource, $Curation)) { return $script:CurationIndex }
    # Os campos são lidos direto (dicionário em memória ou objeto lido do JSON). O modo estrito fica
    # desligado só neste escopo: campo ausente vira $null, sem uma chamada de função por campo.
    Set-StrictMode -Off
    $ordinal = [StringComparer]::Ordinal
    $researches = [Collections.Generic.Dictionary[string,object]]::new($ordinal)
    $researchNames = [Collections.Generic.Dictionary[string,string]]::new($ordinal)
    $archivedResearches = [Collections.Generic.HashSet[string]]::new($ordinal)
    foreach ($research in (Get-CurationItems $Curation 'pesquisas')) {
        if ($null -eq $research) { continue }
        $researchId = [string]$research.id
        $researches[$researchId] = $research; $researchNames[$researchId] = [string]$research.nome
        if ([bool]$research.arquivada) { [void]$archivedResearches.Add($researchId) }
    }
    $categoryNames = [Collections.Generic.Dictionary[string,string]]::new($ordinal)
    foreach ($category in (Get-CurationItems $Curation 'categorias')) { if ($null -ne $category) { $categoryNames[[string]$category.id] = [string]$category.nome } }
    # Dados de exibição de cada faixa, calculados uma vez: texto de busca, URL de faixa e capa segura.
    $tracks = [Collections.Generic.Dictionary[string,object]]::new($ordinal)
    $trackOrder = [Collections.Generic.List[string]]::new()
    $canonicalPattern = '^https://soundcloud\.com/([A-Za-z0-9_-]+)/([A-Za-z0-9_-]+)$'
    foreach ($track in (Get-CurationItems $Curation 'faixas')) {
        if ($null -eq $track) { continue }
        $trackId = [string]$track.id
        $url = $null
        foreach ($fonte in @($track.fontes)) {
            if ($null -eq $fonte) { continue }
            $candidate = [string]$fonte.url
            if ([string]::IsNullOrWhiteSpace($candidate)) { continue }
            if ($candidate -cmatch $canonicalPattern) { if (-not ($script:SoundCloudReservedRoots -ccontains $Matches[1] -or $script:SoundCloudReservedSubpaths -ccontains $Matches[2])) { $url = $candidate; break } }
            elseif (Test-CurationCanonicalUrl -Url $candidate) { $url = $candidate; break }
        }
        $urn = $null
        foreach ($fonte in @($track.fontes)) { if ($null -ne $fonte -and [string]$fonte.urn -cmatch $script:SoundCloudUrnPattern) { $urn = [string]$fonte.urn; break } }
        # Mesma regra de Get-CurationSafeCoverUrl, sem uma chamada de função por faixa.
        $cover = $null; $coverText = [string]$track.capa; $coverUri = $null
        if (-not [string]::IsNullOrWhiteSpace($coverText) -and [Uri]::TryCreate($coverText.Trim(), [UriKind]::Absolute, [ref]$coverUri) -and $coverUri.Scheme -ceq 'https' -and -not $coverUri.IsFile -and -not $coverUri.IsUnc -and -not [string]::IsNullOrEmpty($coverUri.Host) -and [string]::IsNullOrEmpty($coverUri.UserInfo)) { $cover = $coverUri.AbsoluteUri }
        $hasConflicts = $false
        foreach ($conflict in @($track.conflitos)) { if ($null -ne $conflict) { $hasConflicts = $true; break } }
        $title = [string]$track.titulo; $artist = [string]$track.artista
        if (-not $tracks.ContainsKey($trackId)) { $trackOrder.Add($trackId) }
        $tracks[$trackId] = [pscustomobject]@{ Id = $trackId; Titulo = $title; Artista = $artist; SearchText = "$title $artist"; Capa = $cover; Url = $url; Urn = $urn; Provisoria = [bool]$track.provisoria; HasConflicts = $hasConflicts }
    }
    # Decisões por pesquisa e por faixa; classificações (só de categorias existentes) por "pesquisa|faixa".
    $decisionsByResearch = [Collections.Generic.Dictionary[string,object]]::new($ordinal)
    $decisionsByTrack = [Collections.Generic.Dictionary[string,object]]::new($ordinal)
    foreach ($decision in (Get-CurationItems $Curation 'decisoes')) {
        if ($null -eq $decision) { continue }
        $entry = [pscustomobject]@{ ResearchId = [string]$decision.pesquisaId; TrackId = [string]$decision.faixaId; Approved = [bool]$decision.aprovada; InConflict = [bool]$decision.emConflito; DecidedAt = [string]$decision.atualizadoEm }
        if (-not $decisionsByResearch.ContainsKey($entry.ResearchId)) { $decisionsByResearch[$entry.ResearchId] = [Collections.Generic.List[object]]::new() }
        if (-not $decisionsByTrack.ContainsKey($entry.TrackId)) { $decisionsByTrack[$entry.TrackId] = [Collections.Generic.List[object]]::new() }
        $decisionsByResearch[$entry.ResearchId].Add($entry); $decisionsByTrack[$entry.TrackId].Add($entry)
    }
    $categoriesByResearchTrack = [Collections.Generic.Dictionary[string,object]]::new($ordinal)
    foreach ($link in (Get-CurationItems $Curation 'classificacoes')) {
        if ($null -eq $link) { continue }
        $categoryId = [string]$link.categoriaId
        if (-not $categoryNames.ContainsKey($categoryId)) { continue }
        $key = [string]$link.pesquisaId + '|' + [string]$link.faixaId
        if (-not $categoriesByResearchTrack.ContainsKey($key)) { $categoriesByResearchTrack[$key] = [Collections.Generic.HashSet[string]]::new($ordinal) }
        [void]$categoriesByResearchTrack[$key].Add($categoryId)
    }
    $script:CurationIndex = [pscustomobject]@{
        Researches = $researches; ResearchNames = $researchNames; ArchivedResearches = $archivedResearches; CategoryNames = $categoryNames; Tracks = $tracks; TrackOrder = $trackOrder
        DecisionsByResearch = $decisionsByResearch; DecisionsByTrack = $decisionsByTrack; CategoriesByResearchTrack = $categoriesByResearchTrack
        ResearchViews = ([Collections.Generic.Dictionary[string,object]]::new($ordinal)); AllViews = @{}
    }
    $script:CurationIndexSource = $Curation
    return $script:CurationIndex
}

function ConvertTo-CurationViewEntries {
    # Monta as linhas da tabela de uma lista já ordenada, num único laço (sem uma chamada de função por linha).
    param($Index, [object[]]$Items)
    $entries = [object[]]::new($Items.Length)
    $names = [Collections.Generic.List[string]]::new()
    $nameComparer = [StringComparer]::CurrentCultureIgnoreCase
    for ($i = 0; $i -lt $Items.Length; $i++) {
        $item = $Items[$i]; $info = $Index.Tracks[$item.TrackId]
        $categories = ''
        if ($null -ne $item.Assigned -and $item.Assigned.Count -gt 0) {
            $names.Clear(); foreach ($categoryId in $item.Assigned) { $names.Add($Index.CategoryNames[$categoryId]) }
            $names.Sort($nameComparer); $categories = $names -join ' • '
        }
        $conflict = $item.InConflict -or $info.HasConflicts
        $row = [pscustomobject]@{
            FaixaId = $info.Id
            Titulo = $info.Titulo
            Artista = $info.Artista
            Capa = $info.Capa
            Categorias = $categories
            Provisoria = $info.Provisoria
            ProvisoriaTexto = $(if ($info.Provisoria) { 'PROVISÓRIA' } else { '' })
            EmConflito = $conflict
            ConflitoTexto = $(if ($conflict) { 'EM CONFLITO' } else { '' })
            Decisao = $item.Text
            DecisaoEm = $item.DecidedAt
            Url = $info.Url
            Urn = $info.Urn
            Aquisicao = ''
        }
        $entries[$i] = [pscustomobject]@{ Row = $row; Tab = $item.Tab; CategorySets = $item.Sets; SearchText = $info.SearchText }
    }
    return ,$entries
}

function ConvertTo-CurationLatestOrder {
    # Decisão mais recente primeiro; empate pelo id da faixa; sem data no fim. Sempre comparação ordinal.
    # As chaves "data, faixa, posição" são ordenadas em ordem crescente e a lista é lida de trás para a
    # frente; cada grupo com a mesma data volta à ordem crescente de faixa. Assim nada é invertido caractere a caractere.
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Items)
    $count = $Items.Length
    $separator = $script:CurationKeySeparator
    $keys = [string[]]::new($count)
    for ($i = 0; $i -lt $count; $i++) {
        $date = [string]$Items[$i].DecidedAt
        $keys[$i] = '{0}{1}{2}{3}{2}{4:D9}' -f $(if ($date) { '1' } else { '0' }), $date, $separator, [string]$Items[$i].TrackId, $i
    }
    [Array]::Sort($keys, [StringComparer]::Ordinal)
    [Array]::Reverse($keys)
    $ordered = [object[]]::new($count)
    $start = 0
    while ($start -lt $count) {
        $group = $keys[$start].Substring(0, $keys[$start].IndexOf($separator) + 1)
        $end = $start
        while ($end + 1 -lt $count -and $keys[$end + 1].StartsWith($group, [StringComparison]::Ordinal)) { $end++ }
        for ($k = 0; $k -le $end - $start; $k++) { $key = $keys[$end - $k]; $ordered[$start + $k] = $Items[[int]$key.Substring($key.Length - 9)] }
        $start = $end + 1
    }
    return ,$ordered
}

function Get-CurationResearchView {
    # Linhas prontas de uma pesquisa, na ordem da decisão mais recente. Montadas na primeira consulta.
    param($Index, [string]$ResearchId)
    if ($Index.ResearchViews.ContainsKey($ResearchId)) { return ,$Index.ResearchViews[$ResearchId] }
    $selected = [Collections.Generic.List[object]]::new()
    if ($Index.DecisionsByResearch.ContainsKey($ResearchId)) {
        foreach ($decision in $Index.DecisionsByResearch[$ResearchId]) {
            if (-not $Index.Tracks.ContainsKey($decision.TrackId)) { continue }
            $assigned = $null; $key = $ResearchId + '|' + $decision.TrackId
            if ($Index.CategoriesByResearchTrack.ContainsKey($key)) { $assigned = $Index.CategoriesByResearchTrack[$key] }
            $text = if ($decision.Approved) { 'Aprovada' } else { 'Rejeitada' }
            $tab = if (-not $decision.Approved) { 'Rejeitadas' } elseif ($null -eq $assigned) { 'Pendentes' } else { 'Aprovadas' }
            $selected.Add([pscustomobject]@{ TrackId = $decision.TrackId; DecidedAt = $decision.DecidedAt; Text = $text; InConflict = $decision.InConflict; Tab = $tab; Assigned = $assigned; Sets = @(,$assigned) })
        }
    }
    $view = ConvertTo-CurationViewEntries -Index $Index -Items (ConvertTo-CurationLatestOrder -Items $selected.ToArray())
    $Index.ResearchViews[$ResearchId] = $view
    return ,$view
}

function Get-CurationAllView {
    # Todas as músicas com decisão em alguma pesquisa visível. Pesquisas arquivadas só contam (decisão,
    # categorias e ordem) com -IncludeArchived; sem decisão visível, a faixa não aparece.
    param($Index, [bool]$IncludeArchived)
    if ($Index.AllViews.ContainsKey($IncludeArchived)) { return ,$Index.AllViews[$IncludeArchived] }
    $selected = [Collections.Generic.List[object]]::new()
    foreach ($trackId in $Index.TrackOrder) {
        if (-not $Index.DecisionsByTrack.ContainsKey($trackId)) { continue }
        $latest = $null; $parts = [Collections.Generic.List[string]]::new(); $inConflict = $false
        $sets = [Collections.Generic.List[object]]::new()
        $union = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($decision in $Index.DecisionsByTrack[$trackId]) {
            if (-not $Index.Researches.ContainsKey($decision.ResearchId)) { continue }
            if (-not $IncludeArchived -and $Index.ArchivedResearches.Contains($decision.ResearchId)) { continue }
            $parts.Add(('{0}: {1}' -f $Index.ResearchNames[$decision.ResearchId], $(if ($decision.Approved) { 'aprovada' } else { 'rejeitada' })))
            if ($decision.InConflict) { $inConflict = $true }
            if ($null -eq $latest -or [string]::CompareOrdinal($decision.DecidedAt, $latest.DecidedAt) -gt 0) { $latest = $decision }
            $key = $decision.ResearchId + '|' + $trackId
            if ($Index.CategoriesByResearchTrack.ContainsKey($key)) { $set = $Index.CategoriesByResearchTrack[$key]; $sets.Add($set); $union.UnionWith($set) }
        }
        if ($null -eq $latest) { continue }
        $parts.Sort([StringComparer]::CurrentCultureIgnoreCase)
        $selected.Add([pscustomobject]@{ TrackId = $trackId; DecidedAt = $latest.DecidedAt; Text = ($parts -join ' • '); InConflict = $inConflict; Tab = 'Todas'; Assigned = $union; Sets = $sets.ToArray() })
    }
    $view = ConvertTo-CurationViewEntries -Index $Index -Items (ConvertTo-CurationLatestOrder -Items $selected.ToArray())
    $Index.AllViews[$IncludeArchived] = $view
    return ,$view
}

$script:CurationAcquisitionLabels = @{ nao_adquirida = 'NÃO ADQUIRIDA'; adquirida = 'ADQUIRIDA'; ausente = 'AUSENTE'; revisar = 'REVISAR' }

function Select-CurationViewRows {
    # Filtro a cada tecla: só percorre as linhas prontas. Com categorias marcadas, a faixa precisa ter
    # todas elas numa mesma pesquisa. Com -Acquisition (id da faixa -> status dos vínculos), a coluna
    # AQUISIÇÃO é preenchida; faixa fora do mapa não foi adquirida. -OnlyNotAcquired deixa só as faixas
    # sem arquivo utilizável: não adquiridas e ausentes.
    param([object[]]$View, [string]$Tab, [string[]]$CategoryIds, [string]$Search, $Acquisition, [switch]$OnlyNotAcquired)
    $wanted = @($CategoryIds | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $needle = if ([string]::IsNullOrWhiteSpace($Search)) { '' } else { $Search.Trim() }
    $compare = $script:CurationSearchCompare; $options = $script:CurationSearchOptions
    $labels = $script:CurationAcquisitionLabels
    $rows = [Collections.Generic.List[object]]::new()
    foreach ($entry in $View) {
        if ($Tab -and $entry.Tab -ne $Tab -and -not ($Tab -eq 'Aprovadas' -and $entry.Tab -eq 'Pendentes')) { continue }
        if ($wanted.Count) {
            $match = $false
            foreach ($set in $entry.CategorySets) {
                if ($null -eq $set) { continue }
                $all = $true; foreach ($categoryId in $wanted) { if (-not $set.Contains($categoryId)) { $all = $false; break } }
                if ($all) { $match = $true; break }
            }
            if (-not $match) { continue }
        }
        if ($needle -and $compare.IndexOf($entry.SearchText, $needle, $options) -lt 0) { continue }
        $row = $entry.Row
        if ($null -ne $Acquisition -or $OnlyNotAcquired) {
            $status = 'nao_adquirida'
            if ($null -ne $Acquisition -and $Acquisition.ContainsKey($row.FaixaId)) { $status = [string]$Acquisition[$row.FaixaId] }
            if ($OnlyNotAcquired -and $status -ne 'nao_adquirida' -and $status -ne 'ausente') { continue }
            $row.Aquisicao = $(if ($labels.ContainsKey($status)) { $labels[$status] } else { '' })
        } else { $row.Aquisicao = '' }
        $rows.Add($row)
    }
    return ,$rows.ToArray()
}

function Get-CurationResearchSummary {
    # Por pesquisa: aprovadas, rejeitadas e pendentes de classificação (aprovadas sem nenhuma
    # categoria naquela pesquisa). Arquivadas só com -IncludeArchived, sempre depois das ativas.
    param([Parameter(Mandatory)][AllowNull()]$Curation, [switch]$IncludeArchived)
    if ($null -eq $Curation) { return ,@() }
    $index = Get-CurationIndex -Curation $Curation
    $rows = [Collections.Generic.List[object]]::new()
    foreach ($research in (Get-CurationItems $Curation 'pesquisas')) {
        $archived = [bool](Get-CurationField $research 'arquivada')
        if ($archived -and -not $IncludeArchived) { continue }
        $researchId = [string](Get-CurationField $research 'id')
        $approved = 0; $rejected = 0; $pending = 0
        if ($index.DecisionsByResearch.ContainsKey($researchId)) {
            foreach ($decision in $index.DecisionsByResearch[$researchId]) {
                if (-not $decision.Approved) { $rejected++; continue }
                $approved++
                if (-not $index.CategoriesByResearchTrack.ContainsKey(('{0}|{1}' -f $researchId, $decision.TrackId))) { $pending++ }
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
        [string]$Search = '',
        $Acquisition = $null,
        [switch]$OnlyNotAcquired
    )
    if ($null -eq $Curation) { return ,@() }
    $index = Get-CurationIndex -Curation $Curation
    $view = Get-CurationResearchView -Index $index -ResearchId $ResearchId
    return ,(Select-CurationViewRows -View $view -Tab $Tab -CategoryIds $CategoryIds -Search $Search -Acquisition $Acquisition -OnlyNotAcquired:$OnlyNotAcquired)
}

function Get-CurationAllTracks {
    # Todas as músicas com decisão numa pesquisa visível, com a decisão de cada uma. Com -CategoryIds,
    # a faixa precisa ter todas as categorias marcadas numa mesma pesquisa visível.
    param(
        [Parameter(Mandatory)][AllowNull()]$Curation,
        [string[]]$CategoryIds = @(),
        [string]$Search = '',
        [switch]$IncludeArchived,
        $Acquisition = $null,
        [switch]$OnlyNotAcquired
    )
    if ($null -eq $Curation) { return ,@() }
    $index = Get-CurationIndex -Curation $Curation
    $view = Get-CurationAllView -Index $index -IncludeArchived ([bool]$IncludeArchived)
    return ,(Select-CurationViewRows -View $view -Tab '' -CategoryIds $CategoryIds -Search $Search -Acquisition $Acquisition -OnlyNotAcquired:$OnlyNotAcquired)
}

function Get-CurationCategoryList {
    # Categorias para o filtro, em ordem alfabética.
    param([Parameter(Mandatory)][AllowNull()]$Curation)
    if ($null -eq $Curation) { return ,@() }
    $rows = [Collections.Generic.List[object]]::new()
    foreach ($category in (Get-CurationItems $Curation 'categorias')) { $rows.Add([pscustomobject]@{ Id = [string](Get-CurationField $category 'id'); Nome = [string](Get-CurationField $category 'nome') }) }
    $sorted = @($rows | Sort-Object -Property Nome)
    return ,$sorted
}

# --- BAIXAR APROVADAS (FEAT 4) ------------------------------------------------------------
# As aprovadas de uma pesquisa viram pedidos da fila BAIXAR no mesmo formato do TrackRequest do
# Downloader.psm1, com a identidade da faixa junto. Nada é baixado aqui: só os pedidos são montados.

$script:CurationIdentityProperties = @('CurationTrackId', 'CurationResearchId', 'SoundCloudUrn', 'CurationSubfolder')
$script:CurationDownloadExclusionLabels = [ordered]@{
    ja_adquirida        = 'já adquirida'
    ja_na_fila          = 'já na fila'
    em_conflito         = 'decisão em conflito'
    provisoria_sem_link = 'provisória sem URL e sem URN'
    sem_link            = 'sem link do SoundCloud'
    nao_aprovada        = 'não aprovada nesta pesquisa'
}

function Get-CurationDownloadExclusionLabel {
    # Texto curto de cada motivo de exclusão, para a prévia.
    param([string]$Reason)
    if ($script:CurationDownloadExclusionLabels.Contains($Reason)) { return $script:CurationDownloadExclusionLabels[$Reason] }
    return $Reason
}

function Copy-CurationIdentity {
    # Copia a identidade da faixa da curadoria (id, pesquisa, URN e subpasta) de um item da fila para
    # o que o substitui (pedido -> download, fonte do Spotify -> download). Sem identidade, nada muda.
    param($From, $To)
    if ($null -eq $From -or $null -eq $To) { return }
    foreach ($name in $script:CurationIdentityProperties) {
        if ($null -eq $From.PSObject.Properties[$name]) { continue }
        $To | Add-Member -MemberType NoteProperty -Name $name -Value $From.$name -Force
    }
}

function Get-CurationOutputFolder {
    # Pasta de saída de um item da fila: a raiz de downloads ou, se o item veio de uma pesquisa com
    # subpasta, a subpasta dentro dela. A subpasta já é um nome seguro (ConvertTo-SafePathPart).
    param([Parameter(Mandatory)][string]$Root, $Item)
    if ($null -eq $Item -or $null -eq $Item.PSObject.Properties['CurationSubfolder']) { return $Root }
    $subfolder = [string]$Item.CurationSubfolder
    if ([string]::IsNullOrWhiteSpace($subfolder)) { return $Root }
    return Join-Path $Root $subfolder
}

function New-CurationDownloadRequests {
    # Pedidos da fila BAIXAR para as aprovadas de uma pesquisa. Com -CategoryIds, a faixa precisa ter
    # todas as categorias marcadas na pesquisa; com -TrackIds, só essas faixas entram.
    # O link de cada faixa vem de Get-CurationEffectiveLink (URL do CuePoint, senão a resolvida pelo
    # CRIVO, senão a derivada do URN). Exclusões, com o motivo: decisão em conflito, já adquirida
    # (-Acquisition: id -> status, adquirida ou revisar), já na fila (por CurationTrackId ou URL) e sem
    # link (provisória sem URL e sem URN). Devolve { Requests; Excluidas }.
    param(
        [Parameter(Mandatory)][AllowNull()]$Curation,
        [Parameter(Mandatory)][string]$ResearchId,
        [string[]]$CategoryIds = @(),
        [string[]]$TrackIds = @(),
        [string]$DownloadRoot = '',
        [AllowNull()][object[]]$Queue = @(),
        $Acquisition = $null,
        $ResolvedLinks = $null,
        $CurationSettings = $null
    )
    $requests = [Collections.Generic.List[object]]::new()
    $excluded = [Collections.Generic.List[object]]::new()
    $result = [pscustomobject]@{ Requests = $requests; Excluidas = $excluded }
    if ($null -eq $Curation) { return $result }
    if ($null -eq $CurationSettings) { $CurationSettings = Get-CurationSettings }
    $index = Get-CurationIndex -Curation $Curation
    $researchName = ''
    if ($index.ResearchNames.ContainsKey($ResearchId)) { $researchName = [string]$index.ResearchNames[$ResearchId] }
    $subfolder = ''
    if ([bool]$CurationSettings.SubpastaPorPesquisa) { $subfolder = ConvertTo-SafePathPart -Value $researchName -Fallback 'Pesquisa' }
    $outputFolder = $DownloadRoot
    if (-not [string]::IsNullOrWhiteSpace($DownloadRoot) -and $subfolder) { $outputFolder = Join-Path $DownloadRoot $subfolder }

    # Decisão em conflito nesta pesquisa (a de outras pesquisas não impede o download aqui).
    $ordinal = [StringComparer]::Ordinal
    $conflicting = [Collections.Generic.HashSet[string]]::new($ordinal)
    if ($index.DecisionsByResearch.ContainsKey($ResearchId)) {
        foreach ($decision in $index.DecisionsByResearch[$ResearchId]) { if ($decision.InConflict) { [void]$conflicting.Add($decision.TrackId) } }
    }

    # O que já está na fila: ids da curadoria e URLs de faixa (normalizadas, para pegar também um link colado).
    $queuedIds = [Collections.Generic.HashSet[string]]::new($ordinal)
    $queuedUrls = [Collections.Generic.HashSet[string]]::new($ordinal)
    foreach ($queued in @($Queue)) {
        if ($null -eq $queued) { continue }
        if ($null -ne $queued.PSObject.Properties['CurationTrackId'] -and -not [string]::IsNullOrWhiteSpace([string]$queued.CurationTrackId)) { [void]$queuedIds.Add([string]$queued.CurationTrackId) }
        foreach ($name in @('Url', 'DownloadUrl')) {
            if ($null -eq $queued.PSObject.Properties[$name]) { continue }
            $text = [string]$queued.$name
            if ([string]::IsNullOrWhiteSpace($text)) { continue }
            [void]$queuedUrls.Add($text)
            $normalized = ConvertTo-NormalizedSoundCloudUrl -Url $text
            if ($null -ne $normalized) { [void]$queuedUrls.Add($normalized) }
        }
    }

    $wanted = @($CategoryIds | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $onlyTracks = $null
    $requestedIds = @($TrackIds | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($requestedIds.Count) { $onlyTracks = [Collections.Generic.HashSet[string]]::new([string[]]$requestedIds, $ordinal) }
    $seen = [Collections.Generic.HashSet[string]]::new($ordinal)

    # As linhas prontas da pesquisa (decisão mais recente primeiro) são só lidas, nunca alteradas.
    foreach ($entry in (Get-CurationResearchView -Index $index -ResearchId $ResearchId)) {
        if ($entry.Tab -ne 'Aprovadas' -and $entry.Tab -ne 'Pendentes') { continue }
        $row = $entry.Row
        $trackId = [string]$row.FaixaId
        if ($null -ne $onlyTracks -and -not $onlyTracks.Contains($trackId)) { continue }
        if ($wanted.Count) {
            $match = $false
            foreach ($set in $entry.CategorySets) {
                if ($null -eq $set) { continue }
                $all = $true; foreach ($categoryId in $wanted) { if (-not $set.Contains($categoryId)) { $all = $false; break } }
                if ($all) { $match = $true; break }
            }
            if (-not $match) { continue }
        }
        [void]$seen.Add($trackId)
        $reason = $null
        $link = Get-CurationEffectiveLink -Track $row -ResolvedLinks $ResolvedLinks
        $status = 'nao_adquirida'
        if ($null -ne $Acquisition -and $Acquisition.ContainsKey($trackId)) { $status = [string]$Acquisition[$trackId] }
        if ($conflicting.Contains($trackId)) { $reason = 'em_conflito' }
        elseif ($status -eq 'adquirida' -or $status -eq 'revisar') { $reason = 'ja_adquirida' }
        elseif ($queuedIds.Contains($trackId) -or ($null -ne $link.Url -and $queuedUrls.Contains($link.Url)) -or ($null -ne $link.DownloadUrl -and $queuedUrls.Contains($link.DownloadUrl))) { $reason = 'ja_na_fila' }
        elseif ($null -eq $link.DownloadUrl) { $reason = $(if ($row.Provisoria) { 'provisoria_sem_link' } else { 'sem_link' }) }
        if ($reason) { $excluded.Add([pscustomobject]@{ TrackId = $trackId; Motivo = $reason }); continue }
        $requests.Add([pscustomobject]@{
            Kind = 'TrackRequest'; IsSelected = $true
            Title = [string]$row.Titulo; Artist = [string]$row.Artista; Source = 'soundcloud.com'; Duration = ''
            Thumbnail = $(if ($row.Capa) { [string]$row.Capa } else { '' })
            Url = $(if ($link.Url) { [string]$link.Url } else { '' }); DownloadUrl = [string]$link.DownloadUrl
            Quality = 'MP3 320 kbps'; QualityCode = '320'; Status = 'Pronto'; Progress = ''; ProgressValue = 0
            Detail = $(if ($researchName) { "Da pesquisa $researchName" } else { 'Da pesquisa' }); Process = $null; OutputFolder = $outputFolder
            CurationTrackId = $trackId; CurationResearchId = $ResearchId; SoundCloudUrn = $(if ($link.Urn) { [string]$link.Urn } else { '' }); CurationSubfolder = $subfolder
        })
        # A mesma faixa (ou o mesmo link) não entra duas vezes no mesmo lote.
        [void]$queuedIds.Add($trackId)
        if ($link.Url) { [void]$queuedUrls.Add([string]$link.Url) }
        [void]$queuedUrls.Add([string]$link.DownloadUrl)
    }
    # Linhas destacadas que não estão entre as aprovadas desta pesquisa (com as categorias marcadas).
    if ($null -ne $onlyTracks) {
        foreach ($trackId in $requestedIds) { if (-not $seen.Contains($trackId)) { [void]$seen.Add($trackId); $excluded.Add([pscustomobject]@{ TrackId = $trackId; Motivo = 'nao_aprovada' }) } }
    }
    return $result
}

# --- GERAR PLAYLIST (FEAT 5) --------------------------------------------------------------
# As faixas de uma origem (pesquisa, pesquisa + categoria, categoria em todas as pesquisas ou playlist
# do CuePoint), na mesma ordem do CuePoint (sourceTrackIds e compareItems em data/playlists.ts), e os
# arquivos vinculados a elas no formato que Export-TracksM3U8 e Write-RekordboxPlaylistDirect esperam.
# Toda comparação de chave é ordinal (unidade de código UTF-16, como o "<" do JavaScript), nunca pela
# cultura. Nada é gravado aqui além do reparo de vínculo que a conferência já faz.

$script:CurationPlaylistSources = @('Research', 'ResearchCategory', 'Category', 'Playlist')
$script:CurationPlaylistMissingLabels = [ordered]@{
    nao_adquirida    = 'não adquirida'
    arquivo_ausente  = 'arquivo ausente'
    vinculo_revisar  = 'vínculo a revisar'
    arquivo_repetido = 'mesmo arquivo de outra música da lista'
}

function Get-CurationPlaylistMissingLabel {
    # Texto curto de cada motivo de faltante, para o resultado.
    param([string]$Reason)
    if ($script:CurationPlaylistMissingLabels.Contains($Reason)) { return $script:CurationPlaylistMissingLabels[$Reason] }
    return $Reason
}

function ConvertTo-CurationSortText {
    # Data ISO do CuePoint como texto (o JSON pode ter virado [datetime] em algum caminho de leitura).
    param($Value)
    if ($null -eq $Value) { return '' }
    if ($Value -is [datetime]) { return $Value.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffZ', [Globalization.CultureInfo]::InvariantCulture) }
    return [string]$Value
}

function Get-CurationOrdinalOrder {
    # Ordena registros por uma lista de chaves de texto, comparadas uma a uma de forma ordinal. As chaves
    # viram um texto só, separadas por U+0000 (menor que qualquer caractere, então uma chave que é prefixo
    # de outra fica antes, como no JavaScript); a posição original desempata (ordenação estável).
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Items, [Parameter(Mandatory)][scriptblock]$Keys)
    $count = $Items.Length
    if ($count -lt 2) { return ,@($Items) }
    $separator = [string][char]0
    $sortKeys = [string[]]::new($count)
    $positions = [int[]]::new($count)
    for ($i = 0; $i -lt $count; $i++) {
        $parts = @(& $Keys $Items[$i]) | ForEach-Object { ([string]$_).Replace($separator, '') }
        $sortKeys[$i] = ($parts -join $separator) + $separator + $i.ToString('D10', [Globalization.CultureInfo]::InvariantCulture)
        $positions[$i] = $i
    }
    [Array]::Sort($sortKeys, $positions, [StringComparer]::Ordinal)
    $sorted = [object[]]::new($count)
    for ($i = 0; $i -lt $count; $i++) { $sorted[$i] = $Items[$positions[$i]] }
    return ,$sorted
}

function Get-CurationPlaylistTrackIds {
    # Ids das faixas de uma origem, na ordem do CuePoint:
    #   Research          aprovadas da pesquisa, pela data de criação da decisão (empate: id da decisão);
    #   ResearchCategory  as mesmas aprovadas, só as classificadas na categoria nesta pesquisa;
    #   Category          faixas classificadas na categoria em qualquer pesquisa, pela data da classificação
    #                     (aprovação não é exigida, como no CuePoint);
    #   Playlist          itens da playlist do CuePoint por posição e depois pelo id do item.
    # Sem repetição; uma provisória mesclada já chega pela definitiva (importação).
    param(
        [Parameter(Mandatory)][AllowNull()]$Curation,
        [Parameter(Mandatory)][ValidateSet('Research', 'ResearchCategory', 'Category', 'Playlist')][string]$Source,
        [string]$ResearchId = '',
        [string]$CategoryId = '',
        [string]$PlaylistId = ''
    )
    if ($null -eq $Curation) { return ,[string[]]@() }
    if ($Source -in @('Research', 'ResearchCategory') -and [string]::IsNullOrWhiteSpace($ResearchId)) { throw 'Escolha uma pesquisa para gerar a playlist.' }
    if ($Source -in @('ResearchCategory', 'Category') -and [string]::IsNullOrWhiteSpace($CategoryId)) { throw 'Escolha uma categoria para gerar a playlist.' }
    if ($Source -eq 'Playlist' -and [string]::IsNullOrWhiteSpace($PlaylistId)) { throw 'Escolha uma playlist do CuePoint.' }
    $ordinal = [StringComparer]::Ordinal
    $known = [Collections.Generic.HashSet[string]]::new($ordinal)
    foreach ($track in (Get-CurationItems $Curation 'faixas')) { if ($null -ne $track) { [void]$known.Add([string](Get-CurationField $track 'id')) } }

    $candidates = [Collections.Generic.List[string]]::new()
    if ($Source -eq 'Playlist') {
        $items = @((Get-CurationItems $Curation 'itensPlaylist') | Where-Object { $null -ne $_ -and [string](Get-CurationField $_ 'playlistId') -ceq $PlaylistId })
        foreach ($item in (Get-CurationOrdinalOrder -Items $items -Keys { param($r) [string](Get-CurationField $r 'posicao'); [string](Get-CurationField $r 'id') })) { $candidates.Add([string](Get-CurationField $item 'faixaId')) }
    } else {
        $approved = [Collections.Generic.List[string]]::new()
        if ($Source -ne 'Category') {
            $decisions = @((Get-CurationItems $Curation 'decisoes') | Where-Object { $null -ne $_ -and [string](Get-CurationField $_ 'pesquisaId') -ceq $ResearchId -and [bool](Get-CurationField $_ 'aprovada') })
            foreach ($decision in (Get-CurationOrdinalOrder -Items $decisions -Keys { param($r) ConvertTo-CurationSortText (Get-CurationField $r 'criadoEm'); [string](Get-CurationField $r 'id') })) { $approved.Add([string](Get-CurationField $decision 'faixaId')) }
        }
        if ($Source -eq 'Research') { $candidates.AddRange($approved) }
        else {
            $links = @((Get-CurationItems $Curation 'classificacoes') | Where-Object { $null -ne $_ -and [string](Get-CurationField $_ 'categoriaId') -ceq $CategoryId -and ($Source -eq 'Category' -or [string](Get-CurationField $_ 'pesquisaId') -ceq $ResearchId) })
            $withCategory = [Collections.Generic.List[string]]::new()
            $withCategorySet = [Collections.Generic.HashSet[string]]::new($ordinal)
            foreach ($link in (Get-CurationOrdinalOrder -Items $links -Keys { param($r) ConvertTo-CurationSortText (Get-CurationField $r 'criadoEm'); [string](Get-CurationField $r 'id') })) {
                $trackId = [string](Get-CurationField $link 'faixaId')
                if ($withCategorySet.Add($trackId)) { $withCategory.Add($trackId) }
            }
            if ($Source -eq 'Category') { $candidates.AddRange($withCategory) }
            else { foreach ($trackId in $approved) { if ($withCategorySet.Contains($trackId)) { $candidates.Add($trackId) } } }
        }
    }
    $seen = [Collections.Generic.HashSet[string]]::new($ordinal)
    $ids = [Collections.Generic.List[string]]::new()
    foreach ($trackId in $candidates) { if ($known.Contains($trackId) -and $seen.Add($trackId)) { $ids.Add($trackId) } }
    return ,$ids.ToArray()
}

function Get-CurationPlaylistName {
    # Nome provisório da playlist (D7): ModeloNomePlaylist com {PESQUISA} e, quando há categoria,
    # SufixoCategoria com {CATEGORIA}. Categoria em todas as pesquisas usa "Todas as pesquisas" no
    # lugar da pesquisa; uma playlist do CuePoint usa o nome dela.
    param(
        [Parameter(Mandatory)][AllowNull()]$Curation,
        [Parameter(Mandatory)][ValidateSet('Research', 'ResearchCategory', 'Category', 'Playlist')][string]$Source,
        [string]$ResearchId = '',
        [string]$CategoryId = '',
        [string]$PlaylistId = '',
        $CurationSettings = $null
    )
    if ($null -eq $CurationSettings) { $CurationSettings = Get-CurationSettings }
    $template = [string]$CurationSettings.ModeloNomePlaylist
    if ([string]::IsNullOrWhiteSpace($template)) { $template = 'CuePoint — {PESQUISA}' }
    $suffix = [string]$CurationSettings.SufixoCategoria
    $researchName = ''; $categoryName = ''; $playlistName = ''
    foreach ($research in (Get-CurationItems $Curation 'pesquisas')) { if ([string](Get-CurationField $research 'id') -ceq $ResearchId) { $researchName = [string](Get-CurationField $research 'nome'); break } }
    foreach ($category in (Get-CurationItems $Curation 'categorias')) { if ([string](Get-CurationField $category 'id') -ceq $CategoryId) { $categoryName = [string](Get-CurationField $category 'nome'); break } }
    foreach ($playlist in (Get-CurationItems $Curation 'playlists')) { if ([string](Get-CurationField $playlist 'id') -ceq $PlaylistId) { $playlistName = [string](Get-CurationField $playlist 'nome'); break } }
    $main = switch ($Source) { 'Category' { 'Todas as pesquisas' } 'Playlist' { $playlistName } default { $researchName } }
    $name = $template.Replace('{PESQUISA}', $main).Replace('{CATEGORIA}', $(if ($Source -in @('ResearchCategory', 'Category')) { $categoryName } else { '' }))
    if ($Source -in @('ResearchCategory', 'Category') -and -not $template.Contains('{CATEGORIA}')) { $name += $suffix.Replace('{CATEGORIA}', $categoryName) }
    $name = ([regex]::Replace($name, '\s+', ' ')).Trim()
    if ([string]::IsNullOrWhiteSpace($name)) { $name = 'CuePoint' }
    return $name
}

function Import-CurationPlaylistDependencies {
    # CurationLinks importa este módulo; por isso ele (e o Metadata) só é carregado na hora de resolver
    # os arquivos, se quem chamou ainda não o tiver carregado.
    if (-not (Get-Command -Name 'Get-CurationAcquisitionMap' -ErrorAction SilentlyContinue)) { Import-Module (Join-Path $PSScriptRoot 'CurationLinks.psm1') }
    if (-not (Get-Command -Name 'Get-AudioMetadata' -ErrorAction SilentlyContinue)) { Import-Module (Join-Path $PSScriptRoot 'Metadata.psm1') }
}

function Get-CurationPlaylistClassification {
    # Regra única de quem entra (usada pelo resultado e pela prévia, para as duas contarem igual):
    # só entra a faixa ADQUIRIDA com o arquivo presente. Vínculo a revisar (confiança baixa) nunca entra,
    # nem reserva o arquivo: na disputa pelo mesmo arquivo a dona é sempre a ADQUIRIDA, seja qual for a
    # ordem. Duas ADQUIRIDAS no mesmo arquivo: a primeira entra, a segunda fica como arquivo_repetido.
    # Devolve um registro por id (na ordem recebida): TrackId, Status, File (FileInfo ou $null) e Motivo
    # ($null quando entra).
    param([Parameter(Mandatory)][AllowEmptyCollection()][string[]]$TrackIds)
    $entries = [Collections.Generic.List[object]]::new()
    if (-not $TrackIds.Count) { return ,$entries.ToArray() }
    Import-CurationPlaylistDependencies
    $acquisition = Get-CurationAcquisitionMap
    $links = Get-CurationLinks
    $usedPaths = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($trackId in $TrackIds) {
        if ([string]::IsNullOrWhiteSpace($trackId)) { continue }
        $status = 'nao_adquirida'
        if ($acquisition.ContainsKey($trackId)) { $status = [string]$acquisition[$trackId] }
        $file = $null
        if ($status -eq 'adquirida') {
            $path = ''
            if ($links.ContainsKey($trackId) -and $null -ne $links[$trackId] -and $links[$trackId].ContainsKey('caminho')) { $path = [string]$links[$trackId]['caminho'] }
            if (-not [string]::IsNullOrWhiteSpace($path)) {
                try { $candidate = [IO.FileInfo]::new([IO.Path]::GetFullPath($path)); if ($candidate.Exists) { $file = $candidate } } catch { $file = $null }
            }
        }
        $reason = $null
        if ($status -eq 'revisar') { $reason = 'vinculo_revisar' }
        elseif ($status -ne 'adquirida' -and $status -ne 'ausente') { $reason = 'nao_adquirida' }
        elseif ($null -eq $file) { $reason = 'arquivo_ausente' }
        elseif (-not $usedPaths.Add($file.FullName)) { $reason = 'arquivo_repetido' }
        if ($reason) { $file = $null }
        $entries.Add([pscustomobject]@{ TrackId = $trackId; Status = $status; File = $file; Motivo = $reason })
    }
    return ,$entries.ToArray()
}

function Measure-CurationPlaylistFiles {
    # Contagem da prévia do diálogo, com a mesma regra do resultado (sem ler as tags dos arquivos).
    param([Parameter(Mandatory)][AllowEmptyCollection()][string[]]$TrackIds)
    $entries = Get-CurationPlaylistClassification -TrackIds $TrackIds
    $withFile = @($entries | Where-Object { $null -eq $_.Motivo }).Count
    return [pscustomobject]@{ Total = $entries.Length; ComArquivo = $withFile; Faltantes = ($entries.Length - $withFile) }
}

function Get-CurationPlaylistFileName {
    # Nome do arquivo M3U8 da playlist. Quando o nome precisa mudar para virar nome de arquivo (caractere
    # proibido, espaço repetido, corte em 80), ganha um sufixo curto e fixo tirado do nome original
    # (8 primeiros hexadecimais do SHA-256 em UTF-8): nomes diferentes não caem no mesmo arquivo, e gerar
    # de novo a mesma playlist reescreve o mesmo arquivo. No Windows o nome não diferencia maiúsculas:
    # se na pasta já existe um arquivo com o mesmo nome em outra caixa, o sufixo também entra.
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Name, [string]$Folder = '')
    $safe = ConvertTo-SafePathPart -Value $Name -Fallback 'CuePoint'
    $fileName = $safe + '.m3u8'
    $altered = -not ($safe -ceq $Name)
    if (-not $altered -and -not [string]::IsNullOrWhiteSpace($Folder)) {
        try {
            $existing = Join-Path $Folder $fileName
            if ([IO.File]::Exists($existing)) {
                $onDisk = @([IO.DirectoryInfo]::new($Folder).GetFiles($fileName) | Where-Object { $_.Name -ieq $fileName })
                if ($onDisk.Count -and -not ($onDisk[0].Name -ceq $fileName)) { $altered = $true }
            }
        } catch { $altered = $true }
    }
    if (-not $altered) { return $fileName }
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $hash = $sha.ComputeHash([Text.UTF8Encoding]::new($false).GetBytes($Name)) } finally { $sha.Dispose() }
    $suffix = (-join ($hash[0..3] | ForEach-Object { $_.ToString('x2') }))
    return "$safe [$suffix].m3u8"
}

function Resolve-CurationPlaylistFiles {
    # Arquivos vinculados às faixas, na ordem recebida. A conferência é a mesma do Test-CurationLink
    # (arquivo sumido procurado no histórico do CRIVO e reparado), feita de uma vez para a lista inteira;
    # quem entra segue Get-CurationPlaylistClassification (só ADQUIRIDA com arquivo presente).
    # Devolve { Tracks; Faltantes }:
    #   Tracks    FullName, Title, Artist, Album, Genre, Year, Bpm, Key, Bitrate e SampleRate lidos do arquivo
    #             (Get-AudioMetadata); sem título ou artista no arquivo, valem os da curadoria;
    #   Faltantes TrackId, Titulo, Artista e Motivo (nao_adquirida, arquivo_ausente, vinculo_revisar ou
    #             arquivo_repetido).
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$TrackIds,
        [AllowNull()]$Curation = $null,
        $Settings = $null
    )
    $tracks = [Collections.Generic.List[object]]::new()
    $missing = [Collections.Generic.List[object]]::new()
    $result = [pscustomobject]@{ Tracks = $tracks; Faltantes = $missing }
    if (-not $TrackIds.Count) { return $result }
    Import-CurationPlaylistDependencies
    if ($null -eq $Settings -or $null -eq $Settings.PSObject.Properties['GenreAliases']) { $Settings = [pscustomobject]@{ GenreAliases = [pscustomobject]@{} } }
    $ordinal = [StringComparer]::Ordinal
    $info = [Collections.Generic.Dictionary[string,object]]::new($ordinal)
    foreach ($track in (Get-CurationItems $Curation 'faixas')) { if ($null -ne $track) { $info[[string](Get-CurationField $track 'id')] = $track } }
    foreach ($entry in (Get-CurationPlaylistClassification -TrackIds $TrackIds)) {
        $trackId = [string]$entry.TrackId; $status = [string]$entry.Status; $file = $entry.File
        $curated = $null; if ($info.ContainsKey($trackId)) { $curated = $info[$trackId] }
        $curatedTitle = [string](Get-CurationField $curated 'titulo'); $curatedArtist = [string](Get-CurationField $curated 'artista')
        if ($entry.Motivo) { $missing.Add([pscustomobject]@{ TrackId = $trackId; Titulo = $curatedTitle; Artista = $curatedArtist; Motivo = [string]$entry.Motivo }); continue }
        $metadata = Get-AudioMetadata -File $file -Settings $Settings
        $title = [string]$metadata.Title
        if (-not [bool]$metadata.HasTitleMetadata -and -not [string]::IsNullOrWhiteSpace($curatedTitle)) { $title = $curatedTitle }
        $artist = [string]$metadata.Artist
        if ([string]::IsNullOrWhiteSpace($artist)) { $artist = $curatedArtist }
        $tracks.Add([pscustomobject]@{
            FullName = $file.FullName; Title = $title; Artist = $artist; Album = [string]$metadata.Album; Genre = [string]$metadata.Genre; Year = [string]$metadata.Year
            Bpm = $metadata.Bpm; Key = [string]$metadata.Key; Bitrate = $metadata.Bitrate; SampleRate = $metadata.SampleRate
            CurationTrackId = $trackId; Aquisicao = $status
        })
    }
    return $result
}

Export-ModuleMember -Function Get-CrivoUuidV5, Get-CrivoTrackId, ConvertTo-NormalizedSoundCloudUrl, Get-CurationSettings, Get-CrivoCurationFolder, Get-CrivoCurationPath, Write-CurationJsonAtomic, ConvertTo-CurationJson, Get-CrivoCuration, Save-CrivoCuration, Clear-CrivoCuration, Get-CurationResearchSummary, Get-CurationResearchTracks, Get-CurationAllTracks, Get-CurationCategoryList, Get-CurationTrackUrl, Get-CurationSafeCoverUrl, Get-CurationTrackUrn, ConvertTo-SoundCloudApiTrackUrl, Get-CurationEffectiveLink, New-CurationDownloadRequests, Copy-CurationIdentity, Get-CurationOutputFolder, Get-CurationDownloadExclusionLabel, Get-CurationPlaylistTrackIds, Resolve-CurationPlaylistFiles, Measure-CurationPlaylistFiles, Get-CurationPlaylistFileName, Get-CurationPlaylistName, Get-CurationPlaylistMissingLabel
