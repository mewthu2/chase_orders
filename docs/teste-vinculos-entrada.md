# Como testar os vínculos de uma nota de entrada

O piloto salva a seleção de variantes e a revisão em duas tabelas de simulação. Não grava custo, NCM, saldo, preço de venda nem dados do XML. As consultas e o cálculo rodam no HONEY. O piloto não agenda sincronização, não transmite NF-e e não altera a conferência de Log02 ou Log03.

## Preparação em ambiente de teste

1. Usar banco isolado com a migração `20261221120000` e dados de teste. Habilitar **Editar** em **Logística → Notas Fiscais de Entrada** no perfil do operador. Quem só tem Ver ou Criar continua com as telas já existentes.
2. Preparar duas variantes do mesmo modelo. Deixar uma sem NCM e outra com NCM já preenchido. Usar dois XMLs de compra de datas diferentes e um terceiro de outro fornecedor com o mesmo código de produto.
3. Abrir **Logística → Notas Fiscais de Entrada → uma nota → Vincular produtos e simular custos**. O operador pode testar o vínculo até em uma entrada sem protocolo. Para incluí-la na comparação cronológica, é preciso XML de produção com protocolo de autorização da mesma chave, finalidade normal, data de emissão e indicação manual de compra. A checagem é local e não consulta a SEFAZ.

## Roteiro de conferência

| Ação | Resultado esperado |
|---|---|
| Buscar a variante pelo SKU ou por partes do nome, cor e tamanho. | A seleção mostra SKU, identificador, opções, foto quando disponível, custo atual e NCM. |
| Vincular duas linhas à mesma variante, com 10 unidades a R$ 40 e 30 a R$ 44. | O custo desta NF fica em R$ 43. A prévia usa a soma de quantidade × preço comercial unitário dividida pelo total de unidades. Não há rateio de outras despesas nem saldo anterior. |
| Alterar a segunda linha para outro tamanho. | Cada variante passa a ter seu próprio valor. Só o NCM vazio recebe sugestão de preenchimento. Divergência, código inválido ou ausente ficam sinalizados. |
| Marcar a opção de lembrar e abrir a próxima nota. | A sugestão aparece para o mesmo documento do fornecedor e código. Outros fornecedores não herdam o vínculo. O SKU exato também pode aparecer como sugestão. O operador precisa selecionar a variante. |
| Testar um código que corresponda a duas variantes. | A tela mostra o conflito. Uma linha agregando vários tamanhos deve ficar pendente até existir a divisão por variante. Não atribuir a grade inteira a um tamanho. |
| Revisar a nota mais recente e abrir uma anterior. | A data de emissão decide qual compra prevalece. Em caso de empate, conferir manualmente. A comparação considera apenas as compras incluídas nesta simulação, por variante, de todos os CNPJs compradores. |
| Desfazer ou trocar um vínculo após a revisão. | A revisão é reaberta. Valores da nota e do produto permanecem intactos. Uma aba desatualizada não pode confirmar o vínculo anterior. |
| Conferir o mesmo produto na tela de cadastro e na colocação. | Custo, NCM, XML e quantidades continuam iguais aos originais. A simulação não possui botão para aplicar no catálogo. |

## Validação técnica

Executar no ambiente de teste preparado do projeto, com dados sintéticos e integrações externas bloqueadas.

```sh
RAILS_ENV=test bundle exec rails test test/controllers/stock_entry_previews_test.rb test/controllers/stock_placements_test.rb test/services/nfe/placement_generator_test.rb test/models/screen_test.rb
```

Os testes geram as amostras em memória. Confirmar com a equipe se o custo futuro deverá ser separado por CNPJ comprador, quais unidades precisam de conversão e se haverá rateio de descontos ou frete. Antes da gravação real, revisar os agendamentos de `UpdateProductsCostJob`, os demais escritores de custo e a publicação para a Shopify. Este piloto não desliga o Tiny 02.
