# src/model/history.nim
# 编辑器撤销/重做快照栈以及统一状态机分发器（整合 33 条 IDEA 命令与可逆操作栈）

import std/[options]
import ./types
import ./keymap
import ./document

# 最大撤销历史记录步数
const MAX_HISTORY_SIZE* = 200

# 编辑器核心运行时状态模型
type
  EditorState* = object
    text*: string
    selections*: seq[SelectionRange]
    language*: LanguageSemantics
    editorFocused*: bool
    activeOverlay*: ActiveOverlay
    outline*: OutlineState
    columnCaretAnchor*: Option[ColumnCaretAnchor]
    selectionHistory*: seq[SelectionRange]
    bracketHistory*: seq[SelectionRange]
    occurrenceHistory*: seq[seq[SelectionRange]]
    keymap*: KeymapConfig
    undoStack*: seq[EditorSnapshot]
    redoStack*: seq[EditorSnapshot]
    lastTypingMs*: int64
    lastTriggeredCommand*: Option[CommandId]
    lastActionTitle*: string
    # 查找与替换状态
    searchQuery*: string
    replaceQuery*: string
    searchMatches*: seq[TextRange]
    activeSearchIndex*: Option[int]
    # 跳转到指定行输入缓冲区
    gotoLineInput*: string
    # 正在录制快捷键的命令 ID
    recordingCommand*: Option[CommandId]

# 清理可逆临时栈（列光标、扩缩选区、括号跳转、多匹配）
proc resetTransientStacks*(state: var EditorState, keep = "none") =
  if keep != "column":
    state.columnCaretAnchor = none(ColumnCaretAnchor)
  if keep != "selection":
    state.selectionHistory = @[]
  if keep != "bracket":
    state.bracketHistory = @[]
  if keep != "occurrence":
    state.occurrenceHistory = @[]

# 创建初始编辑器状态
proc initEditorState*(
  text: string,
  lang: LanguageSemantics,
  keymapCfg: KeymapConfig,
): EditorState =
  EditorState(
    text: text,
    selections: @[collapsed(0)],
    language: lang,
    editorFocused: true,
    activeOverlay: ovNone,
    outline: OutlineState(open: false, items: @[], activeIndex: none(int)),
    columnCaretAnchor: none(ColumnCaretAnchor),
    selectionHistory: @[],
    bracketHistory: @[],
    occurrenceHistory: @[],
    keymap: keymapCfg,
    undoStack: @[],
    redoStack: @[],
    lastTypingMs: 0,
    lastTriggeredCommand: none(CommandId),
    lastActionTitle: "就绪",
    searchQuery: "",
    replaceQuery: "",
    searchMatches: @[],
    activeSearchIndex: none(int),
    gotoLineInput: "",
    recordingCommand: none(CommandId),
  )

# 刷新搜索匹配集合与大纲选中位置
proc syncDerivedState*(state: var EditorState, outlineItems: seq[OutlineItem]) =
  state.selections = normalizeSelections(state.selections, state.text.len)
  let primary = if state.selections.len > 0: state.selections[0] else: collapsed(0)
  state.outline.items = outlineItems
  state.outline.open = state.activeOverlay == ovOutline and outlineItems.len > 0
  state.outline.activeIndex = computeActiveOutlineIndex(outlineItems, primary.active)

  if state.activeOverlay in {ovFind, ovReplace} and state.searchQuery.len > 0:
    state.searchMatches = searchRanges(state.searchQuery, state.text)
    if state.searchMatches.len == 0:
      state.activeSearchIndex = none(int)
    elif state.activeSearchIndex.isNone or state.activeSearchIndex.get() >= state.searchMatches.len:
      state.activeSearchIndex = some(0)
  else:
    state.searchMatches = @[]
    state.activeSearchIndex = none(int)

# 提交文本修改并压入撤销栈（支持 350ms 内连续打字合并为同一历史记录）
proc commitTextEdit*(
  state: var EditorState,
  nextText: string,
  nextSelections: openArray[SelectionRange],
  nowMs: int64,
  actionTitle: string,
  groupTyping = false,
) =
  let shouldMerge = groupTyping and state.undoStack.len > 0 and (nowMs - state.lastTypingMs < 350)
  if not shouldMerge:
    state.undoStack.add(EditorSnapshot(text: state.text, selections: state.selections))
    if state.undoStack.len > MAX_HISTORY_SIZE:
      state.undoStack.delete(0)
  state.lastTypingMs = if groupTyping: nowMs else: 0
  state.redoStack = @[]
  state.resetTransientStacks()
  state.text = nextText
  state.selections = normalizeSelections(nextSelections, nextText.len)
  state.lastActionTitle = actionTitle

# 撤销一步编辑
proc performUndo*(state: var EditorState): bool =
  if state.undoStack.len == 0:
    return false
  let prev = state.undoStack.pop()
  state.redoStack.add(EditorSnapshot(text: state.text, selections: state.selections))
  state.resetTransientStacks()
  state.text = prev.text
  state.selections = normalizeSelections(prev.selections, prev.text.len)
  state.lastActionTitle = "撤销"
  true

# 重做一步编辑
proc performRedo*(state: var EditorState): bool =
  if state.redoStack.len == 0:
    return false
  let nextSnap = state.redoStack.pop()
  state.undoStack.add(EditorSnapshot(text: state.text, selections: state.selections))
  state.resetTransientStacks()
  state.text = nextSnap.text
  state.selections = normalizeSelections(nextSnap.selections, nextSnap.text.len)
  state.lastActionTitle = "重做"
  true

# 打开查找或替换面板，若当前存在单行选区则自动填充搜索词
proc openSearchOverlay*(state: var EditorState, replaceMode: bool) =
  state.activeOverlay = if replaceMode: ovReplace else: ovFind
  state.outline.open = false
  let norm = normalizeSelections(state.selections, state.text.len)
  let primary = norm[0]
  let ordered = toOrderedRange(primary, state.text.len)
  if ordered.`end` > ordered.start:
    let selected = state.text[ordered.start ..< ordered.`end`]
    if '\n' notin selected:
      state.searchQuery = selected
  state.searchMatches = if state.searchQuery.len > 0: searchRanges(state.searchQuery, state.text) else: @[]
  state.activeSearchIndex = if state.searchMatches.len > 0: some(0) else: none(int)

# 跳到搜索结果列表的下一项或上一项
proc stepSearchMatch*(state: var EditorState, delta: int) =
  if state.searchMatches.len == 0:
    return
  let cur = if state.activeSearchIndex.isSome: state.activeSearchIndex.get() else: 0
  let n = state.searchMatches.len
  let nextIdx = ((cur + delta) mod n + n) mod n
  let target = state.searchMatches[nextIdx]
  state.activeSearchIndex = some(nextIdx)
  state.resetTransientStacks()
  state.selections = @[SelectionRange(anchor: target.start, active: target.`end`)]
  state.lastActionTitle = if delta >= 0: "下一个匹配" else: "上一个匹配"

# 替换当前高亮匹配项
proc replaceCurrentMatch*(state: var EditorState, nowMs: int64) =
  if state.searchMatches.len == 0:
    return
  let idx = if state.activeSearchIndex.isSome: state.activeSearchIndex.get() else: 0
  if idx < 0 or idx >= state.searchMatches.len:
    return
  let m = state.searchMatches[idx]
  let nextText = state.text[0 ..< m.start] & state.replaceQuery & state.text[m.`end` ..< state.text.len]
  let nextCaret = m.start + state.replaceQuery.len
  state.commitTextEdit(nextText, @[collapsed(nextCaret)], nowMs, "替换当前匹配")

# 替换全文全部匹配项
proc replaceAllMatches*(state: var EditorState, nowMs: int64) =
  if state.searchMatches.len == 0:
    return
  var nextText = ""
  var cursor = 0
  for m in state.searchMatches:
    if m.start > cursor:
      nextText.add(state.text[cursor ..< m.start])
    nextText.add(state.replaceQuery)
    cursor = m.`end`
  if cursor < state.text.len:
    nextText.add(state.text[cursor ..< state.text.len])
  let count = state.searchMatches.len
  state.commitTextEdit(nextText, @[collapsed(0)], nowMs, "全部替换 (" & $count & " 处)")

# 执行 33 个核心编辑器命令之一，返回是否实际处理了该命令
proc executeEditorCommand*(
  state: var EditorState,
  commandId: CommandId,
  extendSelection: bool,
  analysis: AnalysisSnapshot,
  formatProc: proc(text: string, selections: openArray[SelectionRange]): TextEditResult,
  nowMs: int64,
  lineNumber = none(int),
  outlineItemIndex = none(int),
): bool =
  if not isCommandEnabledForLanguage(commandId, state.language.features):
    return false

  let norm = normalizeSelections(state.selections, state.text.len)
  let primary = norm[0]
  let spec = getCommandSpec(commandId)
  state.lastTriggeredCommand = some(commandId)
  state.lastActionTitle = spec.title & (if extendSelection: " (扩选)" else: "")

  case commandId
  of cidOpenFind:
    state.openSearchOverlay(false)
    return true

  of cidOpenReplace:
    state.openSearchOverlay(true)
    return true

  of cidGotoLine:
    if lineNumber.isSome:
      state.resetTransientStacks()
      state.selections = gotoLine(state.text, lineNumber.get())
      state.activeOverlay = ovNone
      state.outline.open = false
      state.gotoLineInput = ""
    else:
      state.activeOverlay = ovGotoLine
      state.outline.open = false
      state.gotoLineInput = $(lineAndColumn(primary.active, state.text).line + 1)
    return true

  of cidShowOutline:
    if outlineItemIndex.isSome:
      let idx = outlineItemIndex.get()
      if idx >= 0 and idx < analysis.outline.len:
        state.resetTransientStacks()
        state.selections = @[collapsed(analysis.outline[idx].offset)]
        state.activeOverlay = ovNone
        state.outline.open = false
      return true
    let nextOpen = state.activeOverlay != ovOutline
    state.activeOverlay = if nextOpen: ovOutline else: ovNone
    state.outline.open = nextOpen and analysis.outline.len > 0
    return true

  of cidCollapseToSingleCursor:
    if state.activeOverlay != ovNone:
      state.activeOverlay = ovNone
      state.outline.open = false
      return true
    var hasSel = false
    for s in norm:
      if s.anchor != s.active:
        hasSel = true
        break
    if not hasSel and norm.len <= 1:
      return true
    state.resetTransientStacks()
    state.selections = @[collapsed(primary.active)]
    return true

  of cidMoveToLineStart:
    state.resetTransientStacks()
    state.selections = moveToLineStart(state.text, norm, extendSelection)
    return true

  of cidMoveToLineEnd:
    state.resetTransientStacks()
    state.selections = moveToLineEnd(state.text, norm, extendSelection)
    return true

  of cidMoveToFileStart:
    state.resetTransientStacks()
    state.selections = moveToFileStart(state.text, norm, extendSelection)
    return true

  of cidMoveToFileEnd:
    state.resetTransientStacks()
    state.selections = moveToFileEnd(state.text, norm, extendSelection)
    return true

  of cidMoveWordLeft:
    state.resetTransientStacks()
    state.selections = moveWordLeft(state.text, norm, extendSelection)
    return true

  of cidMoveWordRight:
    state.resetTransientStacks()
    state.selections = moveWordRight(state.text, norm, extendSelection)
    return true

  of cidDeleteLine:
    let res = deleteLines(state.text, norm)
    state.commitTextEdit(res.text, res.selections, nowMs, spec.title)
    return true

  of cidDuplicateLine:
    let res = duplicateLines(state.text, norm)
    state.commitTextEdit(res.text, res.selections, nowMs, spec.title)
    return true

  of cidSplitLine:
    let res = splitLines(state.text, norm)
    state.commitTextEdit(res.text, res.selections, nowMs, spec.title)
    return true

  of cidJoinLines:
    let res = joinLines(state.text, norm)
    state.commitTextEdit(res.text, res.selections, nowMs, spec.title)
    return true

  of cidInsertLineBelow:
    let res = insertLineBelow(state.text, norm)
    state.commitTextEdit(res.text, res.selections, nowMs, spec.title)
    return true

  of cidInsertLineAbove:
    let res = insertLineAbove(state.text, norm)
    state.commitTextEdit(res.text, res.selections, nowMs, spec.title)
    return true

  of cidMoveLineUp:
    let res = moveLines(true, state.text, norm)
    if res.text != state.text or res.selections != norm:
      state.commitTextEdit(res.text, res.selections, nowMs, spec.title)
    return true

  of cidMoveLineDown:
    let res = moveLines(false, state.text, norm)
    if res.text != state.text or res.selections != norm:
      state.commitTextEdit(res.text, res.selections, nowMs, spec.title)
    return true

  of cidToggleLineComment:
    let res = toggleLineComments(state.text, norm, state.language.commentPrefix)
    state.commitTextEdit(res.text, res.selections, nowMs, spec.title)
    return true

  of cidFormatCode:
    if formatProc != nil:
      let res = formatProc(state.text, norm)
      state.commitTextEdit(res.text, res.selections, nowMs, spec.title)
    return true

  of cidCloneCaretBelow, cidCloneCaretAbove:
    let res = updateColumnCarets(
      commandId == cidCloneCaretBelow,
      state.text,
      norm,
      state.columnCaretAnchor,
    )
    state.resetTransientStacks("column")
    state.columnCaretAnchor = some(res.nextAnchor)
    state.selections = normalizeSelections(res.selections, state.text.len)
    return true

  of cidSelectNextOccurrence:
    let nextSels = selectNextOccurrence(state.text, norm)
    if nextSels != norm:
      state.resetTransientStacks("occurrence")
      state.occurrenceHistory.add(norm)
      state.selections = nextSels
    else:
      state.resetTransientStacks("occurrence")
    return true

  of cidUnselectOccurrence:
    state.resetTransientStacks("occurrence")
    if state.occurrenceHistory.len > 0:
      state.selections = normalizeSelections(state.occurrenceHistory.pop(), state.text.len)
    elif norm.len > 1:
      state.selections = norm[0 ..< ^1]
    elif primary.anchor != primary.active:
      state.selections = @[collapsed(primary.active)]
    return true

  of cidSelectAllOccurrences:
    state.resetTransientStacks()
    state.selections = selectAllOccurrences(state.text, norm)
    return true

  of cidExpandSelection:
    let expanded = computeExpandedSelection(
      state.text,
      primary,
      analysis.nonCodeRanges,
      analysis.astScopes,
    )
    if expanded != primary:
      state.resetTransientStacks("selection")
      state.selectionHistory.add(primary)
      state.selections = @[expanded]
    else:
      state.resetTransientStacks("selection")
    return true

  of cidShrinkSelection:
    state.resetTransientStacks("selection")
    if state.selectionHistory.len > 0:
      state.selections = @[state.selectionHistory.pop()]
    return true

  of cidJumpToEnclosingOpenBracket:
    let openOffset = findEnclosingOpenBracket(primary.active, state.text, analysis.nonCodeRanges)
    if openOffset.isNone:
      state.resetTransientStacks("bracket")
      return true
    let nextSel =
      if extendSelection: SelectionRange(anchor: primary.anchor, active: openOffset.get())
      else: collapsed(openOffset.get())
    state.resetTransientStacks("bracket")
    state.bracketHistory.add(primary)
    state.selections = @[nextSel]
    return true

  of cidJumpToInnerBracket:
    state.resetTransientStacks("bracket")
    if state.bracketHistory.len > 0:
      state.selections = @[state.bracketHistory.pop()]
    return true

  of cidJumpToMatchingBracket:
    let matchOffset = findMatchingBracketOffset(primary.active, state.text, analysis.nonCodeRanges)
    if matchOffset.isSome:
      state.resetTransientStacks()
      let nextSel =
        if extendSelection: SelectionRange(anchor: primary.anchor, active: matchOffset.get())
        else: collapsed(matchOffset.get())
      state.selections = @[nextSel]
    else:
      state.resetTransientStacks()
    return true

  of cidPrevOutlineItem:
    var target = none(OutlineItem)
    for i in countdown(analysis.outline.len - 1, 0):
      if analysis.outline[i].offset < primary.active:
        target = some(analysis.outline[i])
        break
    if target.isSome:
      state.resetTransientStacks()
      state.selections = @[collapsed(target.get().offset)]
    return true

  of cidNextOutlineItem:
    for item in analysis.outline:
      if item.offset > primary.active:
        state.resetTransientStacks()
        state.selections = @[collapsed(item.offset)]
        break
    return true
