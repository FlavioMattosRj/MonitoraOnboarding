# Monitor de Onboarding

Scripts em PowerShell 5 para acompanhar o onboarding de máquinas em Microsoft 365, do ingresso no Active Directory à sincronização com o Intune.

| Script | Para quê |
|---|---|
| `monitorProvisionamento.ps1` | Acompanhar várias máquinas a partir de um computador da equipe. |
| `AgenteProvisionamento.ps1` | Rodar na própria máquina sendo provisionada e mostrar só o estado dela. Veja [Agente de provisionamento](#agente-de-provisionamento). |

> **Status:** em desenvolvimento, em pequenos passos. A simulação (`-Demo`) e o pedido de sincronização (`-Sync`) já existem; a consulta do status real ainda não. Uma função mock ocupa o lugar dela nos dois scripts.

## Uso do monitor

```powershell
.\monitorProvisionamento.ps1 [opções]
```

| Opção | O que faz |
|---|---|
| *(nenhuma)* | Abre a janela do monitor com a fonte de produção. Por enquanto, ela usa uma função mock: o estado depende só da hora atual e é o mesmo para todas as máquinas. |
| `-Ajuda` | Mostra as opções. Também aceita `-Help`. |
| `-Sync` | Pede a sincronização com Empresa/Escola (MDM) e aguarda o término. |
| `-Demo` | Abre a janela do monitor com um onboarding simulado do computador atual. Outras máquinas podem ser incluídas pelo botão **+**. Não consulta nem altera a máquina, a não ser com `-TomeAcao`. |
| `-TomeAcao` | Executa o `gpupdate` e a sincronização no computador atual, conforme o estado dele. Sem esta opção, o monitor só acompanha. Veja [Ações de apoio à sincronização](#ações-de-apoio-à-sincronização). |
| `-Silencio` | Não fala os [avisos de voz](#avisos-de-voz). |
| `-Maquinas PC-01,PC-02` | Já começa também com estas máquinas. O computador atual é sempre o primeiro. |

Maiúsculas e minúsculas são equivalentes. Se `-Demo` e `-Sync` forem usados juntos, só a simulação é executada. `-Maquinas` e `-TomeAcao` não podem ser usados com `-Sync`.

### Janela do monitor

Cada linha mostra o hostname e um retângulo com o nome do estado atual. A cor vai do vermelho (segundo estado) ao verde (último).

- **Negrito:** a máquina chegou ao último estado e deixou de ser monitorada.
- **Cinza:** falha, estado desconhecido ou "Erro temporário na API", que não faz parte da evolução de cores.
- **+**: pede o nome de uma máquina (até 15 caracteres) e a inclui.
- **− (vermelho):** remove a máquina da linha. O computador atual não pode ser removido.
- **Limpar concluídos** (à direita): remove todas as máquinas concluídas, exceto o computador atual. Só aparece quando há outras máquinas na lista.

A altura da janela acompanha a quantidade de máquinas, até 80% da altura útil da tela. Acima disso, aparece uma barra de rolagem à esquerda. A janela não pode ser redimensionada com o mouse.

A lista de máquinas é salva a cada alteração em `%LOCALAPPDATA%\MonitorProvisionamento\maquinas.txt` e restaurada quando o programa é aberto de novo, com todas as máquinas consultadas de novo na fonte, inclusive as já concluídas. O computador atual entra sempre, e uma vez só. Para recomeçar só com ele, apague esse arquivo.

Se houver console, cada mudança de estado também é escrita nele, com o hostname e a hora. Fechar a janela encerra o programa.

O `-Sync` só funciona em máquinas inscritas em um MDM, como o Intune. O caminho de sucesso ainda não foi testado em uma máquina inscrita.

### Ações de apoio à sincronização

Só são executadas com `-TomeAcao`, e só no computador atual: as outras máquinas da lista são apenas acompanhadas.

| Ação | Quando |
|---|---|
| `gpupdate /force` | O computador atual chega a "Entra ID OK". Se o `gpupdate` perguntar se pode fazer logoff ou reiniciar, a resposta é não. |
| Sincronização com o Intune | O computador atual aparece pela primeira vez em um dos dois últimos estados ("ATRIBUA ao usuario p/ ENTREGA" ou "Equipamento OK"), o que ocorrer primeiro. |

- Cada ação roda em segundo plano, no máximo uma vez por execução do programa. A janela continua respondendo e consultando os estados.
- As ações são independentes: a sincronização não espera o fim do `gpupdate`. Se "Entra ID OK" não for visto, porque o computador já estava adiante, só a sincronização é executada.
- O andamento aparece só no console, se houver. Fechar a janela encerra o acompanhamento, mas não cancela o que já foi pedido ao Windows.

> **Atenção:** com o mock ou com `-Demo`, só os estados são simulados. As ações de `-TomeAcao` são reais.

### Avisos de voz

Nos dois scripts, com qualquer fonte e sem depender de `-TomeAcao`, um aviso é falado na primeira vez que cada máquina aparece em um destes estados:

| Estado | Mensagem |
|---|---|
| ATRIBUA ao usuario p/ ENTREGA | "O computador final *(descrição)* está pronto para atribuição ao usuário e entrega" |
| Equipamento OK | "O computador final *(descrição)* está pronto" |

- **Sem voz:** com `-Silencio`, nada é falado, e o texto dos avisos também não aparece no console.
- **Descrição:** os três últimos caracteres do hostname, cada um pelo alfabeto fonético internacional, com as letras em inglês (Alfa, Bravo, Charlie...) e os números em português. `NB-0A7` vira "zero Alfa sete". Hífens e sublinhados não contam. No número 1 é dito "uno" e no 6, "meia".
- **Pausas:** 400 ms depois da palavra "final" (`$PausaAposFinalMs`) e 250 ms depois de cada letra ou número (`$PausaAposLetraMs`).
- **Uma vez por execução:** ao reabrir o programa, as máquinas que já estão nesses estados são avisadas de novo.
- **Voz:** a primeira em português do Brasil instalada no Windows. Sem ela, o programa avisa no console e continua sem falar. O texto de cada aviso também é escrito no console.
- **Várias máquinas:** as falas entram em fila. Fechar a janela interrompe as que faltam.

As mensagens e o alfabeto ficam em `$AvisosVoz` e `$AlfabetoFonetico`, no início de cada script.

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

Aceita as mesmas opções `-Demo`, `-TomeAcao`, `-Silencio`, `-Sync` e `-Ajuda` do monitor. Qualquer outra opção é recusada com o código de saída 2. Sem `-Demo`, o agente usa a fonte de produção, por enquanto com a mesma função mock do monitor (ver [Organização do código](#organização-do-código)).

> **Atenção:** com o mock ou com `-Demo`, só os estados são simulados. As ações de `-TomeAcao` são reais.

### Janela do agente

- **Título:** o hostname da máquina.
- **Conteúdo:** o nome do estado atual em letras grandes, sobre a cor do estado, ocupando toda a janela. A cor vai do vermelho (segundo estado) ao verde (último), com "Erro temporário na API" em cinza, e o último estado aparece em negrito.

Se houver console, cada mudança de estado também é escrita nele, com o hostname e a hora.

### Comportamento até o fim do provisionamento

- **Volta após reinicializar:** ao abrir, o agente se registra para abrir sozinho no logon do usuário atual (chave `Run` em `HKCU`, sem exigir administrador), com as mesmas opções `-Demo`, `-TomeAcao` e `-Silencio`. Após um reboot, ele consulta a fonte de novo; com `-TomeAcao`, a ação do estado encontrado é executada de novo.
- **Encerramento:** fechar a janela no último estado remove esse registro. Fechada antes disso, ela volta no próximo logon.
- **Sem bloqueio de tela:** a cada 60 segundos, enquanto a janela estiver aberta, o agente move o mouse 1 pixel para a esquerda e o devolve à posição original. O movimento conta como atividade para o Windows e adia o bloqueio por inatividade.
- **Ações de apoio à sincronização:** só com `-TomeAcao`, nas mesmas condições do monitor (ver [Ações de apoio à sincronização](#ações-de-apoio-à-sincronização)). Rodam em segundo plano: "Entra ID OK" não gera nenhuma espera, e os estados continuam sendo consultados. Sem `-TomeAcao`, o agente só acompanha.
- **Avisos das ações:** o início e o fim de cada ação aparecem no console, se houver, e em notificações do Windows, com o nome "Agente de Onboarding". As notificações são do próprio agente, não do Intune, e podem ser ocultadas pelo modo Não Incomodar ou por política. Para emiti-las, o agente se registra em `HKCU\Software\Classes\AppUserModelId\AgenteProvisionamento`.

O registro de início automático aponta para o local atual do script. Se o arquivo for movido com o registro ativo, abra o agente pelo novo local para atualizar o caminho.

## Estados do onboarding

Nos dois scripts, a demonstração e a produção usam os mesmos estados, os de `Get-EstadosFonteProducao`:

| # | Estado |
|---|---|
| 1 | Erro temporário na API |
| 2 | Fora do domínio |
| 3 | Falha no Rundeck Pos-Baixa: Falta flag |
| 4 | Aguardando registro no Entra |
| 5 | Entra ID OK |
| 6 | ATRIBUA ao usuario p/ ENTREGA |
| 7 | Equipamento OK |

No último, a máquina é concluída e deixa de ser consultada. Na simulação, cada máquina tem uma thread própria, que percorre os estados em ordem, a partir do segundo, mudando a cada 15 a 30 segundos. O primeiro, "Erro temporário na API", não é simulado.

## Organização do código

- **Fonte de informações do onboarding:** informa os estados, em ordem, e o estado atual de cada máquina. As fontes ficam configuradas no início de cada script, em `$FontesOnboarding`: para cada uma, os nomes dos estados e as funções de início, consulta e encerramento. O programa principal só escolhe uma fonte pelo nome e a entrega ao monitoramento.
  - **Demo:** o simulador. Só é usado como demonstração.
  - **Producao:** o onboarding real, ainda não implementado. As funções dela são `Get-EstadosFonteProducao`, `Start-FonteProducao`, `Get-EstadoFonteProducao` e `Stop-FonteProducao`.
    - **Estado:** vem de `Get-NewStatus365-Adaptado`, por enquanto um mock, que escolhe o estado pela hora atual. Os estados estão em [Estados do onboarding](#estados-do-onboarding). A lista de `Get-EstadosFonteProducao` deve ser igual à do mock.
    - **Consulta ao AD:** `Get-ComputadorAD -Computer PC-01` procura a conta do computador no Active Directory da rede local e devolve `Presente` (`$true` ou `$false`) e `Flags`, o valor do atributo `flags`: -1 se não estiver preenchido, `$null` se o computador não estiver no AD. Gera uma exceção se a consulta falhar, por exemplo se o domínio não responder. Não requer o módulo ActiveDirectory, só um computador no domínio. Ainda não é usada pelos programas nem foi testada em um AD real.

  As seções das fontes são iguais nos dois scripts: ao mudar uma, mude a outra.

  `-Demo` força a demonstração. Sem ele, vale a fonte de `$FontePadrao`, `'Producao'` nos dois scripts.
- **Monitoramento:** mantém a lista de máquinas, consulta a fonte e atualiza a janela a cada 10 segundos (`$IntervaloConsultaSegundos`).
- **Interface:** usa só o monitoramento e não conhece a fonte.

Para o status real, basta trocar o mock pela consulta real. O agente segue a mesma divisão, com o monitoramento limitado à máquina atual.

## Próximas etapas

- **Status real:** trocar o mock pela consulta real nos dois scripts.
- **Flag do AD:** testar `Get-ComputadorAD` em um computador no domínio e usá-la na consulta real.

## Requisitos

- Windows PowerShell 5.1 (`powershell.exe`), presente em todo Windows 10 e 11. O PowerShell 7 (`pwsh`) não é necessário. No monitor, o `-Sync` não funciona no PowerShell 7. O agente funciona com ou sem o 7 instalado: aberto nele, por exemplo pela extensão PowerShell do VS Code, ele se reabre sozinho no Windows PowerShell 5.1, no mesmo console e com as mesmas opções.
