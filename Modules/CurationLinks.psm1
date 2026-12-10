Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'Common.psm1')
Import-Module (Join-Path $PSScriptRoot 'History.psm1')
Import-Module (Join-Path $PSScriptRoot 'Curation.psm1')

# Registro faixa pesquisada -> arquivo local (vinculos.json, na pasta Curadoria).
# Só este arquivo é gravado: arquivos de áudio são apenas lidos (tamanho e SHA-256).
# Um vínculo nunca é apagado sozinho; só pela ação DESVINCULAR do usuário.

$script:CurationLinksVersion = 1
$script:LinkFollowResults = @('Copied', 'Moved', 'Renamed', 'DuplicateSkipped')
$script:LinkUndoResults = @('Copied', 'Moved', 'Renamed')

function Get-CurationLinksPath {
    return Join-Path (Get-CrivoCurationFolder) 'vinculos.json'
}

function New-CurationLinkSerializer {
    Add-Type -AssemblyName System.Web.Extensions
    $serializer = New-Object System.Web.Script.Serialization.JavaScriptSerializer
    $serializer.MaxJsonLength = [int]::MaxValue
    $serializer.RecursionLimit = 100
    return $serializer
}

function Get-CurationFullPath {
    param([AllowNull()][string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return '' }
    try { return [IO.Path]::GetFullPath($Path) } catch { return '' }
}

function Read-CurationLinkStore {
    # Sem arquivo: nenhum vínculo. Arquivo ilegível: erro, para nunca ser confundido com "sem vínculos"
    # (a próxima gravação apagaria todos). Só vinculos.json é lido; um .tmp que sobrou de uma gravação
    # interrompida é ignorado.
    $store = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $path = Get-CurationLinksPath
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return ,$store }
    $data = $null
    try { $data = (New-CurationLinkSerializer).DeserializeObject([IO.File]::ReadAllText($path, [Text.UTF8Encoding]::new($false, $true))) } catch { $data = $null }
    if ($data -isnot [Collections.Generic.IDictionary[string,object]] -or -not $data.ContainsKey('vinculos') -or $data['vinculos'] -isnot [Collections.Generic.IDictionary[string,object]]) {
        throw 'Os vínculos de arquivos estão ilegíveis ou corrompidos. Nada foi alterado; feche o CRIVO e confira o arquivo vinculos.json na pasta Curadoria.'
    }
    foreach ($entry in $data['vinculos'].GetEnumerator()) {
        if ($entry.Value -is [Collections.Generic.IDictionary[string,object]]) { $store[[string]$entry.Key] = $entry.Value }
    }
    return ,$store
}

function Save-CurationLinkStore {
    param([Parameter(Mandatory)]$Store)
    $links = [ordered]@{}
    $keys = [string[]]@($Store.Keys); [Array]::Sort($keys, [StringComparer]::Ordinal)
    foreach ($key in $keys) { $links[$key] = $Store[$key] }
    $json = (New-CurationLinkSerializer).Serialize([ordered]@{ versao = $script:CurationLinksVersion; vinculos = $links })
    Write-CurationJsonAtomic -Path (Get-CurationLinksPath) -Json $json
}

function Add-CurationLinkHistory {
    param([Parameter(Mandatory)]$Link, [Parameter(Mandatory)][string]$Event, [string]$Path, [string]$Detail, $PreviousLink)
    $entries = [Collections.Generic.List[object]]::new()
    if ($Link.ContainsKey('historico') -and $null -ne $Link['historico']) { foreach ($old in @($Link['historico'])) { $entries.Add($old) } }
    $entry = [ordered]@{ em = (Get-Date).ToString('o'); evento = $Event; caminho = $Path }
    if ($Detail) { $entry['detalhe'] = $Detail }
    if ($null -ne $PreviousLink) { $entry['vinculoAnterior'] = $PreviousLink }
    $entries.Add($entry)
    $Link['historico'] = $entries.ToArray()
}

function Get-CurationLinkValue {
    param($Link, [string]$Name)
    if ($null -ne $Link -and $Link.ContainsKey($Name)) { return $Link[$Name] }
    return $null
}

function Get-CurationLinks {
    # Todos os vínculos: dicionário id da faixa -> registro.
    return ,(Read-CurationLinkStore)
}

function Get-CurationLink {
    param([Parameter(Mandatory)][string]$TrackId)
    $store = Read-CurationLinkStore
    if ($store.ContainsKey($TrackId)) { return $store[$TrackId] }
    return $null
}

function Set-CurationLink {
    # Vincula a faixa a um arquivo existente. Calcula tamanho e SHA-256 (só leitura do áudio).
    param(
        [Parameter(Mandatory)][string]$TrackId,
        [Parameter(Mandatory)][string]$Path,
        [ValidateSet('download', 'manual')][string]$Method = 'manual',
        [ValidateSet('alta', 'baixa')][string]$Confidence = 'alta',
        [string]$AudioSource = '',
        [string]$SourceUrl = ''
    )
    if ([string]::IsNullOrWhiteSpace($TrackId)) { throw 'A faixa do vínculo não foi informada.' }
    $fullPath = Get-CurationFullPath $Path
    if (-not $fullPath -or -not [IO.File]::Exists($fullPath)) { throw 'O arquivo escolhido não existe mais. Nada foi vinculado.' }
    # Só uma URL de faixa normalizada é guardada como origem; qualquer outra é descartada.
    $url = $null
    if (-not [string]::IsNullOrWhiteSpace($SourceUrl)) { $normalized = ConvertTo-NormalizedSoundCloudUrl -Url $SourceUrl; if ($null -ne $normalized -and $normalized -ceq $SourceUrl) { $url = $SourceUrl } }
    $hash = (Get-FileHash -LiteralPath $fullPath -Algorithm SHA256).Hash
    $size = ([IO.FileInfo]::new($fullPath)).Length
    $store = Read-CurationLinkStore
    $now = (Get-Date).ToString('o')
    $link = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $link['criadoEm'] = $now; $link['historico'] = @()
    if ($store.ContainsKey($TrackId)) {
        $previous = $store[$TrackId]
        $link['criadoEm'] = [string](Get-CurationLinkValue $previous 'criadoEm')
        $link['historico'] = @(Get-CurationLinkValue $previous 'historico' | Where-Object { $null -ne $_ })
    }
    $link['caminho'] = $fullPath; $link['tamanho'] = $size; $link['sha256'] = $hash
    $link['metodo'] = $Method; $link['confianca'] = $Confidence
    $link['fonteAudio'] = $(if ([string]::IsNullOrWhiteSpace($AudioSource)) { $null } else { $AudioSource })
    $link['urlOrigem'] = $url; $link['atualizadoEm'] = $now
    Add-CurationLinkHistory -Link $link -Event 'vinculado' -Path $fullPath -Detail $Method
    $store[$TrackId] = $link
    Save-CurationLinkStore -Store $store
    return $link
}

function Test-CurationPathLinkedToOther {
    # $true se o arquivo já está vinculado a uma faixa diferente de -TrackId.
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$TrackId)
    $fullPath = Get-CurationFullPath $Path
    if (-not $fullPath) { return $false }
    $byPath = Get-CurationLinksByPath -Store (Read-CurationLinkStore)
    if (-not $byPath.ContainsKey($fullPath)) { return $false }
    return (@($byPath[$fullPath] | Where-Object { $_ -cne $TrackId }).Count -gt 0)
}

function Register-CurationDownload {
    # Download da fila BAIXAR que veio de uma pesquisa (FEAT 4): quando chega a Concluido com o arquivo
    # final, vincula a faixa a ele. Confiança baixa se o áudio veio da busca alternativa (FallbackAttempted),
    # se o arquivo foi achado pelo título ou se já pertence a outra faixa; senão alta. Cada item é tentado uma vez: CurationLinked marca o sucesso e CurationLinkFailed a falha,
    # para a fila não repetir a gravação a cada ciclo. Erros sobem para quem chamou (que registra no log).
    # Devolve $true só quando o vínculo foi gravado agora.
    param([Parameter(Mandatory)]$Item)
    $trackId = ''
    if ($null -ne $Item.PSObject.Properties['CurationTrackId']) { $trackId = [string]$Item.CurationTrackId }
    if ([string]::IsNullOrWhiteSpace($trackId)) { return $false }
    if ($null -eq $Item.PSObject.Properties['Status'] -or [string]$Item.Status -ne 'Concluido') { return $false }
    if ($null -ne $Item.PSObject.Properties['CurationLinked'] -and [bool]$Item.CurationLinked) { return $false }
    if ($null -ne $Item.PSObject.Properties['CurationLinkFailed'] -and [bool]$Item.CurationLinkFailed) { return $false }
    $path = ''
    if ($null -ne $Item.PSObject.Properties['FinalPath']) { $path = [string]$Item.FinalPath }
    if ([string]::IsNullOrWhiteSpace($path)) { return $false }
    $fallback = ($null -ne $Item.PSObject.Properties['FallbackAttempted'] -and [bool]$Item.FallbackAttempted)
    # Confiança alta só quando o arquivo é com certeza desta faixa. Fica baixa (REVISAR) se o arquivo foi
    # achado pelo título (FileMatchedByName: o yt-dlp não confirmou o caminho) ou se o mesmo arquivo já
    # está vinculado a outra faixa. Nesse caso o vínculo da outra faixa não é alterado: o usuário decide.
    $byName = ($null -ne $Item.PSObject.Properties['FileMatchedByName'] -and [bool]$Item.FileMatchedByName)
    $sharedPath = Test-CurationPathLinkedToOther -Path $path -TrackId $trackId
    $sourceUrl = ''
    if ($null -ne $Item.PSObject.Properties['Url']) { $sourceUrl = [string]$Item.Url }
    $Item | Add-Member -MemberType NoteProperty -Name CurationLinkFailed -Value $true -Force
    [void](Set-CurationLink -TrackId $trackId -Path $path -Method download -Confidence $(if ($fallback -or $byName -or $sharedPath) { 'baixa' } else { 'alta' }) -AudioSource $(if ($fallback) { 'busca alternativa' } else { 'soundcloud' }) -SourceUrl $sourceUrl)
    $Item | Add-Member -MemberType NoteProperty -Name CurationLinkFailed -Value $false -Force
    $Item | Add-Member -MemberType NoteProperty -Name CurationLinked -Value $true -Force
    return $true
}

function Remove-CurationLink {
    # Só por ação do usuário (DESVINCULAR). O arquivo de áudio não é tocado.
    param([Parameter(Mandatory)][string]$TrackId)
    $store = Read-CurationLinkStore
    if (-not $store.ContainsKey($TrackId)) { return $false }
    [void]$store.Remove($TrackId)
    Save-CurationLinkStore -Store $store
    return $true
}

function Get-CurationLinksByPath {
    param([Parameter(Mandatory)]$Store)
    $byPath = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($trackId in $Store.Keys) {
        $path = Get-CurationFullPath ([string](Get-CurationLinkValue $Store[$trackId] 'caminho'))
        if (-not $path) { continue }
        if (-not $byPath.ContainsKey($path)) { $byPath[$path] = [Collections.Generic.List[string]]::new() }
        $byPath[$path].Add($trackId)
    }
    return ,$byPath
}

function Get-CurationOperationValue {
    param($Item, [string]$Name)
    if ($null -eq $Item) { return $null }
    if ($Item -is [Collections.IDictionary]) { if (([Collections.IDictionary]$Item).Contains($Name)) { return $Item[$Name] }; return $null }
    if ($Item.PSObject.Properties[$Name]) { return $Item.$Name }
    return $null
}

function Update-CurationLinksFromOperation {
    # Depois de organizar: o vínculo cujo arquivo era a origem passa a apontar para o destino.
    # No modo copiar, aponta para a cópia organizada (D5). Devolve quantos vínculos mudaram.
    param([Parameter(Mandatory)]$Operation)
    $store = Read-CurationLinkStore
    if ($store.Count -eq 0) { return 0 }
    $byPath = Get-CurationLinksByPath -Store $store
    $operationId = [string](Get-CurationOperationValue $Operation 'Id')
    $changed = 0
    foreach ($item in @(Get-CurationOperationValue $Operation 'Items')) {
        if ($null -eq $item) { continue }
        if ([string](Get-CurationOperationValue $item 'Result') -notin $script:LinkFollowResults) { continue }
        $source = Get-CurationFullPath ([string](Get-CurationOperationValue $item 'Source'))
        $destination = Get-CurationFullPath ([string](Get-CurationOperationValue $item 'Destination'))
        if (-not $source -or -not $destination -or -not $byPath.ContainsKey($source) -or -not [IO.File]::Exists($destination)) { continue }
        foreach ($trackId in $byPath[$source]) {
            $link = $store[$trackId]
            $link['caminho'] = $destination; $link['tamanho'] = ([IO.FileInfo]::new($destination)).Length; $link['atualizadoEm'] = (Get-Date).ToString('o')
            Add-CurationLinkHistory -Link $link -Event 'organizado' -Path $destination -Detail $operationId
            $changed++
        }
    }
    if ($changed) { Save-CurationLinkStore -Store $store }
    return $changed
}

$script:LinkPathEvents = @('vinculado', 'organizado', 'reparado', 'desfeito')

function Test-CurationLinkMovedBy {
    # O último evento que mudou o caminho do vínculo o levou a este destino por esta operação:
    # "organizado" com o id dela, ou "reparado" (o histórico reencontrou o arquivo) neste destino.
    # Um vínculo que já apontava para o destino antes da organização tem "vinculado" como último evento.
    param($Link, [string]$OperationId, [string]$Destination)
    $entries = @(Get-CurationLinkValue $Link 'historico')
    for ($i = $entries.Count - 1; $i -ge 0; $i--) {
        $entry = $entries[$i]
        if ($entry -isnot [Collections.IDictionary]) { continue }
        $event = [string]$entry['evento']
        if ($event -notin $script:LinkPathEvents) { continue }
        if ($event -eq 'organizado') { return ($OperationId -and [string]$entry['detalhe'] -ceq $OperationId) }
        if ($event -eq 'reparado') { return [string]::Equals((Get-CurationFullPath ([string]$entry['caminho'])), $Destination, [StringComparison]::OrdinalIgnoreCase) }
        return $false
    }
    return $false
}

function Update-CurationLinksFromUndo {
    # Depois de desfazer: os itens desfeitos voltam do destino para a origem. Só volta o vínculo que
    # esta operação levou ao destino (ou que o reparo pelo histórico levou até ele); um vínculo que já
    # apontava para o arquivo do destino antes da organização fica onde está.
    param([Parameter(Mandatory)]$Operation)
    $store = Read-CurationLinkStore
    if ($store.Count -eq 0) { return 0 }
    $byPath = Get-CurationLinksByPath -Store $store
    $operationId = [string](Get-CurationOperationValue $Operation 'Id')
    $changed = 0
    foreach ($item in @(Get-CurationOperationValue $Operation 'Items')) {
        if ($null -eq $item) { continue }
        $result = [string](Get-CurationOperationValue $item 'Result')
        $undone = ($result -in $script:LinkUndoResults -and -not [string]::IsNullOrWhiteSpace([string](Get-CurationOperationValue $item 'UndoneAt'))) -or $result -eq 'DuplicateSkipped'
        if (-not $undone) { continue }
        $source = Get-CurationFullPath ([string](Get-CurationOperationValue $item 'Source'))
        $destination = Get-CurationFullPath ([string](Get-CurationOperationValue $item 'Destination'))
        if (-not $source -or -not $destination -or -not $byPath.ContainsKey($destination) -or -not [IO.File]::Exists($source)) { continue }
        foreach ($trackId in $byPath[$destination]) {
            $link = $store[$trackId]
            if (-not (Test-CurationLinkMovedBy -Link $link -OperationId $operationId -Destination $destination)) { continue }
            $link['caminho'] = $source; $link['tamanho'] = ([IO.FileInfo]::new($source)).Length; $link['atualizadoEm'] = (Get-Date).ToString('o')
            Add-CurationLinkHistory -Link $link -Event 'desfeito' -Path $source -Detail $operationId
            $changed++
        }
    }
    if ($changed) { Save-CurationLinkStore -Store $store }
    return $changed
}

# Índice do histórico de organizações (origem -> destinos), montado uma vez e guardado enquanto a
# pasta History não muda (mesmos arquivos, tamanhos e datas de gravação). Junto fica o cache das
# buscas sem resultado, para um vínculo AUSENTE não refazer a procura a cada foco da janela.
$script:CurationHistoryCache = $null

function Get-CurationHistorySignature {
    $folder = Join-Path (Get-AppDataRoot) 'History'
    if (-not [IO.Directory]::Exists($folder)) { return $folder + '|' }
    $parts = [Collections.Generic.List[string]]::new()
    foreach ($file in [IO.DirectoryInfo]::new($folder).GetFiles('*.json')) { $parts.Add($file.Name + '|' + $file.Length + '|' + $file.LastWriteTimeUtc.Ticks) }
    $parts.Sort([StringComparer]::Ordinal)
    return $folder + '|' + ($parts -join '/')
}

function Get-CurationOperationEntries {
    # Itens não desfeitos que levaram um arquivo: lista de (origem, destino, hash), na ordem da operação.
    # Aceita a operação lida pelo History (objetos) ou pelo serializador (dicionários).
    param($Operation)
    $entries = [Collections.Generic.List[object]]::new()
    if ($null -eq $Operation -or -not [string]::IsNullOrWhiteSpace([string](Get-CurationOperationValue $Operation 'UndoneAt'))) { return ,$entries }
    foreach ($item in @(Get-CurationOperationValue $Operation 'Items')) {
        if ($null -eq $item) { continue }
        if ($item -is [Collections.IDictionary]) {
            $result = $(if (([Collections.IDictionary]$item).Contains('Result')) { [string]$item['Result'] } else { '' })
            $undone = $(if (([Collections.IDictionary]$item).Contains('UndoneAt')) { [string]$item['UndoneAt'] } else { '' })
            $rawSource = $(if (([Collections.IDictionary]$item).Contains('Source')) { [string]$item['Source'] } else { '' })
            $rawDestination = $(if (([Collections.IDictionary]$item).Contains('Destination')) { [string]$item['Destination'] } else { '' })
            $hash = $(if (([Collections.IDictionary]$item).Contains('DestinationHash')) { [string]$item['DestinationHash'] } else { '' })
        } else {
            $properties = $item.PSObject.Properties
            $p = $properties['Result']; $result = $(if ($null -ne $p) { [string]$p.Value } else { '' })
            $p = $properties['UndoneAt']; $undone = $(if ($null -ne $p) { [string]$p.Value } else { '' })
            $p = $properties['Source']; $rawSource = $(if ($null -ne $p) { [string]$p.Value } else { '' })
            $p = $properties['Destination']; $rawDestination = $(if ($null -ne $p) { [string]$p.Value } else { '' })
            $p = $properties['DestinationHash']; $hash = $(if ($null -ne $p) { [string]$p.Value } else { '' })
        }
        if ($result -notin $script:LinkUndoResults -or -not [string]::IsNullOrWhiteSpace($undone)) { continue }
        $source = Get-CurationFullPath $rawSource; $destination = Get-CurationFullPath $rawDestination
        if (-not $source -or -not $destination) { continue }
        $entries.Add([Tuple]::Create($source, $destination, $hash))
    }
    return ,$entries
}

function New-CurationHistoryIndex {
    # Origem (caminho completo, sem diferenciar maiúsculas) -> lista de (origem, destino, hash) na ordem do
    # histórico (mais recente primeiro).
    param([object[]]$EntryLists)
    $index = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($entries in $EntryLists) {
        foreach ($entry in $entries) {
            $source = $entry.Item1
            if (-not $index.ContainsKey($source)) { $index[$source] = [Collections.Generic.List[object]]::new() }
            $index[$source].Add($entry)
        }
    }
    return ,$index
}

# Itens já lidos de cada arquivo do histórico (nome|tamanho|data): depois de uma organização nova,
# só o arquivo novo ou alterado é lido de novo.
$script:CurationHistoryFiles = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::OrdinalIgnoreCase)

function Read-CurationHistoryFileEntries {
    param([Parameter(Mandatory)][IO.FileInfo]$File, [Parameter(Mandatory)]$Serializer)
    try { $operation = $Serializer.DeserializeObject([IO.File]::ReadAllText($File.FullName)) } catch { $operation = $null }
    if ($operation -isnot [Collections.IDictionary]) { return ,([Collections.Generic.List[object]]::new()) }
    return ,(Get-CurationOperationEntries $operation)
}

function Get-CurationHistoryLookup {
    # Com -History (testes ou chamadas explícitas) o índice é montado na hora, sem cache.
    param([object[]]$History)
    if ($null -ne $History) {
        $lists = @(foreach ($operation in $History) { ,(Get-CurationOperationEntries $operation) })
        return [pscustomobject]@{ Index = (New-CurationHistoryIndex -EntryLists $lists); Misses = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase); Signature = '' }
    }
    $signature = Get-CurationHistorySignature
    if ($null -ne $script:CurationHistoryCache -and $script:CurationHistoryCache.Signature -ceq $signature) { return $script:CurationHistoryCache }
    # Mesma ordem do Get-OperationHistory: gravação mais recente primeiro.
    $folder = Join-Path (Get-AppDataRoot) 'History'
    $files = @(); if ([IO.Directory]::Exists($folder)) { $files = @([IO.DirectoryInfo]::new($folder).GetFiles('*.json') | Sort-Object LastWriteTime -Descending) }
    $serializer = New-CurationLinkSerializer
    $current = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::OrdinalIgnoreCase)
    $lists = [Collections.Generic.List[object]]::new()
    foreach ($file in $files) {
        $key = $file.FullName + '|' + $file.Length + '|' + $file.LastWriteTimeUtc.Ticks
        if ($script:CurationHistoryFiles.ContainsKey($key)) { $entries = $script:CurationHistoryFiles[$key] } else { $entries = Read-CurationHistoryFileEntries -File $file -Serializer $serializer }
        $current[$key] = $entries; $lists.Add($entries)
    }
    $script:CurationHistoryFiles = $current
    $script:CurationHistoryCache = [pscustomobject]@{ Index = (New-CurationHistoryIndex -EntryLists $lists.ToArray()); Misses = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase); Signature = $signature }
    return $script:CurationHistoryCache
}

function Find-CurationLinkInHistory {
    # Procura, nas organizações registradas, para onde o arquivo foi levado (mesmo SHA-256).
    # Só fica guardada a busca em que o histórico não tem nenhum destino para este arquivo (ela só muda
    param([Parameter(Mandatory)][string]$Path, [string]$Hash, [Parameter(Mandatory)]$Lookup)
    if ([string]::IsNullOrWhiteSpace($Hash)) { return $null }
    $missKey = $Path + '|' + $Hash
    if ($Lookup.Misses.Contains($missKey)) { return $null }
    $current = $Path; $found = $null; $cacheable = $false
    for ($step = 0; $step -lt 20; $step++) {
        $next = $null
        if ($Lookup.Index.ContainsKey($current)) {
            foreach ($entry in $Lookup.Index[$current]) {
                if ($entry.Item3 -and -not [string]::Equals($entry.Item3, $Hash, [StringComparison]::OrdinalIgnoreCase)) { continue }
                $next = $entry.Item2; break
            }
        }
        if (-not $next -or [string]::Equals($next, $current, [StringComparison]::OrdinalIgnoreCase)) { $cacheable = ($step -eq 0); break }
        if ([IO.File]::Exists($next)) {
            if ([string]::Equals((Get-FileHash -LiteralPath $next -Algorithm SHA256).Hash, $Hash, [StringComparison]::OrdinalIgnoreCase)) { $found = $next }
            break
        }
        $current = $next
    }
    if (-not $found -and $cacheable) { [void]$Lookup.Misses.Add($missKey) }
    return $found
}

function Get-CurationLinkState {
    # Arquivo existente: REVISAR com confiança baixa ou quando o tamanho atual difere do gravado no
    # vínculo (outro arquivo no mesmo caminho); senão ADQUIRIDA. Só o tamanho é comparado (sem SHA-256).
    param($Link, [IO.FileInfo]$File)
    if ([string](Get-CurationLinkValue $Link 'confianca') -eq 'baixa') { return 'revisar' }
    $recorded = Get-CurationLinkValue $Link 'tamanho'
    if ($null -ne $File -and $null -ne $recorded -and [long]$recorded -ne $File.Length) { return 'revisar' }
    return 'adquirida'
}

function Get-CurationExistingFile {
    param([string]$Path)
    if (-not $Path) { return $null }
    $file = [IO.FileInfo]::new($Path)
    if ($file.Exists) { return $file }
    return $null
}

function Test-CurationLink {
    # Confere o vínculo. Se o arquivo sumiu, procura no histórico do CRIVO um destino com o mesmo
    # SHA-256 e atualiza o caminho; senão, o status é "ausente". Nunca apaga o vínculo.
    param([Parameter(Mandatory)][string]$TrackId, [object[]]$History)
    $store = Read-CurationLinkStore
    if (-not $store.ContainsKey($TrackId)) { return [pscustomobject]@{ TrackId = $TrackId; Status = 'nao_adquirida'; Repaired = $false } }
    $link = $store[$TrackId]
    $path = Get-CurationFullPath ([string](Get-CurationLinkValue $link 'caminho'))
    $file = Get-CurationExistingFile $path
    if ($null -ne $file) { return [pscustomobject]@{ TrackId = $TrackId; Status = (Get-CurationLinkState $link $file); Repaired = $false } }
    $found = $null
    if ($path) { $found = Find-CurationLinkInHistory -Path $path -Hash ([string](Get-CurationLinkValue $link 'sha256')) -Lookup (Get-CurationHistoryLookup -History $History) }
    if (-not $found) { return [pscustomobject]@{ TrackId = $TrackId; Status = 'ausente'; Repaired = $false } }
    $link['caminho'] = $found; $link['atualizadoEm'] = (Get-Date).ToString('o')
    Add-CurationLinkHistory -Link $link -Event 'reparado' -Path $found -Detail 'historico'
    Save-CurationLinkStore -Store $store
    return [pscustomobject]@{ TrackId = $TrackId; Status = (Get-CurationLinkState $link (Get-CurationExistingFile $found)); Repaired = $true }
}

function Get-CurationAcquisitionStatus {
    # nao_adquirida, adquirida, ausente ou revisar (confiança baixa ou tamanho diferente do gravado).
    param([Parameter(Mandatory)][string]$TrackId, [object[]]$History)
    return (Test-CurationLink -TrackId $TrackId -History $History).Status
}

function Get-CurationAcquisitionMap {
    # Status de todas as faixas vinculadas, de uma vez (o histórico só é lido se algum arquivo sumiu).
    # Faixa fora do mapa = nao_adquirida. Reparos pelo histórico são gravados numa única escrita.
    $store = Read-CurationLinkStore
    $map = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    $lookup = $null; $repaired = 0
    foreach ($trackId in @($store.Keys)) {
        $link = $store[$trackId]
        $path = Get-CurationFullPath ([string](Get-CurationLinkValue $link 'caminho'))
        $file = Get-CurationExistingFile $path
        if ($null -ne $file) { $map[$trackId] = Get-CurationLinkState $link $file; continue }
        if ($null -eq $lookup) { $lookup = Get-CurationHistoryLookup }
        $found = $null
        if ($path) { $found = Find-CurationLinkInHistory -Path $path -Hash ([string](Get-CurationLinkValue $link 'sha256')) -Lookup $lookup }
        if ($found) {
            $link['caminho'] = $found; $link['atualizadoEm'] = (Get-Date).ToString('o')
            Add-CurationLinkHistory -Link $link -Event 'reparado' -Path $found -Detail 'historico'
            $repaired++; $map[$trackId] = Get-CurationLinkState $link (Get-CurationExistingFile $found)
        } else { $map[$trackId] = 'ausente' }
    }
    if ($repaired) { Save-CurationLinkStore -Store $store }
    return ,$map
}

function Sync-CurationLinksWithCuration {
    # Depois de uma importação: o vínculo de uma provisória que foi mesclada (merged_into) passa para
    # a faixa definitiva. Se a definitiva já tem vínculo, ele é mantido e o vínculo da provisória
    # (registro completo) é guardado no histórico dele como "conflito_migracao", em vez de ficar
    # órfão com um id que a aba não mostra. Nada é perdido e nenhum arquivo é tocado.
    param([Parameter(Mandatory)][AllowNull()]$Curation)
    $result = [pscustomobject]@{ Migrados = 0; Conflitos = 0 }
    if ($null -eq $Curation) { return $result }
    $store = Read-CurationLinkStore
    if ($store.Count -eq 0) { return $result }
    $tracks = @()
    if ($Curation -is [Collections.IDictionary]) { if ($Curation.Contains('faixas')) { $tracks = @($Curation['faixas']) } }
    elseif ($Curation.PSObject.Properties['faixas']) { $tracks = @($Curation.faixas) }
    foreach ($track in $tracks) {
        if ($null -eq $track) { continue }
        $trackId = [string](Get-CurationOperationValue $track 'id')
        foreach ($mergedId in @(Get-CurationOperationValue $track 'mescladas')) {
            $mergedId = [string]$mergedId
            if (-not $mergedId -or $mergedId -ceq $trackId -or -not $store.ContainsKey($mergedId)) { continue }
            if ($store.ContainsKey($trackId)) {
                $orphan = $store[$mergedId]; $kept = $store[$trackId]
                Add-CurationLinkHistory -Link $kept -Event 'conflito_migracao' -Path ([string](Get-CurationLinkValue $orphan 'caminho')) -Detail $mergedId -PreviousLink $orphan
                $kept['atualizadoEm'] = (Get-Date).ToString('o')
                [void]$store.Remove($mergedId)
                $result.Conflitos++; continue
            }
            $link = $store[$mergedId]
            Add-CurationLinkHistory -Link $link -Event 'migrado' -Path ([string](Get-CurationLinkValue $link 'caminho')) -Detail $mergedId
            $link['atualizadoEm'] = (Get-Date).ToString('o')
            $store[$trackId] = $link; [void]$store.Remove($mergedId)
            $result.Migrados++
        }
    }
    if ($result.Migrados -or $result.Conflitos) { Save-CurationLinkStore -Store $store }
    return $result
}

Export-ModuleMember -Function Get-CurationLinksPath, Get-CurationLinks, Get-CurationLink, Set-CurationLink, Register-CurationDownload, Remove-CurationLink, Update-CurationLinksFromOperation, Update-CurationLinksFromUndo, Test-CurationLink, Get-CurationAcquisitionStatus, Get-CurationAcquisitionMap, Sync-CurationLinksWithCuration
