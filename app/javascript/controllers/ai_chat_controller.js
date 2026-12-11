import { Controller } from "@hotwired/stimulus"

// Chat com um agente (no card dele em Geral › Agentes): envia a pergunta, mostra o "digitando…" enquanto o job
// consulta e responde, e coloca a resposta, que o servidor devolve já em HTML. "Minimizar" recolhe a conversa; a
// escolha fica guardada neste navegador, por agente.
export default class extends Controller {
  static targets = ["log", "form", "input", "send", "body", "toggle", "count"]
  static values = { url: String, key: String, wait: { type: Number, default: 120000 } }

  connect() {
    this.minimize(this.stored() === "1", false)
    this.scroll()
  }

  toggle() {
    this.minimize(!this.element.classList.contains("is-min"), true)
  }

  minimize(min, remember) {
    this.element.classList.toggle("is-min", min)
    if (this.hasBodyTarget) this.bodyTarget.hidden = min
    if (this.hasToggleTarget) {
      this.toggleTarget.setAttribute("aria-expanded", String(!min))
      this.toggleTarget.dataset.tip = min ? "Abrir a conversa" : "Minimizar a conversa"
      this.toggleTarget.querySelector("i").className = `fas fa-chevron-${min ? "down" : "up"}`
      this.toggleTarget.querySelector("span").textContent = min ? "Abrir" : "Minimizar"
    }
    if (this.hasCountTarget) {
      const total = this.logTarget.querySelectorAll(".ai-chat-msg:not(.is-typing)").length
      this.countTarget.textContent = total ? `${total} mensage${total === 1 ? "m" : "ns"}` : ""
      this.countTarget.hidden = !min || !total
    }
    if (remember) {
      try { localStorage.setItem(this.storageKey, min ? "1" : "0") } catch (_) { /* sem localStorage */ }
    }
    if (!min) this.scroll()
  }

  stored() {
    try { return localStorage.getItem(this.storageKey) } catch (_) { return null }
  }

  get storageKey() {
    return `honey:ai-chat:min:${this.keyValue || "agente"}`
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
      const html = await this.wait(data.poll, typing)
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

  // O job responde em segundo plano (consulta Tiny, Shopify, Correios): pergunta a cada 1,5s, pelo tempo do agente
  // (2 minutos; o de estoque varre o Correios inteiro e espera mais). Enquanto a tarefa anda (plano em passos ou
  // esperando aprovação), mostra o andamento no lugar do "digitando…" e continua esperando (até 1 hora).
  async wait(url, typing) {
    const started = Date.now()
    let open = false
    while (Date.now() - started < (open ? 3600000 : this.waitValue)) {
      await new Promise((resolve) => setTimeout(resolve, 1500))
      try {
        const response = await fetch(url, { headers: { "Accept": "application/json" } })
        const data = await response.json()
        if (data.done) return data.html
        open = Boolean(data.open)
        if (data.progress && typing) this.progress(typing, data.progress)
      } catch (_) { /* tenta de novo */ }
    }
    return null
  }

  progress(typing, html) {
    let box = typing.querySelector(".ai-chat-run")
    if (!box) {
      box = document.createElement("div")
      box.className = "ai-chat-run"
      typing.querySelector(".ai-chat-bubble").appendChild(box)
    }
    if (box.dataset.html === html) return
    box.dataset.html = html
    box.innerHTML = html
    this.scroll()
  }

  // Aprovar / Recusar a ação que a tarefa pediu, sem sair do chat.
  async decide(event) {
    event.preventDefault()
    const form = event.target
    form.querySelectorAll("button").forEach((b) => { b.disabled = true })
    try {
      const token = document.querySelector("meta[name='csrf-token']")?.content
      const response = await fetch(form.action, { method: "POST", headers: { "Accept": "application/json", "X-CSRF-Token": token } })
      const data = await response.json().catch(() => ({}))
      const box = form.closest(".ai-run-approval")
      if (box) box.innerHTML = response.ok ? '<i class="fas fa-spinner fa-spin"></i><div><b>Certo, seguindo…</b></div>' : `<div>${data.error || "Não consegui registrar."}</div>`
    } catch (_) {
      form.querySelectorAll("button").forEach((b) => { b.disabled = false })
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
      `<div class="ai-chat-bubble"><span class="ai-chat-dots"><i></i><i></i><i></i></span><small>${this.keyValue === "estoque" ? "consultando o estoque no Correios e no Honey… (o estoque inteiro leva 1 a 2 minutos)" : "consultando Honey, Tiny, Shopify e Correios…"}</small></div>`
    this.logTarget.appendChild(wrap)
    this.scroll()
    return wrap
  }

  scroll() {
    this.logTarget.scrollTop = this.logTarget.scrollHeight
  }
}
