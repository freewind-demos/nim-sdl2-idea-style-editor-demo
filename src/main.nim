# src/main.nim
# Nim 桌面版 IDEA 风格代码编辑器主入口：SDL2 事件泵、快捷键与 IME 路由、多光标/浮层协调及 60fps 渲染循环

import std/[options, parseutils, strutils, tables, times]
import sdl2
import ./model/[types, keymap, document, history]
import ./lang/[analyzer, formatter, samples]
import ./ui/[canvas, editor_view, overlays]

# 右侧快捷键面板宽度与默认窗口尺寸
const
  SIDEBAR_WIDTH = 344.0
  INIT_WIN_W = 1320
  INIT_WIN_H = 820

# 将 SDL2 扫描码转换为标准物理键码名与展示符号
proc scancodeToInfo(sc: Scancode): tuple[code, label: string, isModifier: bool] =
  let codeInt = int(sc)
  if codeInt >= int(SDL_SCANCODE_A) and codeInt <= int(SDL_SCANCODE_Z):
    let ch = chr(ord('A') + (codeInt - int(SDL_SCANCODE_A)))
    return ("Key" & $ch, $ch, false)
  if codeInt >= int(SDL_SCANCODE_1) and codeInt <= int(SDL_SCANCODE_9):
    let ch = chr(ord('1') + (codeInt - int(SDL_SCANCODE_1)))
    return ("Digit" & $ch, $ch, false)
  if sc == SDL_SCANCODE_0:
    return ("Digit0", "0", false)
  if codeInt >= int(SDL_SCANCODE_F1) and codeInt <= int(SDL_SCANCODE_F12):
    let num = 1 + (codeInt - int(SDL_SCANCODE_F1))
    return ("F" & $num, "F" & $num, false)

  case sc
  of SDL_SCANCODE_LEFT: ("ArrowLeft", "←", false)
  of SDL_SCANCODE_RIGHT: ("ArrowRight", "→", false)
  of SDL_SCANCODE_UP: ("ArrowUp", "↑", false)
  of SDL_SCANCODE_DOWN: ("ArrowDown", "↓", false)
  of SDL_SCANCODE_RETURN, SDL_SCANCODE_KP_ENTER: ("Enter", "↩", false)
  of SDL_SCANCODE_ESCAPE: ("Escape", "⎋", false)
  of SDL_SCANCODE_BACKSPACE: ("Backspace", "⌫", false)
  of SDL_SCANCODE_DELETE: ("Delete", "⌦", false)
  of SDL_SCANCODE_TAB: ("Tab", "⇥", false)
  of SDL_SCANCODE_SPACE: ("Space", "Space", false)
  of SDL_SCANCODE_SLASH: ("Slash", "/", false)
  of SDL_SCANCODE_BACKSLASH: ("Backslash", "\\", false)
  of SDL_SCANCODE_LEFTBRACKET: ("BracketLeft", "[", false)
  of SDL_SCANCODE_RIGHTBRACKET: ("BracketRight", "]", false)
  of SDL_SCANCODE_MINUS: ("Minus", "-", false)
  of SDL_SCANCODE_EQUALS: ("Equal", "=", false)
  of SDL_SCANCODE_SEMICOLON: ("Semicolon", ";", false)
  of SDL_SCANCODE_APOSTROPHE: ("Quote", "'", false)
  of SDL_SCANCODE_COMMA: ("Comma", ",", false)
  of SDL_SCANCODE_PERIOD: ("Period", ".", false)
  of SDL_SCANCODE_GRAVE: ("Backquote", "`", false)
  of SDL_SCANCODE_LCTRL, SDL_SCANCODE_RCTRL,
     SDL_SCANCODE_LSHIFT, SDL_SCANCODE_RSHIFT,
     SDL_SCANCODE_LALT, SDL_SCANCODE_RALT,
     SDL_SCANCODE_LGUI, SDL_SCANCODE_RGUI,
     SDL_SCANCODE_CAPSLOCK: ("", "", true)
  else: ("", "", false)

# 从 SDL2 按键修饰位掩码提取有序 KeyModifier 列表
proc extractModifiers(modMask: uint16): seq[KeyModifier] =
  result = @[]
  if (modMask and uint16(KMOD_CTRL)) != 0'u16:
    result.add(kmCtrl)
  if (modMask and uint16(KMOD_ALT)) != 0'u16:
    result.add(kmAlt)
  if (modMask and uint16(KMOD_SHIFT)) != 0'u16:
    result.add(kmShift)
  if (modMask and uint16(KMOD_GUI)) != 0'u16:
    result.add(kmMeta)

# 将字符串转为 CommandId（匹配失败返回 none）
proc parseCommandId(s: string): Option[CommandId] =
  for spec in COMMAND_SPECS:
    if $spec.id == s:
      return some(spec.id)
  none(CommandId)

# 将字符串转为 LanguageId
proc parseLanguageId(s: string): Option[LanguageId] =
  for lang in LANGUAGES:
    if $lang.id == s:
      return some(lang.id)
  none(LanguageId)

# 对单行文本输入框执行通用字符删除与文本追加（支持 UTF-8 退格）
proc deleteLastRune(s: var string) =
  if s.len == 0:
    return
  let newEnd = stepRuneLeft(s, s.len)
  s.setLen(newEnd)

# 读取并转换 SDL 剪贴板文本为 Nim 字符串
proc readClipboard(): string =
  let cstr = getClipboardText()
  if cstr == nil:
    return ""
  $cstr

# 更新输入法候选框位置，使其贴近编辑器当前主光标
proc updateImeCursorRect(vp: EditorViewport, text: string, caretOffset: int, font: UiFont) =
  let bounds = computeLineBounds(text)
  let lc = lineAndColumn(caretOffset, text)
  let safeLine = clampOffset(lc.line, bounds.len - 1)
  let b = bounds[safeLine]
  let lineText = text[b.start ..< b.`end`]
  let byteCol = clampOffset(caretOffset - b.start, lineText.len)
  let cx = vp.rect.x + GUTTER_WIDTH + CODE_PADDING_X - vp.scrollX + byteColToX(lineText, byteCol, font)
  let cy = vp.rect.y + CODE_PADDING_Y + float(safeLine) * LINE_HEIGHT - vp.scrollY
  var r: sdl2.Rect = (cint(cx), cint(cy), cint(2), cint(LINE_HEIGHT))
  setTextInputRect(addr r)

proc main() =
  if sdl2.init(INIT_VIDEO or INIT_TIMER) != SdlSuccess:
    echo "SDL2 初始化失败: ", getError()
    quit(1)
  defer: sdl2.quit()

  discard setHint("SDL_RENDER_SCALE_QUALITY", "1")
  let win = createWindow(
    "IDEA 风格代码编辑器 · Nim + Tree-sitter + CoreText",
    SDL_WINDOWPOS_CENTERED,
    SDL_WINDOWPOS_CENTERED,
    INIT_WIN_W,
    INIT_WIN_H,
    SDL_WINDOW_SHOWN or SDL_WINDOW_RESIZABLE or SDL_WINDOW_ALLOW_HIGHDPI,
  )
  if win == nil:
    echo "创建窗口失败: ", getError()
    quit(1)
  defer: destroyWindow(win)

  let renderer = createRenderer(win, -1, Renderer_Accelerated or Renderer_PresentVsync)
  if renderer == nil:
    echo "创建渲染器失败: ", getError()
    quit(1)
  defer: destroyRenderer(renderer)

  var winW, winH, pxW, pxH: cint
  win.getSize(winW, winH)
  discard getRendererOutputSize(renderer, addr pxW, addr pxH)

  let canvas = newCanvas(renderer, int(winW), int(winH), int(pxW), int(pxH))
  defer: canvas.destroy()

  let cursorArrow = createSystemCursor(SDL_SYSTEM_CURSOR_ARROW)
  let cursorIbeam = createSystemCursor(SDL_SYSTEM_CURSOR_IBEAM)
  let cursorHand = createSystemCursor(SDL_SYSTEM_CURSOR_HAND)
  defer:
    freeCursor(cursorArrow)
    freeCursor(cursorIbeam)
    freeCursor(cursorHand)

  startTextInput()

  # 初始化 Tree-sitter 引擎、默认 TypeScript 语言、快捷键配置与编辑器状态
  let tsEngine = newTreeSitterEngine()
  defer: tsEngine.destroy()

  let initLang = LANGUAGES[0]
  var state = initEditorState(getLanguageSample(initLang.id), initLang, loadKeymapConfig())
  var viewport = EditorViewport(scrollX: 0.0, scrollY: 0.0)
  var focusTarget = iftEditor
  var sidebarScrollY = 0.0
  var sidebarContentH = 600.0
  var outlineSelectedIdx = 0
  var composingText = ""
  var suppressNextTextInput = false
  var isDraggingSelection = false
  var dragAnchorOffset = 0
  var lastClickMs = 0'i64
  var lastClickOffset = -1
  var lastCaretResetMs = int64(epochTime() * 1000.0)
  var dirty = true

  # 封装格式化回调供状态机执行 Alt+Cmd+L
  let formatCallback = proc(txt: string, sels: openArray[SelectionRange]): TextEditResult =
    formatDocumentForLanguage(state.language.id, txt, sels)

  # 记录并执行统一分析与派生状态刷新
  var analysis = tsEngine.analyze(state.text, state.language.id, state.selections[0])
  state.syncDerivedState(analysis.outline)

  # 辅助执行命令并同步焦点与光标可视区域
  proc runEditorCmd(cmdId: CommandId, extendSel = false, lineNum = none(int), outlineIdx = none(int)) =
    analysis = tsEngine.analyze(state.text, state.language.id, state.selections[0])
    if state.executeEditorCommand(cmdId, extendSel, analysis, formatCallback, int64(epochTime() * 1000.0), lineNum, outlineIdx):
      analysis = tsEngine.analyze(state.text, state.language.id, state.selections[0])
      state.syncDerivedState(analysis.outline)
      case state.activeOverlay
      of ovFind: focusTarget = iftFindInput
      of ovReplace: focusTarget = iftReplaceInput
      of ovGotoLine: focusTarget = iftGotoLineInput
      of ovOutline:
        focusTarget = iftEditor
        outlineSelectedIdx = if state.outline.activeIndex.isSome: state.outline.activeIndex.get() else: 0
      of ovNone:
        focusTarget = iftEditor
        viewport.ensureCaretVisible(state.text, state.selections[0].active, canvas.fontCode)
      lastCaretResetMs = int64(epochTime() * 1000.0)
      dirty = true

  # 主事件与渲染循环
  var running = true
  var ev: Event
  var lastBlinkState = true

  while running:
    let nowMs = int64(epochTime() * 1000.0)
    state.editorFocused = (focusTarget == iftEditor) and (state.activeOverlay != ovOutline)

    while pollEvent(ev):
      case ev.kind
      of QuitEvent:
        running = false

      of WindowEvent:
        if ev.window.event in [WindowEvent_Resized, WindowEvent_SizeChanged, WindowEvent_Exposed]:
          win.getSize(winW, winH)
          discard getRendererOutputSize(renderer, addr pxW, addr pxH)
          canvas.resize(renderer, int(winW), int(winH), int(pxW), int(pxH))
          dirty = true

      of MouseMotion:
        let mx = float(ev.motion.x)
        let my = float(ev.motion.y)
        if isDraggingSelection:
          let off = viewport.mousePointToOffset(state.text, mx, my, canvas.fontCode)
          state.resetTransientStacks()
          state.selections = @[SelectionRange(anchor: dragAnchorOffset, active: off)]
          dirty = true
        else:
          let hit = canvas.hitTest(mx, my)
          if hit.isSome:
            case hit.get().cursor
            of SDL_SYSTEM_CURSOR_IBEAM: setCursor(cursorIbeam)
            of SDL_SYSTEM_CURSOR_HAND: setCursor(cursorHand)
            else: setCursor(cursorArrow)
          else:
            setCursor(cursorArrow)

      of MouseButtonUp:
        if ev.button.button == BUTTON_LEFT:
          isDraggingSelection = false

      of MouseButtonDown:
        if ev.button.button == BUTTON_LEFT:
          let mx = float(ev.button.x)
          let my = float(ev.button.y)
          let hit = canvas.hitTest(mx, my)
          lastCaretResetMs = nowMs

          if hit.isSome:
            let hid = hit.get().id
            if hid == "editor_area":
              if state.activeOverlay == ovOutline:
                state.activeOverlay = ovNone
                state.outline.open = false
              focusTarget = iftEditor
              state.recordingCommand = none(CommandId)
              let off = viewport.mousePointToOffset(state.text, mx, my, canvas.fontCode)
              let mods = extractModifiers(uint16(getModState()))

              # 双击自动选中单词，Cmd/Alt+Click 叠加多光标，Shift+Click 扩展选区
              if (nowMs - lastClickMs) < 350 and abs(off - lastClickOffset) <= 1:
                let w = wordRangeAt(off, state.text)
                if w.isSome:
                  let wr = w.get()
                  state.selections = @[SelectionRange(anchor: wr.start, active: wr.`end`)]
                  dragAnchorOffset = wr.start
                else:
                  state.selections = @[collapsed(off)]
                  dragAnchorOffset = off
                isDraggingSelection = false
              elif kmMeta in mods or kmAlt in mods:
                state.resetTransientStacks()
                var nextSels = state.selections
                nextSels.add(collapsed(off))
                state.selections = normalizeSelections(nextSels, state.text.len)
                isDraggingSelection = false
              elif kmShift in mods:
                state.resetTransientStacks()
                let anchor = if state.selections.len > 0: state.selections[0].anchor else: off
                state.selections = @[SelectionRange(anchor: anchor, active: off)]
                dragAnchorOffset = anchor
                isDraggingSelection = true
              else:
                state.resetTransientStacks()
                state.selections = @[collapsed(off)]
                dragAnchorOffset = off
                isDraggingSelection = true

              lastClickMs = nowMs
              lastClickOffset = off
              state.syncDerivedState(analysis.outline)
              dirty = true

            elif hid == "input_find":
              focusTarget = iftFindInput
              dirty = true
            elif hid == "input_replace":
              focusTarget = iftReplaceInput
              dirty = true
            elif hid == "input_goto_line":
              focusTarget = iftGotoLineInput
              dirty = true
            elif hid == "btn_toggle_replace_mode":
              state.activeOverlay = if state.activeOverlay == ovReplace: ovFind else: ovReplace
              focusTarget = if state.activeOverlay == ovReplace: iftReplaceInput else: iftFindInput
              dirty = true
            elif hid == "btn_find_prev":
              state.stepSearchMatch(-1)
              viewport.ensureCaretVisible(state.text, state.selections[0].active, canvas.fontCode)
              dirty = true
            elif hid == "btn_find_next":
              state.stepSearchMatch(+1)
              viewport.ensureCaretVisible(state.text, state.selections[0].active, canvas.fontCode)
              dirty = true
            elif hid == "btn_replace_one":
              state.replaceCurrentMatch(nowMs)
              analysis = tsEngine.analyze(state.text, state.language.id, state.selections[0])
              state.syncDerivedState(analysis.outline)
              viewport.ensureCaretVisible(state.text, state.selections[0].active, canvas.fontCode)
              dirty = true
            elif hid == "btn_replace_all":
              state.replaceAllMatches(nowMs)
              analysis = tsEngine.analyze(state.text, state.language.id, state.selections[0])
              state.syncDerivedState(analysis.outline)
              dirty = true
            elif hid == "btn_goto_confirm":
              var lineNum = 0
              if parseInt(state.gotoLineInput.strip(), lineNum) > 0:
                runEditorCmd(cidGotoLine, lineNum = some(lineNum))
            elif hid == "btn_close_overlay":
              state.activeOverlay = ovNone
              state.outline.open = false
              focusTarget = iftEditor
              dirty = true
            elif hid == "btn_open_find":
              runEditorCmd(cidOpenFind)
            elif hid == "btn_open_replace":
              runEditorCmd(cidOpenReplace)
            elif hid == "btn_toggle_outline":
              runEditorCmd(cidShowOutline)
            elif hid == "btn_reset_sample":
              state.text = getLanguageSample(state.language.id)
              state.selections = @[collapsed(0)]
              state.undoStack = @[]
              state.redoStack = @[]
              state.resetTransientStacks()
              state.lastActionTitle = "重置示例"
              viewport.scrollX = 0
              viewport.scrollY = 0
              analysis = tsEngine.analyze(state.text, state.language.id, state.selections[0])
              state.syncDerivedState(analysis.outline)
              focusTarget = iftEditor
              dirty = true
            elif hid.startsWith("lang_"):
              let lOpt = parseLanguageId(hid[5 ..< hid.len])
              if lOpt.isSome:
                let nextLang = getLanguageMeta(lOpt.get())
                state.language = nextLang
                state.text = getLanguageSample(nextLang.id)
                state.selections = @[collapsed(0)]
                state.undoStack = @[]
                state.redoStack = @[]
                state.resetTransientStacks()
                state.activeOverlay = ovNone
                state.outline.open = false
                state.lastActionTitle = "切换语言: " & nextLang.label
                viewport.scrollX = 0
                viewport.scrollY = 0
                analysis = tsEngine.analyze(state.text, state.language.id, state.selections[0])
                state.syncDerivedState(analysis.outline)
                focusTarget = iftEditor
                dirty = true
            elif hid.startsWith("outline_item_"):
              var idx = -1
              if parseInt(hid[13 ..< hid.len], idx) > 0:
                runEditorCmd(cidShowOutline, outlineIdx = some(idx))
            elif hid == "btn_clear_keymap":
              state.recordingCommand = none(CommandId)
              state.keymap = KeymapConfig(bindings: initTable[CommandId, KeyBinding](), selectionModifier: none(KeyModifier))
              saveKeymapConfig(state.keymap)
              state.lastActionTitle = "已清空全部快捷键"
              focusTarget = iftEditor
              dirty = true
            elif hid == "btn_reset_keymap":
              state.recordingCommand = none(CommandId)
              state.keymap = createDefaultKeymapConfig()
              saveKeymapConfig(state.keymap)
              state.lastActionTitle = "已恢复默认快捷键"
              focusTarget = iftEditor
              dirty = true
            elif hid == "btn_cycle_sel_mod":
              const opts = [some(kmShift), some(kmCtrl), some(kmAlt), some(kmMeta), none(KeyModifier)]
              var curIdx = 0
              for i, o in opts:
                if o == state.keymap.selectionModifier:
                  curIdx = i
                  break
              state.keymap.selectionModifier = opts[(curIdx + 1) mod opts.len]
              saveKeymapConfig(state.keymap)
              focusTarget = iftEditor
              dirty = true
            elif hid == "btn_cycle_cancel_key":
              var curIdx = -1
              if cidCollapseToSingleCursor in state.keymap.bindings:
                let curB = state.keymap.bindings[cidCollapseToSingleCursor]
                for i, p in CANCEL_PRESETS:
                  if isSameKeyBinding(some(curB), some(p.binding)):
                    curIdx = i
                    break
              if curIdx + 1 < CANCEL_PRESETS.len:
                state.keymap.bindings[cidCollapseToSingleCursor] = CANCEL_PRESETS[curIdx + 1].binding
              else:
                state.keymap.bindings.del(cidCollapseToSingleCursor)
              saveKeymapConfig(state.keymap)
              focusTarget = iftEditor
              dirty = true
            elif hid.startsWith("cmd_"):
              let cOpt = parseCommandId(hid[4 ..< hid.len])
              if cOpt.isSome:
                state.recordingCommand = none(CommandId)
                focusTarget = iftEditor
                runEditorCmd(cOpt.get())
            elif hid.startsWith("rec_"):
              let cOpt = parseCommandId(hid[4 ..< hid.len])
              if cOpt.isSome:
                if state.recordingCommand == cOpt:
                  state.recordingCommand = none(CommandId)
                else:
                  state.recordingCommand = cOpt
                  state.lastActionTitle = "请按下新快捷键（Esc 取消，Backspace 解绑）"
                dirty = true

      of MouseWheel:
        var mx, my: cint
        discard getMouseState(addr mx, addr my)
        let fmx = float(mx)
        let fmy = float(my)
        if fmx >= float(winW) - SIDEBAR_WIDTH:
          sidebarScrollY -= float(ev.wheel.y) * 28.0
          dirty = true
        elif viewport.rect.contains(fmx, fmy):
          viewport.scrollY -= float(ev.wheel.y) * 32.0
          viewport.scrollX -= float(ev.wheel.x) * 24.0
          viewport.clampScroll()
          dirty = true

      of TextEditing:
        composingText = $cast[cstring](addr ev.edit.text[0])
        dirty = true

      of TextInput:
        if suppressNextTextInput:
          suppressNextTextInput = false
          continue
        composingText = ""
        let txt = $cast[cstring](addr ev.text.text[0])
        if txt.len == 0 or state.recordingCommand.isSome:
          continue

        lastCaretResetMs = nowMs
        case focusTarget
        of iftFindInput:
          state.searchQuery.add(txt)
          state.syncDerivedState(analysis.outline)
          if state.searchMatches.len > 0:
            let first = state.searchMatches[0]
            state.selections = @[SelectionRange(anchor: first.start, active: first.`end`)]
            viewport.ensureCaretVisible(state.text, first.`end`, canvas.fontCode)
          dirty = true
        of iftReplaceInput:
          state.replaceQuery.add(txt)
          dirty = true
        of iftGotoLineInput:
          for ch in txt:
            if ch in {'0' .. '9'}:
              state.gotoLineInput.add(ch)
          dirty = true
        of iftEditor:
          if state.activeOverlay != ovOutline:
            let res = replaceSelections(state.text, state.selections, txt)
            state.commitTextEdit(res.text, res.selections, nowMs, "输入文本", groupTyping = true)
            analysis = tsEngine.analyze(state.text, state.language.id, state.selections[0])
            state.syncDerivedState(analysis.outline)
            viewport.ensureCaretVisible(state.text, state.selections[0].active, canvas.fontCode)
            dirty = true

      of KeyDown:
        suppressNextTextInput = false
        let sc = ev.key.keysym.scancode
        let modMask = ev.key.keysym.modstate
        let mods = extractModifiers(uint16(modMask))
        let keyInfo = scancodeToInfo(sc)
        lastCaretResetMs = nowMs

        # 1. 若正处于单快捷键录制状态，优先拦截物理按键完成录制/解绑/取消
        if state.recordingCommand.isSome:
          suppressNextTextInput = true
          if keyInfo.isModifier or keyInfo.code.len == 0:
            continue
          let targetCmd = state.recordingCommand.get()
          if sc == SDL_SCANCODE_ESCAPE and mods.len == 0:
            state.recordingCommand = none(CommandId)
            state.lastActionTitle = "取消快捷键录制"
          elif sc == SDL_SCANCODE_BACKSPACE and mods.len == 0:
            state.keymap.bindings.del(targetCmd)
            saveKeymapConfig(state.keymap)
            state.recordingCommand = none(CommandId)
            state.lastActionTitle = "已解除键位绑定"
          else:
            state.keymap.bindings[targetCmd] = kb(keyInfo.code, keyInfo.label, mods)
            saveKeymapConfig(state.keymap)
            state.recordingCommand = none(CommandId)
            state.lastActionTitle = "已更新键位: " & formatKeyBinding(state.keymap.bindings[targetCmd])
          dirty = true
          continue

        # 2. 正在使用输入法组合汉字时，暂不拦截键位以免破坏 IME 候选确认
        if composingText.len > 0:
          continue

        # 3. 当搜索/替换/跳转行/大纲浮层打开时，无修饰 Escape 优先关闭浮层并归还焦点
        if state.activeOverlay != ovNone and sc == SDL_SCANCODE_ESCAPE and mods.len == 0:
          state.activeOverlay = ovNone
          state.outline.open = false
          focusTarget = iftEditor
          state.lastActionTitle = "关闭浮层"
          suppressNextTextInput = true
          dirty = true
          continue

        # 4. 尝试匹配 33 条 IDEA 风格快捷键
        let keyEv = KeyEventInput(
          code: keyInfo.code,
          keyLabel: keyInfo.label,
          modifiers: mods,
          isComposing: composingText.len > 0,
        )
        let matched =
          if keyInfo.code.len > 0:
            matchCommand(state.keymap.bindings, state.keymap.selectionModifier, keyEv, state.language.features)
          else:
            none(MatchedCommand)

        if matched.isSome:
          let m = matched.get()
          let spec = getCommandSpec(m.commandId)
          # 大纲弹窗开启时再按一次 showOutline 关闭弹窗
          if state.activeOverlay == ovOutline:
            if m.commandId == cidShowOutline:
              state.activeOverlay = ovNone
              state.outline.open = false
              focusTarget = iftEditor
              suppressNextTextInput = true
              dirty = true
              continue
          elif not spec.requiresEditorFocus or focusTarget == iftEditor:
            suppressNextTextInput = true
            runEditorCmd(m.commandId, m.extendSelection)
            continue

        # 5. 大纲弹窗开启时的上下选择与回车确认
        if state.activeOverlay == ovOutline:
          suppressNextTextInput = true
          if sc == SDL_SCANCODE_UP and state.outline.items.len > 0:
            outlineSelectedIdx = max(0, outlineSelectedIdx - 1)
            dirty = true
          elif sc == SDL_SCANCODE_DOWN and state.outline.items.len > 0:
            outlineSelectedIdx = min(state.outline.items.len - 1, outlineSelectedIdx + 1)
            dirty = true
          elif sc in [SDL_SCANCODE_RETURN, SDL_SCANCODE_KP_ENTER] and state.outline.items.len > 0:
            runEditorCmd(cidShowOutline, outlineIdx = some(outlineSelectedIdx))
          continue

        # 6. 浮层单行输入框内部按键处理（退格、回车、Cmd+V/C/A）
        if focusTarget != iftEditor:
          if kmMeta in mods or kmCtrl in mods:
            suppressNextTextInput = true
            if sc == SDL_SCANCODE_V and kmMeta in mods:
              let clip = readClipboard().replace("\r\n", "\n").replace("\n", "")
              if focusTarget == iftFindInput:
                state.searchQuery.add(clip)
                state.syncDerivedState(analysis.outline)
              elif focusTarget == iftReplaceInput:
                state.replaceQuery.add(clip)
              elif focusTarget == iftGotoLineInput:
                for ch in clip:
                  if ch in {'0' .. '9'}:
                    state.gotoLineInput.add(ch)
              dirty = true
            elif sc == SDL_SCANCODE_BACKSPACE:
              if focusTarget == iftFindInput: state.searchQuery = ""
              elif focusTarget == iftReplaceInput: state.replaceQuery = ""
              elif focusTarget == iftGotoLineInput: state.gotoLineInput = ""
              state.syncDerivedState(analysis.outline)
              dirty = true
            continue

          if sc == SDL_SCANCODE_BACKSPACE:
            suppressNextTextInput = true
            if focusTarget == iftFindInput:
              deleteLastRune(state.searchQuery)
              state.syncDerivedState(analysis.outline)
            elif focusTarget == iftReplaceInput:
              deleteLastRune(state.replaceQuery)
            elif focusTarget == iftGotoLineInput:
              deleteLastRune(state.gotoLineInput)
            dirty = true
          elif sc in [SDL_SCANCODE_RETURN, SDL_SCANCODE_KP_ENTER]:
            suppressNextTextInput = true
            if focusTarget == iftFindInput:
              state.stepSearchMatch(if kmShift in mods: -1 else: +1)
              viewport.ensureCaretVisible(state.text, state.selections[0].active, canvas.fontCode)
            elif focusTarget == iftReplaceInput:
              state.replaceCurrentMatch(nowMs)
              analysis = tsEngine.analyze(state.text, state.language.id, state.selections[0])
              state.syncDerivedState(analysis.outline)
            elif focusTarget == iftGotoLineInput:
              var lineNum = 0
              if parseInt(state.gotoLineInput.strip(), lineNum) > 0:
                runEditorCmd(cidGotoLine, lineNum = some(lineNum))
            dirty = true
          elif sc == SDL_SCANCODE_TAB and state.activeOverlay == ovReplace:
            suppressNextTextInput = true
            focusTarget = if focusTarget == iftFindInput: iftReplaceInput else: iftFindInput
            dirty = true
          continue

        # 7. 主编辑器标准编辑与系统快捷键（方向键、退格、Delete、Tab、Enter、Cmd+A/C/X/V/Z）
        if kmMeta in mods or kmCtrl in mods or kmAlt in mods:
          suppressNextTextInput = true

        if kmMeta in mods and kmCtrl notin mods and kmAlt notin mods:
          if sc == SDL_SCANCODE_A:
            state.resetTransientStacks()
            state.selections = @[SelectionRange(anchor: 0, active: state.text.len)]
            state.lastActionTitle = "全选"
            dirty = true
            continue
          elif sc == SDL_SCANCODE_C:
            # 无选区时 extractSelectedText 返回光标所在整行，因此不再按选区长度拦截
            let clipboardText = extractSelectedText(state.text, state.selections)
            discard setClipboardText(clipboardText.cstring)
            state.lastActionTitle = "复制"
            dirty = true
            continue
          elif sc == SDL_SCANCODE_X:
            # 复制与剪切共用同一套剪贴板文本，剪切结果压入撤销历史
            let res = cutSelections(state.text, state.selections)
            discard setClipboardText(res.clipboardText.cstring)
            let label = if hasNonEmptySelection(state.selections): "剪切" else: "剪切整行"
            state.commitTextEdit(res.edit.text, res.edit.selections, nowMs, label)
            analysis = tsEngine.analyze(state.text, state.language.id, state.selections[0])
            state.syncDerivedState(analysis.outline)
            viewport.ensureCaretVisible(state.text, state.selections[0].active, canvas.fontCode)
            dirty = true
            continue
          elif sc == SDL_SCANCODE_V:
            let clip = readClipboard().replace("\r\n", "\n")
            if clip.len > 0:
              let res = replaceSelections(state.text, state.selections, clip)
              state.commitTextEdit(res.text, res.selections, nowMs, "粘贴")
              analysis = tsEngine.analyze(state.text, state.language.id, state.selections[0])
              state.syncDerivedState(analysis.outline)
              viewport.ensureCaretVisible(state.text, state.selections[0].active, canvas.fontCode)
              dirty = true
            continue
          elif sc == SDL_SCANCODE_Z:
            let changed = if kmShift in mods: state.performRedo() else: state.performUndo()
            if changed:
              analysis = tsEngine.analyze(state.text, state.language.id, state.selections[0])
              state.syncDerivedState(analysis.outline)
              viewport.ensureCaretVisible(state.text, state.selections[0].active, canvas.fontCode)
              dirty = true
            continue

        let extendPlain = (kmShift in mods) and (kmCtrl notin mods) and (kmAlt notin mods) and (kmMeta notin mods)
        let noMod = mods.len == 0

        if sc == SDL_SCANCODE_LEFT and (noMod or extendPlain):
          suppressNextTextInput = true
          state.resetTransientStacks()
          state.selections = moveHorizontally(-1, state.text, state.selections, extendPlain)
          viewport.ensureCaretVisible(state.text, state.selections[0].active, canvas.fontCode)
          dirty = true
        elif sc == SDL_SCANCODE_RIGHT and (noMod or extendPlain):
          suppressNextTextInput = true
          state.resetTransientStacks()
          state.selections = moveHorizontally(1, state.text, state.selections, extendPlain)
          viewport.ensureCaretVisible(state.text, state.selections[0].active, canvas.fontCode)
          dirty = true
        elif sc == SDL_SCANCODE_UP and (noMod or extendPlain):
          suppressNextTextInput = true
          state.resetTransientStacks()
          state.selections = moveVertically(-1, state.text, state.selections, extendPlain)
          viewport.ensureCaretVisible(state.text, state.selections[0].active, canvas.fontCode)
          dirty = true
        elif sc == SDL_SCANCODE_DOWN and (noMod or extendPlain):
          suppressNextTextInput = true
          state.resetTransientStacks()
          state.selections = moveVertically(1, state.text, state.selections, extendPlain)
          viewport.ensureCaretVisible(state.text, state.selections[0].active, canvas.fontCode)
          dirty = true
        elif sc == SDL_SCANCODE_BACKSPACE and noMod:
          suppressNextTextInput = true
          let res = deleteBackward(state.text, state.selections)
          state.commitTextEdit(res.text, res.selections, nowMs, "退格删除")
          analysis = tsEngine.analyze(state.text, state.language.id, state.selections[0])
          state.syncDerivedState(analysis.outline)
          viewport.ensureCaretVisible(state.text, state.selections[0].active, canvas.fontCode)
          dirty = true
        elif sc == SDL_SCANCODE_DELETE and noMod:
          suppressNextTextInput = true
          let res = deleteForward(state.text, state.selections)
          state.commitTextEdit(res.text, res.selections, nowMs, "向后删除")
          analysis = tsEngine.analyze(state.text, state.language.id, state.selections[0])
          state.syncDerivedState(analysis.outline)
          viewport.ensureCaretVisible(state.text, state.selections[0].active, canvas.fontCode)
          dirty = true
        elif sc in [SDL_SCANCODE_RETURN, SDL_SCANCODE_KP_ENTER] and noMod:
          suppressNextTextInput = true
          let res = insertNewline(state.text, state.selections)
          state.commitTextEdit(res.text, res.selections, nowMs, "换行")
          analysis = tsEngine.analyze(state.text, state.language.id, state.selections[0])
          state.syncDerivedState(analysis.outline)
          viewport.ensureCaretVisible(state.text, state.selections[0].active, canvas.fontCode)
          dirty = true
        elif sc == SDL_SCANCODE_TAB and noMod:
          suppressNextTextInput = true
          let res = indentSelections(state.text, state.selections)
          state.commitTextEdit(res.text, res.selections, nowMs, "缩进")
          analysis = tsEngine.analyze(state.text, state.language.id, state.selections[0])
          state.syncDerivedState(analysis.outline)
          viewport.ensureCaretVisible(state.text, state.selections[0].active, canvas.fontCode)
          dirty = true
      else:
        discard

    # 控制光标每 520ms 闪烁一次
    let blinkState = ((nowMs - lastCaretResetMs) div 520) mod 2 == 0
    if blinkState != lastBlinkState:
      lastBlinkState = blinkState
      dirty = true

    if dirty:
      dirty = false
      let w = float(canvas.widthLogical)
      let h = float(canvas.heightLogical)
      let actualSidebarW = min(SIDEBAR_WIDTH, max(260.0, w * 0.34))
      let editorW = max(320.0, w - actualSidebarW)

      canvas.beginFrame(COL_EDITOR_BG)

      # 顶部工具栏
      var curY = renderToolbar(canvas, w, state, analysis)

      # 内嵌查找替换条 / 跳转行条
      if state.activeOverlay in {ovFind, ovReplace}:
        curY += renderSearchBar(canvas, curY, editorW, state, focusTarget, blinkState)
      elif state.activeOverlay == ovGotoLine:
        let totalLines = computeLineBounds(state.text).len
        curY += renderGotoLineBar(canvas, curY, editorW, state, totalLines, focusTarget, blinkState)

      # 主编辑器区域
      let editorRect = UiRect(x: 0.0, y: curY, w: editorW, h: max(120.0, h - curY))
      renderEditorView(
        canvas,
        viewport,
        editorRect,
        state.text,
        state.selections,
        analysis,
        state.searchMatches,
        state.activeSearchIndex,
        focusTarget == iftEditor and state.activeOverlay != ovOutline,
        blinkState,
        composingText,
      )

      # 右侧 Keymap 面板
      let sidebarRect = UiRect(x: editorW, y: 44.0, w: actualSidebarW, h: max(120.0, h - 44.0))
      renderKeymapSidebar(canvas, sidebarRect, state, sidebarScrollY, sidebarContentH)

      # 顶层 Outline 大纲弹窗
      if state.activeOverlay == ovOutline:
        renderOutlinePopover(canvas, editorRect, state, outlineSelectedIdx)

      if focusTarget == iftEditor:
        updateImeCursorRect(viewport, state.text, state.selections[0].active, canvas.fontCode)

      canvas.endFrame(renderer)

    sdl2.delay(16)

when isMainModule:
  main()
