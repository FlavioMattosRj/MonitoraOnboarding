<#
.SYNOPSIS
    Monitora o provisionamento (onboarding) da máquina em que é executado.
.DESCRIPTION
    Requer o Windows PowerShell 5.1. Sem parâmetros, mostra a ajuda.

    Códigos de saída:
      0  sucesso
      1  falha na sincronização ou ao abrir a janela
      2  parâmetro desconhecido ou combinação inválida
      3  nenhuma inscrição em MDM foi encontrada
      4  versão do PowerShell não suportada
.PARAMETER Sync
    Pede a sincronização com Empresa/Escola (MDM) e aguarda o término.
.PARAMETER Demo
    Abre a janela do monitor com um onboarding simulado. Não consulta nem
    altera a máquina e tem precedência sobre -Sync.
.PARAMETER Maquinas
    Outros hostnames a simular com -Demo, separados por vírgula. O computador
    atual é sempre o primeiro da lista.
.EXAMPLE
    .\monitorProvisionamento.ps1 -Sync
.EXAMPLE
    .\monitorProvisionamento.ps1 -Demo
.EXAMPLE
    .\monitorProvisionamento.ps1 -Demo -Maquinas PC-01,PC-02
#>

# Sem [CmdletBinding()] de propósito: assim um parâmetro desconhecido chega em
# $args e o script responde com a ajuda, em vez de um erro do PowerShell.
param(
    [switch]$Sync,
    [switch]$Demo,
    [string[]]$Maquinas
)

$TempoLimiteSyncSegundos = 120
$IntervaloConsultaSegundos = 2

# Máquinas acompanhadas e a fonte que informa os estados (ver Monitoramento)
$script:Monitoradas = @()
$script:Fonte = $null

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
    Write-Mensagem '  -Sync    Pede a sincronização com Empresa/Escola (MDM).'
    Write-Mensagem '  -Demo    Abre a janela do monitor com um onboarding simulado.'
    Write-Mensagem '  -Maquinas PC-01,PC-02'
    Write-Mensagem '           Com -Demo, já começa também com estas máquinas.'
    Write-Mensagem
    Write-Mensagem 'Sem opções, mostra esta ajuda.'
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

# ----- Simulador: fonte de estados do -Demo -----

# Devolve, em ordem, os estados do onboarding de um computador novo
# no Microsoft 365 (ingresso híbrido), do AD até a sincronização com o Intune.
function Get-EstadosOnboarding {
    @(
        'Ingressado no Active Directory'
        'Políticas de grupo (GPO) aplicadas'
        'Sincronizado com o Entra ID (registro pendente)'
        'Ingresso híbrido no Entra ID concluído'
        'Usuário autenticado no Entra ID'
        'Inscrito no Intune'
        'Sincronização com o Intune em andamento'
        'Sincronizado com o Intune'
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

# ----- Monitoramento: não depende da fonte nem da interface -----
#
# $script:Fonte é uma tabela com:
#   Estados    textos dos estados, em ordem
#   Iniciar    recebe o hostname e devolve uma "conexão", de formato livre
#   Consultar  recebe a conexão e devolve o texto do estado atual, sem demora
#              (roda na thread da janela); gera exceção em caso de falha
#   Encerrar   recebe a conexão e libera os recursos dela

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
        Total    = $script:Fonte.Estados.Count
        Situacao = 'Ativa'    # Ativa, Concluida ou Falha
        Conexao  = $null
    }
    $script:Monitoradas += $maquina

    try { $maquina.Conexao = & $script:Fonte.Iniciar $Nome }
    catch {
        Set-Falha $maquina $_.Exception.Message
        return
    }
    Update-Maquina $maquina
}

# Deixa de acompanhar a máquina e libera os recursos da fonte (no -Demo, a thread).
function Stop-Monitoramento {
    param($Maquina)

    if ($null -eq $Maquina.Conexao) { return }

    try { & $script:Fonte.Encerrar $Maquina.Conexao }
    catch { Write-Mensagem "$($Maquina.Nome): falha ao encerrar: $($_.Exception.Message)" }
    $Maquina.Conexao = $null
}

# Remove uma máquina em qualquer estado, exceto o computador atual.
function Remove-Maquina {
    param([string]$Nome)

    foreach ($maquina in @($script:Monitoradas | Where-Object { $_.Nome -eq $Nome -and -not $_.Atual })) {
        Stop-Monitoramento $maquina
        $script:Monitoradas = @($script:Monitoradas | Where-Object Nome -ne $maquina.Nome)
    }
}

# Remove as máquinas que chegaram ao último estado, exceto o computador atual.
function LimpaConcluidos {
    $script:Monitoradas = @($script:Monitoradas | Where-Object { $_.Situacao -ne 'Concluida' -or $_.Atual })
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

# Consulta uma máquina e interrompe o acompanhamento no último estado ou em falha.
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
    }

    if ($Maquina.Posicao -eq $Maquina.Total - 1) {
        $Maquina.Situacao = 'Concluida'
        Stop-Monitoramento $Maquina
    }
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
    param($Maquina)

    $raiz = [Windows.Markup.XamlReader]::Parse(@'
<StackPanel xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
            xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
            Orientation="Horizontal" Margin="0,3">
  <Button x:Name="Remover" Width="20" Height="20" Margin="0,0,8,0" Padding="0"
          Background="#C42B1C" Foreground="White" BorderThickness="0"
          FontWeight="Bold" Content="&#x2212;"/>
  <TextBlock x:Name="Nome" Width="82" FontFamily="Consolas" FontSize="14"
             VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
  <Border x:Name="Cor" Width="140" Height="24" Margin="8,0,0,0">
    <TextBlock x:Name="Marca" FontWeight="Bold" Foreground="Black"
               HorizontalAlignment="Center" VerticalAlignment="Center"/>
  </Border>
</StackPanel>
'@)

    $linha = @{ Raiz = $raiz; Cor = $raiz.FindName('Cor'); Marca = $raiz.FindName('Marca') }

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
            $Tela.Linhas[$maquina.Nome] = New-LinhaMaquina $maquina
            [void]$Tela.Painel.Children.Add($Tela.Linhas[$maquina.Nome].Raiz)
        }

        $linha = $Tela.Linhas[$maquina.Nome]
        $falhou = $maquina.Situacao -eq 'Falha'
        $linha.Cor.Background = if ($falhou) { '#BFBFBF' } else { Get-CorProgresso $maquina.Posicao $maquina.Total }
        $linha.Cor.ToolTip = $maquina.Estado
        $linha.Marca.Text = switch ($maquina.Situacao) { 'Concluida' { 'OK' } 'Falha' { 'Falha' } default { '' } }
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
  <DockPanel Margin="0,14">
    <DockPanel DockPanel.Dock="Top" Margin="28,0,14,10" LastChildFill="False">
      <Button x:Name="Adicionar" DockPanel.Dock="Left" Content="+" Width="30" Height="28"
              FontSize="16" FontWeight="Bold" ToolTip="Adicionar máquina"
              AutomationProperties.Name="Adicionar máquina"/>
      <Button x:Name="Limpar" DockPanel.Dock="Left" Content="Limpar concluídos"
              Height="28" Margin="8,0,0,0" Padding="10,0" ToolTip="Remover todas as máquinas concluídas, exceto a atual"/>
    </DockPanel>
    <!-- A direção invertida põe a barra à esquerda. Ela ocupa a margem de 28, e
         por isso as linhas não se deslocam quando ela aparece. Nesta área,
         HorizontalAlignment="Left" encosta as linhas na direita. -->
    <ScrollViewer x:Name="Rolagem" VerticalScrollBarVisibility="Auto" FlowDirection="RightToLeft"
                  Width="286" HorizontalAlignment="Left">
      <StackPanel x:Name="Painel" FlowDirection="LeftToRight" Width="258" HorizontalAlignment="Left"/>
    </ScrollViewer>
  </DockPanel>
</Window>
'@)

    # Os eventos abaixo só ocorrem durante o ShowDialog, com $tela ainda em escopo
    $tela = @{
        Painel = $janela.FindName('Painel')
        Limpar = $janela.FindName('Limpar')
        Linhas = @{}
    }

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
        foreach ($nome in @($env:COMPUTERNAME) + $Nomes) { Add-Maquina $nome }
        Show-Interface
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
if ($args.Count -gt 0) {
    Write-Mensagem "Parâmetro desconhecido: $($args -join ' ')"
    Write-Mensagem
    Show-Ajuda
    exit 2
}

if ($Maquinas -and -not $Demo) {
    Write-Mensagem 'A opção -Maquinas só pode ser usada com -Demo.'
    Write-Mensagem
    Show-Ajuda
    exit 2
}

if ($Demo) {
    # Com "powershell.exe -File", PC-01,PC-02 chega como um único texto
    $nomes = @(if ($Maquinas) { $Maquinas -split ',' })
    exit (Invoke-Monitor -Fonte (New-FonteDemo) -Nomes $nomes)
}

if ($Sync) {
    exit (Invoke-Sincronizacao)
}

Show-Ajuda
exit 0
