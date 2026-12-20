# Monitor de Onboarding

Script em PowerShell 5 para monitorar o onboarding de máquinas em Microsoft 365, do ingresso no Active Directory à sincronização com o Intune.

> **Status:** em desenvolvimento, em pequenos passos. A simulação (`-Demo`) e o pedido de sincronização (`-Sync`) já existem; a consulta do status real ainda não.

## Uso

```powershell
.\monitorProvisionamento.ps1 [opções]
```

| Opção | O que faz |
|---|---|
| *(nenhuma)* | Mostra a ajuda. |
| `-Sync` | Pede a sincronização com Empresa/Escola (MDM) e aguarda o término. |
| `-Demo` | Simula o onboarding e mostra cada novo estado com a hora. Não consulta nem altera a máquina. |

Maiúsculas e minúsculas são equivalentes. Se `-Demo` e `-Sync` forem usados juntos, só a simulação é executada.

O `-Sync` só funciona em máquinas inscritas em um MDM, como o Intune. O caminho de sucesso ainda não foi testado em uma máquina inscrita.

### Códigos de saída

| Código | Significado |
|---|---|
| 0 | Sucesso |
| 1 | Falha na sincronização ou na simulação |
| 2 | Parâmetro desconhecido |
| 3 | Nenhuma inscrição em MDM foi encontrada |
| 4 | Versão do PowerShell não suportada |

## Estados do onboarding

O simulador percorre estes estados em ordem, mudando a cada 5 a 10 segundos:

1. Ingressado no Active Directory
2. Políticas de grupo (GPO) aplicadas
3. Sincronizado com o Entra ID (registro pendente)
4. Ingresso híbrido no Entra ID concluído
5. Usuário autenticado no Entra ID
6. Inscrito no Intune
7. Sincronização com o Intune em andamento
8. Sincronizado com o Intune

## Próximas etapas

- **Status real:** consultar o onboarding da máquina local, identificada pelo hostname. Será o comportamento padrão.
- **Lista de máquinas:** um botão **+** permitirá incluir outras máquinas, com uma interface totalmente diferente da usada para uma única máquina.

## Requisitos

- Windows PowerShell 5.1 (`powershell.exe`). O PowerShell 7 (`pwsh`) não é suportado pelo `-Sync`.
