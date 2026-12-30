<#
.SYNOPSIS
    Monitora o provisionamento (onboarding) da máquina em que é executado.
.DESCRIPTION
    Requer o Windows PowerShell 5.1. Sem parâmetros, abre a janela do monitor com
    a fonte de produção, que por enquanto consulta uma função mock; com -Demo,
    com um onboarding simulado.

    O monitor é um observador passivo: só acompanha os estados e não executa
    nenhuma ação nas máquinas, nem no computador atual. As ações de apoio à
    sincronização são do agente (AgenteProvisionamento.ps1).

    Na primeira vez que uma máquina aparece em "ATRIBUA ao usuario p/ ENTREGA" e
    em "Equipamento OK", um aviso de voz diz o final do hostname pelo alfabeto
    fonético. Requer uma voz em português do Brasil instalada no Windows. Com
    -Silencio, não há avisos de voz.

    Códigos de saída:
      0  sucesso
      1  falha ao abrir a janela
      2  parâmetro desconhecido
.PARAMETER Demo
    Abre a janela do monitor com um onboarding simulado (fonte de
    demonstração). Não consulta nenhuma máquina.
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
    .\monitorProvisionamento.ps1 -Demo
#>

# Sem [CmdletBinding()] de propósito: assim um parâmetro desconhecido chega em
# $args e o script responde com a ajuda, em vez de um erro do PowerShell.
#
# $ValorSolto recebe um valor passado sem nome de parâmetro. Sem ele, o
# PowerShell o atribuiria a -Maquinas: ".\script ajuda" incluiria uma máquina
# chamada AJUDA. Por vir antes de -Maquinas, é sempre ele que recebe o valor.
param(
    [string]$ValorSolto,
    [switch]$Demo,
    [switch]$Silencio,
    [string[]]$Maquinas,
    [Alias('Help')]
    [switch]$Ajuda
)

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

<#
.SYNOPSIS
    Escreve uma linha de texto no console. É a única saída de mensagens do
    script.
.DESCRIPTION
    Sem console, escrever na tela pode gerar uma exceção; nesse caso, a
    mensagem é descartada e a execução continua.
.PARAMETER Texto
    Texto a escrever. Sem ele, escreve uma linha em branco.
.NOTES
    Contexto de uso: chamada em todo o script, diretamente ou por Write-Evento.
#>
function Write-Mensagem {
    param([string]$Texto = '')

    try { Write-Host $Texto -ErrorAction Stop } catch { }
}

<#
.SYNOPSIS
    Escreve no console o modo de uso e as opções do script.
.NOTES
    Contexto de uso: chamada pelo programa principal com -Ajuda (ou -Help) e,
    depois da mensagem de erro, quando há um parâmetro desconhecido.
    Ao criar ou mudar um parâmetro do script, atualize também este texto.

    Parâmetros: nenhum.
#>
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
    Write-Mensagem '  -Silencio'
    Write-Mensagem '           Não fala os avisos de voz.'
    Write-Mensagem '  -Ajuda   Mostra esta ajuda. Também aceita -Help.'
    Write-Mensagem
    Write-Mensagem 'Sem opções, abre a janela do monitor com o onboarding real.'
}

# ----- Fonte de demonstração (Demo): o simulador -----

<#
.SYNOPSIS
    Devolve, em ordem, os estados que o simulador percorre.
.DESCRIPTION
    São os da fonte Demo em $FontesOnboarding, hoje os mesmos da fonte de
    produção.
.OUTPUTS
    Os nomes dos estados.
.NOTES
    Contexto de uso: chamada por Start-Simulador, ao iniciar cada simulação.

    Parâmetros: nenhum.
#>
function Get-EstadosOnboarding {
    @(& $FontesOnboarding.Demo.Estados)
}

<#
.SYNOPSIS
    Inicia, em uma thread isolada (runspace), a simulação do onboarding de uma
    máquina.
.DESCRIPTION
    A thread avança um estado a cada 15 a 30 segundos, em tempo aleatório, e
    para no último. Começa no segundo estado: o primeiro, o erro temporário na
    API, não faz parte do caminho normal.
.OUTPUTS
    Objeto que representa o simulador: Dados (tabela compartilhada com a
    thread, com Estados e Estado), Runspace, PowerShell e Execucao. É passado a
    Get-EstadoOnboarding e a Stop-Simulador.
.NOTES
    Contexto de uso: chamada por Start-FonteDemo, uma vez para cada máquina
    acompanhada com -Demo.

    Parâmetros: nenhum.
#>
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

<#
.SYNOPSIS
    Lê o estado atual de um simulador.
.DESCRIPTION
    Consultar não faz o simulador avançar. Gera uma exceção se a thread tiver
    parado antes do último estado.
.PARAMETER Simulador
    Objeto devolvido por Start-Simulador.
.OUTPUTS
    Nome do estado atual.
.NOTES
    Contexto de uso: chamada por Get-EstadoFonteDemo, a cada consulta da
    máquina.
#>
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

<#
.SYNOPSIS
    Interrompe um simulador, se ainda estiver rodando, e libera a thread dele.
.PARAMETER Simulador
    Objeto devolvido por Start-Simulador. Não pode ser usado depois.
.NOTES
    Contexto de uso: chamada por Stop-FonteDemo.
#>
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

<#
.SYNOPSIS
    Começa a simular o onboarding de uma máquina.
.DESCRIPTION
    Guarda o simulador em $script:Simuladores. Se já houver uma simulação com o
    mesmo nome, ela é encerrada antes.
.PARAMETER Nome
    Hostname da máquina a simular.
.OUTPUTS
    Texto da conexão, que identifica a simulação nas outras funções da fonte: o
    próprio hostname.
.NOTES
    Contexto de uso: é a operação Iniciar da fonte Demo em $FontesOnboarding.
    Chamada por Add-Maquina, por meio de $script:Fonte.
#>
function Start-FonteDemo {
    param([string]$Nome)

    if ($script:Simuladores.ContainsKey($Nome)) { Stop-FonteDemo $Nome }
    $script:Simuladores[$Nome] = Start-Simulador
    $Nome
}

<#
.SYNOPSIS
    Informa o estado atual de uma simulação.
.DESCRIPTION
    Gera uma exceção se a conexão for desconhecida ou se o simulador tiver
    parado antes do fim.
.PARAMETER Conexao
    Texto devolvido por Start-FonteDemo.
.OUTPUTS
    Nome do estado atual, um dos da fonte.
.NOTES
    Contexto de uso: é a operação Consultar da fonte Demo em $FontesOnboarding.
    Chamada por Update-Maquina, por meio de $script:Fonte.
#>
function Get-EstadoFonteDemo {
    param([string]$Conexao)

    $simulador = $script:Simuladores[$Conexao]
    if (-not $simulador) { throw "Simulação desconhecida: '$Conexao'." }
    [string](Get-EstadoOnboarding $simulador)
}

<#
.SYNOPSIS
    Encerra uma simulação e libera a thread dela.
.DESCRIPTION
    Não faz nada se a conexão for desconhecida.
.PARAMETER Conexao
    Texto devolvido por Start-FonteDemo.
.NOTES
    Contexto de uso: é a operação Encerrar da fonte Demo em $FontesOnboarding.
    Chamada por Stop-Monitoramento, por meio de $script:Fonte, e por
    Start-FonteDemo, ao recomeçar uma simulação.
#>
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

<#
.SYNOPSIS
    Consulta a conta de um computador no Active Directory da rede local.
.DESCRIPTION
    Pesquisa o domínio do computador em que o script roda, com o usuário atual,
    e não requer o módulo ActiveDirectory. Pode demorar alguns segundos.

    Gera uma exceção se a consulta falhar, por exemplo se o domínio não
    responder: isso não significa que o computador está ausente.
.PARAMETER Computer
    Hostname a procurar, sem o domínio e sem o cifrão final da conta.
    Obrigatório.
.OUTPUTS
    Objeto com Presente ($true se a conta existe, mesmo que desabilitada) e
    Flags (valor inteiro do atributo flags; -1 se não estiver preenchido, e
    $null se o computador não estiver no AD).
.NOTES
    Contexto de uso: ainda não é chamada: está pronta para a consulta real da
    fonte de produção. Como pode demorar, não deve ser chamada diretamente na
    thread da janela.
#>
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

<#
.SYNOPSIS
    MOCK da consulta real: devolve um dos estados possíveis conforme a hora
    atual.
.DESCRIPTION
    O estado é o mesmo para todas as máquinas e muda a cada hora. Não consulta
    $SERVERAZURESERVICES nem usa o hostname recebido.
.PARAMETER Computer
    Hostname da máquina a consultar. Obrigatório, mas ignorado pelo mock.
.OUTPUTS
    Nome do estado, um dos de Get-EstadosFonteProducao.
.NOTES
    Contexto de uso: chamada por Get-EstadoFonteProducao; será trocada pela
    consulta real. Ao mudar os estados, mude também Get-EstadosFonteProducao.
#>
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

<#
.SYNOPSIS
    Enumera, em ordem, os estados possíveis do onboarding.
.DESCRIPTION
    Devem ter a mesma grafia dos informados por Get-NewStatus365-Adaptado. A
    ordem define a cor, do vermelho (segundo) ao verde (último); o primeiro, um
    erro temporário, fica cinza. No último, a máquina é concluída e deixa de
    ser consultada.
.OUTPUTS
    Os nomes dos estados.
.NOTES
    Contexto de uso: é a operação Estados das duas fontes em $FontesOnboarding:
    a de produção e a de demonstração. Executada por Get-FonteOnboarding e, no
    -Demo, também por Get-EstadosOnboarding. $AvisosVoz cita
    estes estados pelo nome: ao mudar a lista, confira-o.

    Parâmetros: nenhum.
#>
function Get-EstadosFonteProducao {
    'Erro temporário na API'
    'Fora do domínio'
    'Falha no Rundeck Pos-Baixa: Falta flag'
    'Aguardando registro no Entra'
    'Entra ID OK'
    'ATRIBUA ao usuario p/ ENTREGA'
    'Equipamento OK'
}

<#
.SYNOPSIS
    Começa a acompanhar o onboarding real de uma máquina.
.DESCRIPTION
    Por enquanto, só devolve o hostname: o mock não precisa de preparação. O
    que falta implementar está descrito no corpo da função.
.PARAMETER Nome
    Hostname da máquina a acompanhar.
.OUTPUTS
    Texto da conexão, que identifica o acompanhamento nas outras funções da
    fonte: o próprio hostname.
.NOTES
    Contexto de uso: é a operação Iniciar da fonte Producao em
    $FontesOnboarding. Chamada por Add-Maquina, por meio de $script:Fonte.
#>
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

<#
.SYNOPSIS
    Informa o estado atual do onboarding real de uma máquina, por enquanto
    obtido do mock.
.PARAMETER Conexao
    Texto devolvido por Start-FonteProducao: o hostname.
.OUTPUTS
    Nome do estado atual, um dos de Get-EstadosFonteProducao.
.NOTES
    Contexto de uso: é a operação Consultar da fonte Producao em
    $FontesOnboarding. Chamada por Update-Maquina, por meio de $script:Fonte,
    na thread da janela.
#>
function Get-EstadoFonteProducao {
    param([string]$Conexao)

    # Ao trocar o mock pela consulta real: ela roda na thread da janela, para
    # cada máquina, a cada $IntervaloConsultaSegundos. Deve ser rápida, ou ser
    # feita em segundo plano. Uma exceção marca a máquina com falha e encerra o
    # acompanhamento dela.
    Get-NewStatus365-Adaptado -Computer $Conexao
}

<#
.SYNOPSIS
    Encerra o acompanhamento real de uma máquina e libera os recursos dele.
.DESCRIPTION
    Por enquanto, não há o que liberar. O que falta implementar está descrito
    no corpo da função.
.PARAMETER Conexao
    Texto devolvido por Start-FonteProducao.
.OUTPUTS
    A própria conexão, que quem chama descarta.
.NOTES
    Contexto de uso: é a operação Encerrar da fonte Producao em
    $FontesOnboarding. Chamada por Stop-Monitoramento, por meio de
    $script:Fonte.
#>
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

<#
.SYNOPSIS
    Monta a fonte de informações do onboarding a partir da configuração.
.DESCRIPTION
    Enumera os estados uma única vez. Gera uma exceção se a fonte não existir
    ou não informar nenhum estado.
.PARAMETER Nome
    Nome da fonte em $FontesOnboarding: 'Demo' ou 'Producao'.
.OUTPUTS
    Tabela com Estados (já enumerados) e as operações Iniciar, Consultar e
    Encerrar.
.NOTES
    Contexto de uso: chamada pelo programa principal, com 'Demo' se -Demo for
    usado ou com $FontePadrao. O resultado é entregue a Invoke-Monitor, que o
    guarda em $script:Fonte.
#>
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

<#
.SYNOPSIS
    Verifica se um hostname pode ser incluído na lista.
.DESCRIPTION
    O nome deve ter de 1 a 15 letras sem acento, números, hífens ou
    sublinhados, e ainda não estar na lista. Espaços nas pontas são ignorados.
.PARAMETER Nome
    Hostname a verificar.
.OUTPUTS
    Motivo da recusa, para mostrar ao usuário, ou texto vazio se o nome puder
    ser incluído.
.NOTES
    Contexto de uso: chamada por Read-NomeMaquina, ao confirmar o popup, e por
    Add-Maquina, que recebe também nomes da lista salva e de -Maquinas.
#>
function Test-NomeMaquina {
    param([string]$Nome)

    $Nome = $Nome.Trim()
    if ($Nome -notmatch '^[A-Za-z0-9_-]{1,15}$') {
        return 'Use de 1 a 15 letras sem acento, números ou hífens.'
    }
    if ($Nome -in $script:Monitoradas.Nome) { return 'Esta máquina já está na lista.' }
    return ''
}

<#
.SYNOPSIS
    Lê a lista de máquinas salva na execução anterior.
.DESCRIPTION
    Se o arquivo existir mas não puder ser lido, avisa e desliga a gravação
    nesta execução ($script:SalvarLista), para não sobrescrevê-lo.
.OUTPUTS
    Os hostnames salvos em $ArquivoMaquinas; nada, se não houver arquivo ou em
    caso de falha.
.NOTES
    Contexto de uso: chamada por Invoke-Monitor, uma vez, ao abrir o programa.

    Parâmetros: nenhum.
#>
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

<#
.SYNOPSIS
    Grava em $ArquivoMaquinas os hostnames da lista atual, um por linha.
.DESCRIPTION
    Grava em um arquivo temporário e depois troca, para uma falha no meio não
    corromper a lista. Uma falha só é avisada no console. Não faz nada se
    $script:SalvarLista estiver desligada.
.NOTES
    Contexto de uso: chamada a cada mudança na lista, por Add-Maquina,
    Remove-Maquina e LimpaConcluidos.

    Parâmetros: nenhum.
#>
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

<#
.SYNOPSIS
    Inclui uma máquina na lista e começa a acompanhá-la.
.DESCRIPTION
    Valida o nome, passa-o para maiúsculas, salva a lista, inicia o
    acompanhamento na fonte e faz a primeira consulta. Um nome inválido ou
    repetido é avisado no console e ignorado. Se a fonte falhar, a máquina fica
    na lista, marcada com falha.

    Cada máquina é um objeto em $script:Monitoradas; os campos estão descritos
    no corpo da função.
.PARAMETER Nome
    Hostname a incluir.
.NOTES
    Contexto de uso: chamada por Invoke-Monitor, para o computador atual, a
    lista salva e -Maquinas, e pelo botão "+" da janela (Show-Interface). Não
    atualiza a janela: isso cabe a Update-Tela.
#>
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

<#
.SYNOPSIS
    Deixa de acompanhar uma máquina e libera os recursos da fonte (no -Demo, a
    thread).
.DESCRIPTION
    Não retira a máquina da lista nem muda o estado dela. Não faz nada se a
    conexão já tiver sido encerrada. Uma falha só é avisada no console.
.PARAMETER Maquina
    Objeto da máquina, criado por Add-Maquina.
.NOTES
    Contexto de uso: chamada quando a máquina chega ao último estado
    (Update-Maquina), falha (Set-Falha) ou é removida (Remove-Maquina), e para
    todas, ao fechar o programa (Invoke-Monitor).
#>
function Stop-Monitoramento {
    param($Maquina)

    if (-not $Maquina.Conexao) { return }

    # Descarta o retorno: ele se misturaria ao código de saída de Invoke-Monitor
    try { [void](& $script:Fonte.Encerrar ([string]$Maquina.Conexao)) }
    catch { Write-Mensagem "$($Maquina.Nome): falha ao encerrar: $($_.Exception.Message)" }
    $Maquina.Conexao = $null
}

<#
.SYNOPSIS
    Encerra o acompanhamento de uma máquina, em qualquer estado, e a retira da
    lista.
.DESCRIPTION
    O computador atual nunca é removido. Não faz nada se o nome não estiver na
    lista.
.PARAMETER Nome
    Hostname da máquina a remover.
.NOTES
    Contexto de uso: chamada pelo botão de remover da linha da máquina
    (New-LinhaMaquina).
#>
function Remove-Maquina {
    param([string]$Nome)

    foreach ($maquina in @($script:Monitoradas | Where-Object { $_.Nome -eq $Nome -and -not $_.Atual })) {
        Stop-Monitoramento $maquina
        $script:Monitoradas = @($script:Monitoradas | Where-Object Nome -ne $maquina.Nome)
        Save-ListaMaquinas
    }
}

<#
.SYNOPSIS
    Retira da lista as máquinas que chegaram ao último estado, exceto o
    computador atual.
.DESCRIPTION
    O acompanhamento delas já foi encerrado por Update-Maquina. Máquinas com
    falha continuam na lista.
.NOTES
    Contexto de uso: chamada pelo botão "Limpar concluídos" da janela
    (Show-Interface).

    Parâmetros: nenhum.
#>
function LimpaConcluidos {
    $script:Monitoradas = @($script:Monitoradas | Where-Object { $_.Situacao -ne 'Concluida' -or $_.Atual })
    Save-ListaMaquinas
}

<#
.SYNOPSIS
    Escreve no console um evento de uma máquina, com o hostname e a hora.
.PARAMETER Maquina
    Objeto da máquina a que o evento se refere.
.PARAMETER Texto
    Descrição do evento.
.NOTES
    Contexto de uso: chamada a cada mudança de estado (Update-Maquina), falha
    (Set-Falha) e aviso de voz (Update-Avisos).
#>
function Write-Evento {
    param($Maquina, [string]$Texto)

    Write-Mensagem "$($Maquina.Nome.PadRight(15))  $(Get-Date -Format 'HH:mm:ss')  $Texto"
}

<#
.SYNOPSIS
    Marca uma máquina com falha e encerra o acompanhamento dela.
.DESCRIPTION
    A máquina passa a mostrar o motivo no lugar do estado, em cinza, e não é
    mais consultada nesta execução.
.PARAMETER Maquina
    Objeto da máquina que falhou.
.PARAMETER Motivo
    Descrição da falha, normalmente a mensagem da exceção.
.NOTES
    Contexto de uso: chamada quando a fonte gera uma exceção ao iniciar o
    acompanhamento (Add-Maquina) ou em uma consulta (Update-Maquina).
#>
function Set-Falha {
    param($Maquina, [string]$Motivo)

    $Maquina.Situacao = 'Falha'
    $Maquina.Estado = "Falha: $Motivo"
    Write-Evento $Maquina $Maquina.Estado
    Stop-Monitoramento $Maquina
}

<#
.SYNOPSIS
    Consulta na fonte o estado de uma máquina e atualiza o objeto dela.
.DESCRIPTION
    Escreve no console só quando o estado muda. No último estado da fonte, a
    máquina é concluída. Nesse caso e em falha, o acompanhamento é encerrado.
.PARAMETER Maquina
    Objeto da máquina a consultar, com o acompanhamento em andamento.
.NOTES
    Contexto de uso: chamada por Add-Maquina, para a primeira consulta, e por
    Update-Monitoramento, a cada $IntervaloConsultaSegundos.
#>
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

<#
.SYNOPSIS
    Devolve, em ordem, todos os estados possíveis da fonte em uso.
.OUTPUTS
    Os nomes dos estados, de $script:Fonte.
.NOTES
    Contexto de uso: chamada por Add-Maquina, para saber o total de estados, e
    por Get-LarguraEstado, para caber o maior nome.

    Parâmetros: nenhum.
#>
function Get-EstadosPossiveis {
    $script:Fonte.Estados
}

<#
.SYNOPSIS
    Consulta todas as máquinas ainda em acompanhamento.
.DESCRIPTION
    Ignora as concluídas e as que falharam. As consultas são feitas uma após a
    outra, na thread da janela.
.NOTES
    Contexto de uso: chamada pelo relógio da janela (Show-Interface), a cada
    $IntervaloConsultaSegundos, antes de Update-Tela e Update-Avisos.

    Parâmetros: nenhum.
#>
function Update-Monitoramento {
    foreach ($maquina in @($script:Monitoradas | Where-Object Situacao -eq 'Ativa')) {
        Update-Maquina $maquina
    }
}

# ----- Avisos de voz -----

<#
.SYNOPSIS
    Descreve o final de um hostname pelo alfabeto fonético.
.DESCRIPTION
    Usa os três últimos caracteres, uma palavra para cada, conforme
    $AlfabetoFonetico. Hífens e sublinhados não contam: PC-01 vira "Charlie
    zero uno".
.PARAMETER Nome
    Hostname a descrever.
.OUTPUTS
    As palavras, separadas por espaço.
.NOTES
    Contexto de uso: chamada por Update-Avisos, para completar as mensagens de
    $AvisosVoz.
#>
function Get-DescricaoFinal {
    param([string]$Nome)

    $caracteres = @(($Nome.ToUpperInvariant() -replace '[^A-Z0-9]').ToCharArray() | Select-Object -Last 3)
    @($caracteres | ForEach-Object { $AlfabetoFonetico["$_"] }) -join ' '
}

<#
.SYNOPSIS
    Monta a fala de um aviso em SSML, o formato que permite pausas.
.DESCRIPTION
    Põe a descrição no lugar de {0} na mensagem, com uma pausa de
    $PausaAposFinalMs antes dela e de $PausaAposLetraMs depois de cada palavra.
.PARAMETER Mensagem
    Mensagem de $AvisosVoz, ainda com {0}.
.PARAMETER Descricao
    Descrição do final do hostname, devolvida por Get-DescricaoFinal.
.OUTPUTS
    Texto em SSML.
.NOTES
    Contexto de uso: chamada por Update-Avisos; o resultado é passado a
    Start-Fala.
#>
function Get-SsmlAviso {
    param([string]$Mensagem, [string]$Descricao)

    $palavras = foreach ($palavra in -split $Descricao) { "$palavra<break time=`"$($PausaAposLetraMs)ms`"/>" }
    $trecho = "<break time=`"$($PausaAposFinalMs)ms`"/>" + ($palavras -join ' ')
    '<speak version="1.0" xmlns="http://www.w3.org/2001/10/synthesis" xml:lang="pt-BR">' +
        ([Security.SecurityElement]::Escape($Mensagem) -f $trecho) + '</speak>'
}

<#
.SYNOPSIS
    Fala um texto com a primeira voz em português do Brasil instalada, sem
    esperar o fim.
.DESCRIPTION
    Cria o sintetizador ($script:Voz) na primeira fala. Falas seguidas entram
    em fila. Uma falha, como a falta de uma voz em português, é avisada uma vez
    e desliga a voz nesta execução ($script:Falar).
.PARAMETER Ssml
    Fala em SSML, devolvida por Get-SsmlAviso.
.NOTES
    Contexto de uso: chamada por Update-Avisos.
#>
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

<#
.SYNOPSIS
    Avisa por voz as máquinas que aparecem pela primeira vez em um dos estados
    de $AvisosVoz.
.DESCRIPTION
    Cada aviso ocorre uma vez por máquina, estado e execução, e também é
    escrito no console. Com -Silencio, não faz nada.
.NOTES
    Contexto de uso: chamada por Show-Interface: assim que a janela aparece, ao
    incluir uma máquina pelo botão "+" e pelo relógio, a cada
    $IntervaloConsultaSegundos.

    Parâmetros: nenhum.
#>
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

<#
.SYNOPSIS
    Interrompe as falas, inclusive as que estão na fila, e libera o
    sintetizador de voz.
.DESCRIPTION
    Não faz nada se nenhum aviso tiver sido falado.
.NOTES
    Contexto de uso: chamada por Invoke-Monitor, ao fechar o programa, mesmo em
    caso de erro.

    Parâmetros: nenhum.
#>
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

<#
.SYNOPSIS
    Calcula a cor de um estado, do vermelho (segundo) ao verde (último),
    passando pelo amarelo.
.DESCRIPTION
    O primeiro estado, o erro temporário na API, não faz parte da evolução:
    fica cinza, como uma posição desconhecida.
.PARAMETER Posicao
    Posição do estado na lista da fonte, a partir de 0; -1 se for desconhecida.
.PARAMETER Total
    Quantidade de estados da fonte.
.OUTPUTS
    Cor no formato #RRGGBB.
.NOTES
    Contexto de uso: chamada por Update-Tela. Uma máquina com falha fica cinza
    sem passar por esta função.
#>
function Get-CorProgresso {
    param([int]$Posicao, [int]$Total)

    if ($Posicao -lt 1 -or $Posicao -ge $Total) { return '#BFBFBF' }

    $fracao = if ($Total -gt 2) { ($Posicao - 1) / ($Total - 2) } else { 1 }
    # 1.0, e não 1: com inteiro, [math]::Min arredondaria a fração
    $r = [int][math]::Round(255 * [math]::Min(1.0, 2 * (1 - $fracao)))
    $g = [int][math]::Round(255 * [math]::Min(1.0, 2 * $fracao))
    '#{0:X2}{1:X2}00' -f $r, $g
}

<#
.SYNOPSIS
    Cria a linha de uma máquina na janela: botão de remover, hostname e
    retângulo do estado.
.DESCRIPTION
    O botão fica oculto na linha do computador atual, que não pode ser
    removido. O texto e a cor do estado são preenchidos por Update-Tela.
.PARAMETER Maquina
    Objeto da máquina, criado por Add-Maquina.
.PARAMETER LarguraEstado
    Largura do retângulo do estado, calculada por Get-LarguraEstado.
.OUTPUTS
    Tabela com os elementos da linha: Raiz, Cor (o retângulo) e Marca (o texto
    do estado).
.NOTES
    Contexto de uso: chamada por Update-Tela, para cada máquina que ainda não
    está na janela.
#>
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

<#
.SYNOPSIS
    Calcula a largura do retângulo do estado para caber, em negrito, o nome de
    qualquer estado.
.OUTPUTS
    Largura, na unidade de medida da janela; no mínimo 140.
.NOTES
    Contexto de uso: chamada por Show-Interface, uma vez, ao montar a janela.

    Parâmetros: nenhum.
#>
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

<#
.SYNOPSIS
    Iguala a janela à lista de máquinas monitoradas.
.DESCRIPTION
    Retira as linhas das máquinas removidas, cria as que faltam e atualiza a
    cor e o texto de todas. Também mostra ou oculta e ativa ou desativa o botão
    "Limpar concluídos". Não consulta a fonte.
.PARAMETER Tela
    Tabela com os elementos da janela, montada por Show-Interface: Painel,
    Limpar, Linhas e LarguraEstado.
.NOTES
    Contexto de uso: chamada por Show-Interface ao abrir, a cada volta do
    relógio e depois de cada inclusão ou limpeza, e pelo botão de remover de
    cada linha (New-LinhaMaquina).
#>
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

<#
.SYNOPSIS
    Pede um hostname ao usuário em um popup.
.DESCRIPTION
    O popup só é confirmado com um nome aceito por Test-NomeMaquina; o motivo
    da recusa aparece nele mesmo.
.PARAMETER Dona
    Janela principal, sobre a qual o popup é centralizado.
.OUTPUTS
    O hostname digitado, ou nada se o popup for cancelado.
.NOTES
    Contexto de uso: chamada pelo botão "+" da janela (Show-Interface).
#>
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

<#
.SYNOPSIS
    Informa a área livre do monitor em que a janela está, sem a barra de
    tarefas.
.PARAMETER Janela
    Janela principal, já criada no Windows (depois do evento
    SourceInitialized).
.OUTPUTS
    Retângulo (Windows.Rect) na unidade de medida da janela.
.NOTES
    Contexto de uso: chamada por Set-AlturaMaxima e por Move-ParaAreaUtil.
#>
function Get-AreaUtil {
    param($Janela)

    $area = [Windows.Forms.Screen]::FromHandle([Windows.Interop.WindowInteropHelper]::new($Janela).Handle).WorkingArea
    $escala = [Windows.PresentationSource]::FromVisual($Janela).CompositionTarget.TransformFromDevice
    [Windows.Rect]::new(
        $escala.Transform([Windows.Point]::new($area.Left, $area.Top)),
        $escala.Transform([Windows.Point]::new($area.Right, $area.Bottom)))
}

<#
.SYNOPSIS
    Limita a altura da janela a 80% da área útil do monitor; acima disso, a
    lista rola.
.DESCRIPTION
    Não faz nada se a janela estiver minimizada.
.PARAMETER Janela
    Janela principal.
.NOTES
    Contexto de uso: chamada por eventos ligados em Show-Interface: quando a
    janela é criada e sempre que é movida, porque pode ter mudado de monitor.
#>
function Set-AlturaMaxima {
    param($Janela)

    if ($Janela.WindowState -ne 'Normal') { return }
    $Janela.MaxHeight = [math]::Floor(0.8 * (Get-AreaUtil $Janela).Height)
}

<#
.SYNOPSIS
    Sobe a janela se ela passar do fim da área útil do monitor.
.DESCRIPTION
    Não faz nada se a janela estiver minimizada.
.PARAMETER Janela
    Janela principal.
.NOTES
    Contexto de uso: chamada por um evento ligado em Show-Interface, quando a
    altura da janela aumenta, por exemplo ao incluir uma máquina.
#>
function Move-ParaAreaUtil {
    param($Janela)

    if ($Janela.WindowState -ne 'Normal') { return }
    $area = Get-AreaUtil $Janela
    if ($Janela.Top + $Janela.ActualHeight -gt $area.Bottom) {
        $Janela.Top = [math]::Max($area.Top, $area.Bottom - $Janela.ActualHeight)
    }
}

<#
.SYNOPSIS
    Monta e mostra a janela do monitor e só retorna quando ela é fechada.
.DESCRIPTION
    Liga os botões "+" e "Limpar concluídos" e o relógio que, a cada
    $IntervaloConsultaSegundos, consulta as máquinas, atualiza a janela
    e fala os avisos.
.NOTES
    Contexto de uso: chamada por Invoke-Monitor, depois de incluir as máquinas
    iniciais.

    Parâmetros: nenhum.
#>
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
    })

    # Para os estados já encontrados ao abrir, sem esperar a primeira consulta
    $janela.Add_ContentRendered({ Update-Avisos })

    Update-Tela $tela
    $relogio.Start()
    try { [void]$janela.ShowDialog() } finally { $relogio.Stop() }
}

<#
.SYNOPSIS
    Executa o monitor: acompanha as máquinas na janela até que ela seja
    fechada.
.DESCRIPTION
    Inclui primeiro o computador atual, depois a lista salva e por fim os nomes
    recebidos, sem repetições. Ao terminar, mesmo por erro ou Ctrl+C, encerra a voz e o
    acompanhamento de todas as máquinas.
.PARAMETER Fonte
    Fonte de informações do onboarding, montada por Get-FonteOnboarding. Fica
    em $script:Fonte.
.PARAMETER Nomes
    Outros hostnames a acompanhar, os do parâmetro -Maquinas do script. Pode
    ser vazio.
.OUTPUTS
    Código de saída do script: 0, sucesso; 1, falha na janela.
.NOTES
    Contexto de uso: chamada pelo programa principal, na execução normal e com
    -Demo.
#>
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

