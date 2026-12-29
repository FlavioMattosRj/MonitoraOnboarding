<#
.SYNOPSIS
    Monitora o provisionamento (onboarding) da máquina em que é executado.
.DESCRIPTION
    Requer o Windows PowerShell 5.1. Sem parâmetros, abre a janela do monitor com
    a fonte de produção, que por enquanto consulta uma função mock; com -Demo,
    com um onboarding simulado.

    Com -TomeAcao, executa também as ações de apoio à sincronização no
    computador atual: o gpupdate /force, quando ele chega a "Entra ID OK", e o
    pedido de sincronização, no primeiro dos dois últimos estados que aparecer.

    Na primeira vez que uma máquina aparece em "ATRIBUA ao usuario p/ ENTREGA" e
    em "Equipamento OK", um aviso de voz diz o final do hostname pelo alfabeto
    fonético. Requer uma voz em português do Brasil instalada no Windows. Com
    -Silencio, não há avisos de voz.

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
    demonstração). Não consulta nem altera a máquina, a não ser com -TomeAcao,
    e tem precedência sobre -Sync.
.PARAMETER TomeAcao
    Executa, em segundo plano, o gpupdate e a sincronização do computador atual
    conforme o estado dele. Sem este parâmetro, o monitor só acompanha. Com
    -Demo, os estados são simulados, mas as ações são reais.
.PARAMETER Silencio
    Não fala os avisos de voz. O resto funciona do mesmo modo.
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
    .\monitorProvisionamento.ps1 -TomeAcao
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
    [switch]$TomeAcao,
    [switch]$Silencio,
    [string[]]$Maquinas,
    [Alias('Help')]
    [switch]$Ajuda
)

$TempoLimiteSyncSegundos = 120
$IntervaloConsultaSegundos = 10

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
#   Estados    enumera os nomes dos estados, em ordem. No último, a máquina é
#              concluída e deixa de ser consultada. Executado uma vez, ao
#              escolher a fonte.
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
    # mesmos estados da fonte de produção, em ordem, a partir do segundo,
    # avançando sozinho, em tempo aleatório.
    Demo     = @{
        Estados   = { Get-EstadosFonteProducao }
        Iniciar   = { param($Nome) Start-FonteDemo $Nome }
        Consultar = { param($Conexao) Get-EstadoFonteDemo $Conexao }
        Encerrar  = { param($Conexao) Stop-FonteDemo $Conexao }
    }
    # Produção: o onboarding real, por enquanto com uma função mock no lugar da
    # consulta (seção "Fonte de produção")
    Producao = @{
        Estados   = { Get-EstadosFonteProducao }
        Iniciar   = { param($Nome) Start-FonteProducao $Nome }
        Consultar = { param($Conexao) Get-EstadoFonteProducao $Conexao }
        Encerrar  = { param($Conexao) Stop-FonteProducao $Conexao }
    }
}

# Fonte usada sem -Demo: a de produção. -Demo usa a de demonstração.
$FontePadrao = 'Producao'

# Estado em que -TomeAcao executa o gpupdate (ver Update-Acoes). Deve ser um dos
# estados de Get-EstadosFonteProducao, com a mesma grafia.
$EstadoGpupdate = 'Entra ID OK'

# Ações já disparadas nesta execução, pelo nome da função
$script:Acoes = @{}

# Máquinas acompanhadas e a fonte que informa os estados (ver Monitoramento)
$script:Monitoradas = @()
$script:Fonte = $null

# Lista salva entre execuções, um hostname por linha. Fica desligada se o
# arquivo existir mas não puder ser lido, para não sobrescrevê-lo.
$ArquivoMaquinas = if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'MonitorProvisionamento\maquinas.txt' }
$script:SalvarLista = [bool]$ArquivoMaquinas

# ----- Avisos de voz: configuração -----

# Mensagem falada na primeira vez que cada máquina aparece no estado. {0} é a
# descrição do final do hostname (Get-DescricaoFinal). Os estados devem ter a
# mesma grafia de Get-EstadosFonteProducao.
$AvisosVoz = @{
    'ATRIBUA ao usuario p/ ENTREGA' = 'O computador final {0} está pronto para atribuição ao usuário e entrega'
    'Equipamento OK'                = 'O computador final {0} está pronto'
}

# Alfabeto fonético internacional (OTAN/ICAO), com as palavras em inglês, como
# na convenção, mesmo com a voz em português. Os números são ditos em português;
# "uno" e "meia" evitam confusão no áudio.
$AlfabetoFonetico = @{
    A = 'Alfa';     B = 'Bravo';    C = 'Charlie';  D = 'Delta';   E = 'Echo';     F = 'Foxtrot'
    G = 'Golf';     H = 'Hotel';    I = 'India';    J = 'Juliett'; K = 'Kilo';     L = 'Lima'
    M = 'Mike';     N = 'November'; O = 'Oscar';    P = 'Papa';    Q = 'Quebec';   R = 'Romeo'
    S = 'Sierra';   T = 'Tango';    U = 'Uniform';  V = 'Victor';  W = 'Whiskey';  X = 'X-ray'
    Y = 'Yankee';   Z = 'Zulu'
    '0' = 'zero';   '1' = 'uno';  '2' = 'dois';  '3' = 'três';   '4' = 'quatro'
    '5' = 'cinco';  '6' = 'meia'; '7' = 'sete';  '8' = 'oito';   '9' = 'nove'
}

# Pausas na fala, em milissegundos: antes da descrição, ou seja, depois da
# palavra "final", e depois de cada letra ou número dela. Zero retira a pausa.
$PausaAposFinalMs = 400
$PausaAposLetraMs = 250

# Sintetizador de voz, criado no primeiro aviso; desligado se não houver voz
$script:Voz = $null
$script:Falar = $true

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
    Write-Mensagem '  -TomeAcao'
    Write-Mensagem '           Executa o gpupdate e a sincronização neste computador,'
    Write-Mensagem '           conforme o estado dele. Também vale com -Demo.'
    Write-Mensagem '  -Silencio'
    Write-Mensagem '           Não fala os avisos de voz.'
    Write-Mensagem '  -Sync    Pede a sincronização com Empresa/Escola (MDM).'
    Write-Mensagem '  -Ajuda   Mostra esta ajuda. Também aceita -Help.'
    Write-Mensagem
    Write-Mensagem 'Sem opções, abre a janela do monitor com o onboarding real.'
}

# Executa o gpupdate /force neste computador e só retorna quando ele termina.
# Devolve o código de saída dele, ou 1 se não puder ser executado.
function Invoke-Gpupdate {
    $info = [Diagnostics.ProcessStartInfo]::new((Join-Path $env:windir 'System32\gpupdate.exe'), '/force')
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    # O gpupdate escreve na página de código do console (OEM), não em UTF-8
    $oem = [Text.Encoding]::GetEncoding([Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage)
    $info.StandardOutputEncoding = $oem
    $info.StandardErrorEncoding = $oem

    Write-Mensagem 'Executando o gpupdate /force...'
    try {
        $processo = [Diagnostics.Process]::Start($info)
        # Se alguma política exigir logoff ou reinicialização, o gpupdate
        # pergunta se pode fazê-lo; a resposta é não, para não travar à espera
        $processo.StandardInput.WriteLine('N')
        $processo.StandardInput.WriteLine('N')
        $processo.StandardInput.Close()
        $saida = $processo.StandardOutput.ReadToEndAsync()
        $erros = $processo.StandardError.ReadToEndAsync()
        # Em intervalos, e não direto no WaitForExit, para poder ser interrompida
        while (-not $processo.HasExited) { Start-Sleep -Milliseconds 200 }
        $processo.WaitForExit()

        foreach ($linha in ($saida.Result + "`n" + $erros.Result) -split '\r?\n') {
            if ($linha.Trim()) { Write-Mensagem "gpupdate: $($linha.Trim())" }
        }
        Write-Mensagem "O gpupdate terminou com o código $($processo.ExitCode)."
        return $processo.ExitCode
    }
    catch {
        Write-Mensagem "Falha ao executar o gpupdate: $($_.Exception.Message)"
        return 1
    }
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
# cada 15 a 30 segundos, em tempo aleatório, e para no último. Começa no segundo
# estado: o primeiro, o erro temporário na API, não faz parte do caminho normal.
function Start-Simulador {
    $estados = Get-EstadosOnboarding
    $dados = [hashtable]::Synchronized(@{
        Estados = $estados
        Estado  = $estados[1]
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
        for ($i = 2; $i -lt $dados.Estados.Count; $i++) {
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

# ----- Fonte de produção (Producao): o onboarding real, por enquanto com mock -----
#
# Mesmo formato da fonte de demonstração (ver a configuração no início do
# script): todas as funções recebem e devolvem só texto. O estado vem de
# Get-NewStatus365-Adaptado, por enquanto um mock.

$SERVERAZURESERVICES = 'http://url.net'

# Consulta a conta do computador no Active Directory da rede local. Devolve um
# objeto com:
#   Presente  $true se a conta existe no domínio, mesmo que desabilitada
#   Flags     valor inteiro do atributo flags; -1 se não estiver preenchido, e
#             $null se o computador não estiver no AD
# Gera uma exceção se a consulta falhar, por exemplo se o domínio não responder:
# isso não significa que o computador está ausente.
# Não requer o módulo ActiveDirectory: pesquisa o domínio do computador em que
# o script roda, com o usuário atual. Pode demorar alguns segundos. Ainda não é
# usada: fica pronta para a consulta real da fonte de produção.
function Get-ComputadorAD {
    param([Parameter(Mandatory)][string]$Computer)

    # Caracteres especiais em um filtro LDAP; a barra invertida vem primeiro
    $conta = $Computer.Trim().Replace('\', '\5c').Replace('*', '\2a').Replace('(', '\28').Replace(')', '\29')

    $pesquisa = [DirectoryServices.DirectorySearcher]::new("(&(objectCategory=computer)(sAMAccountName=$conta`$))")
    try {
        $pesquisa.ClientTimeout = [timespan]::FromSeconds(5)
        [void]$pesquisa.PropertiesToLoad.Add('flags')
        $resultado = $pesquisa.FindOne()
    }
    catch { throw "Não foi possível consultar $Computer no Active Directory: $($_.Exception.GetBaseException().Message)" }
    finally { $pesquisa.Dispose() }

    if ($null -eq $resultado) { return [pscustomobject]@{ Presente = $false; Flags = $null } }

    $valores = $resultado.Properties['flags']
    [pscustomobject]@{
        Presente = $true
        Flags    = if ($valores.Count -gt 0) { [int]$valores[0] } else { -1 }
    }
}

# MOCK: devolve um dos estados possíveis conforme a hora atual, o mesmo para
# todas as máquinas. Não consulta $Computer nem $SERVERAZURESERVICES.
# Ao mudar os estados, mude também Get-EstadosFonteProducao.
function Get-NewStatus365-Adaptado {
    param([Parameter(Mandatory)][string]$Computer)
    $statusPossiveis = @(
        'Erro temporário na API'
        'Fora do domínio'
        'Falha no Rundeck Pos-Baixa: Falta flag'
        'Aguardando registro no Entra'
        'Entra ID OK'
        'ATRIBUA ao usuario p/ ENTREGA'
        'Equipamento OK'
    )
    $hora = (Get-Date).Hour
    $indice = $hora % $statusPossiveis.Count
    return $statusPossiveis[$indice]
}

# Devolve, em ordem, os estados que Get-NewStatus365-Adaptado pode informar,
# com a mesma grafia. A ordem define a cor, do vermelho (segundo) ao verde
# (último); o primeiro, um erro temporário, fica cinza. No último,
# a máquina é concluída e deixa de ser consultada.
function Get-EstadosFonteProducao {
    'Erro temporário na API'
    'Fora do domínio'
    'Falha no Rundeck Pos-Baixa: Falta flag'
    'Aguardando registro no Entra'
    'Entra ID OK'
    'ATRIBUA ao usuario p/ ENTREGA'
    'Equipamento OK'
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

    return $Nome
}

# Devolve o nome do estado atual do onboarding, um dos de
# Get-EstadosFonteProducao. A conexão é o próprio hostname (Start-FonteProducao).
function Get-EstadoFonteProducao {
    param([string]$Conexao)

    # Ao trocar o mock pela consulta real: ela roda na thread da janela, para
    # cada máquina, a cada $IntervaloConsultaSegundos. Deve ser rápida, ou ser
    # feita em segundo plano. Uma exceção marca a máquina com falha e encerra o
    # acompanhamento dela.
    Get-NewStatus365-Adaptado -Computer $Conexao
}

# Libera os recursos da conexão.
function Stop-FonteProducao {
    param([string]$Conexao)

    # A implementar: liberar o que Start-FonteProducao guardou para esta
    # conexão (sessões remotas, threads, arquivos temporários) e retirá-lo da
    # tabela do script. Chamada quando a máquina chega ao último estado da
    # fonte, é removida ou falha, e ao fechar o programa. Não é chamada se a
    # conexão for vazia.

    return $Conexao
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
        Avisados = @()        # estados já avisados por voz (Update-Avisos)
    }
    $script:Monitoradas += $maquina
    Save-ListaMaquinas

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

    # Descarta o retorno: ele se misturaria ao código de saída de Invoke-Monitor
    try { [void](& $script:Fonte.Encerrar ([string]$Maquina.Conexao)) }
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
    }
}

# Remove as máquinas que chegaram ao último estado, exceto o computador atual.
function LimpaConcluidos {
    $script:Monitoradas = @($script:Monitoradas | Where-Object { $_.Situacao -ne 'Concluida' -or $_.Atual })
    Save-ListaMaquinas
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

# Consulta a máquina. No último estado da fonte, ela é concluída; nesse
# caso e em falha, o acompanhamento é encerrado.
function Update-Maquina {
    param($Maquina)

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

    if ($estado -eq $script:Fonte.Estados[-1]) {
        $Maquina.Situacao = 'Concluida'
        Stop-Monitoramento $Maquina
    }
}

# Textos de todos os estados possíveis, em ordem.
function Get-EstadosPossiveis {
    $script:Fonte.Estados
}

function Update-Monitoramento {
    foreach ($maquina in @($script:Monitoradas | Where-Object Situacao -eq 'Ativa')) {
        Update-Maquina $maquina
    }
}

# ----- Ações de apoio à sincronização (-TomeAcao) -----
#
# Só valem para o computador atual: o gpupdate e a sincronização agem na
# máquina em que são executados. Cada ação roda na própria thread, sem travar
# a janela, e é disparada uma vez por execução do programa.

# Começa uma ação em segundo plano. $Funcao é o nome de uma função deste
# script, sem parâmetros, que use dele só Write-Mensagem e
# $TempoLimiteSyncSegundos. As mensagens dela são escritas por Write-MensagensAcoes.
function Start-Acao {
    param([string]$Funcao)

    $mensagens = [Collections.Concurrent.ConcurrentQueue[string]]::new()
    $runspace = [runspacefactory]::CreateRunspace()
    $runspace.Open()
    $runspace.SessionStateProxy.SetVariable('mensagens', $mensagens)
    $runspace.SessionStateProxy.SetVariable('TempoLimiteSyncSegundos', $TempoLimiteSyncSegundos)

    $ps = [powershell]::Create()
    $ps.Runspace = $runspace
    [void]$ps.AddScript({
        param($Nome, $Codigo)
        function Write-Mensagem { param([string]$Texto = '') $mensagens.Enqueue($Texto) }
        Set-Item "function:$Nome" ([scriptblock]::Create($Codigo))
        try { [void](& $Nome) } catch { Write-Mensagem "Falha em $Nome`: $($_.Exception.Message)" }
    }.ToString()).AddArgument($Funcao).AddArgument((Get-Item "function:$Funcao").Definition)

    $script:Acoes[$Funcao] = @{
        Mensagens  = $mensagens
        Runspace   = $runspace
        PowerShell = $ps
        Execucao   = $ps.BeginInvoke()
    }
}

# Escreve no console as mensagens que as ações deixaram desde a última chamada.
function Write-MensagensAcoes {
    param($Maquina)

    foreach ($acao in $script:Acoes.Values) {
        $texto = ''
        while ($acao.Mensagens.TryDequeue([ref]$texto)) { Write-Evento $Maquina $texto }
    }
}

# Dispara as ações conforme o estado do computador atual, percebido a cada
# consulta: o gpupdate ao chegar a $EstadoGpupdate; a sincronização no primeiro
# dos dois últimos estados da fonte que aparecer. Uma não espera a outra.
function Update-Acoes {
    if (-not $TomeAcao) { return }

    $maquina = $script:Monitoradas | Where-Object Atual
    if ($maquina.Estado -eq $EstadoGpupdate -and -not $script:Acoes.ContainsKey('Invoke-Gpupdate')) {
        Start-Acao 'Invoke-Gpupdate'
    }
    if ($maquina.Estado -in $script:Fonte.Estados[-2, -1] -and -not $script:Acoes.ContainsKey('Invoke-Sincronizacao')) {
        Start-Acao 'Invoke-Sincronizacao'
    }
    Write-MensagensAcoes $maquina
}

# Deixa de acompanhar as ações, ao fechar o programa. O que já foi pedido ao
# Windows (gpupdate ou sincronização) continua por conta dele.
function Stop-Acoes {
    if ($script:Acoes.Count -eq 0) { return }

    Write-MensagensAcoes ($script:Monitoradas | Where-Object Atual)
    foreach ($acao in $script:Acoes.Values) {
        $acao.PowerShell.Stop()
        $acao.PowerShell.Dispose()
        $acao.Runspace.Dispose()
    }
    $script:Acoes.Clear()
}

# ----- Avisos de voz -----

# Descreve os três últimos caracteres do hostname, uma palavra para cada, pelo
# alfabeto fonético. Hífens e sublinhados não contam: PC-01 vira "Charlie zero uno".
function Get-DescricaoFinal {
    param([string]$Nome)

    $caracteres = @(($Nome.ToUpperInvariant() -replace '[^A-Z0-9]').ToCharArray() | Select-Object -Last 3)
    @($caracteres | ForEach-Object { $AlfabetoFonetico["$_"] }) -join ' '
}

# Monta a fala em SSML, o formato que permite pausas: a mensagem de $AvisosVoz
# com a descrição no lugar de {0}, mais as pausas configuradas.
function Get-SsmlAviso {
    param([string]$Mensagem, [string]$Descricao)

    $palavras = foreach ($palavra in -split $Descricao) { "$palavra<break time=`"$($PausaAposLetraMs)ms`"/>" }
    $trecho = "<break time=`"$($PausaAposFinalMs)ms`"/>" + ($palavras -join ' ')
    '<speak version="1.0" xmlns="http://www.w3.org/2001/10/synthesis" xml:lang="pt-BR">' +
        ([Security.SecurityElement]::Escape($Mensagem) -f $trecho) + '</speak>'
}

# Fala o texto, em SSML, com a primeira voz em português do Brasil, sem esperar o fim.
# Falas seguidas entram em fila. Uma falha é avisada uma vez e desliga a voz.
function Start-Fala {
    param([string]$Ssml)

    if (-not $script:Falar) { return }
    try {
        if (-not $script:Voz) {
            Add-Type -AssemblyName System.Speech -ErrorAction Stop
            $script:Voz = [Speech.Synthesis.SpeechSynthesizer]::new()
            $brasileira = $script:Voz.GetInstalledVoices() |
                Where-Object { $_.Enabled -and $_.VoiceInfo.Culture.Name -eq 'pt-BR' } | Select-Object -First 1
            if (-not $brasileira) { throw 'nenhuma voz em português do Brasil está instalada.' }
            $script:Voz.SelectVoice($brasileira.VoiceInfo.Name)
            $script:Voz.Volume = 100
        }
        [void]$script:Voz.SpeakSsmlAsync($Ssml)
    }
    catch {
        $script:Falar = $false
        Write-Mensagem "Os avisos de voz não serão falados: $($_.Exception.Message)"
    }
}

# Avisa por voz as máquinas que aparecem pela primeira vez em um dos estados de
# $AvisosVoz. Cada aviso ocorre uma vez por máquina e por execução. Com
# -Silencio, não faz nada.
function Update-Avisos {
    if ($Silencio) { return }

    foreach ($maquina in @($script:Monitoradas)) {
        $estado = $maquina.Estado
        if (-not $AvisosVoz.ContainsKey($estado) -or $estado -in $maquina.Avisados) { continue }
        $maquina.Avisados += $estado
        $descricao = Get-DescricaoFinal $maquina.Nome
        Write-Evento $maquina "Aviso de voz: $($AvisosVoz[$estado] -f $descricao)"
        Start-Fala (Get-SsmlAviso $AvisosVoz[$estado] $descricao)
    }
}

# Interrompe as falas e libera o sintetizador, ao fechar o programa.
function Stop-Avisos {
    if (-not $script:Voz) { return }

    try {
        $script:Voz.SpeakAsyncCancelAll()
        $script:Voz.Dispose()
    }
    catch { Write-Mensagem "Falha ao encerrar a voz: $($_.Exception.Message)" }
    $script:Voz = $null
}

# ----- Interface: usa só as funções e os dados do monitoramento -----

# Cor do vermelho (segundo estado) ao verde (último), passando pelo amarelo. O
# primeiro estado, o erro temporário na API, não faz parte da evolução: fica
# cinza, como uma posição desconhecida.
function Get-CorProgresso {
    param([int]$Posicao, [int]$Total)

    if ($Posicao -lt 1 -or $Posicao -ge $Total) { return '#BFBFBF' }

    $fracao = if ($Total -gt 2) { ($Posicao - 1) / ($Total - 2) } else { 1 }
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
            Update-Avisos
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
        Update-Avisos
        Update-Acoes
    })

    # Para os estados já encontrados ao abrir, sem esperar a primeira consulta
    $janela.Add_ContentRendered({ Update-Avisos })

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
        return 0
    }
    catch {
        Write-Mensagem "Falha na janela do monitor: $($_.Exception.Message)"
        return 1
    }
    finally {
        # Executado também em caso de erro ou Ctrl+C
        Stop-Acoes
        Stop-Avisos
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
    if ($Maquinas -or $TomeAcao) {
        Write-Mensagem 'As opções -Maquinas e -TomeAcao não podem ser usadas com -Sync.'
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

