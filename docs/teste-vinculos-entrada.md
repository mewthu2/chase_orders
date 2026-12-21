# Como testar os vínculos de uma nota de entrada

O piloto salva a seleção de variantes e a revisão em duas tabelas de simulação. Não grava custo, NCM, saldo, preço de venda nem dados do XML. As consultas e o cálculo rodam no HONEY. O piloto não agenda sincronização, não transmite NF-e e não altera a conferência de Log02 ou Log03.

## Preparação em ambiente de teste

1. Usar banco isolado com as migrações `20261221120000` e `20261221150000` e dados de teste. Habilitar **Editar** em **Logística → Notas Fiscais de Entrada** no perfil do operador. Quem só tem Ver ou Criar continua com as telas já existentes.
2. Preparar duas variantes do mesmo modelo. Deixar uma sem NCM e outra com NCM já preenchido. Usar dois XMLs de compra de datas diferentes e um terceiro de outro fornecedor com o mesmo código de produto.
3. Abrir **Logística → Notas Fiscais de Entrada → uma nota → Vincular produtos e simular custos**. O operador pode testar o vínculo até em uma entrada sem protocolo. Para incluí-la na comparação cronológica, é preciso XML de produção com protocolo de autorização da mesma chave, finalidade normal, data de emissão e indicação manual de compra. A checagem é local e não consulta a SEFAZ.

## Roteiro de conferência

| Ação | Resultado esperado |
|---|---|
| Clicar em **Vincular produtos e simular custos** na nota. | Cada linha sem decisão anterior recebe o vínculo **Automático · SKU idêntico** se o código original do XML (`cProd`) for igual a exatamente um SKU do HONEY. A prévia já inclui essas linhas. O botão funciona também para notas já importadas. |
| Testar códigos com variações de maiúsculas, espaços, acentos, separadores ou zeros à esquerda. | Qualquer diferença deixa a linha pendente. Código vazio, SKU duplicado e XML indisponível também exigem seleção manual. O sistema não usa EAN, descrição ou uma escolha anterior do fornecedor para fazer vínculos automáticos. |
| Reabrir a nota após rever, excluir ou desfazer um vínculo. | A escolha manual e as exclusões permanecem. Desfazer deixa o item pendente até o operador vinculá-lo ou excluí-lo da prévia. Abrir a mesma nota outra vez não duplica os vínculos nem reabre uma revisão concluída. |
| Buscar a variante pelo SKU ou por partes do nome, cor e tamanho. | A seleção mostra SKU, identificador, opções, foto quando disponível, custo atual e NCM. |
| Vincular duas linhas à mesma variante, com 10 unidades a R$ 40 e 30 a R$ 44. | O custo desta NF fica em R$ 43. A prévia usa a soma de quantidade × preço comercial unitário dividida pelo total de unidades. Não há rateio de outras despesas nem saldo anterior. |
| Alterar a segunda linha para outro tamanho. | Cada variante passa a ter seu próprio valor. Só o NCM vazio recebe sugestão de preenchimento. Divergência, código inválido ou ausente ficam sinalizados. |
| Marcar a opção de lembrar para um código diferente do SKU e abrir a próxima nota. | A sugestão aparece para o mesmo documento do fornecedor e código. Outros fornecedores não herdam o vínculo. A sugestão depende da seleção do operador. |
| Testar um código que corresponda a duas variantes. | A tela mostra o conflito. Uma linha agregando vários tamanhos deve ficar pendente até existir a divisão por variante. Não atribuir a grade inteira a um tamanho. |
| Revisar a nota mais recente e abrir uma anterior. | A data de emissão decide qual compra prevalece. Em caso de empate, conferir manualmente. A comparação considera apenas as compras incluídas nesta simulação, por variante, de todos os CNPJs compradores. |
| Desfazer ou trocar um vínculo após a revisão. | A revisão é reaberta. Valores da nota e do produto permanecem intactos. Uma aba desatualizada não pode confirmar o vínculo anterior. |
| Conferir o mesmo produto na tela de cadastro e na colocação. | Custo, NCM, XML e quantidades continuam iguais aos originais. A simulação não possui botão para aplicar no catálogo. |

## Validação técnica

Executar no ambiente de teste preparado do projeto, com dados sintéticos e integrações externas bloqueadas. Estes arquivos dispensam as fixtures globais.

```sh
RAILS_ENV=test bundle exec rails test test/controllers/stock_entry_previews_test.rb test/models/tiny/cost_import_test.rb
```

Os testes geram as amostras em memória. Confirmar com a equipe se o custo futuro deverá ser separado por CNPJ comprador, quais unidades precisam de conversão e se haverá rateio de descontos ou frete.

## Mudança futura da origem de custo

A importação periódica do Tiny 02 continua ativa por padrão. Manter a variável `TINY_02_COST_IMPORT_ENABLED` ausente durante o piloto, inclusive se a versão de prévia for publicada. Revisar uma simulação não confirma uma compra real.

1. Na versão que gravar o custo, prever a troca de origem entre rodadas da importação. Conferir que a versão ativa em produção contém a gravação por compra confirmada e que a função está habilitada. Manter o Tiny ativo se houver apenas simulação ou se o deploy falhar.
2. Assim que essa versão estiver ativa, antes de liberar as primeiras confirmações, aplicar `TINY_02_COST_IMPORT_ENABLED=false` no HONEY. A alteração de configuração do Heroku reinicia os processos. Aguardar a conclusão e conferir a versão ativa nos processos web e de fila.
3. Verificar a próxima rodada pelo registro “Importação periódica de custos do Tiny 02 desativada.” O bloqueio em `Tiny::Products.assert_cost` cobre a chamada direta de `UpdateProductsCostJob` e a chamada na listagem de produtos, inclusive via `SyncProductsSituationJob`. Manter os jobs de IDs, estoques e Shopify. A consulta pontual de `CreateNoteTinyJob` para produtos sem custo é separada e continua como está.
4. Se houver reversão da versão que grava o custo, conferir a origem ativa antes de retomar a importação. Remover a variável ou definir `true` restabelece a leitura periódica. Avaliar o impacto nos custos já gravados antes de reativá-la.
