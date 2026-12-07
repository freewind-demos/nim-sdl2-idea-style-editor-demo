# src/lang/analyzer.nim
# 基于 Tree-sitter AST 的语言分析器：生成语法高亮跨度、非代码区间、Outline 大纲与 AST 扩选作用域

import std/[options, sets, strutils]
import ../model/types
import ./treesitter_ffi

# 语法分析引擎封装：持有可复用的 TSParser 与最近一次解析缓存
type
  TreeSitterEngine* = ref object
    parser*: TSParser
    cachedLang*: LanguageId
    cachedText*: string
    cachedTree*: TSTree
    hasCached*: bool

# 初始化 Tree-sitter 分析引擎
proc newTreeSitterEngine*(): TreeSitterEngine =
  TreeSitterEngine(
    parser: ts_parser_new(),
    cachedLang: langPlainText,
    cachedText: "",
    cachedTree: nil,
    hasCached: false,
  )

# 释放底层 C 解析器与缓存语法树资源
proc destroy*(engine: TreeSitterEngine) =
  if engine.cachedTree != nil:
    ts_tree_delete(engine.cachedTree)
    engine.cachedTree = nil
  if engine.parser != nil:
    ts_parser_delete(engine.parser)
    engine.parser = nil

# 将语言枚举映射为对应的 Tree-sitter 语言指针
proc getTSLanguage(lang: LanguageId): TSLanguage =
  case lang
  of langTypeScript: tree_sitter_typescript()
  of langPython: tree_sitter_python()
  of langGo: tree_sitter_go()
  of langMarkdown: tree_sitter_markdown()
  of langPlainText: nil

# 关键字集合（用于对匿名叶子节点和部分关键字标识符着重着色）
const KEYWORD_TOKENS = [
  "export", "import", "from", "default", "interface", "class", "type", "enum",
  "extends", "implements", "constructor", "public", "private", "protected",
  "readonly", "static", "async", "await", "function", "const", "let", "var",
  "return", "if", "else", "for", "of", "in", "while", "switch", "case", "break",
  "continue", "new", "this", "super", "true", "false", "null", "undefined",
  "def", "lambda", "with", "as", "yield", "raise", "try", "except", "finally",
  "pass", "None", "True", "False", "and", "or", "not", "is", "self",
  "package", "struct", "func", "range", "defer", "go", "select", "chan", "map",
  "make", "len", "append", "nil", "iota"
].toHashSet()

# 内置基础类型集合
const BUILTIN_TYPES = [
  "number", "string", "boolean", "void", "any", "never", "unknown",
  "int", "float", "str", "bool", "list", "dict", "set", "tuple",
  "int8", "int16", "int32", "int64", "uint", "float64", "byte", "rune", "error"
].toHashSet()

# 操作符符号集合
const OPERATOR_TOKENS = [
  "=", "==", "===", "!=", "!==", "<", ">", "<=", ">=", "+", "-", "*", "/", "%",
  "&&", "||", "!", "=>", "->", ":=", "&", "|", "^", "?", ":"
].toHashSet()

# 判断整棵子节点是否应作为原子着色节点不再递归向下拆分
proc classifyAtomicNode(node: TSNode, parentType: string, lang: LanguageId): Option[TokenKind] =
  let nType = $ts_node_type(node)
  if nType in ["comment", "line_comment", "block_comment", "html_block"]:
    return some(tkComment)

  if lang == langMarkdown:
    if nType in ["atx_heading", "setext_heading"]:
      return some(tkHeading)
    if nType in ["code_span", "fenced_code_block", "indented_code_block"]:
      return some(tkString)
    if nType in ["inline_link", "shortcut_link", "image", "uri_autolink"]:
      return some(tkFunction)
    if nType in ["list_marker_minus", "list_marker_plus", "list_marker_star", "list_marker_dot", "block_quote_marker"]:
      return some(tkKeyword)
    return none(TokenKind)

  if nType in ["string", "string_fragment", "interpreted_string_literal", "raw_string_literal", "rune_literal", "regex"]:
    return some(tkString)
  if nType in ["number", "integer", "float", "int_literal", "float_literal"]:
    return some(tkNumber)
  if nType in ["type_identifier", "predefined_type"]:
    return some(tkType)
  if nType in ["property_identifier", "field_identifier"]:
    return some(tkProperty)
  if nType in ["true", "false", "null", "undefined", "none", "nil", "this", "super", "self"]:
    return some(tkKeyword)
  none(TokenKind)

# 对叶子节点进行精细着色分类
proc classifyLeafNode(node: TSNode, parentType: string, grandParentType: string, text: string, lang: LanguageId): TokenKind =
  let nType = $ts_node_type(node)
  let raw = nodeText(node, text)

  if lang == langMarkdown:
    if nType in ["atx_h1_marker", "atx_h2_marker", "atx_h3_marker", "atx_h4_marker", "atx_h5_marker", "atx_h6_marker"]:
      return tkHeading
    if raw in ["**", "*", "~~", "`", "[", "]", "(", ")"]:
      return tkPunctuation
    return tkPlain

  if not ts_node_is_named(node):
    if raw in KEYWORD_TOKENS or nType in KEYWORD_TOKENS:
      return tkKeyword
    if raw in OPERATOR_TOKENS:
      return tkOperator
    if raw in ["(", ")", "[", "]", "{", "}", ".", ",", ";"]:
      return tkPunctuation
    return tkOperator

  if raw in KEYWORD_TOKENS:
    return tkKeyword
  if raw in BUILTIN_TYPES:
    return tkType
  if nType in ["identifier", "shorthand_property_identifier", "shorthand_property_identifier_pattern"]:
    if parentType in ["function_declaration", "function_definition", "method_definition", "method_declaration", "call_expression", "call"]:
      return tkFunction
    if parentType in ["member_expression", "attribute", "selector_expression"] and grandParentType == "call_expression":
      return tkFunction
    if parentType in ["pair", "keyed_element"]:
      return tkProperty
    if raw.len > 0 and raw[0] in {'A' .. 'Z'}:
      return tkType
  tkPlain

# 使用游标遍历语法树收集高亮跨度与非代码区间（注释与字符串）
proc collectHighlightsAndNonCode(
  root: TSNode,
  text: string,
  lang: LanguageId,
  spans: var seq[HighlightSpan],
  nonCode: var seq[TextRange],
) =
  var cursor = ts_tree_cursor_new(root)
  defer: ts_tree_cursor_delete(addr cursor)

  var typeStack: seq[string] = @[]
  var reachedRoot = false

  while not reachedRoot:
    let node = ts_tree_cursor_current_node(addr cursor)
    let nType = $ts_node_type(node)
    let s = int(ts_node_start_byte(node))
    let e = int(ts_node_end_byte(node))
    let parentType = if typeStack.len >= 1: typeStack[^1] else: ""
    let grandType = if typeStack.len >= 2: typeStack[^2] else: ""

    let atomic = classifyAtomicNode(node, parentType, lang)
    if atomic.isSome:
      let kind = atomic.get()
      if e > s:
        spans.add(HighlightSpan(start: s, `end`: e, kind: kind))
        if kind in {tkComment, tkString}:
          if lang != langMarkdown or kind == tkComment:
            nonCode.add(TextRange(start: s, `end`: e))
      # 原子区间不再向子节点展开，直接转向兄弟或回溯父节点
      if ts_tree_cursor_goto_next_sibling(addr cursor):
        continue
      while true:
        if not ts_tree_cursor_goto_parent(addr cursor):
          reachedRoot = true
          break
        if typeStack.len > 0:
          discard typeStack.pop()
        if ts_tree_cursor_goto_next_sibling(addr cursor):
          break
      continue

    if ts_node_child_count(node) == 0'u32:
      let leafKind = classifyLeafNode(node, parentType, grandType, text, lang)
      if leafKind != tkPlain and e > s:
        spans.add(HighlightSpan(start: s, `end`: e, kind: leafKind))

    if ts_tree_cursor_goto_first_child(addr cursor):
      typeStack.add(nType)
    elif ts_tree_cursor_goto_next_sibling(addr cursor):
      discard
    else:
      while true:
        if not ts_tree_cursor_goto_parent(addr cursor):
          reachedRoot = true
          break
        if typeStack.len > 0:
          discard typeStack.pop()
        if ts_tree_cursor_goto_next_sibling(addr cursor):
          break

# 向大纲集合追加单个有效符号条目
proc pushOutlineItem(
  items: var seq[OutlineItem],
  name: string,
  kind: OutlineItemKind,
  itemDepth: int,
  offset: int,
  line: int,
) =
  let clean = name.strip()
  if clean.len == 0:
    return
  items.add(OutlineItem(
    id: $items.len & ":" & clean,
    name: clean,
    kind: kind,
    depth: itemDepth,
    offset: offset,
    line: line,
  ))

# 递归遍历收集各类语言的 Outline 大纲条目
proc collectOutlineRecursive(
  node: TSNode,
  text: string,
  lang: LanguageId,
  depth: int,
  items: var seq[OutlineItem],
) =
  let nType = $ts_node_type(node)
  let s = int(ts_node_start_byte(node))
  let row = int(ts_node_start_point(node).row)

  case lang
  of langTypeScript:
    if nType == "interface_declaration":
      let nameNode = childByField(node, "name")
      pushOutlineItem(items, nodeText(nameNode, text), okInterface, depth, s, row)
      let body = childByField(node, "body")
      if not ts_node_is_null(body):
        for i in 0'u32 ..< ts_node_child_count(body):
          collectOutlineRecursive(ts_node_child(body, i), text, lang, depth + 1, items)
      return
    elif nType == "class_declaration":
      let nameNode = childByField(node, "name")
      pushOutlineItem(items, nodeText(nameNode, text), okClass, depth, s, row)
      let body = childByField(node, "body")
      if not ts_node_is_null(body):
        for i in 0'u32 ..< ts_node_child_count(body):
          collectOutlineRecursive(ts_node_child(body, i), text, lang, depth + 1, items)
      return
    elif nType in ["function_declaration", "method_definition"]:
      let nameNode = childByField(node, "name")
      let k = if nType == "method_definition": okMethod else: okFunction
      pushOutlineItem(items, nodeText(nameNode, text), k, depth, s, row)
      return
    elif nType in ["property_signature", "public_field_definition"]:
      let nameNode = childByField(node, "name")
      pushOutlineItem(items, nodeText(nameNode, text), okProperty, depth, s, row)
      return
    elif nType == "lexical_declaration" and depth == 0:
      for i in 0'u32 ..< ts_node_child_count(node):
        let ch = ts_node_child(node, i)
        if $ts_node_type(ch) == "variable_declarator":
          let nameNode = childByField(ch, "name")
          pushOutlineItem(items, nodeText(nameNode, text), okVariable, depth, s, row)
      return

  of langPython:
    if nType == "class_definition":
      let nameNode = childByField(node, "name")
      pushOutlineItem(items, nodeText(nameNode, text), okClass, depth, s, row)
      let body = childByField(node, "body")
      if not ts_node_is_null(body):
        for i in 0'u32 ..< ts_node_child_count(body):
          collectOutlineRecursive(ts_node_child(body, i), text, lang, depth + 1, items)
      return
    elif nType == "function_definition":
      let nameNode = childByField(node, "name")
      let k = if depth > 0: okMethod else: okFunction
      pushOutlineItem(items, nodeText(nameNode, text), k, depth, s, row)
      return
    elif nType in ["assignment", "expression_statement"] and depth == 0:
      if nType == "assignment":
        let leftNode = childByField(node, "left")
        if $ts_node_type(leftNode) == "identifier":
          pushOutlineItem(items, nodeText(leftNode, text), okVariable, depth, s, row)
        return
    elif nType == "decorated_definition":
      for i in 0'u32 ..< ts_node_child_count(node):
        collectOutlineRecursive(ts_node_child(node, i), text, lang, depth, items)
      return

  of langGo:
    if nType == "type_spec":
      let nameNode = childByField(node, "name")
      let typeNode = childByField(node, "type")
      let tt = if ts_node_is_null(typeNode): "" else: $ts_node_type(typeNode)
      let k = if tt == "interface_type": okInterface else: okStruct
      pushOutlineItem(items, nodeText(nameNode, text), k, depth, s, row)
      if not ts_node_is_null(typeNode):
        for i in 0'u32 ..< ts_node_child_count(typeNode):
          collectOutlineRecursive(ts_node_child(typeNode, i), text, lang, depth + 1, items)
      return
    elif nType == "field_declaration" and depth > 0:
      let nameNode = childByField(node, "name")
      if not ts_node_is_null(nameNode):
        pushOutlineItem(items, nodeText(nameNode, text), okProperty, depth, s, row)
      return
    elif nType in ["function_declaration", "method_declaration"]:
      let nameNode = childByField(node, "name")
      let k = if nType == "method_declaration": okMethod else: okFunction
      pushOutlineItem(items, nodeText(nameNode, text), k, depth, s, row)
      return
    elif nType == "var_spec" and depth == 0:
      let nameNode = childByField(node, "name")
      pushOutlineItem(items, nodeText(nameNode, text), okVariable, depth, s, row)
      return

  of langMarkdown:
    if nType == "atx_heading":
      let raw = nodeText(node, text).strip()
      var hashes = 0
      while hashes < raw.len and raw[hashes] == '#':
        inc hashes
      let title = raw[hashes ..< raw.len].strip()
      pushOutlineItem(items, title, okHeading, max(0, hashes - 1), s, row)
      return

  of langPlainText:
    return

  for i in 0'u32 ..< ts_node_child_count(node):
    collectOutlineRecursive(ts_node_child(node, i), text, lang, depth, items)

# 沿目标字节区间向上追溯祖先 AST 节点，提取逐级扩选作用域（跳过孤立的单字符匿名标点叶节点）
proc collectAstScopes(root: TSNode, orderedSel: TextRange): seq[TextRange] =
  result = @[]
  var cur = ts_node_descendant_for_byte_range(root, uint32(orderedSel.start), uint32(orderedSel.`end`))
  while not ts_node_is_null(cur):
    let s = int(ts_node_start_byte(cur))
    let e = int(ts_node_end_byte(cur))
    if e > s:
      # 跳过孤立的单字符匿名标点叶节点（如 { } ( ) [ ]），避免光标紧贴括号时被单字符节点抢占扩选
      let isSingleAnonPunct = (not ts_node_is_named(cur)) and (e - s == 1)
      if not isSingleAnonPunct:
        result.add(TextRange(start: s, `end`: e))
    cur = ts_node_parent(cur)

# 对外暴露的主分析入口：解析语法树并返回高亮、Outline、AST 作用域、非代码区间与光标节点类型
proc analyze*(
  engine: TreeSitterEngine,
  text: string,
  lang: LanguageId,
  primarySelection: SelectionRange,
): AnalysisSnapshot =
  if lang == langPlainText:
    return AnalysisSnapshot(
      spans: @[],
      outline: @[],
      nonCodeRanges: @[],
      astScopes: @[],
      cursorNodeType: "plain_text",
    )

  # 仅当文本内容或语言发生变化时重新调用 Tree-sitter 解析
  if not engine.hasCached or engine.cachedLang != lang or engine.cachedText != text:
    if engine.cachedTree != nil:
      ts_tree_delete(engine.cachedTree)
      engine.cachedTree = nil
    let tsLang = getTSLanguage(lang)
    discard ts_parser_set_language(engine.parser, tsLang)
    engine.cachedTree = ts_parser_parse_string(engine.parser, nil, text.cstring, uint32(text.len))
    engine.cachedLang = lang
    engine.cachedText = text
    engine.hasCached = true

  if engine.cachedTree == nil:
    return AnalysisSnapshot(cursorNodeType: "error")

  let root = ts_tree_root_node(engine.cachedTree)
  var spans: seq[HighlightSpan] = @[]
  var nonCode: seq[TextRange] = @[]
  collectHighlightsAndNonCode(root, text, lang, spans, nonCode)

  var outline: seq[OutlineItem] = @[]
  collectOutlineRecursive(root, text, lang, 0, outline)

  let orderedStart = min(primarySelection.anchor, primarySelection.active)
  let orderedEnd = max(primarySelection.anchor, primarySelection.active)
  let astScopes = collectAstScopes(root, TextRange(start: orderedStart, `end`: orderedEnd))

  let probeByte = uint32(max(0, min(primarySelection.active, max(0, text.len - 1))))
  let namedNode = ts_node_named_descendant_for_byte_range(root, probeByte, probeByte)
  let cursorNodeType =
    if ts_node_is_null(namedNode): $ts_node_type(root)
    else: $ts_node_type(namedNode)

  AnalysisSnapshot(
    spans: spans,
    outline: outline,
    nonCodeRanges: nonCode,
    astScopes: astScopes,
    cursorNodeType: cursorNodeType,
  )
