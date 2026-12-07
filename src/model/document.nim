# src/model/document.nim
# 纯函数文档与多光标演算引擎：处理 UTF-8 字节/字符定位、选区归一化、行编辑、列光标、匹配多光标、括号栈与扩缩选区

import std/[algorithm, options, sets, strutils, tables, unicode]
import ./types

# 将字节偏移量限制在 [0, limit] 合法区间内
proc clampOffset*(offset, limit: int): int =
  max(0, min(offset, limit))

# 若偏移量落在 UTF-8 多字节字符中间，则回退到该字符起始字节
proc snapToRuneStart*(text: string, offset: int): int =
  result = clampOffset(offset, text.len)
  while result > 0 and result < text.len and (ord(text[result]) and 0xC0) == 0x80:
    dec result

# 向左移动一个 Unicode 码点，返回新的 UTF-8 字节偏移量
proc stepRuneLeft*(text: string, offset: int): int =
  result = snapToRuneStart(text, offset)
  if result <= 0:
    return 0
  dec result
  while result > 0 and (ord(text[result]) and 0xC0) == 0x80:
    dec result

# 向右移动一个 Unicode 码点，返回新的 UTF-8 字节偏移量
proc stepRuneRight*(text: string, offset: int): int =
  result = snapToRuneStart(text, offset)
  if result >= text.len:
    return text.len
  let step = runeLenAt(text, result)
  result = clampOffset(result + max(1, step), text.len)

# 构造折叠光标（锚点与活动端重合）
proc collapsed*(offset: int): SelectionRange =
  SelectionRange(anchor: offset, active: offset)

# 将有向选区规范化为起止升序的闭开区间 [start, end)
proc toOrderedRange*(sel: SelectionRange, limit = -1): TextRange =
  let a = if limit >= 0: clampOffset(sel.anchor, limit) else: sel.anchor
  let b = if limit >= 0: clampOffset(sel.active, limit) else: sel.active
  if a <= b:
    TextRange(start: a, `end`: b)
  else:
    TextRange(start: b, `end`: a)

# 对多光标选区执行边界裁剪、排序与重叠合并（保留反向选择方向）
proc normalizeSelections*(selections: openArray[SelectionRange], limit: int): seq[SelectionRange] =
  if selections.len == 0:
    return @[collapsed(0)]

  var clamped = newSeq[SelectionRange](selections.len)
  for i, sel in selections:
    clamped[i] = SelectionRange(
      anchor: clampOffset(sel.anchor, limit),
      active: clampOffset(sel.active, limit),
    )

  clamped.sort(proc(a, b: SelectionRange): int =
    let ra = toOrderedRange(a)
    let rb = toOrderedRange(b)
    if ra.start != rb.start:
      cmp(ra.start, rb.start)
    else:
      cmp(ra.`end`, rb.`end`)
  )

  result = @[]
  for current in clamped:
    if result.len == 0:
      result.add(current)
      continue
    let prev = result[^1]
    let prevR = toOrderedRange(prev)
    let curR = toOrderedRange(current)
    let prevEmpty = prevR.start == prevR.`end`
    let curEmpty = curR.start == curR.`end`
    let overlaps =
      if prevEmpty and curEmpty:
        prevR.start == curR.start
      elif prevEmpty or curEmpty:
        curR.start >= prevR.start and curR.`end` <= prevR.`end`
      else:
        curR.start <= prevR.`end`

    if not overlaps:
      result.add(current)
    else:
      let s = min(prevR.start, curR.start)
      let e = max(prevR.`end`, curR.`end`)
      let backward = prev.active < prev.anchor or current.active < current.anchor
      result[^1] = if backward: SelectionRange(anchor: e, active: s) else: SelectionRange(anchor: s, active: e)

# 计算文本所有行的起止 UTF-8 字节区间（不含换行符）
proc computeLineBounds*(text: string): seq[TextRange] =
  result = @[]
  var lineStart = 0
  for i, ch in text:
    if ch == '\n':
      result.add(TextRange(start: lineStart, `end`: i))
      lineStart = i + 1
  result.add(TextRange(start: lineStart, `end`: text.len))

# 将字节偏移量换算为 0 基行号与字符列号（按 Unicode 码点计数）
proc lineAndColumn*(offset: int, text: string): tuple[line, column: int] =
  let safe = snapToRuneStart(text, offset)
  let bounds = computeLineBounds(text)
  for idx, b in bounds:
    if safe >= b.start and safe <= b.`end`:
      let col = runeLen(text[b.start ..< safe])
      return (idx, col)
  let lastIdx = bounds.len - 1
  let lastB = bounds[lastIdx]
  (lastIdx, runeLen(text[lastB.start ..< lastB.`end`]))

# 将 0 基行号与字符列号换算回安全的 UTF-8 字节偏移量
proc offsetAt*(line, column: int, text: string): int =
  let bounds = computeLineBounds(text)
  let safeLine = clampOffset(line, bounds.len - 1)
  let b = bounds[safeLine]
  var pos = b.start
  var col = max(0, column)
  while col > 0 and pos < b.`end`:
    let step = runeLenAt(text, pos)
    pos = min(b.`end`, pos + max(1, step))
    dec col
  pos

# 计算指定行前导空白（空格与制表符）字节长度
proc leadingIndentLength*(text: string, bound: TextRange): int =
  var pos = bound.start
  while pos < bound.`end` and (text[pos] == ' ' or text[pos] == '\t'):
    inc pos
  pos - bound.start

# 获取指定行前导空白字符串
proc leadingIndentStr*(lineStr: string): string =
  var pos = 0
  while pos < lineStr.len and (lineStr[pos] == ' ' or lineStr[pos] == '\t'):
    inc pos
  lineStr[0 ..< pos]

# 收集当前所有选区覆盖的唯一 0 基行号（按升序排列）
proc uniqueSelectedLines*(text: string, selections: openArray[SelectionRange]): seq[int] =
  let bounds = computeLineBounds(text)
  var seen = initHashSet[int]()
  for sel in normalizeSelections(selections, text.len):
    let r = toOrderedRange(sel)
    let startLine = lineAndColumn(r.start, text).line
    var endLine = lineAndColumn(r.`end`, text).line
    if r.`end` > r.start and endLine < bounds.len and r.`end` == bounds[endLine].start:
      dec endLine
    for l in startLine .. max(startLine, endLine):
      seen.incl(l)
  result = @[]
  for l in seen:
    result.add(l)
  result.sort()

# 判断 Unicode 码点是否属于标识符/单词字符（含中文字符）
proc isWordRune*(r: Rune): bool =
  let code = int(r)
  (code >= 48 and code <= 57) or
  (code >= 65 and code <= 90) or
  (code >= 97 and code <= 122) or
  code == 95 or
  code == 36 or
  code >= 0x4E00

# 判断 Unicode 码点是否为空白字符
proc isWhitespaceRune*(r: Rune): bool =
  let code = int(r)
  code == 32 or code == 9 or code == 10 or code == 13

# 字符类别枚举，用于词边界跳转
type
  CharCategory = enum
    ccSpace
    ccWord
    ccPunct

proc charCategory(r: Rune): CharCategory =
  if isWhitespaceRune(r): ccSpace
  elif isWordRune(r): ccWord
  else: ccPunct

# 获取当前位置所在的单词字节范围（若光标紧贴词尾则向左吸附一格）
proc wordRangeAt*(offset: int, text: string): Option[TextRange] =
  if text.len == 0:
    return none(TextRange)
  let safe = snapToRuneStart(text, offset)
  var anchor = if safe >= text.len: stepRuneLeft(text, text.len) else: safe

  var r = runeAt(text, anchor)
  if not isWordRune(r) and anchor > 0:
    let prevPos = stepRuneLeft(text, anchor)
    let prevR = runeAt(text, prevPos)
    if isWordRune(prevR):
      anchor = prevPos
      r = prevR

  if not isWordRune(r):
    return none(TextRange)

  var s = anchor
  while s > 0:
    let prevPos = stepRuneLeft(text, s)
    if isWordRune(runeAt(text, prevPos)):
      s = prevPos
    else:
      break

  var e = stepRuneRight(text, anchor)
  while e < text.len:
    if isWordRune(runeAt(text, e)):
      e = stepRuneRight(text, e)
    else:
      break

  some(TextRange(start: s, `end`: e))

# 在全文中搜索精确子串的所有不重叠出现区间
proc searchRanges*(query, text: string): seq[TextRange] =
  result = @[]
  if query.len == 0 or text.len < query.len:
    return
  var pos = 0
  while pos <= text.len - query.len:
    let found = text.find(query, pos)
    if found < 0:
      break
    result.add(TextRange(start: found, `end`: found + query.len))
    pos = found + max(1, query.len)

# 计算当前主选区或光标下单词在全文的同词高亮区间（用于编辑器语义高亮）
proc occurrenceRanges*(primarySel: SelectionRange, text: string): seq[TextRange] =
  let ordered = toOrderedRange(primarySel, text.len)
  var needle = ""
  if ordered.`end` > ordered.start:
    let selected = text[ordered.start ..< ordered.`end`]
    if '\n' notin selected and selected.strip().len > 0:
      needle = selected
  else:
    let w = wordRangeAt(ordered.start, text)
    if w.isSome:
      let wr = w.get()
      needle = text[wr.start ..< wr.`end`]
  if needle.len == 0:
    return @[]
  let matches = searchRanges(needle, text)
  if matches.len <= 1:
    return @[]
  matches

# MARK: - 光标导航与常规编辑

# Smart Home：在当前行首个非空白字符与第 0 列之间切换
proc moveToLineStart*(text: string, selections: openArray[SelectionRange], extendSelection = false): seq[SelectionRange] =
  let bounds = computeLineBounds(text)
  result = @[]
  for sel in normalizeSelections(selections, text.len):
    let lc = lineAndColumn(sel.active, text)
    let bound = bounds[lc.line]
    let smartOffset = bound.start + leadingIndentLength(text, bound)
    let target = if sel.active == smartOffset: bound.start else: smartOffset
    result.add(if extendSelection: SelectionRange(anchor: sel.anchor, active: target) else: collapsed(target))

# 跳到行尾
proc moveToLineEnd*(text: string, selections: openArray[SelectionRange], extendSelection = false): seq[SelectionRange] =
  let bounds = computeLineBounds(text)
  result = @[]
  for sel in normalizeSelections(selections, text.len):
    let lc = lineAndColumn(sel.active, text)
    let target = bounds[lc.line].`end`
    result.add(if extendSelection: SelectionRange(anchor: sel.anchor, active: target) else: collapsed(target))

# 跳到文件头
proc moveToFileStart*(text: string, selections: openArray[SelectionRange], extendSelection = false): seq[SelectionRange] =
  if not extendSelection:
    return @[collapsed(0)]
  let norm = normalizeSelections(selections, text.len)
  let anchor = if norm.len > 0: norm[0].anchor else: 0
  @[SelectionRange(anchor: anchor, active: 0)]

# 跳到文件尾
proc moveToFileEnd*(text: string, selections: openArray[SelectionRange], extendSelection = false): seq[SelectionRange] =
  if not extendSelection:
    return @[collapsed(text.len)]
  let norm = normalizeSelections(selections, text.len)
  let anchor = if norm.len > 0: norm[^1].anchor else: 0
  @[SelectionRange(anchor: anchor, active: text.len)]

proc stepWordLeft(text: string, offset: int): int =
  var pos = snapToRuneStart(text, offset)
  while pos > 0:
    let prev = stepRuneLeft(text, pos)
    if isWhitespaceRune(runeAt(text, prev)):
      pos = prev
    else:
      break
  if pos > 0:
    let prev = stepRuneLeft(text, pos)
    let cat = charCategory(runeAt(text, prev))
    while pos > 0:
      let p = stepRuneLeft(text, pos)
      if charCategory(runeAt(text, p)) == cat:
        pos = p
      else:
        break
  pos

proc stepWordRight(text: string, offset: int): int =
  var pos = snapToRuneStart(text, offset)
  while pos < text.len:
    if isWhitespaceRune(runeAt(text, pos)):
      pos = stepRuneRight(text, pos)
    else:
      break
  if pos < text.len:
    let cat = charCategory(runeAt(text, pos))
    while pos < text.len:
      if charCategory(runeAt(text, pos)) == cat:
        pos = stepRuneRight(text, pos)
      else:
        break
  pos

# 前跳一个词
proc moveWordLeft*(text: string, selections: openArray[SelectionRange], extendSelection = false): seq[SelectionRange] =
  result = @[]
  for sel in normalizeSelections(selections, text.len):
    let next = stepWordLeft(text, sel.active)
    result.add(if extendSelection: SelectionRange(anchor: sel.anchor, active: next) else: collapsed(next))

# 后跳一个词
proc moveWordRight*(text: string, selections: openArray[SelectionRange], extendSelection = false): seq[SelectionRange] =
  result = @[]
  for sel in normalizeSelections(selections, text.len):
    let next = stepWordRight(text, sel.active)
    result.add(if extendSelection: SelectionRange(anchor: sel.anchor, active: next) else: collapsed(next))

# 跳转到指定 1 基行号（落在该行首个非空白字符处）
proc gotoLine*(text: string, lineNumber1Based: int): seq[SelectionRange] =
  let bounds = computeLineBounds(text)
  let targetIdx = clampOffset(lineNumber1Based - 1, bounds.len - 1)
  let bound = bounds[targetIdx]
  @[collapsed(bound.start + leadingIndentLength(text, bound))]

# 普通左右移动光标（支持扩选以及非扩选时折叠到选区左/右端）
proc moveHorizontally*(dir: int, text: string, selections: openArray[SelectionRange], extendSelection = false): seq[SelectionRange] =
  result = @[]
  for sel in normalizeSelections(selections, text.len):
    let ordered = toOrderedRange(sel, text.len)
    if not extendSelection and ordered.`end` > ordered.start:
      let target = if dir < 0: ordered.start else: ordered.`end`
      result.add(collapsed(target))
    else:
      let target = if dir < 0: stepRuneLeft(text, sel.active) else: stepRuneRight(text, sel.active)
      result.add(if extendSelection: SelectionRange(anchor: sel.anchor, active: target) else: collapsed(target))
  result = normalizeSelections(result, text.len)

# 普通上下移动光标（保持期望列号对齐）
proc moveVertically*(dir: int, text: string, selections: openArray[SelectionRange], extendSelection = false): seq[SelectionRange] =
  let bounds = computeLineBounds(text)
  result = @[]
  for sel in normalizeSelections(selections, text.len):
    let lc = lineAndColumn(sel.active, text)
    let nextLine = clampOffset(lc.line + dir, bounds.len - 1)
    let target = offsetAt(nextLine, lc.column, text)
    result.add(if extendSelection: SelectionRange(anchor: sel.anchor, active: target) else: collapsed(target))
  result = normalizeSelections(result, text.len)

# 在所有选区位置同步插入或替换文本（支持多光标联动输入与粘贴）
proc replaceSelections*(text: string, selections: openArray[SelectionRange], insertText: string): TextEditResult =
  let norm = normalizeSelections(selections, text.len)
  var newText = ""
  var cursor = 0
  var nextSels: seq[SelectionRange] = @[]
  for sel in norm:
    let r = toOrderedRange(sel, text.len)
    if r.start > cursor:
      newText.add(text[cursor ..< r.start])
    newText.add(insertText)
    let caret = newText.len
    nextSels.add(collapsed(caret))
    cursor = r.`end`
  if cursor < text.len:
    newText.add(text[cursor ..< text.len])
  TextEditResult(text: newText, selections: normalizeSelections(nextSels, newText.len))

# 多光标退格删除（若有选区先删选区，否则向左删一个 UTF-8 字符）
proc deleteBackward*(text: string, selections: openArray[SelectionRange]): TextEditResult =
  let norm = normalizeSelections(selections, text.len)
  var newText = ""
  var cursor = 0
  var nextSels: seq[SelectionRange] = @[]
  for sel in norm:
    let r = toOrderedRange(sel, text.len)
    if r.`end` > r.start:
      if r.start > cursor:
        newText.add(text[cursor ..< r.start])
      nextSels.add(collapsed(newText.len))
      cursor = r.`end`
    else:
      let delStart = if r.start > cursor: stepRuneLeft(text, r.start) else: r.start
      if delStart > cursor:
        newText.add(text[cursor ..< delStart])
      nextSels.add(collapsed(newText.len))
      cursor = r.`end`
  if cursor < text.len:
    newText.add(text[cursor ..< text.len])
  TextEditResult(text: newText, selections: normalizeSelections(nextSels, newText.len))

# 多光标向后删除（Delete 键）
proc deleteForward*(text: string, selections: openArray[SelectionRange]): TextEditResult =
  let norm = normalizeSelections(selections, text.len)
  var newText = ""
  var cursor = 0
  var nextSels: seq[SelectionRange] = @[]
  for sel in norm:
    let r = toOrderedRange(sel, text.len)
    if r.`end` > r.start:
      if r.start > cursor:
        newText.add(text[cursor ..< r.start])
      nextSels.add(collapsed(newText.len))
      cursor = r.`end`
    else:
      let delEnd = if r.`end` < text.len: stepRuneRight(text, r.`end`) else: r.`end`
      if r.start > cursor:
        newText.add(text[cursor ..< r.start])
      nextSels.add(collapsed(newText.len))
      cursor = delEnd
  if cursor < text.len:
    newText.add(text[cursor ..< text.len])
  TextEditResult(text: newText, selections: normalizeSelections(nextSels, newText.len))

# 回车换行并自动继承当前行缩进
proc insertNewline*(text: string, selections: openArray[SelectionRange]): TextEditResult =
  let norm = normalizeSelections(selections, text.len)
  let bounds = computeLineBounds(text)
  var newText = ""
  var cursor = 0
  var nextSels: seq[SelectionRange] = @[]
  for sel in norm:
    let r = toOrderedRange(sel, text.len)
    let lc = lineAndColumn(r.start, text)
    let b = bounds[lc.line]
    let indent = text[b.start ..< b.start + leadingIndentLength(text, b)]
    if r.start > cursor:
      newText.add(text[cursor ..< r.start])
    newText.add("\n" & indent)
    nextSels.add(collapsed(newText.len))
    cursor = r.`end`
  if cursor < text.len:
    newText.add(text[cursor ..< text.len])
  TextEditResult(text: newText, selections: normalizeSelections(nextSels, newText.len))

# Tab 缩进（多选区插入两个空格）
proc indentSelections*(text: string, selections: openArray[SelectionRange]): TextEditResult =
  replaceSelections(text, selections, "  ")

# 判断是否存在非空选区
proc hasNonEmptySelection*(selections: openArray[SelectionRange]): bool =
  for sel in selections:
    if sel.anchor != sel.active:
      return true
  result = false

# 提取剪贴板文本：有非空选区时按选区顺序拼接；全部折叠时按 IDEA 惯例复制整行
proc extractSelectedText*(text: string, selections: openArray[SelectionRange]): string =
  let norm = normalizeSelections(selections, text.len)
  if hasNonEmptySelection(norm):
    var parts: seq[string] = @[]
    for sel in norm:
      let r = toOrderedRange(sel, text.len)
      if r.`end` > r.start:
        parts.add(text[r.start ..< r.`end`])
    return parts.join("\n")
  # 完全空文档没有可复制的行内容
  if text.len == 0:
    return ""
  # 无选区时按行号升序去重复制整行，每行都带末尾换行
  let lines = text.split('\n')
  var parts: seq[string] = @[]
  for lineIdx in uniqueSelectedLines(text, norm):
    parts.add(lines[lineIdx])
  parts.join("\n") & "\n"

# MARK: - 行编辑（真实更新文本与多光标）

# 删除选中的行（Cmd+Y），保持光标列号并防止全删为空时崩溃
proc deleteLines*(text: string, selections: openArray[SelectionRange]): TextEditResult =
  var lines = text.split('\n')
  let norm = normalizeSelections(selections, text.len)
  let targetLines = uniqueSelectedLines(text, norm)
  let primaryCol = lineAndColumn(norm[0].active, text).column

  for i in countdown(targetLines.len - 1, 0):
    let lineIdx = targetLines[i]
    if lines.len == 1:
      lines[0] = ""
    else:
      lines.delete(lineIdx)

  let newText = lines.join("\n")
  var removedBefore = 0
  var nextSels: seq[SelectionRange] = @[]
  for origLine in targetLines:
    let adjustedLine = min(origLine - removedBefore, lines.len - 1)
    inc removedBefore
    nextSels.add(collapsed(offsetAt(adjustedLine, primaryCol, newText)))

  TextEditResult(text: newText, selections: normalizeSelections(nextSels, newText.len))

# 剪切：剪贴板文本与复制共用同一套规则；全部折叠时删整行，有选区时只删非空区间
proc cutSelections*(text: string, selections: openArray[SelectionRange]): ClipboardEditResult =
  let clipboardText = extractSelectedText(text, selections)
  let norm = normalizeSelections(selections, text.len)
  if not hasNonEmptySelection(norm):
    return ClipboardEditResult(clipboardText: clipboardText, edit: deleteLines(text, norm))
  # 有选区时顺序拼接保留片段，折叠光标仅随前面的删除左移，不做额外退格
  var newText = ""
  var cursor = 0
  var nextSels: seq[SelectionRange] = @[]
  for sel in norm:
    let r = toOrderedRange(sel, text.len)
    let start = max(r.start, cursor)
    newText.add(text[cursor ..< start])
    nextSels.add(collapsed(newText.len))
    cursor = max(cursor, r.`end`)
  newText.add(text[cursor ..< text.len])
  ClipboardEditResult(
    clipboardText: clipboardText,
    edit: TextEditResult(text: newText, selections: normalizeSelections(nextSels, newText.len)),
  )

# 复制当前行到下方（Cmd+D）
proc duplicateLines*(text: string, selections: openArray[SelectionRange]): TextEditResult =
  var lines = text.split('\n')
  let norm = normalizeSelections(selections, text.len)
  let targetLines = uniqueSelectedLines(text, norm)
  var insertedCount = 0
  var nextCarets: seq[tuple[line, column: int]] = @[]

  for origLine in targetLines:
    let currentIdx = origLine + insertedCount
    var col = 0
    for sel in norm:
      let lc = lineAndColumn(sel.active, text)
      if lc.line == origLine:
        col = lc.column
        break
    lines.insert(lines[currentIdx], currentIdx + 1)
    inc insertedCount
    nextCarets.add((currentIdx + 1, col))

  let newText = lines.join("\n")
  var nextSels: seq[SelectionRange] = @[]
  for c in nextCarets:
    nextSels.add(collapsed(offsetAt(c.line, c.column, newText)))
  TextEditResult(text: newText, selections: normalizeSelections(nextSels, newText.len))

# 在光标处折成两行但光标保持在原折行位置（Cmd+Enter）
proc splitLines*(text: string, selections: openArray[SelectionRange]): TextEditResult =
  let norm = normalizeSelections(selections, text.len)
  let bounds = computeLineBounds(text)
  var resultText = ""
  var cursorPos = 0
  var newCarets: seq[int] = @[]

  for sel in norm:
    let r = toOrderedRange(sel, text.len)
    let lc = lineAndColumn(r.start, text)
    let b = bounds[lc.line]
    let indent = text[b.start ..< b.start + leadingIndentLength(text, b)]
    if r.start > cursorPos:
      resultText.add(text[cursorPos ..< r.start])
    newCarets.add(resultText.len)
    resultText.add("\n" & indent)
    cursorPos = r.`end`

  if cursorPos < text.len:
    resultText.add(text[cursorPos ..< text.len])

  var nextSels: seq[SelectionRange] = @[]
  for pos in newCarets:
    nextSels.add(collapsed(pos))
  TextEditResult(text: resultText, selections: nextSels)

# 合并相邻两行（Shift+Cmd+J），自动清理连接处多余空白
proc joinLines*(text: string, selections: openArray[SelectionRange]): TextEditResult =
  var lines = text.split('\n')
  let targetLines = uniqueSelectedLines(text, selections)
  var newCarets: seq[tuple[line, column: int]] = @[]
  var mergedCount = 0

  for origLine in targetLines:
    let idx = origLine - mergedCount
    if idx < 0 or idx >= lines.len - 1:
      let safeIdx = clampOffset(idx, lines.len - 1)
      newCarets.add((safeIdx, runeLen(lines[safeIdx])))
      continue
    let first = lines[idx].strip(leading = false, trailing = true)
    let second = lines[idx + 1].strip(leading = true, trailing = false)
    let sep = if first.len > 0 and second.len > 0: " " else: ""
    let caretCol = runeLen(first)
    lines[idx] = first & sep & second
    lines.delete(idx + 1)
    inc mergedCount
    newCarets.add((idx, caretCol))

  let newText = lines.join("\n")
  var nextSels: seq[SelectionRange] = @[]
  for c in newCarets:
    nextSels.add(collapsed(offsetAt(c.line, c.column, newText)))
  TextEditResult(text: newText, selections: normalizeSelections(nextSels, newText.len))

# 在下方插入新行并继承缩进（Shift+Enter）
proc insertLineBelow*(text: string, selections: openArray[SelectionRange]): TextEditResult =
  var lines = text.split('\n')
  let targetLines = uniqueSelectedLines(text, selections)
  var inserted = 0
  var nextCarets: seq[tuple[line, column: int]] = @[]

  for origLine in targetLines:
    let idx = origLine + inserted
    let indent = leadingIndentStr(lines[idx])
    lines.insert(indent, idx + 1)
    inc inserted
    nextCarets.add((idx + 1, runeLen(indent)))

  let newText = lines.join("\n")
  var nextSels: seq[SelectionRange] = @[]
  for c in nextCarets:
    nextSels.add(collapsed(offsetAt(c.line, c.column, newText)))
  TextEditResult(text: newText, selections: normalizeSelections(nextSels, newText.len))

# 在上方插入新行并继承缩进（Shift+Cmd+Enter）
proc insertLineAbove*(text: string, selections: openArray[SelectionRange]): TextEditResult =
  var lines = text.split('\n')
  let targetLines = uniqueSelectedLines(text, selections)
  var inserted = 0
  var nextCarets: seq[tuple[line, column: int]] = @[]

  for origLine in targetLines:
    let idx = origLine + inserted
    let indent = leadingIndentStr(lines[idx])
    lines.insert(indent, idx)
    inc inserted
    nextCarets.add((idx, runeLen(indent)))

  let newText = lines.join("\n")
  var nextSels: seq[SelectionRange] = @[]
  for c in nextCarets:
    nextSels.add(collapsed(offsetAt(c.line, c.column, newText)))
  TextEditResult(text: newText, selections: normalizeSelections(nextSels, newText.len))

# 上下移动选定行块（Alt+Up / Alt+Down）
proc moveLines*(directionUp: bool, text: string, selections: openArray[SelectionRange]): TextEditResult =
  var lines = text.split('\n')
  let norm = normalizeSelections(selections, text.len)
  if lines.len <= 1:
    return TextEditResult(text: text, selections: norm)

  let selectedLines = uniqueSelectedLines(text, norm)
  let startLine = selectedLines[0]
  let endLine = selectedLines[^1]
  var lineDelta = 0

  if directionUp:
    if startLine <= 0:
      return TextEditResult(text: text, selections: norm)
    let moving = lines[startLine .. endLine]
    for i in countdown(endLine, startLine):
      lines.delete(i)
    for idx, lineContent in moving:
      lines.insert(lineContent, startLine - 1 + idx)
    lineDelta = -1
  else:
    if endLine >= lines.len - 1:
      return TextEditResult(text: text, selections: norm)
    let moving = lines[startLine .. endLine]
    for i in countdown(endLine, startLine):
      lines.delete(i)
    for idx, lineContent in moving:
      lines.insert(lineContent, startLine + 1 + idx)
    lineDelta = 1

  let newText = lines.join("\n")
  var nextSels: seq[SelectionRange] = @[]
  for sel in norm:
    let anchorLC = lineAndColumn(sel.anchor, text)
    let activeLC = lineAndColumn(sel.active, text)
    nextSels.add(SelectionRange(
      anchor: offsetAt(anchorLC.line + lineDelta, anchorLC.column, newText),
      active: offsetAt(activeLC.line + lineDelta, activeLC.column, newText),
    ))
  TextEditResult(text: newText, selections: normalizeSelections(nextSels, newText.len))

# 切换行注释（Cmd+/）：支持多行统一缩进对齐与精准光标偏移回写
proc toggleLineComments*(
  text: string,
  selections: openArray[SelectionRange],
  commentPrefix: Option[string],
): TextEditResult =
  let norm = normalizeSelections(selections, text.len)
  if commentPrefix.isNone or commentPrefix.get().len == 0:
    return TextEditResult(text: text, selections: norm)

  let prefix = commentPrefix.get()
  let markerWithSpace = prefix & " "
  var lines = text.split('\n')
  let targetLines = uniqueSelectedLines(text, norm)
  var nonEmptyLines: seq[int] = @[]
  for idx in targetLines:
    if lines[idx].strip().len > 0:
      nonEmptyLines.add(idx)
  let checkLines = if nonEmptyLines.len > 0: nonEmptyLines else: targetLines

  var allCommented = true
  for idx in checkLines:
    if not lines[idx].strip(leading = true, trailing = false).startsWith(prefix):
      allCommented = false
      break

  # 记录每行的列号调整规则（以字符列为单位）
  var lineAdjustments = initTable[int, tuple[colThreshold, delta: int]]()

  if allCommented:
    for idx in checkLines:
      let line = lines[idx]
      let indentBytes = leadingIndentStr(line).len
      let indentCols = runeLen(line[0 ..< indentBytes])
      let rest = line[indentBytes ..< line.len]
      let removeBytes = if rest.startsWith(markerWithSpace): markerWithSpace.len else: prefix.len
      let removeCols = runeLen(rest[0 ..< removeBytes])
      lines[idx] = line[0 ..< indentBytes] & line[indentBytes + removeBytes ..< line.len]
      lineAdjustments[idx] = (indentCols, -removeCols)
  else:
    var minIndentCols = high(int)
    for idx in checkLines:
      let indentCols = runeLen(leadingIndentStr(lines[idx]))
      if indentCols < minIndentCols:
        minIndentCols = indentCols
    if minIndentCols == high(int):
      minIndentCols = 0

    let markerCols = runeLen(markerWithSpace)
    for idx in targetLines:
      let line = lines[idx]
      let lineCols = runeLen(line)
      var pad = ""
      var padCols = 0
      if lineCols < minIndentCols:
        padCols = minIndentCols - lineCols
        pad = ' '.repeat(padCols)
      # 计算在第 minIndentCols 字符处对应的字节偏移
      var insertByte = 0
      var remaining = min(minIndentCols, lineCols)
      while remaining > 0 and insertByte < line.len:
        insertByte += max(1, runeLenAt(line, insertByte))
        dec remaining
      lines[idx] = line[0 ..< insertByte] & pad & markerWithSpace & line[insertByte ..< line.len]
      lineAdjustments[idx] = (minIndentCols, padCols + markerCols)

  let newText = lines.join("\n")
  proc adjustOffset(off: int): int =
    let lc = lineAndColumn(off, text)
    if lc.line notin lineAdjustments:
      return offsetAt(lc.line, lc.column, newText)
    let adj = lineAdjustments[lc.line]
    let nextCol =
      if adj.delta > 0:
        if lc.column >= adj.colThreshold: lc.column + adj.delta else: lc.column
      else:
        if lc.column > adj.colThreshold: max(adj.colThreshold, lc.column + adj.delta) else: lc.column
    offsetAt(lc.line, nextCol, newText)

  var nextSels: seq[SelectionRange] = @[]
  for sel in norm:
    nextSels.add(SelectionRange(
      anchor: adjustOffset(sel.anchor),
      active: adjustOffset(sel.active),
    ))
  TextEditResult(text: newText, selections: normalizeSelections(nextSels, newText.len))

# MARK: - 多光标（可逆列扩展与同词匹配）

# 向上或向下增加/回退列光标（Ctrl+Shift+Up/Down），越过锚点自动回退
proc updateColumnCarets*(
  directionDown: bool,
  text: string,
  currentSelections: openArray[SelectionRange],
  anchorState: Option[ColumnCaretAnchor],
): tuple[selections: seq[SelectionRange], nextAnchor: ColumnCaretAnchor] =
  let bounds = computeLineBounds(text)
  let primary = if currentSelections.len > 0: currentSelections[0] else: collapsed(0)
  let primaryLC = lineAndColumn(primary.active, text)

  let baseAnchor =
    if anchorState.isSome:
      anchorState.get()
    else:
      ColumnCaretAnchor(anchorLine: primaryLC.line, headLine: primaryLC.line, targetColumn: primaryLC.column)

  let nextHeadLine =
    if directionDown: min(bounds.len - 1, baseAnchor.headLine + 1)
    else: max(0, baseAnchor.headLine - 1)

  let lower = min(baseAnchor.anchorLine, nextHeadLine)
  let upper = max(baseAnchor.anchorLine, nextHeadLine)
  var selections: seq[SelectionRange] = @[]
  for lineIdx in lower .. upper:
    selections.add(collapsed(offsetAt(lineIdx, baseAnchor.targetColumn, text)))

  (selections, ColumnCaretAnchor(anchorLine: baseAnchor.anchorLine, headLine: nextHeadLine, targetColumn: baseAnchor.targetColumn))

# 选中下一个匹配项（Ctrl+G）：单折叠光标首次触发时先选中当前单词
proc selectNextOccurrence*(text: string, selections: openArray[SelectionRange]): seq[SelectionRange] =
  let norm = normalizeSelections(selections, text.len)
  let first = if norm.len > 0: norm[0] else: collapsed(0)
  let firstOrdered = toOrderedRange(first, text.len)

  if norm.len == 1 and firstOrdered.start == firstOrdered.`end`:
    let w = wordRangeAt(firstOrdered.start, text)
    if w.isSome:
      let wr = w.get()
      return @[SelectionRange(anchor: wr.start, active: wr.`end`)]
    return norm

  var seedIdx = -1
  for i, sel in norm:
    if sel.anchor != sel.active:
      seedIdx = i
      break
  if seedIdx < 0:
    return norm

  let seedOrdered = toOrderedRange(norm[seedIdx], text.len)
  let needle = text[seedOrdered.start ..< seedOrdered.`end`]
  if needle.len == 0:
    return norm

  let matches = searchRanges(needle, text)
  if matches.len == 0:
    return norm

  var existingKeys = initHashSet[string]()
  for sel in norm:
    let r = toOrderedRange(sel, text.len)
    existingKeys.incl($r.start & ":" & $r.`end`)

  let lastOrdered = toOrderedRange(norm[^1], text.len)
  var candidates: seq[TextRange] = @[]
  for m in matches:
    if m.start >= lastOrdered.`end`:
      candidates.add(m)
  for m in matches:
    if m.start < lastOrdered.`end`:
      candidates.add(m)

  for m in candidates:
    let key = $m.start & ":" & $m.`end`
    if key notin existingKeys:
      var next = norm
      next.add(SelectionRange(anchor: m.start, active: m.`end`))
      return normalizeSelections(next, text.len)

  norm

# 选中全文全部匹配项（Ctrl+Cmd+G）
proc selectAllOccurrences*(text: string, selections: openArray[SelectionRange]): seq[SelectionRange] =
  let norm = normalizeSelections(selections, text.len)
  let primary = if norm.len > 0: norm[0] else: collapsed(0)
  let ordered = toOrderedRange(primary, text.len)

  var needle = ""
  if ordered.`end` > ordered.start:
    needle = text[ordered.start ..< ordered.`end`]
  else:
    let w = wordRangeAt(ordered.start, text)
    if w.isSome:
      let wr = w.get()
      needle = text[wr.start ..< wr.`end`]

  if needle.len == 0:
    return norm
  let matches = searchRanges(needle, text)
  if matches.len == 0:
    return norm

  var next: seq[SelectionRange] = @[]
  for m in matches:
    next.add(SelectionRange(anchor: m.start, active: m.`end`))
  normalizeSelections(next, text.len)

# MARK: - 括号匹配、AST 扩选与大纲映射

proc isOpenBracket(ch: char): bool = ch in {'(', '[', '{'}
proc isCloseBracket(ch: char): bool = ch in {')', ']', '}'}

proc matchingBracketChar(ch: char): char =
  case ch
  of '(': ')'
  of '[': ']'
  of '{': '}'
  of ')': '('
  of ']': '['
  of '}': '{'
  else: '\0'

# 判断字节索引是否位于注释或字符串等非代码区间内
proc isOffsetInNonCode(idx: int, nonCodeRanges: openArray[TextRange]): bool =
  for r in nonCodeRanges:
    if idx >= r.start and idx < r.`end`:
      return true
  false

# 跳到最近的外层未闭合左括号（Cmd+[），跳过注释与字符串中的假括号
proc findEnclosingOpenBracket*(offset: int, source: string, nonCodeRanges: openArray[TextRange]): Option[int] =
  var closeStack: seq[char] = @[]
  var i = min(offset, source.len) - 1
  while i >= 0:
    if isOffsetInNonCode(i, nonCodeRanges):
      dec i
      continue
    let ch = source[i]
    if isCloseBracket(ch):
      closeStack.add(ch)
    elif isOpenBracket(ch):
      let expectedClose = matchingBracketChar(ch)
      if closeStack.len > 0 and closeStack[^1] == expectedClose:
        discard closeStack.pop()
      else:
        return some(i)
    dec i
  none(int)

# 跳到当前位置对应括号的另一半（Cmd+]），支持光标位于括号前或紧贴括号后
proc findMatchingBracketOffset*(offset: int, source: string, nonCodeRanges: openArray[TextRange]): Option[int] =
  for pos in [offset, offset - 1]:
    if pos < 0 or pos >= source.len or isOffsetInNonCode(pos, nonCodeRanges):
      continue
    let ch = source[pos]
    if not isOpenBracket(ch) and not isCloseBracket(ch):
      continue
    let isOpen = isOpenBracket(ch)
    let targetChar = matchingBracketChar(ch)
    let step = if isOpen: 1 else: -1
    var depth = 0
    var idx = pos + step
    while idx >= 0 and idx < source.len:
      if not isOffsetInNonCode(idx, nonCodeRanges):
        let cur = source[idx]
        if cur == ch:
          inc depth
        elif cur == targetChar:
          if depth == 0:
            return some(idx)
          dec depth
      idx += step
  none(int)

# 查找当前光标两侧的配对括号区间（用于高亮提示配对括号）
proc findHighlightBracketPair*(offset: int, source: string, nonCodeRanges: openArray[TextRange]): seq[TextRange] =
  for pos in [offset, offset - 1]:
    if pos < 0 or pos >= source.len or isOffsetInNonCode(pos, nonCodeRanges):
      continue
    let ch = source[pos]
    if isOpenBracket(ch) or isCloseBracket(ch):
      let partner = findMatchingBracketOffset(pos, source, nonCodeRanges)
      if partner.isSome:
        let p = partner.get()
        return @[
          TextRange(start: min(pos, p), `end`: min(pos, p) + 1),
          TextRange(start: max(pos, p), `end`: max(pos, p) + 1),
        ]
  @[]

# 收集代码层所有有效括号内外区间，供扩选兜底使用
proc collectBracketPairRanges(source: string, nonCodeRanges: openArray[TextRange]): seq[TextRange] =
  result = @[]
  var stack: seq[tuple[ch: char, start: int]] = @[]
  for i, ch in source:
    if isOffsetInNonCode(i, nonCodeRanges):
      continue
    if isOpenBracket(ch):
      stack.add((ch, i))
    elif isCloseBracket(ch):
      let expected = matchingBracketChar(ch)
      for s in countdown(stack.len - 1, 0):
        if stack[s].ch == expected:
          let openStart = stack[s].start
          stack.setLen(s)
          result.add(TextRange(start: openStart, `end`: i + 1))
          if i > openStart + 1:
            result.add(TextRange(start: openStart + 1, `end`: i))
          break

# 判断文本行/段落候选区间是否与任意结构化区间（AST 节点或配对括号）发生跨边界部分重叠
proc crossesStructuralBoundary(candidate: TextRange, structuralRanges: openArray[TextRange]): bool =
  for sr in structuralRanges:
    let s = sr.start
    let e = sr.`end`
    if (s >= candidate.start and s < candidate.`end` and e > candidate.`end`) or
       (s < candidate.start and e > candidate.start and e <= candidate.`end`):
      return true
  false

# 收集纯文本层次候选范围（词 -> 去缩进行 -> 整行 -> 段落 -> 全文），并过滤跨结构边界的半截行/段落
proc collectTextHierarchyRanges(
  text: string,
  selection: SelectionRange,
  structuralRanges: openArray[TextRange],
): seq[TextRange] =
  result = @[]
  let ordered = toOrderedRange(selection, text.len)
  let w = wordRangeAt(ordered.start, text)
  if w.isSome:
    result.add(w.get())

  let bounds = computeLineBounds(text)
  let lc = lineAndColumn(ordered.start, text)
  if lc.line < bounds.len:
    let lb = bounds[lc.line]
    let trimmedStart = lb.start + leadingIndentLength(text, lb)
    if trimmedStart < lb.`end`:
      let trimmedRange = TextRange(start: trimmedStart, `end`: lb.`end`)
      if not crossesStructuralBoundary(trimmedRange, structuralRanges):
        result.add(trimmedRange)
    let lineRange = TextRange(start: lb.start, `end`: lb.`end`)
    if not crossesStructuralBoundary(lineRange, structuralRanges):
      result.add(lineRange)

  # 按空行边界提取段落范围（同样避开跨代码块边界的半截段落）
  var paraStart = lc.line
  while paraStart > 0:
    let b = bounds[paraStart - 1]
    if text[b.start ..< b.`end`].strip().len > 0:
      dec paraStart
    else:
      break
  var paraEnd = lc.line
  while paraEnd < bounds.len - 1:
    let b = bounds[paraEnd + 1]
    if text[b.start ..< b.`end`].strip().len > 0:
      inc paraEnd
    else:
      break
  if paraEnd >= paraStart and paraStart < bounds.len and paraEnd < bounds.len:
    let paraRange = TextRange(start: bounds[paraStart].start, `end`: bounds[paraEnd].`end`)
    if not crossesStructuralBoundary(paraRange, structuralRanges):
      result.add(paraRange)

  if text.len > 0:
    result.add(TextRange(start: 0, `end`: text.len))

# 计算下一步扩大选区（Cmd+E）：融合纯文本层次、括号内外层次与 Tree-sitter AST 作用域
proc computeExpandedSelection*(
  text: string,
  selection: SelectionRange,
  nonCodeRanges: openArray[TextRange],
  astScopes: openArray[TextRange],
): SelectionRange =
  let ordered = toOrderedRange(selection, text.len)
  let bracketRanges = collectBracketPairRanges(text, nonCodeRanges)
  var structuralRanges = bracketRanges
  structuralRanges.add(astScopes)

  var candidates = collectTextHierarchyRanges(text, selection, structuralRanges)
  candidates.add(structuralRanges)

  let curLen = ordered.`end` - ordered.start
  var best = none(TextRange)
  var bestLen = high(int)
  for c in candidates:
    if c.start <= ordered.start and c.`end` >= ordered.`end`:
      let cLen = c.`end` - c.start
      if cLen > curLen and (c.start < ordered.start or c.`end` > ordered.`end`):
        if cLen < bestLen:
          bestLen = cLen
          best = some(c)

  if best.isNone:
    return selection
  let b = best.get()
  if selection.active < selection.anchor:
    SelectionRange(anchor: b.`end`, active: b.start)
  else:
    SelectionRange(anchor: b.start, active: b.`end`)

# 根据当前主光标偏移计算大纲中最近的高亮条目索引
proc computeActiveOutlineIndex*(items: openArray[OutlineItem], cursorOffset: int): Option[int] =
  if items.len == 0:
    return none(int)
  result = none(int)
  for i, item in items:
    if item.offset <= cursorOffset:
      result = some(i)
    else:
      break
