import { Controller } from "@hotwired/stimulus"

// Linha de tabela clicável: <tr data-controller="row-link" data-row-link-url-value="..." data-action="click->row-link#open">.
// Cliques em links, botões e campos dentro da linha seguem o comportamento deles; Ctrl/Cmd ou botão do meio abre em nova aba.
export default class extends Controller {
  static values = { url: String }

  connect() {
    this.element.classList.add("is-row-link")
    this.onAux = (e) => { if (e.button === 1 && !this.ignored(e)) { e.preventDefault(); window.open(this.urlValue, "_blank") } }
    this.element.addEventListener("auxclick", this.onAux)
  }

  disconnect() {
    this.element.removeEventListener("auxclick", this.onAux)
  }

  open(event) {
    if (this.ignored(event) || window.getSelection().toString()) return
    if (event.metaKey || event.ctrlKey) window.open(this.urlValue, "_blank")
    else window.location.href = this.urlValue
  }

  ignored(event) {
    return event.target.closest("a, button, input, select, textarea, label, form, [data-tip-click]")
  }
}
