(() => {
  const root = document.getElementById('product-catalog')
  if (!root) return
  const find = selector => root.querySelector(selector)
  const all = selector => Array.from(root.querySelectorAll(selector))
  const rows = all('tbody tr')
  const status = find('#pc-status')
  const tip = find('#pc-tip')
  const defaultTip = tip.textContent
  const chooser = find('.pc-columns')
  const choices = all('.pc-chooser input')
  const storageKey = 'honey.catalog.columns.' + root.dataset.user
  const table = find('table')
  const report = (message, tone = '') => {
    status.textContent = message
    status.dataset.tone = tone
    status.hidden = !message
  }

  // Preferência por usuário e navegador. Somente chaves, nunca valores do catálogo.
  function showColumns() {
    const hidden = choices.filter(box => !box.checked).map(box => box.value)
    all('[data-key]').forEach(cell => { cell.hidden = hidden.includes(cell.dataset.key) })
    try { localStorage.setItem(storageKey, JSON.stringify(hidden)) } catch {}
  }
  try {
    const hidden = JSON.parse(localStorage.getItem(storageKey) || '[]')
    choices.forEach(box => { box.checked = !hidden.includes(box.value) })
    showColumns()
  } catch {}
  chooser.addEventListener('change', showColumns)
  find('#pc-all').onclick = () => {
    choices.forEach(box => { box.checked = true })
    showColumns()
  }
  document.addEventListener('click', event => {
    if (!chooser.contains(event.target)) chooser.open = false
  })
  document.addEventListener('keydown', event => {
    if (event.key === 'Escape') chooser.open = false
  })

  function reveal(cell) {
    const column = choices.find(box => box.value === cell.dataset.key)
    if (column && !column.checked) {
      column.checked = true
      showColumns()
    }
    const input = cell.querySelector('.pc-input')
    if (input) {
      input.focus({ preventScroll: true })
      input.select?.()
    }
    cell.scrollIntoView({ block: 'nearest', inline: 'nearest' })
  }

  all('.pc-alert').forEach(button => {
    let next = 0
    button.onclick = () => {
      const fields = button.dataset.fields.split(' ')
      const key = fields[next++ % fields.length]
      const cell = button.closest('tr').querySelector('[data-key="' + key + '"]')
      find('.pc-highlight')?.classList.remove('pc-highlight')
      cell.classList.add('pc-highlight')
      tip.textContent = button.title
      reveal(cell)
    }
  })

  const save = find('#pc-save')
  if (!save || !table) return
  const reset = find('#pc-reset')
  const page = find('#pc-select')
  const checks = all('.pc-row')
  const dialog = find('#pc-confirm')
  const changed = new Set()
  let saving = false
  let partial = false
  const rowOf = input => input.closest('tr')
  const cellOf = input => input.closest('td')
  const columnLabel = input => find('th[data-key="' + input.dataset.field + '"]').textContent.trim().replace(/\s+/g, ' ')
  const rowLabel = row => row.querySelector('[data-field="sku"]').dataset.original || '#' + row.dataset.id

  function refresh() {
    reset.hidden = !changed.size
    save.disabled = !changed.size || saving
    save.querySelector('span').textContent = changed.size ? 'Salvar (' + changed.size + ')' : 'Salvar'
  }

  function track(input) {
    const dirty = input.value !== input.dataset.original
    input.classList.toggle('is-dirty', dirty)
    input.title = dirty ? 'Anterior · ' + (input.dataset.original || '—') : input.value
    if (dirty) changed.add(input)
    else changed.delete(input)
  }

  function update(input, value) {
    if (input.value !== value) input.value = value
    track(input)
    if (input.dataset.shared === 'true') {
      rows.filter(row => row.dataset.group === rowOf(input).dataset.group).forEach(row => {
        const sibling = row.querySelector('[data-field="' + input.dataset.field + '"]')
        if (sibling === input) return
        sibling.value = value
        track(sibling)
      })
    }
    refresh()
  }
  page.onchange = () => {
    checks.forEach(box => { box.checked = page.checked })
    page.indeterminate = false
  }
  table.addEventListener('change', ({ target }) => {
    if (!target.matches('.pc-row')) return
    const count = checks.filter(box => box.checked).length
    page.checked = count === checks.length
    page.indeterminate = count > 0 && count < checks.length
  })
  table.addEventListener('input', ({ target }) => {
    if (target.matches('.pc-input')) update(target, target.value)
  })
  table.addEventListener('focusin', ({ target }) => {
    if (target.matches('.pc-input')) cellOf(target).scrollIntoView({ block: 'nearest', inline: 'nearest' })
  })
  table.addEventListener('keydown', event => {
    const input = event.target
    if (!input.matches('.pc-input')) return
    const row = rowOf(input)
    const cell = cellOf(input)
    const field = input.dataset.field
    if ((event.ctrlKey || event.metaKey) && event.key.toLowerCase() === 'd') {
      event.preventDefault()
      const targets = checks.filter(box => box.checked).map(box => rowOf(box).querySelector('[data-field="' + field + '"]'))
      if (!targets.length || targets.includes(null)) return report('Selecione linhas editáveis na mesma coluna.', 'error')
      targets.forEach(target => update(target, input.value))
      return
    }
    if (event.key === 'Escape') {
      update(input, input.dataset.original)
      input.blur()
      return
    }
    let dest
    if (event.key === 'Enter' || (input.tagName !== 'SELECT' && ['ArrowUp', 'ArrowDown'].includes(event.key))) {
      const direction = event.key === 'ArrowUp' || (event.key === 'Enter' && event.shiftKey) ? -1 : 1
      dest = rows[rows.indexOf(row) + direction]?.cells[cell.cellIndex]
    } else if (input.tagName === 'INPUT' && !event.shiftKey &&
               ((event.key === 'ArrowLeft' && input.selectionStart === 0) ||
                (event.key === 'ArrowRight' && input.selectionEnd === input.value.length))) {
      const cells = Array.from(row.cells).filter(td => !td.hidden && td.querySelector('.pc-input'))
      dest = cells[cells.indexOf(cell) + (event.key === 'ArrowLeft' ? -1 : 1)]
    }
    if (dest) {
      event.preventDefault()
      reveal(dest)
    }
  })

  table.addEventListener('paste', event => {
    const input = event.target
    if (!input.matches('.pc-input')) return
    const text = event.clipboardData.getData('text/plain').replace(/\r\n?/g, '\n').replace(/\n$/, '')
    if (!/[\n\t]/.test(text)) return
    event.preventDefault()
    const start = rowOf(input)
    const columns = Array.from(start.cells).filter(cell => !cell.hidden)
    const x = columns.indexOf(cellOf(input))
    const y = rows.indexOf(start)
    const edits = []
    for (const [i, line] of text.split('\n').entries()) {
      for (const [j, value] of line.split('\t').entries()) {
        const column = columns[x + j]
        const target = column && rows[y + i]?.cells[column.cellIndex].querySelector('.pc-input')
        if (!target || value.length > 255 || (target.tagName === 'SELECT' && !/^[0-8]$/.test(value))) {
          return report('O trecho não cabe nas células editáveis da página. Nenhuma célula foi colada.', 'error')
        }
        if (target.dataset.shared === 'true' && edits.some(([prev, v]) => prev.dataset.field === target.dataset.field &&
            rowOf(prev).dataset.group === rowOf(target).dataset.group && value !== v)) {
          return report('O mesmo produto recebeu valores diferentes para ' + columnLabel(target) + '. Revise a colagem.', 'error')
        }
        edits.push([target, value])
      }
    }
    edits.forEach(([target, value]) => update(target, value))
    report('')
  })

  reset.onclick = () => {
    if (!window.confirm('Descartar as alterações ainda não salvas?')) return
    for (const input of changed) {
      input.value = input.dataset.original
      track(input)
    }
    if (partial) return window.location.reload()
    refresh()
    report('')
    tip.textContent = defaultTip
  }
  window.addEventListener('beforeunload', event => {
    if (changed.size || saving) {
      event.preventDefault()
      event.returnValue = ''
    }
  })

  const fiscal = ['ncm', 'cest', 'origin', 'commercial_unit']
  save.onclick = () => {
    const inputs = Array.from(changed)
    const remote = inputs.some(input => !fiscal.includes(input.dataset.field))
    find('#pc-summary').textContent = remote
      ? 'A Shopify e o Honey serão atualizados. Dados fiscais ficam somente no Honey.'
      : 'Os dados fiscais serão atualizados somente no Honey.'
    find('#pc-shared').hidden = !inputs.some(input => input.dataset.shared === 'true')
    find('#pc-sku-warning').hidden = !inputs.some(input => input.dataset.field === 'sku')
    find('#pc-cost-warning').hidden = !inputs.some(input => input.dataset.field === 'cost')
    find('#pc-review').replaceChildren(...inputs.map(input => {
      const li = document.createElement('li')
      li.textContent = rowLabel(rowOf(input)) + ' · ' + columnLabel(input) + ' · ' +
        (input.dataset.original || '—') + ' → ' + (input.value || '—')
      return li
    }))
    dialog.showModal()
  }
  find('#pc-cancel').onclick = () => dialog.close()
  function batches() {
    const groups = new Map()
    for (const input of changed) {
      const { group, id, revision } = rowOf(input).dataset
      if (!groups.has(group)) groups.set(group, new Map())
      const batch = groups.get(group)
      if (!batch.has(id)) batch.set(id, { id, revision, changes: {} })
      batch.get(id).changes[input.dataset.field] = input.value
    }
    return Array.from(groups.values(), batch => Array.from(batch.values()))
  }

  function acknowledge(records) {
    for (const row of rows) {
      const saved = records[row.dataset.id]
      if (!saved) continue
      row.dataset.revision = saved.revision
      for (const [field, raw] of Object.entries(saved.values)) {
        const input = row.querySelector('[data-field="' + field + '"]')
        if (!input) continue
        const value = String(raw ?? '')
        input.value = input.inputMode === 'decimal' ? value.replace('.', ',') : value
        input.dataset.original = input.value
        track(input)
      }
    }
  }
  find('#pc-commit').onclick = async () => {
    if (saving) return
    dialog.close()
    saving = true
    table.inert = true
    find('.pc-tools').inert = true
    reset.disabled = true
    refresh()
    const groups = batches()
    const errors = []
    let completed = 0
    for (const [index, batch] of groups.entries()) {
      report('Salvando grupo ' + (index + 1) + ' de ' + groups.length + '…')
      const label = batch.map(item => rowLabel(rows.find(row => row.dataset.id === item.id))).join(', ')
      try {
        const response = await fetch(root.dataset.url, {
          method: 'PATCH',
          headers: { Accept: 'application/json', 'Content-Type': 'application/json',
                     'X-CSRF-Token': document.querySelector('meta[name="csrf-token"]')?.content || '' },
          body: JSON.stringify({ rows: batch })
        })
        const result = await response.json()
        if (response.ok && result.saved) acknowledge(result.saved)
        if (!response.ok || result.error) {
          errors.push(label + ' · ' + (result.error || 'Não foi possível confirmar a gravação.'))
          if (response.status === 403 || response.status >= 500) break
        } else completed++
      } catch {
        errors.push(label + ' · Sem confirmação. Confira os dados antes de repetir.')
        break
      }
    }
    table.inert = false
    find('.pc-tools').inert = false
    saving = false
    reset.disabled = false
    refresh()
    if (errors.length || changed.size) {
      partial = true
      report([completed + ' de ' + groups.length + ' grupos salvos por completo. Revise as células que continuam marcadas.', ...errors].join('\n'), 'error')
    } else {
      report('Alterações salvas. Atualizando a grade…', 'success')
      window.location.reload()
    }
  }
})()
