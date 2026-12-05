window.__ModuleLoader__.load({
  id: '@local/dsh-composer-capture',
  factory(require) {
    const React = require('react')
    const primitives = require('@deepseek-ai/dsh-client-ui-primitives')
    const h = React.createElement
    const NS = 'composer-capture'

    // The Desktop shell exposes its native host-path bridge; a browser-hosted
    // page does not. Hiding "this window" is only meaningful in Desktop.
    const DESKTOP = (() => {
      try {
        return typeof window !== 'undefined' && window.__DSH_HOST_PATHS__ !== undefined
      } catch {
        return false
      }
    })()

    // ── dictionaries ──────────────────────────────────────────────────────

    const zh = {
      screenshot: '截图',
      screenshotHint: '双击：隐藏本窗口',
      sketch: '草图',
      screenshotTitle: '截图标注',
      sketchTitle: '草图',
      insert: '插入',
      cancel: '取消',
      close: '关闭',
      undo: '撤销',
      clear: '清除',
      pen: '画笔',
      line: '直线',
      arrow: '箭头',
      rectangle: '矩形',
      ellipse: '椭圆',
      text: '文字',
      select: '选择',
      ink: '颜色',
      'color.blue': '蓝色',
      'color.red': '红色',
      'color.orange': '橙色',
      'color.green': '绿色',
      'color.violet': '紫色',
      'color.black': '黑色',
      'color.white': '白色',
      tools: '绘图工具',
      drawingArea: '绘图区域',
      captureUnavailable: '截图服务不可用',
      captureUnsupported: '截图目前只支持 macOS；草图仍然可用。',
      captureFailed: '没有截到图',
      permissionTitle: '需要屏幕录制权限',
      permissionBody: '要截图，请先在系统设置的「屏幕录制」中允许 DeepSeek Harness，然后重新打开应用。',
      openSettings: '打开系统设置',
      attachFailed: '图片没有插入，请再试一次。',
      imageName: '截图',
      sketchName: '草图',
    }
    const en = {
      screenshot: 'Take a screenshot',
      screenshotHint: 'Double-click: hide this window',
      sketch: 'Sketch',
      screenshotTitle: 'Mark up screenshot',
      sketchTitle: 'Sketch',
      insert: 'Insert',
      cancel: 'Cancel',
      close: 'Close',
      undo: 'Undo',
      clear: 'Clear',
      pen: 'Pen',
      line: 'Line',
      arrow: 'Arrow',
      rectangle: 'Rectangle',
      ellipse: 'Ellipse',
      text: 'Text',
      select: 'Select',
      ink: 'Ink color',
      'color.blue': 'Blue',
      'color.red': 'Red',
      'color.orange': 'Orange',
      'color.green': 'Green',
      'color.violet': 'Violet',
      'color.black': 'Black',
      'color.white': 'White',
      tools: 'Drawing tools',
      drawingArea: 'Drawing area',
      captureUnavailable: 'The capture service is unavailable',
      captureUnsupported: 'Screenshots are macOS-only for now; sketching still works.',
      captureFailed: 'The screenshot could not be taken',
      permissionTitle: 'Screen Recording permission needed',
      permissionBody: 'To take a screenshot, allow Screen Recording for DeepSeek Harness in System Settings, then reopen the app.',
      openSettings: 'Open Settings',
      attachFailed: 'The image was not attached. Try again.',
      imageName: 'Screenshot',
      sketchName: 'Sketch',
    }

    // ── styles ────────────────────────────────────────────────────────────

    const styles = `
      .dcc-actions { display: inline-flex; align-items: center; gap: 2px; }
      .dcc-action { width: 28px; height: 28px; padding: 0; color: var(--dsw-alias-label-secondary); border-radius: var(--dsw-radius-md); }
      .dcc-action:hover:not(:disabled) { color: var(--dsw-alias-label-primary); }
      .dcc-action[data-busy='true'] { opacity: .55; }
      .dcc-note { max-width: 220px; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; font-size: 11px; color: var(--dsw-alias-label-tertiary); }

      .dcc-dialog { box-sizing: border-box; gap: 0; width: min(1120px, 94vw); height: auto; max-height: 88vh; padding: 0; }
      .dcc-layout { display: flex; flex-direction: column; max-height: 88vh; min-height: 0; }
      .dcc-head { user-select: none; display: flex; align-items: center; justify-content: space-between; gap: 16px; padding: 16px 20px 12px 24px; flex: none; }
      .dcc-title { margin: 0; font-size: 16px; font-weight: 600; line-height: 22px; color: var(--dsw-alias-label-primary); }
      .dcc-close { width: 32px; height: 32px; min-height: 32px; padding: 0; border-radius: var(--dsw-radius-md); color: var(--dsw-alias-label-tertiary); }
      .dcc-stage { flex: 0 1 auto; min-height: 0; max-height: 62vh; display: flex; align-items: center; justify-content: center; padding: 4px 24px 12px; }
      .dcc-paper { position: relative; display: flex; align-items: center; justify-content: center; min-width: 0; min-height: 0; max-width: 100%; max-height: 100%; border-radius: var(--dsw-radius-lg); overflow: hidden; background: var(--dsw-alias-bg-skeleton); box-shadow: 0 0 0 .5px var(--dsw-alias-border-l2); }
      .dcc-paper[data-blank='true'] { background: #ffffff; }
      .dcc-canvas { display: block; max-width: 100%; max-height: 62vh; touch-action: none; cursor: crosshair; }
      .dcc-canvas[data-tool='text'] { cursor: text; }
      .dcc-canvas[data-tool='select'] { cursor: default; }
      .dcc-selection { position: absolute; z-index: 1; pointer-events: none; border: 1px dashed var(--dsw-alias-state-business-primary); border-radius: 2px; }
      .dcc-textinput { position: absolute; z-index: 2; min-width: 96px; max-width: 70%; padding: 2px 6px; border-radius: 6px; border: .5px solid var(--dsw-alias-border-l2); background: var(--dsw-alias-bg-layer-2); color: var(--dsw-alias-label-primary); font-weight: 600; line-height: 1.25; outline: none; box-shadow: var(--dsw-elevation-soft); }
      .dcc-textinput:focus { box-shadow: 0 0 0 var(--dsw-focus-ring-width) var(--dsw-focus-ring-color); }
      .dcc-foot { user-select: none; flex: none; display: flex; flex-wrap: wrap; align-items: center; justify-content: space-between; gap: 8px 16px; padding: 12px 24px 20px; }
      .dcc-tools { display: flex; flex-wrap: wrap; align-items: center; gap: 4px; min-width: 0; }
      .dcc-tool { width: 32px; height: 32px; min-height: 32px; padding: 0; border-radius: var(--dsw-radius-md); color: var(--dsw-alias-label-tertiary); }
      .dcc-tool[data-active='true'] { color: var(--dsw-alias-label-primary); background: var(--dsw-alias-interactive-bg-hover); }
      .dcc-sep { width: .5px; height: 20px; background: var(--dsw-alias-border-l2); margin: 0 6px; }
      .dcc-palette { display: flex; align-items: center; gap: 2px; }
      .dcc-swatch { width: 24px; height: 24px; min-height: 24px; padding: 0; border-radius: 50%; display: inline-flex; align-items: center; justify-content: center; }
      .dcc-swatch span { width: 14px; height: 14px; border-radius: 50%; box-shadow: 0 0 0 .5px rgba(17, 19, 24, .28); }
      .dcc-swatch[data-active='true'] { box-shadow: inset 0 0 0 1.5px var(--dsw-alias-label-secondary); background: var(--dsw-alias-interactive-bg-hover); }
      .dcc-footer-actions { display: flex; align-items: center; gap: 8px; margin-left: auto; }
      .dcc-error { margin: 0 24px 8px; padding: 8px 12px; border-radius: var(--dsw-radius-md); font-size: 12px; color: var(--dsw-alias-state-error-primary); background: var(--dsw-alias-bg-layer-2); }
      .dcc-permission-actions { display: flex; justify-content: flex-end; gap: 8px; }
    `

    // ── drawing model ─────────────────────────────────────────────────────

    const TOOLS = ['select', 'pen', 'line', 'arrow', 'rectangle', 'ellipse', 'text']
    const PALETTE = [
      { key: 'blue', value: '#4d6bfe' },
      { key: 'red', value: '#e5484d' },
      { key: 'orange', value: '#f5a623' },
      { key: 'green', value: '#30a46c' },
      { key: 'violet', value: '#8e4ec6' },
      { key: 'black', value: '#111318' },
      { key: 'white', value: '#ffffff' },
    ]
    const DEFAULT_INK = PALETTE[0].value

    function lum(hex) {
      const value = hex.replace('#', '')
      const r = parseInt(value.slice(0, 2), 16) / 255
      const g = parseInt(value.slice(2, 4), 16) / 255
      const b = parseInt(value.slice(4, 6), 16) / 255
      return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    // Light ink needs a dark outline to stay legible over light screenshots;
    // everything else keeps the white halo that reads over dark UI.
    function haloFor(ink) {
      return lum(ink) > 0.75 ? 'rgba(17, 19, 24, .55)' : 'rgba(255, 255, 255, .9)'
    }

    function arrowBarbs(from, to, length) {
      const angle = Math.atan2(to[1] - from[1], to[0] - from[0])
      const spread = Math.PI / 7
      return [
        [to[0] - length * Math.cos(angle - spread), to[1] - length * Math.sin(angle - spread)],
        [to[0] - length * Math.cos(angle + spread), to[1] - length * Math.sin(angle + spread)],
      ]
    }

    function drawStrokes(ctx, strokes, width, canvasWidth) {
      // Halos first across every mark, then ink; a later halo must never cover
      // an earlier mark.
      ctx.lineCap = 'round'
      ctx.lineJoin = 'round'
      for (const stroke of strokes) {
        ctx.strokeStyle = haloFor(stroke.ink)
        ctx.fillStyle = haloFor(stroke.ink)
        ctx.lineWidth = Math.max(width + 2.4, width * 1.9)
        paintStroke(ctx, stroke, ctx.lineWidth, canvasWidth, true)
      }
      for (const stroke of strokes) {
        ctx.strokeStyle = stroke.ink
        ctx.fillStyle = stroke.ink
        ctx.lineWidth = width
        paintStroke(ctx, stroke, width, canvasWidth, false)
      }
    }

    function textFont(canvasWidth) {
      const size = Math.max(24, Math.round(canvasWidth / 32))
      return '600 ' + String(size) + 'px -apple-system, BlinkMacSystemFont, "Segoe UI", system-ui, sans-serif'
    }

    function paintStroke(ctx, stroke, width, canvasWidth, halo) {
      if (stroke.tool === 'text') {
        ctx.font = textFont(canvasWidth)
        ctx.textBaseline = 'top'
        if (halo) {
          ctx.lineWidth = Math.max(3, Math.round(canvasWidth / 320))
          ctx.strokeText(stroke.text, stroke.at[0], stroke.at[1])
        } else {
          ctx.fillText(stroke.text, stroke.at[0], stroke.at[1])
        }
        return
      }
      if (stroke.tool === 'pen') {
        const points = stroke.points
        if (points.length < 2) {
          if (halo) return
          ctx.beginPath()
          ctx.arc(points[0][0], points[0][1], width / 2, 0, Math.PI * 2)
          ctx.fill()
          return
        }
        ctx.beginPath()
        ctx.moveTo(points[0][0], points[0][1])
        for (let index = 1; index < points.length; index += 1) ctx.lineTo(points[index][0], points[index][1])
        ctx.stroke()
        return
      }
      const start = stroke.start
      const end = stroke.end
      if (stroke.tool === 'line') {
        ctx.beginPath()
        ctx.moveTo(start[0], start[1])
        ctx.lineTo(end[0], end[1])
        ctx.stroke()
        return
      }
      if (stroke.tool === 'arrow') {
        ctx.beginPath()
        ctx.moveTo(start[0], start[1])
        ctx.lineTo(end[0], end[1])
        ctx.stroke()
        const barbs = arrowBarbs(start, end, Math.max(8, width * 4))
        ctx.beginPath()
        ctx.moveTo(barbs[0][0], barbs[0][1])
        ctx.lineTo(end[0], end[1])
        ctx.lineTo(barbs[1][0], barbs[1][1])
        ctx.stroke()
        return
      }
      const left = Math.min(start[0], end[0])
      const top = Math.min(start[1], end[1])
      const boxWidth = Math.abs(end[0] - start[0])
      const boxHeight = Math.abs(end[1] - start[1])
      ctx.beginPath()
      if (stroke.tool === 'rectangle') {
        ctx.rect(left, top, boxWidth, boxHeight)
      } else {
        ctx.ellipse(left + boxWidth / 2, top + boxHeight / 2, Math.max(boxWidth / 2, .5), Math.max(boxHeight / 2, .5), 0, 0, Math.PI * 2)
      }
      ctx.stroke()
    }

    function loadImage(url) {
      return new Promise((resolve, reject) => {
        const image = new Image()
        image.onload = () => resolve(image)
        image.onerror = () => reject(new Error('image load failed'))
        image.src = url
      })
    }

    function stamp() {
      const now = new Date()
      const pad = (value) => String(value).padStart(2, '0')
      return (
        now.getFullYear() +
        pad(now.getMonth() + 1) +
        pad(now.getDate()) +
        '-' +
        pad(now.getHours()) +
        pad(now.getMinutes()) +
        pad(now.getSeconds())
      )
    }

    function pngBlob(canvas) {
      return new Promise((resolve, reject) => {
        canvas.toBlob((blob) => (blob === null ? reject(new Error('PNG export failed')) : resolve(blob)), 'image/png')
      })
    }

    // ── icons ─────────────────────────────────────────────────────────────

    // The shipped icons are drawn on a 16-unit grid with a 1-unit stroke; a
    // 24-unit glyph with its own stroke math reads as a different weight beside
    // them. This camera follows the same grid and fills the same optical box as
    // the edit (pencil) icon next to it.
    function CameraIcon({ size = 18 }) {
      return h('svg', {
        viewBox: '0 0 16 16',
        width: size,
        height: size,
        fill: 'none',
        stroke: 'currentColor',
        strokeWidth: 1,
        strokeLinecap: 'round',
        strokeLinejoin: 'round',
        'aria-hidden': true,
      }, [
        h('path', { key: 'body', d: 'M5.6 4.6 6.8 2.4h2.4l1.2 2.2h2.1a2 2 0 0 1 2 2v5.4a2 2 0 0 1-2 2H3.5a2 2 0 0 1-2-2V6.6a2 2 0 0 1 2-2h2.1Z' }),
        h('circle', { key: 'lens', cx: 8, cy: 9.5, r: 2.7 }),
      ])
    }

    function ToolIcon({ tool }) {
      const common = { fill: 'none', stroke: 'currentColor', strokeWidth: 1.5, strokeLinecap: 'round', strokeLinejoin: 'round' }
      if (tool === 'text') {
        return h('svg', { viewBox: '0 0 24 24', width: 18, height: 18, 'aria-hidden': true, ...common },
          h('path', { d: 'M5.5 6h13M12 6v13' }, null))
      }
      if (tool === 'select') {
        return h('svg', { viewBox: '0 0 24 24', width: 18, height: 18, 'aria-hidden': true, ...common },
          h('path', { d: 'M6 3.5 18 12l-5.4 1.1L9.8 19 6 3.5Z' }, null))
      }
      const paths = {
        pen: h('path', { key: 'p', d: 'M4 16 14 6a2 2 0 0 1 2.8 0l.7.7a2 2 0 0 1 0 2.8L7.5 19.5 3.5 20.5l.5-4.5Z' }, null),
        line: h('path', { key: 'p', d: 'M5 19 19 5' }, null),
        arrow: h('path', { key: 'p', d: 'M5 19 19 5M11 5h8v8' }, null),
        rectangle: h('rect', { key: 'p', x: 4.5, y: 6, width: 15, height: 12, rx: 1.5 }, null),
        ellipse: h('ellipse', { key: 'p', cx: 12, cy: 12, rx: 8, ry: 6.5 }, null),
      }
      return h('svg', { viewBox: '0 0 24 24', width: 18, height: 18, 'aria-hidden': true, ...common }, paths[tool])
    }

    function ArrowUndoIcon() {
      return h('svg', { viewBox: '0 0 20 20', width: 16, height: 16, 'aria-hidden': true, fill: 'none', stroke: 'currentColor', strokeWidth: 1.5, strokeLinecap: 'round', strokeLinejoin: 'round' },
        h('path', { d: 'M8 5.5 4.5 9 8 12.5M4.5 9h7.2a3.8 3.8 0 0 1 3.8 3.8v.2' }, null))
    }

    // ── sketch dialog ─────────────────────────────────────────────────────

    function SketchDialog({ doc, t, onClose, onInsert }) {
      const [tool, setTool] = React.useState('pen')
      const [ink, setInk] = React.useState(DEFAULT_INK)
      const [marks, setMarks] = React.useState([])
      const [past, setPast] = React.useState([])
      const [draft, setDraft] = React.useState(null)
      const [textEdit, setTextEdit] = React.useState(null)
      const [selectedId, setSelectedId] = React.useState(null)
      const [selectionBox, setSelectionBox] = React.useState(null)
      const [busy, setBusy] = React.useState(false)
      const [error, setError] = React.useState('')
      const canvasRef = React.useRef(null)
      const marksRef = React.useRef(marks)
      const draftRef = React.useRef(draft)
      const textEditRef = React.useRef(textEdit)
      const dragRef = React.useRef(null)
      marksRef.current = marks
      draftRef.current = draft
      textEditRef.current = textEdit

      const markId = () =>
        'm' + Math.random().toString(36).slice(2, 9) + Math.random().toString(36).slice(2, 5)

      const redraw = React.useCallback(() => {
        const canvas = canvasRef.current
        if (canvas === null) return
        const ctx = canvas.getContext('2d')
        ctx.setTransform(1, 0, 0, 1, 0, 0)
        ctx.clearRect(0, 0, canvas.width, canvas.height)
        if (doc.image !== null) ctx.drawImage(doc.image, 0, 0, canvas.width, canvas.height)
        else {
          ctx.fillStyle = '#ffffff'
          ctx.fillRect(0, 0, canvas.width, canvas.height)
        }
        const all = draftRef.current === null ? marksRef.current : [...marksRef.current, draftRef.current]
        drawStrokes(ctx, all, Math.max(2, Math.round((canvas.width / 900) * 3)), canvas.width)
      }, [doc])

      React.useEffect(() => {
        const canvas = canvasRef.current
        if (canvas === null) return
        canvas.width = doc.width
        canvas.height = doc.height
        redraw()
      }, [doc, redraw])

      React.useEffect(() => {
        redraw()
      }, [marks, draft, redraw])

      React.useEffect(() => {
        clearSelection()
        // A new document invalidates any selection from the previous one.
      }, [doc])

      const point = (event) => {
        const canvas = canvasRef.current
        if (canvas === null) return [0, 0]
        const rect = canvas.getBoundingClientRect()
        return [
          Math.min(Math.max((event.clientX - rect.left) * (canvas.width / rect.width), 0), canvas.width),
          Math.min(Math.max((event.clientY - rect.top) * (canvas.height / rect.height), 0), canvas.height),
        ]
      }

      const boundsFor = (mark) => {
        const canvas = canvasRef.current
        if (canvas === null) return { x: 0, y: 0, w: 1, h: 1 }
        const ctx = canvas.getContext('2d')
        const pad = 8
        if (mark.tool === 'text') {
          ctx.save()
          ctx.font = textFont(canvas.width)
          ctx.textBaseline = 'top'
          const metrics = ctx.measureText(mark.text)
          ctx.restore()
          const size = Math.max(24, Math.round(canvas.width / 32))
          return { x: mark.at[0] - pad, y: mark.at[1] - pad, w: metrics.width + pad * 2, h: size + pad * 2 }
        }
        let xs = []
        let ys = []
        if (mark.tool === 'pen') {
          for (const location of mark.points) {
            xs.push(location[0])
            ys.push(location[1])
          }
        } else {
          xs = [mark.start[0], mark.end[0]]
          ys = [mark.start[1], mark.end[1]]
          if (mark.tool === 'arrow') {
            const width = Math.max(2, Math.round((canvas.width / 900) * 3))
            for (const barb of arrowBarbs(mark.start, mark.end, Math.max(8, width * 4))) {
              xs.push(barb[0])
              ys.push(barb[1])
            }
          }
        }
        const left = Math.min(...xs)
        const top = Math.min(...ys)
        return { x: left - pad, y: top - pad, w: Math.max(...xs) - left + pad * 2, h: Math.max(...ys) - top + pad * 2 }
      }

      const inside = (bounds, at) =>
        at[0] >= bounds.x && at[0] <= bounds.x + bounds.w && at[1] >= bounds.y && at[1] <= bounds.y + bounds.h

      const hitTest = (at) => {
        const list = marksRef.current
        for (let index = list.length - 1; index >= 0; index -= 1) {
          if (inside(boundsFor(list[index]), at)) return list[index]
        }
        return null
      }

      const clearSelection = () => {
        setSelectedId(null)
        setSelectionBox(null)
      }

      const showSelection = (mark) => {
        setSelectedId(mark.id)
        const canvas = canvasRef.current
        if (canvas === null) return
        const bounds = boundsFor(mark)
        const rect = canvas.getBoundingClientRect()
        const scale = rect.width / canvas.width
        setSelectionBox({
          left: bounds.x * scale,
          top: bounds.y * scale,
          width: bounds.w * scale,
          height: bounds.h * scale,
        })
      }

      const translate = (mark, dx, dy) => {
        if (mark.tool === 'pen') {
          return {
            ...mark,
            points: mark.points.map((location) => [location[0] + dx, location[1] + dy]),
            start: [mark.start[0] + dx, mark.start[1] + dy],
            end: [mark.end[0] + dx, mark.end[1] + dy],
          }
        }
        if (mark.tool === 'text') return { ...mark, at: [mark.at[0] + dx, mark.at[1] + dy] }
        return {
          ...mark,
          start: [mark.start[0] + dx, mark.start[1] + dy],
          end: [mark.end[0] + dx, mark.end[1] + dy],
        }
      }

      const commit = (next) => {
        if (next === marksRef.current) return
        setPast((history) => [...history.slice(-99), marksRef.current])
        setMarks(next)
      }

      const undo = () => {
        if (past.length === 0) return
        const previous = past[past.length - 1]
        setPast((history) => history.slice(0, -1))
        setMarks(previous)
        clearSelection()
      }

      const deleteSelected = () => {
        if (selectedId === null) return
        commit(marksRef.current.filter((mark) => mark.id !== selectedId))
        clearSelection()
      }

      const chooseTool = (value) => {
        setTool(value)
        if (value !== 'select') clearSelection()
      }

      const chooseInk = (value) => {
        if (selectedId !== null) {
          commit(marksRef.current.map((mark) => (mark.id === selectedId ? { ...mark, ink: value } : mark)))
        }
        setInk(value)
      }

      const beginTextAt = (at) => {
        const canvas = canvasRef.current
        if (canvas === null) return
        const rect = canvas.getBoundingClientRect()
        const scale = rect.width / canvas.width
        const fontSize = Math.max(12, Math.min(44, Math.max(24, Math.round(canvas.width / 32)) * scale))
        clearSelection()
        setTextEdit({ id: null, at, value: '', ink, left: at[0] * scale, top: at[1] * scale, fontSize })
      }

      const editText = (mark) => {
        const canvas = canvasRef.current
        if (canvas === null) return
        const rect = canvas.getBoundingClientRect()
        const scale = rect.width / canvas.width
        const fontSize = Math.max(12, Math.min(44, Math.max(24, Math.round(canvas.width / 32)) * scale))
        showSelection(mark)
        setTextEdit({ id: mark.id, at: mark.at, value: mark.text, ink: mark.ink, left: mark.at[0] * scale, top: mark.at[1] * scale, fontSize })
      }

      const commitText = () => {
        const edit = textEditRef.current
        if (edit === null) return
        const value = edit.value.trim()
        if (edit.id !== null) {
          if (value === '') commit(marksRef.current.filter((mark) => mark.id !== edit.id))
          else commit(marksRef.current.map((mark) => (mark.id === edit.id ? { ...mark, text: value } : mark)))
        } else if (value !== '') {
          commit([
            ...marksRef.current,
            { id: markId(), tool: 'text', at: edit.at, text: value, ink: edit.ink },
          ])
        }
        setTextEdit(null)
        clearSelection()
      }

      const cancelText = () => {
        setTextEdit(null)
        clearSelection()
      }

      const onPointerDown = (event) => {
        if (event.button !== 0) return
        if (textEditRef.current !== null) return
        event.preventDefault()
        try {
          canvasRef.current?.setPointerCapture?.(event.pointerId)
        } catch {}
        const at = point(event)
        if (tool === 'select') {
          const hit = hitTest(at)
          if (hit === null) {
            clearSelection()
            return
          }
          showSelection(hit)
          dragRef.current = { id: hit.id, start: at, before: marksRef.current, original: hit, moved: false }
          return
        }
        if (tool === 'text') {
          beginTextAt(at)
          return
        }
        setDraft({ tool, ink, points: [at], start: at, end: at })
      }

      const onPointerMove = (event) => {
        const drag = dragRef.current
        if (drag !== null) {
          const at = point(event)
          const dx = at[0] - drag.start[0]
          const dy = at[1] - drag.start[1]
          if (!drag.moved && Math.abs(dx) + Math.abs(dy) < 1) return
          if (!drag.moved) {
            drag.moved = true
            setPast((history) => [...history.slice(-99), drag.before])
          }
          const moved = translate(drag.original, dx, dy)
          setMarks(marksRef.current.map((mark) => (mark.id === drag.id ? moved : mark)))
          const canvas = canvasRef.current
          if (canvas !== null) {
            const bounds = boundsFor(moved)
            const rect = canvas.getBoundingClientRect()
            const scale = rect.width / canvas.width
            setSelectionBox({
              left: bounds.x * scale,
              top: bounds.y * scale,
              width: bounds.w * scale,
              height: bounds.h * scale,
            })
          }
          return
        }
        if (draftRef.current === null) return
        const at = point(event)
        const current = draftRef.current
        setDraft(
          current.tool === 'pen'
            ? { ...current, points: [...current.points, at], end: at }
            : { ...current, end: at }
        )
      }

      const finish = (event) => {
        if (dragRef.current !== null) {
          dragRef.current = null
          try {
            canvasRef.current?.releasePointerCapture?.(event.pointerId)
          } catch {}
          return
        }
        const current = draftRef.current
        if (current === null) return
        try {
          canvasRef.current?.releasePointerCapture?.(event.pointerId)
        } catch {}
        const end = current.end
        const start = current.start
        const meaningful =
          current.tool === 'pen'
            ? current.points.length > 1
            : Math.abs(end[0] - start[0]) >= 4 || Math.abs(end[1] - start[1]) >= 4
        if (meaningful) {
          const mark = { ...current, id: markId() }
          commit([...marksRef.current, mark])
        }
        setDraft(null)
      }

      const onDoubleClick = (event) => {
        if (tool !== 'select') return
        const hit = hitTest(point(event))
        if (hit !== null && hit.tool === 'text') {
          event.preventDefault()
          editText(hit)
        }
      }

      const clear = () => {
        if (marksRef.current.length === 0) return
        commit([])
        setDraft(null)
        setTextEdit(null)
        clearSelection()
      }

      const insert = async () => {
        if (busy) return
        if (textEditRef.current !== null) {
          commitText()
          await new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(resolve)))
        }
        const canvas = canvasRef.current
        if (canvas === null) return
        setBusy(true)
        setError('')
        try {
          // A Retina screenshot can be far larger than any model needs; cap the
          // long edge so the upload stays inside the attachment byte limits.
          const scale = Math.min(1, 2560 / Math.max(canvas.width, canvas.height))
          const exportCanvas = document.createElement('canvas')
          exportCanvas.width = Math.max(1, Math.round(canvas.width * scale))
          exportCanvas.height = Math.max(1, Math.round(canvas.height * scale))
          exportCanvas.getContext('2d').drawImage(canvas, 0, 0, exportCanvas.width, exportCanvas.height)
          const blob = await pngBlob(exportCanvas)
          await onInsert(blob)
        } catch (failure) {
          console.error('[composer-capture] insert failed', failure)
          setError(t('attachFailed'))
          setBusy(false)
        }
      }

      const captureKey = (event) => {
        const target = event.target
        if (target !== null && (target.tagName === 'INPUT' || target.tagName === 'TEXTAREA')) return
        if (event.key === 'Escape') {
          event.preventDefault()
          event.stopPropagation()
          if (selectedId !== null) clearSelection()
          else onClose()
          return
        }
        if ((event.key === 'Backspace' || event.key === 'Delete') && selectedId !== null) {
          event.preventDefault()
          deleteSelected()
          return
        }
        if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 'z') {
          event.preventDefault()
          undo()
        }
      }

      const editing = textEdit !== null

      return h(primitives.Modal, {
        open: true,
        headless: true,
        onClose,
        title: t(doc.titleKey),
        className: 'dcc-dialog',
      }, h('div', { className: 'dcc-layout', onKeyDownCapture: captureKey }, [
        h('div', { key: 'head', className: 'dcc-head' }, [
          h('h2', { key: 'title', className: 'dcc-title' }, t(doc.titleKey)),
          h(primitives.Button, {
            key: 'close',
            variant: 'ghost',
            className: 'dcc-close',
            'aria-label': t('close'),
            onClick: onClose,
          }, h(primitives.IconCloseOutlineRegular, { size: 18 })),
        ]),
        error === ''
          ? null
          : h('p', { key: 'error', className: 'dcc-error', role: 'alert' }, error),
        h('div', { key: 'stage', className: 'dcc-stage' },
          h('div', { className: 'dcc-paper', 'data-blank': doc.image === null ? 'true' : 'false' },
            h('canvas', {
              ref: canvasRef,
              className: 'dcc-canvas',
              'data-tool': tool,
              role: 'img',
              'aria-label': t('drawingArea'),
              onPointerDown,
              onPointerMove,
              onPointerUp: finish,
              onPointerCancel: finish,
              onDoubleClick,
            }),
            selectionBox !== null && !editing
              ? h('div', { key: 'selection', className: 'dcc-selection', style: selectionBox })
              : null,
            editing
              ? h('input', {
                  key: 'text-input',
                  className: 'dcc-textinput',
                  style: { left: textEdit.left + 'px', top: textEdit.top + 'px', fontSize: textEdit.fontSize + 'px' },
                  value: textEdit.value,
                  autoFocus: true,
                  'aria-label': t('text'),
                  onFocus: (event) => {
                    if (textEdit.id !== null) event.currentTarget.select()
                  },
                  onChange: (event) => setTextEdit((current) => (current === null ? current : { ...current, value: event.target.value })),
                  onBlur: commitText,
                  onKeyDown: (event) => {
                    if (event.key === 'Enter') {
                      event.preventDefault()
                      commitText()
                    } else if (event.key === 'Escape') {
                      event.preventDefault()
                      event.stopPropagation()
                      cancelText()
                    }
                  },
                })
              : null
          )
        ),
        h('div', { key: 'foot', className: 'dcc-foot' }, [
          h('div', { key: 'tools', className: 'dcc-tools', role: 'toolbar', 'aria-label': t('tools') },
            TOOLS.map((value) =>
              h(primitives.Tooltip, { key: value, label: t(value), side: 'top', portal: true },
                h(primitives.Button, {
                  variant: 'ghost',
                  className: 'dcc-tool',
                  'data-active': tool === value ? 'true' : 'false',
                  'aria-label': t(value),
                  'aria-pressed': tool === value,
                  onClick: () => chooseTool(value),
                }, h(ToolIcon, { tool: value }))
              )
            )
          ),
          h('div', { key: 'palette', className: 'dcc-palette', role: 'radiogroup', 'aria-label': t('ink') },
            PALETTE.map((color) =>
              h(primitives.Tooltip, { key: color.key, label: t('color.' + color.key), side: 'top', portal: true },
                h(primitives.Button, {
                  variant: 'ghost',
                  className: 'dcc-swatch',
                  'data-active': ink === color.value ? 'true' : 'false',
                  'aria-label': t('color.' + color.key),
                  'aria-checked': ink === color.value,
                  role: 'radio',
                  onClick: () => chooseInk(color.value),
                }, h('span', { style: { background: color.value } }))
              )
            )
          ),
          h('div', { key: 'tail', className: 'dcc-tools' }, [
            h(primitives.Tooltip, { key: 'undo', label: t('undo'), side: 'top', portal: true },
              h(primitives.Button, {
                variant: 'ghost',
                className: 'dcc-tool',
                'aria-label': t('undo'),
                disabled: past.length === 0,
                onClick: undo,
              }, h(ArrowUndoIcon, null))),
            h(primitives.Tooltip, { key: 'clear', label: t('clear'), side: 'top', portal: true },
              h(primitives.Button, {
                variant: 'ghost',
                className: 'dcc-tool',
                'aria-label': t('clear'),
                disabled: marks.length === 0,
                onClick: clear,
              }, h(primitives.IconTrashOutlineRegular, { size: 16 }))),
          ]),
          h('div', { key: 'actions', className: 'dcc-footer-actions' }, [
            h(primitives.Button, { key: 'cancel', variant: 'outline', onClick: onClose }, t('cancel')),
            h(primitives.Button, { key: 'insert', variant: 'primary', disabled: busy, onClick: insert }, t('insert')),
          ]),
        ]),
      ]))
    }

    // ── permission dialog ─────────────────────────────────────────────────

    function PermissionDialog({ t, onClose, onOpenSettings }) {
      return h(primitives.Modal, {
        open: true,
        onClose,
        closeLabel: t('close'),
        title: t('permissionTitle'),
        footer: h('div', { className: 'dcc-permission-actions' }, [
          h(primitives.Button, { key: 'cancel', variant: 'outline', onClick: onClose }, t('cancel')),
          h(primitives.Button, { key: 'settings', variant: 'primary', onClick: onOpenSettings }, t('openSettings')),
        ]),
      }, h('p', { style: { margin: 0, color: 'var(--dsw-alias-label-secondary)', fontSize: 13, lineHeight: '20px' } }, t('permissionBody')))
    }

    // ── composer entry ────────────────────────────────────────────────────

    function CaptureEntry({ sessionId, inputActions, t, capture, attach, openSettings }) {
      const [busy, setBusy] = React.useState(false)
      const [doc, setDoc] = React.useState(null)
      const [permission, setPermission] = React.useState(false)
      const [notice, setNotice] = React.useState('')
      const alive = React.useRef(true)
      const clickTimer = React.useRef(null)
      React.useEffect(() => () => {
        alive.current = false
        if (clickTimer.current !== null) clearTimeout(clickTimer.current)
      }, [])

      const flash = (text) => {
        setNotice(text)
        setTimeout(() => {
          setNotice((current) => (current === text ? '' : current))
        }, 6000)
      }

      const startScreenshot = async (hideSelf) => {
        if (busy) return
        setBusy(true)
        setNotice('')
        try {
          const reply = await capture({ mode: 'interactive', hideSelf: hideSelf && DESKTOP })
          if (!alive.current) return
          if (reply === null) return
          if (reply.reason === 'cancelled') return
          if (reply.reason === 'permission') {
            setPermission(true)
            return
          }
          if (reply.reason === 'unsupported') {
            flash(t('captureUnsupported'))
            return
          }
          if (!reply.ok || reply.url === undefined) {
            flash(t('captureFailed'))
            return
          }
          const image = await loadImage(reply.url)
          if (!alive.current) return
          // Retina captures can be 5000px wide; cap the working surface at the
          // same long edge the export uses so drawing stays responsive.
          const naturalWidth = image.naturalWidth || reply.width || 1200
          const naturalHeight = image.naturalHeight || reply.height || 800
          const scale = Math.min(1, 2560 / Math.max(naturalWidth, naturalHeight))
          setDoc({
            image,
            width: Math.max(1, Math.round(naturalWidth * scale)),
            height: Math.max(1, Math.round(naturalHeight * scale)),
            titleKey: 'screenshotTitle',
            name: t('imageName') + ' ' + stamp(),
          })
        } catch (failure) {
          console.error('[composer-capture] capture failed', failure)
          if (alive.current) flash(t('captureUnavailable'))
        } finally {
          if (alive.current) setBusy(false)
        }
      }

      // One click captures and keeps the app on screen. A double-click hides
      // this window first, so the capture cannot contain the conversation the
      // screenshot is meant to show somewhere else. The timer keeps the single
      // click from firing on the first half of a double-click.
      const onScreenshotClick = (event) => {
        if (busy) return
        if (event.detail > 1) {
          if (clickTimer.current !== null) {
            clearTimeout(clickTimer.current)
            clickTimer.current = null
          }
          startScreenshot(true)
          return
        }
        if (clickTimer.current !== null) clearTimeout(clickTimer.current)
        clickTimer.current = setTimeout(() => {
          clickTimer.current = null
          startScreenshot(false)
        }, 240)
      }

      const startSketch = () => {
        if (busy) return
        setNotice('')
        setDoc({ image: null, width: 1200, height: 800, titleKey: 'sketchTitle', name: t('sketchName') + ' ' + stamp() })
      }

      const screenshotLabel = DESKTOP ? t('screenshot') + ' · ' + t('screenshotHint') : t('screenshot')

      const insert = async (blob) => {
        const ok = await attach(inputActions, blob, doc.name + '.png')
        if (!ok) throw new Error('draft refused the attachment')
        setDoc(null)
      }

      return h(React.Fragment, null, [
        h('style', { key: 'style' }, styles),
        h('div', { key: 'actions', className: 'dcc-actions' }, [
          h(primitives.Tooltip, { key: 'shot', label: screenshotLabel, side: 'top', portal: true },
            h(primitives.Button, {
              variant: 'ghost',
              className: 'dcc-action',
              'data-busy': busy ? 'true' : 'false',
              'aria-label': screenshotLabel,
              disabled: busy,
              onMouseDown: (event) => event.preventDefault(),
              onClick: onScreenshotClick,
            }, h(CameraIcon, { size: 18 }))
          ),
          h(primitives.Tooltip, { key: 'sketch', label: t('sketch'), side: 'top', portal: true },
            h(primitives.Button, {
              variant: 'ghost',
              className: 'dcc-action',
              'aria-label': t('sketch'),
              onMouseDown: (event) => event.preventDefault(),
              onClick: startSketch,
            }, h(primitives.IconEditOutlineRegular, { size: 18 }))
          ),
          notice === '' ? null : h('span', { key: 'notice', className: 'dcc-note', role: 'status', title: notice }, notice),
        ]),
        doc === null ? null : h(SketchDialog, {
          key: 'dialog',
          doc,
          t,
          onClose: () => setDoc(null),
          onInsert: insert,
        }),
        permission ? h(PermissionDialog, {
          key: 'permission',
          t,
          onClose: () => setPermission(false),
          onOpenSettings: () => {
            setPermission(false)
            openSettings()
          },
        }) : null,
      ])
    }

    // ── plugin ────────────────────────────────────────────────────────────

    return {
      inject: ['slots', 'sessions', 'locale'],
      apply(ctx) {
        ctx.effect(() => ctx.locale.register(NS, { zh, en }))
        const t = ctx.locale.bind(NS)

        const post = async (path, body) => {
          const response = await fetch('/composer-capture' + path, {
            method: 'POST',
            headers: { 'content-type': 'application/json' },
            body: JSON.stringify(body ?? {}),
          })
          const type = response.headers.get('content-type') ?? ''
          if (!type.includes('application/json')) throw new Error('capture route unavailable')
          return response.json()
        }

        ctx.slots.inject('conversation.input.left', () =>
          ctx.slots.register(
            {
              name: 'conversation.input.left',
              id: 'composer-capture',
              order: 10,
              locale: NS,
              inject: (sessionId) => {
                const scope = ctx.sessions.scope(sessionId)
                const conversation = scope?.get('conversation')
                return {
                  t,
                  capture: (request) => post('/screenshot', request),
                  openSettings: () => {
                    post('/open-settings', {}).catch(() => {})
                  },
                  attach: async (inputActions, blob, name) => {
                    if (conversation === undefined) throw new Error('conversation service unavailable')
                    const file = new File([blob], name, { type: 'image/png' })
                    const snapshot = ctx.sessions.binding(sessionId)?.session?.getSnapshot()
                    const ordinary = snapshot?.subagent === null
                    const drafts = conversation.createDrafts(sessionId, [file], ordinary)
                    const accepted = inputActions.addAttachments(drafts.map((draft) => draft.id))
                    if (!accepted) conversation.releaseDraftAttachments(drafts)
                    return accepted
                  },
                }
              },
            },
            CaptureEntry
          )
        )
      },
    }
  },
})