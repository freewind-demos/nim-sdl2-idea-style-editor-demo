# src/lang/formatter.nim
# 轻量多语言代码格式化器：支持 TypeScript / Go / Python / Markdown 基础缩进与空白规范化（供 Alt+Cmd+L 调用）

import std/[strutils]
import ../model/types
import ../model/document

# 根据花括号/圆括号/方括号净变化整理 C 系语言（TypeScript / Go）缩进
proc formatBraceLanguage(text: string, useTabs: bool): string =
  let rawLines = text.split('\n')
  var outLines: seq[string] = @[]
  var indentLevel = 0
  let indentUnit = if useTabs: "\t" else: "  "
  var prevBlank = false

  for raw in rawLines:
    let trimmed = raw.strip()
    if trimmed.len == 0:
      if not prevBlank and outLines.len > 0:
        outLines.add("")
      prevBlank = true
      continue
    prevBlank = false

    # 若当前行以右括号开头，提前回退一层缩进
    var leadingCloses = 0
    for ch in trimmed:
      if ch in {'}', ']', ')'}:
        inc leadingCloses
      else:
        break
    let lineIndent = max(0, indentLevel - leadingCloses)
    outLines.add(indentUnit.repeat(lineIndent) & trimmed)

    # 统计本行净增加的开括号深度（忽略简单注释前缀与双引号字符串内部）
    var inStr = false
    var strChar = '\0'
    var netDelta = 0
    if not trimmed.startsWith("//"):
      var i = 0
      while i < trimmed.len:
        let ch = trimmed[i]
        if inStr:
          if ch == '\\':
            inc i
          elif ch == strChar:
            inStr = false
        else:
          if ch in {'"', '\'', '`'}:
            inStr = true
            strChar = ch
          elif ch == '/' and i + 1 < trimmed.len and trimmed[i + 1] == '/':
            break
          elif ch in {'{', '[', '('}:
            inc netDelta
          elif ch in {'}', ']', ')'}:
            dec netDelta
        inc i
    indentLevel = max(0, indentLevel + netDelta)

  # 保留末尾单个换行符（若原文本以换行结尾）
  result = outLines.join("\n")
  if text.endsWith("\n") and not result.endsWith("\n"):
    result.add("\n")

# 规范化 Python 代码行尾空格、连续空行（最多保留 2 个空行）与 4 空格缩进对齐
proc formatPythonCode(text: string): string =
  let rawLines = text.split('\n')
  var outLines: seq[string] = @[]
  var blankRun = 0
  for raw in rawLines:
    let trimmedRight = raw.strip(leading = false, trailing = true)
    if trimmedRight.len == 0:
      inc blankRun
      if blankRun <= 2 and outLines.len > 0:
        outLines.add("")
    else:
      blankRun = 0
      let expanded = trimmedRight.replace("\t", "    ")
      outLines.add(expanded)
  result = outLines.join("\n")
  if text.endsWith("\n") and not result.endsWith("\n"):
    result.add("\n")

# 规范化 Markdown 标题空隙与连续空行
proc formatMarkdownCode(text: string): string =
  let rawLines = text.split('\n')
  var outLines: seq[string] = @[]
  var prevBlank = false
  for raw in rawLines:
    let trimmedRight = raw.strip(leading = false, trailing = true)
    if trimmedRight.len == 0:
      if not prevBlank and outLines.len > 0:
        outLines.add("")
      prevBlank = true
    else:
      prevBlank = false
      outLines.add(trimmedRight)
  result = outLines.join("\n")
  if text.endsWith("\n") and not result.endsWith("\n"):
    result.add("\n")

# 对外格式化统一入口：按语言能力执行格式化并重新映射光标行列位置
proc formatDocumentForLanguage*(
  lang: LanguageId,
  text: string,
  selections: openArray[SelectionRange],
): TextEditResult =
  let formatted =
    case lang
    of langTypeScript: formatBraceLanguage(text, useTabs = false)
    of langGo: formatBraceLanguage(text, useTabs = true)
    of langPython: formatPythonCode(text)
    of langMarkdown: formatMarkdownCode(text)
    of langPlainText: text

  let norm = normalizeSelections(selections, text.len)
  var nextSels: seq[SelectionRange] = @[]
  for sel in norm:
    let aLC = lineAndColumn(sel.anchor, text)
    let bLC = lineAndColumn(sel.active, text)
    nextSels.add(SelectionRange(
      anchor: offsetAt(aLC.line, aLC.column, formatted),
      active: offsetAt(bLC.line, bLC.column, formatted),
    ))
  TextEditResult(text: formatted, selections: normalizeSelections(nextSels, formatted.len))
