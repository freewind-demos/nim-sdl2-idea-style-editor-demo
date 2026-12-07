# src/lang/treesitter_ffi.nim
# Tree-sitter C 运行时与多语言语法解析器（TypeScript / Python / Go / Markdown）Nim FFI 绑定

import std/os

# 在编译期基于当前源码文件定位 vendored tree-sitter 源码目录
const
  vendorDir = currentSourcePath().parentDir().parentDir().parentDir() / "vendor" / "tree-sitter"
  tsIncludeDir = vendorDir / "runtime" / "include"
  tsSrcDir = vendorDir / "runtime" / "src"
  tsLangSrcDir = vendorDir / "typescript" / "src"

# 向 C 编译器注入 Tree-sitter 头文件搜索路径，并静态编译运行时与 4 种语言解析器
{.passC: "-I" & quoteShell(tsIncludeDir) & " -I" & quoteShell(tsSrcDir) & " -I" & quoteShell(tsLangSrcDir).}
{.compile: vendorDir / "runtime" / "src" / "lib.c".}
{.compile: vendorDir / "typescript" / "src" / "parser.c".}
{.compile: vendorDir / "typescript" / "src" / "scanner.c".}
{.compile: vendorDir / "python" / "src" / "parser.c".}
{.compile: vendorDir / "python" / "src" / "scanner.c".}
{.compile: vendorDir / "go" / "src" / "parser.c".}
{.compile: vendorDir / "markdown" / "src" / "parser.c".}
{.compile: vendorDir / "markdown" / "src" / "scanner.c".}

# Tree-sitter 不透明指针与值类型定义（与 api.h 内存布局严格一致）
type
  TSParser* = pointer
  TSLanguage* = pointer
  TSTree* = pointer

  TSPoint* {.bycopy.} = object
    row*: uint32
    column*: uint32

  TSNode* {.bycopy.} = object
    context*: array[4, uint32]
    id*: pointer
    tree*: pointer

  TSTreeCursor* {.bycopy.} = object
    tree*: pointer
    id*: pointer
    context*: array[3, uint32]

# Tree-sitter 核心解析器与语法树生命周期 C 接口
proc ts_parser_new*(): TSParser {.importc, cdecl.}
proc ts_parser_delete*(parser: TSParser) {.importc, cdecl.}
proc ts_parser_set_language*(parser: TSParser, lang: TSLanguage): bool {.importc, cdecl.}
proc ts_parser_parse_string*(parser: TSParser, oldTree: TSTree, str: cstring, len: uint32): TSTree {.importc, cdecl.}
proc ts_tree_delete*(tree: TSTree) {.importc, cdecl.}
proc ts_tree_root_node*(tree: TSTree): TSNode {.importc, cdecl.}

# 语法节点属性与父子遍历 C 接口
proc ts_node_type*(node: TSNode): cstring {.importc, cdecl.}
proc ts_node_is_null*(node: TSNode): bool {.importc, cdecl.}
proc ts_node_is_named*(node: TSNode): bool {.importc, cdecl.}
proc ts_node_start_byte*(node: TSNode): uint32 {.importc, cdecl.}
proc ts_node_end_byte*(node: TSNode): uint32 {.importc, cdecl.}
proc ts_node_start_point*(node: TSNode): TSPoint {.importc, cdecl.}
proc ts_node_end_point*(node: TSNode): TSPoint {.importc, cdecl.}
proc ts_node_parent*(node: TSNode): TSNode {.importc, cdecl.}
proc ts_node_child_count*(node: TSNode): uint32 {.importc, cdecl.}
proc ts_node_child*(node: TSNode, idx: uint32): TSNode {.importc, cdecl.}
proc ts_node_child_by_field_name*(node: TSNode, name: cstring, len: uint32): TSNode {.importc, cdecl.}
proc ts_node_descendant_for_byte_range*(node: TSNode, startByte, endByte: uint32): TSNode {.importc, cdecl.}
proc ts_node_named_descendant_for_byte_range*(node: TSNode, startByte, endByte: uint32): TSNode {.importc, cdecl.}

# 高效语法树游标（TreeCursor）遍历 C 接口
proc ts_tree_cursor_new*(node: TSNode): TSTreeCursor {.importc, cdecl.}
proc ts_tree_cursor_delete*(cursor: ptr TSTreeCursor) {.importc, cdecl.}
proc ts_tree_cursor_current_node*(cursor: ptr TSTreeCursor): TSNode {.importc, cdecl.}
proc ts_tree_cursor_goto_first_child*(cursor: ptr TSTreeCursor): bool {.importc, cdecl.}
proc ts_tree_cursor_goto_next_sibling*(cursor: ptr TSTreeCursor): bool {.importc, cdecl.}
proc ts_tree_cursor_goto_parent*(cursor: ptr TSTreeCursor): bool {.importc, cdecl.}

# 4 种内置 Tree-sitter 语言构造入口
proc tree_sitter_typescript*(): TSLanguage {.importc, cdecl.}
proc tree_sitter_python*(): TSLanguage {.importc, cdecl.}
proc tree_sitter_go*(): TSLanguage {.importc, cdecl.}
proc tree_sitter_markdown*(): TSLanguage {.importc, cdecl.}

# Nim 侧便捷工具：获取指定字段名的子节点
proc childByField*(node: TSNode, fieldName: string): TSNode =
  ts_node_child_by_field_name(node, fieldName.cstring, fieldName.len.uint32)

# Nim 侧便捷工具：截取出节点在源码中的精确文本片段
proc nodeText*(node: TSNode, source: string): string =
  if ts_node_is_null(node):
    return ""
  let s = int(ts_node_start_byte(node))
  let e = int(ts_node_end_byte(node))
  if s >= 0 and e >= s and e <= source.len:
    return source[s ..< e]
  ""
