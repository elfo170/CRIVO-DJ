#requires -Version 5.1
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$app = Split-Path -Parent $PSScriptRoot
$fixture = Join-Path $PSScriptRoot 'Fixtures\CuePoint\backup-valido.json'
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('CRIVO-CurationQueries-' + [guid]::NewGuid().ToString('N'))

function Assert-True { param([bool]$Condition, [string]$Message) if (-not $Condition) { throw "FALHOU: $Message" } }
function Get-Ids { param($Rows) (@($Rows | ForEach-Object { $_.FaixaId }) -join ',') }

# Ids da fixture (ver TestCurationImport.ps1).
$T1 = 'fd8695b4-1578-50e8-906e-e319474d89be'; $T2 = 'cb4ad22f-fa85-5660-871c-263a8b3c2872'
$T3 = 'c95dfd8d-0a0e-5064-a7fb-aa0e4ddeb3bf'; $T4 = 'decd95da-2306-5c0e-9865-e732617d5f73'
$T5 = '10000000-0000-4000-8000-0000000000a5'
$R1 = '20000000-0000-4000-8000-000000000001'; $R2 = '20000000-0000-4000-8000-000000000002'
$C1 = '30000000-0000-4000-8000-000000000001'; $C2 = '30000000-0000-4000-8000-000000000002'

try {
    $env:ODT_DATA_ROOT = Join-Path $testRoot 'Dados'
    Import-Module (Join-Path $app 'Modules\Curation.psm1') -Force
    Import-Module (Join-Path $app 'Modules\CuePointImport.psm1') -Force

    # Sem curadoria: as consultas devolvem listas vazias, sem erro.
    Assert-True ((Get-CurationResearchSummary -Curation $null).Count -eq 0) 'sem curadoria, o resumo deve ser vazio'
    Assert-True ((Get-CurationResearchTracks -Curation $null -ResearchId $R1).Count -eq 0) 'sem curadoria, a lista da pesquisa deve ser vazia'
    Assert-True ((Get-CurationAllTracks -Curation $null).Count -eq 0) 'sem curadoria, todas as músicas deve ser vazio'
    Assert-True ((Get-CurationCategoryList -Curation $null).Count -eq 0) 'sem curadoria, não há categorias'

    # As consultas leem o mesmo arquivo que a interface: curadoria.json gravado pela importação.
    Import-CuePointBackup -Path $fixture | Out-Null
    $curation = Get-CrivoCuration
    $sizeBefore = (Get-Item -LiteralPath (Get-CrivoCurationPath)).Length
    $hashBefore = (Get-FileHash -LiteralPath (Get-CrivoCurationPath) -Algorithm SHA256).Hash

    # Resumo por pesquisa: arquivadas só quando pedidas, sempre depois das ativas.
    $summary = Get-CurationResearchSummary -Curation $curation
    Assert-True ($summary.Count -eq 1 -and $summary[0].Id -eq $R1) 'sem arquivadas, só a pesquisa ativa deve aparecer'
    Assert-True ($summary[0].Aprovadas -eq 3 -and $summary[0].Rejeitadas -eq 1 -and $summary[0].Pendentes -eq 1) "contagens da pesquisa ativa incorretas: $($summary[0].Aprovadas)/$($summary[0].Rejeitadas)/$($summary[0].Pendentes)"
    $withArchived = Get-CurationResearchSummary -Curation $curation -IncludeArchived
    Assert-True ($withArchived.Count -eq 2 -and $withArchived[0].Id -eq $R1 -and $withArchived[1].Id -eq $R2) 'com arquivadas, a arquivada deve vir depois da ativa'
    Assert-True ($withArchived[1].Arquivada -and $withArchived[1].NomeExibido -eq 'Pesquisa Sintética B (arquivada)' -and $withArchived[1].Aprovadas -eq 1 -and $withArchived[1].Rejeitadas -eq 1 -and $withArchived[1].Pendentes -eq 1) 'contagens e rótulo da pesquisa arquivada incorretos'
    $totalApproved = 0; foreach ($row in $withArchived) { $totalApproved += $row.Aprovadas }
    Assert-True ($totalApproved -eq 4) 'a soma das aprovadas deve bater com a importação'

    # Abas de uma pesquisa, na ordem da decisão mais recente.
    Assert-True ((Get-Ids (Get-CurationResearchTracks -Curation $curation -ResearchId $R1 -Tab Aprovadas)) -eq "$T4,$T3,$T1") 'aprovadas da pesquisa A na ordem da decisão mais recente'
    Assert-True ((Get-Ids (Get-CurationResearchTracks -Curation $curation -ResearchId $R1 -Tab Rejeitadas)) -eq $T2) 'rejeitadas da pesquisa A'
    Assert-True ((Get-Ids (Get-CurationResearchTracks -Curation $curation -ResearchId $R1 -Tab Pendentes)) -eq $T4) 'pendentes de classificação da pesquisa A: aprovadas sem categoria'
    Assert-True ((Get-Ids (Get-CurationResearchTracks -Curation $curation -ResearchId $R2 -Tab Aprovadas)) -eq $T5) 'aprovadas da pesquisa arquivada'
    Assert-True ((Get-Ids (Get-CurationResearchTracks -Curation $curation -ResearchId $R2 -Tab Rejeitadas)) -eq $T1) 'rejeitadas da pesquisa arquivada'
    Assert-True ((Get-CurationResearchTracks -Curation $curation -ResearchId 'pesquisa-inexistente').Count -eq 0) 'pesquisa inexistente deve dar lista vazia'

    # Filtro de categorias: a faixa precisa ter todas as marcadas, naquela pesquisa.
    Assert-True ((Get-Ids (Get-CurationResearchTracks -Curation $curation -ResearchId $R1 -CategoryIds @($C1))) -eq "$T3,$T1") 'filtro por uma categoria'
    Assert-True ((Get-Ids (Get-CurationResearchTracks -Curation $curation -ResearchId $R1 -CategoryIds @($C1, $C2))) -eq $T1) 'o filtro exige todas as categorias marcadas'
    Assert-True ((Get-CurationResearchTracks -Curation $curation -ResearchId $R2 -CategoryIds @($C2)).Count -eq 0) 'classificação excluída não conta no filtro'
    Assert-True ((Get-CurationResearchTracks -Curation $curation -ResearchId $R1 -Tab Pendentes -CategoryIds @($C1)).Count -eq 0) 'pendentes não têm categoria, então o filtro as esvazia'

    # Busca em título + artista, sem diferenciar maiúsculas nem acentos.
    Assert-True ((Get-Ids (Get-CurationResearchTracks -Curation $curation -ResearchId $R1 -Search 'tres')) -eq $T3) 'a busca deve ignorar acentos'
    Assert-True ((Get-Ids (Get-CurationResearchTracks -Curation $curation -ResearchId $R1 -Search '  FAIXA UM ')) -eq $T1) 'a busca deve ignorar maiúsculas e espaços nas pontas'
    Assert-True ((Get-CurationResearchTracks -Curation $curation -ResearchId $R1 -Search 'artista sintético').Count -eq 3) 'a busca deve olhar o artista'
    Assert-True ((Get-CurationResearchTracks -Curation $curation -ResearchId $R1 -Search 'nada parecido').Count -eq 0) 'busca sem resultado'

    # Linhas prontas para a tabela.
    $rows = Get-CurationResearchTracks -Curation $curation -ResearchId $R1 -Tab Aprovadas
    $row1 = @($rows | Where-Object { $_.FaixaId -eq $T1 })[0]
    Assert-True ($row1.Titulo -eq 'Faixa Um' -and $row1.Artista -eq 'Artista Sintético' -and $row1.Categorias -eq 'Aquecimento • Pico' -and $row1.Decisao -eq 'Aprovada') 'linha da faixa com título, artista, categorias e decisão'
    Assert-True ($row1.Url -eq 'https://soundcloud.com/artista-sintetico/faixa-um' -and $row1.Aquisicao -eq '' -and -not $row1.Provisoria -and -not $row1.EmConflito -and $row1.ProvisoriaTexto -eq '' -and $row1.ConflitoTexto -eq '') 'URL normalizada, aquisição vazia e sem indicadores'
    $row4 = @($rows | Where-Object { $_.FaixaId -eq $T4 })[0]
    Assert-True ($row4.EmConflito -and $row4.ConflitoTexto -eq 'EM CONFLITO') 'a faixa com conflito deve ser indicada'
    $row5 = @(Get-CurationResearchTracks -Curation $curation -ResearchId $R2 -Tab Aprovadas)[0]
    Assert-True ($row5.Provisoria -and $row5.ProvisoriaTexto -eq 'PROVISÓRIA' -and $row5.Url -eq 'https://soundcloud.com/artista-sintetico/faixa-cinco') 'a provisória deve ser indicada, com a URL normalizada'

    # Todas as músicas, com a decisão de cada pesquisa visível.
    $all = Get-CurationAllTracks -Curation $curation
    Assert-True ((Get-Ids $all) -eq "$T4,$T3,$T2,$T1,$T5") "todas as músicas, sem arquivadas, na ordem da decisão mais recente: $(Get-Ids $all)"
    $all1 = @($all | Where-Object { $_.FaixaId -eq $T1 })[0]
    $all5 = @($all | Where-Object { $_.FaixaId -eq $T5 })[0]
    Assert-True ($all1.Decisao -eq 'Pesquisa Sintética A: aprovada' -and $all5.Decisao -eq '') 'sem arquivadas, a decisão da pesquisa arquivada não aparece'
    $allArchived = Get-CurationAllTracks -Curation $curation -IncludeArchived
    Assert-True ((Get-Ids $allArchived) -eq "$T1,$T5,$T4,$T3,$T2") "todas as músicas com arquivadas: $(Get-Ids $allArchived)"
    Assert-True (@($allArchived | Where-Object { $_.FaixaId -eq $T1 })[0].Decisao -eq 'Pesquisa Sintética A: aprovada • Pesquisa Sintética B: rejeitada') 'a decisão por pesquisa deve listar cada pesquisa'
    Assert-True ((Get-Ids (Get-CurationAllTracks -Curation $curation -CategoryIds @($C1, $C2))) -eq $T1) 'todas as músicas: o filtro exige todas as categorias'
    Assert-True ((Get-Ids (Get-CurationAllTracks -Curation $curation -Search 'cinco')) -eq $T5) 'todas as músicas: busca'

    # Categorias para o filtro, em ordem alfabética.
    $categories = Get-CurationCategoryList -Curation $curation
    Assert-True ((@($categories | ForEach-Object { $_.Nome }) -join ',') -eq 'Aquecimento,Pico' -and $categories[0].Id -eq $C2) 'categorias em ordem alfabética com o id'

    # urlRecusada nunca vira URL de abrir nem aparece nas linhas.
    $backup = Read-CuePointBackup -Path $fixture
    foreach ($track in $backup['data']['entities']['track']) { if ($track['id'] -eq $T5) { $track['soundcloud_url'] = 'https://soundcloud.com/artista-sintetico/sets/lista-inteira' } }
    $rejected = (ConvertTo-CrivoCuration -Backup $backup).Curation
    $rejectedRows = Get-CurationAllTracks -Curation $rejected -IncludeArchived
    $rejectedRow = @($rejectedRows | Where-Object { $_.FaixaId -eq $T5 })[0]
    Assert-True ($null -eq $rejectedRow.Url) 'sem URL normalizada, a linha não tem URL para abrir'
    Assert-True (-not (($rejectedRow | ConvertTo-Json -Compress).Contains('lista-inteira'))) 'a URL recusada não pode aparecer na linha'
    Assert-True ($null -eq (Get-CurationTrackUrl -Track ([pscustomobject]@{ fontes = @([pscustomobject]@{ url = 'https://soundcloud.com/artista/sets/lista' }) }))) 'uma URL não normalizada em fontes.url também é ignorada'
    Assert-True ((Get-CurationTrackUrl -Track ([pscustomobject]@{ fontes = @([pscustomobject]@{ url = $null; urlRecusada = 'https://soundcloud.com/artista/faixa' }) })) -eq $null) 'urlRecusada nunca é usada, mesmo parecendo válida'
    # O modelo em memória (dicionários) dá o mesmo resultado que o arquivo lido.
    $memory = (ConvertTo-CrivoCuration -Backup (Read-CuePointBackup -Path $fixture)).Curation
    Assert-True ((Get-Ids (Get-CurationResearchTracks -Curation $memory -ResearchId $R1)) -eq "$T4,$T3,$T1") 'as consultas devem aceitar o modelo em memória'
    Assert-True ((Get-CurationResearchSummary -Curation $memory -IncludeArchived).Count -eq 2) 'o resumo deve aceitar o modelo em memória'
    # Trocar de curadoria refaz os índices.
    Assert-True ((Get-Ids (Get-CurationResearchTracks -Curation $curation -ResearchId $R1)) -eq "$T4,$T3,$T1") 'voltar à curadoria do arquivo deve usar os índices dela'

    # As consultas são só leitura.
    Assert-True ((Get-FileHash -LiteralPath (Get-CrivoCurationPath) -Algorithm SHA256).Hash -eq $hashBefore -and (Get-Item -LiteralPath (Get-CrivoCurationPath)).Length -eq $sizeBefore) 'as consultas não podem alterar curadoria.json'

    Write-Output "CURADORIA CONSULTAS OK: $($withArchived.Count) pesquisas, abas, categorias, busca e todas as músicas"
} finally {
    Remove-Item Env:ODT_DATA_ROOT -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $testRoot) { Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue }
}
