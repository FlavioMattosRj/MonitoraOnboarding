<#
.SYNOPSIS
    Monitora o provisionamento (onboarding) da máquina em que é executado.
.DESCRIPTION
    Requer o Windows PowerShell 5.1. Sem parâmetros, abre a janela do monitor com
    o onboarding real (fonte de produção, ainda não implementada); com -Demo,
    com um onboarding simulado.

    Códigos de saída:
      0  sucesso
      1  falha na sincronização ou ao abrir a janela
      2  parâmetro desconhecido ou combinação inválida
      3  nenhuma inscrição em MDM foi encontrada
      4  versão do PowerShell não suportada
.PARAMETER Sync
    Pede a sincronização com Empresa/Escola (MDM) e aguarda o término.
.PARAMETER Demo
    Abre a janela do monitor com um onboarding simulado (fonte de
    demonstração). Não consulta nem altera a máquina e tem precedência sobre
    -Sync.
.PARAMETER Maquinas
    Outros hostnames a acompanhar, separados por vírgula. O computador atual é
    sempre o primeiro da lista.

    A lista de máquinas da janela é salva em
    %LOCALAPPDATA%\MonitorProvisionamento\maquinas.txt e restaurada na próxima
    execução. Para recomeçar só com o computador atual, apague esse arquivo.
.PARAMETER Ajuda
    Mostra as opções do script. Também aceita -Help.
.EXAMPLE
    .\monitorProvisionamento.ps1
.EXAMPLE
    .\monitorProvisionamento.ps1 -Maquinas PC-01,PC-02
.EXAMPLE
    .\monitorProvisionamento.ps1 -Sync
#>

# Sem [CmdletBinding()] de propósito: assim um parâmetro desconhecido chega em
# $args e o script responde com a ajuda, em vez de um erro do PowerShell.
#
# $ValorSolto recebe um valor passado sem nome de parâmetro. Sem ele, o
# PowerShell o atribuiria a -Maquinas: ".\script ajuda" incluiria uma máquina
# chamada AJUDA. Por vir antes de -Maquinas, é sempre ele que recebe o valor.
param(
    [string]$ValorSolto,
    [switch]$Sync,
    [switch]$Demo,
    [string[]]$Maquinas,
    [Alias('Help')]
    [switch]$Ajuda
)

$TempoLimiteSyncSegundos = 120
$IntervaloConsultaSegundos = 2

# ----- Fonte de informações do onboarding: configuração -----
#
# A fonte informa os estados do onboarding de cada máquina. O resto do
# programa só a conhece por esta configuração: o programa principal escolhe
# uma fonte pelo nome e a entrega ao monitoramento (Get-FonteOnboarding).
#
# Toda a comunicação com a fonte é por texto: as funções recebem e devolvem
# só strings, e o monitoramento converte para texto tudo o que recebe dela. O
# que a fonte precisar guardar entre as chamadas (no Demo, a thread do
# simulador de cada máquina) fica dentro dela, identificado pelo texto da
# conexão.
#
# Cada fonte é uma tabela com:
#   Estados    enumera os nomes dos estados, em ordem. O último encerra a
#              parte da fonte; depois dele vêm os estados por tempo
#              ($EstadosPorTempo). Executado uma vez, ao escolher a fonte.
#   Iniciar    recebe o hostname, começa a acompanhá-lo e devolve o texto da
#              "conexão", que identifica esse acompanhamento nas outras duas
#              funções. Pode ser o próprio hostname.
#   Consultar  recebe o texto da conexão e devolve o nome do estado atual, um
#              dos de Estados. Deve ser rápida: roda na thread da janela. Gera
#              uma exceção em caso de falha.
#   Encerrar   recebe o texto da conexão e libera o que a fonte guardou para
#              ela. Não é chamada se a conexão for vazia.
$FontesOnboarding = @{
    # Demonstração: o simulador (seção "Fonte de demonstração"). Percorre os
    # estados do onboarding híbrido no Microsoft 365, do AD ao Defender,
    # avançando sozinho, em tempo aleatório.
    Demo     = @{
        Estados   = { 'Active Directory OK'; 'Entra ID OK'; 'Intune OK'; 'Defender OK' }
        Iniciar   = { param($Nome) Start-FonteDemo $Nome }
        Consultar = { param($Conexao) Get-EstadoFonteDemo $Conexao }
        Encerrar  = { param($Conexao) Stop-FonteDemo $Conexao }
    }
    # Produção: o onboarding real, ainda não implementado (seção "Fonte de
    # produção")
    Producao = @{
        Estados   = { Get-EstadosFonteProducao }
        Iniciar   = { param($Nome) Start-FonteProducao $Nome }
        Consultar = { param($Conexao) Get-EstadoFonteProducao $Conexao }
        Encerrar  = { param($Conexao) Stop-FonteProducao $Conexao }
    }
}

# Fonte usada sem -Demo: a de produção. -Demo usa a de demonstração.
$FontePadrao = 'Producao'

# ----- Estados do onboarding -----

# Depois do último estado da fonte, vêm estes, alcançados só pela passagem
# do tempo, nesta ordem. Segundos: espera a partir da chegada ao estado anterior;
# com 15 e 20, "Equipamento OK" vem 35 segundos depois do último estado da
# fonte.
# Os horários são salvos e sobrevivem a reboot e hibernação (ver "Estados por
# tempo", mais abaixo).
$EstadosPorTempo = @(
    @{ Nome = 'Aplicando Políticas'; Segundos = 15 }
    @{ Nome = 'Equipamento OK';      Segundos = 20 }
)

# Máquinas acompanhadas e a fonte que informa os estados (ver Monitoramento)
$script:Monitoradas = @()
$script:Fonte = $null

# Horários das transições por tempo, salvos na área local do usuário. Fica
# desligado se o arquivo existir mas não puder ser lido, para não sobrescrevê-lo.
# A demonstração usa outro arquivo, para não se misturar ao onboarding real.
$ArquivoHorarios = if ($env:LOCALAPPDATA) {
    Join-Path $env:LOCALAPPDATA "MonitorProvisionamento\$(if ($Demo) { 'horarios-demo.txt' } else { 'horarios.txt' })"
}
$script:SalvarHorarios = [bool]$ArquivoHorarios
$script:HorariosSalvos = $null

# Lista salva entre execuções, um hostname por linha. Fica desligada se o
# arquivo existir mas não puder ser lido, para não sobrescrevê-lo.
$ArquivoMaquinas = if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'MonitorProvisionamento\maquinas.txt' }
$script:SalvarLista = [bool]$ArquivoMaquinas

# Única saída de mensagens do script. Sem console, escrever na tela pode gerar
# exceção; nesse caso a mensagem é descartada e a execução continua.
function Write-Mensagem {
    param([string]$Texto = '')

    try { Write-Host $Texto -ErrorAction Stop } catch { }
}

function Show-Ajuda {
    Write-Mensagem 'Monitor de Provisionamento'
    Write-Mensagem
    Write-Mensagem 'Uso:'
    Write-Mensagem '  .\monitorProvisionamento.ps1 [opções]'
    Write-Mensagem
    Write-Mensagem 'Opções (maiúsculas e minúsculas são equivalentes):'
    Write-Mensagem '  -Demo    Abre a janela do monitor com um onboarding simulado.'
    Write-Mensagem '  -Maquinas PC-01,PC-02'
    Write-Mensagem '           Já começa também com estas máquinas.'
    Write-Mensagem '  -Sync    Pede a sincronização com Empresa/Escola (MDM).'
    Write-Mensagem '  -Ajuda   Mostra esta ajuda. Também aceita -Help.'
    Write-Mensagem
    Write-Mensagem 'Sem opções, abre a janela do monitor com o onboarding real.'
}

# Pede a sincronização MDM e devolve o código de saída do script.
function Invoke-Sincronizacao {
    # O PowerShell 7 não carrega as APIs do Windows usadas aqui
    if ($PSVersionTable.PSEdition -ne 'Desktop') {
        Write-Mensagem 'A sincronização requer o Windows PowerShell 5.1 (powershell.exe).'
        return 4
    }

    Write-Mensagem "Pedindo a sincronização de $env:COMPUTERNAME..."

    try {
        [void][Windows.Management.MdmSessionManager, Windows.Management, ContentType = WindowsRuntime]
        $sessao = [Windows.Management.MdmSessionManager]::TryCreateSession()
    }
    catch {
        Write-Mensagem "Falha ao criar a sessão MDM: $($_.Exception.Message)"
        return 1
    }

    if ($null -eq $sessao) {
        Write-Mensagem 'Não foi possível sincronizar: nenhuma inscrição em MDM foi encontrada.'
        return 3
    }

    try {
        [void]$sessao.StartAsync()

        $relogio = [Diagnostics.Stopwatch]::StartNew()
        while ("$($sessao.State)" -ne 'Completed') {
            if ($relogio.Elapsed.TotalSeconds -ge $TempoLimiteSyncSegundos) {
                Write-Mensagem "A sincronização não terminou em $TempoLimiteSyncSegundos segundos (estado: $($sessao.State))."
                return 1
            }
            Start-Sleep -Milliseconds 500
        }

        if ($sessao.ExtendedError) {
            Write-Mensagem "A sincronização terminou com erro: $($sessao.ExtendedError.Message)"
            return 1
        }
    }
    catch {
        Write-Mensagem "Falha na sincronização: $($_.Exception.Message)"
        return 1
    }

    Write-Mensagem 'Sincronização concluída.'
    return 0
}

# ----- Fonte de demonstração (Demo): o simulador -----

# Devolve, em ordem, os estados da fonte de demonstração, os da configuração.
function Get-EstadosOnboarding {
    @(& $FontesOnboarding.Demo.Estados)
}

# Inicia o simulador em uma thread isolada (runspace). Ela avança um estado a
# cada 15 a 30 segundos, em tempo aleatório, e para no último.
function Start-Simulador {
    $estados = Get-EstadosOnboarding
    $dados = [hashtable]::Synchronized(@{
        Estados = $estados
        Estado  = $estados[0]
    })

    # Só os comandos que a thread usa: um runspace completo gasta bem mais memória
    $sessao = [Management.Automation.Runspaces.InitialSessionState]::Create()
    $sessao.LanguageMode = 'FullLanguage'
    foreach ($comando in Get-Command Start-Sleep, Get-Random -CommandType Cmdlet) {
        $sessao.Commands.Add([Management.Automation.Runspaces.SessionStateCmdletEntry]::new(
            $comando.Name, $comando.ImplementingType, $null))
    }

    $runspace = [runspacefactory]::CreateRunspace($sessao)
    $runspace.Open()
    $runspace.SessionStateProxy.SetVariable('dados', $dados)

    $ps = [powershell]::Create()
    $ps.Runspace = $runspace
    [void]$ps.AddScript({
        for ($i = 1; $i -lt $dados.Estados.Count; $i++) {
            Start-Sleep -Milliseconds (Get-Random -Minimum 15000 -Maximum 30001)
            $dados.Estado = $dados.Estados[$i]
        }
    })

    [pscustomobject]@{
        Dados      = $dados
        Runspace   = $runspace
        PowerShell = $ps
        Execucao   = $ps.BeginInvoke()
    }
}

# Devolve o texto do estado atual. Consultar não faz o simulador avançar.
function Get-EstadoOnboarding {
    param($Simulador)

    # Lido antes do estado: se já terminou, o estado lido é o definitivo
    $terminou = $Simulador.Execucao.IsCompleted
    $estado = $Simulador.Dados.Estado

    if ($terminou -and $estado -ne $Simulador.Dados.Estados[-1]) {
        throw 'O simulador parou antes do último estado.'
    }
    $estado
}

# Interrompe o simulador, se ainda estiver rodando, e encerra a thread.
function Stop-Simulador {
    param($Simulador)

    $Simulador.PowerShell.Stop()
    $Simulador.PowerShell.Dispose()
    $Simulador.Runspace.Dispose()
}

# Simuladores em andamento, cada um identificado pelo texto da sua conexão.
# Só a fonte de demonstração os conhece: o resto do programa recebe e passa
# apenas esse texto (ver a configuração no início do script).
$script:Simuladores = @{}

# Começa a simular o onboarding de uma máquina. Devolve o texto da conexão:
# o próprio hostname.
function Start-FonteDemo {
    param([string]$Nome)

    if ($script:Simuladores.ContainsKey($Nome)) { Stop-FonteDemo $Nome }
    $script:Simuladores[$Nome] = Start-Simulador
    $Nome
}

# Devolve o nome do estado atual da simulação identificada pela conexão.
function Get-EstadoFonteDemo {
    param([string]$Conexao)

    $simulador = $script:Simuladores[$Conexao]
    if (-not $simulador) { throw "Simulação desconhecida: '$Conexao'." }
    [string](Get-EstadoOnboarding $simulador)
}

# Encerra a simulação identificada pela conexão e libera a thread dela.
function Stop-FonteDemo {
    param([string]$Conexao)

    $simulador = $script:Simuladores[$Conexao]
    if (-not $simulador) { return }
    $script:Simuladores.Remove($Conexao)
    Stop-Simulador $simulador
}

# ----- Fonte de produção (Producao): o onboarding real, a implementar -----
#
# Mesmo formato da fonte de demonstração (ver a configuração no início do
# script): todas as funções recebem e devolvem só texto. Enquanto não for
# implementada, informa só dois estados provisórios e fica sempre no
# primeiro.

# Devolve, em ordem, os nomes dos estados do onboarding real.
function Get-EstadosFonteProducao {
    # A implementar: devolver, do primeiro ao último, os nomes dos estados que
    # Get-EstadoFonteProducao pode informar. Exemplo, no onboarding híbrido:
    #   'Active Directory OK', 'Entra ID OK', 'Intune OK', 'Defender OK'
    # O último encerra a parte da fonte e dá início aos estados por tempo. No
    # agente, um deles deve ser $EstadoAcaoEntraID, que dispara o gpupdate e a
    # sincronização.

    # Provisório, até a implementação:
    'Não implementado'
    'Ainda não implementado'
}

# Começa a acompanhar o onboarding de uma máquina e devolve o texto da
# "conexão".
function Start-FonteProducao {
    param([string]$Nome)

    # A implementar: preparar o que a consulta precisa para a máquina $Nome e
    # devolver um texto que identifique esse acompanhamento; o mais simples é
    # o próprio hostname. Se for preciso guardar objetos entre as consultas
    # (uma sessão remota, um resultado em cache), guarde-os numa tabela do
    # script indexada por esse texto, como a fonte de demonstração faz com
    # os simuladores ($script:Simuladores). Ideias:
    #   - a própria máquina (o agente): nada a abrir; devolver o hostname.
    #   - outra máquina (o monitor): abrir uma sessão remota, como
    #     New-CimSession ou New-PSSession, ou preparar consultas ao AD, ao
    #     Entra ID ou ao Intune (Microsoft Graph).
    # Não deve demorar: roda na thread da janela. Uma falha deve gerar uma
    # exceção; a máquina fica marcada com falha.
    # Sem retorno, a conexão fica vazia e Stop-FonteProducao não é chamada.
}

# Devolve o nome do estado atual do onboarding.
function Get-EstadoFonteProducao {
    param([string]$Conexao)

    # A implementar: verificar, do último estado para o primeiro, qual já foi
    # alcançado e devolver o nome dele, exatamente como em
    # Get-EstadosFonteProducao (inclusive maiúsculas e minúsculas).
    # Verificações possíveis, na própria máquina:
    #   - Active Directory: (Get-CimInstance Win32_ComputerSystem).PartOfDomain
    #   - Entra ID: "AzureAdJoined : YES" na saída de dsregcmd /status
    #   - Intune: uma inscrição MDM em HKLM:\SOFTWARE\Microsoft\Enrollments
    #   - Defender for Endpoint: OnboardingState = 1 em
    #     HKLM:\SOFTWARE\Microsoft\Windows Advanced Threat Protection\Status
    # Deve ser rápida: roda na thread da janela, a cada consulta. Verificações
    # lentas, como o dsregcmd, devem ser espaçadas ou feitas em segundo plano.
    # Uma falha deve gerar uma exceção.

    # Provisório, até a implementação: sempre o primeiro estado
    'Não implementado'
}

# Libera os recursos da conexão.
function Stop-FonteProducao {
    param([string]$Conexao)

    # A implementar: liberar o que Start-FonteProducao guardou para esta
    # conexão (sessões remotas, threads, arquivos temporários) e retirá-lo da
    # tabela do script. Chamada quando a máquina chega ao último estado da
    # fonte, é removida ou falha, e ao fechar o programa. Não é chamada se a
    # conexão for vazia.
}

# ----- Escolha da fonte -----

# Monta, a partir da configuração, a fonte com o nome dado ('Demo' ou
# 'Producao'), no formato que o monitoramento usa: os estados já enumerados.
function Get-FonteOnboarding {
    param([string]$Nome)

    $configuracao = $FontesOnboarding[$Nome]
    if (-not $configuracao) { throw "Fonte de informações do onboarding desconhecida: '$Nome'." }

    $estados = [string[]]@(& $configuracao.Estados)
    if ($estados.Count -eq 0) { throw "A fonte '$Nome' não informou nenhum estado." }

    @{
        Estados   = $estados
        Iniciar   = $configuracao.Iniciar
        Consultar = $configuracao.Consultar
        Encerrar  = $configuracao.Encerrar
    }
}

# ----- Monitoramento: não depende da fonte nem da interface -----
#
# $script:Fonte é a fonte em uso, montada por Get-FonteOnboarding a partir da
# configuração do início do script ($FontesOnboarding).

# Devolve o motivo pelo qual o nome não pode ser incluído, ou vazio se puder.
function Test-NomeMaquina {
    param([string]$Nome)

    $Nome = $Nome.Trim()
    if ($Nome -notmatch '^[A-Za-z0-9_-]{1,15}$') {
        return 'Use de 1 a 15 letras sem acento, números ou hífens.'
    }
    if ($Nome -in $script:Monitoradas.Nome) { return 'Esta máquina já está na lista.' }
    return ''
}

# Devolve os hostnames salvos na execução anterior; nada, se não houver arquivo.
function Read-ListaMaquinas {
    if (-not $ArquivoMaquinas -or -not (Test-Path -LiteralPath $ArquivoMaquinas -PathType Leaf)) { return }

    try {
        [IO.File]::ReadAllLines($ArquivoMaquinas) | ForEach-Object { $_.Trim() } | Where-Object { $_ }
    }
    catch {
        $script:SalvarLista = $false
        Write-Mensagem "Não foi possível ler a lista salva em $ArquivoMaquinas`: $($_.Exception.Message)"
        Write-Mensagem 'As alterações desta execução não serão salvas.'
    }
}

# Grava a lista atual de máquinas. Chamada a cada inclusão ou remoção.
function Save-ListaMaquinas {
    if (-not $script:SalvarLista) { return }

    try {
        [void][IO.Directory]::CreateDirectory((Split-Path $ArquivoMaquinas))
        # Grava em um arquivo temporário e troca: uma falha no meio não corrompe a lista.
        # [NullString]::Value, e não $null, que o PowerShell passaria como texto vazio.
        $temporario = "$ArquivoMaquinas.tmp"
        [IO.File]::WriteAllLines($temporario, [string[]]@($script:Monitoradas.Nome))
        if (Test-Path -LiteralPath $ArquivoMaquinas) { [IO.File]::Replace($temporario, $ArquivoMaquinas, [NullString]::Value) }
        else { [IO.File]::Move($temporario, $ArquivoMaquinas) }
    }
    catch {
        Write-Mensagem "Não foi possível salvar a lista de máquinas em $ArquivoMaquinas`: $($_.Exception.Message)"
    }
}

# Inclui um hostname e começa a acompanhá-lo. Pode ser chamada a qualquer momento.
function Add-Maquina {
    param([string]$Nome)

    $motivo = Test-NomeMaquina $Nome
    if ($motivo) {
        Write-Mensagem "Máquina '$Nome' ignorada. $motivo"
        return
    }

    $Nome = $Nome.Trim().ToUpperInvariant()
    $maquina = [pscustomobject]@{
        Nome     = $Nome
        Atual    = $Nome -eq $env:COMPUTERNAME
        Estado   = 'Sem informação'
        Posicao  = -1         # posição do estado na lista da fonte; -1 = desconhecido
        Total    = @(Get-EstadosPossiveis).Count
        Situacao = 'Ativa'    # Ativa, Concluida ou Falha
        Conexao  = $null      # texto devolvido por Iniciar; vazio = sem conexão
        Fase     = 'Fonte'    # Fonte ou Tempo (ver Estados por tempo)
        Horarios = $null
    }
    $script:Monitoradas += $maquina
    Save-ListaMaquinas
    if (Resume-FasePorTempo $maquina) { return }

    try { $maquina.Conexao = [string](& $script:Fonte.Iniciar $Nome) }
    catch {
        Set-Falha $maquina $_.Exception.Message
        return
    }
    Update-Maquina $maquina
}

# Deixa de acompanhar a máquina e libera os recursos da fonte (no -Demo, a thread).
function Stop-Monitoramento {
    param($Maquina)

    if (-not $Maquina.Conexao) { return }

    try { & $script:Fonte.Encerrar ([string]$Maquina.Conexao) }
    catch { Write-Mensagem "$($Maquina.Nome): falha ao encerrar: $($_.Exception.Message)" }
    $Maquina.Conexao = $null
}

# Remove uma máquina em qualquer estado, exceto o computador atual.
function Remove-Maquina {
    param([string]$Nome)

    foreach ($maquina in @($script:Monitoradas | Where-Object { $_.Nome -eq $Nome -and -not $_.Atual })) {
        Stop-Monitoramento $maquina
        $script:Monitoradas = @($script:Monitoradas | Where-Object Nome -ne $maquina.Nome)
        Save-ListaMaquinas
        Set-HorariosSalvos $maquina.Nome $null
    }
}

# Remove as máquinas que chegaram ao último estado, exceto o computador atual.
function LimpaConcluidos {
    $removidas = @($script:Monitoradas | Where-Object { $_.Situacao -eq 'Concluida' -and -not $_.Atual })
    $script:Monitoradas = @($script:Monitoradas | Where-Object { $_.Situacao -ne 'Concluida' -or $_.Atual })
    Save-ListaMaquinas
    foreach ($maquina in $removidas) { Set-HorariosSalvos $maquina.Nome $null }
}

function Write-Evento {
    param($Maquina, [string]$Texto)

    Write-Mensagem "$($Maquina.Nome.PadRight(15))  $(Get-Date -Format 'HH:mm:ss')  $Texto"
}

function Set-Falha {
    param($Maquina, [string]$Motivo)

    $Maquina.Situacao = 'Falha'
    $Maquina.Estado = "Falha: $Motivo"
    Write-Evento $Maquina $Maquina.Estado
    Stop-Monitoramento $Maquina
}

# ----- Estados por tempo: depois do último estado da fonte -----
#
# Quando a máquina chega ao último estado da fonte, os horários das transições
# de $EstadosPorTempo são calculados e salvos, e a fonte deixa de ser
# consultada. Daí em diante, o estado depende só do relógio: depois de um
# reboot, de uma hibernação ou de o programa ficar fechado, a máquina retoma
# direto no estado correspondente à hora atual.
#
# Arquivo de horários: uma linha por máquina, no formato
#   HOSTNAME|horário do 1º estado por tempo|horário do 2º|...
# com os horários em UTC, no formato ISO 8601, imune a mudanças de fuso e de
# horário de verão.

# Hora atual em UTC. Isolada em uma função para os testes poderem simulá-la.
function Get-Agora {
    [DateTime]::UtcNow
}

# Horários em que cada estado por tempo começa, a partir do início dado.
function New-HorariosPorTempo {
    param([DateTime]$Inicio)

    $horario = $Inicio
    foreach ($etapa in $EstadosPorTempo) {
        $horario = $horario.AddSeconds($etapa.Segundos)
        $horario
    }
}

# Carrega os horários salvos, uma vez por execução. Linhas inválidas, ou de
# uma versão com outra quantidade de estados por tempo, são ignoradas.
function Initialize-Horarios {
    if ($null -ne $script:HorariosSalvos) { return }
    $script:HorariosSalvos = @{}    # chave sem diferença entre maiúsculas e minúsculas
    if (-not $ArquivoHorarios -or -not (Test-Path -LiteralPath $ArquivoHorarios -PathType Leaf)) { return }

    try { $linhas = [IO.File]::ReadAllLines($ArquivoHorarios) }
    catch {
        # Não grava nada nesta execução, para não apagar o que não pôde ser lido
        $script:SalvarHorarios = $false
        Write-Mensagem "Não foi possível ler os horários salvos em $ArquivoHorarios`: $($_.Exception.Message)"
        Write-Mensagem 'As alterações desta execução não serão salvas.'
        return
    }

    foreach ($linha in $linhas) {
        $partes = $linha.Trim() -split '\|'
        if ($partes.Count -ne @($EstadosPorTempo).Count + 1 -or -not $partes[0]) { continue }
        try {
            $horarios = foreach ($texto in $partes[1..($partes.Count - 1)]) {
                [DateTime]::Parse($texto, [Globalization.CultureInfo]::InvariantCulture,
                    [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
            }
            $script:HorariosSalvos[$partes[0]] = @($horarios)
        }
        catch { }
    }
}

# Grava todos os horários conhecidos. Uma falha só é avisada.
function Save-ArquivoHorarios {
    if (-not $script:SalvarHorarios) { return }

    try {
        [void][IO.Directory]::CreateDirectory((Split-Path $ArquivoHorarios))
        $linhas = foreach ($nome in $script:HorariosSalvos.Keys) {
            (@($nome) + @($script:HorariosSalvos[$nome] | ForEach-Object { $_.ToString('o') })) -join '|'
        }
        # Grava em um arquivo temporário e troca: uma falha no meio não corrompe o arquivo.
        # [NullString]::Value, e não $null, que o PowerShell passaria como texto vazio.
        $temporario = "$ArquivoHorarios.tmp"
        [IO.File]::WriteAllLines($temporario, [string[]]@($linhas))
        if (Test-Path -LiteralPath $ArquivoHorarios) { [IO.File]::Replace($temporario, $ArquivoHorarios, [NullString]::Value) }
        else { [IO.File]::Move($temporario, $ArquivoHorarios) }
    }
    catch {
        Write-Mensagem "Não foi possível salvar os horários em $ArquivoHorarios`: $($_.Exception.Message)"
    }
}

# Horários salvos de uma máquina, ou nada.
function Get-HorariosSalvos {
    param([string]$Nome)

    Initialize-Horarios
    $script:HorariosSalvos[$Nome]
}

# Salva os horários de uma máquina; sem horários, apaga o registro dela.
function Set-HorariosSalvos {
    param([string]$Nome, $Horarios)

    Initialize-Horarios
    if ($Horarios) { $script:HorariosSalvos[$Nome] = @($Horarios) }
    elseif ($script:HorariosSalvos.ContainsKey($Nome)) { $script:HorariosSalvos.Remove($Nome) }
    else { return }
    Save-ArquivoHorarios
}

# Atualiza o estado de uma máquina na fase por tempo, pela hora atual.
function Update-EstadoPorTempo {
    param($Maquina)

    $agora = Get-Agora
    $estado = $script:Fonte.Estados[-1]
    for ($i = 0; $i -lt @($EstadosPorTempo).Count; $i++) {
        if ($agora -ge $Maquina.Horarios[$i]) { $estado = $EstadosPorTempo[$i].Nome }
    }

    if ($estado -ne $Maquina.Estado) {
        $Maquina.Estado = $estado
        $Maquina.Posicao = [array]::IndexOf(@(Get-EstadosPossiveis), $estado)
        Write-Evento $Maquina $estado
    }

    if ($Maquina.Posicao -eq $Maquina.Total - 1) {
        $Maquina.Situacao = 'Concluida'
    }
}

# Começa a fase por tempo: salva os horários e libera a fonte (no -Demo, a thread).
function Start-FasePorTempo {
    param($Maquina)

    $Maquina.Horarios = @(New-HorariosPorTempo (Get-Agora))
    Set-HorariosSalvos $Maquina.Nome $Maquina.Horarios
    Stop-Monitoramento $Maquina
    $Maquina.Fase = 'Tempo'
    Update-EstadoPorTempo $Maquina
}

# Retoma a fase por tempo de uma máquina com horários salvos, sem consultar a
# fonte. Devolve $true se retomou.
function Resume-FasePorTempo {
    param($Maquina)

    $horarios = Get-HorariosSalvos $Maquina.Nome
    if (-not $horarios) { return $false }

    $Maquina.Horarios = @($horarios)
    $Maquina.Fase = 'Tempo'
    Write-Evento $Maquina 'Retomando pelos horários salvos'
    Update-EstadoPorTempo $Maquina
    return $true
}

# Consulta a máquina. No último estado da fonte, passa aos estados por tempo;
# em falha, interrompe o acompanhamento.
function Update-Maquina {
    param($Maquina)

    # Na fase por tempo, a fonte já não é consultada
    if ($Maquina.Fase -eq 'Tempo') {
        Update-EstadoPorTempo $Maquina
        return
    }

    try { $estado = [string](& $script:Fonte.Consultar ([string]$Maquina.Conexao)) }
    catch {
        Set-Falha $Maquina $_.Exception.Message
        return
    }

    if ($estado -ne $Maquina.Estado) {
        $Maquina.Estado = $estado
        $Maquina.Posicao = [array]::IndexOf($script:Fonte.Estados, $estado)
        Write-Evento $Maquina $estado
    }

    # No último estado da fonte, começam os estados por tempo
    if ($estado -eq $script:Fonte.Estados[-1]) {
        Start-FasePorTempo $Maquina
    }
}

# Textos de todos os estados possíveis, em ordem.
function Get-EstadosPossiveis {
    @($script:Fonte.Estados) + @($EstadosPorTempo | ForEach-Object { $_.Nome })
}

function Update-Monitoramento {
    foreach ($maquina in @($script:Monitoradas | Where-Object Situacao -eq 'Ativa')) {
        Update-Maquina $maquina
    }
}

# ----- Interface: usa só as funções e os dados do monitoramento -----

# Cor do vermelho (primeiro estado) ao verde (último), passando pelo amarelo.
# Posição desconhecida fica cinza.
function Get-CorProgresso {
    param([int]$Posicao, [int]$Total)

    if ($Posicao -lt 0 -or $Posicao -ge $Total) { return '#BFBFBF' }

    $fracao = if ($Total -gt 1) { $Posicao / ($Total - 1) } else { 1 }
    # 1.0, e não 1: com inteiro, [math]::Min arredondaria a fração
    $r = [int][math]::Round(255 * [math]::Min(1.0, 2 * (1 - $fracao)))
    $g = [int][math]::Round(255 * [math]::Min(1.0, 2 * $fracao))
    '#{0:X2}{1:X2}00' -f $r, $g
}

# Cria a linha de uma máquina: botão de remover, hostname e retângulo de estado.
function New-LinhaMaquina {
    param($Maquina, [double]$LarguraEstado)

    $raiz = [Windows.Markup.XamlReader]::Parse(@'
<StackPanel xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
            xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
            Orientation="Horizontal" Margin="0,3">
  <Button x:Name="Remover" Width="20" Height="20" Margin="0,0,8,0" Padding="0"
          Background="#C42B1C" Foreground="White" BorderThickness="0"
          FontWeight="Bold" Content="&#x2212;"/>
  <TextBlock x:Name="Nome" Width="82" FontFamily="Consolas" FontSize="14"
             VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
  <Border x:Name="Cor" Height="24" Margin="8,0,0,0">
    <TextBlock x:Name="Marca" Foreground="Black" Margin="6,0" TextTrimming="CharacterEllipsis"
               HorizontalAlignment="Center" VerticalAlignment="Center"/>
  </Border>
</StackPanel>
'@)

    $linha = @{ Raiz = $raiz; Cor = $raiz.FindName('Cor'); Marca = $raiz.FindName('Marca') }
    $linha.Cor.Width = $LarguraEstado

    $nome = $raiz.FindName('Nome')
    $nome.Text = $Maquina.Nome
    $nome.ToolTip = $Maquina.Nome

    $remover = $raiz.FindName('Remover')
    if ($Maquina.Atual) {
        $remover.Visibility = 'Hidden'    # mantém o espaço e o alinhamento
    }
    else {
        $remover.Tag = $Maquina.Nome
        $remover.ToolTip = "Remover $($Maquina.Nome)"
        [Windows.Automation.AutomationProperties]::SetName($remover, "Remover $($Maquina.Nome)")
        $remover.Add_Click({
            param($origem)
            Remove-Maquina $origem.Tag
            Update-Tela $tela
        })
    }
    $linha
}

# Largura do retângulo para caber, em negrito, o nome de qualquer estado.
function Get-LarguraEstado {
    $maior = 0
    foreach ($estado in Get-EstadosPossiveis) {
        $texto = [Windows.Controls.TextBlock]::new()
        $texto.Text = $estado
        $texto.FontWeight = 'Bold'
        $texto.Measure([Windows.Size]::new([double]::PositiveInfinity, [double]::PositiveInfinity))
        $maior = [math]::Max($maior, $texto.DesiredSize.Width)
    }
    [math]::Max(140, [math]::Ceiling($maior) + 16)    # 16: margem interna de 6 + folga
}

# Iguala a janela à lista de máquinas monitoradas.
function Update-Tela {
    param($Tela)

    $nomes = @($script:Monitoradas.Nome)
    foreach ($nome in @($Tela.Linhas.Keys | Where-Object { $_ -notin $nomes })) {
        $Tela.Painel.Children.Remove($Tela.Linhas[$nome].Raiz)
        $Tela.Linhas.Remove($nome)
    }

    foreach ($maquina in $script:Monitoradas) {
        if (-not $Tela.Linhas.ContainsKey($maquina.Nome)) {
            $Tela.Linhas[$maquina.Nome] = New-LinhaMaquina $maquina $Tela.LarguraEstado
            [void]$Tela.Painel.Children.Add($Tela.Linhas[$maquina.Nome].Raiz)
        }

        $linha = $Tela.Linhas[$maquina.Nome]
        $falhou = $maquina.Situacao -eq 'Falha'
        $linha.Cor.Background = if ($falhou) { '#BFBFBF' } else { Get-CorProgresso $maquina.Posicao $maquina.Total }
        $linha.Cor.ToolTip = $maquina.Estado
        # Texto longo demais, como o motivo de uma falha, termina em "..."; o
        # texto completo fica na dica do retângulo
        $linha.Marca.Text = $maquina.Estado
        $linha.Marca.FontWeight = if ($maquina.Situacao -eq 'Concluida') { 'Bold' } else { 'Normal' }
        [Windows.Automation.AutomationProperties]::SetName($linha.Marca, "$($maquina.Nome): $($maquina.Estado)")
    }

    # Só aparece se houver outras máquinas, e só é ativado se alguma concluiu
    $outras = @($script:Monitoradas | Where-Object { -not $_.Atual })
    $Tela.Limpar.Visibility = if ($outras) { 'Visible' } else { 'Collapsed' }
    $Tela.Limpar.IsEnabled = $outras.Situacao -contains 'Concluida'
}

# Pede um hostname em um popup. Devolve o nome válido, ou nada se for cancelado.
function Read-NomeMaquina {
    param($Dona)

    $popup = [Windows.Markup.XamlReader]::Parse(@'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Adicionar máquina" Width="300" SizeToContent="Height"
        ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner">
  <StackPanel Margin="14">
    <TextBlock Text="Nome da máquina:" Margin="0,0,0,4"/>
    <TextBox x:Name="Nome" MaxLength="15" CharacterCasing="Upper" FontFamily="Consolas"
             FontSize="14" Padding="3" AutomationProperties.Name="Nome da máquina"/>
    <TextBlock x:Name="Erro" Foreground="#C42B1C" TextWrapping="Wrap" MinHeight="34" Margin="0,4,0,4"/>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
      <Button x:Name="Ok" Content="OK" IsDefault="True" Width="80" Height="26"/>
      <Button Content="Cancelar" IsCancel="True" Width="80" Height="26" Margin="8,0,0,0"/>
    </StackPanel>
  </StackPanel>
</Window>
'@)
    $popup.Owner = $Dona
    $campo = $popup.FindName('Nome')
    $erro = $popup.FindName('Erro')

    $popup.FindName('Ok').Add_Click({
        $erro.Text = Test-NomeMaquina $campo.Text
        if (-not $erro.Text) { $popup.DialogResult = $true }
    })
    [void]$campo.Focus()

    if ($popup.ShowDialog()) { $campo.Text }
}

# Área livre do monitor em que a janela está, sem a barra de tarefas, na unidade
# de medida da janela.
function Get-AreaUtil {
    param($Janela)

    $area = [Windows.Forms.Screen]::FromHandle([Windows.Interop.WindowInteropHelper]::new($Janela).Handle).WorkingArea
    $escala = [Windows.PresentationSource]::FromVisual($Janela).CompositionTarget.TransformFromDevice
    [Windows.Rect]::new(
        $escala.Transform([Windows.Point]::new($area.Left, $area.Top)),
        $escala.Transform([Windows.Point]::new($area.Right, $area.Bottom)))
}

# Limita a janela a 80% da altura útil do monitor; acima disso, a lista rola.
function Set-AlturaMaxima {
    param($Janela)

    if ($Janela.WindowState -ne 'Normal') { return }
    $Janela.MaxHeight = [math]::Floor(0.8 * (Get-AreaUtil $Janela).Height)
}

# Sobe a janela se, ao crescer, ela passar do fim da área útil do monitor.
function Move-ParaAreaUtil {
    param($Janela)

    if ($Janela.WindowState -ne 'Normal') { return }
    $area = Get-AreaUtil $Janela
    if ($Janela.Top + $Janela.ActualHeight -gt $area.Bottom) {
        $Janela.Top = [math]::Max($area.Top, $area.Bottom - $Janela.ActualHeight)
    }
}

# Mostra a janela e só retorna quando ela é fechada.
function Show-Interface {
    $janela = [Windows.Markup.XamlReader]::Parse(@'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Monitor de Provisionamento" SizeToContent="WidthAndHeight" MinWidth="360"
        ResizeMode="CanMinimize" WindowStartupLocation="CenterScreen">
  <Window.Resources>
    <!-- Botões do topo: sem borda, fundo claro que escurece ao passar o mouse e ao clicar -->
    <Style x:Key="BotaoTopo" TargetType="Button">
      <Setter Property="Foreground" Value="#202020"/>
      <Setter Property="Background" Value="#EEEEEE"/>
      <Setter Property="Height" Value="28"/>
      <Setter Property="Padding" Value="12,0"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Fundo" Background="{TemplateBinding Background}" CornerRadius="4"
                    Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Fundo" Property="Background" Value="#E0E0E0"/>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="Fundo" Property="Background" Value="#CFCFCF"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter Property="Foreground" Value="#8A8A8A"/>
                <Setter Property="Cursor" Value="Arrow"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>
  <!-- Centralizado e com 28 à direita, igual à margem da barra à esquerda: os
       lados ficam iguais mesmo quando a largura mínima deixa espaço sobrando. -->
  <DockPanel Margin="0,14,28,14" HorizontalAlignment="Center">
    <DockPanel DockPanel.Dock="Top" Margin="28,0,0,10" LastChildFill="False">
      <Button x:Name="Adicionar" DockPanel.Dock="Left" Style="{StaticResource BotaoTopo}"
              Content="+" Width="30" Padding="0" FontSize="16" FontWeight="Bold"
              ToolTip="Adicionar máquina" AutomationProperties.Name="Adicionar máquina"/>
      <!-- À direita: termina na mesma linha que os retângulos de status -->
      <Button x:Name="Limpar" DockPanel.Dock="Right" Style="{StaticResource BotaoTopo}"
              Content="Limpar concluídos" ToolTip="Remover todas as máquinas concluídas, exceto a atual"/>
    </DockPanel>
    <!-- A direção invertida põe a barra à esquerda. Ela ocupa a margem de 28, e
         por isso as linhas não se deslocam quando ela aparece. Nesta área,
         HorizontalAlignment="Left" encosta as linhas na direita. As larguras
         são definidas em Show-Interface. -->
    <ScrollViewer x:Name="Rolagem" VerticalScrollBarVisibility="Auto" FlowDirection="RightToLeft"
                  HorizontalAlignment="Left">
      <StackPanel x:Name="Painel" FlowDirection="LeftToRight" HorizontalAlignment="Left"/>
    </ScrollViewer>
  </DockPanel>
</Window>
'@)

    # Os eventos abaixo só ocorrem durante o ShowDialog, com $tela ainda em escopo
    $tela = @{
        Painel        = $janela.FindName('Painel')
        Limpar        = $janela.FindName('Limpar')
        Linhas        = @{}
        LarguraEstado = Get-LarguraEstado
    }

    # Linha: botão (20) + 8 + hostname (82) + 8 + retângulo. Mais 28 de margem
    # reservada à barra de rolagem.
    $tela.Painel.Width = 118 + $tela.LarguraEstado
    $janela.FindName('Rolagem').Width = $tela.Painel.Width + 28

    $janela.FindName('Adicionar').Add_Click({
        $nome = Read-NomeMaquina $janela
        if ($nome) {
            Add-Maquina $nome
            Update-Tela $tela
            $janela.FindName('Rolagem').ScrollToEnd()    # mostra a linha nova
        }
    })
    $tela.Limpar.Add_Click({
        LimpaConcluidos
        Update-Tela $tela
    })

    # Limite inicial, pelo monitor principal: sem ele, uma lista longa seria
    # centralizada pela altura total e abriria com o título fora da tela
    $janela.MaxHeight = [math]::Floor(0.8 * [Windows.SystemParameters]::WorkArea.Height)

    # A altura acompanha a lista. O limite depende do monitor em que a janela está.
    # Os eventos são ligados só aqui porque o LocationChanged ocorre também antes
    # de a janela existir, quando ainda não há monitor para consultar.
    $janela.Add_SourceInitialized({
        Set-AlturaMaxima $janela
        $janela.Add_LocationChanged({ Set-AlturaMaxima $janela })
        $janela.Add_SizeChanged({
            param($origem, $evento)
            if ($evento.NewSize.Height -gt $evento.PreviousSize.Height) { Move-ParaAreaUtil $janela }
        })
    })

    $relogio = [Windows.Threading.DispatcherTimer]::new()
    $relogio.Interval = [timespan]::FromSeconds($IntervaloConsultaSegundos)
    $relogio.Add_Tick({
        Update-Monitoramento
        Update-Tela $tela
    })

    Update-Tela $tela
    $relogio.Start()
    try { [void]$janela.ShowDialog() } finally { $relogio.Stop() }
}

# Acompanha as máquinas na janela, até que ela seja fechada, e devolve o código
# de saída.
function Invoke-Monitor {
    param([hashtable]$Fonte, [string[]]$Nomes)

    $script:Fonte = $Fonte
    try {
        Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms
        # O computador atual vem sempre primeiro, depois a lista salva e por
        # fim -Maquinas. Repetições, mesmo com outra caixa, entram uma vez só.
        $incluidos = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($nome in @($env:COMPUTERNAME) + @(Read-ListaMaquinas) + @($Nomes)) {
            $nome = "$nome".Trim()
            if ($nome -and $incluidos.Add($nome)) { Add-Maquina $nome }
        }
        Show-Interface
        # Concluídas ao fechar a janela: os horários já não são necessários
        foreach ($maquina in @($script:Monitoradas | Where-Object Situacao -eq 'Concluida')) {
            Set-HorariosSalvos $maquina.Nome $null
        }
        return 0
    }
    catch {
        Write-Mensagem "Falha na janela do monitor: $($_.Exception.Message)"
        return 1
    }
    finally {
        # Executado também em caso de erro ou Ctrl+C
        foreach ($maquina in $script:Monitoradas) { Stop-Monitoramento $maquina }
    }
}

# Programa principal
$desconhecidos = @($args)
if ($PSBoundParameters.ContainsKey('ValorSolto')) { $desconhecidos = @($ValorSolto) + $desconhecidos }
if ($desconhecidos.Count -gt 0) {
    Write-Mensagem "Parâmetro desconhecido: $($desconhecidos -join ' ')"
    Write-Mensagem
    Show-Ajuda
    exit 2
}

if ($Ajuda) {
    Show-Ajuda
    exit 0
}

if ($Sync -and -not $Demo) {
    if ($Maquinas) {
        Write-Mensagem 'A opção -Maquinas não pode ser usada com -Sync.'
        Write-Mensagem
        Show-Ajuda
        exit 2
    }
    exit (Invoke-Sincronizacao)
}

# Padrão: a janela, com a fonte de informações do onboarding escolhida pelo
# nome: -Demo força a demonstração; sem ele, vale $FontePadrao
try { $fonte = Get-FonteOnboarding $(if ($Demo) { 'Demo' } else { $FontePadrao }) }
catch {
    Write-Mensagem $_.Exception.Message
    exit 1
}
# Com "powershell.exe -File", PC-01,PC-02 chega como um único texto
$nomes = @(if ($Maquinas) { $Maquinas -split ',' })
exit (Invoke-Monitor -Fonte $fonte -Nomes $nomes)

