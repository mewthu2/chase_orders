# Operação dos webhooks da Shopify

O receptor `POST https://honey.chasebrasil.com/webhooks/shopify` registra eventos autenticados em uma fila persistente. O worker atualiza pedidos e clientes usando o acesso Shopify existente. A ativação e o registro das assinaturas são passos manuais após o deploy.

## Antes de publicar

- Verifique o backup e o plano de restauração. Em uma base descartável com volume representativo, meça a duração das duas migrações e a espera para gravar em clientes, pedidos, itens e produtos. A ampliação de `customers.tags` para texto pode exigir cópia de tabela. Valide o MySQL com suporte a `FOR UPDATE SKIP LOCKED` e acompanhe conexões, memória, filas e erros de API.
- O código compartilhado de pedidos, clientes, estoque e Tiny entra em vigor no deploy, mesmo com o receptor desligado. Compare os registros históricos com IDs repetidos antes de liberar. Confira a rotina de estoque, retirada, transferência, carrinho abandonado, WhatsApp, cashback, cupons, NF-e e fechamento de conversas.
- Confirme que a publicação usa o worker principal com a configuração do repositório. Planeje a troca dos processos para evitar uma janela com duas versões criando pedidos no Tiny. Interrompa novas criações durante a troca e confira as pendências do sistema anterior.
- Para uma reversão, preserve as duas migrações e verifique os pedidos conciliados e os ajustes pendentes antes de devolver tráfego à versão anterior. Uma aplicação antiga não conhece os marcadores de conciliação e conferência e pode voltar a contar linhas antigas ou reenviar operações.

## Ativação após o deploy

1. Confirme o sucesso das duas migrações de release `20261221052311_add_shopify_webhook_import` e `20261221052312_protect_shopify_imports`. A aplicação depende de ambas. **Não execute `db:schema:load` em uma instalação existente.**
2. Confirme que o worker principal executa `bundle exec sidekiq -C config/sidekiq.yml`, com a fila `shopify_orders`, e que MySQL/Redis estão disponíveis. Preserve as chaves de criptografia Active Record já utilizadas pelo Honey.
3. Reutilize `CHASE_ORDERS_TOKEN` para as consultas. Configure `SHOPIFY_WEBHOOK_SECRET` com o **client secret do mesmo app Shopify que emitiu esse token**. Esse segredo verifica a assinatura dos eventos. Não gere uma nova credencial nem copie valores para código, logs ou este documento.
4. Execute a simulação abaixo para conferir as assinaturas acessíveis ao app. Revise qualquer conflito antes de prosseguir.
5. Com o receptor e o worker disponíveis e o segredo correto configurado, defina `SHOPIFY_WEBHOOKS_ENABLED=true`. Só então execute o registro com `APPLY=true` e valide o recebimento/processamento.

Sem habilitação ou sem segredo, o receptor responde `503` para sinalizar indisponibilidade à Shopify. Confira as permissões existentes para pedidos, clientes e envios. O comando informa se a Shopify recusar um tópico e mantém os escopos atuais. O registro aponta para o Honey em produção. **Nunca use o comando de aplicação em homologação ou no ambiente local.**

## Tópicos e registro das assinaturas

O app recebe nove tópicos.

- `orders/create`, `orders/updated`, `orders/paid`, `orders/cancelled`
- `refunds/create`
- `fulfillments/create`, `fulfillments/update`
- `customers/create`, `customers/update`

No ambiente implantado, simule o registro em modo de leitura.

```sh
bundle exec rake shopify_webhooks:subscriptions
```

Após conferir a simulação e ativar o receptor em produção, crie as assinaturas ausentes.

```sh
APPLY=true bundle exec rake shopify_webhooks:subscriptions
```

O comando usa a Admin GraphQL `2026-07`, a loja fixa `chasebrasil.myshopify.com` e o callback exato indicado acima. Percorre todas as páginas antes de decidir o que falta. Cria apenas as ausentes e relê cada assinatura criada. Callback diferente, formato diferente de JSON, filtro ou restrição de campos bloqueiam as criações para revisão manual. Assinaturas existentes nunca são alteradas ou removidas por essa tarefa.

Em caso de timeout, erro ou confirmação divergente, execute novamente a **simulação** antes de tentar aplicar. Parte das criações anteriores pode ter sido concluída. A saída mostra tópicos e estados, sem imprimir tokens, segredos ou callbacks de terceiros.

A [listagem da API](https://shopify.dev/docs/api/admin-graphql/2026-07/queries/webhookSubscriptions) cobre apenas assinaturas deste app criadas pela API. Confira separadamente eventuais assinaturas em TOML ou de outros apps. A versão do conteúdo entregue é herdada da configuração do app Shopify. Veja [WebhookSubscription](https://shopify.dev/docs/api/admin-graphql/2026-07/objects/WebhookSubscription).

## Validação e acompanhamento

Antes da ativação, o workflow `.github/workflows/shopify-webhooks.yml` valida o recebimento, a importação e o registro com respostas simuladas, MySQL/Redis descartáveis e credenciais fictícias. Ele aplica as duas migrações sobre o schema anterior, verifica a reversão e reaplica as mudanças. O ensaio usa registros sintéticos e dados fictícios. Uma falha de envio à fila é simulada antes do teste de recuperação com Redis real. Esses testes não confirmam a configuração do app Shopify em produção.

Em homologação, envie pedidos e clientes sintéticos assinados diretamente ao servidor de teste. Confira recebimento, atualização, entrega repetida e recuperação de uma falha. O HTTP `200` confirma a gravação do evento. O worker conclui a importação depois. Veja a [verificação de entregas](https://shopify.dev/docs/apps/build/webhooks/verify-deliveries).

Depois da ativação, acompanhe uma amostra de pedidos antes e depois da rodada periódica. Compare os IDs, cliente, itens, totais, pagamento, reembolso e rastreio com a Shopify. Confira se cada venda tem um registro e se a fila esvazia. Meça o tempo entre a alteração na loja e a atualização no Honey, inclusive nos picos de vendas. Investigue falhas e divergências antes de considerar qualquer mudança de frequência.

```sh
bundle exec rake shopify_webhooks:status
bundle exec rake shopify_webhooks:recover
```

`status` mostra a fila, os totais processados por tópico e as 20 falhas finais mais recentes. `recover` reenfileira até 200 eventos vencidos há pelo menos dois minutos por execução e pode ser agendado a cada 10 minutos. A rotina existente `sync_shopify_orders_routine` também chama a recuperação.

Cada evento tem até **seis tentativas automáticas**. A espera local pela cota da Shopify não consome essas tentativas. O contador de execuções inclui as esperas. Ao esgotá-las, fica em falha terminal, com conteúdo criptografado disponível para reprocessamento. Corrija a causa, confira o evento e use seu **ID interno no Honey** no comando abaixo.

```sh
EVENT_ID=123 bundle exec rake shopify_webhooks:retry_failed
```

Após o sucesso, o Honey apaga o conteúdo e mantém o ID da entrega para impedir repetição. Acompanhe falhas e crescimento da fila pelo estado dos eventos e pelos códigos de erro, sem imprimir dados de clientes em diagnósticos compartilhados.

## Reconciliação e uso da API

A importação por criação das últimas três horas continua agendada. Com o receptor habilitado, a mesma rotina também inicia uma leitura por data de atualização para pedidos e outra para clientes. Na primeira execução, cada leitura começa 24 horas antes do fim da janela, com atraso de dois minutos. As próximas janelas se sobrepõem por cinco minutos. Cada página tem até 50 registros. A cadeia de até dez páginas por recurso é retomada na próxima rodada. O cursor completo só avança depois de persistir as alterações ou as pendências recuperáveis. Em caso de pausa prolongada, acompanhe as janelas até alcançar a loja.

As novas consultas REST usam a versão `2026-07`, com intervalo mínimo de meio segundo compartilhado entre os processos do Honey por meio do banco. A partir de 75% da cota informada, a fila reduz o ritmo. Um erro HTTP 429 respeita a espera indicada pela Shopify. A configuração geral das integrações existentes é preservada. Compare as versões efetivas da API e dos webhooks antes da ativação.

Um cadastro rejeitado não impede a entrada da venda. As pendências são revisadas em grupos de até cinco pedidos na fila dedicada. Uma falha de cadastro aguarda 15 minutos antes de voltar ao lote. Resolva divergências de titularidade e IDs repetidos antes de vincular um pedido manualmente.

## Operações que exigem conferência

- Quando uma tentativa do Tiny permanece em `processing` com `verify_shopify_order`, confirme na loja de origem se a Shopify criou a venda. Registre o vínculo correto sob a trava do pedido Tiny. Só autorize uma nova criação após confirmar que o pedido está ausente. Não remova o comprovante de uma venda bem-sucedida.
- Uma linha marcada com `Shopify::InventoryBatch::HOLD` bloqueia reenvios de estoque após uma resposta incerta ou uma interrupção. Verifique o histórico da Shopify pelo documento, local, SKU, quantidade e horário. Se houve ajuste, registre a confirmação e o identificador do ajuste no Honey. Só libere nova tentativa se não houve movimento. Registre a conferência na auditoria e preserve a referência original. O tempo decorrido por si só não libera a operação.

## Rotação, pausa e rollback

Para uma rotação coordenada do segredo do app, configure o segredo anterior em `SHOPIFY_WEBHOOK_SECRET_PREVIOUS` e o atual em `SHOPIFY_WEBHOOK_SECRET`. O receptor aceita ambos durante a transição. Remova `SHOPIFY_WEBHOOK_SECRET_PREVIOUS` quando não houver mais entregas assinadas com o anterior. Não troque o app ou o token para realizar essa rotação.

Para pausar, defina `SHOPIFY_WEBHOOKS_ENABLED=false` no web e no worker. O receptor retorna `503` às novas entregas. Tarefas já em execução podem concluir. As demais ficam pendentes no MySQL. Ao reativar, execute `shopify_webhooks:recover` e confira `shopify_webhooks:status`.

Para rollback de aplicação, pause primeiro a entrada e confira a fila. Preserve as tabelas, os eventos e as chaves de criptografia para recuperar pendências. Reverter a migração remove a fila e os novos campos. A tarefa de assinaturas mantém as inscrições existentes. Uma pausa prolongada exige acompanhar as tentativas e o estado das assinaturas na Shopify.

O polling anterior continua disponível. Sua janela padrão `last_3_hours` filtra **a criação** dos pedidos. Portanto, não garante recuperar alterações perdidas de pedidos antigos. Verifique a reconciliação por atualização, inclusive as pendências individuais. Para falhas anteriores ao primeiro cursor ou períodos fora do alcance da API, faça uma conferência adicional do período afetado.
