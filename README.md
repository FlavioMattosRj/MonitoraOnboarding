# Monitor de Onboarding

Script em PowerShell 5 para monitorar o onboarding de máquinas em Microsoft.

> **Status:** projeto inicial, ainda sem código. O desenvolvimento será feito em pequenos passos.

## Funcionamento previsto

- **Máquina local (padrão):** monitora o equipamento em que o script é executado, identificado pelo hostname.
- **Lista de máquinas:** um botão **+** permite incluir outras máquinas. Nesse modo, a interface é totalmente diferente da usada para uma única máquina.
- **Modo de demonstração:** o parâmetro `-Demo` substitui a consulta do status de onboarding por um mock.

O mecanismo real de consulta do status de onboarding será desenvolvido posteriormente.

## Requisitos

- Windows PowerShell 5
