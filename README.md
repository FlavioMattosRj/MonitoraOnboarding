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
| `-Demo` | Abre a janela do monitor com um onboarding simulado do computador atual. Outras máquinas podem ser incluídas pelo botão **+**. Não consulta nem altera a máquina. |
| `-Maquinas PC-01,PC-02` | Com `-Demo`, já começa também com estas máquinas. O computador atual é sempre o primeiro. |

Maiúsculas e minúsculas são equivalentes. Se `-Demo` e `-Sync` forem usados juntos, só a simulação é executada.

### Janela do monitor

Cada linha mostra o hostname e um retângulo cuja cor vai do vermelho (primeiro estado) ao verde (último). Passe o mouse sobre o retângulo para ver o estado.

- **OK:** a máquina chegou ao último estado e deixou de ser monitorada.
- **Cinza:** falha ou estado desconhecido.
- **+**: pede o nome de uma máquina (até 15 caracteres) e a inclui.
- **− (vermelho):** remove a máquina da linha. O computador atual não pode ser removido.
- **Limpar concluídos:** remove todas as máquinas concluídas, exceto o computador atual. Só aparece quando há outras máquinas na lista.

A altura da janela acompanha a quantidade de máquinas, até 80% da altura útil da tela. Acima disso, aparece uma barra de rolagem à esquerda. A janela não pode ser redimensionada com o mouse.

Se houver console, cada mudança de estado também é escrita nele, com o hostname e a hora. Fechar a janela encerra o programa.

O `-Sync` só funciona em máquinas inscritas em um MDM, como o Intune. O caminho de sucesso ainda não foi testado em uma máquina inscrita.

### Códigos de saída

| Código | Significado |
|---|---|
| 0 | Sucesso |
| 1 | Falha na sincronização ou ao abrir a janela |
| 2 | Parâmetro desconhecido ou combinação inválida |
| 3 | Nenhuma inscrição em MDM foi encontrada |
| 4 | Versão do PowerShell não suportada |

## Estados do onboarding

Cada máquina simulada tem uma thread própria, que percorre estes estados em ordem, mudando a cada 5 a 10 segundos:

1. Ingressado no Active Directory
2. Políticas de grupo (GPO) aplicadas
3. Sincronizado com o Entra ID (registro pendente)
4. Ingresso híbrido no Entra ID concluído
5. Usuário autenticado no Entra ID
6. Inscrito no Intune
7. Sincronização com o Intune em andamento
8. Sincronizado com o Intune

## Organização do código

- **Fonte de estados:** informa os estados, em ordem, e o estado atual de cada máquina. Hoje existe só o simulador (`New-FonteDemo`).
- **Monitoramento:** mantém a lista de máquinas e consulta a fonte a cada 2 segundos.
- **Interface:** usa só o monitoramento e não conhece a fonte.

Para o status real, basta criar outra fonte no mesmo formato, descrito nos comentários do script.

## Próximas etapas

- **Status real:** consultar o onboarding da máquina local, identificada pelo hostname. Será o comportamento padrão.

## Requisitos

- Windows PowerShell 5.1 (`powershell.exe`). O PowerShell 7 (`pwsh`) não é suportado pelo `-Sync`.
