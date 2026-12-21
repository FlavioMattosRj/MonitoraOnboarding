<#
.SYNOPSIS
    Agente que acompanha o provisionamento (onboarding) da máquina em que é
    executado.
.DESCRIPTION
    Versão simplificada do monitor, feita para rodar na própria máquina sendo
    provisionada. Mostra uma janela com o estado atual desta máquina. Requer o
    Windows PowerShell 5.1. Sem parâmetros, acompanha um onboarding simulado,
    como -Demo.

    Enquanto o provisionamento não termina, o agente:
      - volta sozinho a cada logon do usuário atual (chave Run do HKCU); o
        registro é removido quando a janela é fechada no último estado;
      - evita o bloqueio de tela, movendo o mouse 1 pixel a cada 60 segundos.

    Códigos de saída:
      0  sucesso
      1  falha na sincronização ou ao abrir a janela
      2  parâmetro desconhecido
      3  nenhuma inscrição em MDM foi encontrada
      4  versão do PowerShell não suportada
.PARAMETER Sync
    Pede a sincronização com Empresa/Escola (MDM) e aguarda o término.
.PARAMETER Demo
    Abre a janela com um onboarding simulado. Não consulta nem altera a máquina
    e tem precedência sobre -Sync. É o comportamento padrão.
.PARAMETER Ajuda
    Mostra as opções do script. Também aceita -Help.
.EXAMPLE
    .\AgenteProvisionamento.ps1
.EXAMPLE
    .\AgenteProvisionamento.ps1 -Sync
#>

# Sem [CmdletBinding()] de propósito: assim um parâmetro desconhecido, ou um
# valor sem nome de parâmetro, chega em $args e o script responde com a ajuda,
# em vez de um erro do PowerShell.
param(
    [switch]$Sync,
    [switch]$Demo,
    [Alias('Help')]
    [switch]$Ajuda
)

$TempoLimiteSyncSegundos = 120
$IntervaloConsultaSegundos = 2

# ----- Estados do onboarding -----

# Estados informados pela fonte, em ordem (no -Demo, pelo simulador).
$EstadosDaFonte = @(
    'Active Directory OK'
    'Entra ID OK'
    'Intune OK'
    'Defender OK'
)

# Estados alcançados só pela passagem do tempo, depois do último estado da
# fonte, nesta ordem. Segundos: espera a partir da chegada ao estado anterior;
# com 15 e 20, "Equipamento OK" vem 35 segundos depois de "Defender OK".
# Os horários são salvos e sobrevivem a reboot e hibernação (ver "Estados por
# tempo", mais abaixo).
$EstadosPorTempo = @(
    @{ Nome = 'Aplicando Políticas'; Segundos = 15 }
    @{ Nome = 'Equipamento OK';      Segundos = 20 }
)

# Estado que, percebido pela interface (Update-Acoes), faz o agente reaplicar
# as políticas e sincronizar (Start-AcaoEntraID)
$EstadoAcaoEntraID = 'Entra ID OK'

# Intervalo do movimento do mouse que evita o bloqueio de tela
$IntervaloAntiBloqueioSegundos = 60

# Início automático no logon do usuário atual, até o último estado
$ChaveInicioAutomatico = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$NomeInicioAutomatico = 'AgenteProvisionamento'

# Máquina acompanhada e a fonte que informa os estados (ver Monitoramento)
$script:Maquina = $null
$script:Fonte = $null

# Horários das transições por tempo, salvos na área local do usuário. Fica
# desligado se o arquivo existir mas não puder ser lido, para não sobrescrevê-lo.
$ArquivoHorarios = if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'AgenteProvisionamento\horarios.txt' }
$script:SalvarHorarios = [bool]$ArquivoHorarios
$script:HorariosSalvos = $null

# Execução em segundo plano da ação no Entra ID (ver Start-AcaoEntraID)
$script:Acao = $null

# Última mensagem escrita, usada para explicar uma sincronização sem sucesso
$script:UltimaMensagem = ''

# Única saída de mensagens do script. Sem console, escrever na tela pode gerar
# exceção; nesse caso a mensagem é descartada e a execução continua.
function Write-Mensagem {
    param([string]$Texto = '')

    if ($Texto) { $script:UltimaMensagem = $Texto }
    try { Write-Host $Texto -ErrorAction Stop } catch { }
}

function Show-Ajuda {
    Write-Mensagem 'Agente de Provisionamento'
    Write-Mensagem
    Write-Mensagem 'Uso:'
    Write-Mensagem '  .\AgenteProvisionamento.ps1 [opções]'
    Write-Mensagem
    Write-Mensagem 'Opções (maiúsculas e minúsculas são equivalentes):'
    Write-Mensagem '  -Demo    Abre a janela com um onboarding simulado desta máquina (padrão).'
    Write-Mensagem '  -Sync    Pede a sincronização com Empresa/Escola (MDM).'
    Write-Mensagem '  -Ajuda   Mostra esta ajuda. Também aceita -Help.'
    Write-Mensagem
    Write-Mensagem 'Sem opções, abre a janela com o onboarding simulado, como -Demo.'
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

# ----- Sistema: início automático e bloqueio de tela -----

# Faz o agente abrir sozinho a cada logon do usuário atual. Não exige
# administrador. Uma falha só é avisada: o acompanhamento continua.
function Register-InicioAutomatico {
    $powershell = Join-Path $env:windir 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $comando = '"{0}" -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{1}"' -f $powershell, $PSCommandPath
    try {
        if (-not (Test-Path $ChaveInicioAutomatico)) { [void](New-Item $ChaveInicioAutomatico -Force) }
        Set-ItemProperty -Path $ChaveInicioAutomatico -Name $NomeInicioAutomatico -Value $comando
    }
    catch { Write-Mensagem "Não foi possível ativar o início automático: $($_.Exception.Message)" }
}

# Desfaz Register-InicioAutomatico.
function Unregister-InicioAutomatico {
    try {
        if (Get-ItemProperty -Path $ChaveInicioAutomatico -Name $NomeInicioAutomatico -ErrorAction SilentlyContinue) {
            Remove-ItemProperty -Path $ChaveInicioAutomatico -Name $NomeInicioAutomatico
        }
    }
    catch { Write-Mensagem "Não foi possível desativar o início automático: $($_.Exception.Message)" }
}

# Prepara o movimento do mouse. Devolve $false se não for possível.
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

# Move o mouse 1 pixel para a esquerda e o devolve à posição original. O
# movimento é uma entrada real, que reinicia a contagem de inatividade do
# Windows; mudar só a posição (SetCursorPos) não reiniciaria. A volta usa a
# posição salva, porque a aceleração do mouse pode alterar o movimento relativo.
function Invoke-MovimentoMouse {
    $ponto = New-Object AgenteProvisionamento.Mouse+POINT
    if (-not [AgenteProvisionamento.Mouse]::GetCursorPos([ref]$ponto)) { return }
    [AgenteProvisionamento.Mouse]::mouse_event(0x0001, -1, 0, 0, [UIntPtr]::Zero)    # 0x0001: movimento
    [void][AgenteProvisionamento.Mouse]::SetCursorPos($ponto.X, $ponto.Y)
}

# ----- Simulador: fonte de estados do -Demo -----

# Devolve, em ordem, os estados do onboarding de um computador novo
# no Microsoft 365 (ingresso híbrido), do AD até a sincronização com o Intune.
function Get-EstadosOnboarding {
    $EstadosDaFonte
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

# Adapta o simulador ao formato de fonte usado pelo monitoramento.
function New-FonteDemo {
    @{
        Estados   = @(Get-EstadosOnboarding)
        Iniciar   = { param($Nome) Start-Simulador }
        Consultar = { param($Conexao) Get-EstadoOnboarding $Conexao }
        Encerrar  = { param($Conexao) Stop-Simulador $Conexao }
    }
}

# ----- Monitoramento do computador atual: não depende da fonte nem da interface -----
#
# $script:Fonte é uma tabela com:
#   Estados    textos dos estados, em ordem
#   Iniciar    recebe o hostname e devolve uma "conexão", de formato livre
#   Consultar  recebe a conexão e devolve o texto do estado atual, sem demora
#              (roda na thread da janela); gera exceção em caso de falha
#   Encerrar   recebe a conexão e libera os recursos dela

# Deixa de acompanhar a máquina e libera os recursos da fonte (no -Demo, a thread).
function Stop-Monitoramento {
    param($Maquina)

    if ($null -eq $Maquina.Conexao) { return }

    try { & $script:Fonte.Encerrar $Maquina.Conexao }
    catch { Write-Mensagem "$($Maquina.Nome): falha ao encerrar: $($_.Exception.Message)" }
    $Maquina.Conexao = $null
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

# ----- Ações do agente: disparadas pela interface (Update-Acoes) -----

# Executa o gpupdate /force e só retorna quando ele termina. A saída dele vai
# para o console. Devolve $true se ele terminou sem erro.
function Invoke-Gpupdate {
    param($Maquina)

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

    try {
        $processo = [Diagnostics.Process]::Start($info)
        # Se alguma política exigir logoff ou reinicialização, o gpupdate
        # pergunta se pode fazê-lo; a resposta é não, para não travar à espera
        $processo.StandardInput.WriteLine('N')
        $processo.StandardInput.WriteLine('N')
        $processo.StandardInput.Close()
        $saida = $processo.StandardOutput.ReadToEndAsync()
        $erros = $processo.StandardError.ReadToEndAsync()
        # Espera em passos curtos, para a execução poder ser interrompida
        while (-not $processo.WaitForExit(200)) { }
        $processo.WaitForExit()

        foreach ($linha in ($saida.Result + "`n" + $erros.Result) -split '\r?\n') {
            if ($linha.Trim()) { Write-Evento $Maquina "gpupdate: $($linha.Trim())" }
        }
        if ($processo.ExitCode -ne 0) { Write-Evento $Maquina "O gpupdate terminou com o código $($processo.ExitCode)." }
        return $processo.ExitCode -eq 0
    }
    catch {
        Write-Evento $Maquina "Falha ao executar o gpupdate: $($_.Exception.Message)"
        return $false
    }
}

# Reaplica as políticas de grupo e, quando termina, tenta a sincronização com
# Trabalho ou Escola. Roda em segundo plano (Start-AcaoEntraID); o andamento
# vai só para o console.
function Invoke-AcaoEntraID {
    param($Maquina)

    Write-Evento $Maquina 'Aplicando as políticas de grupo (gpupdate /force)...'
    [void](Invoke-Gpupdate $Maquina)

    Write-Evento $Maquina 'Tentando sincronizar com Trabalho ou Escola...'
    $script:UltimaMensagem = ''
    if ((Invoke-Sincronizacao) -eq 0) {
        Write-Evento $Maquina 'Sincronização bem-sucedida. Revise as configurações em Configurações > Contas > Acessar trabalho ou escola.'
    }
    else {
        Write-Evento $Maquina "Tentativa de sincronização sem sucesso. $script:UltimaMensagem"
    }
}

# Chamada pela interface (Update-Acoes), ao perceber o estado
# $EstadoAcaoEntraID. Executa
# Invoke-AcaoEntraID em uma thread isolada (runspace): o gpupdate e a
# sincronização seguem um após o outro, enquanto a janela continua
# consultando e mostrando o estado. As mensagens da thread vão para uma fila,
# escrita no console por Receive-AcaoEntraID.
function Start-AcaoEntraID {
    param($Maquina)

    $fila = [Collections.Concurrent.ConcurrentQueue[string]]::new()
    $sessao = [Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
    foreach ($nome in 'Invoke-AcaoEntraID', 'Invoke-Gpupdate', 'Invoke-Sincronizacao', 'Write-Evento') {
        $sessao.Commands.Add([Management.Automation.Runspaces.SessionStateFunctionEntry]::new(
            $nome, (Get-Item "function:$nome").Definition))
    }
    # Na thread, as mensagens vão para a fila, e não para o console
    $sessao.Commands.Add([Management.Automation.Runspaces.SessionStateFunctionEntry]::new('Write-Mensagem',
        'param([string]$Texto = ''''); if ($Texto) { $script:UltimaMensagem = $Texto }; $Mensagens.Enqueue($Texto)'))
    foreach ($variavel in @{ Mensagens = $fila; TempoLimiteSyncSegundos = $TempoLimiteSyncSegundos; UltimaMensagem = '' }.GetEnumerator()) {
        $sessao.Variables.Add([Management.Automation.Runspaces.SessionStateVariableEntry]::new(
            $variavel.Key, $variavel.Value, ''))
    }

    $runspace = [runspacefactory]::CreateRunspace($sessao)
    $runspace.Open()
    $ps = [powershell]::Create()
    $ps.Runspace = $runspace
    [void]$ps.AddCommand('Invoke-AcaoEntraID').AddArgument([pscustomobject]@{ Nome = $Maquina.Nome })

    $script:Acao = [pscustomobject]@{
        Maquina      = $Maquina
        Mensagens    = $fila
        Interrompida = $false
        Runspace     = $runspace
        PowerShell   = $ps
        Execucao     = $ps.BeginInvoke()
    }
}

# Escreve no console as mensagens da ação em segundo plano e, quando ela
# termina, libera a thread. Chamada a cada consulta da janela.
function Receive-AcaoEntraID {
    $acao = $script:Acao
    if (-not $acao) { return }

    # Lido antes da fila: se já terminou, a fila já tem todas as mensagens
    $terminou = $acao.Execucao.IsCompleted
    $texto = $null
    while ($acao.Mensagens.TryDequeue([ref]$texto)) { Write-Mensagem $texto }
    if (-not $terminou) { return }

    if ($acao.Interrompida) { Write-Evento $acao.Maquina 'Ação do Entra ID interrompida ao fechar o agente.' }
    else {
        try { [void]$acao.PowerShell.EndInvoke($acao.Execucao) }
        catch { Write-Evento $acao.Maquina "Falha na ação do Entra ID: $($_.Exception.Message)" }
    }
    $acao.PowerShell.Dispose()
    $acao.Runspace.Dispose()
    $script:Acao = $null
}

# Interrompe a ação em segundo plano, se ainda estiver rodando. Um gpupdate já
# iniciado continua sozinho até o fim.
function Stop-AcaoEntraID {
    $acao = $script:Acao
    if (-not $acao) { return }

    if (-not $acao.Execucao.IsCompleted) {
        $acao.PowerShell.Stop()
        $acao.Interrompida = $true
    }
    Receive-AcaoEntraID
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

    try { $estado = & $script:Fonte.Consultar $Maquina.Conexao }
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

# Começa a acompanhar o computador atual.
function Start-Acompanhamento {
    $script:Maquina = [pscustomobject]@{
        Nome     = $env:COMPUTERNAME
        Estado   = 'Sem informação'
        Posicao  = -1         # posição do estado na lista da fonte; -1 = desconhecido
        Total    = @(Get-EstadosPossiveis).Count
        Situacao = 'Ativa'    # Ativa, Concluida ou Falha
        Conexao  = $null
        Fase     = 'Fonte'    # Fonte ou Tempo (ver Estados por tempo)
        Horarios = $null
    }

    if (Resume-FasePorTempo $script:Maquina) { return }

    try { $script:Maquina.Conexao = & $script:Fonte.Iniciar $script:Maquina.Nome }
    catch {
        Set-Falha $script:Maquina $_.Exception.Message
        return
    }
    Update-Maquina $script:Maquina
}

function Update-Monitoramento {
    if ($script:Maquina.Situacao -eq 'Ativa') { Update-Maquina $script:Maquina }
}

# Textos de todos os estados possíveis, em ordem.
function Get-EstadosPossiveis {
    @($script:Fonte.Estados) + @($EstadosPorTempo | ForEach-Object { $_.Nome })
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

# Tamanho da letra do estado, em pontos de tela
$TamanhoLetraEstado = 26

# Largura da janela para caber, em negrito, o nome de qualquer estado.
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

# Mostra na janela o estado atual da máquina.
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

# Último estado percebido pela interface (ver Update-Acoes)
$script:EstadoPercebido = $null

# Controlador das ações do agente. A cada consulta, a interface percebe o
# estado mostrado e decide: ao perceber a chegada a $EstadoAcaoEntraID,
# dispara a ação no Entra ID, uma vez só. O monitoramento e a fonte só
# informam o estado; não disparam nada. Também repassa ao console as
# mensagens da ação em andamento.
function Update-Acoes {
    Receive-AcaoEntraID

    $estado = $script:Maquina.Estado
    if ($estado -eq $script:EstadoPercebido) { return }
    $script:EstadoPercebido = $estado

    if ($estado -eq $EstadoAcaoEntraID) { Start-AcaoEntraID $script:Maquina }
}

# Mostra a janela e só retorna quando ela é fechada.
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
        Update-Acoes
    })

    $antiBloqueio = [Windows.Threading.DispatcherTimer]::new()
    $antiBloqueio.Interval = [timespan]::FromSeconds($IntervaloAntiBloqueioSegundos)
    $antiBloqueio.Add_Tick({ Invoke-MovimentoMouse })

    Update-Tela $tela
    Update-Acoes
    $relogio.Start()
    if (Initialize-AntiBloqueio) { $antiBloqueio.Start() }
    try { [void]$janela.ShowDialog() }
    finally {
        $relogio.Stop()
        $antiBloqueio.Stop()
    }
}

# Acompanha a máquina na janela, até que ela seja fechada, e devolve o código
# de saída.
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
            Set-HorariosSalvos $script:Maquina.Nome $null
        }
        return 0
    }
    catch {
        Write-Mensagem "Falha na janela do agente: $($_.Exception.Message)"
        return 1
    }
    finally {
        # Executado também em caso de erro ou Ctrl+C
        if ($script:Maquina) { Stop-Monitoramento $script:Maquina }
        Stop-AcaoEntraID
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
    exit (Invoke-Sincronizacao)
}

# Padrão, com ou sem -Demo: a janela com o onboarding simulado
exit (Invoke-Agente -Fonte (New-FonteDemo))
