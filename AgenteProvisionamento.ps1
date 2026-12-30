<#
.SYNOPSIS
    Agente que acompanha o provisionamento (onboarding) da máquina em que é
    executado.
.DESCRIPTION
    Versão simplificada do monitor, feita para rodar na própria máquina sendo
    provisionada. Mostra uma janela com o estado atual desta máquina. Requer o
    Windows PowerShell 5.1. Sem parâmetros, usa a fonte de produção, que por
    enquanto consulta uma função mock; com -Demo, um onboarding simulado.

    Com -TomeAcao, e só com ele, executa também as ações de apoio à
    sincronização, em segundo plano: o gpupdate /force, ao chegar a "Entra ID
    OK", e o pedido de sincronização com o Intune, no primeiro dos dois últimos
    estados que aparecer. O início e o fim de cada uma aparecem no console e nas
    notificações do Windows.

    Enquanto o provisionamento não termina, o agente:
      - volta sozinho a cada logon do usuário atual (chave Run do HKCU); o
        registro é removido quando a janela é fechada no último estado;
      - evita o bloqueio de tela, movendo o mouse 1 pixel a cada 60 segundos.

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
    Abre a janela com um onboarding simulado (fonte de demonstração). Não
    consulta a máquina e tem precedência sobre -Sync.
.PARAMETER TomeAcao
    Executa o gpupdate e a sincronização desta máquina conforme o estado dela.
    Sem este parâmetro, o agente só acompanha. Com -Demo, os estados são
    simulados, mas as ações são reais.
.PARAMETER Silencio
    Não fala os avisos de voz. O resto funciona do mesmo modo.
.PARAMETER Ajuda
    Mostra as opções do script. Também aceita -Help.
.EXAMPLE
    .\AgenteProvisionamento.ps1
.EXAMPLE
    .\AgenteProvisionamento.ps1 -TomeAcao
.EXAMPLE
    .\AgenteProvisionamento.ps1 -Sync
#>

# Sem [CmdletBinding()] de propósito: assim um parâmetro desconhecido, ou um
# valor sem nome de parâmetro, chega em $args e o script responde com a ajuda,
# em vez de um erro do PowerShell.
param(
    [switch]$Sync,
    [switch]$Demo,
    [switch]$TomeAcao,
    [switch]$Silencio,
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

# ----- Ações de apoio à sincronização: configuração -----

# Estado em que -TomeAcao executa o gpupdate (ver Update-Acoes). Deve ser um dos
# estados de Get-EstadosFonteProducao, com a mesma grafia.
$EstadoGpupdate = 'Entra ID OK'

# Ações já disparadas nesta execução, pelo nome da função
$script:Acoes = @{}

# Nome de cada ação nas notificações
$TitulosAcoes = @{
    'Invoke-Gpupdate'      = 'políticas de grupo'
    'Invoke-Sincronizacao' = 'sincronização com o Intune'
}

# Identificação do agente nas notificações do Windows
$IdNotificacao = 'AgenteProvisionamento'
$NomeNotificacao = 'Agente de Onboarding'

# Intervalo do movimento do mouse que evita o bloqueio de tela
$IntervaloAntiBloqueioSegundos = 60

# Início automático no logon do usuário atual, até o último estado
$ChaveInicioAutomatico = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$NomeInicioAutomatico = 'AgenteProvisionamento'

# Máquina acompanhada e a fonte que informa os estados (ver Monitoramento)
$script:Maquina = $null
$script:Fonte = $null

# Desligado se o Windows não aceitar as notificações do agente
$script:Notificar = $true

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
    Dentro das ações em segundo plano, é substituída por outra de mesmo nome,
    que põe o texto em uma fila (ver Start-Acao).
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
    depois da mensagem de erro, quando há um parâmetro desconhecido ou uma
    combinação inválida. Ao criar ou mudar um parâmetro do script, atualize
    também este texto.

    Parâmetros: nenhum.
#>
function Show-Ajuda {
    Write-Mensagem 'Agente de Provisionamento'
    Write-Mensagem
    Write-Mensagem 'Uso:'
    Write-Mensagem '  .\AgenteProvisionamento.ps1 [opções]'
    Write-Mensagem
    Write-Mensagem 'Opções (maiúsculas e minúsculas são equivalentes):'
    Write-Mensagem '  -Demo    Abre a janela com um onboarding simulado desta máquina.'
    Write-Mensagem '  -TomeAcao'
    Write-Mensagem '           Executa o gpupdate e a sincronização nesta máquina,'
    Write-Mensagem '           conforme o estado dela. Também vale com -Demo.'
    Write-Mensagem '  -Silencio'
    Write-Mensagem '           Não fala os avisos de voz.'
    Write-Mensagem '  -Sync    Pede a sincronização com Empresa/Escola (MDM).'
    Write-Mensagem '  -Ajuda   Mostra esta ajuda. Também aceita -Help.'
    Write-Mensagem
    Write-Mensagem 'Sem opções, abre a janela com o onboarding real desta máquina.'
}

<#
.SYNOPSIS
    Executa o gpupdate /force neste computador e só retorna quando ele termina.
.DESCRIPTION
    Escreve no console a saída do gpupdate. Se alguma política pedir logoff ou
    reinicialização, a resposta é não. Não há tempo limite.
.OUTPUTS
    Código de saída do gpupdate, ou 1 se ele não puder ser executado.
.NOTES
    Contexto de uso: disparada por Update-Acoes, com -TomeAcao, quando o
    computador atual chega a $EstadoGpupdate. Roda em segundo plano, por
    Start-Acao, que descarta o valor devolvido. Por isso, do script, só pode
    usar Write-Mensagem.

    Parâmetros: nenhum.
#>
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

<#
.SYNOPSIS
    Pede ao Windows a sincronização com Empresa/Escola (MDM) e aguarda o
    término.
.DESCRIPTION
    Requer o Windows PowerShell 5.1 e um computador inscrito em MDM. Espera até
    $TempoLimiteSyncSegundos; depois disso, desiste de esperar e considera que
    houve falha.
.OUTPUTS
    Código de saída: 0, concluída; 1, falha ou tempo esgotado; 3, nenhuma
    inscrição em MDM; 4, versão do PowerShell não suportada.
.NOTES
    Contexto de uso: usada de dois modos. Com -Sync, o programa principal a
    chama diretamente e encerra com o código devolvido. Com -TomeAcao,
    Update-Acoes a dispara em segundo plano, por Start-Acao, que descarta o
    código. Por isso, do script, só pode usar Write-Mensagem e
    $TempoLimiteSyncSegundos.

    Parâmetros: nenhum.
#>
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

# ----- Sistema: início automático e bloqueio de tela -----

<#
.SYNOPSIS
    Faz o agente abrir sozinho a cada logon do usuário atual.
.DESCRIPTION
    Grava em $ChaveInicioAutomatico o comando que reabre este script com as
    mesmas opções -Demo, -TomeAcao e -Silencio. Não exige administrador. Uma
    falha só é avisada no console: o acompanhamento continua.
.NOTES
    Contexto de uso: chamada por Invoke-Agente, a cada abertura do agente, para
    que ele volte depois de uma reinicialização. Também atualiza o registro se
    as opções ou a pasta do script tiverem mudado.

    Parâmetros: nenhum.
#>
function Register-InicioAutomatico {
    $powershell = Join-Path $env:windir 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $comando = '"{0}" -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{1}"' -f $powershell, $PSCommandPath
    if ($Demo) { $comando += ' -Demo' }
    if ($TomeAcao) { $comando += ' -TomeAcao' }
    if ($Silencio) { $comando += ' -Silencio' }
    try {
        if (-not (Test-Path $ChaveInicioAutomatico)) { [void](New-Item $ChaveInicioAutomatico -Force) }
        Set-ItemProperty -Path $ChaveInicioAutomatico -Name $NomeInicioAutomatico -Value $comando
    }
    catch { Write-Mensagem "Não foi possível ativar o início automático: $($_.Exception.Message)" }
}

<#
.SYNOPSIS
    Desfaz o registro de Register-InicioAutomatico.
.DESCRIPTION
    Não faz nada se o registro não existir. Uma falha só é avisada no console.
.NOTES
    Contexto de uso: chamada por Invoke-Agente, quando a janela é fechada com a
    máquina no último estado.

    Parâmetros: nenhum.
#>
function Unregister-InicioAutomatico {
    try {
        if (Get-ItemProperty -Path $ChaveInicioAutomatico -Name $NomeInicioAutomatico -ErrorAction SilentlyContinue) {
            Remove-ItemProperty -Path $ChaveInicioAutomatico -Name $NomeInicioAutomatico
        }
    }
    catch { Write-Mensagem "Não foi possível desativar o início automático: $($_.Exception.Message)" }
}

<#
.SYNOPSIS
    Prepara o movimento do mouse que evita o bloqueio de tela.
.DESCRIPTION
    Carrega as funções do Windows usadas por Invoke-MovimentoMouse. Uma falha é
    avisada no console, e o agente continua sem esse recurso.
.OUTPUTS
    $true se o movimento puder ser usado; $false se não.
.NOTES
    Contexto de uso: chamada por Show-Interface, uma vez, antes de ligar o
    relógio do movimento.

    Parâmetros: nenhum.
#>
function Initialize-AntiBloqueio {
    try {
        if (-not ('AgenteProvisionamento.Mouse' -as [type])) {
            $definicao = @(
                '[DllImport("user32.dll")] public static extern void mouse_event(uint flags, int dx, int dy, uint data, UIntPtr extra);'
                '[DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT ponto);'
                '[DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);'
                'public struct POINT { public int X; public int Y; }'
            ) -join "`n"
            Add-Type -Namespace AgenteProvisionamento -Name Mouse -MemberDefinition $definicao
        }
        return $true
    }
    catch {
        Write-Mensagem "O bloqueio de tela não será evitado: $($_.Exception.Message)"
        return $false
    }
}

<#
.SYNOPSIS
    Move o mouse 1 pixel para a esquerda e o devolve à posição original.
.DESCRIPTION
    O movimento é uma entrada real, que reinicia a contagem de inatividade do
    Windows; mudar só a posição (SetCursorPos) não reiniciaria. A volta usa a
    posição salva, porque a aceleração do mouse pode alterar o movimento
    relativo.
.NOTES
    Contexto de uso: chamada por um relógio de Show-Interface, a cada
    $IntervaloAntiBloqueioSegundos, enquanto a janela está aberta. Requer
    Initialize-AntiBloqueio.

    Parâmetros: nenhum.
#>
function Invoke-MovimentoMouse {
    $ponto = New-Object AgenteProvisionamento.Mouse+POINT
    if (-not [AgenteProvisionamento.Mouse]::GetCursorPos([ref]$ponto)) { return }
    [AgenteProvisionamento.Mouse]::mouse_event(0x0001, -1, 0, 0, [UIntPtr]::Zero)    # 0x0001: movimento
    [void][AgenteProvisionamento.Mouse]::SetCursorPos($ponto.X, $ponto.Y)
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
    Chamada por Start-Acompanhamento, por meio de $script:Fonte.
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
    -Demo, também por Get-EstadosOnboarding. $EstadoGpupdate e $AvisosVoz citam
    estes estados pelo nome: ao mudar a lista, confira-os.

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
    $FontesOnboarding. Chamada por Start-Acompanhamento, por meio de
    $script:Fonte.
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
    usado ou com $FontePadrao. O resultado é entregue a Invoke-Agente, que o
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

# ----- Monitoramento do computador atual: não depende da fonte nem da interface -----
#
# $script:Fonte é a fonte em uso, montada por Get-FonteOnboarding a partir da
# configuração do início do script ($FontesOnboarding).

<#
.SYNOPSIS
    Deixa de acompanhar a máquina e libera os recursos da fonte (no -Demo, a
    thread).
.DESCRIPTION
    Não muda o estado da máquina. Não faz nada se a conexão já tiver sido
    encerrada. Uma falha só é avisada no console.
.PARAMETER Maquina
    Objeto da máquina, criado por Start-Acompanhamento.
.NOTES
    Contexto de uso: chamada quando a máquina chega ao último estado
    (Update-Maquina) ou falha (Set-Falha), e ao fechar o programa
    (Invoke-Agente).
#>
function Stop-Monitoramento {
    param($Maquina)

    if (-not $Maquina.Conexao) { return }

    # Descarta o retorno: ele se misturaria ao código de saída de Invoke-Agente
    try { [void](& $script:Fonte.Encerrar ([string]$Maquina.Conexao)) }
    catch { Write-Mensagem "$($Maquina.Nome): falha ao encerrar: $($_.Exception.Message)" }
    $Maquina.Conexao = $null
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
    (Set-Falha) e aviso de voz (Update-Avisos), e para as mensagens das ações
    em segundo plano (Write-MensagensAcoes).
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
    acompanhamento (Start-Acompanhamento) ou em uma consulta (Update-Maquina).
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
    Contexto de uso: chamada por Start-Acompanhamento, para a primeira
    consulta, e por Update-Monitoramento, a cada $IntervaloConsultaSegundos.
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
    Começa a acompanhar o computador atual.
.DESCRIPTION
    Cria o objeto da máquina em $script:Maquina, inicia o acompanhamento na
    fonte e faz a primeira consulta. Se a fonte falhar, a máquina fica marcada
    com falha. Os campos do objeto estão descritos no corpo da função.
.NOTES
    Contexto de uso: chamada por Invoke-Agente, uma vez, antes de mostrar a
    janela. Equivale a Add-Maquina do monitor, com uma única máquina.

    Parâmetros: nenhum.
#>
function Start-Acompanhamento {
    $script:Maquina = [pscustomobject]@{
        Nome     = $env:COMPUTERNAME
        Estado   = 'Sem informação'
        Posicao  = -1         # posição do estado na lista da fonte; -1 = desconhecido
        Total    = @(Get-EstadosPossiveis).Count
        Situacao = 'Ativa'    # Ativa, Concluida ou Falha
        Conexao  = $null      # texto devolvido por Iniciar; vazio = sem conexão
        Avisados = @()        # estados já avisados por voz (Update-Avisos)
    }

    try { $script:Maquina.Conexao = [string](& $script:Fonte.Iniciar $script:Maquina.Nome) }
    catch {
        Set-Falha $script:Maquina $_.Exception.Message
        return
    }
    Update-Maquina $script:Maquina
}

<#
.SYNOPSIS
    Consulta a máquina, se ela ainda estiver em acompanhamento.
.DESCRIPTION
    Não faz nada se ela já tiver concluído ou falhado.
.NOTES
    Contexto de uso: chamada pelo relógio da janela (Show-Interface), a cada
    $IntervaloConsultaSegundos, antes de Update-Tela, Update-Avisos e
    Update-Acoes.

    Parâmetros: nenhum.
#>
function Update-Monitoramento {
    if ($script:Maquina.Situacao -eq 'Ativa') { Update-Maquina $script:Maquina }
}

<#
.SYNOPSIS
    Devolve, em ordem, todos os estados possíveis da fonte em uso.
.OUTPUTS
    Os nomes dos estados, de $script:Fonte.
.NOTES
    Contexto de uso: chamada por Start-Acompanhamento, para saber o total de
    estados, e por Get-LarguraEstado, para caber o maior nome.

    Parâmetros: nenhum.
#>
function Get-EstadosPossiveis {
    $script:Fonte.Estados
}

# ----- Ações de apoio à sincronização (-TomeAcao) -----
#
# Só existem no agente: o monitor é um observador passivo. Cada ação roda na
# própria thread, sem travar a janela nem a consulta dos estados, e é disparada
# uma vez por execução do programa.

<#
.SYNOPSIS
    Mostra uma notificação do Windows em nome do agente.
.DESCRIPTION
    Registra o agente, para o usuário atual, como origem de notificações, o que
    o Windows exige e não requer administrador. Uma falha é avisada uma vez no
    console e desliga as notificações nesta execução ($script:Notificar); a
    ação continua.
.PARAMETER Titulo
    Primeira linha da notificação.
.PARAMETER Texto
    Segunda linha, com o detalhe.
.NOTES
    Contexto de uso: chamada por Start-Acao, no início de cada ação, e por
    Write-MensagensAcoes, no fim. Só ocorre com -TomeAcao.
#>
function Show-Notificacao {
    param([string]$Titulo, [string]$Texto)

    if (-not $script:Notificar) { return }
    try {
        # O Windows só mostra notificações de um programa registrado. O registro
        # é do usuário atual e não exige administrador.
        $chave = "HKCU:\Software\Classes\AppUserModelId\$IdNotificacao"
        if (-not (Test-Path $chave)) { [void](New-Item $chave -Force -ErrorAction Stop) }
        Set-ItemProperty -Path $chave -Name DisplayName -Value $NomeNotificacao -ErrorAction Stop

        [void][Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]
        [void][Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom, ContentType = WindowsRuntime]
        $xml = [Windows.Data.Xml.Dom.XmlDocument]::new()
        $xml.LoadXml(('<toast><visual><binding template="ToastGeneric"><text>{0}</text><text>{1}</text></binding></visual></toast>' -f
            [Security.SecurityElement]::Escape($Titulo), [Security.SecurityElement]::Escape($Texto)))
        [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($IdNotificacao).Show(
            [Windows.UI.Notifications.ToastNotification]::new($xml))
    }
    catch {
        $script:Notificar = $false
        Write-Mensagem "As notificações do Windows não serão mostradas: $($_.Exception.Message)"
    }
}

<#
.SYNOPSIS
    Começa uma ação de apoio em segundo plano, sem travar a janela, e notifica
    o início.
.DESCRIPTION
    Copia a função para uma thread isolada (runspace) e a registra em
    $script:Acoes, o que impede que seja disparada de novo. Nessa thread,
    Write-Mensagem põe o texto em uma fila, lida por Write-MensagensAcoes. O
    valor devolvido pela ação é descartado.
.PARAMETER Funcao
    Nome da função a executar, que deve ter um título em $TitulosAcoes. Ela não
    pode ter parâmetros obrigatórios e, do script, só pode usar Write-Mensagem
    e $TempoLimiteSyncSegundos.
.NOTES
    Contexto de uso: chamada por Update-Acoes, com 'Invoke-Gpupdate' ou
    'Invoke-Sincronizacao'.
#>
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
        Avisada    = $false    # se o fim dela já foi notificado
        Ultima     = ''        # última mensagem, usada na notificação do fim
    }
    Show-Notificacao "Início: $($TitulosAcoes[$Funcao])" 'Em andamento, em segundo plano.'
}

<#
.SYNOPSIS
    Escreve no console as mensagens que as ações deixaram desde a última
    chamada e notifica o fim de cada ação.
.DESCRIPTION
    A notificação do fim aparece uma vez por ação e traz a última mensagem
    dela.
.PARAMETER Maquina
    Objeto da máquina, cujo nome aparece nas mensagens.
.NOTES
    Contexto de uso: chamada por Update-Acoes, a cada consulta, e por
    Stop-Acoes, para as últimas mensagens ao fechar o programa.
#>
function Write-MensagensAcoes {
    param($Maquina)

    foreach ($nome in $script:Acoes.Keys) {
        $acao = $script:Acoes[$nome]
        # Lido antes das mensagens: se já terminou, não chegam outras depois
        $terminou = $acao.Execucao.IsCompleted
        $texto = ''
        while ($acao.Mensagens.TryDequeue([ref]$texto)) {
            Write-Evento $Maquina $texto
            $acao.Ultima = $texto
        }
        if ($terminou -and -not $acao.Avisada) {
            $acao.Avisada = $true
            Show-Notificacao "Fim: $($TitulosAcoes[$nome])" $acao.Ultima
        }
    }
}

<#
.SYNOPSIS
    Dispara as ações de apoio conforme o estado da máquina.
.DESCRIPTION
    O gpupdate é disparado em $EstadoGpupdate; a sincronização, no primeiro dos
    dois últimos estados da fonte que aparecer. Cada uma ocorre uma vez por
    execução, e uma não espera a outra. Depois, escreve as mensagens pendentes
    das ações. Sem -TomeAcao, não faz nada.
.NOTES
    Contexto de uso: chamada por Show-Interface: assim que a janela aparece,
    para o estado já encontrado ao abrir, e pelo relógio, a cada
    $IntervaloConsultaSegundos, depois da consulta.

    Parâmetros: nenhum.
#>
function Update-Acoes {
    if (-not $TomeAcao) { return }

    $maquina = $script:Maquina
    if ($maquina.Estado -eq $EstadoGpupdate -and -not $script:Acoes.ContainsKey('Invoke-Gpupdate')) {
        Start-Acao 'Invoke-Gpupdate'
    }
    if ($maquina.Estado -in $script:Fonte.Estados[-2, -1] -and -not $script:Acoes.ContainsKey('Invoke-Sincronizacao')) {
        Start-Acao 'Invoke-Sincronizacao'
    }
    Write-MensagensAcoes $maquina
}

<#
.SYNOPSIS
    Deixa de acompanhar as ações e libera as threads delas.
.DESCRIPTION
    Antes, escreve as mensagens pendentes. O que já foi pedido ao Windows
    (gpupdate ou sincronização) continua por conta dele.
.NOTES
    Contexto de uso: chamada por Invoke-Agente, ao fechar o programa, mesmo em
    caso de erro.

    Parâmetros: nenhum.
#>
function Stop-Acoes {
    if ($script:Acoes.Count -eq 0) { return }

    Write-MensagensAcoes $script:Maquina
    foreach ($acao in $script:Acoes.Values) {
        $acao.PowerShell.Stop()
        $acao.PowerShell.Dispose()
        $acao.Runspace.Dispose()
    }
    $script:Acoes.Clear()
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
    Avisa por voz quando a máquina aparece pela primeira vez em um dos estados
    de $AvisosVoz.
.DESCRIPTION
    Cada aviso ocorre uma vez por estado e por execução, e também é escrito no
    console. Com -Silencio, não faz nada.
.NOTES
    Contexto de uso: chamada por Show-Interface: assim que a janela aparece e
    pelo relógio, a cada $IntervaloConsultaSegundos.

    Parâmetros: nenhum.
#>
function Update-Avisos {
    if ($Silencio) { return }

    foreach ($maquina in @($script:Maquina)) {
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
    Contexto de uso: chamada por Invoke-Agente, ao fechar o programa, mesmo em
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

# Tamanho da letra do estado, em pontos de tela
$TamanhoLetraEstado = 26

<#
.SYNOPSIS
    Calcula a largura da janela para caber, em negrito, o nome de qualquer
    estado.
.DESCRIPTION
    Considera o tamanho de letra de $TamanhoLetraEstado.
.OUTPUTS
    Largura, na unidade de medida da janela; no mínimo 300.
.NOTES
    Contexto de uso: chamada por Show-Interface, uma vez, ao montar a janela.

    Parâmetros: nenhum.
#>
function Get-LarguraEstado {
    $maior = 0
    foreach ($estado in Get-EstadosPossiveis) {
        $texto = [Windows.Controls.TextBlock]::new()
        $texto.Text = $estado
        $texto.FontSize = $TamanhoLetraEstado
        $texto.FontWeight = 'Bold'
        $texto.Measure([Windows.Size]::new([double]::PositiveInfinity, [double]::PositiveInfinity))
        $maior = [math]::Max($maior, $texto.DesiredSize.Width)
    }
    # 52: margem interna de 24 de cada lado, mais folga. O mínimo de 300 mantém
    # os botões da barra de título com espaço.
    [math]::Max(300, [math]::Ceiling($maior) + 52)
}

<#
.SYNOPSIS
    Mostra na janela o estado atual da máquina.
.DESCRIPTION
    Atualiza a cor, o texto e a dica do retângulo. Não consulta a fonte.
.PARAMETER Tela
    Tabela com os elementos da janela, montada por Show-Interface: Cor (o
    retângulo) e Marca (o texto do estado).
.NOTES
    Contexto de uso: chamada por Show-Interface ao abrir e a cada volta do
    relógio.
#>
function Update-Tela {
    param($Tela)

    $maquina = $script:Maquina
    $falhou = $maquina.Situacao -eq 'Falha'
    $Tela.Cor.Background = if ($falhou) { '#BFBFBF' } else { Get-CorProgresso $maquina.Posicao $maquina.Total }
    $Tela.Cor.ToolTip = $maquina.Estado
    # Texto longo demais, como o motivo de uma falha, termina em "..."; o
    # texto completo fica na dica do retângulo
    $Tela.Marca.Text = $maquina.Estado
    $Tela.Marca.FontWeight = if ($maquina.Situacao -eq 'Concluida') { 'Bold' } else { 'Normal' }
    [Windows.Automation.AutomationProperties]::SetName($Tela.Marca, "$($maquina.Nome): $($maquina.Estado)")
}

<#
.SYNOPSIS
    Monta e mostra a janela do agente e só retorna quando ela é fechada.
.DESCRIPTION
    Liga dois relógios: um que, a cada $IntervaloConsultaSegundos, consulta a
    máquina, atualiza a janela, fala os avisos e dispara as ações; e outro que,
    a cada $IntervaloAntiBloqueioSegundos, move o mouse para evitar o bloqueio
    de tela. O segundo não é ligado se Initialize-AntiBloqueio falhar.
.NOTES
    Contexto de uso: chamada por Invoke-Agente, depois de Start-Acompanhamento.

    Parâmetros: nenhum.
#>
function Show-Interface {
    $janela = [Windows.Markup.XamlReader]::Parse(@'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="WidthAndHeight" ResizeMode="CanMinimize" WindowStartupLocation="CenterScreen">
  <!-- O estado ocupa a janela inteira, sem margens. O título é o hostname. -->
  <Border x:Name="Cor" Height="96">
    <TextBlock x:Name="Marca" Foreground="Black" Margin="24,0" TextTrimming="CharacterEllipsis"
               HorizontalAlignment="Center" VerticalAlignment="Center"/>
  </Border>
</Window>
'@)

    # Os eventos abaixo só ocorrem durante o ShowDialog, com $tela ainda em escopo
    $tela = @{
        Cor   = $janela.FindName('Cor')
        Marca = $janela.FindName('Marca')
    }
    $tela.Cor.Width = Get-LarguraEstado
    $tela.Marca.FontSize = $TamanhoLetraEstado
    $janela.Title = $script:Maquina.Nome

    $relogio = [Windows.Threading.DispatcherTimer]::new()
    $relogio.Interval = [timespan]::FromSeconds($IntervaloConsultaSegundos)
    $relogio.Add_Tick({
        Update-Monitoramento
        Update-Tela $tela
        Update-Avisos
        Update-Acoes
    })

    $antiBloqueio = [Windows.Threading.DispatcherTimer]::new()
    $antiBloqueio.Interval = [timespan]::FromSeconds($IntervaloAntiBloqueioSegundos)
    $antiBloqueio.Add_Tick({ Invoke-MovimentoMouse })

    # Para o estado já encontrado ao abrir, sem esperar a primeira consulta
    $janela.Add_ContentRendered({ Update-Avisos; Update-Acoes })

    Update-Tela $tela
    $relogio.Start()
    if (Initialize-AntiBloqueio) { $antiBloqueio.Start() }
    try { [void]$janela.ShowDialog() }
    finally {
        $relogio.Stop()
        $antiBloqueio.Stop()
    }
}

<#
.SYNOPSIS
    Executa o agente: acompanha a máquina na janela até que ela seja fechada.
.DESCRIPTION
    Registra o início automático e o remove se a janela for fechada no último
    estado; fechada antes, o agente volta no próximo logon. Ao terminar, mesmo
    por erro ou Ctrl+C, encerra as ações, a voz e o acompanhamento.
.PARAMETER Fonte
    Fonte de informações do onboarding, montada por Get-FonteOnboarding. Fica
    em $script:Fonte.
.OUTPUTS
    Código de saída do script: 0, sucesso; 1, falha na janela.
.NOTES
    Contexto de uso: chamada pelo programa principal, na execução normal e com
    -Demo.
#>
function Invoke-Agente {
    param([hashtable]$Fonte)

    $script:Fonte = $Fonte
    try {
        Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
        Register-InicioAutomatico
        Start-Acompanhamento
        Show-Interface

        # Fechada no último estado, o provisionamento terminou: o agente não
        # precisa mais voltar no logon. Fechada antes, ele volta.
        if ($script:Maquina.Situacao -eq 'Concluida') {
            Unregister-InicioAutomatico
        }
        return 0
    }
    catch {
        Write-Mensagem "Falha na janela do agente: $($_.Exception.Message)"
        return 1
    }
    finally {
        # Executado também em caso de erro ou Ctrl+C
        Stop-Acoes
        Stop-Avisos
        if ($script:Maquina) { Stop-Monitoramento $script:Maquina }
    }
}

# Programa principal

# A janela e a sincronização usam APIs que só o Windows PowerShell 5.1
# carrega, presente em todo Windows 10 e 11. Aberto no PowerShell 7 (padrão
# da extensão PowerShell do VS Code, se ele estiver instalado), o agente se
# reabre no Windows PowerShell, pelo caminho completo, com as mesmas opções,
# e devolve o código de saída dele. Só o 7 ('Core') é reaberto: um Windows
# PowerShell anterior ao 5.1 não tem PSEdition e entraria em ciclo.
if ($PSVersionTable.PSEdition -eq 'Core') {
    $opcoes = @(foreach ($nome in $PSBoundParameters.Keys) { if ($PSBoundParameters[$nome]) { "-$nome" } }) + @($args)
    $argumentos = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath) + $opcoes
    $inicio = [Diagnostics.ProcessStartInfo]::new((Join-Path $env:windir 'System32\WindowsPowerShell\v1.0\powershell.exe'))
    $inicio.Arguments = ($argumentos | ForEach-Object { '"{0}"' -f $_ }) -join ' '
    $inicio.UseShellExecute = $false    # mesmo console: as mensagens continuam aqui
    # Sem a lista de pastas de módulos do PowerShell 7: herdada, ela faria o
    # Windows PowerShell carregar módulos do 7. Sem ela, ele monta a própria.
    [void]$inicio.Environment.Remove('PSModulePath')
    $processo = [Diagnostics.Process]::Start($inicio)
    $processo.WaitForExit()
    exit $processo.ExitCode
}

if ($args.Count -gt 0) {
    Write-Mensagem "Parâmetro desconhecido: $($args -join ' ')"
    Write-Mensagem
    Show-Ajuda
    exit 2
}

if ($Ajuda) {
    Show-Ajuda
    exit 0
}

if ($Sync -and -not $Demo) {
    if ($TomeAcao) {
        Write-Mensagem 'A opção -TomeAcao não pode ser usada com -Sync.'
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
exit (Invoke-Agente -Fonte $fonte)

