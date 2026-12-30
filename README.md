# Monitor de Onboarding

Scripts em PowerShell 5 para acompanhar o onboarding de máquinas em Microsoft 365, do ingresso no Active Directory à sincronização com o Intune.

| Script | Para quê |
|---|---|
| `monitorProvisionamento.ps1` | Acompanhar várias máquinas a partir de um computador da equipe. |
| `AgenteProvisionamento.ps1` | Rodar na própria máquina sendo provisionada e mostrar só o estado dela. Veja [Agente de provisionamento](#agente-de-provisionamento). |
| `MonitorInscricaoMDM.ps1` | Acompanhar, na própria máquina, a inscrição no MDM (Intune) comandada por GPO. Independente dos outros. Veja [Monitor de inscrição no MDM](#monitor-de-inscrição-no-mdm). |

> **Status:** em desenvolvimento, em pequenos passos. A simulação (`-Demo`) e, no agente, as ações de sincronização (`-Sync` e `-TomeAcao`) já existem; a consulta do status real ainda não. Uma função mock ocupa o lugar dela nos dois scripts.

## Uso do monitor

```powershell
.\monitorProvisionamento.ps1 [opções]
```

| Opção | O que faz |
|---|---|
| *(nenhuma)* | Abre a janela do monitor com a fonte de produção. Por enquanto, ela usa uma função mock: o estado depende só da hora atual e é o mesmo para todas as máquinas. |
| `-Ajuda` | Mostra as opções. Também aceita `-Help`. |
| `-Demo` | Abre a janela do monitor com um onboarding simulado do computador atual. Outras máquinas podem ser incluídas pelo botão **+**. Não consulta nenhuma máquina. |
| `-Silencio` | Não fala os [avisos de voz](#avisos-de-voz). |
| `-Maquinas PC-01,PC-02` | Já começa também com estas máquinas. O computador atual é sempre o primeiro. |

Maiúsculas e minúsculas são equivalentes. Qualquer outra opção é recusada com o código de saída 2.

O monitor é um observador passivo: só acompanha os estados e não executa nenhuma ação nas máquinas, nem no computador em que roda. As [ações de apoio à sincronização](#ações-de-apoio-à-sincronização) são do agente.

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

### Avisos de voz

Nos dois scripts, com qualquer fonte, um aviso é falado na primeira vez que cada máquina aparece em um destes estados:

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

O monitor só usa os códigos 0, 1 e 2; os outros são do agente.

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

| Opção | O que faz |
|---|---|
| *(nenhuma)* | Abre a janela com o estado desta máquina, pela fonte de produção. |
| `-Ajuda` | Mostra as opções. Também aceita `-Help`. |
| `-Demo` | Abre a janela com um onboarding simulado desta máquina, inclusive a [inscrição no MDM](#inscrição-no-mdm). |
| `-TomeAcao` | Corrige a [inscrição no MDM](#inscrição-no-mdm) e pede a [sincronização](#ações-de-apoio-à-sincronização), se for o caso. |
| `-Silencio` | Não fala os [avisos de voz](#avisos-de-voz). |
| `-Sync` | Pede a sincronização com Empresa/Escola (MDM) e aguarda o término, sem abrir a janela. |

Qualquer outra opção é recusada com o código de saída 2. Se `-Demo` e `-Sync` forem usados juntos, só a simulação é executada. `-TomeAcao` não pode ser usado com `-Sync`.

O `-Sync` só funciona em máquinas inscritas em um MDM, como o Intune. O caminho de sucesso ainda não foi testado em uma máquina inscrita.

Sem `-Demo`, o agente usa a fonte de produção, por enquanto com a mesma função mock do monitor (ver [Organização do código](#organização-do-código)).

### Janela do agente

- **Título:** o hostname da máquina.
- **Conteúdo:** o nome do estado atual em letras grandes, sobre a cor do estado, ocupando toda a janela. A cor vai do vermelho (segundo estado) ao verde (último), com "Erro temporário na API" em cinza, e o último estado aparece em negrito.
- **Notificações:** um campo com letras pequenas, abaixo do estado, com o andamento da [inscrição no MDM](#inscrição-no-mdm). Aparece em "Entra ID OK" e desaparece em um dos dois últimos estados.

Se houver console, cada mudança de estado também é escrita nele, com o hostname e a hora.

### Comportamento até o fim do provisionamento

- **Volta após reinicializar:** ao abrir, o agente se registra para abrir sozinho no logon do usuário atual (chave `Run` em `HKCU`, sem exigir administrador), com as mesmas opções `-Demo`, `-TomeAcao` e `-Silencio`. Após um reboot, ele consulta a fonte de novo; com `-TomeAcao`, a ação do estado encontrado é executada de novo.
- **Encerramento:** fechar a janela no último estado remove esse registro. Fechada antes disso, ela volta no próximo logon.
- **Sem bloqueio de tela:** a cada 60 segundos, enquanto a janela estiver aberta, o agente move o mouse 1 pixel para a esquerda e o devolve à posição original. O movimento conta como atividade para o Windows e adia o bloqueio por inatividade.

O registro de início automático aponta para o local atual do script. Se o arquivo for movido com o registro ativo, abra o agente pelo novo local para atualizar o caminho.

### Inscrição no MDM

Ao chegar a "Entra ID OK", o agente começa a acompanhar a inscrição automática (enrollment) desta máquina no Intune. A cada 30 segundos, em segundo plano, consulta a situação e lista as mudanças no campo de notificações e no console, se houver.

- **Fim:** só "ATRIBUA ao usuario p/ ENTREGA" e "Equipamento OK" encerram o acompanhamento e escondem o campo. Esses estados só ocorrem se a inscrição foi bem sucedida, mesmo que o agente não a tenha detectado.
- **Outros estados:** não interrompem nada, inclusive "Erro temporário na API". O campo continua visível.
- **Inscrição detectada antes:** o campo mostra "Máquina inscrita no Intune" e fica visível até um desses dois estados.

Sem `-TomeAcao`, o agente só lista. Com ele, tenta também corrigir a inscrição:

| Situação | Correção | Repetição |
|---|---|---|
| A tarefa de inscrição, criada pela GPO, não existe | `gpupdate /force` | A cada 15 min, até 3 vezes |
| A tarefa não está em execução nem prevista para os próximos 5 minutos | Inicia a tarefa | A cada 5 min, até 3 vezes |
| A última tentativa foi interrompida, inclusive por desligamento | Inicia a tarefa | A cada 5 min, até 3 vezes |
| A tarefa está desabilitada | Habilita e inicia a tarefa | A cada 5 min, até 3 vezes |
| Em erro há 15 minutos ou mais | `gpupdate /force` e reinício da tarefa | A cada 15 min, até 3 vezes |

- **Sem correção automática:** máquina fora do domínio ou ainda não registrada no Entra ID, inscrição em outro MDM e erros que repetir não resolve, como falta de licença ou limite de dispositivos. Nesses casos, o campo orienta o que verificar.
- **Administrador:** no logon, o agente abre sem esses direitos. Assim, ele acompanha a inscrição e executa o `gpupdate`, mas pode não ver nem iniciar a tarefa de inscrição. Para ter todas as correções, abra-o como administrador.
- **Com `-Demo`:** a inscrição é simulada em cerca de 30 segundos, com duas falhas, uma tentativa interrompida e um erro de rede prolongado, até o sucesso. O campo mostra a correção escolhida em cada caso, com ou sem `-TomeAcao`. As decisões são tomadas pela mesma lógica da inscrição real, mas nada é lido nem executado na máquina. O estado permanece em "Entra ID OK" até um minuto depois do fim da simulação (`$EsperaAposInscricaoDemoSegundos`).
- **`gpupdate`:** só é executado como parte dessas correções, e não sempre que a máquina chega a "Entra ID OK". Se ele perguntar se pode fazer logoff ou reiniciar, a resposta é não.
- **Configuração:** estado inicial, intervalos e limites ficam no início do script, em "Inscrição no MDM: configuração".

> **Atenção:** testado só com cenários simulados. Falta validar em uma máquina real em inscrição.

### Ações de apoio à sincronização

Só existem no agente e só são executadas com `-TomeAcao`. A sincronização com o Intune é pedida quando a máquina aparece pela primeira vez em um dos dois últimos estados ("ATRIBUA ao usuario p/ ENTREGA" ou "Equipamento OK"), o que ocorrer primeiro.

- Roda em segundo plano, no máximo uma vez por execução do programa.
- O início e o fim aparecem no console, se houver, e em notificações do Windows, com o nome "Agente de Onboarding". As notificações são do próprio agente, não do Intune, e podem ser ocultadas pelo modo Não Incomodar ou por política. Para emiti-las, o agente se registra em `HKCU\Software\Classes\AppUserModelId\AgenteProvisionamento`.
- Fechar a janela encerra o acompanhamento, mas não cancela o que já foi pedido ao Windows.

> **Atenção:** com o mock, só os estados são simulados: as ações de `-TomeAcao` são reais, inclusive as de inscrição. Com `-Demo`, a inscrição e as correções também são simuladas, mas o pedido de sincronização de `-TomeAcao` é real.

## Monitor de inscrição no MDM

Roda no console da máquina que está sendo inscrita, até o sucesso, a falha definitiva ou o tempo limite. Requer administrador: se preciso, pede a elevação e continua em outra janela.

```powershell
.\MonitorInscricaoMDM.ps1 [opções]
```

| Opção | O que faz |
|---|---|
| *(nenhuma)* | Só observa, com uma consulta por minuto, por até 120 minutos. |
| `-IntervaloMinutos N` | Minutos entre as consultas, de 1 a 60. |
| `-LimiteMinutos N` | Tempo máximo, de 1 a 1440 minutos. |
| `-TomeAcao` | Executa o `gpupdate` se faltar a tarefa de inscrição e a inicia se não houver execução nos próximos 5 minutos. No máximo três vezes cada. |
| `-Ajuda` | Mostra as opções. Também aceita `-Help`. |

- **Sucesso:** há uma inscrição ativa com o provedor do Intune (`MS DM Server`) em `HKLM\SOFTWARE\Microsoft\Enrollments`. O evento 75 sozinho não encerra o acompanhamento.
- **Falha definitiva:** o mesmo erro, dos que exigem correção, em três eventos 76 seguidos. Os erros conhecidos ficam em `$ErrosMdm`, no início do script. Erros transitórios ou desconhecidos não encerram.
- **Falhas anteriores à abertura:** a última é informada, mas não conta.
- **Log:** cada execução grava um arquivo em `%ProgramData%\MonitorInscricaoMDM`.

Códigos de saída, próprios deste script: 0, inscrita; 1, falha definitiva; 2, parâmetro inválido; 3, tempo esgotado; 4, elevação não concedida; 5, erro inesperado.

> **Atenção:** testado só com cenários simulados. Falta validar em uma máquina real em inscrição.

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

No último, a máquina é concluída e deixa de ser consultada. Na simulação, cada máquina tem uma thread própria, que percorre os estados em ordem, a partir do segundo, mudando a cada 15 a 30 segundos. No agente, "Entra ID OK" dura até um minuto depois do fim da simulação da [inscrição no MDM](#inscrição-no-mdm). O primeiro, "Erro temporário na API", não é simulado.

## Organização do código

- **Fonte de informações do onboarding:** informa os estados, em ordem, e o estado atual de cada máquina. As fontes ficam configuradas no início de cada script, em `$FontesOnboarding`: para cada uma, os nomes dos estados e as funções de início, consulta e encerramento. O programa principal só escolhe uma fonte pelo nome e a entrega ao monitoramento.
  - **Demo:** o simulador. Só é usado como demonstração.
  - **Producao:** o onboarding real, ainda não implementado. As funções dela são `Get-EstadosFonteProducao`, `Start-FonteProducao`, `Get-EstadoFonteProducao` e `Stop-FonteProducao`.
    - **Estado:** vem de `Get-NewStatus365-Adaptado`, por enquanto um mock, que escolhe o estado pela hora atual. Os estados estão em [Estados do onboarding](#estados-do-onboarding). A lista de `Get-EstadosFonteProducao` deve ser igual à do mock.
    - **Consulta ao AD:** `Get-ComputadorAD -Computer PC-01` procura a conta do computador no Active Directory da rede local e devolve `Presente` (`$true` ou `$false`) e `Flags`, o valor do atributo `flags`: -1 se não estiver preenchido, `$null` se o computador não estiver no AD. Gera uma exceção se a consulta falhar, por exemplo se o domínio não responder. Não requer o módulo ActiveDirectory, só um computador no domínio. Ainda não é usada pelos programas nem foi testada em um AD real.

  As seções das fontes são iguais nos dois scripts, exceto a espera da inscrição no MDM no simulador do agente: ao mudar uma, mude a outra.

  `-Demo` força a demonstração. Sem ele, vale a fonte de `$FontePadrao`, `'Producao'` nos dois scripts.
- **Monitoramento:** mantém a lista de máquinas, consulta a fonte e atualiza a janela a cada 10 segundos (`$IntervaloConsultaSegundos`).
- **Interface:** usa só o monitoramento e não conhece a fonte.

Para o status real, basta trocar o mock pela consulta real. O agente segue a mesma divisão, com o monitoramento limitado à máquina atual.

## Próximas etapas

- **Status real:** trocar o mock pela consulta real nos dois scripts.
- **Flag do AD:** testar `Get-ComputadorAD` em um computador no domínio e usá-la na consulta real.

## Requisitos

- Windows PowerShell 5.1 (`powershell.exe`), presente em todo Windows 10 e 11. O PowerShell 7 (`pwsh`) não é necessário. O agente funciona com ou sem o 7 instalado: aberto nele, por exemplo pela extensão PowerShell do VS Code, ele se reabre sozinho no Windows PowerShell 5.1, no mesmo console e com as mesmas opções.
