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
      return { current, next: next && rows.filter(row => id(row) === id(next)).length === 1 ? next : null }
    }
    const step = async (direction) => {
      if (!canNavigate()) return
      const origin = focused()
      const sidebars = [...document.querySelectorAll('[data-sessions-mode]')].filter(el => el.querySelector(marker))
      if (!origin || sidebars.length !== 1) return
      const [sidebar] = sidebars
      let { current, next } = scan(sidebar, origin, direction)
      if (!current) return
      const virtual = current.closest('[data-index]')?.parentElement
      if (virtual && next?.closest('[data-index]')?.parentElement !== virtual) {
        wrapper(current).scrollIntoView({ block: 'center', inline: 'nearest', behavior: 'instant' })
        await frames()
        if (!stillHere(origin, sidebar)) return
        ;({ current, next } = scan(sidebar, origin, direction))
      }
      if (!next && direction > 0 && current && ['flat', 'projects', 'project'].includes(sidebar.dataset.sessionsMode)) {
        const section = current.closest('[data-slot="sidebar-group-content"]')
        const more = [...(section?.children ?? [])].find(el => el.matches(
          'button:not(:disabled)[aria-label="加载更多"],button:not(:disabled)[aria-label="Load more"]'))
        if (more) {
          more.click()
          const until = performance.now() + 2000
          do {
            await frames()
            if (!stillHere(origin, sidebar)) return
            ;({ next } = scan(sidebar, origin, direction))
          } while (!next && performance.now() < until)
        }
      }
      if (!next || !next.isConnected || !stillHere(origin, sidebar)) return
      wrapper(next).scrollIntoView({ block: 'nearest', inline: 'nearest', behavior: 'instant' })
      next.click()
      const until = performance.now() + 2000
      while (stillHere(origin, sidebar) && performance.now() < until) await frames()
    }

    ctx.register({
      id: 'session-nav-marker',
      area: SESSION_ROW_AREAS.leading,
      data: {
        render: ({ sessionId }) => jsx('span', { hidden: true, 'aria-hidden': true, 'data-n1-session-id': sessionId })
      }
    })

    const clear = () => {
      const editor = document.activeElement
      const dock = editor?.closest('[data-slot="composer-dock"]')
      const editing = dock && [...dock.querySelectorAll('[data-slot="status-row"]')]
        .some(row => row.classList.contains('ring-1') && row.classList.contains('ring-inset'))
      if (!dock || !editor.matches('[data-slot="composer-rich-input"]') || editing ||
          document.querySelector(modal)) return Promise.resolve(false)
      return host.composer.setDraft(null, '')
    }

    const steerLatestQueue = () => {
      if (disposed || !document.hasFocus() || document.querySelector(modal)) return false
      const dock = document.querySelector('[data-slot="composer-dock"]')
      if (!dock) return false
      const rows = [...dock.querySelectorAll('[data-slot="status-row"]')]
      if (!rows.length) {
        host.notify?.({ kind: 'info', message: '当前没有排队中的消息。' })
        return false
      }
      const latest = rows[rows.length - 1]
      const steerBtn = [...latest.querySelectorAll('button:not(:disabled)')].find(btn => {
        const label = `${btn.getAttribute('aria-label') || ''} ${btn.title || ''} ${btn.textContent || ''}`.toLowerCase()
        return /steer|引导|插队|立即发送|send now|edit|编辑/.test(label)
      })
      if (steerBtn) {
        steerBtn.click()
        return true
      }
      host.notify?.({ kind: 'info', message: '未找到可用的排队引导按钮。' })
      return false
    }

    const openPalette = () => {
      if (disposed || !document.hasFocus()) return false
      if (typeof host?.palette?.open === 'function') {
        host.palette.open()
        return true
      }
      const trigger = document.querySelector(
        'button[aria-label*="命令"],button[aria-label*="Command"],button[aria-label*="Palette"],button[data-slot="command-palette-trigger"]'
      )
      if (trigger) {
        trigger.click()
        return true
      }
      // Fallback: dispatch Cmd+K shortcut inside Hermes window.
      window.dispatchEvent(new KeyboardEvent('keydown', {
        key: 'k',
        code: 'KeyK',
        metaKey: true,
        bubbles: true,
        cancelable: true,
      }))
      return true
    }

    const onKey = (event) => {
      if (!event.isTrusted || event.isComposing || event.repeat || event.defaultPrevented || !document.hasFocus() ||
          !['F16', 'F17', 'F18', 'F19', 'F20', 'F21'].includes(event.key) ||
          !event.metaKey || !event.ctrlKey || !event.altKey || !event.shiftKey) return
      event.preventDefault()
      event.stopImmediatePropagation()
      if (event.key === 'F19') {
        void clear().catch(() => {})
      } else if (event.key === 'F20') {
        steerLatestQueue()
      } else if (event.key === 'F16' || event.key === 'F21') {
        openPalette()
      } else {
        const direction = event.key === 'F17' ? -1 : 1
        pending = pending.then(() => step(direction)).catch(() => {})
      }
    }

    window.addEventListener('keydown', onKey, true)
    ctx.onDispose(() => {
      disposed = true
      window.removeEventListener('keydown', onKey, true)
    })

    ctx.register({
      id: 'mode-info',
      area: PALETTE_AREA,
      data: {
        id: 'n1-remote.mode-info',
        label: '斐讯遥控器：查看使用提示',
        run: () => host.notify({
          kind: 'info',
          message: '↑／↓ 切换相邻会话；返回清空未发送草稿；菜单引导最新排队消息，长按菜单打开命令面板。'
        })
      }
    })
  }
}
