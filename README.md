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
| *(nenhuma)* | Abre a janela do monitor com o onboarding real (fonte de produção, ainda não implementada: todas as máquinas ficam em "Não implementado"). |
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

Aceita as mesmas opções `-Demo`, `-Sync` e `-Ajuda` do monitor. Qualquer outra opção é recusada com o código de saída 2. Como no monitor, sem `-Demo` o agente usa a fonte de produção, ou seja, o onboarding real (ainda não implementado; ver [Organização do código](#organização-do-código)).

### Janela do agente

- **Título:** o hostname da máquina.
- **Conteúdo:** o nome do estado atual em letras grandes, sobre a cor do estado, ocupando toda a janela. A cor vai do vermelho (primeiro estado) ao verde (último), e o último estado aparece em negrito.

Se houver console, cada mudança de estado também é escrita nele, com o hostname e a hora.

### Comportamento até o fim do provisionamento

- **Volta após reinicializar:** ao abrir, o agente se registra para abrir sozinho no logon do usuário atual (chave `Run` em `HKCU`, sem exigir administrador), com a mesma fonte: aberto com `-Demo`, volta com `-Demo`. Após um reboot, ele recomeça do primeiro estado ou, se já estava nos estados por tempo, retoma no estado correspondente à hora atual.
- **Encerramento:** fechar a janela no último estado remove esse registro. Fechada antes disso, ela volta no próximo logon. Os horários salvos ficam em `%LOCALAPPDATA%\AgenteProvisionamento\horarios.txt` (com `-Demo`, em `horarios-demo.txt`, para não se misturarem ao onboarding real).
- **Sem bloqueio de tela:** a cada 60 segundos, enquanto a janela estiver aberta, o agente move o mouse 1 pixel para a esquerda e o devolve à posição original. O movimento conta como atividade para o Windows e adia o bloqueio por inatividade.
- **Ação no Entra ID:** quando a interface percebe o estado definido em `$EstadoAcaoEntraID` (hoje, "Entra ID OK"), ela executa a ação (`Update-Acoes`, que chama `Invoke-AcaoEntraID`). A fonte de estados e o monitoramento só informam o estado; trocar o simulador pela fonte real não muda o disparo. Ela executa o `gpupdate /force` e, quando ele termina, tenta a sincronização com Trabalho ou Escola. O andamento aparece só no console, se houver: o início de cada ação, a saída do `gpupdate` e o resultado da tentativa de sincronização. Se a sincronização der certo, a mensagem sugere revisar as configurações em **Configurações > Contas > Acessar trabalho ou escola**. As duas ações são síncronas e rodam em sequência, dentro do estado "Entra ID OK": até terminarem, a janela não consulta o estado, que continua o mesmo. A janela continua respondendo durante as ações. Se ele perguntar se pode fazer logoff ou reiniciar, a resposta é não.

O registro de início automático aponta para o local atual do script. Se o arquivo for movido com o registro ativo, abra o agente pelo novo local para atualizar o caminho.

## Estados do onboarding

Os estados vêm de duas configurações no início de cada script: os da fonte em uso, em `$FontesOnboarding`, e os de `$EstadosPorTempo`, alcançados pela passagem do tempo depois do último estado da fonte. Na fonte de demonstração, são estes:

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

Os horários ficam em `horarios.txt` (com `-Demo`, em `horarios-demo.txt`), na pasta de cada script em `%LOCALAPPDATA%` (`MonitorProvisionamento` ou `AgenteProvisionamento`), em UTC. O registro de uma máquina é apagado quando ela é removida do monitor ou quando a janela é fechada com ela no último estado.

## Organização do código

- **Fonte de informações do onboarding:** informa os estados, em ordem, e o estado atual de cada máquina. As fontes ficam configuradas no início de cada script, em `$FontesOnboarding`: para cada uma, os nomes dos estados e as funções de início, consulta e encerramento. O programa principal só escolhe uma fonte pelo nome e a entrega ao monitoramento.
  - **Demo:** o simulador. Só é usado como demonstração.
  - **Producao:** o onboarding real, ainda não implementado. Informa dois estados provisórios, "Não implementado" e "Ainda não implementado", e fica sempre no primeiro. As funções dela (`Get-EstadosFonteProducao`, `Start-FonteProducao`, `Get-EstadoFonteProducao` e `Stop-FonteProducao`) trazem comentários que orientam a implementação.

  `-Demo` força a demonstração. Sem ele, vale a fonte de `$FontePadrao`, `'Producao'` nos dois scripts.
- **Monitoramento:** mantém a lista de máquinas e consulta a fonte a cada 2 segundos.
- **Interface:** usa só o monitoramento e não conhece a fonte.

Para o status real, basta implementar as funções da fonte de produção. O agente segue a mesma divisão, com o monitoramento limitado à máquina atual.

## Próximas etapas

- **Status real:** implementar as funções da fonte de produção, que já é a padrão nos dois scripts.

## Requisitos

- Windows PowerShell 5.1 (`powershell.exe`), presente em todo Windows 10 e 11. O PowerShell 7 (`pwsh`) não é necessário. No monitor, o `-Sync` não funciona no PowerShell 7. O agente funciona com ou sem o 7 instalado: aberto nele, por exemplo pela extensão PowerShell do VS Code, ele se reabre sozinho no Windows PowerShell 5.1, no mesmo console e com as mesmas opções.
