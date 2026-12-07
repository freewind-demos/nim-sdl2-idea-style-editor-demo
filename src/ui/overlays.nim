# src/ui/overlays.nim
# 顶部工具栏、Find/Replace 搜索条、GotoLine 跳转条、Outline 大纲弹窗与右侧 Keymap 录制边栏渲染模块

import std/[options, tables]
import sdl2
import ../model/types
import ../model/keymap
import ../model/document
import ../model/history
import ../lang/samples
import ./canvas

# 界面面板与按钮配色常量
const
  COL_PANEL_BG* = hex(0x2B2D30)
  COL_PANEL_DARK* = hex(0x242629)
  COL_BORDER* = hex(0x393B40)
  COL_TEXT* = hex(0xDFE1E5)
  COL_TEXT_MUTED* = hex(0x868A91)
  COL_BTN_BG* = hex(0x35373C)
  COL_BTN_ACTIVE* = hex(0x2E436E)
  COL_BTN_BORDER* = hex(0x43454A)
  COL_ACCENT* = hex(0x3574F0)
  COL_INPUT_BG* = hex(0x1E1F22)
  COL_BADGE_BG* = hex(0x31343A)
  COL_BADGE_REC* = hex(0x4D3618)
  COL_BADGE_CONFLICT* = hex(0x522727)
  COL_CONFLICT_TEXT* = hex(0xF7768E)
  COL_KEYCAP_TEXT* = hex(0xA9B7C6)
  COL_SCROLLBAR_SIDE* = hex(0x43454A, 170)

# 当前获得输入焦点的控件目标
type
  InputFocusTarget* = enum
    iftEditor
    iftFindInput
    iftReplaceInput
    iftGotoLineInput

# 绘制一个圆角操作按钮并自动注册点击热区
proc drawButton*(
  canvas: Canvas,
  id: string,
  label: string,
  rect: UiRect,
  active = false,
  muted = false,
): float =
  let bg = if active: COL_BTN_ACTIVE else: COL_BTN_BG
  let border = if active: COL_ACCENT else: COL_BTN_BORDER
  let txtCol = if muted: COL_TEXT_MUTED else: COL_TEXT
  canvas.fillRoundedRect(rect, 5.0, bg)
  canvas.strokeRoundedRect(rect, 5.0, border, 1.0)
  let tw = measureTextWidth(label, canvas.fontSmall)
  canvas.drawText(label, rect.x + (rect.w - tw) * 0.5, rect.y, rect.h, canvas.fontSmall, txtCol)
  canvas.registerHit(id, rect, SDL_SYSTEM_CURSOR_HAND)
  rect.x + rect.w

# 绘制单行文本输入框并支持焦点高亮边框与末尾光标闪烁
proc drawTextInputBox*(
  canvas: Canvas,
  hitId: string,
  value: string,
  placeholder: string,
  rect: UiRect,
  focused: bool,
  caretVisible: bool,
) =
  canvas.fillRoundedRect(rect, 5.0, COL_INPUT_BG)
  canvas.strokeRoundedRect(rect, 5.0, if focused: COL_ACCENT else: COL_BORDER, if focused: 1.5 else: 1.0)
  canvas.pushClip(UiRect(x: rect.x + 6.0, y: rect.y, w: max(0.0, rect.w - 12.0), h: rect.h))
  if value.len > 0:
    canvas.drawText(value, rect.x + 8.0, rect.y, rect.h, canvas.fontSmall, COL_TEXT)
    if focused and caretVisible:
      let tw = measureTextWidth(value, canvas.fontSmall)
      canvas.fillRect(UiRect(x: rect.x + 8.0 + tw + 1.0, y: rect.y + 5.0, w: 1.5, h: rect.h - 10.0), COL_ACCENT)
  else:
    canvas.drawText(placeholder, rect.x + 8.0, rect.y, rect.h, canvas.fontSmall, COL_TEXT_MUTED)
    if focused and caretVisible:
      canvas.fillRect(UiRect(x: rect.x + 8.0, y: rect.y + 5.0, w: 1.5, h: rect.h - 10.0), COL_ACCENT)
  canvas.popClip()
  canvas.registerHit(hitId, rect, SDL_SYSTEM_CURSOR_IBEAM)

# 渲染顶部工具栏：文件名、实时状态胶囊、语言切换器与快捷操作按钮
proc renderToolbar*(
  canvas: Canvas,
  winW: float,
  state: EditorState,
  analysis: AnalysisSnapshot,
): float =
  const BAR_H = 44.0
  canvas.fillRect(UiRect(x: 0, y: 0, w: winW, h: BAR_H), COL_PANEL_BG)
  canvas.fillRect(UiRect(x: 0, y: BAR_H - 1.0, w: winW, h: 1.0), COL_BORDER)

  let norm = normalizeSelections(state.selections, state.text.len)
  let primary = norm[0]
  let lc = lineAndColumn(primary.active, state.text)

  # 左侧标题与实时状态徽章
  var x = 14.0
  let title = "IDEA Keymap"
  canvas.drawText(title, x, 0.0, BAR_H, canvas.fontUiBold, COL_TEXT)
  x += measureTextWidth(title, canvas.fontUiBold) + 12.0

  let filePill = state.language.fileName
  let fileW = measureTextWidth(filePill, canvas.fontMonoSmall) + 16.0
  canvas.fillRoundedRect(UiRect(x: x, y: 10.0, w: fileW, h: 24.0), 4.0, COL_INPUT_BG)
  canvas.strokeRoundedRect(UiRect(x: x, y: 10.0, w: fileW, h: 24.0), 4.0, COL_BORDER)
  canvas.drawText(filePill, x + 8.0, 10.0, 24.0, canvas.fontMonoSmall, hex(0xA9B7C6))
  x += fileW + 10.0

  let posText = "Ln " & $(lc.line + 1) & ", Col " & $(lc.column + 1) & "  |  " &
    analysis.cursorNodeType & "  |  " &
    (if norm.len > 1: "光标 ×" & $norm.len & "  |  " else: "") &
    state.lastActionTitle
  canvas.drawText(posText, x, 0.0, BAR_H, canvas.fontSmall, COL_TEXT_MUTED)

  # 右侧功能按钮（自右向左排列，确保窄窗口也不易挤压标题）
  var rx = winW - 12.0
  let resetW = 52.0
  rx -= resetW
  discard drawButton(canvas, "btn_reset_sample", "重置", UiRect(x: rx, y: 9.0, w: resetW, h: 26.0))
  rx -= 6.0

  let replaceW = 52.0
  rx -= replaceW
  discard drawButton(canvas, "btn_open_replace", "替换", UiRect(x: rx, y: 9.0, w: replaceW, h: 26.0), active = state.activeOverlay == ovReplace)
  rx -= 6.0

  let findW = 52.0
  rx -= findW
  discard drawButton(canvas, "btn_open_find", "查找", UiRect(x: rx, y: 9.0, w: findW, h: 26.0), active = state.activeOverlay == ovFind)
  rx -= 6.0

  if lfOutline in state.language.features:
    let outW = 52.0
    rx -= outW
    discard drawButton(canvas, "btn_toggle_outline", "大纲", UiRect(x: rx, y: 9.0, w: outW, h: 26.0), active = state.activeOverlay == ovOutline)
    rx -= 12.0
  else:
    rx -= 6.0

  # 语言切换按钮组（TypeScript / Python / Go / Markdown / Plain Text）
  for i in countdown(LANGUAGES.len - 1, 0):
    let lang = LANGUAGES[i]
    let lw = measureTextWidth(lang.label, canvas.fontSmall) + 16.0
    rx -= lw
    discard drawButton(
      canvas,
      "lang_" & $lang.id,
      lang.label,
      UiRect(x: rx, y: 9.0, w: lw, h: 26.0),
      active = lang.id == state.language.id,
    )
    rx -= 4.0

  BAR_H

# 渲染内嵌查找与替换条，返回占用的高度
proc renderSearchBar*(
  canvas: Canvas,
  topY: float,
  editorWidth: float,
  state: EditorState,
  focusTarget: InputFocusTarget,
  caretVisible: bool,
): float =
  if state.activeOverlay notin {ovFind, ovReplace}:
    return 0.0
  let isReplace = state.activeOverlay == ovReplace
  let barH = if isReplace: 72.0 else: 38.0
  canvas.fillRect(UiRect(x: 0, y: topY, w: editorWidth, h: barH), COL_PANEL_DARK)
  canvas.fillRect(UiRect(x: 0, y: topY + barH - 1.0, w: editorWidth, h: 1.0), COL_BORDER)

  # 第一行：查找输入框、匹配计数与导航按钮
  var x = 12.0
  discard drawButton(
    canvas,
    "btn_toggle_replace_mode",
    if isReplace: "▾" else: "▸",
    UiRect(x: x, y: topY + 6.0, w: 24.0, h: 26.0),
  )
  x += 30.0
  let inputW = min(260.0, max(120.0, editorWidth - 360.0))
  drawTextInputBox(canvas, "input_find", state.searchQuery, "查找内容...", UiRect(x: x, y: topY + 6.0, w: inputW, h: 26.0), focusTarget == iftFindInput, caretVisible)
  x += inputW + 8.0

  let countLabel =
    if state.searchQuery.len == 0: "0 匹配"
    elif state.searchMatches.len == 0: "无匹配"
    else: $( (if state.activeSearchIndex.isSome: state.activeSearchIndex.get() + 1 else: 1) ) & "/" & $state.searchMatches.len
  canvas.drawText(countLabel, x, topY + 6.0, 26.0, canvas.fontSmall, COL_TEXT_MUTED)
  x += max(56.0, measureTextWidth(countLabel, canvas.fontSmall) + 12.0)

  x = drawButton(canvas, "btn_find_prev", "上一个", UiRect(x: x, y: topY + 6.0, w: 58.0, h: 26.0)) + 6.0
  x = drawButton(canvas, "btn_find_next", "下一个", UiRect(x: x, y: topY + 6.0, w: 58.0, h: 26.0)) + 6.0
  discard drawButton(canvas, "btn_close_overlay", "关闭 ⎋", UiRect(x: max(x, editorWidth - 78.0), y: topY + 6.0, w: 66.0, h: 26.0), muted = true)

  # 第二行：替换输入框与替换按钮
  if isReplace:
    var rx = 42.0
    drawTextInputBox(canvas, "input_replace", state.replaceQuery, "替换为...", UiRect(x: rx, y: topY + 39.0, w: inputW, h: 26.0), focusTarget == iftReplaceInput, caretVisible)
    rx += inputW + 8.0
    rx = drawButton(canvas, "btn_replace_one", "替换", UiRect(x: rx, y: topY + 39.0, w: 58.0, h: 26.0)) + 6.0
    discard drawButton(canvas, "btn_replace_all", "全部替换", UiRect(x: rx, y: topY + 39.0, w: 72.0, h: 26.0))

  barH

# 渲染跳转到指定行输入条
proc renderGotoLineBar*(
  canvas: Canvas,
  topY: float,
  editorWidth: float,
  state: EditorState,
  totalLines: int,
  focusTarget: InputFocusTarget,
  caretVisible: bool,
): float =
  if state.activeOverlay != ovGotoLine:
    return 0.0
  const BAR_H = 38.0
  canvas.fillRect(UiRect(x: 0, y: topY, w: editorWidth, h: BAR_H), COL_PANEL_DARK)
  canvas.fillRect(UiRect(x: 0, y: topY + BAR_H - 1.0, w: editorWidth, h: 1.0), COL_BORDER)

  let label = "跳转到行 (1.." & $totalLines & "):"
  var x = 14.0
  canvas.drawText(label, x, topY, BAR_H, canvas.fontSmall, COL_TEXT)
  x += measureTextWidth(label, canvas.fontSmall) + 10.0

  drawTextInputBox(canvas, "input_goto_line", state.gotoLineInput, "行号", UiRect(x: x, y: topY + 6.0, w: 120.0, h: 26.0), focusTarget == iftGotoLineInput, caretVisible)
  x += 128.0
  x = drawButton(canvas, "btn_goto_confirm", "跳转 ↩", UiRect(x: x, y: topY + 6.0, w: 66.0, h: 26.0), active = true) + 6.0
  discard drawButton(canvas, "btn_close_overlay", "关闭 ⎋", UiRect(x: x, y: topY + 6.0, w: 66.0, h: 26.0), muted = true)

  BAR_H

# 符号种类对应短徽章字母与颜色
proc outlineKindBadge(kind: OutlineItemKind): tuple[tag: string, col: UiColor] =
  case kind
  of okInterface: ("I", hex(0x6AAB73))
  of okClass: ("C", hex(0xCF8E6D))
  of okStruct: ("S", hex(0x2AACB8))
  of okFunction: ("f", hex(0x56A8F5))
  of okMethod: ("m", hex(0x56A8F5))
  of okProperty: ("p", hex(0xC77DBB))
  of okVariable: ("v", hex(0xA9B7C6))
  of okHeading: ("H", hex(0xE0AF68))

# 渲染文件结构大纲浮层弹窗（⌘F12）
proc renderOutlinePopover*(
  canvas: Canvas,
  editorRect: UiRect,
  state: EditorState,
  selectedIdx: int,
) =
  if state.activeOverlay != ovOutline:
    return
  let popW = min(420.0, max(280.0, editorRect.w - 48.0))
  let rowH = 26.0
  let headerH = 34.0
  let items = state.outline.items
  let maxRows = min(14, max(1, items.len))
  let popH = headerH + float(maxRows) * rowH + 10.0
  let popX = editorRect.x + (editorRect.w - popW) * 0.5
  let popY = editorRect.y + 18.0
  let popRect = UiRect(x: popX, y: popY, w: popW, h: popH)

  # 弹窗阴影与底框
  canvas.fillRoundedRect(UiRect(x: popX + 2.0, y: popY + 6.0, w: popW, h: popH), 8.0, rgb(0, 0, 0, 120))
  canvas.fillRoundedRect(popRect, 8.0, COL_PANEL_BG)
  canvas.strokeRoundedRect(popRect, 8.0, COL_BORDER, 1.0)
  canvas.registerHit("outline_popover_bg", popRect, SDL_SYSTEM_CURSOR_ARROW)

  # 弹窗标题栏
  canvas.drawText("大纲 · " & state.language.fileName, popX + 12.0, popY, headerH, canvas.fontUiBold, COL_TEXT)
  discard drawButton(canvas, "btn_close_overlay", "⎋", UiRect(x: popX + popW - 34.0, y: popY + 5.0, w: 24.0, h: 24.0), muted = true)
  canvas.fillRect(UiRect(x: popX, y: popY + headerH - 1.0, w: popW, h: 1.0), COL_BORDER)

  # 大纲条目列表
  let listRect = UiRect(x: popX, y: popY + headerH, w: popW, h: popH - headerH)
  canvas.pushClip(listRect)
  if items.len == 0:
    canvas.drawText("当前文档暂无大纲符号", popX + 14.0, popY + headerH + 6.0, rowH, canvas.fontSmall, COL_TEXT_MUTED)
  else:
    let scrollRow = max(0, selectedIdx - maxRows + 3)
    for idx in scrollRow ..< min(items.len, scrollRow + maxRows):
      let item = items[idx]
      let ry = popY + headerH + 4.0 + float(idx - scrollRow) * rowH
      let rowRect = UiRect(x: popX + 4.0, y: ry, w: popW - 8.0, h: rowH)
      if idx == selectedIdx:
        canvas.fillRoundedRect(rowRect, 4.0, COL_BTN_ACTIVE)
      canvas.registerHit("outline_item_" & $idx, rowRect, SDL_SYSTEM_CURSOR_HAND)

      let badge = outlineKindBadge(item.kind)
      let indent = float(min(5, item.depth)) * 14.0
      let badgeRect = UiRect(x: popX + 12.0 + indent, y: ry + 4.0, w: 18.0, h: 18.0)
      canvas.fillRoundedRect(badgeRect, 3.0, hex(0x1E1F22))
      let bw = measureTextWidth(badge.tag, canvas.fontMonoSmall)
      canvas.drawText(badge.tag, badgeRect.x + (18.0 - bw) * 0.5, badgeRect.y, 18.0, canvas.fontMonoSmall, badge.col)

      canvas.drawText(item.name, badgeRect.x + 24.0, ry, rowH, canvas.fontSmall, COL_TEXT)
      let lnLabel = ":" & $(item.line + 1)
      let lnW = measureTextWidth(lnLabel, canvas.fontMonoSmall)
      canvas.drawText(lnLabel, popX + popW - 14.0 - lnW, ry, rowH, canvas.fontMonoSmall, COL_TEXT_MUTED)
  canvas.popClip()

# 取消选区快捷键下拉预设列表
const CANCEL_PRESETS*: array[4, tuple[label: string, binding: KeyBinding]] = [
  ("⎋ Esc", KeyBinding(code: "Escape", keyLabel: "⎋", modifiers: @[])),
  ("⌃⎋", KeyBinding(code: "Escape", keyLabel: "⎋", modifiers: @[kmCtrl])),
  ("⌥⎋", KeyBinding(code: "Escape", keyLabel: "⎋", modifiers: @[kmAlt])),
  ("⇧⎋", KeyBinding(code: "Escape", keyLabel: "⎋", modifiers: @[kmShift])),
]

# 渲染右侧紧凑命令与快捷键实时录制面板（可垂直滚动）
proc renderKeymapSidebar*(
  canvas: Canvas,
  rect: UiRect,
  state: EditorState,
  sidebarScrollY: var float,
  sidebarContentHeight: var float,
) =
  canvas.fillRect(rect, COL_PANEL_BG)
  canvas.fillRect(UiRect(x: rect.x, y: rect.y, w: 1.0, h: rect.h), COL_BORDER)
  canvas.registerHit("sidebar_bg", rect, SDL_SYSTEM_CURSOR_ARROW)

  # 顶部固定操作条（通用控制 / 清空全部 / 恢复默认）
  const HEADER_H = 38.0
  canvas.fillRect(UiRect(x: rect.x + 1.0, y: rect.y, w: rect.w - 1.0, h: HEADER_H), COL_PANEL_DARK)
  canvas.fillRect(UiRect(x: rect.x + 1.0, y: rect.y + HEADER_H - 1.0, w: rect.w - 1.0, h: 1.0), COL_BORDER)
  canvas.drawText("通用控制", rect.x + 12.0, rect.y, HEADER_H, canvas.fontUiBold, COL_TEXT)
  discard drawButton(canvas, "btn_clear_keymap", "清空全部", UiRect(x: rect.x + rect.w - 134.0, y: rect.y + 7.0, w: 60.0, h: 24.0))
  discard drawButton(canvas, "btn_reset_keymap", "恢复默认", UiRect(x: rect.x + rect.w - 68.0, y: rect.y + 7.0, w: 60.0, h: 24.0))

  # 下方滚动区域
  let bodyRect = UiRect(x: rect.x + 1.0, y: rect.y + HEADER_H, w: rect.w - 1.0, h: max(0.0, rect.h - HEADER_H))
  canvas.pushClip(bodyRect)

  var y = bodyRect.y + 8.0 - sidebarScrollY
  let startY = y

  # 第一行：跳转时同时选中修饰键切换（点击循环切换）
  let selModRect = UiRect(x: rect.x + 10.0, y: y, w: rect.w - 22.0, h: 26.0)
  canvas.drawText("跳转时同时选中", selModRect.x + 4.0, y, 26.0, canvas.fontSmall, COL_TEXT)
  discard drawButton(
    canvas,
    "btn_cycle_sel_mod",
    formatSelectionModifier(state.keymap.selectionModifier),
    UiRect(x: rect.x + rect.w - 122.0, y: y + 1.0, w: 108.0, h: 24.0),
  )
  y += 28.0

  # 第二行：取消选区/多光标预设切换（左点名称执行，右点按钮切换预设）
  let cancelCmdRect = UiRect(x: rect.x + 10.0, y: y, w: rect.w - 134.0, h: 26.0)
  canvas.drawText("取消选区/多光标", cancelCmdRect.x + 4.0, y, 26.0, canvas.fontSmall, COL_TEXT)
  canvas.registerHit("cmd_collapseToSingleCursor", cancelCmdRect, SDL_SYSTEM_CURSOR_HAND)
  let curCancel =
    if cidCollapseToSingleCursor in state.keymap.bindings:
      formatKeyBinding(state.keymap.bindings[cidCollapseToSingleCursor])
    else:
      "无（关闭）"
  discard drawButton(
    canvas,
    "btn_cycle_cancel_key",
    curCancel,
    UiRect(x: rect.x + rect.w - 122.0, y: y + 1.0, w: 108.0, h: 24.0),
  )
  y += 32.0

  # 按分组渲染当前语言启用的命令行：左点命令名直接触发，右点键帽徽章就地录制
  for group in COMMAND_GROUP_ORDER:
    var cmds: seq[CommandSpec] = @[]
    for spec in COMMAND_SPECS:
      if spec.group == group and isCommandEnabledForLanguage(spec.id, state.language.features):
        cmds.add(spec)
    if cmds.len == 0:
      continue

    let groupLabel =
      if lfAst notin state.language.features and group == cgAstBracket:
        "选区与括号"
      else:
        $group
    canvas.fillRect(UiRect(x: rect.x + 10.0, y: y + 19.0, w: rect.w - 22.0, h: 1.0), COL_BORDER)
    canvas.drawText(groupLabel, rect.x + 12.0, y, 20.0, canvas.fontSmall, COL_TEXT_MUTED)
    y += 24.0

    for spec in cmds:
      let rowRect = UiRect(x: rect.x + 8.0, y: y, w: rect.w - 18.0, h: 25.0)
      let isRecording = state.recordingCommand == some(spec.id)
      let conflicts = findConflicts(state.keymap.bindings, spec.id, state.language.features)
      let hasConflict = conflicts.len > 0

      if state.lastTriggeredCommand == some(spec.id):
        canvas.fillRoundedRect(rowRect, 4.0, hex(0x2D333F))

      # 命令名称热区（左键直接执行命令）
      let titleRect = UiRect(x: rowRect.x, y: rowRect.y, w: rowRect.w - 102.0, h: rowRect.h)
      canvas.drawText(spec.title, titleRect.x + 6.0, titleRect.y, titleRect.h, canvas.fontSmall, COL_TEXT)
      canvas.registerHit("cmd_" & $spec.id, titleRect, SDL_SYSTEM_CURSOR_HAND)

      # 快捷键徽章热区（点击进入单键录制模式，录制中再次点击取消）
      let keyStr =
        if isRecording: "按键中..."
        elif spec.id in state.keymap.bindings: formatKeyBinding(state.keymap.bindings[spec.id])
        else: "未绑定"
      let badgeW = max(56.0, min(98.0, measureTextWidth(keyStr, canvas.fontMonoSmall) + 14.0))
      let badgeRect = UiRect(x: rowRect.x + rowRect.w - badgeW - 2.0, y: rowRect.y + 2.0, w: badgeW, h: 21.0)
      let badgeBg =
        if isRecording: COL_BADGE_REC
        elif hasConflict: COL_BADGE_CONFLICT
        else: COL_BADGE_BG
      let badgeBorder =
        if isRecording: hex(0xE0AF68)
        elif hasConflict: COL_CONFLICT_TEXT
        else: COL_BORDER
      let badgeTxtCol =
        if isRecording: hex(0xE0AF68)
        elif hasConflict: COL_CONFLICT_TEXT
        elif spec.id in state.keymap.bindings: COL_KEYCAP_TEXT
        else: COL_TEXT_MUTED

      canvas.fillRoundedRect(badgeRect, 4.0, badgeBg)
      canvas.strokeRoundedRect(badgeRect, 4.0, badgeBorder, 1.0)
      let kw = measureTextWidth(keyStr, canvas.fontMonoSmall)
      canvas.drawText(keyStr, badgeRect.x + (badgeRect.w - kw) * 0.5, badgeRect.y, badgeRect.h, canvas.fontMonoSmall, badgeTxtCol)
      canvas.registerHit("rec_" & $spec.id, badgeRect, SDL_SYSTEM_CURSOR_HAND)

      if hasConflict and not isRecording:
        canvas.drawText("冲突", badgeRect.x - 28.0, rowRect.y, rowRect.h, canvas.fontSmall, COL_CONFLICT_TEXT)

      y += 26.0
    y += 6.0

  sidebarContentHeight = y - startY + 12.0
  let maxSideScroll = max(0.0, sidebarContentHeight - bodyRect.h)
  sidebarScrollY = max(0.0, min(sidebarScrollY, maxSideScroll))

  canvas.popClip()

  # 侧边栏滚动条
  if sidebarContentHeight > bodyRect.h:
    let trackH = bodyRect.h - 8.0
    let thumbH = max(24.0, trackH * (bodyRect.h / sidebarContentHeight))
    let thumbY = bodyRect.y + 4.0 + (sidebarScrollY / max(1.0, maxSideScroll)) * (trackH - thumbH)
    canvas.fillRoundedRect(UiRect(x: rect.x + rect.w - 6.0, y: thumbY, w: 4.0, h: thumbH), 2.0, COL_SCROLLBAR_SIDE)
