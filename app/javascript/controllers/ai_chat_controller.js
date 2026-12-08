import { Controller } from "@hotwired/stimulus"

// Chat com um agente (no card dele em Geral › Agentes): envia a pergunta, mostra o "digitando…" enquanto o job
// consulta e responde, e coloca a resposta, que o servidor devolve já em HTML.
export default class extends Controller {
  static targets = ["log", "form", "input", "send"]
  static values = { url: String }

  connect() {
    this.scroll()
  }

  key(event) {
    if (event.key === "Enter" && !event.shiftKey && !event.isComposing) {
      event.preventDefault()
      this.formTarget.requestSubmit()
    }
  }

  grow() {
    const el = this.inputTarget
    el.style.height = "auto"
    el.style.height = `${Math.min(el.scrollHeight, 160)}px`
  }

  suggest(event) {
    this.inputTarget.value = event.currentTarget.dataset.question
    this.formTarget.requestSubmit()
  }

  async send(event) {
    event.preventDefault()
    const question = this.inputTarget.value.trim()
    if (!question || this.busy) return

    this.busy = true
    this.sendTarget.disabled = true
    this.logTarget.classList.remove("is-empty")
    const mine = this.bubble("me", question)
    const typing = this.typing()
    this.inputTarget.value = ""
    this.grow()

    try {
      const token = document.querySelector("meta[name='csrf-token']")?.content
      const response = await fetch(this.urlValue, {
        method: "POST",
        headers: { "Content-Type": "application/json", "Accept": "application/json", "X-CSRF-Token": token },
        body: JSON.stringify({ question })
      })
      const data = await response.json().catch(() => ({}))
      if (!response.ok || !data.poll) throw new Error(data.error || "Não consegui enviar a pergunta.")

      mine.insertAdjacentHTML("afterend", data.html)
      mine.remove()
      const html = await this.wait(data.poll)
      typing.remove()
      if (html) {
        this.logTarget.insertAdjacentHTML("beforeend", html)
      } else {
        this.bubble("agent", "Ainda estou consultando. A resposta aparece aqui quando você atualizar a página.")
      }
    } catch (error) {
      typing.remove()
      this.bubble("agent", error.message || "Sem conexão com o Honey. Tente de novo em instantes.")
    } finally {
      this.busy = false
      this.sendTarget.disabled = false
      this.inputTarget.focus()
      this.scroll()
    }
  }

  // O job responde em segundo plano (consulta Tiny, Shopify, Correios): pergunta a cada 1,5s, por até 2 minutos.
  async wait(url) {
    const started = Date.now()
    while (Date.now() - started < 120000) {
      await new Promise((resolve) => setTimeout(resolve, 1500))
      try {
        const response = await fetch(url, { headers: { "Accept": "application/json" } })
        const data = await response.json()
        if (data.done) return data.html
      } catch (_) { /* tenta de novo */ }
    }
    return null
  }

  bubble(who, text) {
    const wrap = document.createElement("div")
    wrap.className = `ai-chat-msg is-${who}`
    if (who === "agent") wrap.innerHTML = '<span class="ai-chat-ava"><i class="fas fa-robot"></i></span>'
    const body = document.createElement("div")
    body.className = "ai-chat-bubble"
    const p = document.createElement("p")
    p.textContent = text
    body.appendChild(p)
    wrap.appendChild(body)
    this.logTarget.appendChild(wrap)
    this.scroll()
    return wrap
  }

  typing() {
    const wrap = document.createElement("div")
    wrap.className = "ai-chat-msg is-agent is-typing"
    wrap.innerHTML = '<span class="ai-chat-ava"><i class="fas fa-robot"></i></span>' +
      '<div class="ai-chat-bubble"><span class="ai-chat-dots"><i></i><i></i><i></i></span><small>consultando Honey, Tiny, Shopify e Correios…</small></div>'
    this.logTarget.appendChild(wrap)
    this.scroll()
    return wrap
  }

  scroll() {
    this.logTarget.scrollTop = this.logTarget.scrollHeight
  }
}
