# Robô de tela do Tiny (ERP da Olist): faz o que a API não faz. Hoje, só uma coisa: completar o endereço do
# destinatário numa nota pendente que o Tiny recusou ("O campo "Bairro" não foi preenchido"). A API v2/v3 do Tiny não
# altera nota (ver AddressCorrection), então o robô abre a nota num Chrome sem tela, preenche o campo e salva.
#
# Login: a tela de login do Tiny tem verificação anti-robô (Cloudflare Turnstile), então o robô não entra sozinho.
# Uma pessoa entra no Tiny e cola no Honey o cabeçalho Cookie da sessão (Agentes › Configuração › Robô do Tiny). O
# Honey guarda criptografado no Redis, mantém a sessão viva (keep_alive!) e avisa no sino quando ela cai.
#
# A conta é multiempresa e a empresa ativa é da sessão: se a nota não aparece ("NotaFiscal não encontrada"), o robô
# abre o painel da conta e troca para a empresa da nota (CNPJ em TINY_ROBOT_CNPJ, padrão a Chase 03).
class TinyWebRobot
  class Error < StandardError; end
  # Sem sessão colada, ou o Tiny mandou para o login: precisa de alguém entrar de novo.
  class SessionExpired < Error; end

  BASE_URL = 'https://erp.olist.com'.freeze
  NOTE_URL = "#{BASE_URL}/notas_fiscais#edit/%<id>s".freeze
  LOGIN_HOSTS = /accounts\.tiny\.com\.br|accounts\.olist\.com/
  DEFAULT_CNPJ = '25.405.327/0003-36'.freeze

  # Campo da correção (AddressCorrection) => id do campo do destinatário na tela de edição da nota.
  # CEP, cidade e UF ficam de fora: na tela eles disparam busca de município e preenchem campos escondidos.
  FIELDS = { bairro: 'bairro', endereco: 'endereco', numero: 'enderecoNro', complemento: 'complemento' }.freeze

  SESSION_KEY = 'tiny_robot:session'.freeze
  STATUS_KEY = 'tiny_robot:status'.freeze
  KEEP_ALIVE_KEY = 'tiny_robot:keep_alive'.freeze
  KEEP_ALIVE_EVERY = 15.minutes
  SESSION_ALERT = 'Robô do Tiny · sessão expirada'.freeze

  # ---- sessão ----

  class << self
    def configured? = session_cookies.present?

    # Cabeçalho Cookie como o navegador manda ("a=1; b=2"), ou o JSON exportado por extensões de cookie.
    def save_session!(raw, by: nil)
      cookies = parse_cookies(raw)
      raise Error, 'Não achei nenhum cookie no texto colado.' if cookies.empty?

      $redis.set(SESSION_KEY, encryptor.encrypt_and_sign(cookies.to_json))
      update_status!(saved_at: Time.current.iso8601, saved_by: by, ok_at: nil, error: nil)
      cookies.size
    end

    def clear_session!
      $redis.del(SESSION_KEY)
      update_status!(saved_at: nil, ok_at: nil, error: nil)
    end

    def session_cookies
      raw = $redis.get(SESSION_KEY)
      raw ? JSON.parse(encryptor.decrypt_and_verify(raw)) : {}
    rescue StandardError
      {}
    end

    def status = (JSON.parse($redis.get(STATUS_KEY).to_s) rescue {})

    def update_status!(**attrs)
      $redis.set(STATUS_KEY, status.merge(attrs.transform_keys(&:to_s)).to_json)
    end

    # Guarda os cookies que o Tiny renovou (Set-Cookie ou o navegador do robô), sem perder os outros.
    def merge_cookies!(fresh)
      return if fresh.blank?

      current = session_cookies
      return if current.empty?

      $redis.set(SESSION_KEY, encryptor.encrypt_and_sign(current.merge(fresh).to_json))
    end

    def parse_cookies(raw)
      text = raw.to_s.strip.sub(/\Acookie:\s*/i, '')
      if text.start_with?('[', '{')
        list = JSON.parse(text)
        list = [list] if list.is_a?(Hash)
        return list.filter_map { |c| [c['name'].to_s, c['value'].to_s] if c['name'].present? }.to_h
      end

      text.split(/;\s*/).filter_map do |pair|
        name, value = pair.split('=', 2)
        [name.strip, value.to_s.strip] if name.present? && value
      end.to_h
    rescue JSON::ParserError
      {}
    end

    # Acessa o Tiny com a sessão para ela não expirar (no máximo a cada KEEP_ALIVE_EVERY). Sessão caída vira aviso
    # no sino; sessão de volta fecha o aviso. Devolve true/false (nil quando não tem sessão ou não era a hora).
    def keep_alive!(force: false)
      return nil unless configured?
      return nil unless force || $redis.set(KEEP_ALIVE_KEY, '1', nx: true, ex: KEEP_ALIVE_EVERY.to_i)

      response = Faraday.new(request: { timeout: 20, open_timeout: 10 }).get("#{BASE_URL}/notas_fiscais") do |req|
        req.headers['Cookie'] = cookie_header
        req.headers['User-Agent'] = USER_AGENT
      end
      merge_cookies!(set_cookies(response))
      if response.status == 200 && !response.body.to_s.include?('openid-connect')
        session_ok!
        true
      elsif response.status.between?(300, 399) || response.status == 401 || response.body.to_s.include?('openid-connect')
        session_lost!("O Tiny pediu login de novo (HTTP #{response.status}).")
        false
      else
        update_status!(error: "Tiny respondeu #{response.status} ao manter a sessão.", error_at: Time.current.iso8601)
        nil
      end
    rescue Faraday::Error => e
      update_status!(error: "Sem conexão com o Tiny (#{e.class.name.demodulize}).", error_at: Time.current.iso8601)
      nil
    rescue StandardError => e
      Rails.logger.warn("[TinyWebRobot] keep_alive: #{e.class} #{e.message}")
      nil
    end

    def session_ok!
      update_status!(ok_at: Time.current.iso8601, error: nil, expired_at: nil)
      AiFix.supersede!(kind: 'fila', subject: SESSION_ALERT)
    end

    # Um aviso só enquanto a sessão estiver caída (fecha sozinho quando alguém cola a sessão nova e ela funciona).
    def session_lost!(detail)
      update_status!(error: detail, expired_at: Time.current.iso8601)
      return if AiFix.where(kind: 'fila', subject: SESSION_ALERT, status: AiFix::OPEN_STATUSES).exists?

      AiFix.log!(kind: 'fila', status: 'falhou', subject: SESSION_ALERT, source: 'robo_tiny',
                 summary: "A sessão do robô do Tiny caiu: #{detail} Entre no Tiny (empresa Chase 03) e cole a sessão nova em " \
                          'Agentes › Configuração › Robô do Tiny. Enquanto isso, as notas recusadas por endereço esperam a ' \
                          'correção manual (botão "Já corrigi no Tiny").')
    end

    def cookie_header = session_cookies.map { |name, value| "#{name}=#{value}" }.join('; ')

    private

    def encryptor
      key = ActiveSupport::KeyGenerator.new(Rails.application.secret_key_base).generate_key('tiny_web_robot.session', 32)
      ActiveSupport::MessageEncryptor.new(key)
    end

    def set_cookies(response)
      Array(response.headers['set-cookie']).flat_map { |h| h.to_s.split(/,(?=\s*[^;,=\s]+=)/) }.filter_map do |c|
        name, value = c.split(';', 2).first.to_s.split('=', 2)
        [name.strip, value.to_s] if name.present? && value.present? && value != 'deleted'
      end.to_h
    end
  end

  USER_AGENT = 'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0 Safari/537.36'.freeze

  # ---- a correção da nota ----

  # Botão "editar" visível da visualização da nota.
  FIND_EDIT = "[...document.querySelectorAll('button, a')].find(b => b.innerText.trim().toLowerCase() === 'editar' && b.offsetParent)".freeze
  HAS_EDIT = "!!#{FIND_EDIT}".freeze
  CLICK_EDIT = "(() => { const b = #{FIND_EDIT}; if (!b) return false; b.click(); return true; })()".freeze

  attr_reader :log

  # base_url: para os testes (página de mentira servida localmente).
  def initialize(cnpj: ENV.fetch('TINY_ROBOT_CNPJ', DEFAULT_CNPJ), base_url: BASE_URL, cookies: nil, timeout: 40)
    @cnpj = cnpj
    @base_url = base_url
    @cookies = cookies || self.class.session_cookies
    @timeout = timeout
    @log = []
  end

  # Preenche os campos do destinatário na nota pendente e salva. values: { bairro: 'Centro', numero: '10' }.
  # Levanta SessionExpired (login) ou Error (o que deu errado na tela). Não emite: quem chama emite pela API.
  def fix_invoice!(invoice_id, values)
    values = values.to_h.transform_keys(&:to_sym).slice(*FIELDS.keys).compact_blank
    raise Error, 'Nada para preencher (só bairro, endereço, número e complemento).' if values.empty?
    raise SessionExpired, 'Sem sessão do Tiny no Honey.' if @cookies.blank?

    with_browser do |page|
      open_note(page, invoice_id)
      start_editing(page)
      values.each { |field, value| fill(page, FIELDS.fetch(field), value) }
      save(page)
    end
    true
  end

  private

  def with_browser
    browser = page = Ferrum::Browser.new(**browser_options)
    page.on(:dialog) do |dialog|
      note("Aviso na tela: #{dialog.message.to_s.squish.truncate(200)}")
      @dialogs = Array(@dialogs) << dialog.message.to_s
      dialog.accept
    end
    host = URI(@base_url).host
    @cookies.each do |name, value|
      browser.cookies.set(name:, value:, domain: host, path: '/', secure: @base_url.start_with?('https'))
    end
    yield page
  ensure
    if page && @base_url == BASE_URL
      fresh = browser.cookies.each.select { |c| c.domain.to_s.end_with?('olist.com') }.to_h { |c| [c.name, c.value] } rescue {}
      self.class.merge_cookies!(fresh)
    end
    browser&.quit
  end

  def browser_options
    {
      headless: true, timeout: @timeout, process_timeout: 30, window_size: [1440, 1000],
      browser_path: ENV['TINY_ROBOT_CHROME_PATH'].presence,
      browser_options: { 'no-sandbox' => nil, 'disable-dev-shm-usage' => nil, 'disable-gpu' => nil, 'user-agent' => USER_AGENT }
    }.compact
  end

  def open_note(page, invoice_id)
    url = format(NOTE_URL.sub(BASE_URL, @base_url), id: invoice_id)
    page.go_to(url)
    check_login!(page)
    wait_for(page, 'a nota abrir') { note_loaded?(page) }
    # Nota de outra empresa da conta: troca para a da nota e volta (a troca leva para a página inicial).
    if page_text(page).include?('NotaFiscal não encontrada') && !current_company?(page)
      switch_company(page)
      page.go_to(url)
      check_login!(page)
      wait_for(page, 'a nota abrir') { note_loaded?(page) }
    end
    raise Error, "A nota #{invoice_id} não foi encontrada na empresa #{@cnpj} do Tiny." if page_text(page).include?('NotaFiscal não encontrada')
  end

  def check_login!(page)
    wait_for(page, 'o Tiny carregar', seconds: 15) { page.url.to_s.match?(LOGIN_HOSTS) || page.at_css('body') }
    raise SessionExpired, 'O Tiny mandou para a tela de login.' if page.url.to_s.match?(LOGIN_HOSTS) || page.at_css('input[name=password]')
  end

  # O seletor de empresa só existe com o painel da conta aberto (botão do avatar).
  def current_company?(page)
    open_account_panel(page)
    page.at_css('button[data-olist-company-trigger]').text.include?(@cnpj)
  end

  def open_account_panel(page)
    return if page.at_css('button[data-olist-company-trigger]')

    page.evaluate("document.querySelector('button[data-auxiliary-trigger=user]')?.click()")
    wait_for(page, 'o seletor de empresa aparecer', seconds: 20) { page.at_css('button[data-olist-company-trigger]') }
  end

  def switch_company(page)
    note("Trocando para a empresa #{@cnpj}")
    open_account_panel(page)
    page.evaluate("document.querySelector('button[data-olist-company-trigger]').click()")
    # Clique por JavaScript: a lista fica dentro do painel da conta, que pode estar fechado.
    wait_for(page, "a empresa #{@cnpj} aparecer na lista") do
      page.evaluate(<<~JS)
        (() => {
          const item = [...document.querySelectorAll('button[data-olist-company-item]')].find(b => b.innerText.includes(#{@cnpj.to_json}));
          if (!item) return false;
          item.click();
          return true;
        })()
      JS
    end
    wait_for(page, 'a troca de empresa', seconds: 30) do
      page.evaluate("document.querySelector('button[data-auxiliary-trigger=user]')?.click()") unless page.at_css('button[data-olist-company-trigger]')
      page.at_css('button[data-olist-company-trigger]')&.text&.include?(@cnpj)
    end
  end

  def note_loaded?(page)
    text = page_text(page)
    text.include?('NotaFiscal não encontrada') || editing?(page) || page.evaluate(HAS_EDIT)
  end

  def start_editing(page)
    wait_for(page, 'o botão editar') { page.evaluate(CLICK_EDIT) } unless editing?(page)
    wait_for(page, 'o formulário de edição abrir') { editing?(page) }
  end

  def editing?(page)
    page.evaluate("(() => { const s = document.getElementById('botaoSalvar'); const b = document.getElementById('bairro'); " \
                  'return !!(s && b && s.offsetParent && b.offsetParent); })()')
  end

  def fill(page, id, value)
    note("Preenchendo #{id}: #{value}")
    filled = page.evaluate(<<~JS)
      (() => {
        const el = document.getElementById(#{id.to_json});
        if (!el) return false;
        el.focus();
        el.value = #{value.to_s.to_json};
        ['input', 'change', 'blur'].forEach(t => el.dispatchEvent(new Event(t, { bubbles: true })));
        if (window.jQuery) window.jQuery(el).trigger('change');
        return el.value;
      })()
    JS
    raise Error, "Campo #{id} não encontrado na tela da nota." unless filled
  end

  def save(page)
    @dialogs = []
    before = alert_texts(page)
    note('Salvando')
    page.evaluate("document.getElementById('botaoSalvar').click()")
    # Salvou quando o formulário fecha (volta para a visualização). Recusa vem como aviso (alert) ou mensagem de erro
    # nova na tela (a do erro de autorização anterior já estava lá). Se a tela não der sinal, quem chama confere
    # pela API se gravou.
    error = nil
    deadline = Time.current + 45
    until Time.current > deadline
      error = Array(@dialogs).first.presence || (alert_texts(page) - before).first
      break if error || !editing?(page)

      sleep 0.5
    end
    raise Error, "O Tiny não salvou a nota: #{error.to_s.squish.truncate(200)}" if error && editing?(page)

    note(editing?(page) ? 'A tela não fechou a edição; a API confere se gravou' : 'Salvo')
  rescue Ferrum::NodeNotFoundError, Ferrum::JavaScriptError, Ferrum::NoExecutionContextError,
         Ferrum::ExecutionContextDestroyedError
    note('A página recarregou ao salvar; a API confere se gravou')
  end

  def alert_texts(page)
    Array(page.evaluate(<<~JS))
      (() => {
        const sel = '.alert-danger, .has-error .help-block, .error-message, .toast-error, [role=alert]';
        return [...document.querySelectorAll(sel)].filter(e => e.offsetParent && e.innerText.trim())
          .map(e => e.innerText.trim().slice(0, 300));
      })()
    JS
  end

  def page_text(page) = page.evaluate('document.body ? document.body.innerText : ""').to_s

  def wait_for(page, what, seconds: @timeout)
    deadline = Time.current + seconds
    loop do
      result = begin
        yield
      rescue Ferrum::NodeNotFoundError, Ferrum::JavaScriptError, Ferrum::NoExecutionContextError,
             Ferrum::ExecutionContextDestroyedError
        nil
      end
      return result if result
      raise Error, "Tempo esgotado esperando #{what} (#{page.url})." if Time.current > deadline

      sleep 0.5
    end
  end

  def note(text)
    @log << text
    Rails.logger.info("[TinyWebRobot] #{text}")
  end
end
