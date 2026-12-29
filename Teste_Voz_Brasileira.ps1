#Requires -Version 5.1
<#
    Teste de síntese de voz nativa do Windows.
    Seleciona a primeira voz habilitada em português do Brasil (pt-BR).
    Não requer módulos adicionais nem privilégios administrativos.
#>

$ErrorActionPreference = 'Stop'
$voz = $null

try {
    Add-Type -AssemblyName System.Speech
    $voz = New-Object System.Speech.Synthesis.SpeechSynthesizer

    # Lista todas as vozes disponíveis para esta API.
    $disponiveis = @(
        $voz.GetInstalledVoices() |
            Where-Object { $_.Enabled }
    )

    Write-Host "Vozes disponíveis:" -ForegroundColor Cyan
    $disponiveis |
        ForEach-Object { $_.VoiceInfo } |
        Select-Object Name, Culture, Gender |
        Format-Table -AutoSize

    # Seleciona somente uma voz brasileira.
    $brasileira = $disponiveis |
        Where-Object { $_.VoiceInfo.Culture.Name -eq 'pt-BR' } |
        Select-Object -First 1

    if (-not $brasileira) {
        throw "Nenhuma voz brasileira (pt-BR) habilitada foi encontrada pela API System.Speech."
    }

    $voz.SelectVoice($brasileira.VoiceInfo.Name)
    $voz.Volume = 100
    $voz.Rate = 0

    Write-Host "Voz selecionada: $($voz.Voice.Name)" -ForegroundColor Green

    $mensagem = 'Olá! Este é um teste da síntese de voz do Windows. A funcionalidade de texto para fala está funcionando em português do Brasil.'

    Write-Host "Reproduzindo: $mensagem"
    $voz.Speak($mensagem)

    Write-Host 'Teste concluído.' -ForegroundColor Green
}
catch {
    Write-Host "Erro: $($_.Exception.Message)" -ForegroundColor Red
}
finally {
    if ($null -ne $voz) {
        $voz.Dispose()
    }
}
