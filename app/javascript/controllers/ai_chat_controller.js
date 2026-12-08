import { Controller } from "@hotwired/stimulus"

// Chat com o Agente de Completude de Pedidos (ADM › Agentes): envia a pergunta, mostra o "digitando…" e
// troca pela resposta que o servidor devolve já em HTML.
export default class extends Controller {
  static targets = ["log", "form", "input", "send", "hello"]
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
    if (this.hasHelloTarget) this.helloTarget.remove()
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
      typing.remove()
      if (response.ok && data.html) {
        mine.remove()
        this.logTarget.insertAdjacentHTML("beforeend", data.html)
      } else {
        this.bubble("agent", data.error || "Não consegui responder agora. Tente de novo em instantes.")
      }
    } catch (_) {
      typing.remove()
      this.bubble("agent", "Sem conexão com o Honey. Tente de novo em instantes.")
    } finally {
      this.busy = false
      this.sendTarget.disabled = false
      this.inputTarget.focus()
      this.scroll()
    }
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
      '<div class="ai-chat-bubble"><span class="ai-chat-dots"><i></i><i></i><i></i></span><small>olhando os pedidos…</small></div>'
    this.logTarget.appendChild(wrap)
    this.scroll()
    return wrap
  }

  scroll() {
    this.logTarget.scrollTop = this.logTarget.scrollHeight
  }
}
