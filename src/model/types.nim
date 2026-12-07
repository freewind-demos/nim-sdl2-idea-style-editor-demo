# src/model/types.nim
# 编辑器核心数据类型定义：涵盖文档区间、多光标选区、语言能力、大纲条目、快捷键与状态机模型

import std/options

# 修饰键枚举（按规范固定排序：ctrl < alt < shift < meta）
type
  KeyModifier* = enum
    kmCtrl = "ctrl"
    kmAlt = "alt"
    kmShift = "shift"
    kmMeta = "meta"

  # 快捷键绑定结构：记录物理键位编码、展示标签以及有序修饰键集合
  KeyBinding* = object
    code*: string
    keyLabel*: string
    modifiers*: seq[KeyModifier]

  # 物理键盘事件输入模型：由 SDL2 键盘事件归一化而来
  KeyEventInput* = object
    code*: string
    keyLabel*: string
    modifiers*: seq[KeyModifier]
    isComposing*: bool

  # 命令所属功能分组（与规范保持一致）
  CommandGroup* = enum
    cgGeneral = "通用控制"
    cgNavigation = "光标与词导航"
    cgLineEdit = "行编辑"
    cgMultiCursor = "多光标"
    cgAstBracket = "AST 与括号"
    cgSearch = "查找与替换"

  # 33 个核心编辑器命令枚举
  CommandId* = enum
    cidCollapseToSingleCursor = "collapseToSingleCursor"
    cidMoveToLineStart = "moveToLineStart"
    cidMoveToLineEnd = "moveToLineEnd"
    cidMoveToFileStart = "moveToFileStart"
    cidMoveToFileEnd = "moveToFileEnd"
    cidMoveWordLeft = "moveWordLeft"
    cidMoveWordRight = "moveWordRight"
    cidGotoLine = "gotoLine"
    cidDeleteLine = "deleteLine"
    cidDuplicateLine = "duplicateLine"
    cidSplitLine = "splitLine"
    cidJoinLines = "joinLines"
    cidInsertLineBelow = "insertLineBelow"
    cidInsertLineAbove = "insertLineAbove"
    cidMoveLineUp = "moveLineUp"
    cidMoveLineDown = "moveLineDown"
    cidToggleLineComment = "toggleLineComment"
    cidFormatCode = "formatCode"
    cidCloneCaretBelow = "cloneCaretBelow"
    cidCloneCaretAbove = "cloneCaretAbove"
    cidSelectNextOccurrence = "selectNextOccurrence"
    cidUnselectOccurrence = "unselectOccurrence"
    cidSelectAllOccurrences = "selectAllOccurrences"
    cidExpandSelection = "expandSelection"
    cidShrinkSelection = "shrinkSelection"
    cidJumpToEnclosingOpenBracket = "jumpToEnclosingOpenBracket"
    cidJumpToInnerBracket = "jumpToInnerBracket"
    cidJumpToMatchingBracket = "jumpToMatchingBracket"
    cidShowOutline = "showOutline"
    cidPrevOutlineItem = "prevOutlineItem"
    cidNextOutlineItem = "nextOutlineItem"
    cidOpenFind = "openFind"
    cidOpenReplace = "openReplace"

  # 语言语义能力标记：用于按当前语言裁剪工具栏、大纲及快捷键拦截
  LanguageFeature* = enum
    lfComment = "comment"
    lfOutline = "outline"
    lfAst = "ast"
    lfFormat = "format"

  # 单个命令的静态规范元数据
  CommandSpec* = object
    id*: CommandId
    group*: CommandGroup
    title*: string
    defaultMacBinding*: KeyBinding
    supportsShiftSelection*: bool
    requiresEditorFocus*: bool
    requiredFeature*: Option[LanguageFeature]

  # 闭开 UTF-8 字节偏移区间 [start, end)
  TextRange* = object
    start*: int
    `end`*: int

  # 有向选区或光标（anchor == active 时为折叠光标）
  SelectionRange* = object
    anchor*: int
    active*: int

  # 文本编辑纯函数返回值
  TextEditResult* = object
    text*: string
    selections*: seq[SelectionRange]

  # 剪贴板操作返回值：待写入系统剪贴板的文本 + 编辑结果
  ClipboardEditResult* = object
    clipboardText*: string
    edit*: TextEditResult

  # 语法高亮 token 类别
  TokenKind* = enum
    tkPlain
    tkKeyword
    tkType
    tkFunction
    tkString
    tkNumber
    tkComment
    tkOperator
    tkProperty
    tkHeading
    tkPunctuation

  # 语法高亮字节区间着色跨度
  HighlightSpan* = object
    start*: int
    `end`*: int
    kind*: TokenKind

  # 可逆列光标延伸锚点（记录起始行、当前头行与目标列字符数）
  ColumnCaretAnchor* = object
    anchorLine*: int
    headLine*: int
    targetColumn*: int

  # 语言无关大纲条目类型
  OutlineItemKind* = enum
    okInterface = "interface"
    okClass = "class"
    okStruct = "struct"
    okFunction = "function"
    okMethod = "method"
    okProperty = "property"
    okVariable = "variable"
    okHeading = "heading"

  # 单个大纲条目（包含展示名称、种类、缩进深度、字节偏移与 0 基行号）
  OutlineItem* = object
    id*: string
    name*: string
    kind*: OutlineItemKind
    depth*: int
    offset*: int
    line*: int

  # 大纲弹窗状态
  OutlineState* = object
    open*: bool
    items*: seq[OutlineItem]
    activeIndex*: Option[int]

  # 当前激活的浮层上下文（决定 Esc 优先关闭浮层还是取消选区）
  ActiveOverlay* = enum
    ovNone = "none"
    ovFind = "find"
    ovReplace = "replace"
    ovGotoLine = "gotoLine"
    ovOutline = "outline"

  # 支持切换的语言模式标识
  LanguageId* = enum
    langTypeScript = "typescript"
    langPython = "python"
    langGo = "go"
    langMarkdown = "markdown"
    langPlainText = "plain_text"

  # 编辑器语言语义能力端口：封装注释符、格式化、Tree-sitter 分析结果
  LanguageSemantics* = object
    id*: LanguageId
    label*: string
    fileName*: string
    commentPrefix*: Option[string]
    features*: set[LanguageFeature]

  # 语言分析结果缓存（由 Tree-sitter 或纯文本兜底生成）
  AnalysisSnapshot* = object
    spans*: seq[HighlightSpan]
    outline*: seq[OutlineItem]
    nonCodeRanges*: seq[TextRange]
    astScopes*: seq[TextRange]
    cursorNodeType*: string

  # 键盘匹配结果：命令标识 + 是否叠加跳转选中模式
  MatchedCommand* = object
    commandId*: CommandId
    extendSelection*: bool

  # 编辑器撤销/重做快照
  EditorSnapshot* = object
    text*: string
    selections*: seq[SelectionRange]
