# Disponibilidade para acesso remoto

Em **Configurações → Segurança**, a opção **Manter este computador disponível para acesso remoto** impede a suspensão enquanto o Velora está configurado para receber conexões, inclusive antes da primeira sessão. A opção fica ligada por padrão e é persistida pela configuração do servidor (`keep-awake-while-receiving`; `N` desliga).

A proteção é independente das opções de manter a tela acordada durante sessões. Desmarcar esta opção libera somente a proteção de disponibilidade; uma sessão ativa pode continuar mantendo o computador acordado pelo comportamento anterior. Parar o recebimento remoto também libera esta proteção. Mudanças são verificadas a cada dois segundos; chamadas nativas podem aumentar esse intervalo. Ao reativar a opção, a proteção é adquirida novamente.

## Integração nativa

- **Linux:** usa a dependência existente `keepawake` e tenta inibidores logind `idle` e `sleep` no modo `block`. O processo do host (`--server`) roda dentro do serviço do sistema, fora de uma sessão de login; nesse caso o polkit só concede `idle` (`inhibit-block-sleep` exige administrador para processos sem sessão). Quando `sleep` é recusado, a proteção usa só `idle`. Por isso o serviço root (`--service`) roda o mesmo worker: como root ele sempre recebe o inibidor `sleep`, lê as mesmas opções do servidor e segue a mesma política (opção, parada do serviço, modo só saída). O `rustdesk.service` também reinicia sozinho (`Restart=always`) e fica fora do alcance do OOM killer (`OOMScoreAdjust=-1000`). O KDE (PowerDevil 6.6) trata um bloqueio `idle` do logind como "não alterar a tela", o que também impede a suspensão automática; efeito colateral: enquanto a opção estiver ligada, o KDE também não apaga a tela por inatividade (exceto com a tela bloqueada).
- **Windows:** usa `SetThreadExecutionState(ES_CONTINUOUS | ES_SYSTEM_REQUIRED)`, verifica falha na aquisição e mantém aquisição e liberação no mesmo thread dedicado. Não altera o plano de energia.
- **macOS:** reutiliza o backend existente de `keepawake` para inatividade e suspensão.

Não usa comandos privilegiados, altera máscaras do systemd ou grava configurações globais de energia. Os pedidos são temporários e liberados junto com os handles ou o processo. O inibidor Linux de suspensão também pode impedir pedidos manuais que respeitem logind; operações forçadas, políticas administrativas e plataformas sem suporte podem ignorar pedidos de inibição. Falhas de aquisição são registradas com limitação de frequência e retentativa a cada 30 segundos; falha não é registrada como proteção ativa.

## Limites e validação

Esta opção não liga um computador já suspenso, não substitui Wake-on-LAN e não garante conectividade de rede ou funcionamento do serviço. No Windows e no macOS não mantém a tela acesa; no Linux com KDE, veja o efeito colateral acima. O comportamento de uma sessão ativa permanece separado. Android e iOS não recebem esta opção.

A política pode ser testada sem compilar o aplicativo inteiro:

```sh
rustc --edition=2021 --test src/keep_awake.rs -o target/keep-awake-policy-tests
target/keep-awake-policy-tests
```

Esses testes cobrem o padrão ligado sem sessões, desligar/religar a opção e desativar o recebimento. Não comprovam a inibição do SO. Para validação nativa, confira os pedidos de inibição com a opção ligada e desligada em um ambiente de teste. Máscaras prévias de suspensão do systemd não constituem evidência desta funcionalidade. Não suspenda um host de produção que esteja sendo acessado remotamente para testar a opção.

## Superfície de regressão

A lógica nova fica em `src/server/keep_awake.rs`, com a política pura em `src/keep_awake.rs`. `src/server.rs` apenas declara o módulo; `src/rendezvous_mediator.rs` inicia o worker ao iniciar o recebimento desktop, antes de aguardar conexões. `src/platform/windows.rs` ganha uma aquisição verificada específica, sem reescrever o `WakeLock` legado. Não muda `src/server/connection.rs` nem o gerenciamento de proteção de sessões existentes.

`libs/base/src/config/keys.rs` registra a chave e a inclui na lista de configurações do servidor. `flutter/lib/consts.dart`, o card Segurança em `flutter/lib/desktop/pages/desktop_setting_page.dart` e os mapas de idioma acrescentam somente a opção e sua dica pelo fluxo já existente de persistência, bloqueio administrativo e tradução. O submódulo `hbb_common` não precisa ser alterado.
