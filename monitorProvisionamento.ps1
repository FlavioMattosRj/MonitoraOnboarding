<#
.SYNOPSIS
    Monitora o provisionamento (onboarding) da máquina em que é executado.
.DESCRIPTION
    Requer o Windows PowerShell 5.1. Sem parâmetros, abre a janela do monitor com
    um onboarding simulado, como -Demo.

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
    altera a máquina e tem precedência sobre -Sync. É o comportamento padrão.
.PARAMETER Maquinas
    Outros hostnames a simular, separados por vírgula. O computador atual é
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

# Máquinas acompanhadas e a fonte que informa os estados (ver Monitoramento)
$script:Monitoradas = @()
$script:Fonte = $null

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
    Write-Mensagem '  -Demo    Abre a janela do monitor com um onboarding simulado (padrão).'
    Write-Mensagem '  -Maquinas PC-01,PC-02'
    Write-Mensagem '           Já começa também com estas máquinas.'
    Write-Mensagem '  -Sync    Pede a sincronização com Empresa/Escola (MDM).'
    Write-Mensagem '  -Ajuda   Mostra esta ajuda. Também aceita -Help.'
    Write-Mensagem
    Write-Mensagem 'Sem opções, abre a janela do monitor, como -Demo.'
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
        Total    = $script:Fonte.Estados.Count
        Situacao = 'Ativa'    # Ativa, Concluida ou Falha
        Conexao  = $null
    }
    $script:Monitoradas += $maquina
    Save-ListaMaquinas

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

# Textos de todos os estados possíveis, em ordem.
function Get-EstadosPossiveis {
    $script:Fonte.Estados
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

# Padrão, com ou sem -Demo: a janela com o onboarding simulado
# Com "powershell.exe -File", PC-01,PC-02 chega como um único texto
$nomes = @(if ($Maquinas) { $Maquinas -split ',' })
exit (Invoke-Monitor -Fonte (New-FonteDemo) -Nomes $nomes)
