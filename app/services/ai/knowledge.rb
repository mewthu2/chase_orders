module Ai
  # A base de conhecimento (RAG) do agente: as regras ativas da tela ADM › Agentes › Regras e configurações
  # (AiRule), filtradas pela área do caso, mais as instruções gerais da configuração. As regras iniciais vieram
  # de docs/ia/regras_de_negocio.md; as aprendidas nascem das avaliações "Errado" da equipe.
  module Knowledge
    module_function

    def for(*areas)
      rules = AiRule.for_areas(*areas)
      text = rules.map { |r| "### #{r.learned? ? 'Aprendido com a equipe: ' : ''}#{r.title}\n#{r.body.strip}" }.join("\n\n")
      instructions = AiAgentSetting.current.instructions.to_s.strip
      instructions.present? ? "### Instruções gerais da equipe\n#{instructions}\n\n#{text}" : text
    end

    # NCMs que a IA pode escolher: os citados entre crases (`61143000`) nas regras ativas de NCM.
    def reference_ncms
      AiRule.for_areas(:ncm).flat_map { |r| r.body.scan(/`(\d{8})`/).flatten }.uniq
    end
  end
end
