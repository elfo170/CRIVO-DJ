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
    param([Parameter(Mandatory)]$Link, [Parameter(Mandatory)][string]$Event, [string]$Path, [string]$Detail)
    $entries = [Collections.Generic.List[object]]::new()
    if ($Link.ContainsKey('historico') -and $null -ne $Link['historico']) { foreach ($old in @($Link['historico'])) { $entries.Add($old) } }
    $entry = [ordered]@{ em = (Get-Date).ToString('o'); evento = $Event; caminho = $Path }
    if ($Detail) { $entry['detalhe'] = $Detail }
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
    if ($Item -is [Collections.IDictionary]) { if ($Item.Contains($Name)) { return $Item[$Name] }; return $null }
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

function Update-CurationLinksFromUndo {
    # Depois de desfazer: os itens desfeitos voltam do destino para a origem.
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
            $link['caminho'] = $source; $link['tamanho'] = ([IO.FileInfo]::new($source)).Length; $link['atualizadoEm'] = (Get-Date).ToString('o')
            Add-CurationLinkHistory -Link $link -Event 'desfeito' -Path $source -Detail $operationId
            $changed++
        }
    }
    if ($changed) { Save-CurationLinkStore -Store $store }
    return $changed
}

function Find-CurationLinkInHistory {
    # Procura, nas organizações registradas, para onde o arquivo foi levado (mesmo SHA-256).
    param([Parameter(Mandatory)][string]$Path, [string]$Hash, [object[]]$History)
    if ([string]::IsNullOrWhiteSpace($Hash)) { return $null }
    $current = $Path
    for ($step = 0; $step -lt 20; $step++) {
        $next = $null
        foreach ($operation in $History) {
            if (-not [string]::IsNullOrWhiteSpace([string](Get-CurationOperationValue $operation 'UndoneAt'))) { continue }
            foreach ($item in @(Get-CurationOperationValue $operation 'Items')) {
                if ($null -eq $item -or [string](Get-CurationOperationValue $item 'Result') -notin $script:LinkUndoResults) { continue }
                if (-not [string]::IsNullOrWhiteSpace([string](Get-CurationOperationValue $item 'UndoneAt'))) { continue }
                if (-not [string]::Equals((Get-CurationFullPath ([string](Get-CurationOperationValue $item 'Source'))), $current, [StringComparison]::OrdinalIgnoreCase)) { continue }
                $recorded = [string](Get-CurationOperationValue $item 'DestinationHash')
                if ($recorded -and -not [string]::Equals($recorded, $Hash, [StringComparison]::OrdinalIgnoreCase)) { continue }
                $next = Get-CurationFullPath ([string](Get-CurationOperationValue $item 'Destination')); break
            }
            if ($next) { break }
        }
        if (-not $next -or [string]::Equals($next, $current, [StringComparison]::OrdinalIgnoreCase)) { return $null }
        if ([IO.File]::Exists($next)) {
            if ([string]::Equals((Get-FileHash -LiteralPath $next -Algorithm SHA256).Hash, $Hash, [StringComparison]::OrdinalIgnoreCase)) { return $next }
            return $null
        }
        $current = $next
    }
    return $null
}

function Get-CurationLinkState {
    param($Link)
    if ([string](Get-CurationLinkValue $Link 'confianca') -eq 'baixa') { return 'revisar' }
    return 'adquirida'
}

function Test-CurationLink {
    # Confere o vínculo. Se o arquivo sumiu, procura no histórico do CRIVO um destino com o mesmo
    # SHA-256 e atualiza o caminho; senão, o status é "ausente". Nunca apaga o vínculo.
    param([Parameter(Mandatory)][string]$TrackId, [object[]]$History)
    $store = Read-CurationLinkStore
    if (-not $store.ContainsKey($TrackId)) { return [pscustomobject]@{ TrackId = $TrackId; Status = 'nao_adquirida'; Repaired = $false } }
    $link = $store[$TrackId]
    $path = Get-CurationFullPath ([string](Get-CurationLinkValue $link 'caminho'))
    if ($path -and [IO.File]::Exists($path)) { return [pscustomobject]@{ TrackId = $TrackId; Status = (Get-CurationLinkState $link); Repaired = $false } }
    if ($null -eq $History) { $History = @(Get-OperationHistory) }
    $found = $null
    if ($path) { $found = Find-CurationLinkInHistory -Path $path -Hash ([string](Get-CurationLinkValue $link 'sha256')) -History $History }
    if (-not $found) { return [pscustomobject]@{ TrackId = $TrackId; Status = 'ausente'; Repaired = $false } }
    $link['caminho'] = $found; $link['atualizadoEm'] = (Get-Date).ToString('o')
    Add-CurationLinkHistory -Link $link -Event 'reparado' -Path $found -Detail 'historico'
    Save-CurationLinkStore -Store $store
    return [pscustomobject]@{ TrackId = $TrackId; Status = (Get-CurationLinkState $link); Repaired = $true }
}

function Get-CurationAcquisitionStatus {
    # nao_adquirida, adquirida, ausente ou revisar (vínculo com confiança baixa).
    param([Parameter(Mandatory)][string]$TrackId, [object[]]$History)
    return (Test-CurationLink -TrackId $TrackId -History $History).Status
}

function Get-CurationAcquisitionMap {
    # Status de todas as faixas vinculadas, de uma vez (o histórico só é lido se algum arquivo sumiu).
    # Faixa fora do mapa = nao_adquirida. Reparos pelo histórico são gravados numa única escrita.
    $store = Read-CurationLinkStore
    $map = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    $history = $null; $repaired = 0
    foreach ($trackId in @($store.Keys)) {
        $link = $store[$trackId]
        $path = Get-CurationFullPath ([string](Get-CurationLinkValue $link 'caminho'))
        if ($path -and [IO.File]::Exists($path)) { $map[$trackId] = Get-CurationLinkState $link; continue }
        if ($null -eq $history) { $history = @(Get-OperationHistory) }
        $found = $null
        if ($path) { $found = Find-CurationLinkInHistory -Path $path -Hash ([string](Get-CurationLinkValue $link 'sha256')) -History $history }
        if ($found) {
            $link['caminho'] = $found; $link['atualizadoEm'] = (Get-Date).ToString('o')
            Add-CurationLinkHistory -Link $link -Event 'reparado' -Path $found -Detail 'historico'
            $repaired++; $map[$trackId] = Get-CurationLinkState $link
        } else { $map[$trackId] = 'ausente' }
    }
    if ($repaired) { Save-CurationLinkStore -Store $store }
    return ,$map
}

function Sync-CurationLinksWithCuration {
    # Depois de uma importação: o vínculo de uma provisória que foi mesclada (merged_into) passa para
    # a faixa definitiva. Se a definitiva já tem vínculo, os dois ficam como estão (conflito contado).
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
            if ($store.ContainsKey($trackId)) { $result.Conflitos++; continue }
            $link = $store[$mergedId]
            Add-CurationLinkHistory -Link $link -Event 'migrado' -Path ([string](Get-CurationLinkValue $link 'caminho')) -Detail $mergedId
            $link['atualizadoEm'] = (Get-Date).ToString('o')
            $store[$trackId] = $link; [void]$store.Remove($mergedId)
            $result.Migrados++
        }
    }
    if ($result.Migrados) { Save-CurationLinkStore -Store $store }
    return $result
}

Export-ModuleMember -Function Get-CurationLinksPath, Get-CurationLinks, Get-CurationLink, Set-CurationLink, Remove-CurationLink, Update-CurationLinksFromOperation, Update-CurationLinksFromUndo, Test-CurationLink, Get-CurationAcquisitionStatus, Get-CurationAcquisitionMap, Sync-CurationLinksWithCuration
