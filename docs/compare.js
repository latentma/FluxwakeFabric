// Same periodic neighbors and controller relay rule as Sources/Fluid/{Config,Mesh}.swift.
(() => {
  const $ = id => document.getElementById(id)
  const settings = {nodes: 3, grid: 384, route: 0}
  const positions = [
    [], [[215, 124]], [[75, 124], [355, 124]],
    [[215, 34], [68, 208], [362, 208]],
    [[215, 26], [65, 124], [215, 222], [365, 124]]
  ]
  let zh
  const t = (en, cn) => zh ? cn : en
  // Every supported plane is a whole number of KiB. Avoid rounding fractional MiB.
  const amount = bytes => bytes % 16384 ? `${bytes / 1024} KiB` : `${bytes / 1048576} MiB`

  function draw(nodes, relay) {
    // Count each outgoing pressure plane and velocity plane once per physical hop.
    const links = new Map()
    function add(a, b, count) {
      const pair = [Math.min(a, b), Math.max(a, b)].join('-')
      links.set(pair, (links.get(pair) || 0) + count)
    }
    for (let i = 1; i < nodes; i++) add(0, i, 0)
    for (let i = 0; nodes > 1 && i < nodes; i++) {
      const j = (i + 1) % nodes
      if (relay && i && j) {
        add(i, 0, 2)
        add(0, j, 2)
      } else {
        add(i, j, 2)
      }
    }
    const coords = positions[nodes]
    const labels = coords.map((_, i) => i ? `Mac ${i + 1}` : t('Mac 1 · Host', 'Mac 1 · 主机'))
    const desc = []
    const svg = []
    let total = 0
    for (const [pair, count] of links) {
      total += count
      const [a, b] = pair.split('-').map(Number)
      const [[x, y], [u, v]] = [coords[a], coords[b]]
      const color = count ? '#66e7ce' : '#7089a3'
      svg.push(`<path d="M${x} ${y}L${u} ${v}" stroke="${color}" stroke-width="${2+count}" stroke-dasharray="${count ? 'none' : '5 6'}"/>`)
      if (count) {
        svg.push(`<g transform="translate(${(x+u)/2} ${(y+v)/2})"><circle r="16" fill="#102534" stroke="${color}"/><text y="6">${count}</text></g>`)
      }
      desc.push(`${labels[a]} ↔ ${labels[b]} · ${count} ${t('planes', '个面')}`)
    }
    coords.forEach(([x,y], i) => {
      svg.push(`<g transform="translate(${x} ${y})">
        <rect x="-59" y="-22" width="118" height="44" rx="11" fill="#193048" stroke="${i ? '#76baff' : '#ffc384'}"/>
        <text y="6">${labels[i]}</text></g>`)
    })
    $('network').innerHTML = svg.join('')
    $('network').setAttribute('aria-label', desc.join(', ') || labels[0])
    return total
  }

  function render() {
    const {nodes, grid: n, route} = settings
    const relay = nodes > 2 && route === 1
    const planes = draw(nodes, relay)
    const face = n * n * 4
    const extra = nodes > 1 ? planes - 2 * nodes : 0
    const dimensions = `${n} × ${n} × ${n * 3 / 2}`
    $('route').hidden = nodes <= 2
    $('state').textContent = amount(face * 4 * (n * 3 / 2 / nodes))
    $('origin').textContent = amount(nodes > 1 ? 2 * face : 0)
    $('planes').textContent = String(planes)
    $('traffic').textContent = amount(planes * face)
    $('result').textContent = dimensions + '  ·  ' + (nodes === 1
      ? t('All cells stay on one Mac. No network exchange.', '全部单元留在本机，无跨机通信。')
      : t(`${face / 1024} KiB per plane. ${extra} extra sends via the host (+${amount(extra * face)}).`,
          `每面 ${face / 1024} KiB。主机中继额外转发 ${extra} 个面，增加 ${amount(extra * face)}。`))
    for (const key of Object.keys(settings)) {
      $(key).querySelectorAll('button').forEach(b => {
        b.setAttribute('aria-pressed', String(Number(b.value) === settings[key]))
      })
    }
  }

  const originalTitle = document.title
  function language() {
    zh = location.hash === '#zh' || (!location.hash && navigator.language.startsWith('zh'))
    document.documentElement.lang = t('en', 'zh-CN')
    document.title = t(originalTitle, 'EXO、MLX、JACCL 和 Fluxwake Fabric 怎么选？多台 Mac 协作图解')
    $('lang').lang = t('zh-CN','en')
    $('lang').textContent = t('中文','English')
    document.querySelectorAll('[data-zh]').forEach(el => {
      el.dataset.en ??= el.textContent
      el.textContent = t(el.dataset.en, el.dataset.zh)
    })
    document.querySelectorAll('[data-cn]').forEach(el => {
      el.dataset.original ??= el.getAttribute('href')
      el.href = t(el.dataset.original, el.dataset.cn)
      const image = el.querySelector('img')
      if (image) {
        image.dataset.alt ??= image.alt
        image.alt = t(image.dataset.alt, image.dataset.zhAlt)
        image.src = el.href
      }
    })
    render()
  }
  for (const key of Object.keys(settings)) {
    $(key).querySelectorAll('button').forEach((b, i) => {
      b.value = key === 'route' ? i : Number(b.textContent)
      b.onclick = () => {
        settings[key] = Number(b.value)
        render()
      }
    })
  }
  $('lang').onclick = () => {
    history.replaceState(null, '', location.pathname + location.search + (zh ? '#en' : '#zh'))
    language()
  }
  addEventListener('hashchange', language)
  language()
  $('calc').hidden = false
})()
