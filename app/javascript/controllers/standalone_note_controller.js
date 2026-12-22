import { Controller } from "@hotwired/stimulus"
import { getJSON } from "lib/http"

const MONEY = new Intl.NumberFormat("pt-BR", { style: "currency", currency: "BRL" })

// "1.234,56", "1234,56" e "1234.56" viram número.
function number(value) {
  let text = String(value ?? "").trim()
  if (text.includes(",")) text = text.replace(/\./g, "").replace(",", ".")
  const parsed = Number(text)
  return Number.isFinite(parsed) ? parsed : 0
}

const digits = (value) => String(value ?? "").replace(/\D/g, "")

function decimalText(value, max = 4) {
  const parsed = number(value)
  return parsed ? parsed.toLocaleString("pt-BR", { useGrouping: false, maximumFractionDigits: max }) : ""
}

function element(tag, className, text) {
  const el = document.createElement(tag)
  if (className) el.className = className
  if (text !== undefined) el.textContent = text
  return el
}

// Nova nota avulsa: naturezas da empresa escolhida, destino, produtos e, na devolução, a nota de entrada pela chave.
// Todo texto que vem do servidor entra por textContent/value.
export default class extends Controller {
  static targets = [
    "company", "nature", "natureHint", "returnBox", "key", "keyCount", "keyMessage", "supplier", "recipientBox", "mode",
    "internalBox", "externalBox", "destination", "recipientSearch", "recipientResults", "productTools", "productSearch",
    "productResults", "pasteBox", "paste", "returnTools", "productMessage", "table", "items", "empty", "paymentBox",
    "total", "pieces", "submit"
  ]

  static values = {
    natures: Object, items: Array, nature: String, replaces: String, entryUrl: String, productsUrl: String,
    recipientsUrl: String, zipUrl: String, returnNatureUrl: String
  }

  connect() {
    this.index = 0
    this.entry = null
    this.saved = this.itemsValue
    this.fillNatures(this.natureValue)
    this.modeChanged()
    if (!this.isReturn) {
      this.saved.forEach((item) => this.addRow(item))
      this.saved = []
    }
    this.refresh()
    this.closePops = (event) => {
      if (event.target.closest(".pg-pick")) return
      this.recipientResultsTarget.hidden = true
      this.productResultsTarget.hidden = true
    }
    document.addEventListener("click", this.closePops)
  }

  disconnect() {
    document.removeEventListener("click", this.closePops)
    clearTimeout(this.timer)
  }

  // ===== Empresa e natureza =====
  get currentNature() {
    return (this.naturesValue[this.companyTarget.value] || []).find((n) => String(n.id) === this.natureTarget.value)
  }

  get isReturn() {
    return Boolean(this.currentNature?.return)
  }

  companyChanged() {
    this.fillNatures(this.natureTarget.value)
  }

  fillNatures(selected) {
    const list = this.naturesValue[this.companyTarget.value] || []
    const blank = new Option(this.companyTarget.value ? "Escolha a natureza…" : "Escolha a empresa primeiro", "")
    this.natureTarget.replaceChildren(blank, ...list.map((n) => new Option(n.label, n.id)))
    this.natureTarget.disabled = !this.companyTarget.value
    if (list.some((n) => String(n.id) === String(selected))) this.natureTarget.value = selected

    this.natureHintTarget.replaceChildren()
    if (this.companyTarget.value && !list.some((n) => n.return)) {
      this.natureHintTarget.append("Esta empresa não tem natureza de devolução a fornecedor. ")
      if (this.returnNatureUrlValue) {
        const link = element("a", "text-main", "Criar a natureza")
        link.href = `${this.returnNatureUrlValue}&empresa=${this.companyTarget.value}`
        link.target = "_blank"
        this.natureHintTarget.append(link)
      }
    }
    Array.from(this.destinationTarget.options).forEach((o) => { o.disabled = o.value !== "" && o.value === this.companyTarget.value })
    if (this.destinationTarget.value === this.companyTarget.value) this.destinationTarget.value = ""
    this.natureChanged()
  }

  natureChanged() {
    const wasReturn = !this.returnBoxTarget.hidden
    this.returnBoxTarget.hidden = !this.isReturn
    this.keyTarget.required = this.isReturn
    this.paymentBoxTarget.hidden = this.isReturn || this.currentNature?.kind === "transfer"
    if (this.isReturn) {
      if (!wasReturn && !this.keyTarget.value) this.setMode("outro")
      this.keyChanged()
    } else if (wasReturn) {
      this.clearEntry()
    }
  }

  // ===== Devolução: nota de entrada pela chave =====
  keyChanged() {
    const key = digits(this.keyTarget.value)
    this.keyCountTarget.textContent = `${key.length}/44`
    this.keyCountTarget.classList.toggle("is-ok", key.length === 44)
    if (key.length !== 44) {
      this.clearEntry()
      this.keyNote("", "Com a nota em Notas Fiscais de Entrada, o fornecedor, os produtos e os valores vêm sozinhos.")
      return
    }
    this.loadEntry(key)
  }

  async loadEntry(key) {
    const company = this.companyTarget.value
    const request = (this.entryRequest = Symbol("entry"))
    this.keyNote("wait", "Procurando a nota de entrada…")
    let data
    try {
      data = await getJSON(this.entryUrlValue, { chave: key, empresa: company, replaces_id: this.replacesValue })
    } catch {
      data = { status: "invalid", message: "Não deu para procurar a nota agora. Tente de novo." }
    }
    if (request !== this.entryRequest) return

    if (data.status === "found") this.showEntry(data, company)
    else {
      this.clearEntry()
      if (data.status === "missing") {
        this.keyNote("warn", `A nota nº ${data.number} não está em Notas Fiscais de Entrada. Suba o XML lá para preencher tudo sozinho, ou digite o destino e os produtos abaixo com os mesmos valores da nota.`)
        this.restoreTyped()
      } else this.keyNote("err", data.message)
    }
  }

  showEntry(data, company) {
    this.entry = data
    this.recipientBoxTarget.hidden = true
    this.productToolsTarget.hidden = true
    this.returnToolsTarget.hidden = false
    this.supplierTarget.hidden = false
    const box = element("div")
    const r = data.recipient
    box.append(element("b", "", r.name), element("small", "", `CNPJ ${r.document} · ${r.street}, ${r.number} · ${r.city}/${r.state}`))
    this.supplierTarget.replaceChildren(element("i", "fas fa-circle-check"), box)

    this.itemsTarget.replaceChildren()
    const saved = new Map(this.saved.filter((i) => i.position).map((i) => [Number(i.position), i.quantity]))
    data.items.forEach((item) => this.addReturnRow(item, saved.get(item.position)))
    this.refresh()

    if (String(data.company_id) !== String(company)) this.keyNote("err", `Esta nota entrou por ${data.company}. Troque a empresa que emite para ela.`)
    else if (data.blocked) this.keyNote("err", `A nota de entrada tem ${data.blocked}, que o Honey ainda não repete na devolução.`)
    else this.keyNote("ok", `Nota nº ${data.number}${data.issued_at ? ` de ${data.issued_at}` : ""} encontrada. A devolução repete os valores e o ICMS dela.`)
  }

  // Sai do modo "nota encontrada" e volta ao destino e aos produtos digitados.
  clearEntry() {
    this.entryRequest = null
    if (!this.entry) return
    this.entry = null
    this.recipientBoxTarget.hidden = false
    this.productToolsTarget.hidden = false
    this.returnToolsTarget.hidden = true
    this.supplierTarget.hidden = true
    this.itemsTarget.replaceChildren()
    this.refresh()
  }

  restoreTyped() {
    if (this.itemsTarget.children.length || this.saved.some((i) => i.position)) return
    this.saved.forEach((item) => this.addRow(item))
    this.saved = []
    this.refresh()
  }

  returnAll() {
    this.itemsTarget.querySelectorAll("[data-qty]").forEach((input) => { input.value = decimalText(input.dataset.max) })
    this.refresh()
  }

  returnNone() {
    this.itemsTarget.querySelectorAll("[data-qty]").forEach((input) => { input.value = "" })
    this.refresh()
  }

  keyNote(kind, text) {
    this.keyMessageTarget.className = `sn-key-msg${kind ? ` is-${kind}` : ""}`
    this.keyMessageTarget.textContent = text
  }

  // ===== Destino =====
  setMode(value) {
    this.modeTargets.forEach((radio) => { radio.checked = radio.value === value })
    this.modeChanged()
  }

  modeChanged() {
    const internal = this.modeTargets.find((radio) => radio.checked)?.value !== "outro"
    this.internalBoxTarget.hidden = !internal
    this.externalBoxTarget.hidden = internal
  }

  searchRecipients() {
    this.debounced(async () => {
      const data = await getJSON(this.recipientsUrlValue, { query: this.recipientSearchTarget.value })
      this.showOptions(this.recipientResultsTarget, data.recipients, (r) => [r.name, [r.document, r.city && `${r.city}/${r.state}`].filter(Boolean).join(" · ")], (r) => {
        this.fieldInputs.forEach((input) => { input.value = r[input.dataset.field] ?? (input.dataset.field === "ie_indicator" ? 9 : "") })
        this.recipientSearchTarget.value = ""
      })
    })
  }

  get fieldInputs() {
    return this.externalBoxTarget.querySelectorAll("[data-field]")
  }

  field(name) {
    return this.externalBoxTarget.querySelector(`[data-field="${name}"]`)
  }

  async zipChanged() {
    const zip = digits(this.field("zip").value)
    // O código da cidade é do CEP anterior: sai, e o servidor busca de novo se a consulta falhar.
    this.field("city_ibge_code").value = ""
    if (zip.length !== 8) return
    const found = await getJSON(this.zipUrlValue, { cep: zip }).catch(() => null)
    if (!found?.ibge || digits(this.field("zip").value) !== zip) return
    this.field("city_ibge_code").value = found.ibge
    this.field("city").value = found.city || ""
    this.field("state").value = found.state || ""
    if (found.street) this.field("street").value = found.street
    if (found.neighbourhood) this.field("neighbourhood").value = found.neighbourhood
  }

  // ===== Produtos =====
  searchProducts() {
    this.debounced(async () => {
      const query = this.productSearchTarget.value.trim()
      if (!query) { this.productResultsTarget.hidden = true; return }
      const data = await getJSON(this.productsUrlValue, { query })
      this.showOptions(this.productResultsTarget, data.products, (p) => [p.name, `${p.sku}${p.ncm ? "" : " · sem NCM"}`], (p) => {
        this.addProduct(p, 1)
        this.productSearchTarget.value = ""
        this.productSearchTarget.focus()
        this.refresh()
      })
    })
  }

  // Valor sugerido: transferência a 80% do preço (igual à Transferência de Estoque), venda pelo preço, resto pelo custo.
  suggestedPrice(product) {
    const kind = this.currentNature?.kind
    if (kind === "transfer" && product.price) return Math.round(product.price * 80) / 100
    if (kind === "sale") return product.price || product.cost
    return product.cost || product.price
  }

  addProduct(product, quantity, price) {
    const row = Array.from(this.itemsTarget.rows).find((tr) => tr.dataset.sku === product.sku)
    if (row) {
      const input = row.querySelector("[data-qty]")
      input.value = decimalText(number(input.value) + quantity)
      if (price) row.querySelector("[data-price]").value = decimalText(price)
      row.classList.remove("is-new")
      void row.offsetWidth
      row.classList.add("is-new")
      return
    }
    this.addRow({ sku: product.sku, description: product.name, ncm: product.ncm, unit: product.unit, quantity, unit_price: price || this.suggestedPrice(product) })
  }

  addBlank() {
    this.addRow({ sku: "", description: "", ncm: "", unit: "UN", quantity: 1, unit_price: "" }, true)
    this.refresh()
    this.itemsTarget.lastElementChild.querySelector("input[data-first]").focus()
  }

  togglePaste() {
    this.pasteBoxTarget.hidden = !this.pasteBoxTarget.hidden
    if (!this.pasteBoxTarget.hidden) this.pasteTarget.focus()
  }

  async applyPaste() {
    const lines = this.pasteTarget.value.split("\n").map((line) => line.trim()).filter(Boolean)
      .map((line) => line.split(/[;\t]|\s{2,}/).map((part) => part.trim()))
      .map(([sku, quantity, price]) => ({ sku, quantity: number(quantity), price: number(price) }))
    const valid = lines.filter((line) => line.sku && line.quantity > 0)
    const found = new Map()
    try {
      for (let i = 0; i < valid.length; i += 60) {
        const skus = valid.slice(i, i + 60).map((line) => line.sku).join("\n")
        const data = await getJSON(this.productsUrlValue, { skus })
        data.products.forEach((product) => found.set(product.sku.toUpperCase(), product))
      }
    } catch {
      this.productMessageTarget.textContent = "Não deu para buscar os produtos agora. Tente de novo."
      return
    }
    const missing = lines.filter((line) => !valid.includes(line) || !found.has(line.sku.toUpperCase()))
    valid.forEach((line) => {
      const product = found.get(line.sku.toUpperCase())
      if (product) this.addProduct(product, line.quantity, line.price)
    })
    this.pasteTarget.value = missing.map((line) => [line.sku, line.quantity || "", line.price || ""].join(";").replace(/;+$/, "")).join("\n")
    this.pasteBoxTarget.hidden = missing.length === 0
    this.productMessageTarget.textContent = missing.length
      ? `${missing.length} linha(s) ficaram de fora: SKU não encontrado ou sem quantidade. Elas continuam no quadro para você acertar.`
      : ""
    this.refresh()
  }

  addRow(item, custom = !item.sku || /^AV\d{3}$/.test(item.sku)) {
    const index = this.index++
    const row = element("tr", "is-new")
    if (!custom) row.dataset.sku = item.sku
    const input = (field, value, attrs = {}) => {
      const el = element("input", "field-input")
      el.name = `items[${index}][${field}]`
      el.value = value ?? ""
      Object.entries(attrs).forEach(([key, val]) => el.setAttribute(key, val))
      return el
    }
    const product = element("td")
    if (custom) {
      const code = input("sku", item.sku, { placeholder: "Código (opcional)", maxlength: 60, "aria-label": "Código" })
      const description = input("description", item.description, { placeholder: "Descrição do produto", maxlength: 120, required: "", "data-first": "", "aria-label": "Descrição" })
      const pair = element("div", "sn-custom")
      pair.append(description, code)
      product.append(pair)
    } else {
      product.append(element("div", "text-main", item.description || item.sku), element("small", "num", item.sku),
        input("sku", item.sku, { type: "hidden" }), input("description", item.description, { type: "hidden" }))
    }
    product.append(input("unit", item.unit || "UN", { type: "hidden" }))
    const ncm = element("td", "sn-ncm")
    ncm.append(input("ncm", item.ncm, { inputmode: "numeric", maxlength: 10, placeholder: custom ? "8 números" : "Do cadastro", "aria-label": "NCM" }))
    const quantity = element("td", "sn-qty")
    quantity.append(input("quantity", decimalText(item.quantity), { inputmode: "decimal", "data-qty": "", "aria-label": "Quantidade" }))
    const price = element("td", "sn-price")
    price.append(input("unit_price", decimalText(item.unit_price), { inputmode: "decimal", "data-price": "", "aria-label": "Valor unitário" }))
    const remove = element("button", "btn btn-ghost btn-sm")
    remove.type = "button"
    remove.setAttribute("aria-label", "Tirar da nota")
    remove.append(element("i", "fas fa-trash"))
    remove.addEventListener("click", () => { row.remove(); this.refresh() })
    this.finishRow(row, [product, ncm, quantity, price], remove)
  }

  addReturnRow(item, saved) {
    const index = this.index++
    const row = element("tr")
    const product = element("td")
    product.append(element("div", "text-main", item.description), element("small", "num", item.sku))
    const position = element("input")
    position.type = "hidden"
    position.name = `items[${index}][position]`
    position.value = item.position
    product.append(position)
    const quantity = element("td", "sn-qty")
    const input = element("input", "field-input")
    input.name = `items[${index}][quantity]`
    input.inputMode = "decimal"
    input.dataset.qty = ""
    input.dataset.max = item.available
    input.value = decimalText(saved)
    input.disabled = item.available <= 0
    input.setAttribute("aria-label", `Quantidade de ${item.sku}`)
    quantity.append(input, element("small", "sn-max", item.available > 0 ? `até ${decimalText(item.available)}` : "já devolvido"))
    const price = element("td", "text-end num", MONEY.format(item.net_price))
    price.dataset.net = item.net_price
    this.finishRow(row, [product, element("td", "num", item.ncm), quantity, price])
  }

  finishRow(row, cells, action) {
    const last = element("td", "text-end")
    if (action) last.append(action)
    const total = element("td", "text-end num")
    total.dataset.total = ""
    row.append(...cells, total, last)
    row.addEventListener("input", () => this.refresh())
    this.itemsTarget.append(row)
  }

  refresh() {
    let total = 0
    let pieces = 0
    Array.from(this.itemsTarget.rows).forEach((row) => {
      const input = row.querySelector("[data-qty]")
      const quantity = number(input.value)
      const net = row.querySelector("[data-net]")
      const value = quantity * (net ? Number(net.dataset.net) : number(row.querySelector("[data-price]").value))
      input.classList.toggle("sn-bad", input.dataset.max !== undefined && quantity > Number(input.dataset.max))
      row.querySelector("[data-total]").textContent = MONEY.format(value)
      total += value
      pieces += quantity
    })
    const any = this.itemsTarget.rows.length > 0
    this.tableTarget.hidden = !any
    this.emptyTarget.hidden = any
    this.totalTarget.textContent = MONEY.format(total)
    this.piecesTarget.textContent = `${pieces.toLocaleString("pt-BR")} ${pieces === 1 ? "peça" : "peças"}`
  }

  // ===== Ajudantes =====
  // Enter num campo não gera a nota sem querer.
  blockEnter(event) {
    if (event.key === "Enter" && event.target.matches("input")) event.preventDefault()
  }

  // Voltar pelo navegador traz a página com o botão ainda travado.
  ready(event) {
    if (event.persisted) window.location.reload()
  }

  submit() {
    this.submitTarget.disabled = true
    this.submitTarget.replaceChildren(element("i", "fas fa-spinner fa-spin"), "Gerando a nota…")
  }

  debounced(callback) {
    clearTimeout(this.timer)
    this.timer = setTimeout(() => callback().catch(() => {}), 250)
  }

  showOptions(pop, list, label, choose) {
    const options = list.map((item) => {
      const [title, detail] = label(item)
      const option = element("button", "pg-opt")
      option.type = "button"
      option.append(element("b", "", title), element("small", "", detail))
      option.addEventListener("click", () => { choose(item); pop.hidden = true })
      return option
    })
    pop.replaceChildren(...(options.length ? options : [element("div", "pg-opt is-none", "Nada encontrado.")]))
    pop.hidden = false
  }
}
