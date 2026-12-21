# Webhooks Shopify: operação

O receptor `POST https://honey.chasebrasil.com/webhooks/shopify` registra eventos autenticados em uma fila persistente. O worker atualiza pedidos e clientes usando o acesso Shopify existente. A ativação e o registro das assinaturas são passos manuais após o deploy.

## Ativação após o deploy

1. Confirme o sucesso da migração de release `20261221010000_add_shopify_webhook_import`. Ela cria a fila de eventos e os controles da importação, além dos campos de estado dos pedidos. **Não execute `db:schema:load` em uma instalação existente.**
2. Confirme que o worker principal executa `bundle exec sidekiq -C config/sidekiq.yml`, com a fila `shopify_orders`, e que MySQL/Redis estão disponíveis. Preserve as chaves de criptografia Active Record já utilizadas pelo Honey.
3. Reutilize `CHASE_ORDERS_TOKEN`. Configure `SHOPIFY_WEBHOOK_SECRET` com o **client secret do mesmo app Shopify que emitiu esse token**. Esse segredo verifica a assinatura dos eventos; ele não é o token de acesso. Não gere uma nova credencial nem copie valores para código, logs ou este documento.
4. Execute a simulação abaixo para conferir as assinaturas acessíveis ao app. Revise qualquer conflito antes de prosseguir.
5. Com o receptor e o worker disponíveis e o segredo correto configurado, defina `SHOPIFY_WEBHOOKS_ENABLED=true`. Só então execute o registro com `APPLY=true` e valide o recebimento/processamento.

Sem habilitação ou sem segredo, o receptor responde `503`; isso sinaliza indisponibilidade para a Shopify, não confirmação de recebimento. A ativação depende também das permissões que o app já possui para pedidos, clientes e fulfillments. Se a Shopify recusar um tópico, o comando informa a falha; ele não amplia escopos.

## Tópicos e registro das assinaturas

Os nove tópicos atendidos são:

- `orders/create`, `orders/updated`, `orders/paid`, `orders/cancelled`;
- `refunds/create`;
- `fulfillments/create`, `fulfillments/update`;
- `customers/create`, `customers/update`.

No ambiente implantado, a consulta abaixo é somente leitura:

```sh
bundle exec rake shopify_webhooks:subscriptions
```

Depois de conferir a simulação e ativar o receptor:

```sh
APPLY=true bundle exec rake shopify_webhooks:subscriptions
```

O comando usa a Admin GraphQL `2026-07`, a loja fixa `chasebrasil.myshopify.com` e o callback exato indicado acima. Percorre todas as páginas antes de decidir o que falta. Cria apenas as ausentes e relê cada assinatura criada. Callback diferente, formato diferente de JSON, filtro ou restrição de campos bloqueiam as criações para revisão manual. Assinaturas existentes nunca são alteradas ou removidas por essa tarefa.

Em caso de timeout, erro ou confirmação divergente, execute novamente a **simulação** antes de tentar aplicar: parte das criações anteriores pode ter sido concluída. A saída mostra tópicos e estados, sem imprimir tokens, segredos ou callbacks de terceiros.

A [listagem da API](https://shopify.dev/docs/api/admin-graphql/2026-07/queries/webhookSubscriptions) cobre apenas assinaturas deste app criadas pela API. Confira separadamente eventuais assinaturas em TOML ou de outros apps. A versão do payload é herdada da configuração do app Shopify; a versão usada para registrar a assinatura não a redefine. Veja [WebhookSubscription](https://shopify.dev/docs/api/admin-graphql/2026-07/objects/WebhookSubscription).

## Validação e acompanhamento

Antes da ativação, o workflow `.github/workflows/shopify-webhooks.yml` valida o recebimento, a importação e o registro com respostas simuladas, MySQL/Redis descartáveis e credenciais fictícias. Ele aplica a migração sobre o schema anterior e verifica sua reversão/reaplicação. Esses testes não confirmam a configuração do app Shopify em produção.

Em homologação, use pedidos e clientes sintéticos para conferir recebimento, atualização, entrega repetida e recuperação de uma falha. Após ativar, confira os registros e a atualização correspondente no Honey; HTTP `200` confirma a captura durável do evento, não a conclusão do processamento.

```sh
bundle exec rake shopify_webhooks:status
bundle exec rake shopify_webhooks:recover
```

`status` permite acompanhar a fila e as falhas. `recover` reenfileira eventos recuperáveis; pode ser agendado a cada 10 minutos. A recuperação também é chamada pela rotina existente `sync_shopify_orders_routine`.

Cada evento tem até **seis tentativas automáticas**. Ao esgotá-las, fica em falha terminal, com payload criptografado disponível para reprocessamento. Corrija a causa, confira o evento e use seu **ID interno no Honey**:

```sh
EVENT_ID=123 bundle exec rake shopify_webhooks:retry_failed
```

O payload é apagado após sucesso; o registro de entrega permanece para impedir repetição da mesma entrega. Acompanhe falhas e crescimento da fila pelo estado dos eventos e pelos códigos de erro, sem imprimir payloads ou dados de clientes em diagnósticos compartilhados.

## Rotação, pausa e rollback

Para uma rotação coordenada do segredo do app, configure o segredo anterior em `SHOPIFY_WEBHOOK_SECRET_PREVIOUS` e o atual em `SHOPIFY_WEBHOOK_SECRET`. O receptor aceita ambos durante a transição. Remova `SHOPIFY_WEBHOOK_SECRET_PREVIOUS` quando não houver mais entregas assinadas com o anterior. Não troque o app ou o token para realizar essa rotação.

Para pausar a entrada, defina `SHOPIFY_WEBHOOKS_ENABLED=false`. Isso retorna `503` às novas entregas; não interrompe eventos já capturados. Se também precisar suspender o processamento, coordene a pausa do consumidor `shopify_orders`; o worker principal atende outras filas.

Para rollback de aplicação, pause primeiro a entrada e confira a fila. Preserve as tabelas, os eventos e as chaves de criptografia para recuperar pendências. Não reverta a migração em produção sem avaliar os dados: o rollback remove a fila e os novos campos. A tarefa de assinaturas não remove inscrições; uma pausa prolongada exige acompanhar as tentativas e o estado das assinaturas na Shopify.

O polling anterior continua disponível. Sua janela padrão `last_3_hours` filtra **a criação** dos pedidos. Portanto, não garante recuperar alterações perdidas de pedidos antigos. Falhas terminais, períodos longos de pausa ou assinaturas removidas exigem uma reconciliação explícita do período afetado antes de declarar a base atualizada.
