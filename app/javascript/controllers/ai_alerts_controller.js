import { Controller } from "@hotwired/stimulus"

// Sino dos avisos do Agente de Completude de Pedidos. Os avisos chegam pelo WebSocket (turbo_stream_from):
// o toast aparece sozinho, o item entra no topo da lista e o contador é trocado. Abrir o sino marca tudo como lido.
export default class extends Controller {
  static targets = ["button", "panel"]
  static values = { readUrl: String }

  connect() {
    this.list = this.element.querySelector("#aiAlertList")
    this.empty = this.element.querySelector(".ai-alert-empty")
    this.observer = new MutationObserver(() => this.refreshEmpty())
    if (this.list) this.observer.observe(this.list, { childList: true })
    this.outside = (e) => { if (!this.element.contains(e.target)) this.close() }
    this.escape = (e) => { if (e.key === "Escape") this.close() }
    // Toasts que chegam pelo WebSocket: o script dos avisos da página só cuida dos que já vieram no HTML.
    this.toastClose = (e) => {
      const btn = e.target.closest("[data-ai-alert-toast] [data-toast-close]")
      if (!btn) return
      const toast = btn.closest(".toast")
      toast.classList.add("is-leaving")
      setTimeout(() => toast.remove(), 320)
    }
    document.addEventListener("click", this.toastClose)
  }

  disconnect() {
    this.observer?.disconnect()
    document.removeEventListener("click", this.toastClose)
    this.close()
  }

  toggle() {
    this.panelTarget.hidden ? this.open() : this.close()
  }

  open() {
    this.panelTarget.hidden = false
    this.buttonTarget.setAttribute("aria-expanded", "true")
    document.addEventListener("click", this.outside)
    document.addEventListener("keydown", this.escape)
    this.markRead()
  }

  close() {
    if (!this.hasPanelTarget || this.panelTarget.hidden) return
    this.panelTarget.hidden = true
    this.buttonTarget.setAttribute("aria-expanded", "false")
    document.removeEventListener("click", this.outside)
    document.removeEventListener("keydown", this.escape)
    this.list?.querySelectorAll(".is-unread").forEach((el) => el.classList.remove("is-unread"))
  }

  markRead() {
    const count = document.getElementById("aiAlertCount")
    if (!count || count.hidden) return
    const token = document.querySelector("meta[name='csrf-token']")?.content
    fetch(this.readUrlValue, { method: "POST", headers: { "X-CSRF-Token": token, "Accept": "text/plain" }, credentials: "same-origin" })
      .then((r) => { if (r.ok) { count.hidden = true; count.textContent = "0" } })
      .catch(() => {})
  }

  refreshEmpty() {
    if (this.empty) this.empty.hidden = this.list.children.length > 0
  }
}
