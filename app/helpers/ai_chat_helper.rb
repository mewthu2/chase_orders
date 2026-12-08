# Formata a resposta do agente no chat: escapa o texto e entende só **negrito** e listas com "- " ou "• ".
module AiChatHelper
  def ai_chat_format(text)
    blocks = text.to_s.strip.split(/\n{2,}/).map do |block|
      lines = block.split("\n").map(&:rstrip).reject(&:blank?)
      if lines.any? && lines.all? { |l| l.match?(/\A\s*(?:[-•*]|\d+[.)])\s+/) }
        items = lines.map { |l| content_tag(:li, ai_chat_inline(l.sub(/\A\s*(?:[-•*]|\d+[.)])\s+/, ''))) }
        content_tag(lines.first.match?(/\A\s*\d/) ? :ol : :ul, safe_join(items))
      else
        parts = lines.chunk_while { |a, b| !b.match?(/\A\s*[-•*]\s+/) || a.match?(/\A\s*[-•*]\s+/) }.map do |chunk|
          if chunk.all? { |l| l.match?(/\A\s*[-•*]\s+/) }
            content_tag(:ul, safe_join(chunk.map { |l| content_tag(:li, ai_chat_inline(l.sub(/\A\s*[-•*]\s+/, ''))) }))
          else
            content_tag(:p, safe_join(chunk.map { |l| ai_chat_inline(l) }, tag.br))
          end
        end
        safe_join(parts)
      end
    end
    safe_join(blocks)
  end

  private

  def ai_chat_inline(text)
    ERB::Util.html_escape(text).to_str.gsub(/\*\*(.+?)\*\*/) { "<strong>#{Regexp.last_match(1)}</strong>" }.html_safe
  end
end
