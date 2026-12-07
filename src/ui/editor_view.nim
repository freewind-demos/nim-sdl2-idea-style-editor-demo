# src/ui/editor_view.nim
# IDEA 风格代码编辑器主视图渲染与坐标命中模块：行号槽、多层语义高亮、多光标选区与平滑滚动

import std/[math, options, sets]
import sdl2
import ../model/types
import ../model/document
import ./canvas

# IDEA Darcula / New UI 配色常量
const
  COL_EDITOR_BG* = hex(0x1E1F22)
  COL_GUTTER_BG* = hex(0x1E1F22)
  COL_GUTTER_BORDER* = hex(0x2B2D30)
  COL_GUTTER_TEXT* = hex(0x4E5157)
  COL_GUTTER_ACTIVE* = hex(0xA1A3AB)
  COL_ACTIVE_LINE* = hex(0x26282E)
  COL_SELECTION* = hex(0x214283, 210)
  COL_OCCURRENCE* = hex(0x344134, 210)
  COL_SEARCH_MATCH* = hex(0x4E4124, 220)
  COL_SEARCH_ACTIVE* = hex(0x9E6A03, 240)
  COL_BRACKET_BG* = hex(0x3B514D, 220)
  COL_BRACKET_BORDER* = hex(0x63A69F)
  COL_CARET_PRIMARY* = hex(0x56A8F5)
  COL_CARET_SECONDARY* = hex(0xCED0D6)
  COL_SCROLLBAR* = hex(0x43454A, 170)

  LINE_HEIGHT* = 22.0
  GUTTER_WIDTH* = 52.0
  CODE_PADDING_X* = 14.0
  CODE_PADDING_Y* = 10.0

# 编辑器视口状态（记录滚动偏移与最近渲染区域）
type
  EditorViewport* = object
    rect*: UiRect
    scrollX*: float
    scrollY*: float
    maxLineWidth*: float
    totalLines*: int

# 将语法高亮 token 类别映射为 IDEA Darcula 调色板颜色
proc tokenColor*(kind: TokenKind): UiColor =
  case kind
  of tkPlain: hex(0xBCBEC4)
  of tkKeyword: hex(0xCF8E6D)
  of tkType: hex(0x56A8F5)
  of tkFunction: hex(0x56A8F5)
  of tkString: hex(0x6AAB73)
  of tkNumber: hex(0x2AACB8)
  of tkComment: hex(0x7A7E85)
  of tkOperator: hex(0xBCBEC4)
  of tkProperty: hex(0xC77DBB)
  of tkHeading: hex(0xCF8E6D)
  of tkPunctuation: hex(0x868A91)

# 切分文本为行片段起止（使用物理字节索引）与对应行字符串
proc splitLinesWithBounds(text: string): tuple[bounds: seq[TextRange], lines: seq[string]] =
  let bounds = computeLineBounds(text)
  var lines = newSeq[string](bounds.len)
  for i, b in bounds:
    lines[i] = text[b.start ..< b.`end`]
  (bounds, lines)

# 将全局字节区间切片映射为某一行内部的着色跨度
proc collectLineRuns(
  lineBound: TextRange,
  spans: openArray[HighlightSpan],
): seq[LineColorRun] =
  result = @[]
  if lineBound.`end` <= lineBound.start:
    return
  for sp in spans:
    if sp.`end` <= lineBound.start:
      continue
    if sp.start >= lineBound.`end`:
      break
    let s = max(sp.start, lineBound.start) - lineBound.start
    let e = min(sp.`end`, lineBound.`end`) - lineBound.start
    if e > s:
      result.add(LineColorRun(startByte: s, endByte: e, color: tokenColor(sp.kind)))

# 确保主光标始终可见，按需自动滚动垂直与水平视口
proc ensureCaretVisible*(
  vp: var EditorViewport,
  text: string,
  primaryCaretOffset: int,
  font: UiFont,
) =
  let bounds = computeLineBounds(text)
  let lc = lineAndColumn(primaryCaretOffset, text)
  let safeLine = clampOffset(lc.line, bounds.len - 1)
  let caretTop = CODE_PADDING_Y + float(safeLine) * LINE_HEIGHT
  let caretBottom = caretTop + LINE_HEIGHT
  let viewH = max(LINE_HEIGHT, vp.rect.h)

  if caretTop < vp.scrollY + 8.0:
    vp.scrollY = max(0.0, caretTop - 8.0)
  elif caretBottom > vp.scrollY + viewH - 12.0:
    vp.scrollY = max(0.0, caretBottom - viewH + 12.0)

  let b = bounds[safeLine]
  let lineText = text[b.start ..< b.`end`]
  let byteInLine = clampOffset(primaryCaretOffset - b.start, lineText.len)
  let caretX = byteColToX(lineText, byteInLine, font)
  let codeViewW = max(120.0, vp.rect.w - GUTTER_WIDTH - CODE_PADDING_X * 2.0)
  if caretX < vp.scrollX + 16.0:
    vp.scrollX = max(0.0, caretX - 16.0)
  elif caretX > vp.scrollX + codeViewW - 24.0:
    vp.scrollX = max(0.0, caretX - codeViewW + 24.0)

# 限制滚动偏移在合理边界内
proc clampScroll*(vp: var EditorViewport) =
  let contentH = CODE_PADDING_Y * 2.0 + float(max(1, vp.totalLines)) * LINE_HEIGHT
  let maxScrollY = max(0.0, contentH - vp.rect.h)
  vp.scrollY = max(0.0, min(vp.scrollY, maxScrollY))
  let codeW = max(100.0, vp.rect.w - GUTTER_WIDTH - CODE_PADDING_X * 2.0)
  let maxScrollX = max(0.0, vp.maxLineWidth - codeW + 40.0)
  vp.scrollX = max(0.0, min(vp.scrollX, maxScrollX))

# 将鼠标屏幕坐标转换为代码文档 UTF-8 字节偏移量
proc mousePointToOffset*(
  vp: EditorViewport,
  text: string,
  mouseX, mouseY: float,
  font: UiFont,
): int =
  let (bounds, lines) = splitLinesWithBounds(text)
  if bounds.len == 0:
    return 0
  let relY = mouseY - vp.rect.y - CODE_PADDING_Y + vp.scrollY
  let lineIdx = clampOffset(int(floor(relY / LINE_HEIGHT)), bounds.len - 1)
  let b = bounds[lineIdx]
  let lineStr = lines[lineIdx]
  let relX = mouseX - (vp.rect.x + GUTTER_WIDTH + CODE_PADDING_X) + vp.scrollX
  let byteInLine = xToByteCol(lineStr, relX, font)
  clampOffset(b.start + byteInLine, b.`end`)

# 绘制区间集合（支持跨行高亮与选区绘制）
proc drawRangeHighlights(
  canvas: Canvas,
  vp: EditorViewport,
  bounds: openArray[TextRange],
  lines: openArray[string],
  ranges: openArray[TextRange],
  fillCol: UiColor,
  borderCol = none(UiColor),
  activeIndex = -1,
  activeFillCol = COL_SEARCH_ACTIVE,
  visibleFirstLine, visibleLastLine: int,
) =
  let codeOriginX = vp.rect.x + GUTTER_WIDTH + CODE_PADDING_X - vp.scrollX
  for idx, r in ranges:
    if r.`end` <= r.start:
      continue
    let col = if idx == activeIndex: activeFillCol else: fillCol
    for lineIdx in visibleFirstLine .. visibleLastLine:
      let b = bounds[lineIdx]
      if r.`end` <= b.start or r.start >= b.`end`:
        continue
      let localStart = max(r.start, b.start) - b.start
      let localEnd = min(r.`end`, b.`end`) - b.start
      if localEnd <= localStart:
        continue
      let x1 = codeOriginX + byteColToX(lines[lineIdx], localStart, canvas.fontCode)
      let x2 = codeOriginX + byteColToX(lines[lineIdx], localEnd, canvas.fontCode)
      let yTop = vp.rect.y + CODE_PADDING_Y + float(lineIdx) * LINE_HEIGHT - vp.scrollY
      let rect = UiRect(x: x1, y: yTop + 1.0, w: max(3.0, x2 - x1), h: LINE_HEIGHT - 2.0)
      canvas.fillRoundedRect(rect, 3.0, col)
      if borderCol.isSome:
        canvas.strokeRoundedRect(rect, 3.0, borderCol.get(), 1.0)

# 渲染编辑器核心视图（含行号槽、语义高亮、多光标、输入法预编辑下划线与滚动条）
proc renderEditorView*(
  canvas: Canvas,
  vp: var EditorViewport,
  rect: UiRect,
  text: string,
  selections: openArray[SelectionRange],
  analysis: AnalysisSnapshot,
  searchMatches: openArray[TextRange],
  activeSearchIndex: Option[int],
  focused: bool,
  caretVisible: bool,
  composingText: string,
) =
  vp.rect = rect
  let (bounds, lines) = splitLinesWithBounds(text)
  vp.totalLines = lines.len
  vp.clampScroll()

  # 注册编辑器主体点击热区（显示文本输入竖线光标）
  canvas.registerHit("editor_area", rect, SDL_SYSTEM_CURSOR_IBEAM)

  # 编辑器背景与行号槽分隔线
  canvas.fillRect(rect, COL_EDITOR_BG)
  let gutterRect = UiRect(x: rect.x, y: rect.y, w: GUTTER_WIDTH, h: rect.h)
  canvas.fillRect(gutterRect, COL_GUTTER_BG)
  canvas.fillRect(UiRect(x: rect.x + GUTTER_WIDTH - 1.0, y: rect.y, w: 1.0, h: rect.h), COL_GUTTER_BORDER)

  let normSels = normalizeSelections(selections, text.len)
  let primary = normSels[0]
  let primaryLC = lineAndColumn(primary.active, text)

  # 统计多光标命中的活跃行集合，高亮其行号与背景带
  var activeLines = initHashSet[int]()
  for sel in normSels:
    activeLines.incl(lineAndColumn(sel.active, text).line)

  let visibleFirst = max(0, int(floor((vp.scrollY - CODE_PADDING_Y) / LINE_HEIGHT)))
  let visibleLast = min(lines.len - 1, int(ceil((vp.scrollY + rect.h - CODE_PADDING_Y) / LINE_HEIGHT)))

  # 1. 绘制行号区
  canvas.pushClip(gutterRect)
  for lineIdx in visibleFirst .. visibleLast:
    let yTop = rect.y + CODE_PADDING_Y + float(lineIdx) * LINE_HEIGHT - vp.scrollY
    if lineIdx in activeLines:
      canvas.fillRect(UiRect(x: rect.x, y: yTop, w: GUTTER_WIDTH - 1.0, h: LINE_HEIGHT), COL_ACTIVE_LINE)
    let numStr = $(lineIdx + 1)
    let numW = measureTextWidth(numStr, canvas.fontMonoSmall)
    let numColor = if lineIdx == primaryLC.line: COL_GUTTER_ACTIVE else: COL_GUTTER_TEXT
    canvas.drawText(numStr, rect.x + GUTTER_WIDTH - 12.0 - numW, yTop, LINE_HEIGHT, canvas.fontMonoSmall, numColor)
  canvas.popClip()

  # 2. 进入代码区裁剪区域并依次叠加背景、同词高亮、搜索、配对括号、选区、代码与光标
  let codeClip = UiRect(x: rect.x + GUTTER_WIDTH, y: rect.y, w: max(0.0, rect.w - GUTTER_WIDTH), h: rect.h)
  canvas.pushClip(codeClip)

  # 当前行淡灰背景条
  for lineIdx in visibleFirst .. visibleLast:
    if lineIdx in activeLines:
      let yTop = rect.y + CODE_PADDING_Y + float(lineIdx) * LINE_HEIGHT - vp.scrollY
      canvas.fillRect(UiRect(x: codeClip.x, y: yTop, w: codeClip.w, h: LINE_HEIGHT), COL_ACTIVE_LINE)

  # 全篇同词高亮
  let occRanges = occurrenceRanges(primary, text)
  if occRanges.len > 0:
    drawRangeHighlights(canvas, vp, bounds, lines, occRanges, COL_OCCURRENCE, none(UiColor), -1, COL_SEARCH_ACTIVE, visibleFirst, visibleLast)

  # 查找匹配项高亮
  if searchMatches.len > 0:
    let aIdx = if activeSearchIndex.isSome: activeSearchIndex.get() else: -1
    drawRangeHighlights(canvas, vp, bounds, lines, searchMatches, COL_SEARCH_MATCH, none(UiColor), aIdx, COL_SEARCH_ACTIVE, visibleFirst, visibleLast)

  # 配对括号边框提示
  let bracketPairs = findHighlightBracketPair(primary.active, text, analysis.nonCodeRanges)
  if bracketPairs.len > 0:
    drawRangeHighlights(canvas, vp, bounds, lines, bracketPairs, COL_BRACKET_BG, some(COL_BRACKET_BORDER), -1, COL_SEARCH_ACTIVE, visibleFirst, visibleLast)

  # 多光标选区背景（跨行选区额外高亮至行尾空白位置以体现连续感）
  let codeOriginX = rect.x + GUTTER_WIDTH + CODE_PADDING_X - vp.scrollX
  for sel in normSels:
    let r = toOrderedRange(sel, text.len)
    if r.`end` <= r.start:
      continue
    for lineIdx in visibleFirst .. visibleLast:
      let b = bounds[lineIdx]
      if r.`end` < b.start or r.start > b.`end`:
        continue
      let localStart = max(r.start, b.start) - b.start
      let localEnd = min(r.`end`, b.`end`) - b.start
      let x1 = codeOriginX + byteColToX(lines[lineIdx], localStart, canvas.fontCode)
      var x2 = codeOriginX + byteColToX(lines[lineIdx], localEnd, canvas.fontCode)
      if r.`end` > b.`end`:
        x2 += 8.0
      let yTop = rect.y + CODE_PADDING_Y + float(lineIdx) * LINE_HEIGHT - vp.scrollY
      if x2 > x1:
        canvas.fillRect(UiRect(x: x1, y: yTop, w: x2 - x1, h: LINE_HEIGHT), COL_SELECTION)

  # 按行绘制语法高亮源码，同时统计最长行宽度以支撑横向滚动
  var maxW = 0.0
  for lineIdx in visibleFirst .. visibleLast:
    let lineStr = lines[lineIdx]
    let w = measureTextWidth(lineStr, canvas.fontCode)
    if w > maxW:
      maxW = w
    let yTop = rect.y + CODE_PADDING_Y + float(lineIdx) * LINE_HEIGHT - vp.scrollY
    let runs = collectLineRuns(bounds[lineIdx], analysis.spans)
    canvas.drawStyledLine(lineStr, runs, codeOriginX, yTop, LINE_HEIGHT, canvas.fontCode, tokenColor(tkPlain))
  vp.maxLineWidth = max(vp.maxLineWidth, maxW)

  # 绘制全部光标竖线（以及正在组合输入的 IME 预编辑提示条）
  for idx, sel in normSels:
    let lc = lineAndColumn(sel.active, text)
    if lc.line < visibleFirst or lc.line > visibleLast:
      continue
    let b = bounds[lc.line]
    let byteInLine = clampOffset(sel.active - b.start, lines[lc.line].len)
    let cx = codeOriginX + byteColToX(lines[lc.line], byteInLine, canvas.fontCode)
    let cy = rect.y + CODE_PADDING_Y + float(lc.line) * LINE_HEIGHT - vp.scrollY

    if idx == 0 and composingText.len > 0:
      let compW = max(14.0, measureTextWidth(composingText, canvas.fontCode))
      canvas.fillRoundedRect(UiRect(x: cx, y: cy + 1.0, w: compW + 6.0, h: LINE_HEIGHT - 2.0), 3.0, hex(0x2B2D30, 235))
      canvas.drawText(composingText, cx + 3.0, cy, LINE_HEIGHT, canvas.fontCode, hex(0xF5B971))
      canvas.fillRect(UiRect(x: cx + 3.0, y: cy + LINE_HEIGHT - 3.0, w: compW, h: 1.5), COL_CARET_PRIMARY)
    elif focused and caretVisible:
      let caretColor = if idx == 0: COL_CARET_PRIMARY else: COL_CARET_SECONDARY
      canvas.fillRect(UiRect(x: cx, y: cy + 2.0, w: 2.0, h: LINE_HEIGHT - 4.0), caretColor)

  canvas.popClip()

  # 3. 绘制右侧垂直滚动条
  let contentH = CODE_PADDING_Y * 2.0 + float(max(1, lines.len)) * LINE_HEIGHT
  if contentH > rect.h:
    let trackH = rect.h - 8.0
    let thumbH = max(24.0, trackH * (rect.h / contentH))
    let maxScroll = max(1.0, contentH - rect.h)
    let thumbY = rect.y + 4.0 + (vp.scrollY / maxScroll) * (trackH - thumbH)
    canvas.fillRoundedRect(UiRect(x: rect.x + rect.w - 8.0, y: thumbY, w: 5.0, h: thumbH), 2.5, COL_SCROLLBAR)
