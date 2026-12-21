# Operação dos webhooks da Shopify

O receptor `POST https://honey.chasebrasil.com/webhooks/shopify` registra eventos autenticados em uma fila persistente. O worker atualiza pedidos e clientes usando o acesso Shopify existente. A ativação e o registro das assinaturas são passos manuais após o deploy.

## Ativação após o deploy

1. Confirme o sucesso da migração de release `20261221010000_add_shopify_webhook_import`. Ela cria a fila de eventos e os controles da importação, além dos campos de estado dos pedidos. **Não execute `db:schema:load` em uma instalação existente.**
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

Antes da ativação, o workflow `.github/workflows/shopify-webhooks.yml` valida o recebimento, a importação e o registro com respostas simuladas, MySQL/Redis descartáveis e credenciais fictícias. Ele aplica a migração sobre o schema anterior e verifica sua reversão/reaplicação. Esses testes não confirmam a configuração do app Shopify em produção.

Em homologação, envie pedidos e clientes sintéticos assinados diretamente ao servidor de teste. Confira recebimento, atualização, entrega repetida e recuperação de uma falha. O HTTP `200` confirma a gravação do evento. O worker conclui a importação depois. Veja a [verificação de entregas](https://shopify.dev/docs/apps/build/webhooks/verify-deliveries).

Depois da ativação, acompanhe uma amostra de pedidos antes e depois da rodada periódica. Compare os IDs, cliente, itens, totais, pagamento, reembolso e rastreio com a Shopify. Confira se cada venda tem um registro e se a fila esvazia. Meça o tempo entre a alteração na loja e a atualização no Honey, inclusive nos picos de vendas. Investigue falhas e divergências antes de considerar qualquer mudança de frequência.

```sh
bundle exec rake shopify_webhooks:status
bundle exec rake shopify_webhooks:recover
```

`status` mostra a fila, os totais processados por tópico e as 20 falhas finais mais recentes. `recover` reenfileira até 200 eventos vencidos há pelo menos dois minutos por execução e pode ser agendado a cada 10 minutos. A rotina existente `sync_shopify_orders_routine` também chama a recuperação.

Cada evento tem até **seis tentativas automáticas**. Ao esgotá-las, fica em falha terminal, com conteúdo criptografado disponível para reprocessamento. Corrija a causa, confira o evento e use seu **ID interno no Honey** no comando abaixo.

```sh
EVENT_ID=123 bundle exec rake shopify_webhooks:retry_failed
```

Após o sucesso, o Honey apaga o conteúdo e mantém o ID da entrega para impedir repetição. Acompanhe falhas e crescimento da fila pelo estado dos eventos e pelos códigos de erro, sem imprimir dados de clientes em diagnósticos compartilhados.

## Rotação, pausa e rollback

Para uma rotação coordenada do segredo do app, configure o segredo anterior em `SHOPIFY_WEBHOOK_SECRET_PREVIOUS` e o atual em `SHOPIFY_WEBHOOK_SECRET`. O receptor aceita ambos durante a transição. Remova `SHOPIFY_WEBHOOK_SECRET_PREVIOUS` quando não houver mais entregas assinadas com o anterior. Não troque o app ou o token para realizar essa rotação.

Para pausar, defina `SHOPIFY_WEBHOOKS_ENABLED=false` no web e no worker. O receptor retorna `503` às novas entregas. Tarefas já em execução podem concluir. As demais ficam pendentes no MySQL. Ao reativar, execute `shopify_webhooks:recover` e confira `shopify_webhooks:status`.

Para rollback de aplicação, pause primeiro a entrada e confira a fila. Preserve as tabelas, os eventos e as chaves de criptografia para recuperar pendências. Reverter a migração remove a fila e os novos campos. A tarefa de assinaturas mantém as inscrições existentes. Uma pausa prolongada exige acompanhar as tentativas e o estado das assinaturas na Shopify.

O polling anterior continua disponível. Sua janela padrão `last_3_hours` filtra **a criação** dos pedidos. Portanto, não garante recuperar alterações perdidas de pedidos antigos. Falhas terminais, períodos longos de pausa ou assinaturas removidas exigem uma reconciliação explícita do período afetado antes de declarar a base atualizada.
