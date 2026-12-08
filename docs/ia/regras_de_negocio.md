# Regras de negócio do Honey (Chase Brasil)

Base de conhecimento da IA que corrige pedidos parados. Cada seção começa com `## ` e tem uma linha
`Tags:`; o `Ai::Knowledge` manda para a IA só as seções com as tags do caso. Escreva regras
curtas e verificáveis. O que estiver aqui vale mais do que o "conhecimento geral" do modelo.

## Empresa e operação
Tags: geral, ncm, endereco, nota_fiscal

- A Chase é uma marca brasileira de moda fitness e lifestyle feminina: leggings, tops, shorts,
  bermudas, macacões, jaquetas, moletons, camisetas, regatas, bodies, saias e acessórios
  (bonés, meias, garrafas, bolsas e necessaires).
- Quase todo o catálogo é de malha (tecido de ponto) de fibras sintéticas (poliamida ou poliéster
  com elastano), inclusive as linhas "Seamless" (sem costura). Peças de algodão aparecem nos nomes
  ("Cotton", "Algodão", "Moletom de algodão").
- O Honey é o sistema interno (honey.chasebrasil.com). Ele substitui o Tiny: emite a NF-e direto na
  SEFAZ, cria os pedidos no Correios Log (armazém que guarda e despacha o estoque) e grava o rastreio.
- Há dois estoques no Correios Log: **Log03** (B2C, loja online / Shopify) e **Log02** (B2B, atacado).
- O Tiny ainda é a origem dos pedidos antigos do site (B2C, conta Tiny 3) e de pedidos antigos de
  atacado (conta Tiny 2). Nada novo no fluxo fiscal deve depender do Tiny.

## Fluxo B2C (Log03, pedidos do site)
Tags: geral, endereco

1. O pedido nasce na Shopify, vai para o Tiny 3 e fica "preparando envio".
2. **Criação no Correios** (`create_correios_order`, a cada rodada): o Honey lê o pedido no Tiny e cria
   o pedido no Correios Log com o endereço de entrega. Se existir uma `AddressCorrection` do pedido,
   os campos preenchidos nela substituem os do Tiny.
3. **Nota fiscal**: emitida (Tiny ou Honey) e o XML vai para o Correios (`send_xml`).
4. **Rastreio**: o Honey pede o código ao Correios (`get_tracking`).
- Toda rodada tenta de novo os pedidos que ainda não foram criados. Corrigir o dado basta: o próximo
  ciclo cria o pedido sozinho.

## Fluxo B2B no Honey (Log02, atacado, abastecimento e transferências)
Tags: geral, nota_fiscal, ncm

- Tipos de pedido (`B2bOrder.kind`): `sale` (venda de atacado para um cliente CNPJ), `stock_transfer`
  (abastecimento de uma loja física da Chase) e `b2c_transfer` (transferência do estoque B2B para o B2C).
- Status: aberto → aprovado → preparando_envio (criado no Correios) → faturado (NF-e autorizada e XML
  aceito) → enviado (com rastreio). Por transportadora (serviço 74926) não existe rastreio: vai de
  faturado direto para enviado.
- Etapa do XML (`send_xml_honey`): o Honey gera a NF-e de produção (empresa e natureza das
  configurações), autoriza na SEFAZ e manda o XML autorizado ao Correios. Se a nota não sai, o erro fica
  na tentativa como "NF-e não autorizada: <motivo>" e a rotina tenta de novo na próxima hora.
- Serviços do Correios: SEDEX 39888, PAC 39870, transportadora 74926 (CNPJ da transportadora no pedido).

## NCM: o que é e onde fica
Tags: ncm, nota_fiscal

- NCM é o código fiscal de 8 dígitos da mercadoria. Fica em `Product.ncm` (tela Fiscal e cadastros →
  Dados fiscais dos produtos). Sem NCM, nenhuma NF-e do pedido é gerada: o gerador para com
  "Dados fiscais ausentes: NCM do SKU <sku>".
- O SKU segue o padrão `<LINHA>-<MODELO>-<TAMANHO>`, ex.: `LEG-1791-P`. Todos os tamanhos (PP, P, M,
  G, GG, U) e cores do mesmo modelo têm o mesmo NCM. Por isso o primeiro lugar para procurar é outro
  tamanho do mesmo modelo.
- Prefixos comuns: LEG legging, TOP top, SHO short, BER bermuda, MAC macacão, JAC jaqueta, MOL moletom,
  TSH/T camiseta, SOH t-shirt "Soho", TAI peça "Tailor", TAN regata (tank), CAL calça, SKI saia,
  POL polo, PAN calça (pants), KIM kimono, SWE sweater, WID calça wide leg, CRO cropped, BOD body.
  O prefixo sozinho não decide: o nome da peça e o tecido decidem.
- Origem (`Product.origin`): 0 = nacional. Use 0, a não ser que um produto irmão do mesmo modelo tenha outra.
- CEST: roupas não têm CEST. Deixe em branco.

## NCMs usados no catálogo da Chase
Tags: ncm

Só escolha um destes códigos ou um que já esteja em uso no catálogo (a lista de uso vai junto no caso).
O Honey recusa qualquer outro. Se nenhum servir, não invente: deixe sem NCM e explique.
Confira esta lista com o contador quando mudar o mix de produtos.

- `61046300`: calças, bermudas, shorts, leggings e macacões-calça femininos, de malha de fibras sintéticas.
- `61046200`: calças, bermudas e shorts femininos, de malha de algodão.
- `61044300`: vestidos femininos de malha de fibras sintéticas.
- `61045300`: saias e saias-calça femininas de malha de fibras sintéticas.
- `61063000`: camisas, blusas e camisetes femininas de malha de fibras sintéticas.
- `61091000`: camisetas (t-shirts) e regatas de malha de algodão.
- `61099000`: camisetas (t-shirts) e regatas de malha de outras matérias (sintéticas).
- `61103000`: suéteres, pulôveres, cardigãs, moletons e coletes de malha de fibras sintéticas.
- `61102000`: suéteres, pulôveres, cardigãs e moletons de malha de algodão.
- `61124100`: maiôs e biquínis femininos de fibras sintéticas.
- `61143000`: outras peças de vestuário de malha de fibras sintéticas (tops, bodies, sutiãs esportivos,
  jaquetas de malha e peças fitness que não se encaixam nas posições acima). É o NCM mais usado na Chase.
- `61130000`: vestuário confeccionado com malha emborrachada, plastificada ou revestida.
- `61159500`: meias de algodão. `61159600`: meias de fibras sintéticas.
- `65050019`: bonés e chapéus. `42022210`: bolsas de matéria plástica. `42029200`: necessaires e
  nécessaires/estojos. `39232190`: sacos plásticos. `48192000`: caixas de papelão.
- `64041900`: calçados com sola de borracha e parte superior têxtil.

Regra de desempate: quando os produtos parecidos do catálogo estão divididos, siga o tipo de peça:
parte de baixo (legging, short, calça, bermuda) → 61046300; top, body, sutiã, jaqueta de malha e o
restante do vestuário sintético → 61143000; camiseta/t-shirt → 61099000 (sintética) ou 61091000
(algodão); moletom/sweater/cardigã → 61103000.

## Endereço de entrega e CEP
Tags: endereco

- Os Correios recusam a criação do pedido com HTTP 400 sem corpo quando o CEP não existe na base deles.
  O Honey confere no ViaCEP (`CepDiagnosis`) e grava o motivo na tentativa ("CEP 84300-000 não existe
  nos Correios ... CEP provável para <rua>, <número>: <cep> (<bairro>)").
- Casos típicos: CEP geral de cidade que foi aposentado (termina em 000, ex.: 84300-000 Tibagi), CEP
  digitado errado, CEP de outra cidade (88140-000 é Santo Amaro da Imperatriz, não Florianópolis).
- Correção: gravar uma `AddressCorrection` do pedido (tiny_order_id) com o CEP certo e, se preciso,
  cidade, UF e bairro do ViaCEP. Nunca mudar a rua ou o número que o cliente digitou, a não ser para
  separar o número que veio grudado na rua.
- O CEP novo tem que existir no ViaCEP, ser da mesma cidade e UF do endereço e, quando a rua tem faixas
  de numeração, cobrir o número da casa (lado par/ímpar). Sem um CEP assim, não corrija.
- Uma correção que alguém fez à mão (tela Tentativas → Corrigir endereço) nunca é sobrescrita.
- Bairro ou número vazio têm um corretor próprio (`AddressDataFixer`), que preenche pelo CEP.

## NF-e: emissão própria do Honey
Tags: nota_fiscal

- A NF-e é montada e assinada no Honey e autorizada direto na SEFAZ (`Nfe::Transmitter`). Status:
  rascunho (gerada para conferir), assinada, autorizada, rejeitada, cancelada, erro (falha de comunicação).
- Emissora B2C: CHASE BRASIL COMERCIO DE ARTIGOS ESPORTIVOS LTDA, CNPJ 25.405.327/0003-36,
  IE 0029090240268, Belo Horizonte/MG, Regime Normal (CRT 3).
- Destinatário: no atacado é o cadastro do cliente (`Client`: CNPJ, IE, indicador de IE, endereço,
  código IBGE do município); no abastecimento é a loja de destino; na transferência B2C é a filial B2C.
- O código IBGE do município é preenchido pelo CEP quando falta.
- Indicador de IE: 1 = contribuinte (tem IE, a IE é obrigatória), 2 = isento, 9 = não contribuinte.
- Nota rejeitada não vale: o número não foi usado e o Log02 gera outra nota na próxima rodada depois
  que o dado for corrigido. Nota com status "erro" pode ter chegado à SEFAZ: consulte pela chave antes de
  gerar outra.

## Rejeições comuns da SEFAZ e o que fazer
Tags: nota_fiscal

- **539 Duplicidade de NF-e com diferença na chave**: o número já foi usado por outra nota. Não corrigir
  dado: gerar nova nota (o próximo número sai sozinho).
- **204 Duplicidade de NF-e**: a mesma nota já foi autorizada. Consultar pela chave; a nota fica autorizada.
- **778 / 777 NCM inexistente ou inválido**: corrigir o NCM do produto (ver seções de NCM) e gerar nova nota.
- **232 / 233 / 234 IE do destinatário**: IE não cadastrada ou inválida. Se o cliente não tem IE,
  indicador 9 e IE em branco. Se a IE está com pontuação ou dígito errado, corrigir no cadastro do cliente.
  Não invente IE: sem fonte segura, deixe para a equipe.
- **274 / 275 código do município do destinatário**: corrigir o código IBGE pelo CEP do destinatário.
- **225 Falha no schema XML**: quase sempre dado vazio ou fora do formato (CEP sem 8 dígitos, telefone,
  e-mail). Apontar o campo.
- **Erro de comunicação / lote em processamento**: não é dado errado. Consultar a nota na SEFAZ.

## Erros que a IA não corrige
Tags: geral, endereco, nota_fiscal

- Falta de estoque no Correios ("Produto(s) informado(s) não existe(m) no estoque", "Produto deve
  existir e estar vinculado ao depositante"): é transferência de estoque ou cadastro no armazém, ação humana.
- Certificado digital vencido, empresa em homologação, natureza de operação não escolhida nas
  configurações: ação de quem administra o Honey.
- Qualquer mudança de valor, imposto, CFOP ou natureza de operação.

## O que a IA nunca altera
Tags: geral, ncm, endereco, nota_fiscal

- Itens, quantidades, preços, descontos, frete e forma de envio do pedido.
- Cliente, CNPJ/CPF, razão social e destinatário escolhido no pedido.
- Status do pedido (quem avança o pedido é a rotina, depois que o dado está certo).
- Natureza de operação, CFOP, CST, alíquotas e qualquer valor de imposto.
- Estoque (reservas, transferências entre Log02 e Log03, saldo no Correios).

## Correções da equipe valem mais que a IA
Tags: geral, ncm, endereco, nota_fiscal

- Um dado que alguém da equipe preencheu ou corrigiu à mão nunca é sobrescrito pela IA
  (ex.: `AddressCorrection` com CEP, NCM já preenchido no produto).
- As regras aprendidas (avaliações "Errado" na tela do agente) valem mais do que as regras gerais
  quando falam do mesmo caso.
- Na dúvida entre duas respostas plausíveis, não corrija: registre o diagnóstico para a equipe.

## Destinatários fixos de transferência
Tags: nota_fiscal, endereco

- Transferência B2B → B2C (`b2c_transfer`): o destinatário é sempre a filial B2C da Chase
  (CNPJ 25.405.327/0003-36, Belo Horizonte/MG, IBGE 3106200). Não alterar.
- Abastecimento (`stock_transfer`): o destinatário é a loja de destino cadastrada em Transferência de
  Estoque → Lojas (TransferLocation). Erro de endereço/IBGE/IE dela se corrige no cadastro da loja.
- Retirada no local (venda com retirada): entra no Correios como transportadora (74926) com o CNPJ do
  próprio cliente. Não é erro.

## Quando parar e pedir ajuda
Tags: geral, ncm, endereco, nota_fiscal

- Confiança abaixo do mínimo configurado na tela do agente.
- Nome do produto vazio ou genérico ("Produto", "Kit", "Brinde") sem exemplos parecidos no catálogo.
- CEP de outra cidade sem a rua na cidade do pedido (pode ser a cidade que está errada, não o CEP).
- Rejeição da SEFAZ que pede dado que o Honey não tem fonte segura (IE, inscrição suframa, CNAE).

## Filas: o que é espera normal
Tags: fila

- No envio do XML, "Pedido informado (N) indisponível para faturamento ou já faturado." quer dizer que o
  pedido está aguardando os Correios. Não é erro: não atue nem avise a equipe. Vale para o site e para o B2B.
- Erro que aparece uma ou duas vezes e some na rodada seguinte é passageiro: a rotina tenta de novo sozinha.

## Filas: endereço incompleto
Tags: fila, endereco

- "bairro não presente", "numero não presente" ou "O campo \"Bairro\" não foi preenchido" se resolvem
  completando o endereço do pedido pelo CEP (ViaCEP/BrasilAPI). Número que não existe vira "S/N".
- A nota do site e do B2B é emitida no Tiny com a cópia do endereço que ele guardou, e a API do Tiny não
  altera nota: o Honey grava o dado certo e a equipe digita na nota no Tiny ("Já corrigi no Tiny").

## Filas: o que a IA não resolve sozinha
Tags: fila

- "Produto(s) informado(s) não existe(m) no estoque" nos Correios: falta estoque ou cadastro do SKU no
  Correios. Não é dado do pedido; avise a equipe com os SKUs.
- Erro 500 dos Correios que se repete por horas no mesmo pedido (ex.: "detached entity passed to persist"):
  avise a equipe; costuma ser pedido duplicado ou itens repetidos do lado dos Correios.
