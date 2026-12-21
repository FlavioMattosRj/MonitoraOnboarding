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

# Estado em que o agente reaplica as políticas e sincroniza (Invoke-AcaoEntraID)
$EstadoAcaoEntraID = 'Entra ID OK'

# Intervalo do movimento do mouse que evita o bloqueio de tela
$IntervaloAntiBloqueioSegundos = 60

# Início automático no logon do usuário atual, até o último estado
$ChaveInicioAutomatico = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$NomeInicioAutomatico = 'AgenteProvisionamento'

# Máquina acompanhada e a fonte que informa os estados (ver Monitoramento)
$script:Maquina = $null
$script:Fonte = $null

# Única saída de mensagens do script. Sem console, escrever na tela pode gerar
# exceção; nesse caso a mensagem é descartada e a execução continua.
function Write-Mensagem {
    param([string]$Texto = '')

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
    @(
        'Active Directory OK'
        'Entra ID OK'
        'Intune OK'
        'Defender OK'
    )
}

# Inicia o simulador em uma thread isolada (runspace). Ela avança um estado a
# cada 5 a 10 segundos, em tempo aleatório, e para no último.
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
            Start-Sleep -Milliseconds (Get-Random -Minimum 5000 -Maximum 10001)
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

# Chamada uma vez, ao chegar ao estado $EstadoAcaoEntraID. Na versão final,
# reaplicará as políticas de grupo (gpupdate /force) e, a seguir, tentará a
# sincronização (Invoke-Sincronizacao). Por enquanto, só registra o que fará.
# Ela roda na thread da janela: como o gpupdate pode levar minutos, a versão
# final deverá executá-lo em segundo plano, para a janela não travar.
function Invoke-AcaoEntraID {
    param($Maquina)

    Write-Evento $Maquina 'gpupdate /force: ainda não executado nesta versão'
    Write-Evento $Maquina 'Sincronização: ainda não executada nesta versão'
}

# Consulta a máquina e interrompe o acompanhamento no último estado ou em falha.
function Update-Maquina {
    param($Maquina)

    try { $estado = & $script:Fonte.Consultar $Maquina.Conexao }
    catch {
        Set-Falha $Maquina $_.Exception.Message
        return
    }

    if ($estado -ne $Maquina.Estado) {
        $Maquina.Estado = $estado
        $Maquina.Posicao = [array]::IndexOf($script:Fonte.Estados, $estado)
        Write-Evento $Maquina $estado
        if ($estado -eq $EstadoAcaoEntraID) { Invoke-AcaoEntraID $Maquina }
    }

    if ($Maquina.Posicao -eq $Maquina.Total - 1) {
        $Maquina.Situacao = 'Concluida'
        Stop-Monitoramento $Maquina
    }
}

# Começa a acompanhar o computador atual.
function Start-Acompanhamento {
    $script:Maquina = [pscustomobject]@{
        Nome     = $env:COMPUTERNAME
        Estado   = 'Sem informação'
        Posicao  = -1         # posição do estado na lista da fonte; -1 = desconhecido
        Total    = $script:Fonte.Estados.Count
        Situacao = 'Ativa'    # Ativa, Concluida ou Falha
        Conexao  = $null
    }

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
    $script:Fonte.Estados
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
    })

    $antiBloqueio = [Windows.Threading.DispatcherTimer]::new()
    $antiBloqueio.Interval = [timespan]::FromSeconds($IntervaloAntiBloqueioSegundos)
    $antiBloqueio.Add_Tick({ Invoke-MovimentoMouse })

    Update-Tela $tela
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
        if ($script:Maquina.Situacao -eq 'Concluida') { Unregister-InicioAutomatico }
        return 0
    }
    catch {
        Write-Mensagem "Falha na janela do agente: $($_.Exception.Message)"
        return 1
    }
    finally {
        # Executado também em caso de erro ou Ctrl+C
        if ($script:Maquina) { Stop-Monitoramento $script:Maquina }
    }
}

# Programa principal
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
