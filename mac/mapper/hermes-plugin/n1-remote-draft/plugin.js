import { host, PALETTE_AREA, SESSION_ROW_AREAS } from '@hermes/plugin-sdk'
import { jsx } from 'react/jsx-runtime'

export default {
  id: 'n1-remote-draft',
  name: '斐讯遥控器 · 会话与草稿',
  register(ctx) {
    const marker = '[data-n1-session-id]'
    const modal = '[role="dialog"][data-state="open"], dialog[open]'
    const focused = () => host.state.focusedStoredSessionId.get()
    let disposed = false
    let pending = Promise.resolve()
    const frames = () => new Promise(resolve => window.requestAnimationFrame(() => window.requestAnimationFrame(resolve)))
    const canNavigate = () => !disposed && document.hasFocus() &&
      document.querySelector('[data-slot="composer-dock"]') && !document.querySelector(modal)
    const stillHere = (origin, sidebar) => canNavigate() && focused() === origin && sidebar.isConnected
    const id = row => row?.getAttribute('data-n1-session-id')
    const wrapper = row => row.closest('[data-index]') || row.parentElement
    const scan = (sidebar, origin, direction) => {
      const rows = [...sidebar.querySelectorAll(marker)]
      const matches = rows.filter(row => id(row) === origin)
      if (matches.length !== 1) return {}
      const current = matches[0]
      const next = rows[rows.indexOf(current) + direction]
      return {current, next: next && rows.filter(row => id(row) === id(next)).length === 1 ? next : null}
    }
    const step = async (direction) => {
      if (!canNavigate()) return
      const origin = focused()
      const sidebars = [...document.querySelectorAll('[data-sessions-mode]')].filter(el => el.querySelector(marker))
      if (!origin || sidebars.length !== 1) return
      const [sidebar] = sidebars
      let {current, next} = scan(sidebar, origin, direction)
      if (!current) return
      const virtual = current.closest('[data-index]')?.parentElement
      if (virtual && next?.closest('[data-index]')?.parentElement !== virtual) {
        // Keep the current row mounted while the virtual list renders its neighbours.
        wrapper(current).scrollIntoView({block:'center', inline:'nearest', behavior:'instant'})
        await frames()
        if (!stillHere(origin, sidebar)) return
        ;({current, next} = scan(sidebar, origin, direction))
      }
      if (!next && direction > 0 && current && ['flat','projects','project'].includes(sidebar.dataset.sessionsMode)) {
        const section = current.closest('[data-slot="sidebar-group-content"]')
        const more = [...(section?.children ?? [])].find(el => el.matches(
          'button:not(:disabled)[aria-label="加载更多"],button:not(:disabled)[aria-label="Load more"]'))
        if (more) {
          more.click()
          const until = performance.now() + 2000
          do {
            await frames()
            if (!stillHere(origin, sidebar)) return
            ;({next} = scan(sidebar, origin, direction))
          } while (!next && performance.now() < until)
        }
      }
      if (!next || !next.isConnected || !stillHere(origin, sidebar)) return
      wrapper(next).scrollIntoView({block:'nearest', inline:'nearest', behavior:'instant'})
      // Click follows native resume routing, including profile and lineage handling.
      next.click()
      const until = performance.now() + 2000
      while (stillHere(origin, sidebar) && performance.now() < until) await frames()
    }
    ctx.register({ id: 'session-nav-marker', area: SESSION_ROW_AREAS.leading, data: {
      render: ({sessionId}) => jsx('span', {hidden:true, 'aria-hidden':true, 'data-n1-session-id':sessionId})
    } })
    const clear = () => {
      const editor = document.activeElement
      const dock = editor?.closest('[data-slot="composer-dock"]')
      // On this installed build an edited queue row has its own enabled edit
      // button; the other rows' edit buttons become disabled. Guard the row
      // marker as well, including the one-entry queue case.
      const editing = dock && [...dock.querySelectorAll('[data-slot="status-row"]')]
        .some(row => row.classList.contains('ring-1') && row.classList.contains('ring-inset'))
      if (!dock || !editor.matches('[data-slot="composer-rich-input"]') || editing ||
          document.querySelector(modal)) return Promise.resolve(false)
      return host.composer.setDraft(null, '')
    }
    const onKey = (event) => {
      if (!event.isTrusted || event.isComposing || event.repeat || event.defaultPrevented || !document.hasFocus() ||
          !['F17', 'F18', 'F19'].includes(event.key) || !event.metaKey || !event.ctrlKey || !event.altKey || !event.shiftKey) return
      event.preventDefault()
      event.stopImmediatePropagation()
      if (event.key === 'F19') void clear().catch(() => {})
      else {
        const direction = event.key === 'F17' ? -1 : 1
        pending = pending.then(() => step(direction)).catch(() => {})
      }
    }
    window.addEventListener('keydown', onKey, true)
    ctx.onDispose(() => {
      disposed = true
      window.removeEventListener('keydown', onKey, true)
    })
    ctx.register({ id: 'mode-info', area: PALETTE_AREA, data: {
      id: 'n1-remote.mode-info', label: '斐讯遥控器：查看使用提示',
      run: () => host.notify({ kind: 'info', message: '↑／↓ 按左侧列表逐条进入会话；在输入框中按返回键，可清空未发送草稿。' })
    } })
  }
}
