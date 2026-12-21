# Conferir e confirmar uma NF-e de compra

Em **Logística → Notas Fiscais de Entrada**, abra a nota e selecione **Vincular produtos e conferir custos**. É necessário ter **Editar** na tela. A importação do XML, o vínculo e a prévia continuam sem efeito sobre os produtos. A compra só muda o cadastro quando o operador marca a declaração e clica em **Confirmar entrada e atualizar produtos**. As revisões do piloto precisam de confirmação explícita.

## Como o HONEY decide

- O código original do fornecedor precisa coincidir com um único SKU para criar o vínculo automático. Qualquer diferença ou duplicidade exige seleção manual. Sugestões memorizadas não substituem essa escolha. Desfazer mantém o item pendente. Uma linha que reúne vários tamanhos deve ficar pendente até ser possível separá-la.
- O HONEY verifica localmente a chave, o protocolo de autorização, o ambiente de produção, a finalidade normal e a data de emissão do XML. O operador atesta que a operação é uma compra válida. A confirmação não faz consulta à SEFAZ e não detecta cancelamento posterior do fornecedor.
- O custo de cada variante vem da compra confirmada de emissão mais recente, considerando todos os CNPJs compradores. Importar ou confirmar uma nota antiga depois não faz seu preço prevalecer. Se as duas emissões mais recentes de um produto tiverem data e hora idênticas, a confirmação fica bloqueada para conferência.
- Dentro de uma nota o custo é a soma de quantidade vezes preço comercial unitário, dividida pela quantidade total da variante, com até seis casas decimais. O cálculo não utiliza saldo anterior nem rateio de despesas. Por exemplo, 10 peças a R$ 40 e 30 a R$ 44 resultam em R$ 43 por peça.
- O NCM só é preenchido quando o produto estiver sem NCM e as linhas vinculadas tiverem o mesmo código de oito dígitos, diferente de 00000000. Um código divergente ou inválido aparece na prévia. O custo válido ainda pode ser atualizado. Mesmo uma NF anterior pode preencher o NCM ausente.
- A confirmação não altera preço de venda, XML, estoque, colocação no Log02 ou Log03, nem notas fiscais emitidas. Ela não transmite documentos e não dispara sincronizações externas.

## Como testar sem usar o cadastro real

Usar MySQL de teste com as migrações aplicadas e integrações externas bloqueadas.

| Ação | Resultado esperado |
|---|---|
| Abrir uma nota já importada e comparar os códigos do XML com o catálogo. | Um único SKU idêntico recebe o vínculo. Verificar também maiúsculas, espaços, acentos, zeros e códigos repetidos. |
| Vincular uma variante manualmente e marcar outra linha fora do catálogo com motivo. | A seleção fica salva. A linha excluída não entra no cálculo. O cadastro permanece intacto até a confirmação. |
| Tentar confirmar com vínculos pendentes, aba desatualizada, preços inválidos, unidades incompatíveis ou sem permissão. | Nenhum produto ou confirmação parcial é gravado. |
| Conferir uma nota com uma variante repetida e outra com NCM já cadastrado. | Os totais da prévia correspondem aos produtos que mudarão. A confirmação guarda o operador, o horário, os valores anteriores e os resultantes. O NCM existente é preservado. |
| Confirmar uma compra antiga depois de outra mais recente. | O histórico indica a nota que prevaleceu. O custo não retrocede, mesmo se a compra mais recente não tiver alterado o preço à época. |
| Reenviar a confirmação ou abrir a entrada em outra aba. | Há um único histórico. Use **Ver confirmação e histórico** para consultá-lo. A nota confirmada não aceita novos vínculos, alterações ou exclusão. |
| Simular falha no segundo de dois produtos. | Toda a gravação é revertida, inclusive o histórico do primeiro produto. |

```sh
RAILS_ENV=test bundle exec rails test test/controllers/stock_entry_previews_test.rb test/models/tiny/cost_import_test.rb
```

## Origem dos custos

Manter `TINY_02_COST_IMPORT_ENABLED=false`. A nova versão também desativa a importação de custos se a variável estiver ausente. O bloqueio em `Tiny::Products.assert_cost` cobre a atualização em lote e a listagem de IDs. A consulta pontual de `CreateNoteTinyJob` pode usar um preço temporário na emissão de um produto sem custo, sem salvá-lo no catálogo com a importação desligada. Estoques, IDs, consultas fiscais e o envio de custos à Shopify têm fluxos próprios.

A configuração explícita `true` volta a permitir que o Tiny substitua os custos do HONEY. Ela não é necessária para a confirmação de compras. As migrações não convertem as simulações antigas nem alteram produtos. Reverter o código não reverte custos e NCMs já confirmados. Preservar o histórico e verificar cada alteração antes de qualquer correção.
