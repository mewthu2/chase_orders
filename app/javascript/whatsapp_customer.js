// Estado efêmero por seleção. Nenhum dado do painel no storage ou no histórico do chat.
window.WhatsappCustomerPanel = function ({ $, el, api, json, safe, renderHeader }) {
  const panel = $("wa-contact-panel"), shop = $("wa-shopify"), refresh = $("wa-shopify-refresh"),
    picker = $("wa-customer-picker"), search = $("wa-customer-search"), results = $("wa-customer-results"),
    linked = $("wa-linked"), toggle = $("wa-contact-toggle"), cpf = $("wa-customer-cpf");
  const defaultHint = search.placeholder;
  let contact, request, searchTicket = 0, closed = false;
  const states = {
    no_phone: "O WhatsApp ainda não confirmou o telefone deste contato.",
    not_found: "Não foi possível confirmar uma compra pelo telefone do WhatsApp.",
    ambiguous: "Telefone compartilhado ou dados divergentes. Confirme a identidade com a cliente.",
    conflict: "O vínculo não confere com a compra. Confira o pedido e troque a cliente abaixo.",
    restricted: "Acesso insuficiente na Shopify.",
    incomplete: "A busca não foi concluída. Não foi possível confirmar todos os registros.",
    error: "Não foi possível consultar a Shopify. Tente atualizar.",
  };
  const join = (...values) => values.filter(Boolean).join(" · ");
  function money(value) {
    if (value?.amount == null || value.amount === "" || !Number.isFinite(Number(value.amount))) return "";
    const currency = value.currencyCode;
    return currency && /^[A-Z]{3}$/.test(currency)
      ? Number(value.amount).toLocaleString("pt-BR", { style: "currency", currency })
      : String(value.amount);
  }
  function date(value) {
    if (!value || isNaN(Date.parse(value))) return "";
    return new Date(value).toLocaleString("pt-BR", { dateStyle: "short", timeStyle: "short", timeZone: "America/Sao_Paulo" });
  }
  function link(target, url, label) {
    if (!url || !/^https:\/\//i.test(url)) return;
    const a = el("a", label);
    a.href = url;
    a.target = "_blank";
    a.rel = "noopener noreferrer";
    target.append(a);
  }
  function line(parent, text, cls = "") {
    if (text) parent.append(el("div", text, cls));
  }
  function order(box, o) {
    line(box, join(o.numero, o.feito_em), "wa-record-title");
    line(box, join(o.cancelado && "Cancelado", o.pagamento, !o.cancelado && o.envio), "wa-record-status");
    if (o.loja) line(box, join("Loja", o.loja));
    if (o.vendedora) line(box, join("Vendedora", o.vendedora));
    const total = money({ amount: o.total, currencyCode: o.moeda });
    line(box, join(total && "Total " + total, money(o.frete) && "Frete " + money(o.frete),
      money(o.desconto) && "Desconto " + money(o.desconto)));
    for (const item of o.rastreio || []) {
      line(box, join(item.transportadora, item.situacao, item.codigo));
      link(box, item.link, "Acompanhar entrega ↗");
    }
    if (o.itens?.length) {
      const items = el("details");
      items.append(el("summary", "Itens do pedido"));
      o.itens.forEach((item) => line(items, item));
      box.append(items);
    }
  }
  function cart(box, c) {
    line(box, date(c.data), "wa-record-title");
    line(box, join(c.quantidade != null && c.quantidade + (c.quantidade === 1 ? " item" : " itens"), money(c.total)));
    link(box, c.link, "Abrir carrinho ↗");
  }
  function coupon(box, c) {
    line(box, join(c.codigo, c.status), "wa-record-title");
    const pct = c.percentual != null && Number(c.percentual).toLocaleString("pt-BR", { style: "percent", maximumFractionDigits: 2 });
    const source = c.origem === "Martz" && (pct ? "Desconto Martz" : money(c.valor) ? "Cashback Martz" : "Cupom Martz");
    const minimum = money(c.minimo), created = date(c.gerado_em), expiry = date(c.validade);
    line(box, join(source, pct, money(c.valor), expiry && "Válido até " + expiry), "wa-record-status");
    line(box, minimum && "Compra mínima de " + minimum);
    line(box, created && "Gerado em " + created);
    line(box, c.resumo);
  }
  // A primeira fonte tem prioridade. Complete os dados sem misturar dois tipos de desconto.
  function mergeCoupons(first = [], second = []) {
    const byCode = new Map();
    for (const c of first.concat(second)) {
      const code = c.codigo?.trim();
      if (!code) continue;
      const key = code.toUpperCase(), existing = byCode.get(key);
      if (!existing) {
        byCode.set(key, { ...c, codigo: code });
        continue;
      }
      for (const field of ["status", "validade", "minimo", "gerado_em", "resumo"]) existing[field] ||= c[field];
      if (!existing.valor && existing.percentual == null) {
        existing.valor = c.valor;
        existing.percentual = c.percentual;
      }
    }
    return Array.from(byCode.values());
  }
  function coupons(data) {
    const { coupons: shopify, martz } = data;
    const notes = [];
    if (shopify?.state === "incomplete" && shopify.items) {
      notes.push("Busca incompleta na Shopify. Tente continuar novamente.");
    } else if (!shopify?.items) {
      notes.push(shopify?.state === "incomplete" ? "Busca de cupons incompleta na Shopify." : states[shopify?.state] || states.error);
    }
    if (!martz?.items) {
      const messages = {
        unconfigured: "A integração com a Martz ainda não foi configurada.",
        restricted: "A Martz não autorizou a consulta.",
        shopify_restricted: "A Shopify não autorizou a verificação dos bônus da Martz.",
        rate_limited: "Limite de consultas da Martz atingido. Tente mais tarde.",
        incomplete: "Busca de cupons incompleta na Martz.",
        ambiguous: "Não foi possível confirmar a identidade da cliente na Martz.",
        not_found: "Cadastro não encontrado na Martz.",
      };
      notes.push(messages[martz?.state] || "Não foi possível consultar a Martz. Tente atualizar.");
    } else if (martz.partial) {
      notes.push("Busca parcial na Martz. Só aparecem cupons verificados.");
    }
    const items = mergeCoupons(martz?.items, shopify?.items);
    const block = section("Cupons", "ticket", { items, next: shopify?.next, partial: notes.length > 0 },
      coupon, "Nenhum cupom pessoal ativo encontrado.");
    for (const note of notes) line(block, note, "wa-shop-note");
    if (shopify?.next) {
      const current = contact, more = el("button", "Continuar busca de cupons", "wa-pill");
      more.type = "button";
      more.onclick = () => { if (current === contact) return load(data); };
      block.append(more);
    }
    return block;
  }
  const exchangeStatuses = {
    pending: "Pendente", approved: "Aprovada", received: "Produto recebido",
    refunding: "Em reembolso", completed: "Concluída", rejected: "Recusada",
  };
  const returnModes = { agencia: "Agência dos Correios", coleta: "Coleta", ponto: "Ponto de entrega", loja: "Loja física" };
  const refundModes = { manual: "Manual", automatic: "Automático", store_credit: "Crédito na loja" };
  const reais = (amount) => money({ amount, currencyCode: "BRL" });
  function exchange(box, record) {
    const kind = { exchange: "Troca", return: "Devolução" }[record.kind] || "Solicitação";
    line(box, join(kind, record.order && "Pedido " + record.order), "wa-record-title");
    line(box, join(record.status_label || exchangeStatuses[record.status], date(record.created_at)), "wa-record-status");
    line(box, record.protocol && "Protocolo " + record.protocol);
    line(box, join(returnModes[record.return_mode], record.tracking && "Rastreio de retorno " + record.tracking));
    const voucher = record.coupon;
    if (voucher) {
      const expiry = date(voucher.expires_at);
      line(box, join("Cupom de troca", voucher.code, reais(voucher.amount), expiry && "Validade " + expiry));
    }
    for (const refund of record.refunds || []) {
      const status = { pending: "Pendente", done: "Pago" }[refund.status];
      line(box, join("Reembolso", status, reais(refund.amount), refundModes[refund.mode]));
    }
    if (record.products?.length) {
      const products = el("details");
      products.append(el("summary", "Itens da solicitação"));
      for (const product of record.products) {
        const name = product.quantity && product.name ? product.quantity + "× " + product.name : product.name;
        line(products, join(name, product.variant));
      }
      box.append(products);
    }
    if (record.panel_url) {
      link(box, record.panel_url, "Abrir solicitação no PodeTrocar ↗");
      line(box, "Consulte lá as opções de reversa e os comprovantes disponíveis.", "wa-shop-note");
    }
  }
  function exchanges(data) {
    const messages = {
      unconfigured: "A integração com o PodeTrocar ainda não foi configurada.",
      restricted: "O PodeTrocar não autorizou a consulta.",
      rate_limited: "Limite do PodeTrocar atingido. Tente atualizar em um minuto.",
      incomplete: "Não foi possível confirmar a identidade para consultar as trocas.",
    };
    const block = section("Trocas em aberto", "right-left", data, exchange,
      "Nenhuma troca ou devolução em aberto nos pedidos consultados.",
      messages[data?.state] || "Não foi possível consultar o PodeTrocar. Tente atualizar.");
    if (data?.partial) line(block, "Busca parcial. Só aparecem solicitações verificadas.", "wa-shop-note");
    if (data?.history?.length) {
      const history = el("details", undefined, "wa-shop-more");
      history.append(el("summary", "Concluídas e recusadas (" + data.history.length + ")"));
      for (const record of data.history) {
        const box = el("article", undefined, "wa-shop-record");
        exchange(box, record);
        history.append(box);
      }
      block.append(history);
    }
    return block;
  }
  function section(title, icon, data, draw, empty, unavailable) {
    const block = el("details", undefined, "wa-shop-block"), header = el("summary");
    block.open = true;
    header.append(el("i", undefined, "fas fa-" + icon), el("strong", title));
    block.append(header);
    if (!data?.items) {
      line(block, unavailable || states[data?.state] || states.error, "wa-shop-note");
      return block;
    }
    const count = data.items.length;
    header.append(el("span", data.next || data.partial ? (count ? count + "+" : "…") : String(count), "wa-shop-count"));
    if (!count && !data.partial) line(block, data.next ? "Nenhum nesta parte da busca." : empty, "wa-shop-note");
    const more = el("details", undefined, "wa-shop-more");
    if (count > 1) more.append(el("summary", "Ver anteriores (" + (count - 1) + ")"));
    data.items.forEach((item, index) => {
      const box = el("article", undefined, "wa-shop-record");
      draw(box, item);
      (index ? more : block).append(box);
    });
    if (count > 1) block.append(more);
    if (data.link_restricted) line(block, "A Shopify não liberou os links de recuperação.", "wa-shop-note");
    return block;
  }
  function showLinked(data) {
    linked.replaceChildren();
    if (!contact.customer) return;
    line(linked, data?.identity_confirmed ? "Identidade confirmada pela equipe" : "Cadastro vinculado no Honey");
    if (data?.customer && data.customer.id === contact.customer.id) {
      linked.append(el("strong", join(data.customer.name, data.customer.phone)));
      if (data.orders_url) {
        const a = el("a", "Ver pedidos no Honey");
        a.href = data.orders_url;
        a.target = "_blank";
        a.rel = "noopener";
        linked.append(a);
      }
    } else if (["no_phone", "not_found", "ambiguous", "conflict"].includes(data)) {
      // Só depois de uma consulta concluída: carregando, erro ou sem acesso não é divergência.
      line(linked, contact.can_link_customer
        ? "Confira a identidade e selecione novamente o cadastro em “Trocar cliente Shopify”."
        : "Vínculo não confirmado com a compra.");
    }
  }
  function display(data) {
    shop.replaceChildren();
    showLinked(data.state === "matched" ? data : data.state);
    if (data.state !== "matched") {
      line(shop, states[data.state] || states.error, "wa-shop-note");
      return;
    }
    shop.append(section("Pedidos", "box", { items: data.orders }, order, "Nenhum pedido encontrado."),
      exchanges(data.exchanges),
      section("Carrinhos", "cart-shopping", data.carts, cart, "Nenhum carrinho abandonado encontrado."), coupons(data));
  }
  async function load(previous) {
    const current = contact;
    if (!current?.can_view_shopify) return;
    request?.abort();
    const controller = request = new AbortController();
    refresh.disabled = true;
    shop.setAttribute("aria-busy", "true");
    shop.replaceChildren(el("div", "Consultando os dados da cliente…", "wa-shop-note"));
    showLinked(false);
    const after = previous ? "?coupon_after=" + encodeURIComponent(previous.coupons.next) : "";
    try {
      const data = await api("/whatsapp/conversations/" + current.id + "/shopify_context.json" + after,
        { signal: controller.signal, cache: "no-store" }, true);
      if (controller !== request || current !== contact) return;
      if (data.contact_version !== current.contact_version) throw new Error();
      if (previous && data.state === "matched") {
        if (!data.coupon_owner || data.coupon_owner !== previous.coupon_owner) return load();
        data.carts = previous.carts;
        data.martz ??= previous.martz;
        if (data.coupons?.items) {
          data.coupons.items = mergeCoupons(previous.coupons.items, data.coupons.items);
        } else if (data.coupons?.state === "incomplete") {
          data.coupons = { ...previous.coupons, state: "incomplete" };
        }
      }
      display(data);
    } catch (err) {
      if (controller === request && current === contact) {
        display({ state: [401, 403, 404].includes(err.status) ? "restricted" : "error" });
      }
    } finally {
      if (controller === request) {
        shop.setAttribute("aria-busy", "false");
        refresh.disabled = false;
      }
    }
  }
  function visible(open) {
    panel.hidden = !open;
    toggle.setAttribute("aria-expanded", String(open));
    if (open && !shop.childElementCount) load();
  }
  function reset() {
    request?.abort();
    request = contact = null;
    searchTicket++;
    visible(false);
    shop.replaceChildren();
    linked.replaceChildren();
    results.replaceChildren();
    cpf.checked = false;
    search.placeholder = defaultHint;
    search.inputMode = "text";
    search.value = "";
    picker.open = false;
    panel.scrollTop = 0;
  }
  function select(c) {
    if (contact?.id === c.id && contact.contact_version === c.contact_version &&
        contact.can_view_shopify === c.can_view_shopify && contact.can_link_customer === c.can_link_customer) return;
    const same = contact?.id === c.id, open = !panel.hidden;
    reset();
    contact = c;
    shop.hidden = refresh.hidden = !c.can_view_shopify;
    picker.hidden = !c.can_link_customer;
    $("wa-cpf-label").hidden = !c.can_view_shopify;
    $("wa-link-label").textContent = c.customer ? "Trocar cliente Shopify" : "Vincular cliente Shopify";
    $("wa-unlink").hidden = !c.customer;
    showLinked(false);
    const wide = window.matchMedia("(min-width: 1101px)").matches && panel.parentElement.clientWidth >= 1100;
    visible(same ? open : wide && c.can_view_shopify && !closed);
  }
  const describe = (c) => join(c.name, c.phone, c.shopify_id && "Shopify " + c.shopify_id);
  async function change(current, customer) {
    if (contact !== current || !current.can_link_customer) return;
    const confirmIdentity = Boolean(customer?.shopify_id && current.can_view_shopify);
    let prompt = "Desvincular a cliente desta conversa?";
    if (customer) {
      prompt = "Confirma que verificou a identidade da cliente e quer vincular este cadastro?\n\n" + describe(customer);
      if (confirmIdentity) prompt += "\n\nO Honey mostrará os dados e as trocas deste cadastro mesmo se o telefone da compra for diferente.";
    }
    if (!window.confirm(prompt)) return;
    try {
      const updated = await api("/whatsapp/conversations/" + current.id + "/link_customer",
        json("PATCH", { customer_id: customer?.id || null, expected_customer_id: current.customer?.id || null,
          identity_confirmed: confirmIdentity, expected_shopify_id: confirmIdentity ? customer.shopify_id : undefined,
          contact_version: current.contact_version }), true);
      if (contact === current) renderHeader(updated);
    } catch (err) {
      if (contact === current) throw err;
    }
  }
  async function find() {
    const current = contact, ticket = ++searchTicket;
    if (!current?.can_link_customer || !picker.open) return;
    const value = search.value.trim(), byCpf = current.can_view_shopify && cpf.checked;
    if (byCpf && !/^(?:\d{11}|\d{3}\.\d{3}\.\d{3}-\d{2})$/.test(value)) {
      results.replaceChildren(el("small", "Informe o CPF completo com 11 dígitos."));
      return;
    }
    results.replaceChildren(el("small", "Buscando…"));
    try {
      const data = await api("/whatsapp/conversations/" + current.id + "/customers",
        json("POST", byCpf ? { cpf: value } : { customer_query: value }), true);
      if (ticket !== searchTicket || current !== contact) return;
      results.replaceChildren();
      if (byCpf && data.customers.length > 1) results.append(el("small", "Mais de um cadastro encontrado. Confira qual é o correto antes de vincular."));
      data.customers.forEach((c) => {
        const b = el("button", describe(c), "btn btn-light wa-customer-option");
        b.type = "button";
        if (c.id === current.customer?.id) {
          b.disabled = !current.can_view_shopify || !c.shopify_id;
          b.append(el("small", b.disabled ? "Cadastro atual" : "Confirmar identidade neste cadastro"));
        }
        b.onclick = safe(() => change(current, c));
        results.append(b);
      });
      if (!data.customers.length) line(results, byCpf ? "Nenhum cadastro com este CPF nos pedidos do Honey." : "Nenhum cadastro encontrado no Honey.");
    } catch (err) {
      if (ticket === searchTicket) results.replaceChildren(el("small", byCpf && err.status === 422 ? "Confira se o CPF é válido." : "Não foi possível buscar cadastros."));
    }
  }
  toggle.onclick = () => {
    if (!contact) return;
    closed = !panel.hidden;
    visible(!closed);
  };
  $("wa-contact-hide").onclick = () => { closed = true; visible(false); toggle.focus(); };
  refresh.onclick = () => load();
  $("wa-customer-find").onclick = find;
  $("wa-unlink").onclick = safe(() => change(contact, null));
  search.oninput = () => { searchTicket++; results.replaceChildren(); };
  cpf.onchange = () => {
    search.value = "";
    search.placeholder = cpf.checked ? "CPF com ou sem pontuação" : defaultHint;
    search.inputMode = cpf.checked ? "numeric" : "text";
    search.oninput();
    search.focus();
  };
  picker.ontoggle = () => {
    if (picker.open) find();
    else {
      search.value = "";
      search.oninput();
    }
  };
  search.onkeydown = (event) => { if (event.key === "Enter") { event.preventDefault(); find(); } };
  window.addEventListener("pagehide", reset);
  return { select, reset };
};
