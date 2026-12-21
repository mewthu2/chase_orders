# Devolução ao Fornecedor

## Como usar

1. Em **Logística → Devolução ao Fornecedor**, busque por NF, chave, fornecedor, CNPJ, SKU, EAN ou descrição. Também é possível clicar em **Devolver ao fornecedor** na própria entrada.
2. Confira o fornecedor, a série e o ambiente. Em **Produção**, a emissão tem valor fiscal. Confira no Tiny se já houve devoluções dessa entrada. O saldo da tela considera apenas o histórico do HONEY naquele ambiente.
3. Escolha o motivo e quem paga o frete da devolução. O motivo e o detalhe saem na nota. Quando houver uma única natureza compatível, ela já vem selecionada.
4. Preencha só as quantidades a devolver. **Devolver todo o saldo** preenche todas as linhas e limpa a busca, inclusive se havia filtro. O mesmo código em duas linhas pode ter preços diferentes.
5. Clique em **Gerar rascunho**. Ele reserva as quantidades e um número fiscal. Confira os itens, o DANFE, a referência, o frete e os impostos. É possível descartar um rascunho para refazer a seleção.
6. Clique em **Emitir na SEFAZ** e confirme. Confira a autorização antes de usar o documento. Se faltar resposta, use **Consultar SEFAZ**. Não gere uma segunda nota para a mesma devolução. Cancelamentos de notas autorizadas seguem pela tela fiscal.

## Preparação

- Aplicar a migração `20261221190000`. Configurar as permissões da nova tela no perfil. **Ver** permite consultar entradas da 0002 e seu histórico, **Criar** gera rascunhos, **Excluir** descarta rascunhos, **Exportar** baixa DANFE e XML, **Executar** permite emitir e consultar. As permissões existentes do painel fiscal continuam valendo lá.
- Usar o cadastro de empresa da 0002 com certificado válido. Conferir a série, o próximo número do ambiente e a coordenação com outros emissores que usam a mesma série.
- Em **Empresas → Naturezas de operação**, criar e vincular à 0002 uma natureza ativa de finalidade **4 · Devolução**, com tributação compatível. O atalho no painel preenche a empresa, o tipo Outra e a finalidade. A equipe fiscal define CFOP e tributação antes de salvar. O fluxo aceita 5.201/6.201 e 5.202/6.202 conforme a destinação e a UF. As exceções da natureza também são consideradas.
- Homologar com exemplos representativos dos fornecedores antes da produção. Comparar com o XML da compra e com uma devolução equivalente do Tiny, inclusive o enquadramento de PIS, COFINS, IBS e CBS configurado na natureza.

## Limites e conferências

- Uma entrada por devolução. A referência única vai no cabeçalho em `ide/NFref/refNFe`. O destinatário vem do emitente do XML. É necessário XML de NF-e modelo 55 de saída normal do fornecedor, emitido em produção para a 0002, com protocolo de autorização da mesma chave. A conferência é local. Ela não consulta cancelamentos posteriores na SEFAZ.
- A devolução mantém unidade comercial, preço e linha de origem. Frete da compra, desconto, seguro e demais despesas são proporcionais. O responsável pelo transporte da devolução é escolhido separadamente. No ICMS 00, a base e o valor são rateados com a alíquota original. A última parcela recebe o restante dos centavos. Os demais tributos seguem o emissor e a natureza do HONEY.
- O fluxo cobre compra comum de fornecedor com CNPJ e IE, CFOP de venda nas faixas 5.101–5.123 ou 6.101–6.123 e unidades comercial e tributável equivalentes. Transferências entre filiais ficam fora. Em caso de tributação não suportada, como IPI a devolver, substituição tributária ou FCP destacado, a geração é interrompida e identifica a linha. Encaminhe ao fiscal. Não altere o XML original para contornar a validação.
- Rascunhos, notas assinadas, autorizadas e com erro de comunicação consomem saldo. Rejeições definitivas e cancelamentos liberam saldo. O histórico permanece ligado à compra. As devoluções não acionam o agente automático de correção.
- Não há baixa de estoque, alteração de custos, mudança na colocação do Log02/Log03, lançamento financeiro ou sincronização com o Tiny. A expedição física e o acerto com o fornecedor continuam separados.

## Referências consultadas

O fluxo de [devolução de compra do ERP Olist/Tiny](https://ajuda.olist.com/duvidas/o-que-e-e-como-emitir-uma-nota-fiscal-de-devolucao) orientou a seleção da entrada, da natureza e das quantidades. A [NT 2025.002-RTC, versão 1.61](https://www.nfe.fazenda.gov.br/portaL/exibirArquivo.aspx?AspxAutoDetectCookieSupport=1&conteudo=YtdheW9Fohk%3D#page=6) prevê a referência única no cabeçalho. A [consulta da SEFAZ-SP sobre devolução parcial](https://legislacao.fazenda.sp.gov.br/Paginas/RC23156_2021.aspx) serviu como referência para conferir o ICMS de origem. A tributação aplicável à 0002 e a cada operação deve ser validada pelo responsável fiscal.

## Testes

Com banco de testes descartável e dependências do HONEY disponíveis, execute `RAILS_ENV=test bundle exec rails test test/controllers/supplier_returns_test.rb`. Os dados e o certificado são de teste. As respostas de autorização e consulta são simuladas.
