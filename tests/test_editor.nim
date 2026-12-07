# tests/test_editor.nim
# 核心逻辑单元测试套件：覆盖 33 条命令元数据、按键匹配优先级、语言能力裁剪、Tree-sitter AST 分析、多光标与可逆状态栈

import std/[options, os, strutils, tables, unittest]
import ../src/model/[types, keymap, document, history]
import ../src/lang/[analyzer, formatter, samples]

suite "IDEA 风格编辑器核心规范与 Tree-sitter 引擎测试":
  test "全量 33 条命令注册且默认键位无冲突":
    check COMMAND_SPECS.len == 33
    let cfg = createDefaultKeymapConfig()
    for spec in COMMAND_SPECS:
      check spec.id in cfg.bindings
      let conflicts = findConflicts(cfg.bindings, spec.id, {lfComment, lfOutline, lfAst, lfFormat})
      check conflicts.len == 0

  test "精确匹配优先于剥离 Shift 修饰键扩选，且冲突检测准确":
    let cfg = createDefaultKeymapConfig()
    # Shift+Cmd+[ 必须精确命中内收左括号，而非被拆解为 Cmd+[ + Shift
    let innerEv = KeyEventInput(code: "BracketLeft", keyLabel: "[", modifiers: @[kmShift, kmMeta])
    let m1 = matchCommand(cfg.bindings, cfg.selectionModifier, innerEv, {lfAst})
    check m1.isSome
    check m1.get().commandId == cidJumpToInnerBracket
    check m1.get().extendSelection == false

    # Shift+Cmd+Left 必须剥离 Shift 后命中 moveToLineStart 且 extendSelection=true
    let homeSelEv = KeyEventInput(code: "ArrowLeft", keyLabel: "←", modifiers: @[kmShift, kmMeta])
    let m2 = matchCommand(cfg.bindings, cfg.selectionModifier, homeSelEv, {})
    check m2.isSome
    check m2.get().commandId == cidMoveToLineStart
    check m2.get().extendSelection == true

    # 手动制造冲突后能被 findConflicts 检出
    var conflictCfg = cfg
    conflictCfg.bindings[cidDeleteLine] = kb("KeyD", "D", [kmMeta])
    let c = findConflicts(conflictCfg.bindings, cidDeleteLine, {})
    check cidDuplicateLine in c

  test "能力驱动裁剪：Plain Text 禁用注释/大纲/格式化并放行快捷键":
    let plainMeta = getLanguageMeta(langPlainText)
    check not isCommandEnabledForLanguage(cidToggleLineComment, plainMeta.features)
    check not isCommandEnabledForLanguage(cidFormatCode, plainMeta.features)
    check not isCommandEnabledForLanguage(cidShowOutline, plainMeta.features)
    check not isCommandEnabledForLanguage(cidPrevOutlineItem, plainMeta.features)
    check not isCommandEnabledForLanguage(cidNextOutlineItem, plainMeta.features)
    check isCommandEnabledForLanguage(cidExpandSelection, plainMeta.features)

    let cfg = createDefaultKeymapConfig()
    let commentEv = KeyEventInput(code: "Slash", keyLabel: "/", modifiers: @[kmMeta])
    check matchCommand(cfg.bindings, cfg.selectionModifier, commentEv, plainMeta.features).isNone

  test "Smart Home 与行编辑（删行/复制行/折行/合并行/上下插行/移动行/行注释）":
    let tsMeta = getLanguageMeta(langTypeScript)
    let tsEngine = newTreeSitterEngine()
    defer: tsEngine.destroy()

    let fmtFn = proc(txt: string, sels: openArray[SelectionRange]): TextEditResult =
      formatDocumentForLanguage(langTypeScript, txt, sels)

    var state = initEditorState("  const a = 1\n  const b = 2", tsMeta, createDefaultKeymapConfig())
    state.selections = @[collapsed(0)]
    let a0 = tsEngine.analyze(state.text, tsMeta.id, state.selections[0])

    # Smart Home 从第 0 列跳到缩进处（偏移 2），再按跳回第 0 列
    check state.executeEditorCommand(cidMoveToLineStart, false, a0, fmtFn, 100)
    check state.selections[0] == collapsed(2)
    check state.executeEditorCommand(cidMoveToLineStart, false, a0, fmtFn, 101)
    check state.selections[0] == collapsed(0)

    # Cmd+/ 切换注释再取消注释
    check state.executeEditorCommand(cidToggleLineComment, false, a0, fmtFn, 102)
    check state.text.startsWith("  // const a = 1")
    check state.executeEditorCommand(cidToggleLineComment, false, a0, fmtFn, 103)
    check state.text == "  const a = 1\n  const b = 2"

    # 复制行到下方、向下移、合并相邻行、撤销回退
    check state.executeEditorCommand(cidDuplicateLine, false, a0, fmtFn, 104)
    check state.text.split('\n').len == 3
    check state.executeEditorCommand(cidDeleteLine, false, a0, fmtFn, 105)
    check state.text.split('\n').len == 2
    state.selections = @[collapsed(2)]
    check state.executeEditorCommand(cidJoinLines, false, a0, fmtFn, 106)
    check state.text == "  const a = 1 const b = 2"
    check state.performUndo()
    check state.text.split('\n').len == 2

    # 折成两行但光标保持不变（Cmd+Enter）
    state.selections = @[collapsed(7)]
    check state.executeEditorCommand(cidSplitLine, false, a0, fmtFn, 107)
    check state.selections[0] == collapsed(7)
    check state.text.split('\n').len == 3

  test "可逆列光标延伸（Ctrl+Shift+Down/Up）与多匹配（Ctrl+G / Ctrl+Shift+G / Ctrl+Cmd+G）":
    let plainMeta = getLanguageMeta(langPlainText)
    let fmtFn = proc(txt: string, sels: openArray[SelectionRange]): TextEditResult =
      TextEditResult(text: txt, selections: @sels)
    let emptyAnalysis = AnalysisSnapshot(cursorNodeType: "plain_text")

    var state = initEditorState("foo 1\nfoo 2\nfoo 3\nbar 4", plainMeta, createDefaultKeymapConfig())
    state.selections = @[collapsed(1)]

    # 连续向下克隆两行形成 3 个列光标，再向上回退 1 行恢复为 2 个光标
    check state.executeEditorCommand(cidCloneCaretBelow, false, emptyAnalysis, fmtFn, 200)
    check state.selections.len == 2
    check state.executeEditorCommand(cidCloneCaretBelow, false, emptyAnalysis, fmtFn, 201)
    check state.selections.len == 3
    check state.executeEditorCommand(cidCloneCaretAbove, false, emptyAnalysis, fmtFn, 202)
    check state.selections.len == 2

    # 多光标同步输入文本
    let edited = replaceSelections(state.text, state.selections, "_")
    check edited.text.startsWith("f_oo 1\nf_oo 2")

    # Ctrl+G 选中单词 -> 选中下一个匹配 -> Ctrl+Shift+G 回退 -> Ctrl+Cmd+G 选中全部
    state.selections = @[collapsed(1)]
    check state.executeEditorCommand(cidSelectNextOccurrence, false, emptyAnalysis, fmtFn, 210)
    check state.selections == @[SelectionRange(anchor: 0, active: 3)]
    check state.executeEditorCommand(cidSelectNextOccurrence, false, emptyAnalysis, fmtFn, 211)
    check state.selections.len == 2
    check state.executeEditorCommand(cidUnselectOccurrence, false, emptyAnalysis, fmtFn, 212)
    check state.selections.len == 1
    check state.executeEditorCommand(cidSelectAllOccurrences, false, emptyAnalysis, fmtFn, 213)
    check state.selections.len == 3

  test "Tree-sitter 多语言分析、假括号过滤、AST 扩缩选区与 Outline 跳转":
    let tsEngine = newTreeSitterEngine()
    defer: tsEngine.destroy()

    let tsMeta = getLanguageMeta(langTypeScript)
    let fmtFn = proc(txt: string, sels: openArray[SelectionRange]): TextEditResult =
      formatDocumentForLanguage(langTypeScript, txt, sels)

    var state = initEditorState(TS_SAMPLE, tsMeta, createDefaultKeymapConfig())
    # 将光标定位到 console.log(line) 内部（先搜索 "cleanTitle" 定位）
    let idx = TS_SAMPLE.find("cleanTitle")
    check idx > 0
    state.selections = @[collapsed(idx + 2)]
    let analysis = tsEngine.analyze(state.text, tsMeta.id, state.selections[0])

    # 必须提取出语法高亮、非代码区间与 Outline 大纲符号
    check analysis.spans.len > 20
    check analysis.nonCodeRanges.len > 2
    check analysis.outline.len >= 5
    check analysis.astScopes.len >= 3

    # 连续扩选再逐级缩选必须精准回到原光标
    let initialSel = state.selections[0]
    check state.executeEditorCommand(cidExpandSelection, false, analysis, fmtFn, 300)
    let after1 = state.selections[0]
    check after1 != initialSel
    check state.executeEditorCommand(cidExpandSelection, false, analysis, fmtFn, 301)
    let after2 = state.selections[0]
    check (after2.active - after2.anchor) > (after1.active - after1.anchor)
    check state.executeEditorCommand(cidShrinkSelection, false, analysis, fmtFn, 302)
    check state.selections[0] == after1
    check state.executeEditorCommand(cidShrinkSelection, false, analysis, fmtFn, 303)
    check state.selections[0] == initialSel

    # 跳到外层左括号并回退（忽略注释里的 "(注释里的假括号)" 与字符串里的 "[测试]"）
    let innerOffset = TS_SAMPLE.find("cleanTitle.length") # 若不存在回退找 trim
    let probeOff = if innerOffset > 0: innerOffset else: TS_SAMPLE.find("item.title.trim()")
    check probeOff > 0
    state.selections = @[collapsed(probeOff)]
    let a2 = tsEngine.analyze(state.text, tsMeta.id, state.selections[0])
    check state.executeEditorCommand(cidJumpToEnclosingOpenBracket, false, a2, fmtFn, 310)
    let openPos = state.selections[0].active
    check state.text[openPos] == '{'
    # 内收左括号可直接回退到跳前光标位置
    check state.executeEditorCommand(cidJumpToInnerBracket, false, a2, fmtFn, 311)
    check state.selections[0] == collapsed(probeOff)
    # 再次跳到外层左括号并跳到其匹配右括号
    check state.executeEditorCommand(cidJumpToEnclosingOpenBracket, false, a2, fmtFn, 312)
    check state.executeEditorCommand(cidJumpToMatchingBracket, false, a2, fmtFn, 313)
    check state.text[state.selections[0].active] == '}'

    # 验证 Python / Go / Markdown 大纲均能正常提取
    let pyA = tsEngine.analyze(PYTHON_SAMPLE, langPython, collapsed(0))
    check pyA.outline.len >= 4
    let goA = tsEngine.analyze(GO_SAMPLE, langGo, collapsed(0))
    check goA.outline.len >= 4
    let mdA = tsEngine.analyze(MARKDOWN_SAMPLE, langMarkdown, collapsed(0))
    check mdA.outline.len >= 3

  test "中文 UTF-8 字符导航与格式化功能":
    let tsMeta = getLanguageMeta(langTypeScript)
    let raw = "function demo() {\nconst msg = \"你好世界\";\nreturn msg;\n}\n"
    let res = formatDocumentForLanguage(tsMeta.id, raw, @[collapsed(20)])
    check "  const msg = \"你好世界\";" in res.text
    check stepRuneRight("你好", 0) == 3
    check stepRuneLeft("你好", 3) == 0

  test "光标紧贴 { 扩选时过滤跨界半截行与单字符标点节点":
    let tsEngine = newTreeSitterEngine()
    defer: tsEngine.destroy()

    let tsMeta = getLanguageMeta(langTypeScript)
    let fmtFn = proc(txt: string, sels: openArray[SelectionRange]): TextEditResult =
      formatDocumentForLanguage(langTypeScript, txt, sels)

    let code = "export class OrderRenderer {\n  render() {\n    return 1\n  }\n}\n"
    let openBrace = code.find('{')
    let closeBrace = code.rfind('}')

    # 1. 光标位于 { 右侧：export class OrderRenderer {|
    var state = initEditorState(code, tsMeta, createDefaultKeymapConfig())
    state.selections = @[collapsed(openBrace + 1)]
    let aAfter = tsEngine.analyze(state.text, tsMeta.id, state.selections[0])
    check state.executeEditorCommand(cidExpandSelection, false, aAfter, fmtFn, 400)
    # 首次扩选应命中 {} 内部内容，而非半截标题行 "export class OrderRenderer {"
    let firstSel = state.text[state.selections[0].anchor ..< state.selections[0].active]
    check firstSel == "\n  render() {\n    return 1\n  }\n"
    # 再次扩选应包含 { ... } 块
    let aAfter2 = tsEngine.analyze(state.text, tsMeta.id, state.selections[0])
    check state.executeEditorCommand(cidExpandSelection, false, aAfter2, fmtFn, 401)
    let secondSel = state.text[state.selections[0].anchor ..< state.selections[0].active]
    check secondSel == code[openBrace .. closeBrace]

    # 2. 光标位于 { 左侧：export class OrderRenderer |{
    state.selections = @[collapsed(openBrace)]
    let aBefore = tsEngine.analyze(state.text, tsMeta.id, state.selections[0])
    check state.executeEditorCommand(cidExpandSelection, false, aBefore, fmtFn, 402)
    # 跳过单字符匿名节点 "{"，直接选中 { ... } 块
    let beforeSel = state.text[state.selections[0].anchor ..< state.selections[0].active]
    check beforeSel == code[openBrace .. closeBrace]

    # 3. 光标位于尾括号行左侧 }| 与右侧 }|（过滤单字符 } 行）
    state.selections = @[collapsed(closeBrace)]
    let aCloseLeft = tsEngine.analyze(state.text, tsMeta.id, state.selections[0])
    check state.executeEditorCommand(cidExpandSelection, false, aCloseLeft, fmtFn, 403)
    check state.text[state.selections[0].anchor ..< state.selections[0].active] == "\n  render() {\n    return 1\n  }\n"
    let aCloseLeft2 = tsEngine.analyze(state.text, tsMeta.id, state.selections[0])
    check state.executeEditorCommand(cidExpandSelection, false, aCloseLeft2, fmtFn, 404)
    check state.text[state.selections[0].anchor ..< state.selections[0].active] == code[openBrace .. closeBrace]

    state.selections = @[collapsed(closeBrace + 1)]
    let aCloseRight = tsEngine.analyze(state.text, tsMeta.id, state.selections[0])
    check state.executeEditorCommand(cidExpandSelection, false, aCloseRight, fmtFn, 405)
    check state.text[state.selections[0].anchor ..< state.selections[0].active] == code[openBrace .. closeBrace]

    # 4. 纯文本无 AST 兜底仍保留 词 -> 行 -> 段落 -> 全文 层次扩选
    let plainMeta = getLanguageMeta(langPlainText)
    var pState = initEditorState("hello world\nsecond line\n\nnext para", plainMeta, createDefaultKeymapConfig())
    pState.selections = @[collapsed(1)]
    let emptyA = AnalysisSnapshot(cursorNodeType: "plain_text")
    check pState.executeEditorCommand(cidExpandSelection, false, emptyA, fmtFn, 410)
    check pState.text[pState.selections[0].anchor ..< pState.selections[0].active] == "hello"
    check pState.executeEditorCommand(cidExpandSelection, false, emptyA, fmtFn, 411)
    check pState.text[pState.selections[0].anchor ..< pState.selections[0].active] == "hello world"
    check pState.executeEditorCommand(cidExpandSelection, false, emptyA, fmtFn, 412)
    check pState.text[pState.selections[0].anchor ..< pState.selections[0].active] == "hello world\nsecond line"

  test "快捷键配置文件定位到仓库根目录 keymap.json 且支持持久化读写":
    let cfgPath = keymapConfigPath()
    check extractFilename(cfgPath) == "keymap.json"
    check fileExists(parentDir(cfgPath) / "config.nims")

    let tmpCfgPath = getTempDir() / "nim_idea_test_keymap.json"
    if fileExists(tmpCfgPath):
      removeFile(tmpCfgPath)
    var cfg = createDefaultKeymapConfig()
    cfg.selectionModifier = some(kmAlt)
    cfg.bindings[cidOpenFind] = kb("KeyK", "K", [kmMeta])
    saveKeymapConfig(cfg, tmpCfgPath)
    let reloaded = loadKeymapConfig(tmpCfgPath)
    check reloaded.selectionModifier == some(kmAlt)
    check reloaded.bindings[cidOpenFind].code == "KeyK"
    removeFile(tmpCfgPath)

  test "无选区按行复制：单光标带末尾换行、同行去重、跨行升序与空文档":
    check extractSelectedText("alpha\nbeta\ngamma", @[collapsed(8)]) == "beta\n"
    check extractSelectedText("alpha\nbeta", @[collapsed(1), collapsed(3)]) == "alpha\n"
    check extractSelectedText("alpha\nbeta\ngamma", @[collapsed(8), collapsed(1)]) == "alpha\nbeta\n"
    check extractSelectedText("", @[collapsed(0)]) == ""

  test "有选区时复制按选区顺序拼接且混入折叠光标不参与":
    let sels = @[SelectionRange(anchor: 0, active: 5), SelectionRange(anchor: 6, active: 10)]
    check extractSelectedText("alpha\nbeta", sels) == "alpha\nbeta"
    let mixed = @[SelectionRange(anchor: 0, active: 2), collapsed(4)]
    check extractSelectedText("abcdef", mixed) == "ab"

  test "无选区剪切整行可撤销并恢复光标":
    let plainMeta = getLanguageMeta(langPlainText)
    var state = initEditorState("alpha\nbeta\ngamma", plainMeta, createDefaultKeymapConfig())
    state.selections = @[collapsed(8)]
    let res = cutSelections(state.text, state.selections)
    check res.clipboardText == "beta\n"
    check res.edit.text == "alpha\ngamma"
    state.commitTextEdit(res.edit.text, res.edit.selections, 100, "剪切整行")
    check state.text == "alpha\ngamma"
    check state.performUndo()
    check state.text == "alpha\nbeta\ngamma"
    check state.selections[0].active == 8

  test "有选区剪切只删非空区间，折叠光标不额外退格":
    let sels = @[SelectionRange(anchor: 0, active: 2), collapsed(4)]
    let res = cutSelections("abcdef", sels)
    check res.clipboardText == "ab"
    check res.edit.text == "cdef"
    check res.edit.selections.len == 2
    check res.edit.selections[0].active == 0
    check res.edit.selections[1].active == 2
