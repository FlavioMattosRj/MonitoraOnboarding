<#
.SYNOPSIS
    Monitora o provisionamento (onboarding) da máquina em que é executado.
.DESCRIPTION
    Requer o Windows PowerShell 5.1. Sem parâmetros, mostra a ajuda.

    Códigos de saída:
      0  sucesso
      1  falha na sincronização ou na simulação
      2  parâmetro desconhecido
      3  nenhuma inscrição em MDM foi encontrada
      4  versão do PowerShell não suportada
.PARAMETER Sync
    Pede a sincronização com Empresa/Escola (MDM) e aguarda o término.
.PARAMETER Demo
    Simula o onboarding e mostra cada novo estado com a hora. Não consulta nem
    altera a máquina e tem precedência sobre -Sync.
.EXAMPLE
    .\monitorProvisionamento.ps1 -Sync
.EXAMPLE
    .\monitorProvisionamento.ps1 -Demo
#>

# Sem [CmdletBinding()] de propósito: assim um parâmetro desconhecido chega em
# $args e o script responde com a ajuda, em vez de um erro do PowerShell.
param(
    [switch]$Sync,
    [switch]$Demo
)

$TempoLimiteSyncSegundos = 120
$IntervaloConsultaSegundos = 2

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
    Write-Mensagem '  -Demo    Simula o onboarding, mostrando cada novo estado e a hora.'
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

# Simulador: devolve, em ordem, os estados do onboarding de um computador novo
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

    $runspace = [runspacefactory]::CreateRunspace()
    $runspace.Open()
    $runspace.SessionStateProxy.SetVariable('dados', $dados)

    $ps = [powershell]::Create()
    $ps.Runspace = $runspace
    [void]$ps.AddScript({
        foreach ($proximo in ($dados.Estados | Select-Object -Skip 1)) {
            Start-Sleep -Milliseconds (Get-Random -Minimum 5000 -Maximum 10001)
            $dados.Estado = $proximo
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

    $Simulador.Dados.Estado
}

# Interrompe o simulador, se ainda estiver rodando, e encerra a thread.
function Stop-Simulador {
    param($Simulador)

    $Simulador.PowerShell.Stop()
    $Simulador.PowerShell.Dispose()
    $Simulador.Runspace.Dispose()
}

# Acompanha o simulador até o último estado e devolve o código de saída.
function Invoke-Demo {
    $ultimo = (Get-EstadosOnboarding)[-1]
    $vistos = @()
    $simulador = Start-Simulador

    try {
        while ($true) {
            # Lido antes do estado: se já terminou, o estado lido é o definitivo
            $terminou = $simulador.Execucao.IsCompleted
            $estado = Get-EstadoOnboarding $simulador

            if ($estado -notin $vistos) {
                $vistos += $estado
                Write-Mensagem "$(Get-Date -Format 'HH:mm:ss')  $estado"
            }

            if ($estado -eq $ultimo) { return 0 }

            if ($terminou) {
                Write-Mensagem 'O simulador parou antes do último estado.'
                return 1
            }

            Start-Sleep -Seconds $IntervaloConsultaSegundos
        }
    }
    finally {
        # Executado também em caso de erro ou Ctrl+C
        Stop-Simulador $simulador
    }
}

# Programa principal
if ($args.Count -gt 0) {
    Write-Mensagem "Parâmetro desconhecido: $($args -join ' ')"
    Write-Mensagem
    Show-Ajuda
    exit 2
}

if ($Demo) {
    exit (Invoke-Demo)
}

if ($Sync) {
    exit (Invoke-Sincronizacao)
}

Show-Ajuda
exit 0
