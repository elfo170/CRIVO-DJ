Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'Common.psm1')
Import-Module (Join-Path $PSScriptRoot 'History.psm1')
Import-Module (Join-Path $PSScriptRoot 'Curation.psm1')

# Leitura somente leitura do backup `cuepoint-backup` v1. Nada é escrito no CuePoint nem no backup.
$script:CuePointBackupFormat = 'cuepoint-backup'
$script:CuePointBackupVersion = 1
$script:CuePointEntityTypes = @('track','research','decision','category','track_category','playlist','playlist_track')
# Mesma lista de REFERENCES do backup.ts do CuePoint: tipo, campo, tipo referenciado, aceita null.
$script:CuePointReferences = @(
    @('decision','track_id','track',$false),
    @('decision','research_id','research',$false),
    @('track_category','track_id','track',$false),
    @('track_category','research_id','research',$false),
    @('track_category','category_id','category',$false),
    @('playlist','research_id','research',$true),
    @('playlist','category_id','category',$true),
    @('playlist_track','playlist_id','playlist',$false),
    @('playlist_track','track_id','track',$false),
    @('track','merged_into','track',$true)
)

function Get-CuePointValue {
    param($Record, [Parameter(Mandatory)][string]$Key)
    # A vírgula preserva listas vazias ou de um item, que o pipeline desembrulharia.
    if ($Record -is [Collections.IDictionary] -and ([Collections.IDictionary]$Record).Contains($Key)) { return ,$Record[$Key] }
    return $null
}

function Get-CuePointSerializer {
    Add-Type -AssemblyName System.Web.Extensions
    $serializer = New-Object System.Web.Script.Serialization.JavaScriptSerializer
    $serializer.MaxJsonLength = [int]::MaxValue
    $serializer.RecursionLimit = 100
    return $serializer
}

function Find-CuePointBackup {
    # O cuepoint-backup-*.json mais novo nas PastasBackup; arquivos temporários são ignorados.
    param([string[]]$Folders, $Settings)
    if (-not $Folders) { $Folders = @((Get-CurationSettings -Settings $Settings).PastasBackup) }
    $candidates = New-Object Collections.Generic.List[IO.FileInfo]
    foreach ($folder in $Folders) {
        if ([string]::IsNullOrWhiteSpace($folder)) { continue }
        $expanded = [Environment]::ExpandEnvironmentVariables($folder)
        if (-not (Test-Path -LiteralPath $expanded -PathType Container)) { continue }
        foreach ($file in @(Get-ChildItem -LiteralPath $expanded -Filter 'cuepoint-backup-*.json' -File -ErrorAction SilentlyContinue)) {
            if ($file.Extension -ne '.json' -or $file.Name -match '\.tmp') { continue }
            $candidates.Add($file)
        }
    }
    if ($candidates.Count -eq 0) { return $null }
    $newest = $null
    foreach ($file in $candidates) {
        if ($null -eq $newest -or $file.LastWriteTimeUtc -gt $newest.LastWriteTimeUtc -or
            ($file.LastWriteTimeUtc -eq $newest.LastWriteTimeUtc -and [StringComparer]::Ordinal.Compare($file.Name, $newest.Name) -gt 0)) { $newest = $file }
    }
    return $newest
}

function Read-CuePointBackup {
    # Lê em UTF-8 e valida formato, versão, as 7 tabelas, ids únicos e referências obrigatórias.
    param([Parameter(Mandatory)][string]$Path)
    # Só o nome do arquivo: o caminho completo traria o nome do usuário do Windows.
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw ('O backup do CuePoint não foi encontrado: {0}' -f [IO.Path]::GetFileName($Path)) }
    $bytes = [IO.File]::ReadAllBytes($Path)
    try { $text = [Text.UTF8Encoding]::new($false, $true).GetString($bytes) }
    catch { throw 'O arquivo não está em UTF-8 e não parece um backup do CuePoint.' }
    if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
    try { $backup = (Get-CuePointSerializer).DeserializeObject($text) }
    catch { throw 'O arquivo não é um JSON válido (pode estar truncado).' }
    if ($backup -isnot [Collections.IDictionary]) { throw 'Arquivo de backup inválido.' }
    if ((Get-CuePointValue $backup 'format') -cne $script:CuePointBackupFormat) { throw 'Não é um backup do CuePoint.' }
    $version = Get-CuePointValue $backup 'version'
    if (-not ($version -is [int] -and $version -eq $script:CuePointBackupVersion)) { throw "Versão de backup não suportada: $version." }
    $userId = Get-CuePointValue $backup 'user_id'
    if ($userId -isnot [string] -or [string]::IsNullOrWhiteSpace($userId)) { throw 'Backup sem o usuário (user_id).' }
    $data = Get-CuePointValue $backup 'data'
    $entities = Get-CuePointValue $data 'entities'
    if ($entities -isnot [Collections.IDictionary] -or (Get-CuePointValue $data 'ops') -isnot [Array]) { throw 'Backup incompleto.' }

    $ids = @{}
    foreach ($type in $script:CuePointEntityTypes) {
        $records = Get-CuePointValue $entities $type
        if ($records -isnot [Array]) { throw "Backup sem a tabela $type." }
        $set = New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
        foreach ($record in $records) {
            # Nos laços, o indexador do dicionário (que devolve $null para chave ausente) é
            # dezenas de vezes mais rápido que chamar uma função por campo.
            if ($record -isnot [Collections.IDictionary]) { throw "Registro inválido em $type." }
            $id = $record['id']
            if ($id -isnot [string] -or [string]::IsNullOrWhiteSpace($id)) { throw "Registro inválido em $type." }
            if (-not $set.Add($id)) { throw "Id duplicado em ${type}: $id." }
        }
        $ids[$type] = $set
    }
    foreach ($reference in $script:CuePointReferences) {
        $type, $field, $target, $nullable = $reference
        foreach ($record in $entities[$type]) {
            $value = $record[$field]
            if ($null -eq $value -and $nullable) { continue }
            if ($value -isnot [string] -or -not $ids[$target].Contains($value)) {
                throw "Referência quebrada: $type.$field → $target $value."
            }
        }
    }
    return $backup
}

function Get-CuePointConflictFields {
    # Campos de `_c` cujos candidatos têm valores diferentes. Candidatos iguais não são conflito.
    param($Record, $Serializer)
    $result = New-Object Collections.Generic.List[string]
    $candidatesByField = Get-CuePointValue $Record '_c'
    if ($candidatesByField -isnot [Collections.IDictionary]) { return ,$result.ToArray() }
    foreach ($field in @($candidatesByField.Keys)) {
        $distinct = New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
        foreach ($candidate in @($candidatesByField[$field])) { [void]$distinct.Add($Serializer.Serialize((Get-CuePointValue $candidate 'value'))) }
        if ($distinct.Count -gt 1) { $result.Add([string]$field) }
    }
    $result.Sort([StringComparer]::Ordinal)
    return ,$result.ToArray()
}

function ConvertTo-CrivoCuration {
    # Normaliza o backup já validado por Read-CuePointBackup para o modelo próprio do CRIVO.
    # Descarta tombstones, registros de outro usuário, ops, `_v` e `_c`; resolve provisórias
    # com merged_into. Os laços usam o indexador do dicionário: chamar funções por campo
    # deixaria backups grandes lentos demais.
    param([Parameter(Mandatory)]$Backup, [string]$SourcePath = '', [datetime]$ImportedAt = (Get-Date))
    $serializer = Get-CuePointSerializer
    $ordinal = [StringComparer]::Ordinal
    $userId = [string]$Backup['user_id']
    $entities = $Backup['data']['entities']
    $stats = [ordered]@{ Excluidos = 0; OutroUsuario = 0; Mescladas = 0; CiclosMesclagem = 0; ReferenciasDescartadas = 0; DecisoesDuplicadas = 0; UrlsRecusadas = 0 }

    foreach ($type in $script:CuePointEntityTypes) {
        foreach ($record in $entities[$type]) { if ($null -ne $record['deleted_at']) { $stats.Excluidos++ } }
    }

    $liveTracks = New-Object 'Collections.Generic.Dictionary[string,object]' ($ordinal)
    foreach ($track in $entities['track']) { if ($null -eq $track['deleted_at']) { $liveTracks[[string]$track['id']] = $track } }

    # Resolve merged_into uma vez por faixa viva. Destino ausente ou excluído: a provisória
    # continua valendo por si. Ciclo: nenhuma faixa do ciclo é tratada como mesclada.
    $resolved = New-Object 'Collections.Generic.Dictionary[string,string]' ($ordinal)
    foreach ($trackId in @($liveTracks.Keys)) {
        $visited = New-Object 'Collections.Generic.HashSet[string]' ($ordinal)
        $current = $trackId
        while ($true) {
            [void]$visited.Add($current)
            $next = $liveTracks[$current]['merged_into']
            if ($null -eq $next -or -not $liveTracks.ContainsKey([string]$next)) { $resolved[$trackId] = $current; break }
            if ($visited.Contains([string]$next)) { $resolved[$trackId] = $trackId; $stats.CiclosMesclagem++; break }
            $current = [string]$next
        }
    }

    $researchIds = New-Object 'Collections.Generic.HashSet[string]' ($ordinal)
    $pesquisas = New-Object Collections.Generic.List[object]
    foreach ($research in $entities['research']) {
        if ($null -ne $research['deleted_at']) { continue }
        if ([string]$research['user_id'] -cne $userId) { $stats.OutroUsuario++; continue }
        [void]$researchIds.Add([string]$research['id'])
        $pesquisas.Add([ordered]@{ id = [string]$research['id']; origem = 'cuepoint'; nome = [string]$research['name']; descricao = [string]$research['description']; arquivada = [bool]$research['archived']; criadoEm = $research['created_at']; atualizadoEm = $research['updated_at'] })
    }

    $categoryIds = New-Object 'Collections.Generic.HashSet[string]' ($ordinal)
    $categorias = New-Object Collections.Generic.List[object]
    foreach ($category in $entities['category']) {
        if ($null -ne $category['deleted_at']) { continue }
        if ([string]$category['user_id'] -cne $userId) { $stats.OutroUsuario++; continue }
        [void]$categoryIds.Add([string]$category['id'])
        $categorias.Add([ordered]@{ id = [string]$category['id']; origem = 'cuepoint'; nome = [string]$category['name']; descricao = [string]$category['description']; criadoEm = $category['created_at']; atualizadoEm = $category['updated_at'] })
    }

    $usedTracks = New-Object 'Collections.Generic.HashSet[string]' ($ordinal)

    # Decisões: uma por (faixa, pesquisa). Se a mesclagem deixar duas, vale a mais recente
    # e, com valores diferentes, a decisão fica marcada em conflito.
    $decisionByKey = New-Object 'Collections.Generic.Dictionary[string,object]' ($ordinal)
    $decisionOrder = New-Object Collections.Generic.List[string]
    foreach ($decision in $entities['decision']) {
        if ($null -ne $decision['deleted_at']) { continue }
        if ([string]$decision['user_id'] -cne $userId) { $stats.OutroUsuario++; continue }
        $sourceTrack = [string]$decision['track_id']
        $researchId = [string]$decision['research_id']
        if (-not $resolved.ContainsKey($sourceTrack) -or -not $researchIds.Contains($researchId)) { $stats.ReferenciasDescartadas++; continue }
        $trackId = $resolved[$sourceTrack]
        $inConflict = $false
        if ($null -ne $decision['_c']) { $conflictFields = Get-CuePointConflictFields -Record $decision -Serializer $serializer; $inConflict = $conflictFields.Count -gt 0 }
        $item = [ordered]@{ id = [string]$decision['id']; origem = 'cuepoint'; faixaId = $trackId; pesquisaId = $researchId; aprovada = [bool]$decision['decision']; dispositivo = $decision['device_source']; emConflito = $inConflict; criadoEm = $decision['created_at']; atualizadoEm = $decision['updated_at'] }
        $key = "$trackId|$researchId"
        if ($decisionByKey.ContainsKey($key)) {
            $stats.DecisoesDuplicadas++
            $previous = $decisionByKey[$key]
            # O conflito de qualquer uma das duas (valores diferentes ou _c divergente) é mantido.
            $inConflict = $inConflict -or $previous.emConflito -or ($previous.aprovada -ne $item.aprovada)
            $newer = $ordinal.Compare([string]$item.atualizadoEm, [string]$previous.atualizadoEm)
            if ($newer -lt 0 -or ($newer -eq 0 -and $ordinal.Compare($item.id, $previous.id) -lt 0)) { $item = $previous }
            if ($inConflict) { $item.emConflito = $true }
            $decisionByKey[$key] = $item
        } else {
            $decisionByKey[$key] = $item
            $decisionOrder.Add($key)
        }
    }
    $decisoes = New-Object Collections.Generic.List[object]
    foreach ($key in $decisionOrder) { $decisoes.Add($decisionByKey[$key]); [void]$usedTracks.Add($decisionByKey[$key].faixaId) }

    # Classificações e itens de playlist seguem o registro pai, já filtrado por usuário; se o pai
    # não foi importado (excluído ou de outro usuário), contam como referência descartada.
    $classificacoes = New-Object Collections.Generic.List[object]
    $classificationKeys = New-Object 'Collections.Generic.HashSet[string]' ($ordinal)
    foreach ($link in $entities['track_category']) {
        if ($null -ne $link['deleted_at']) { continue }
        $researchId = [string]$link['research_id']
        $categoryId = [string]$link['category_id']
        if (-not $researchIds.Contains($researchId) -or -not $categoryIds.Contains($categoryId)) { $stats.ReferenciasDescartadas++; continue }
        $sourceTrack = [string]$link['track_id']
        if (-not $resolved.ContainsKey($sourceTrack)) { $stats.ReferenciasDescartadas++; continue }
        $trackId = $resolved[$sourceTrack]
        if (-not $classificationKeys.Add("$trackId|$researchId|$categoryId")) { continue }
        $classificacoes.Add([ordered]@{ id = [string]$link['id']; origem = 'cuepoint'; faixaId = $trackId; pesquisaId = $researchId; categoriaId = $categoryId; criadoEm = $link['created_at']; atualizadoEm = $link['updated_at'] })
        [void]$usedTracks.Add($trackId)
    }

    $playlistIds = New-Object 'Collections.Generic.HashSet[string]' ($ordinal)
    $playlists = New-Object Collections.Generic.List[object]
    foreach ($playlist in $entities['playlist']) {
        if ($null -ne $playlist['deleted_at']) { continue }
        if ([string]$playlist['user_id'] -cne $userId) { $stats.OutroUsuario++; continue }
        $researchId = $playlist['research_id']
        $categoryId = $playlist['category_id']
        if ($null -ne $researchId -and -not $researchIds.Contains([string]$researchId)) { $researchId = $null; $stats.ReferenciasDescartadas++ }
        if ($null -ne $categoryId -and -not $categoryIds.Contains([string]$categoryId)) { $categoryId = $null; $stats.ReferenciasDescartadas++ }
        [void]$playlistIds.Add([string]$playlist['id'])
        $playlists.Add([ordered]@{ id = [string]$playlist['id']; origem = 'cuepoint'; nome = [string]$playlist['name']; descricao = [string]$playlist['description']; pesquisaId = $researchId; categoriaId = $categoryId; playlistExternaId = $playlist['external_playlist_id']; criadoEm = $playlist['created_at']; atualizadoEm = $playlist['updated_at'] })
    }

    # Uma faixa aparece uma vez por playlist; após a mesclagem fica a de menor posição (ordinal).
    $itemByKey = New-Object 'Collections.Generic.Dictionary[string,object]' ($ordinal)
    $itemOrder = New-Object Collections.Generic.List[string]
    foreach ($entry in $entities['playlist_track']) {
        if ($null -ne $entry['deleted_at']) { continue }
        $playlistId = [string]$entry['playlist_id']
        if (-not $playlistIds.Contains($playlistId)) { $stats.ReferenciasDescartadas++; continue }
        $sourceTrack = [string]$entry['track_id']
        if (-not $resolved.ContainsKey($sourceTrack)) { $stats.ReferenciasDescartadas++; continue }
        $trackId = $resolved[$sourceTrack]
        $item = [ordered]@{ id = [string]$entry['id']; origem = 'cuepoint'; playlistId = $playlistId; faixaId = $trackId; posicao = [string]$entry['position']; criadoEm = $entry['created_at']; atualizadoEm = $entry['updated_at'] }
        $key = "$playlistId|$trackId"
        if ($itemByKey.ContainsKey($key)) {
            $previous = $itemByKey[$key]
            $order = $ordinal.Compare($item.posicao, $previous.posicao)
            if ($order -lt 0 -or ($order -eq 0 -and $ordinal.Compare($item.id, $previous.id) -lt 0)) { $itemByKey[$key] = $item }
        } else { $itemByKey[$key] = $item; $itemOrder.Add($key) }
    }
    $itensPlaylist = New-Object Collections.Generic.List[object]
    foreach ($key in $itemOrder) { $itensPlaylist.Add($itemByKey[$key]); [void]$usedTracks.Add($itemByKey[$key].faixaId) }

    # Faixas: só as definitivas usadas por registros do usuário, com as provisórias mescladas nelas.
    $mergedInto = New-Object 'Collections.Generic.Dictionary[string,object]' ($ordinal)
    foreach ($trackId in @($resolved.Keys)) {
        $target = $resolved[$trackId]
        if ($target -cne $trackId) {
            $stats.Mescladas++
            if (-not $mergedInto.ContainsKey($target)) { $mergedInto[$target] = New-Object Collections.Generic.List[string] }
            $mergedInto[$target].Add($trackId)
        }
    }
    $faixas = New-Object Collections.Generic.List[object]
    foreach ($track in $entities['track']) {
        $trackId = [string]$track['id']
        if (-not $usedTracks.Contains($trackId)) { continue }
        $urn = $track['soundcloud_urn']
        $rawUrl = [string]$track['soundcloud_url']
        $platformId = $null
        if ($urn -is [string] -and $urn -match '^soundcloud:tracks:(\d+)$') { $platformId = $Matches[1] } else { $urn = $null }
        # Só a URL normalizada de faixa serve para baixar. Uma URL recusada (set, likes, outro
        # domínio) fica em urlRecusada, apenas como registro, e nunca vira url.
        $url = ConvertTo-NormalizedSoundCloudUrl -Url $rawUrl
        $rejectedUrl = $null
        if ($null -eq $url -and -not [string]::IsNullOrWhiteSpace($rawUrl)) { $rejectedUrl = $rawUrl; $stats.UrlsRecusadas++ }
        $fontes = @()
        if ($null -ne $urn -or $null -ne $url -or $null -ne $rejectedUrl) { $fontes = @([ordered]@{ plataforma = 'soundcloud'; id = $platformId; urn = $urn; url = $url; urlRecusada = $rejectedUrl }) }
        $merged = @()
        if ($mergedInto.ContainsKey($trackId)) { $list = $mergedInto[$trackId]; $list.Sort($ordinal); $merged = $list.ToArray() }
        $conflicts = @()
        if ($null -ne $track['_c']) { $conflicts = Get-CuePointConflictFields -Record $track -Serializer $serializer }
        $faixas.Add([ordered]@{
            id = $trackId; origem = 'cuepoint'
            titulo = [string]$track['title']; artista = [string]$track['artist']
            capa = $track['artwork_url']; origemMetadados = $track['metadata_source']
            fontes = $fontes; provisoria = ($null -eq $urn); mescladas = $merged; conflitos = $conflicts
            criadoEm = $track['created_at']; atualizadoEm = $track['updated_at']
        })
    }

    $declaredCounts = [ordered]@{}
    $counts = $Backup['counts']
    if ($counts -is [Collections.IDictionary]) { foreach ($key in $counts.Keys) { $declaredCounts[[string]$key] = $counts[$key] } }

    $curation = [ordered]@{
        versao = 1
        importacao = [ordered]@{
            arquivo = $SourcePath
            criadoEm = $Backup['created_at']
            deviceId = $Backup['device_id']
            userId = $userId
            contagens = $declaredCounts
            sha256Declarado = $Backup['sha256']
            importadoEm = $ImportedAt.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffZ', [Globalization.CultureInfo]::InvariantCulture)
            integridadeConferida = $false
        }
        pesquisas = $pesquisas.ToArray()
        faixas = $faixas.ToArray()
        decisoes = $decisoes.ToArray()
        categorias = $categorias.ToArray()
        classificacoes = $classificacoes.ToArray()
        playlists = $playlists.ToArray()
        itensPlaylist = $itensPlaylist.ToArray()
    }
    return [pscustomobject]@{ Curation = $curation; Stats = [pscustomobject]$stats }
}

function Get-CuePointImportSummary {
    param([Parameter(Mandatory)]$Curation, $Stats)
    $approved = @($Curation.decisoes | Where-Object { $_.aprovada }).Count
    return [pscustomobject]@{
        Pesquisas = @($Curation.pesquisas).Count
        PesquisasArquivadas = @($Curation.pesquisas | Where-Object { $_.arquivada }).Count
        Faixas = @($Curation.faixas).Count
        Provisorias = @($Curation.faixas | Where-Object { $_.provisoria }).Count
        FaixasComConflito = @($Curation.faixas | Where-Object { @($_.conflitos).Count -gt 0 }).Count
        Decisoes = @($Curation.decisoes).Count
        Aprovadas = $approved
        Rejeitadas = @($Curation.decisoes).Count - $approved
        DecisoesEmConflito = @($Curation.decisoes | Where-Object { $_.emConflito }).Count
        Categorias = @($Curation.categorias).Count
        Classificacoes = @($Curation.classificacoes).Count
        Playlists = @($Curation.playlists).Count
        ItensPlaylist = @($Curation.itensPlaylist).Count
        Descartados = $Stats
    }
}

function Import-CuePointBackup {
    # Lê, valida, normaliza e grava curadoria.json. Se a validação falhar, nada é gravado.
    param([string]$Path, $Settings)
    if ([string]::IsNullOrWhiteSpace($Path)) {
        $found = Find-CuePointBackup -Settings $Settings
        if ($null -eq $found) { throw 'Nenhum backup do CuePoint foi encontrado nas pastas configuradas. Faça um backup no CuePoint ou escolha o arquivo.' }
        $Path = $found.FullName
    }
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $backup = Read-CuePointBackup -Path $Path
    $converted = ConvertTo-CrivoCuration -Backup $backup -SourcePath ([IO.Path]::GetFullPath($Path))
    $savedPath = Save-CrivoCuration -Curation $converted.Curation
    $clock.Stop()
    $summary = Get-CuePointImportSummary -Curation $converted.Curation -Stats $converted.Stats
    $summary | Add-Member -NotePropertyName Arquivo -NotePropertyValue $savedPath
    $summary | Add-Member -NotePropertyName DuracaoMs -NotePropertyValue $clock.ElapsedMilliseconds
    # Só contagens no log: títulos, nomes e URLs nunca entram no diagnóstico exportado.
    try { Write-AppLog -Message ("Curadoria importada do CuePoint: {0} pesquisa(s), {1} faixa(s), {2} decisão(ões), {3} categoria(s), {4} playlist(s) em {5} ms." -f $summary.Pesquisas, $summary.Faixas, $summary.Decisoes, $summary.Categorias, $summary.Playlists, $summary.DuracaoMs) } catch {}
    return $summary
}

Export-ModuleMember -Function Find-CuePointBackup, Read-CuePointBackup, ConvertTo-CrivoCuration, Get-CuePointImportSummary, Import-CuePointBackup
