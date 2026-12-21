# Monitor de Onboarding

Scripts em PowerShell 5 para acompanhar o onboarding de máquinas em Microsoft 365, do ingresso no Active Directory à sincronização com o Intune.

| Script | Para quê |
|---|---|
| `monitorProvisionamento.ps1` | Acompanhar várias máquinas a partir de um computador da equipe. |
| `AgenteProvisionamento.ps1` | Rodar na própria máquina sendo provisionada e mostrar só o estado dela. Veja [Agente de provisionamento](#agente-de-provisionamento). |

> **Status:** em desenvolvimento, em pequenos passos. A simulação (`-Demo`) e o pedido de sincronização (`-Sync`) já existem; a consulta do status real ainda não.

## Uso do monitor

```powershell
.\monitorProvisionamento.ps1 [opções]
```

| Opção | O que faz |
|---|---|
| *(nenhuma)* | Igual a `-Demo`. |
| `-Ajuda` | Mostra as opções. Também aceita `-Help`. |
| `-Sync` | Pede a sincronização com Empresa/Escola (MDM) e aguarda o término. |
| `-Demo` | Abre a janela do monitor com um onboarding simulado do computador atual. Outras máquinas podem ser incluídas pelo botão **+**. Não consulta nem altera a máquina. |
| `-Maquinas PC-01,PC-02` | Já começa também com estas máquinas. O computador atual é sempre o primeiro. |

Maiúsculas e minúsculas são equivalentes. Se `-Demo` e `-Sync` forem usados juntos, só a simulação é executada.

### Janela do monitor

Cada linha mostra o hostname e um retângulo com o nome do estado atual. A cor vai do vermelho (primeiro estado) ao verde (último).

- **Negrito:** a máquina chegou ao último estado e deixou de ser monitorada.
- **Cinza:** falha ou estado desconhecido.
- **+**: pede o nome de uma máquina (até 15 caracteres) e a inclui.
- **− (vermelho):** remove a máquina da linha. O computador atual não pode ser removido.
- **Limpar concluídos** (à direita): remove todas as máquinas concluídas, exceto o computador atual. Só aparece quando há outras máquinas na lista.

A altura da janela acompanha a quantidade de máquinas, até 80% da altura útil da tela. Acima disso, aparece uma barra de rolagem à esquerda. A janela não pode ser redimensionada com o mouse.

A lista de máquinas é salva a cada alteração em `%LOCALAPPDATA%\MonitorProvisionamento\maquinas.txt` e restaurada quando o programa é aberto de novo, com o monitoramento recomeçando do primeiro estado, exceto para as máquinas que já estavam nos estados por tempo (ver [Estados do onboarding](#estados-do-onboarding)). O computador atual entra sempre, e uma vez só. Para recomeçar só com ele, apague esse arquivo.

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

## Agente de provisionamento

Versão simplificada do monitor, para rodar na própria máquina sendo provisionada. Não inclui outras máquinas, não salva lista e não tem `-Maquinas`.

```powershell
.\AgenteProvisionamento.ps1 [opções]
```

Aceita as mesmas opções `-Demo` (padrão), `-Sync` e `-Ajuda` do monitor. Qualquer outra opção é recusada com o código de saída 2.

### Janela do agente

- **Título:** o hostname da máquina.
- **Conteúdo:** o nome do estado atual em letras grandes, sobre a cor do estado, ocupando toda a janela. A cor vai do vermelho (primeiro estado) ao verde (último), e o último estado aparece em negrito.

Se houver console, cada mudança de estado também é escrita nele, com o hostname e a hora.

### Comportamento até o fim do provisionamento

- **Volta após reinicializar:** ao abrir, o agente se registra para abrir sozinho no logon do usuário atual (chave `Run` em `HKCU`, sem exigir administrador). Após um reboot, ele recomeça do primeiro estado ou, se já estava nos estados por tempo, retoma no estado correspondente à hora atual.
- **Encerramento:** fechar a janela no último estado remove esse registro. Fechada antes disso, ela volta no próximo logon. Os horários salvos ficam em `%LOCALAPPDATA%\AgenteProvisionamento\horarios.txt`.
- **Sem bloqueio de tela:** a cada 60 segundos, enquanto a janela estiver aberta, o agente move o mouse 1 pixel para a esquerda e o devolve à posição original. O movimento conta como atividade para o Windows e adia o bloqueio por inatividade.
- **Ação no Entra ID:** quando a interface percebe o estado definido em `$EstadoAcaoEntraID` (hoje, "Entra ID OK"), ela dispara a ação (`Update-Acoes`, que chama `Start-AcaoEntraID`). A fonte de estados e o monitoramento só informam o estado; trocar o simulador pela fonte real não muda o disparo. Ela executa o `gpupdate /force` e, quando ele termina, tenta a sincronização com Trabalho ou Escola. O andamento aparece só no console, se houver: o início de cada ação, a saída do `gpupdate` e o resultado da tentativa de sincronização. Se a sincronização der certo, a mensagem sugere revisar as configurações em **Configurações > Contas > Acessar trabalho ou escola**. As duas ações rodam em sequência, em uma thread separada: enquanto isso, a janela continua consultando e mostrando o estado. Fechar o agente durante as ações interrompe a sequência; um `gpupdate` já iniciado termina sozinho. Se ele perguntar se pode fazer logoff ou reiniciar, a resposta é não.

O registro de início automático aponta para o local atual do script. Se o arquivo for movido com o registro ativo, abra o agente pelo novo local para atualizar o caminho.

## Estados do onboarding

Os estados ficam em duas constantes no início de cada script: `$EstadosDaFonte`, informados pela fonte, e `$EstadosPorTempo`, alcançados pela passagem do tempo depois do último estado da fonte.

| # | Estado | Origem |
|---|---|---|
| 1 | Active Directory OK | Fonte |
| 2 | Entra ID OK | Fonte |
| 3 | Intune OK | Fonte |
| 4 | Defender OK | Fonte |
| 5 | Aplicando Políticas | 15 segundos depois de "Defender OK" |
| 6 | Equipamento OK | 20 segundos depois de "Aplicando Políticas" |

Na simulação, cada máquina do monitor tem uma thread própria; no agente, há uma só, a da máquina atual. Ela percorre os estados da fonte em ordem, mudando a cada 15 a 30 segundos, e termina em "Defender OK".

### Estados por tempo

Ao chegar a "Defender OK", os horários dos dois estados seguintes são calculados e salvos, e a fonte deixa de ser consultada. Daí em diante, o estado depende só do relógio. Depois de um reboot, de uma hibernação ou de o programa ficar fechado, a máquina retoma direto no estado correspondente à hora atual, e a retomada é escrita no console.

Os horários ficam em `horarios.txt`, na pasta de cada script em `%LOCALAPPDATA%` (`MonitorProvisionamento` ou `AgenteProvisionamento`), em UTC. O registro de uma máquina é apagado quando ela é removida do monitor ou quando a janela é fechada com ela no último estado.

## Organização do código

- **Fonte de estados:** informa os estados, em ordem, e o estado atual de cada máquina. Hoje existe só o simulador (`New-FonteDemo`).
- **Monitoramento:** mantém a lista de máquinas e consulta a fonte a cada 2 segundos.
- **Interface:** usa só o monitoramento e não conhece a fonte.

Para o status real, basta criar outra fonte no mesmo formato, descrito nos comentários do script. O agente segue a mesma divisão, com o monitoramento limitado à máquina atual.

## Próximas etapas

- **Status real:** consultar o onboarding de verdade, no lugar da simulação, que hoje é o comportamento padrão.

## Requisitos

- Windows PowerShell 5.1 (`powershell.exe`), presente em todo Windows 10 e 11. O PowerShell 7 (`pwsh`) não é necessário. No monitor, o `-Sync` não funciona no PowerShell 7. O agente funciona com ou sem o 7 instalado: aberto nele, por exemplo pela extensão PowerShell do VS Code, ele se reabre sozinho no Windows PowerShell 5.1, no mesmo console e com as mesmas opções.
