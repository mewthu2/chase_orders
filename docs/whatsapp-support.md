# Atendimento WhatsApp no Honey

Implementação para desenvolvimento/homologação. Não publica serviços em produção e não conecta um número sem a leitura do QR no celular.

## Arquitetura e versão conferida

Base: Honey `ec8ebff`, Ruby 3.2.2, Rails 7.2.2.1, MySQL 8, Devise, Sidekiq 7.3.9/Redis, ERB e Bootstrap. Reutiliza sessão e perfis, `Screen` e `User#can_access_screen?`. Novas tabelas têm prefixo `whatsapp_`; os módulos atuais não são substituídos. A branch contém cashback; o módulo de ponto da instalação Windows não está neste checkout. Ao integrar essa instalação, mesclar rotas, menu, permissões e schema preservando suas alterações.

Provedor separado: **Evolution API 2.3.7**, tag `2.3.7`, commit `cd800f2976e1e5b682fbf86a01ee4d85ae61f370`, imagem publicada `evoapicloud/evolution-api:v2.3.7`. A imagem foi baixada e seu digest fixado em `sha256:1bd8afc4a6cf48822e6cf02469aeae7bd35a12a6b616eacd1291926307f4d339`. A execução local do provedor ficou pendente: a extração dessa imagem esgotou o disco de 32 GB deste executor; somente a cópia temporária da imagem foi removida, preservando bancos/volumes. Reserve espaço suficiente no host de homologação. A tag foi conferida no repositório e o workflow oficial publica tags `v<versão>`. A versão é marcada como release estável pela Evolution, mas inclui **Baileys 7.0.0-rc.9**. O pareamento requer homologação com os celulares; não representa garantia de compatibilidade permanente com o WhatsApp.

A documentação HTTP online estava indisponível durante a implementação. Os contratos foram conferidos diretamente no código da tag, em DTOs, schemas, rotas e emissores de eventos. Fontes:

- [Release 2.3.7](https://github.com/evolution-foundation/evolution-api/releases/tag/2.3.7)
- [Licença desta versão](https://github.com/evolution-foundation/evolution-api/blob/2.3.7/LICENSE)
- [Rotas de instância](https://github.com/evolution-foundation/evolution-api/blob/2.3.7/src/api/routes/instance.router.ts)
- [Criação/configuração da instância](https://github.com/evolution-foundation/evolution-api/blob/2.3.7/src/api/dto/instance.dto.ts)
- [Mensagens e mídias](https://github.com/evolution-foundation/evolution-api/blob/2.3.7/src/api/dto/sendMessage.dto.ts)
- [Webhooks e autenticação por cabeçalho](https://github.com/evolution-foundation/evolution-api/blob/2.3.7/src/api/integrations/event/webhook/webhook.controller.ts)
- [Eventos, histórico e download de mídia Baileys](https://github.com/evolution-foundation/evolution-api/blob/2.3.7/src/api/integrations/channel/whatsapp/whatsapp.baileys.service.ts)

A licença é descrita pelo fornecedor como Apache 2.0 **com condições adicionais**: não remover marca/copyright caso use o frontend deles e exibir aviso de uso da Evolution para administradores na documentação/configurações. O Honey utiliza somente o backend; inclui o aviso em “Números conectados” e neste documento. Revisar condições ao trocar versão. Não atualizar automaticamente para `latest` ou versões candidatas.

Este modo usa **Aparelhos conectados/Baileys, não a API oficial da Meta**. Pode exigir novo QR, sofrer incompatibilidades, restrições de sessão e bloqueios conforme regras do WhatsApp. A Cloud API oficial é uma alternativa futura, mas não substitui silenciosamente o pareamento solicitado. A interface acessa o adaptador `Whatsapp::Providers::Evolution`; outro adaptador deve implementar criação/conexão, estado, envio, histórico e download e normalizar seus eventos para `Whatsapp::Ingest`.

## Instalação do provedor, isolado do Honey

1. Preserve a instalação atual, `.env`, banco, volumes e as três chaves `ACTIVE_RECORD_ENCRYPTION_*`. Faça backup de acordo com a rotina existente. Não use `down -v`, `db:reset` ou `schema:load` em uma instalação existente.
2. Copie `deploy/whatsapp/.env.example` para `.env.whatsapp.local`. Gere duas chaves aleatórias próprias, sem espaços: uma para `EVOLUTION_API_KEY`, outra para `EVOLUTION_POSTGRES_PASSWORD` (ex.: `openssl rand -hex 32`). Não commite nem publique esse arquivo. Use a mesma chave do provedor em `WHATSAPP_EVOLUTION_API_KEY` no Honey.
3. Suba somente os serviços novos:

```sh
docker compose --env-file .env.whatsapp.local -f deploy/whatsapp/compose.yml up -d
docker compose --env-file .env.whatsapp.local -f deploy/whatsapp/compose.yml ps
```

O projeto Compose `honey-whatsapp-provider` cria seu próprio PostgreSQL, Redis e volume de sessões. Não utiliza ou apaga o MySQL/Redis do Honey. Não é necessário instalar o frontend Evolution Manager. PostgreSQL e Redis não publicam portas. A porta 8088 da Evolution fica em `127.0.0.1`, acessível apenas ao host; não a exponha à internet.

Se Honey e Evolution estiverem em containers separados, conecte apenas o web/worker à rede `honey-whatsapp-provider_provider`, sem alterar seus volumes. Dentro dela, use `http://evolution:8080`. Se Rails roda no host, use `http://127.0.0.1:8088`. No Windows, mantenha as configurações e os scripts locais; adapte somente a ligação de rede. Não substitua `compose.preview.yaml` da instalação atual.

O provedor precisa sair para os serviços do WhatsApp. O webhook precisa alcançar o Honey. Em homologação, use um endereço HTTPS válido em `WHATSAPP_WEBHOOK_BASE_URL`; não basta `localhost` visto de outro container. Pode ser uma URL interna resolvível na rede Docker para teste isolado sem exposição pública. Não publique chaves nos comandos, URLs, capturas de tela ou logs. Em ambiente cloud com rede restrita, liberar os destinos necessários pelo mecanismo de configuração autorizado; não contornar a política.

## Configurar o Honey e o worker

Adicionar as variáveis do exemplo ao mecanismo de segredos do **ambiente de homologação**. São configurações de servidor; a tela nunca envia chave de API ao navegador. `WHATSAPP_STORAGE_SERVICE` seleciona um serviço privado já definido em `config/storage.yml` (ex.: `local` com volume persistente compartilhado entre web/worker, ou `bucketeer`). Não usar bucket público.

Confirmar a conexão real do Rails antes de migrar. Neste repositório, `development` utiliza variáveis chamadas `PRODUCTION_DATABASE_*`. O nome do ambiente, sozinho, não comprova que o banco é de desenvolvimento. Use a configuração existente de homologação/preview com MySQL separado e confirme host/nome sem exibir senha.

Para criar um sandbox Rails novo, há o ambiente opcional `RAILS_ENV=whatsapp_preview`, que exige `HONEY_WHATSAPP_PREVIEW_DATABASE_URL` (`mysql2://.../honey_whatsapp_preview`) e recusa banco sem o sufixo `_whatsapp_preview`. Esse ambiente não usa as variáveis de banco de produção e desativa envio de email. Ele ainda precisa das variáveis de inicialização que o Honey já exige (veja o setup atual); usar valores de homologação e nunca importar dados/segredos de produção por conveniência. Configure `HONEY_WHATSAPP_PREVIEW_HOST` se usar um domínio diferente de localhost. Para o Honey Windows já configurado, manter o ambiente `preview` existente e aplicar somente a atualização incremental.

Em instalação já inicializada, aplicar a migração incremental `20261016180000_create_whatsapp_support.rb` com a rotina habitual (`bundle exec rails db:migrate`) no banco de homologação verificado. A migração apenas cria tabelas novas; não libera atendimento para todos. Administradores têm as permissões existentes de administrador; outros perfis devem receber as telas explicitamente.

Para um ambiente **novo e vazio de testes**, usar o schema base versionado e depois a nova migração. Há migrações antigas que tentam adicionar `last_shopify_sync_at` em duplicidade; isso impede reconstruir a aplicação inteira do zero por todas as migrações antigas. Não corrigir isso apagando/recriando um banco com dados.

Execute um worker separado, com as mesmas variáveis do Honey, a mesma conexão MySQL e o mesmo armazenamento privado:

```sh
bundle exec sidekiq -C config/sidekiq_whatsapp.yml
```

A fila `whatsapp` não é consumida pelo `config/sidekiq.yml` atual. O initializer dos jobs novos usa Sidekiq também em desenvolvimento; não basta iniciar só o servidor Rails. O Redis da fila deve ser o mesmo configurado no processo web e no worker. A Evolution tem seu próprio Redis e não é o Redis do Sidekiq.

Agende **a cada minuto** no ambiente correto:

```sh
bundle exec rails whatsapp:recover
```

Use o scheduler/cron da instalação, com as mesmas variáveis e usuário do worker. Esse job retoma eventos pendentes, filas de saída e download, identifica envios interrompidos e consulta o histórico armazenado pelo provedor. Sem scheduler, webhooks novos continuam chegando, mas a recuperação após interrupção fica incompleta. Não execute vários schedulers para o mesmo banco.

Recompile os assets pela rotina existente da instalação e reinicie web/worker. Os novos arquivos JS e CSS são assets Rails normais, carregados somente nas duas telas. Não é necessário trocar a pipeline global. Se houver CSP, permitir `img-src 'self' data:` para o QR PNG; mídias recebidas usam URLs do próprio Honey. Gravação de microfone exige HTTPS ou localhost e permissão explícita do navegador.

## Conectar primeiro e segundo número

1. Entre no Honey com a conta atual. No perfil, libere **Atendimento WhatsApp — Conversas** para atendentes e **Atendimento WhatsApp — Administrar conexões** para quem gerencia números. Administração de conexões não concede implicitamente acesso às conversas. Administradores do Honey têm acesso a todos os números.
2. Abra **Atendimento WhatsApp → Números conectados**. Informe “Vendas”, marque as pessoas autorizadas e clique **Adicionar número**.
3. Aguarde o QR real do provedor. No celular do primeiro número, abra **WhatsApp Business → Aparelhos conectados → Conectar aparelho** e escaneie. O QR expira e é atualizado por evento; o Honey oculta um QR com mais de 30 segundos. Se necessário, use **Conectar / renovar QR**.
4. Aguarde **Conectado** e confira o telefone retornado pelo WhatsApp. O Honey não usa o nome digitado como prova de qual telefone foi conectado.
5. Repita com outro nome, como “Atacado”, e **outro celular/número**. Cada registro possui identificador de instância e sessão independentes. Não use “Desconectar” no primeiro número para adicionar o segundo.
6. Abra **Conversas**. Ao responder, o número é o da conversa. Para iniciar uma conversa, escolha explicitamente um número autorizado e informe o telefone do cliente com país e DDD.
7. Para retirar um número, use **Desconectar** no cartão correspondente. Isso solicita logout daquela instância e bloqueia novos envios pelo Honey imediatamente; histórico e os outros números ficam preservados. Se o provedor estiver indisponível, a confirmação de logout fica pendente e a tela informa a falha. Tente novamente quando ele voltar.

Primeiro número indicado pelo usuário para homologação: **+55 11 5196-4815**. O segundo ainda precisa ser indicado. Nunca utilizar esses números em testes automatizados ou enviar mensagens reais sem a etapa de pareamento/validação acompanhada.

## Comportamento e limites

- Atendimento individual de texto, JPG/PNG/WEBP, PDF/TXT e áudio, até 10 MB por arquivo. Imagens e documentos aceitam legenda; para áudio, envie o texto separadamente. Tipos são conferidos pelos bytes, não apenas pelo nome/MIME informado. Gravação até 60 segundos quando MediaRecorder e o provedor suportarem o formato. Grupos, campanhas, robôs, IA, chamadas e disparos em massa ficam fora do módulo.
- A lista e a conversa consultam alterações a cada 4 segundos quando a aba está visível. Cada consulta revalida sessão, tela e autorização do número; não existe canal público de broadcast. Dois atendentes veem as mesmas atualizações. O histórico é paginado e preserva a posição quando o usuário lê mensagens anteriores.
- Assumir, transferir, encerrar e reabrir ficam registrados. Atribuição não impede outras pessoas autorizadas de ajudar. Uma mensagem nova recebida reabre a conversa; importação histórica não a reabre.
- Contatos existem sem Shopify. Telefones são normalizados sem alterar clientes. LIDs do WhatsApp não são tratados como telefone. PN alternativo confirmado pelo provedor pode identificar o contato; nomes e números ambíguos não mesclam cadastros. A vinculação a um cliente é explícita, e os pedidos só aparecem a quem já tem permissão.
- A recuperação inicial busca os últimos 7 dias **armazenados na Evolution**, não todo o histórico do celular. A sincronização seguinte retoma o último marco com sobreposição de cinco minutos. Até 10.000 registros por execução; exceder isso mantém o marco anterior e sinaliza `sync_limit_reached` para revisão. `messages.set` importa o lote de histórico que o WhatsApp efetivamente disponibilizar.
- A chave única de mensagens é `(connection_id, provider_id)`, com comparação binária. Eventos/recibos fora de ordem não reduzem um estado já confirmado. Envio pelo celular e eco de envio do Honey usam o mesmo identificador do provedor.
- `Na fila` e `Enviando` não são confirmação. `Enviada` requer retorno/eco do provedor; `Entregue`/`Lida` exigem recibo correspondente. Um erro após começar a requisição gera **Envio sem confirmação** e nunca provoca reenvio automático. O conteúdo continua no registro; um erro de transporte do navegador mantém o formulário e reutiliza a mesma chave de envio.
- Não há notas internas nesta entrega; nenhuma informação de responsável/transferência é enviada como mensagem ao cliente.

## Finalizar várias conversas

Em **Atendimento WhatsApp → Conversas**, escolha o número e os filtros. Clique em **Selecionar**, marque as conversas abertas e confira a quantidade em **Finalizar** antes de confirmar. Para sair sem finalizar, use o **X**. A ação exige a mesma permissão de edição usada para finalizar uma conversa.

**Todas da lista** marca somente as abertas já carregadas. Use **Mais conversas** para carregar outras e marque as adicionais se quiser incluí-las. O limite é de 100 por vez. Acima disso, **Primeiras 100** marca as 100 primeiras abertas. Mudar de número, busca ou filtro limpa a seleção.

O Honey confere novamente cada conversa ao confirmar. Se chegar uma mensagem ou houver outra alteração na conversa, confira a situação atual antes de selecioná-la de novo. A finalização mantém o histórico, registra a ação da atendente em cada conversa e não envia mensagens nem marca as conversas como lidas.

## Visão geral da cliente em Conversas

A visão geral abre à direita quando há espaço. Em telas menores, use **Cliente** no cabeçalho da conversa. A seta circular atualiza as consultas sem interferir na mensagem digitada. O polling de mensagens não consulta a Shopify. Cada seção exibe primeiro o registro mais recente e permite abrir os anteriores.

- A consulta usa a conexão B2C do Honey e requer acesso ao número, ao atendimento, a Clientes e a Pedidos. Os dados de pedido, carrinho e cupom são lidos na hora, sem sincronização adicional ou migração. O token e os escopos existentes não são alterados.
- Em **Pedidos**, cada compra mostra **Loja** (`location_name`) e **Vendedora** (`staff_name`) quando esses dados constam nos atributos adicionais do próprio pedido na Shopify. Campos vazios ou com valores conflitantes são omitidos. Os nomes ficam no painel da atendente.
- O telefone vem do contato individual. O cadastro atual da Shopify e um vínculo existente ajudam a localizar pedidos. A confirmação usa o telefone do pedido e dos endereços de cobrança ou entrega. O DDD é obrigatório em números nacionais e celulares brasileiros aceitam a variante antiga sem o nono dígito. Telefones divergentes, mais de uma identidade, ausência de ID e buscas incompletas bloqueiam a exibição. A visão cobre os pedidos localizados e acessíveis à integração, com até 100 candidatos e 10 itens resumidos por pedido.
- Os carrinhos são checkouts abertos, sem conclusão, do mesmo ID Shopify e sem telefone conflitante. A busca usa o telefone e até cinco e-mails dos pedidos localizados, com até 200 resultados candidatos. Se faltar acesso ao link de recuperação, o Honey tenta consultar os demais campos. Uma seção indisponível não equivale a zero registros.
- Em **Cupons**, a busca no catálogo Shopify inclui descontos com um único código e uma única cliente explícita, ativos e vigentes, com usos disponíveis. São considerados os tipos básico, frete grátis e compre X e leve Y. O índice de IDs fica em cache por dois minutos. Cada busca percorre até 300 descontos ativos da loja e relê os detalhes dos candidatos. Quando houver mais páginas, use **Continuar busca de cupons**.
- Em **Vincular cliente Shopify** ou **Trocar cliente Shopify**, busque pelo nome, telefone, e-mail, ID Shopify ou marque **Por CPF** para pesquisar nos pedidos importados. Depois de conferir a identidade, selecione o cadastro e confirme. A confirmação manual permite consultar o contexto pelo ID Shopify mesmo com telefone diferente. Para vínculos antigos, selecione novamente o cadastro. A confirmação permanece no Honey e não substitui a verificação do agente.

### Cashback da Martz em Cupons

Configure `MARTZ_API_KEY` somente no servidor do Honey com a [chave da API pública](https://martz-api-docs.readme.io/reference/segurança) da mesma loja Shopify B2C. A integração consulta a Martz por HTTPS com o cabeçalho `X-API-KEY`. A URL de notificações da Shopify não é necessária. Um erro de autenticação, limite de consultas ou resposta parcial aparece na seção sem ocultar os cupons pessoais da Shopify.

Quando o e-mail da compra identifica um único cadastro na Martz, o painel limita a busca de [pedidos](https://martz-api-docs.readme.io/reference/listar-pedidos) a esse cadastro. Para confirmar a titular, confere o ID Shopify e o número da compra mais recente. Se a compra não estiver sincronizada, exige e-mail e telefone correspondentes ao mesmo registro Shopify. Cadastros ambíguos bloqueiam a exibição dos bônus.

A busca de [bônus](https://martz-api-docs.readme.io/reference/listar-bônus) usa exclusivamente o identificador da titular na Martz. O Honey omite `only_canceled` porque até o valor `false` pode excluir bônus vigentes. Ele verifica uso, cancelamento, exclusão e validade em cada resultado. Cada busca tem limite de três páginas de 20 registros. A consulta é de leitura e não gera, utiliza ou cancela bônus.

A seção prioriza os bônus vigentes, sem uso ou cancelamento, e confere cada código diretamente na Shopify. A Martz identifica a cliente que recebeu o bônus. A Shopify pode permitir o resgate por qualquer comprador, inclusive sem limite de uso único. Um cupom aberto só aparece quando a Martz confirma essa atribuição. O valor, o percentual e a compra mínima vêm da Shopify. Vale a data de expiração mais próxima entre as duas fontes. O mesmo código aparece uma vez. A seta de atualização consulta as duas fontes novamente. A contagem de usos pode ter atraso e o checkout confirma as condições finais. Os códigos da Martz ficam restritos ao painel da atendente.

### Trocas e devoluções no PodeTrocar

Em **Cliente → Trocas em aberto**, a contagem inclui solicitações pendentes, aprovadas, recebidas ou em reembolso. A mais recente aparece primeiro. Abra **Concluídas e recusadas** para consultar solicitações encerradas. A seta de atualização recarrega a visão geral. Quando a consulta é parcial, a tela indica isso em vez de afirmar que não há trocas.

O registro pode mostrar protocolo, pedido, data, etapa, itens, forma de devolução, rastreio de retorno, cupom de troca com valor e validade e os reembolsos com valor, meio e situação. O cupom é o registrado na troca, sem garantia de saldo ou de validade atual. O rastreio não serve como autorização de postagem. **Abrir solicitação no PodeTrocar** leva ao painel da loja, sujeito à sessão e às permissões da atendente. A [API v1 documentada](https://app.podetrocar.com.br/api/openapi.yaml) não fornece reemissão de reversa nem arquivo de comprovante de estorno. O Honey não aprova, recebe ou conclui trocas.

Para habilitar, configure `PODETROCAR_CLIENT_ID` e `PODETROCAR_CLIENT_SECRET` no ambiente do servidor com uma chave de consulta da mesma loja Shopify B2C. Não grave valores no Git nem no navegador. A integração usa HTTP Basic sobre HTTPS exclusivamente em `GET /api/v1/exchange_requests`, sem redirecionamentos. Não precisa de permissão de escrita do PDV. A ausência das variáveis deixa só esta seção indisponível.

A consulta usa os pedidos que passaram pela verificação de telefone, vínculo e permissões da visão geral. A busca parcial por e-mail da compra só seleciona candidatos. Cada registro deve corresponder à plataforma Shopify, ao ID e ao número do mesmo pedido e ao e-mail daquela compra. Um telefone divergente bloqueia a exibição. Se o pedido não tiver e-mail, a busca usa seu número e exige que o telefone na troca também corresponda. O limite é de cinco páginas de até 100 registros no total por consulta. Os dados não são persistidos no Honey, incluídos nas sugestões do agente ou enviados no WhatsApp.

### Agente do WhatsApp

A funcionalidade **Pedido da cliente** precisa estar ligada na automação ativa daquele número. O contexto só está disponível em conversas reais. Valem os acessos da pessoa que pediu a sugestão ou, na execução automática, da responsável pela conversa e, na ausência dela, de quem criou a automação. Nenhuma funcionalidade é ligada pela instalação.

Além da correspondência do telefone, o agente confere o e-mail exato da compra escrito pela cliente nas últimas 24 horas, em até 30 mensagens recebidas. Ignora mensagens apagadas, importadas ou escritas pela equipe. Recebe até cinco pedidos e os resumos de até três carrinhos e cupons. Links de recuperação e códigos de cupom ficam com a atendente.

Para corrigir um vínculo divergente, o agente exige também o número do mesmo pedido, por exemplo `#12345`, e um único cadastro no Honey para o ID Shopify encontrado. A troca só ocorre se o acesso, a evidência, o contato e o turno ainda conferem. A confirmação da troca ou a dúvida fica para a atendente revisar, sem envio automático nessa situação.

## Segurança e recuperação

Webhooks usam `X-Honey-Webhook-Token` diferente por conexão, comparado em tempo constante. A instância no caminho, envelope e conteúdo deve corresponder. A Evolution 2.3.7 permite cabeçalhos customizados, mas não fornece aqui uma assinatura HMAC nativa de corpo usada pelo módulo; o segredo compartilhado exige transporte protegido e acesso restrito. O endpoint não usa login de navegador. As demais rotas, inclusive JSON, usam Devise, CSRF, usuário ativo e autorização por número.

QR e tokens do webhook são cifrados com Active Record Encryption. Eventos guardam somente o conteúdo necessário e não persistem o `apikey` do envelope. Os parâmetros sensíveis são filtrados dos logs. O middleware limita webhooks a 2 MB, uploads a 11 MB e outras mutações do módulo a 64 KB antes do parser JSON/multipart. Configure também limites no proxy: webhook até 2 MB, upload até 11 MB. Eventos excessivos retornam 413 e precisam ser recuperados pelo histórico/página; monitorar isso durante homologação.

Os anexos são armazenados em chaves aleatórias do serviço privado, sem criar blobs públicos do ActiveStorage e sem retornar URLs do provedor. Download/imagem/áudio passam pela mesma checagem de acesso do histórico. SVG/HTML e formatos executáveis não são servidos. O webhook nunca pode ordenar que o Honey baixe uma URL arbitrária.

Saúde: a Evolution tem healthcheck HTTP e dependências PostgreSQL/Redis com probes. No Honey, **GET `/whatsapp/health`** exige administrar conexões e informa configuração, estados, último sync e filas/erros. Verificar também o worker Sidekiq e a execução do scheduler, além dos backups.

Em falha/reinício:

1. Reinicie serviços preservando volumes de PostgreSQL, Redis, sessões Evolution, MySQL e mídia Honey. `docker compose restart` não apaga os volumes. A sessão pode continuar válida, mas uma revogação pelo celular exige outro QR.
2. Verifique conectividade/health e retome o worker/scheduler. Use **Sincronizar** para uma conexão; eventos duplicados são absorvidos.
3. Eventos que falharam cinco vezes permanecem armazenados com `error_code`; corrija a causa e reenvie o job após zerar `attempts` administrativamente. Não marque eventos como processados sem conferir a causa.
4. Envios parados em `sending` há mais de dois minutos tornam-se `uncertain`. Consulte o celular e o histórico da Evolution antes de qualquer novo envio. Sem ID retornado não é possível inferir por texto que duas mensagens são a mesma: mensagens iguais podem ser legítimas. Nunca apague o marcador incerto para tentar novamente automaticamente.
5. Downloads têm no máximo quatro tentativas de comunicação, com orçamento e próximo horário persistidos no MySQL; reiniciar o worker ou executar a recuperação não zera esse limite. Mídia antiga pode já não estar disponível no WhatsApp; isso aparece como indisponível. Não substitua por um link público. Defina retenção/backup conforme política interna; esta entrega não apaga automaticamente conversas.
6. Backups devem incluir as chaves de criptografia de forma segura; perder as chaves inviabiliza ler tokens/QR/eventos cifrados. Não rotacione chaves apenas para instalar o módulo.

## Validação

Testes automatizados usam respostas simuladas do provedor e banco exclusivo de testes:

```sh
RAILS_ENV=test TEST_DATABASE_URL=mysql2://USUARIO:SENHA@HOST/BANCO_TESTE \
  bundle exec rails test test/services/whatsapp test/controllers/whatsapp
bundle exec rails zeitwerk:check
node --check app/javascript/whatsapp_support.js
```

Não apontar `TEST_DATABASE_URL` para dados reais. Os testes cobrem dois números, isolamento, acesso revogado, anexos privados, CSRF, eventos repetidos/fora de ordem, eco do celular, timeouts, recuperação, vínculo ambíguo e paginação. A validação real ainda depende do provedor acessível, webhooks alcançáveis e leitura do QR pelos dois celulares.

Resultado desta entrega em 16/10/2026: **95 testes, 429 asserções, zero falhas/erros** em Ruby 3.2.2, Rails 7.2.2.1 e MySQL 8. São 58 testes do módulo e 37 de regressão de cashback/permissões, incluindo a tela de pedidos filtrada pelo cliente. Comando completo:

```sh
bundle exec rails test test/services/whatsapp test/controllers/whatsapp \
  test/services/cashback_unification_test.rb test/services/cashback_shopify_gateway_test.rb \
  test/services/cashback_concurrency_test.rb test/controllers/cashback_unifications_controller_test.rb \
  test/models/screen_test.rb
```

Também passaram o carregamento Zeitwerk, a sintaxe JavaScript e a configuração Compose. No Chromium, foram verificadas as telas em 1440×1000 e 390×844, navegação móvel, painel de contato, seleção explícita de número, rascunho durante atualizações e resposta perdida do navegador reutilizando a mesma chave de envio. Não houve erro JavaScript. As telas usaram números e mensagens identificados como **SIMULAÇÃO**; não comprovam conexão real com o WhatsApp.

Roteiro real: conectar os dois números; enviar/receber texto, imagem, PDF e áudio em ambos; responder a um mesmo cliente nos dois; observar atualizações em duas sessões Honey; revogar o acesso de um atendente e tentar URL direta de anexo; reiniciar os serviços sem remover volumes; verificar retomada; desconectar apenas um número. Confirmar também login, CRM, pedidos, estoque, chamados, cashback e ponto na instalação que contém o módulo de ponto. Registrar resultados reais separadamente dos testes com simulação.
