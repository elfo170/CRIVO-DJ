#requires -Version 5.1
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$app = Split-Path -Parent $PSScriptRoot
$fixtures = Join-Path $PSScriptRoot 'Fixtures\CuePoint'
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('CRIVO-CurationImport-' + [guid]::NewGuid().ToString('N'))

function Assert-True { param([bool]$Condition, [string]$Message) if (-not $Condition) { throw "FALHOU: $Message" } }
function Get-Sha256 { param([string]$Path) (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash }
function Use-DataRoot { param([string]$Name) $env:ODT_DATA_ROOT = Join-Path $testRoot $Name; [IO.Directory]::CreateDirectory($env:ODT_DATA_ROOT) | Out-Null }
function Find-Record { param($Items, [string]$Id) @($Items | Where-Object { $_.id -eq $Id }) }

# Ids da fixture: as faixas definitivas usam UUIDv5(track:<urn>), como no CuePoint.
$T1 = 'fd8695b4-1578-50e8-906e-e319474d89be'; $T2 = 'cb4ad22f-fa85-5660-871c-263a8b3c2872'
$T3 = 'c95dfd8d-0a0e-5064-a7fb-aa0e4ddeb3bf'; $T4 = 'decd95da-2306-5c0e-9865-e732617d5f73'
$TP = '10000000-0000-4000-8000-0000000000a1'; $T5 = '10000000-0000-4000-8000-0000000000a5'
$R1 = '20000000-0000-4000-8000-000000000001'; $R2 = '20000000-0000-4000-8000-000000000002'; $R3 = '20000000-0000-4000-8000-000000000003'
$C3 = '30000000-0000-4000-8000-000000000003'; $PL2 = '40000000-0000-4000-8000-000000000002'

try {
    [IO.Directory]::CreateDirectory($testRoot) | Out-Null
    Import-Module (Join-Path $app 'Modules\Curation.psm1') -Force
    Import-Module (Join-Path $app 'Modules\CuePointImport.psm1') -Force

    # A importação trabalha sobre cópias, para provar que a origem não muda.
    $source = Join-Path $testRoot 'Origem'
    [IO.Directory]::CreateDirectory($source) | Out-Null
    Copy-Item -Path (Join-Path $fixtures '*.json') -Destination $source
    $sourceHashes = @{}
    foreach ($file in Get-ChildItem -LiteralPath $source -File) { $sourceHashes[$file.FullName] = Get-Sha256 $file.FullName }
    $valid = Join-Path $source 'backup-valido.json'

    # Vetores de spec/vectors/ids.json do CuePoint (ver THIRD-PARTY.md).
    Assert-True ((Get-CrivoUuidV5 -Name 'x') -eq 'a7a955f9-df81-5797-bd75-fa6074eb3614') 'deterministicId(x) deve bater com o vetor do CuePoint'
    Assert-True ((Get-CrivoTrackId -Urn 'soundcloud:tracks:123456789') -eq '8d037189-dd2e-5f85-9c90-d12f91309149') 'trackIdFromUrn deve bater com o vetor do CuePoint'
    Assert-True ((Get-CrivoUuidV5 -Name 'decision:8d037189-dd2e-5f85-9c90-d12f91309149:20000000-0000-4000-8000-000000000001') -eq '173fc502-0f1a-5c42-8b10-18e4d5ad21ef') 'decisionId deve bater com o vetor do CuePoint'
    Assert-True ((Get-CrivoUuidV5 -Name 'track_category:8d037189-dd2e-5f85-9c90-d12f91309149:20000000-0000-4000-8000-000000000001:30000000-0000-4000-8000-000000000001') -eq '911ad835-aca5-5753-84a8-04383ef8245f') 'trackCategoryId deve bater com o vetor do CuePoint'
    Assert-True ((Get-CrivoUuidV5 -Name 'playlist_track:20000000-0000-4000-8000-000000000002:8d037189-dd2e-5f85-9c90-d12f91309149') -eq 'eded02da-6abe-51ef-82fc-d00eface32c1') 'playlistTrackId deve bater com o vetor do CuePoint'
    Assert-True ((Get-CrivoUuidV5 -Name 'conflict:research:20000000-0000-4000-8000-000000000001:name') -eq '3dd74506-16fd-50d1-b4da-a9fbb6bb6bd7') 'conflictId deve bater com o vetor do CuePoint'
    Assert-True ((Get-CrivoUuidV5 -Name 'Pesquisa à noite') -match '^[0-9a-f]{8}-[0-9a-f]{4}-5[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$') 'o UUIDv5 deve ter versão 5 e variante RFC 4122 também com texto acentuado'

    # Normalização de URL com as regras de normalizeTrackUrl.
    # Pares (entrada, esperado): um hashtable não aceitaria chaves que diferem só em maiúsculas.
    $urlCases = @(
        ,@('https://soundcloud.com/artista/faixa', 'https://soundcloud.com/artista/faixa')
        ,@('http://www.soundcloud.com/artista/faixa?in=lista&si=1#t=2', 'https://soundcloud.com/artista/faixa')
        ,@('https://m.soundcloud.com/artista/faixa/', 'https://soundcloud.com/artista/faixa')
        ,@('HTTPS://SOUNDCLOUD.COM/artista/faixa', 'https://soundcloud.com/artista/faixa')
        ,@('/artista/faixa', 'https://soundcloud.com/artista/faixa')
        ,@('https://soundcloud.com/artista', $null)
        ,@('https://soundcloud.com/artista/faixa/recommended', $null)
        ,@('https://soundcloud.com/artista/sets', $null)
        ,@('https://soundcloud.com/artista/likes', $null)
        ,@('https://soundcloud.com/discover/sets', $null)
        ,@('https://soundcloud.com/search/faixa', $null)
        ,@('https://example.com/artista/faixa', $null)
        ,@('https://on.soundcloud.com/artista/faixa', $null)
        ,@('não é url', $null)
        ,@('', $null)
    )
    foreach ($case in $urlCases) {
        $actual = ConvertTo-NormalizedSoundCloudUrl -Url $case[0]
        Assert-True ($actual -eq $case[1]) "a URL '$($case[0])' deveria normalizar para '$($case[1])', mas deu '$actual'"
    }
    Assert-True ($null -eq (ConvertTo-NormalizedSoundCloudUrl -Url $null)) 'URL nula deve resultar em nula'

    # Configuração: a seção Curadoria é opcional e os padrões são preenchidos.
    $defaults = Get-CurationSettings -Settings ([pscustomobject]@{ LogLevel = 'Detailed' })
    Assert-True (@($defaults.PastasBackup).Count -eq 2 -and $defaults.PastasBackup[0] -eq [Environment]::ExpandEnvironmentVariables('%LOCALAPPDATA%\CuePoint\backups')) 'sem a seção Curadoria, as pastas padrão devem ser usadas e expandidas'
    Assert-True ($defaults.SubpastaPorPesquisa -and $defaults.ModeloNomePlaylist -eq 'CuePoint — {PESQUISA}' -and $defaults.SufixoCategoria -eq ' — {CATEGORIA}') 'os padrões de playlist e subpasta devem vir preenchidos'
    $custom = Get-CurationSettings -Settings ([pscustomobject]@{ Curadoria = [pscustomobject]@{ PastasBackup = @('%TEMP%\cp'); SubpastaPorPesquisa = $false } })
    Assert-True (@($custom.PastasBackup).Count -eq 1 -and $custom.PastasBackup[0] -eq [Environment]::ExpandEnvironmentVariables('%TEMP%\cp') -and -not $custom.SubpastaPorPesquisa -and $custom.ModeloNomePlaylist -eq 'CuePoint — {PESQUISA}') 'a seção Curadoria deve sobrepor só o que informa'
    $appSettings = Get-Content -LiteralPath (Join-Path $app 'Config\settings.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-True ($null -ne (Get-CurationSettings -Settings $appSettings).ModeloNomePlaylist) 'o settings.json atual, sem a seção Curadoria, deve continuar aceito'

    # Localizar o backup mais novo, ignorando temporários.
    $backupFolder = Join-Path $testRoot 'Backups CuePoint'
    [IO.Directory]::CreateDirectory($backupFolder) | Out-Null
    $older = Join-Path $backupFolder 'cuepoint-backup-20260101-000000.json'; Copy-Item -LiteralPath $valid -Destination $older
    $newer = Join-Path $backupFolder 'cuepoint-backup-20260102-000000.json'; Copy-Item -LiteralPath $valid -Destination $newer
    $temporary = Join-Path $backupFolder 'cuepoint-backup-20260103-000000.json.tmp'; Copy-Item -LiteralPath $valid -Destination $temporary
    $unrelated = Join-Path $backupFolder 'outro-arquivo.json'; Copy-Item -LiteralPath $valid -Destination $unrelated
    [IO.File]::SetLastWriteTimeUtc($older, [datetime]'2026-01-01'); [IO.File]::SetLastWriteTimeUtc($newer, [datetime]'2026-01-02')
    [IO.File]::SetLastWriteTimeUtc($temporary, [datetime]'2026-01-03'); [IO.File]::SetLastWriteTimeUtc($unrelated, [datetime]'2026-01-04')
    $found = Find-CuePointBackup -Folders @((Join-Path $testRoot 'pasta-inexistente'), $backupFolder)
    Assert-True ($null -ne $found -and $found.FullName -eq $newer) 'o backup mais novo deve ser encontrado, sem .tmp nem outros arquivos'
    Assert-True ($null -eq (Find-CuePointBackup -Folders @((Join-Path $testRoot 'pasta-inexistente')))) 'sem backup, a busca deve devolver nada'

    # Importação válida. O LogLevel fica explícito para que a conferência do log seja determinística.
    Use-DataRoot 'Valida'
    [IO.Directory]::CreateDirectory((Join-Path $env:ODT_DATA_ROOT 'Config')) | Out-Null
    [IO.File]::WriteAllText((Join-Path $env:ODT_DATA_ROOT 'Config\settings.json'), '{"LogLevel":"Detailed"}', [Text.UTF8Encoding]::new($false))
    $summary = Import-CuePointBackup -Path $valid
    $curationPath = Get-CrivoCurationPath
    Assert-True (Test-Path -LiteralPath $curationPath -PathType Leaf) 'a importação deve gravar curadoria.json'
    Assert-True ($curationPath.StartsWith($env:ODT_DATA_ROOT) -and $curationPath.EndsWith('Curadoria\curadoria.json')) 'curadoria.json deve ficar na pasta Curadoria dos dados do CRIVO'
    Assert-True ($summary.Pesquisas -eq 2 -and $summary.PesquisasArquivadas -eq 1) 'devem entrar 2 pesquisas do usuário, 1 arquivada'
    Assert-True ($summary.Categorias -eq 2) 'devem entrar só as 2 categorias vivas do usuário'
    Assert-True ($summary.Faixas -eq 5 -and $summary.Provisorias -eq 1 -and $summary.FaixasComConflito -eq 1) 'devem entrar 5 faixas, 1 provisória e 1 com conflito'
    Assert-True ($summary.Decisoes -eq 6 -and $summary.Aprovadas -eq 4 -and $summary.Rejeitadas -eq 2 -and $summary.DecisoesEmConflito -eq 1) 'contagens de decisões incorretas'
    Assert-True ($summary.Classificacoes -eq 3 -and $summary.Playlists -eq 1 -and $summary.ItensPlaylist -eq 4) 'contagens de classificações e playlists incorretas'
    Assert-True ($summary.Descartados.Excluidos -eq 4 -and $summary.Descartados.OutroUsuario -eq 4 -and $summary.Descartados.ReferenciasDescartadas -eq 3 -and $summary.Descartados.Mescladas -eq 1 -and $summary.Descartados.CiclosMesclagem -eq 0 -and $summary.Descartados.DecisoesDuplicadas -eq 0 -and $summary.Descartados.UrlsRecusadas -eq 0) 'contagens de descartados incorretas'

    $curation = Get-CrivoCuration
    Assert-True ($curation.versao -eq 1) 'o modelo deve ter versao 1'
    Assert-True ($curation.importacao.userId -eq '00000000-0000-4000-8000-000000000001' -and $curation.importacao.deviceId -eq 'aaaaaaaa-0000-4000-8000-00000000000a' -and $curation.importacao.criadoEm -eq '2026-01-03T00:00:00.000Z') 'a procedência da importação deve ser registrada'
    Assert-True ($curation.importacao.integridadeConferida -eq $false -and $curation.importacao.sha256Declarado -eq ('0' * 64) -and $curation.importacao.contagens.decision -eq 8 -and $curation.importacao.arquivo -eq $valid) 'a importação deve guardar arquivo, contagens e SHA-256 declarados, sem conferir a integridade'
    foreach ($collection in @('pesquisas','faixas','decisoes','categorias','classificacoes','playlists','itensPlaylist')) {
        foreach ($record in @($curation.$collection)) { Assert-True ($record.origem -eq 'cuepoint' -and $record.id -match '^[0-9a-f-]{36}$') "todo registro de $collection deve ter id e origem cuepoint" }
    }
    $json = Get-Content -LiteralPath $curationPath -Raw -Encoding UTF8
    foreach ($forbidden in @('"_v"','"_c"','"ops":[','"op_id"','"deleted_at"','"devices"')) { Assert-True (-not $json.Contains($forbidden)) "curadoria.json não deve conter $forbidden" }
    Assert-True (@(Find-Record $curation.pesquisas $R3).Count -eq 0 -and @(Find-Record $curation.categorias $C3).Count -eq 0 -and @(Find-Record $curation.playlists $PL2).Count -eq 0) 'registros de outro usuário devem ser ignorados'
    Assert-True (-not $json.Contains('outro usuário') -and -not $json.Contains('faixa-sete') -and -not $json.Contains('excluída')) 'nada de outro usuário nem excluído deve ir para curadoria.json'
    Assert-True ((Find-Record $curation.pesquisas $R2)[0].arquivada -and -not (Find-Record $curation.pesquisas $R1)[0].arquivada) 'a pesquisa arquivada deve ser marcada'

    $track1 = (Find-Record $curation.faixas $T1)[0]
    Assert-True ($track1.id -eq (Get-CrivoTrackId -Urn 'soundcloud:tracks:1001')) 'o id da faixa deve ser preservado e igual ao UUIDv5 do urn'
    $source1 = @($track1.fontes)
    Assert-True ($source1.Count -eq 1 -and $source1[0].plataforma -eq 'soundcloud' -and $source1[0].id -eq '1001' -and $source1[0].urn -eq 'soundcloud:tracks:1001' -and $source1[0].url -eq 'https://soundcloud.com/artista-sintetico/faixa-um') 'a fonte SoundCloud deve trazer id, urn e URL normalizada'
    Assert-True (-not $track1.provisoria -and @($track1.conflitos).Count -eq 0 -and $track1.titulo -eq 'Faixa Um' -and $track1.artista -eq 'Artista Sintético') 'a faixa definitiva deve manter título e artista'
    Assert-True (@(Find-Record $curation.faixas $TP).Count -eq 0) 'a provisória mesclada não deve aparecer como faixa'
    $track3 = (Find-Record $curation.faixas $T3)[0]
    Assert-True (@($track3.mescladas).Count -eq 1 -and @($track3.mescladas)[0] -eq $TP) 'a faixa definitiva deve listar a provisória mesclada nela'
    $merged = @($curation.decisoes | Where-Object { $_.faixaId -eq $T3 -and $_.pesquisaId -eq $R1 })
    Assert-True ($merged.Count -eq 1 -and $merged[0].aprovada) 'a decisão da provisória deve seguir merged_into até a faixa definitiva'
    Assert-True (@($curation.classificacoes | Where-Object { $_.faixaId -eq $T3 }).Count -eq 1) 'a classificação da provisória deve seguir merged_into'
    Assert-True (-not (@($curation.decisoes | Where-Object { $_.faixaId -eq $TP }).Count -gt 0)) 'nenhuma decisão pode apontar para a provisória mesclada'
    $track5 = (Find-Record $curation.faixas $T5)[0]
    Assert-True ($track5.provisoria -and $null -eq @($track5.fontes)[0].urn -and @($track5.fontes)[0].url -eq 'https://soundcloud.com/artista-sintetico/faixa-cinco') 'a provisória sem urn deve ficar marcada, com a URL normalizada'
    foreach ($track in @($curation.faixas)) {
        foreach ($fonte in @($track.fontes)) { Assert-True ($null -eq $fonte.urlRecusada -and ($null -eq $fonte.url -or $fonte.url -ceq (ConvertTo-NormalizedSoundCloudUrl -Url $fonte.url))) 'toda url de fonte deve estar normalizada, sem URL recusada na fixture válida' }
    }
    $track4 = (Find-Record $curation.faixas $T4)[0]
    Assert-True (@($track4.conflitos).Count -eq 1 -and @($track4.conflitos)[0] -eq 'title') 'o campo com valores divergentes em _c deve ser marcado como conflito'
    Assert-True (@($curation.decisoes | Where-Object { $_.faixaId -eq $T4 })[0].emConflito) 'a decisão com valores divergentes deve ficar em conflito'
    Assert-True (-not @($curation.decisoes | Where-Object { $_.faixaId -eq $T1 -and $_.pesquisaId -eq $R2 })[0].emConflito) 'candidatos com o mesmo valor não são conflito'
    Assert-True (@($curation.decisoes | Where-Object { $_.faixaId -eq $T2 -and $_.pesquisaId -eq $R2 }).Count -eq 0) 'a decisão excluída (tombstone) deve ser descartada'
    Assert-True (@($curation.classificacoes | Where-Object { $_.categoriaId -eq '30000000-0000-4000-8000-000000000004' }).Count -eq 0) 'classificações em categoria excluída devem ser descartadas'

    # Posições fracionárias preservadas; a ordem é sempre ordinal (maiúsculas antes de minúsculas).
    $positions = New-Object 'Collections.Generic.List[string]'
    foreach ($item in @($curation.itensPlaylist)) { $positions.Add([string]$item.posicao) }
    $positions.Sort([StringComparer]::Ordinal)
    Assert-True (($positions -join ',') -ceq 'B,Z,a,b') 'as posições da playlist devem ser preservadas e ordenáveis de forma ordinal'

    # Só contagens no log: a linha da importação precisa existir antes de procurar termos proibidos.
    $logFolder = Join-Path $env:ODT_DATA_ROOT 'Logs'
    Assert-True (Test-Path -LiteralPath $logFolder -PathType Container) 'a importação deve gravar no log do CRIVO'
    $logText = (Get-ChildItem -LiteralPath $logFolder -File | ForEach-Object { Get-Content -LiteralPath $_.FullName -Raw -Encoding UTF8 }) -join "`n"
    Assert-True ($logText -match 'Curadoria importada do CuePoint: 2 pesquisa\(s\), 5 faixa\(s\), 6 decisão\(ões\), 2 categoria\(s\), 1 playlist\(s\) em \d+ ms\.') 'o log deve registrar a importação só com contagens'
    foreach ($private in @('Faixa Um','Pesquisa Sintética','soundcloud.com','Playlist Sintética','Pico','Artista Sintético',$valid,$source)) { Assert-True (-not $logText.Contains($private)) "o log não deve conter títulos, nomes, URLs ou caminhos: $private" }

    # Reimportar não duplica.
    $firstJson = $json
    $again = Import-CuePointBackup -Path $valid
    $reimported = Get-CrivoCuration
    Assert-True ($again.Faixas -eq $summary.Faixas -and $again.Decisoes -eq $summary.Decisoes -and $again.ItensPlaylist -eq $summary.ItensPlaylist) 'reimportar deve dar as mesmas contagens'
    foreach ($collection in @('pesquisas','faixas','decisoes','categorias','classificacoes','playlists','itensPlaylist')) {
        $ids = @($reimported.$collection | ForEach-Object { $_.id })
        Assert-True ($ids.Count -eq @($ids | Select-Object -Unique).Count -and $ids.Count -eq @($curation.$collection).Count) "reimportar não deve duplicar $collection"
    }
    $secondJson = Get-Content -LiteralPath $curationPath -Raw -Encoding UTF8
    $stripDate = { param($text) $text -replace '"importadoEm":"[^"]*"', '' }
    Assert-True ((& $stripDate $firstJson) -ceq (& $stripDate $secondJson)) 'reimportar o mesmo arquivo deve gerar o mesmo conteúdo, salvo a data da importação'
    Assert-True (@(Get-ChildItem -LiteralPath (Get-CrivoCurationFolder) -Filter '*.tmp' -File).Count -eq 0) 'a gravação atômica não deve deixar temporários'

    # Variantes inválidas: erro claro e nenhum arquivo gravado.
    $invalidCases = [ordered]@{
        'invalido-formato.json' = 'Não é um backup do CuePoint'
        'invalido-versao-2.json' = 'Versão de backup não suportada: 2'
        'invalido-tabela-ausente.json' = 'Backup sem a tabela playlist_track'
        'invalido-referencia-quebrada.json' = 'Referência quebrada: decision.track_id'
        'invalido-json-truncado.json' = 'não é um JSON válido'
    }
    foreach ($name in $invalidCases.Keys) {
        Use-DataRoot ('Invalida-' + [IO.Path]::GetFileNameWithoutExtension($name))
        $message = $null
        try { Import-CuePointBackup -Path (Join-Path $source $name) | Out-Null } catch { $message = $_.Exception.Message }
        Assert-True ($null -ne $message -and $message.Contains($invalidCases[$name])) "$name deveria falhar com '$($invalidCases[$name])', mas deu '$message'"
        Assert-True (-not (Test-Path -LiteralPath (Get-CrivoCurationFolder))) "$name não deve gravar nada"
    }
    $missingMessage = $null
    try { Import-CuePointBackup -Path (Join-Path $source 'nao-existe.json') | Out-Null } catch { $missingMessage = $_.Exception.Message }
    Assert-True ($null -ne $missingMessage -and -not (Test-Path -LiteralPath (Get-CrivoCurationFolder))) 'um arquivo inexistente deve falhar sem gravar nada'
    Assert-True ($missingMessage.Contains('nao-existe.json') -and -not $missingMessage.Contains($source) -and -not $missingMessage.Contains($testRoot)) "a mensagem de backup ausente deve trazer só o nome do arquivo, sem o caminho: '$missingMessage'"
    $notUtf8 = Join-Path $source 'nao-utf8.json'
    [IO.File]::WriteAllBytes($notUtf8, [byte[]](0x7B, 0x22, 0x66, 0xE9, 0x22, 0x7D))
    $utf8Message = $null
    try { Import-CuePointBackup -Path $notUtf8 | Out-Null } catch { $utf8Message = $_.Exception.Message }
    Assert-True ($null -ne $utf8Message -and $utf8Message.Contains('UTF-8')) 'um arquivo fora de UTF-8 deve ser recusado'
    Remove-Item -LiteralPath $notUtf8 -Force

    # Uma importação inválida não estraga a curadoria já gravada.
    Use-DataRoot 'Valida'
    $beforeInvalid = Get-Sha256 $curationPath
    try { Import-CuePointBackup -Path (Join-Path $source 'invalido-versao-2.json') | Out-Null } catch {}
    Assert-True ((Get-Sha256 $curationPath) -eq $beforeInvalid) 'uma importação inválida deve manter a curadoria anterior intacta'

    # Gravação atômica: um temporário residual não corrompe a leitura.
    [IO.File]::WriteAllText("$curationPath.residual.tmp", '{"truncado":', [Text.UTF8Encoding]::new($false))
    Assert-True ((Get-CrivoCuration).versao -eq 1) 'um temporário residual não deve afetar a leitura'
    Remove-Item -LiteralPath "$curationPath.residual.tmp" -Force

    # curadoria.json ilegível gera erro claro; só a ausência do arquivo significa "nada importado".
    $unreadableCases = [ordered]@{ truncado = '{"versao":1,"faixas":['; vazio = ''; outroJson = '[1,2,3]'; semVersao = '{"faixas":[]}' }
    foreach ($name in $unreadableCases.Keys) {
        Use-DataRoot ('Corrompida-' + $name)
        [IO.Directory]::CreateDirectory((Get-CrivoCurationFolder)) | Out-Null
        [IO.File]::WriteAllText((Get-CrivoCurationPath), $unreadableCases[$name], [Text.UTF8Encoding]::new($false))
        $readMessage = $null
        try { Get-CrivoCuration | Out-Null } catch { $readMessage = $_.Exception.Message }
        Assert-True ($null -ne $readMessage -and $readMessage.Contains('ilegível ou corrompida')) "curadoria.json $name deve gerar erro de leitura, não ser tratado como ausente"
    }
    Use-DataRoot 'Corrompida-naoUtf8'
    [IO.Directory]::CreateDirectory((Get-CrivoCurationFolder)) | Out-Null
    [IO.File]::WriteAllBytes((Get-CrivoCurationPath), [byte[]](0x7B, 0x22, 0x66, 0xE9, 0x22, 0x3A, 0x31, 0x7D))
    $readMessage = $null
    try { Get-CrivoCuration | Out-Null } catch { $readMessage = $_.Exception.Message }
    Assert-True ($null -ne $readMessage -and $readMessage.Contains('ilegível ou corrompida')) 'curadoria.json fora de UTF-8 deve gerar erro de leitura'
    Use-DataRoot 'Valida'

    # Casos de mesclagem montados em memória sobre a fixture válida.
    $backup = Read-CuePointBackup -Path $valid
    $decisions = $backup['data']['entities']['decision']
    $copy = New-Object 'Collections.Generic.Dictionary[string,object]'
    foreach ($key in $decisions[2].Keys) { $copy[$key] = $decisions[2][$key] }
    $copy['id'] = '50000000-0000-4000-8000-000000000001'; $copy['track_id'] = $T3; $copy['decision'] = $false; $copy['updated_at'] = '2026-02-01T00:00:00.000Z'
    $backup['data']['entities']['decision'] = [object[]]($decisions + @($copy))
    $duplicate = ConvertTo-CrivoCuration -Backup $backup
    $both = @($duplicate.Curation.decisoes | Where-Object { $_.faixaId -eq $T3 -and $_.pesquisaId -eq $R1 })
    Assert-True ($both.Count -eq 1 -and -not $both[0].aprovada -and $both[0].emConflito -and $duplicate.Stats.DecisoesDuplicadas -eq 1) 'duas decisões que a mesclagem junta devem virar uma, a mais recente, em conflito'

    # A decisão descartada na mesclagem tinha _c divergente: a marca de conflito não pode sumir.
    $backup = Read-CuePointBackup -Path $valid
    $decisions = $backup['data']['entities']['decision']
    $older = New-Object 'Collections.Generic.Dictionary[string,object]'
    foreach ($key in $decisions[2].Keys) { $older[$key] = $decisions[2][$key] }
    $older['id'] = '50000000-0000-4000-8000-000000000002'; $older['track_id'] = $T3; $older['decision'] = $true; $older['updated_at'] = '2025-12-01T00:00:00.000Z'
    $older['_c'] = $decisions[3]['_c']
    $backup['data']['entities']['decision'] = [object[]]($decisions + @($older))
    $loserConflict = ConvertTo-CrivoCuration -Backup $backup
    $kept = @($loserConflict.Curation.decisoes | Where-Object { $_.faixaId -eq $T3 -and $_.pesquisaId -eq $R1 })
    Assert-True ($kept.Count -eq 1 -and $kept[0].id -eq [string]$decisions[2]['id'] -and $kept[0].aprovada -and $kept[0].emConflito) 'o conflito (_c) da decisão descartada na mesclagem deve ser mantido na que fica'

    # URL recusada pela normalização nunca vira url de fonte; fica só em urlRecusada.
    $backup = Read-CuePointBackup -Path $valid
    foreach ($track in $backup['data']['entities']['track']) {
        if ($track['id'] -eq $T5) { $track['soundcloud_url'] = 'https://soundcloud.com/artista-sintetico/sets/lista-inteira' }
        if ($track['id'] -eq $T2) { $track['soundcloud_url'] = 'https://example.com/artista-sintetico/faixa-dois' }
    }
    $rejected = ConvertTo-CrivoCuration -Backup $backup
    $source5 = @(@(Find-Record $rejected.Curation.faixas $T5)[0].fontes)
    Assert-True ($source5.Count -eq 1 -and $null -eq $source5[0].url -and $null -eq $source5[0].urn -and $source5[0].urlRecusada -eq 'https://soundcloud.com/artista-sintetico/sets/lista-inteira') 'a URL de set deve ficar só em urlRecusada, com url nula'
    Assert-True (@(Find-Record $rejected.Curation.faixas $T5)[0].provisoria) 'a provisória com URL recusada continua provisória'
    $source2 = @(@(Find-Record $rejected.Curation.faixas $T2)[0].fontes)
    Assert-True ($source2.Count -eq 1 -and $null -eq $source2[0].url -and $source2[0].urn -eq 'soundcloud:tracks:1002' -and $source2[0].urlRecusada -eq 'https://example.com/artista-sintetico/faixa-dois') 'a URL de outro domínio deve ficar só em urlRecusada, mantendo o urn'
    Assert-True ($rejected.Stats.UrlsRecusadas -eq 2) 'as URLs recusadas devem ser contadas'

    $backup = Read-CuePointBackup -Path $valid
    foreach ($track in $backup['data']['entities']['track']) { if ($track['id'] -eq $T3) { $track['merged_into'] = $TP } }
    $cycle = ConvertTo-CrivoCuration -Backup $backup
    Assert-True ($cycle.Stats.CiclosMesclagem -eq 2 -and $cycle.Stats.Mescladas -eq 0) 'um ciclo de merged_into deve ser detectado sem mesclar'
    Assert-True (@(Find-Record $cycle.Curation.faixas $TP).Count -eq 1 -and @(Find-Record $cycle.Curation.faixas $T3).Count -eq 1) 'as faixas do ciclo devem continuar como estão'

    # Esquecer a curadoria importada.
    Assert-True (Clear-CrivoCuration) 'esquecer deve remover curadoria.json'
    Assert-True (-not (Test-Path -LiteralPath $curationPath) -and -not (Clear-CrivoCuration) -and $null -eq (Get-CrivoCuration)) 'sem curadoria, esquecer e ler não devem falhar'

    # A origem continua inalterada.
    foreach ($path in $sourceHashes.Keys) { Assert-True ((Get-Sha256 $path) -eq $sourceHashes[$path]) "o backup de origem não pode mudar: $([IO.Path]::GetFileName($path))" }

    # Integração no ODT.ps1: módulos carregados e parâmetro de validação reservado para a FEAT 2.
    $odt = Join-Path $app 'ODT.ps1'
    $tokens = $null; $errors = $null
    $ast = [Management.Automation.Language.Parser]::ParseFile($odt, [ref]$tokens, [ref]$errors)
    Assert-True ($errors.Count -eq 0) 'o ODT.ps1 deve continuar sem erros de sintaxe'
    Assert-True (@($ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'ValidationCuePointBackup' }).Count -eq 1) 'o ODT.ps1 deve aceitar -ValidationCuePointBackup'
    $odtSource = Get-Content -LiteralPath $odt -Raw -Encoding UTF8
    Assert-True ($odtSource -match "'UsbRecovery','Curation','CuePointImport'\)\) \{") 'o ODT.ps1 deve carregar Curation e CuePointImport'

    Write-Output "CURADORIA IMPORTAÇÃO OK: $($summary.Pesquisas) pesquisas, $($summary.Faixas) faixas, $($summary.Decisoes) decisões, $($invalidCases.Count) variantes inválidas recusadas"
} finally {
    Remove-Item Env:ODT_DATA_ROOT -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $testRoot) {
        $resolved = [IO.Path]::GetFullPath($testRoot)
        $tempPrefix = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\') + '\'
        if ($resolved.StartsWith($tempPrefix, [StringComparison]::OrdinalIgnoreCase)) { Remove-Item -LiteralPath $resolved -Recurse -Force -ErrorAction SilentlyContinue }
    }
}
