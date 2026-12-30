<#
.SYNOPSIS
    Acompanha a inscrição (enrollment) desta máquina no MDM (Intune), comandada
    por GPO, até o sucesso, a falha definitiva ou o tempo limite.
.DESCRIPTION
    Independente dos outros scripts do projeto. Roda no console da própria
    máquina que está sendo inscrita. Requer administrador: sem esses direitos,
    pede a elevação e continua em outra janela.

    A cada consulta, verifica o registro no Entra ID, a política (GPO), a tarefa
    agendada de inscrição, os eventos de inscrição e o registro do Windows.
    Escreve uma linha a cada mudança, no console e em um arquivo de log.

    O Windows tenta a inscrição a cada 5 minutos, por um dia, e não registra uma
    falha definitiva. Aqui, ela é declarada quando o mesmo erro, dos que exigem
    correção, se repete $FalhasSeguidasLimite vezes seguidas.

    Sem -TomeAcao, só observa. Com ele, executa o gpupdate quando falta a tarefa
    e inicia a tarefa quando não há execução próxima.

    Códigos de saída:
      0  máquina inscrita
      1  falha definitiva
      2  parâmetro desconhecido ou valor inválido
      3  tempo limite esgotado sem resultado
      4  elevação recusada ou não disponível
      5  erro inesperado
.PARAMETER IntervaloMinutos
    Minutos entre as consultas, de 1 a 60. Padrão: 1.
.PARAMETER LimiteMinutos
    Tempo máximo de acompanhamento, de 1 a 1440 minutos. Padrão: 120.
.PARAMETER TomeAcao
    Executa as ações de apoio, em número limitado.
.PARAMETER Ajuda
    Mostra as opções do script. Também aceita -Help.
.PARAMETER Elevado
    Uso interno: indica a janela aberta pela elevação.
.PARAMETER PrtUsuario
    Uso interno: situação do PRT lida antes da elevação.
.EXAMPLE
    .\MonitorInscricaoMDM.ps1
.EXAMPLE
    .\MonitorInscricaoMDM.ps1 -IntervaloMinutos 10 -LimiteMinutos 240
.EXAMPLE
    .\MonitorInscricaoMDM.ps1 -TomeAcao
#>

# Sem [CmdletBinding()] e com os números em texto, de propósito: assim um
# parâmetro desconhecido ou um valor inválido é respondido com a ajuda, em vez
# de um erro do PowerShell.
param(
    [string]$IntervaloMinutos = '1',
    [string]$LimiteMinutos = '120',
    [switch]$TomeAcao,
    [Alias('Help')]
    [switch]$Ajuda,
    [switch]$Elevado,
    [string]$PrtUsuario = ''
)

# ----- Configuração -----

$FalhasSeguidasLimite = 3           # mesmo erro, dos que exigem correção
$MaximoGpupdates = 3
$MaximoIniciosTarefa = 3
$MinutosEntreGpupdates = 15
$MinutosEntreInicios = 5            # também é o ciclo da tarefa no Windows
$TempoLimiteGpupdateSegundos = 300

$PastaLog = Join-Path $env:ProgramData 'MonitorInscricaoMDM'
$LogMdm = 'Microsoft-Windows-DeviceManagement-Enterprise-Diagnostics-Provider/Admin'
$PastaTarefa = '\Microsoft\Windows\EnterpriseMgmt\'
$ChavePolitica = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\CurrentVersion\MDM'
$ChaveInscricoes = 'HKLM:\SOFTWARE\Microsoft\Enrollments'
$ProvedorIntune = 'MS DM Server'

# Erros conhecidos do evento 76. Classe 'Correcao': repetir não resolve; conta
# para a falha definitiva. Classe 'Transitoria': basta aguardar. Os que não
# estão aqui são mostrados com o texto do Windows e não encerram o script.
$ErrosMdm = @{
    '0x80180009' = @{ Classe = 'Transitoria'; Texto = 'Outra inscrição está em andamento.' }
    '0x80180010' = @{ Classe = 'Transitoria'; Texto = 'Erro de rede. Verifique conexão, DNS e proxy.' }
    '0x80180017' = @{ Classe = 'Transitoria'; Texto = 'Serviço em manutenção.' }
    '0x8018000A' = @{ Classe = 'Correcao'; Texto = 'O Windows considera a máquina já inscrita, mas não há inscrição no Intune. Verifique outro MDM ou restos de inscrição anterior.' }
    '0x80180013' = @{ Classe = 'Correcao'; Texto = 'O usuário atingiu o limite de dispositivos. Remova dispositivos antigos ou aumente o limite.' }
    '0x80180014' = @{ Classe = 'Correcao'; Texto = 'Plataforma não aceita. Verifique as restrições de inscrição do Intune e a versão do Windows.' }
    '0x80180018' = @{ Classe = 'Correcao'; Texto = 'Problema na licença do usuário. Verifique a licença do Intune.' }
    '0x80180026' = @{ Classe = 'Correcao'; Texto = 'Inscrição bloqueada nesta máquina. Verifique a GPO "Disable MDM Enrollment" e outros agentes de gerenciamento.' }
    '0x8018002B' = @{ Classe = 'Correcao'; Texto = 'Verifique se o UPN do usuário usa um domínio válido (não .local) e se ele está no escopo de usuário do MDM.' }
}

# ----- Mensagens -----

<#
.SYNOPSIS
    Escreve uma mensagem no console e, depois de Start-Log, no arquivo de log.
.PARAMETER Texto
    Texto a escrever. Sem ele, escreve uma linha em branco.
.PARAMETER Cor
    Cor do texto no console.
#>
function Write-Mensagem {
    param([string]$Texto = '', [ConsoleColor]$Cor = 'Gray')

    try { Write-Host $Texto -ForegroundColor $Cor -ErrorAction Stop } catch { }
    if ($script:ArquivoLog) {
        try { Add-Content -LiteralPath $script:ArquivoLog -Value $Texto -Encoding UTF8 -ErrorAction Stop } catch { }
    }
}

<#
.SYNOPSIS
    Escreve uma mensagem precedida da hora.
#>
function Write-Evento {
    param([string]$Texto, [ConsoleColor]$Cor = 'Gray')

    Write-Mensagem ('{0:HH:mm:ss}  {1}' -f (Get-Date), $Texto) $Cor
}

<#
.SYNOPSIS
    Cria o arquivo de log desta execução. Se não for possível, avisa e o script
    continua só com o console.
#>
function Start-Log {
    try {
        [void](New-Item -ItemType Directory -Path $PastaLog -Force -ErrorAction Stop)
        $arquivo = Join-Path $PastaLog ('{0}_{1:yyyyMMdd_HHmmss}.log' -f $env:COMPUTERNAME, (Get-Date))
        [void](New-Item -ItemType File -Path $arquivo -ErrorAction Stop)
        $script:ArquivoLog = $arquivo
    }
    catch { Write-Mensagem "Não foi possível criar o log: $($_.Exception.Message)" Yellow }
}

<#
.SYNOPSIS
    Escreve o modo de uso. Ao mudar um parâmetro, atualize também este texto.
#>
function Show-Ajuda {
    Write-Mensagem 'Monitor de Inscrição no MDM'
    Write-Mensagem
    Write-Mensagem 'Uso:'
    Write-Mensagem '  .\MonitorInscricaoMDM.ps1 [opções]'
    Write-Mensagem
    Write-Mensagem 'Opções (maiúsculas e minúsculas são equivalentes):'
    Write-Mensagem '  -IntervaloMinutos N   Minutos entre as consultas, de 1 a 60. Padrão: 1.'
    Write-Mensagem '  -LimiteMinutos N      Tempo máximo, de 1 a 1440 minutos. Padrão: 120.'
    Write-Mensagem '  -TomeAcao             Executa o gpupdate se faltar a tarefa de inscrição e'
    Write-Mensagem '                        a inicia se não houver execução próxima.'
    Write-Mensagem '  -Ajuda                Mostra esta ajuda. Também aceita -Help.'
    Write-Mensagem
    Write-Mensagem 'Sem -TomeAcao, só observa. Requer administrador e pede a elevação.'
}

# ----- Coleta -----

<#
.SYNOPSIS
    Lê do dsregcmd a situação do registro no Entra ID.
.OUTPUTS
    Hashtable com Dominio, Entra, Prt (YES, NO ou vazio, se não foi possível ler)
    e MdmUrl. O PRT é o da conta que executa este comando.
#>
function Get-RegistroEntra {
    $saida = ''
    try { $saida = (& (Join-Path $env:windir 'System32\dsregcmd.exe') /status 2>$null) -join "`n" } catch { }

    $resultado = @{}
    foreach ($campo in @{ Dominio = 'DomainJoined'; Entra = 'AzureAdJoined'; Prt = 'AzureAdPrt'; MdmUrl = 'MdmUrl' }.GetEnumerator()) {
        $achado = [regex]::Match($saida, "(?m)^[ \t]*$($campo.Value)[ \t]*:[ \t]*(\S+)")
        $resultado[$campo.Key] = $achado.Groups[1].Value
    }
    return $resultado
}

<#
.SYNOPSIS
    Lê a política de inscrição automática gravada pela GPO.
.OUTPUTS
    Hashtable com Ativa ($true ou $false) e Credencial (texto).
#>
function Get-Politica {
    $valores = Get-ItemProperty -LiteralPath $ChavePolitica -ErrorAction SilentlyContinue
    $credencial = switch ($valores.UseAADCredentialType) {
        1 { 'usuário' }
        2 { 'dispositivo' }
        default { 'não informada' }
    }
    return @{ Ativa = ($valores.AutoEnrollMDM -eq 1); Credencial = $credencial }
}

<#
.SYNOPSIS
    Procura a tarefa agendada de inscrição automática.
.DESCRIPTION
    Reconhece a tarefa pelo comando, não pelo nome, que varia com a versão do
    Windows.
.OUTPUTS
    $null, se não existir, ou hashtable com Nome, Pasta, Estado, Ultima e Proxima
    ($null se não houver) e Resultado. Gera uma exceção se a consulta falhar por
    outro motivo.
#>
function Get-TarefaInscricao {
    try {
        $tarefas = @(Get-ScheduledTask -TaskPath "$PastaTarefa*" -ErrorAction Stop)
    }
    catch {
        # A pasta só existe depois da GPO: a ausência não é um erro
        if ($_.FullyQualifiedErrorId -like 'CmdletizationQuery_NotFound*') { return $null }
        throw
    }

    $tarefa = $tarefas | Where-Object {
        $_.Actions | Where-Object { $_.Execute -like '*deviceenroller*' -and $_.Arguments -like '*AutoEnrollMDM*' }
    } | Select-Object -First 1
    if (-not $tarefa) { return $null }

    $info = $tarefa | Get-ScheduledTaskInfo -ErrorAction Stop
    # Sem execução anterior, o Windows informa uma data antiga (1999)
    $ultima = if ($info.LastRunTime -and $info.LastRunTime.Year -gt 2000) { $info.LastRunTime }
    return @{
        Nome      = $tarefa.TaskName
        Pasta     = $tarefa.TaskPath
        Estado    = "$($tarefa.State)"
        Ultima    = $ultima
        Proxima   = $info.NextRunTime
        Resultado = '0x{0:X8}' -f $info.LastTaskResult
    }
}

<#
.SYNOPSIS
    Informa o número do registro mais recente do log de eventos do MDM, ou 0.
#>
function Get-UltimoRegistro {
    $evento = Get-WinEvent -LogName $LogMdm -MaxEvents 1 -ErrorAction SilentlyContinue
    if ($evento) { return [long]$evento.RecordId }
    return [long]0
}

<#
.SYNOPSIS
    Lê os eventos de inscrição automática, do mais antigo para o mais recente.
.DESCRIPTION
    75, sucesso; 76, falha; 77, nova tentativa após falha; 78, falha no token do
    dispositivo; 79, falha no token do usuário. Usa o número do registro, e não a
    data, porque o relógio pode ser acertado durante o provisionamento.
.PARAMETER Depois
    Só os eventos com número de registro maior que este.
.PARAMETER Maximo
    Se informado, só os mais recentes, até esta quantidade.
.OUTPUTS
    Hashtables com Id, Registro, Hora, Codigo (0x..., ou vazio) e Texto.
#>
function Get-EventosInscricao {
    param([long]$Depois = 0, [int]$Maximo = 0)

    $filtro = "*[System[(EventID >= 75 and EventID <= 79) and EventRecordID > $Depois]]"
    $opcoes = @{ LogName = $LogMdm; FilterXPath = $filtro; ErrorAction = 'Stop' }
    if ($Maximo) { $opcoes.MaxEvents = $Maximo }
    try { $eventos = @(Get-WinEvent @opcoes) }
    catch {
        if ($_.FullyQualifiedErrorId -like 'NoMatchingEventsFound*') { return }
        throw
    }

    foreach ($evento in ($eventos | Sort-Object RecordId)) {
        # O código é a última propriedade, exceto no 75, que não tem código
        $codigo = ''
        if ($evento.Id -ne 75 -and $evento.Properties.Count) {
            $codigo = '0x{0:X8}' -f $evento.Properties[$evento.Properties.Count - 1].Value
        }
        @{
            Id       = $evento.Id
            Registro = [long]$evento.RecordId
            Hora     = $evento.TimeCreated
            Codigo   = $codigo
            Texto    = ("$($evento.Message)" -split '\r?\n')[0]
        }
    }
}

<#
.SYNOPSIS
    Procura no registro do Windows a inscrição em um MDM.
.DESCRIPTION
    EnrollmentState = 1 não basta: um Windows sem MDM tem várias chaves assim. É
    preciso conferir também o provedor.
.OUTPUTS
    Hashtable com Intune ($true ou $false), Usuario e OutroMdm (provedor de outro
    MDM, se houver).
#>
function Get-Inscricao {
    $resultado = @{ Intune = $false; Usuario = ''; OutroMdm = '' }
    foreach ($chave in Get-ChildItem -LiteralPath $ChaveInscricoes -ErrorAction SilentlyContinue) {
        $dados = Get-ItemProperty -LiteralPath $chave.PSPath -ErrorAction SilentlyContinue
        if ($dados.EnrollmentState -ne 1 -or -not $dados.ProviderID) { continue }
        if ($dados.ProviderID -eq $ProvedorIntune) {
            $resultado.Intune = $true
            $resultado.Usuario = $dados.UPN
        }
        elseif ($dados.DiscoveryServiceFullURL) { $resultado.OutroMdm = $dados.ProviderID }
    }
    return $resultado
}

<#
.SYNOPSIS
    Faz uma consulta completa da máquina.
.DESCRIPTION
    A inscrição é lida por último, para já refletir os eventos encontrados.
.PARAMETER Depois
    Número do último registro de evento já tratado.
#>
function Get-Leitura {
    param([long]$Depois)

    return @{
        Entra     = Get-RegistroEntra
        Politica  = Get-Politica
        Tarefa    = Get-TarefaInscricao
        Eventos   = @(Get-EventosInscricao -Depois $Depois)
        Inscricao = Get-Inscricao
    }
}

# ----- Avaliação -----

<#
.SYNOPSIS
    Cria o acompanhamento: o que é lembrado entre as consultas.
#>
function New-Acompanhamento {
    return @{
        UltimoRegistro = Get-UltimoRegistro
        Sucesso        = $false     # evento 75 visto
        Falhas         = 0          # eventos 76 vistos
        Codigo         = ''         # erro da última falha
        Seguidas       = 0          # falhas seguidas com esse mesmo erro
        Gpupdates      = 0
        UltimoGpupdate = $null      # em minutos do cronômetro, como o seguinte
        Inicios        = 0
        UltimoInicio   = $null
        OutroMdm       = ''
    }
}

<#
.SYNOPSIS
    Informa a classe e a orientação de um código de erro.
.PARAMETER Texto
    Texto do evento, usado quando o código não é conhecido.
#>
function Get-ErroMdm {
    param([string]$Codigo, [string]$Texto = '')

    if ($ErrosMdm.ContainsKey($Codigo)) { return $ErrosMdm[$Codigo] }
    return @{ Classe = 'Desconhecida'; Texto = $Texto }
}

<#
.SYNOPSIS
    Escreve os eventos novos e atualiza as contagens do acompanhamento.
#>
function Update-Eventos {
    param([hashtable]$Acompanhamento, [object[]]$Eventos)

    foreach ($evento in $Eventos) {
        $Acompanhamento.UltimoRegistro = [Math]::Max($Acompanhamento.UltimoRegistro, $evento.Registro)
        $hora = '{0:HH:mm:ss}' -f $evento.Hora
        switch ($evento.Id) {
            75 {
                $Acompanhamento.Sucesso = $true
                $Acompanhamento.Codigo = ''
                $Acompanhamento.Seguidas = 0
                Write-Evento "Evento 75 às ${hora}: inscrição bem-sucedida." Green
            }
            76 {
                $Acompanhamento.Sucesso = $false
                $Acompanhamento.Falhas++
                if ($evento.Codigo -eq $Acompanhamento.Codigo) { $Acompanhamento.Seguidas++ }
                else {
                    $Acompanhamento.Codigo = $evento.Codigo
                    $Acompanhamento.Seguidas = 1
                }
                $erro = Get-ErroMdm $evento.Codigo $evento.Texto
                Write-Evento "Evento 76 às ${hora}: falha $($Acompanhamento.Falhas), erro $($evento.Codigo). $($erro.Texto)" Yellow
            }
            77 { Write-Evento "Evento 77 às ${hora}: nova tentativa após falha ($($evento.Codigo))." }
            78 { Write-Evento "Evento 78 às ${hora}: falha ao obter o token do dispositivo ($($evento.Codigo))." Yellow }
            79 { Write-Evento "Evento 79 às ${hora}: falha ao obter o token do usuário ($($evento.Codigo)). Verifique se há um usuário do Entra ID conectado." Yellow }
        }
    }
}

<#
.SYNOPSIS
    Decide o estado atual pela leitura e pelo acompanhamento.
.OUTPUTS
    Hashtable com Nome e Final ('Sucesso', 'Falha' ou vazio).
#>
function Get-EstadoInscricao {
    param([hashtable]$Leitura, [hashtable]$Acompanhamento)

    $final = ''
    $tarefa = $Leitura.Tarefa
    $nome = if ($Leitura.Inscricao.Intune) { $final = 'Sucesso'; 'Inscrito' }
    elseif ($Acompanhamento.Sucesso) { 'Confirmando a inscrição' }
    elseif ($Acompanhamento.Seguidas -ge $FalhasSeguidasLimite -and
        (Get-ErroMdm $Acompanhamento.Codigo).Classe -eq 'Correcao') { $final = 'Falha'; 'Falha definitiva' }
    elseif ($tarefa -and $tarefa.Estado -eq 'Running') { 'Tentando a inscrição' }
    elseif ($Acompanhamento.Codigo) { 'Falhou, aguardando nova tentativa' }
    elseif ($Leitura.Entra.Dominio -eq 'NO') { 'Fora do domínio' }
    elseif ($Leitura.Entra.Entra -eq 'NO') { 'Aguardando registro no Entra ID' }
    elseif ($tarefa) { 'Aguardando tentativa' }
    elseif (-not $Leitura.Politica.Ativa) { 'Aguardando GPO' }
    else { 'Aguardando tarefa' }

    return @{ Nome = $nome; Final = $final }
}

<#
.SYNOPSIS
    Descreve a tarefa agendada em uma linha.
#>
function Get-TextoTarefa {
    param([hashtable]$Tarefa)

    if (-not $Tarefa) { return 'tarefa não encontrada' }
    $estado = switch ($Tarefa.Estado) {
        'Ready' { 'pronta' }
        'Running' { 'em execução' }
        'Disabled' { 'desabilitada' }
        'Queued' { 'na fila' }
        default { $Tarefa.Estado }
    }
    $ultima = if ($Tarefa.Ultima) { '{0:dd/MM HH:mm} ({1})' -f $Tarefa.Ultima, $Tarefa.Resultado } else { 'nunca' }
    $proxima = if ($Tarefa.Proxima) { '{0:dd/MM HH:mm}' -f $Tarefa.Proxima } else { 'nenhuma' }
    return "tarefa $estado, última execução: $ultima, próxima: $proxima"
}

<#
.SYNOPSIS
    Escreve a situação de cada etapa, no início e quando não há sucesso.
#>
function Show-Diagnostico {
    param([hashtable]$Leitura)

    $texto = { param($valor) switch ($valor) { 'YES' { 'sim' } 'NO' { 'não' } default { 'não foi possível ler' } } }
    $mdmUrl = if ($Leitura.Entra.MdmUrl) { $Leitura.Entra.MdmUrl } else { 'não informado' }
    $politica = if ($Leitura.Politica.Ativa) { "aplicada, credencial: $($Leitura.Politica.Credencial)" } else { 'não aplicada' }
    # Com a elevação por outra conta, o PRT lido aqui não seria o do usuário
    $prt = if ($PrtUsuario) { "$(& $texto $PrtUsuario) (lido ao abrir, antes da elevação)" }
    else { "$(& $texto $Leitura.Entra.Prt) (conta $env:USERNAME)" }

    Write-Mensagem "  No domínio:           $(& $texto $Leitura.Entra.Dominio)"
    Write-Mensagem "  Registro no Entra ID: $(& $texto $Leitura.Entra.Entra)"
    Write-Mensagem "  PRT do usuário:       $prt"
    Write-Mensagem "  Endereço do MDM:      $mdmUrl"
    Write-Mensagem "  GPO de inscrição:     $politica"
    Write-Mensagem "  Agendador:            $(Get-TextoTarefa $Leitura.Tarefa)"
}

# ----- Ações de apoio (-TomeAcao) -----

<#
.SYNOPSIS
    Executa o gpupdate das políticas de computador e aguarda o término, até
    $TempoLimiteGpupdateSegundos.
#>
function Invoke-Gpupdate {
    $info = [Diagnostics.ProcessStartInfo]::new((Join-Path $env:windir 'System32\gpupdate.exe'), '/target:computer /force')
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardInput = $true
    try {
        $processo = [Diagnostics.Process]::Start($info)
        # Se alguma política pedir reinicialização, a resposta é não
        $processo.StandardInput.WriteLine('N')
        $processo.StandardInput.Close()
        if ($processo.WaitForExit($TempoLimiteGpupdateSegundos * 1000)) {
            Write-Evento "O gpupdate terminou com o código $($processo.ExitCode)."
        }
        else { Write-Evento 'O gpupdate ainda não terminou; o acompanhamento continua.' Yellow }
    }
    catch { Write-Evento "Falha ao executar o gpupdate: $($_.Exception.Message)" Yellow }
}

<#
.SYNOPSIS
    Executa, se for o caso, uma ação de apoio.
.DESCRIPTION
    Só age com a máquina no domínio e registrada no Entra ID; antes disso, a
    tentativa falharia. Não inicia a tarefa se o próprio Windows for executá-la
    em até $MinutosEntreInicios minutos.
.PARAMETER Minutos
    Minutos desde o início do acompanhamento.
#>
function Invoke-AcaoApoio {
    param([hashtable]$Leitura, [hashtable]$Acompanhamento, [double]$Minutos)

    if ($Leitura.Entra.Dominio -ne 'YES' -or $Leitura.Entra.Entra -ne 'YES') { return }
    if ($Acompanhamento.Sucesso) { return }
    $tarefa = $Leitura.Tarefa

    if (-not $tarefa) {
        if ($Acompanhamento.Gpupdates -ge $MaximoGpupdates) { return }
        if ($null -ne $Acompanhamento.UltimoGpupdate -and
            $Minutos - $Acompanhamento.UltimoGpupdate -lt $MinutosEntreGpupdates) { return }
        $Acompanhamento.Gpupdates++
        $Acompanhamento.UltimoGpupdate = $Minutos
        Write-Evento "Ação: gpupdate ($($Acompanhamento.Gpupdates) de $MaximoGpupdates)..." Cyan
        Invoke-Gpupdate
        return
    }

    if ($tarefa.Estado -ne 'Ready') { return }
    if ($tarefa.Proxima -and $tarefa.Proxima -le (Get-Date).AddMinutes($MinutosEntreInicios)) { return }
    if ($Acompanhamento.Inicios -ge $MaximoIniciosTarefa) { return }
    if ($null -ne $Acompanhamento.UltimoInicio -and
        $Minutos - $Acompanhamento.UltimoInicio -lt $MinutosEntreInicios) { return }
    $Acompanhamento.Inicios++
    $Acompanhamento.UltimoInicio = $Minutos
    Write-Evento "Ação: iniciar a tarefa de inscrição ($($Acompanhamento.Inicios) de $MaximoIniciosTarefa)..." Cyan
    try { Start-ScheduledTask -TaskPath $tarefa.Pasta -TaskName $tarefa.Nome -ErrorAction Stop }
    catch { Write-Evento "Falha ao iniciar a tarefa: $($_.Exception.Message)" Yellow }
}

# ----- Acompanhamento -----

<#
.SYNOPSIS
    Consulta a máquina até o resultado definitivo ou o tempo limite.
.PARAMETER Intervalo
    Minutos entre as consultas.
.PARAMETER Limite
    Tempo máximo, em minutos.
.OUTPUTS
    Código de saída do script: 0, 1 ou 3.
#>
function Invoke-Acompanhamento {
    param([int]$Intervalo, [int]$Limite)

    $cronometro = [Diagnostics.Stopwatch]::StartNew()
    $acompanhamento = New-Acompanhamento
    $anterior = ''
    $erroAnterior = ''
    $leitura = $null

    $modo = if ($TomeAcao) { 'com ações de apoio' } else { 'só observação' }
    Write-Mensagem "Inscrição no MDM - $env:COMPUTERNAME - $(Get-Date -Format 'dd/MM/yyyy HH:mm')" White
    Write-Mensagem "Consulta a cada $Intervalo min, por até $Limite min, $modo."
    if ($script:ArquivoLog) { Write-Mensagem "Log: $script:ArquivoLog" }
    Write-Mensagem

    # As falhas anteriores à abertura são só informadas: a causa pode já ter sido
    # corrigida, então não contam para a falha definitiva
    try {
        $passado = Get-EventosInscricao -Maximo 1
        if ($passado) {
            Write-Mensagem ('Último evento antes de abrir: {0}, em {1:dd/MM/yyyy HH:mm}. {2}' -f $passado.Id, $passado.Hora, $passado.Texto)
            Write-Mensagem
        }
    }
    catch { }

    while ($true) {
        $nova = $null
        try {
            $nova = Get-Leitura -Depois $acompanhamento.UltimoRegistro
            $erroAnterior = ''
        }
        catch {
            # Uma consulta que falha não encerra o acompanhamento
            if ($_.Exception.Message -ne $erroAnterior) {
                $erroAnterior = $_.Exception.Message
                Write-Evento "Falha na consulta: $erroAnterior" Yellow
            }
        }

        if ($nova) {
            if (-not $leitura) {
                Show-Diagnostico $nova
                Write-Mensagem
            }
            $leitura = $nova
            Update-Eventos $acompanhamento $leitura.Eventos
            $estado = Get-EstadoInscricao $leitura $acompanhamento

            $outro = $leitura.Inscricao.OutroMdm
            if ($outro -and $outro -ne $acompanhamento.OutroMdm) {
                $acompanhamento.OutroMdm = $outro
                Write-Evento "Atenção: há inscrição em outro MDM ($outro)." Yellow
            }

            if ($estado.Final -eq 'Sucesso') {
                $usuario = if ($leitura.Inscricao.Usuario) { " Usuário: $($leitura.Inscricao.Usuario)." }
                Write-Evento "INSCRITO no Intune.$usuario" Green
                return 0
            }
            if ($estado.Final -eq 'Falha') {
                Write-Evento "FALHA DEFINITIVA: erro $($acompanhamento.Codigo) em $($acompanhamento.Seguidas) tentativas seguidas." Red
                Write-Mensagem "  O que fazer: $((Get-ErroMdm $acompanhamento.Codigo).Texto)"
                Show-Diagnostico $leitura
                return 1
            }

            $linha = "$($estado.Nome) - $(Get-TextoTarefa $leitura.Tarefa)"
            if ($linha -ne $anterior) {
                $anterior = $linha
                Write-Evento $linha White
            }
            try { $Host.UI.RawUI.WindowTitle = '{0} - consulta das {1:HH:mm:ss}' -f $estado.Nome, (Get-Date) } catch { }
        }

        $restante = $Limite * 60 - $cronometro.Elapsed.TotalSeconds
        if ($restante -le 0) {
            Write-Evento "TEMPO ESGOTADO: sem inscrição após $Limite min. Falhas vistas: $($acompanhamento.Falhas)." Red
            if ($acompanhamento.Codigo) { Write-Mensagem "  Último erro: $($acompanhamento.Codigo). $((Get-ErroMdm $acompanhamento.Codigo).Texto)" }
            if ($leitura) { Show-Diagnostico $leitura }
            Write-Mensagem '  O Windows pode continuar tentando sozinho, enquanto a tarefa existir.'
            return 3
        }

        if ($TomeAcao -and $nova) { Invoke-AcaoApoio $leitura $acompanhamento $cronometro.Elapsed.TotalMinutes }

        # A última espera é encurtada, para haver uma consulta no fim do prazo
        $restante = [Math]::Max(1, $Limite * 60 - $cronometro.Elapsed.TotalSeconds)
        Start-Sleep -Seconds ([Math]::Ceiling([Math]::Min($Intervalo * 60, $restante)))
    }
}

# ----- Elevação -----

<#
.SYNOPSIS
    Informa se o script está rodando como administrador.
#>
function Test-Administrador {
    $identidade = [Security.Principal.WindowsIdentity]::GetCurrent()
    return ([Security.Principal.WindowsPrincipal]$identidade).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

<#
.SYNOPSIS
    Reabre o script no Windows PowerShell 5.1 e aguarda o término.
.PARAMETER Elevar
    Pede a elevação, em outra janela. Sem ele, usa o mesmo console.
.OUTPUTS
    Código de saída da nova execução, ou 4 se a elevação não for concedida.
#>
function Restart-Script {
    param([switch]$Elevar)

    $powershell = Join-Path $env:windir 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $argumentos = '-NoProfile -ExecutionPolicy Bypass -File "{0}" -IntervaloMinutos {1} -LimiteMinutos {2}' -f $PSCommandPath, $IntervaloMinutos, $LimiteMinutos
    if ($TomeAcao) { $argumentos += ' -TomeAcao' }

    if ($Elevar) {
        # O PRT é da conta que o consulta: lido agora, é o do usuário conectado,
        # mesmo que a elevação seja feita com a conta de um técnico
        $prt = (Get-RegistroEntra).Prt
        $argumentos += ' -Elevado'
        if ($prt) { $argumentos += " -PrtUsuario $prt" }
        Write-Mensagem 'São necessários direitos de administrador. O acompanhamento continua em outra janela.'
        try {
            $processo = Start-Process -FilePath $powershell -ArgumentList $argumentos -Verb RunAs -PassThru -Wait -ErrorAction Stop
            return $processo.ExitCode
        }
        catch {
            Write-Mensagem "Elevação não concedida: $($_.Exception.Message)" Red
            return 4
        }
    }

    $inicio = [Diagnostics.ProcessStartInfo]::new($powershell, $argumentos)
    $inicio.UseShellExecute = $false
    # Herdada, a lista de módulos do PowerShell 7 atrapalharia o 5.1
    [void]$inicio.Environment.Remove('PSModulePath')
    $processo = [Diagnostics.Process]::Start($inicio)
    $processo.WaitForExit()
    return $processo.ExitCode
}

# ----- Programa principal -----

if ($args.Count -gt 0) {
    Write-Mensagem "Parâmetro desconhecido: $($args -join ' ')" Red
    Write-Mensagem
    Show-Ajuda
    exit 2
}

if ($Ajuda) {
    Show-Ajuda
    exit 0
}

foreach ($regra in @(
        @{ Nome = '-IntervaloMinutos'; Valor = $IntervaloMinutos; Maximo = 60 },
        @{ Nome = '-LimiteMinutos'; Valor = $LimiteMinutos; Maximo = 1440 })) {
    if ($regra.Valor -notmatch '^[0-9]{1,4}$' -or [int]$regra.Valor -lt 1 -or [int]$regra.Valor -gt $regra.Maximo) {
        Write-Mensagem "Valor inválido em $($regra.Nome): use um número de 1 a $($regra.Maximo)." Red
        Write-Mensagem
        Show-Ajuda
        exit 2
    }
}

if (-not (Test-Administrador)) {
    # Com -Elevado e ainda sem direitos, pedir de novo entraria em ciclo
    if ($Elevado) {
        Write-Mensagem 'A elevação não concedeu direitos de administrador.' Red
        exit 4
    }
    exit (Restart-Script -Elevar)
}
if ($PSVersionTable.PSEdition -eq 'Core') { exit (Restart-Script) }

Start-Log
$codigo = 5
try { $codigo = Invoke-Acompanhamento -Intervalo ([int]$IntervaloMinutos) -Limite ([int]$LimiteMinutos) }
catch { Write-Evento "Erro inesperado: $($_.Exception.Message)" Red }

# A janela aberta pela elevação fecharia sem dar tempo de ler o resultado
if ($Elevado) {
    Write-Mensagem
    try { [void](Read-Host 'Pressione Enter para fechar') } catch { }
}
exit $codigo
