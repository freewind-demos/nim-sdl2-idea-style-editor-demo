# src/model/keymap.nim
# 33 条 IDEA 风格快捷键 SSOT 注册表、物理键位匹配协议、冲突检测与本地 JSON 持久化

import std/[json, options, os, tables]
import ./types

# 辅助构造快捷键绑定对象，自动去重并规范化修饰键顺序
proc kb*(code: string, keyLabel: string, modifiers: openArray[KeyModifier] = []): KeyBinding =
  var dedup: seq[KeyModifier] = @[]
  # 按枚举定义顺序去重插入，确保 ctrl < alt < shift < meta
  for m in [kmCtrl, kmAlt, kmShift, kmMeta]:
    if m in modifiers:
      dedup.add(m)
  KeyBinding(code: code, keyLabel: keyLabel, modifiers: dedup)

# 对任意修饰键序列进行去重和规范化排序
proc sortModifiers*(modifiers: openArray[KeyModifier]): seq[KeyModifier] =
  result = @[]
  for m in [kmCtrl, kmAlt, kmShift, kmMeta]:
    if m in modifiers:
      result.add(m)

# 判断两个键位绑定是否物理等价
proc isSameKeyBinding*(a, b: Option[KeyBinding]): bool =
  if a.isNone or b.isNone:
    return false
  let ba = a.get()
  let bb = b.get()
  if ba.code != bb.code:
    return false
  sortModifiers(ba.modifiers) == sortModifiers(bb.modifiers)

# 默认跳转选中控制符（Shift）
const DEFAULT_SELECTION_MODIFIER* = some(kmShift)

# 分组展示顺序
const COMMAND_GROUP_ORDER*: array[6, CommandGroup] = [
  cgGeneral,
  cgNavigation,
  cgLineEdit,
  cgMultiCursor,
  cgAstBracket,
  cgSearch,
]

# 全量 33 条命令静态规范定义表
let COMMAND_SPECS*: seq[CommandSpec] = @[
  # 通用控制
  CommandSpec(
    id: cidCollapseToSingleCursor,
    group: cgGeneral,
    title: "取消选区/多光标",
    defaultMacBinding: kb("Escape", "⎋", []),
    supportsShiftSelection: false,
    requiresEditorFocus: true,
    requiredFeature: none(LanguageFeature),
  ),
  # 光标与词导航
  CommandSpec(
    id: cidMoveToLineStart,
    group: cgNavigation,
    title: "跳到行首",
    defaultMacBinding: kb("ArrowLeft", "←", [kmMeta]),
    supportsShiftSelection: true,
    requiresEditorFocus: true,
    requiredFeature: none(LanguageFeature),
  ),
  CommandSpec(
    id: cidMoveToLineEnd,
    group: cgNavigation,
    title: "跳到行尾",
    defaultMacBinding: kb("ArrowRight", "→", [kmMeta]),
    supportsShiftSelection: true,
    requiresEditorFocus: true,
    requiredFeature: none(LanguageFeature),
  ),
  CommandSpec(
    id: cidMoveToFileStart,
    group: cgNavigation,
    title: "跳到文件头",
    defaultMacBinding: kb("ArrowUp", "↑", [kmMeta]),
    supportsShiftSelection: true,
    requiresEditorFocus: true,
    requiredFeature: none(LanguageFeature),
  ),
  CommandSpec(
    id: cidMoveToFileEnd,
    group: cgNavigation,
    title: "跳到文件尾",
    defaultMacBinding: kb("ArrowDown", "↓", [kmMeta]),
    supportsShiftSelection: true,
    requiresEditorFocus: true,
    requiredFeature: none(LanguageFeature),
  ),
  CommandSpec(
    id: cidMoveWordLeft,
    group: cgNavigation,
    title: "前跳一个词",
    defaultMacBinding: kb("ArrowLeft", "←", [kmAlt]),
    supportsShiftSelection: true,
    requiresEditorFocus: true,
    requiredFeature: none(LanguageFeature),
  ),
  CommandSpec(
    id: cidMoveWordRight,
    group: cgNavigation,
    title: "后跳一个词",
    defaultMacBinding: kb("ArrowRight", "→", [kmAlt]),
    supportsShiftSelection: true,
    requiresEditorFocus: true,
    requiredFeature: none(LanguageFeature),
  ),
  CommandSpec(
    id: cidGotoLine,
    group: cgNavigation,
    title: "跳转到指定行",
    defaultMacBinding: kb("KeyG", "G", [kmMeta]),
    supportsShiftSelection: false,
    requiresEditorFocus: false,
    requiredFeature: none(LanguageFeature),
  ),
  # 行编辑
  CommandSpec(
    id: cidDeleteLine,
    group: cgLineEdit,
    title: "删除当前行",
    defaultMacBinding: kb("KeyY", "Y", [kmMeta]),
    supportsShiftSelection: false,
    requiresEditorFocus: true,
    requiredFeature: none(LanguageFeature),
  ),
  CommandSpec(
    id: cidDuplicateLine,
    group: cgLineEdit,
    title: "复制行到下方",
    defaultMacBinding: kb("KeyD", "D", [kmMeta]),
    supportsShiftSelection: false,
    requiresEditorFocus: true,
    requiredFeature: none(LanguageFeature),
  ),
  CommandSpec(
    id: cidSplitLine,
    group: cgLineEdit,
    title: "折成两行但光标不变",
    defaultMacBinding: kb("Enter", "↩", [kmMeta]),
    supportsShiftSelection: false,
    requiresEditorFocus: true,
    requiredFeature: none(LanguageFeature),
  ),
  CommandSpec(
    id: cidJoinLines,
    group: cgLineEdit,
    title: "合并相邻两行",
    defaultMacBinding: kb("KeyJ", "J", [kmShift, kmMeta]),
    supportsShiftSelection: false,
    requiresEditorFocus: true,
    requiredFeature: none(LanguageFeature),
  ),
  CommandSpec(
    id: cidInsertLineBelow,
    group: cgLineEdit,
    title: "下方插入新行",
    defaultMacBinding: kb("Enter", "↩", [kmShift]),
    supportsShiftSelection: false,
    requiresEditorFocus: true,
    requiredFeature: none(LanguageFeature),
  ),
  CommandSpec(
    id: cidInsertLineAbove,
    group: cgLineEdit,
    title: "上方插入新行",
    defaultMacBinding: kb("Enter", "↩", [kmShift, kmMeta]),
    supportsShiftSelection: false,
    requiresEditorFocus: true,
    requiredFeature: none(LanguageFeature),
  ),
  CommandSpec(
    id: cidMoveLineUp,
    group: cgLineEdit,
    title: "向上移动行",
    defaultMacBinding: kb("ArrowUp", "↑", [kmAlt]),
    supportsShiftSelection: false,
    requiresEditorFocus: true,
    requiredFeature: none(LanguageFeature),
  ),
  CommandSpec(
    id: cidMoveLineDown,
    group: cgLineEdit,
    title: "向下移动行",
    defaultMacBinding: kb("ArrowDown", "↓", [kmAlt]),
    supportsShiftSelection: false,
    requiresEditorFocus: true,
    requiredFeature: none(LanguageFeature),
  ),
  CommandSpec(
    id: cidToggleLineComment,
    group: cgLineEdit,
    title: "注释/取消注释",
    defaultMacBinding: kb("Slash", "/", [kmMeta]),
    supportsShiftSelection: false,
    requiresEditorFocus: true,
    requiredFeature: some(lfComment),
  ),
  CommandSpec(
    id: cidFormatCode,
    group: cgLineEdit,
    title: "格式化代码",
    defaultMacBinding: kb("KeyL", "L", [kmAlt, kmMeta]),
    supportsShiftSelection: false,
    requiresEditorFocus: true,
    requiredFeature: some(lfFormat),
  ),
  # 多光标
  CommandSpec(
    id: cidCloneCaretBelow,
    group: cgMultiCursor,
    title: "向下增/收列光标",
    defaultMacBinding: kb("ArrowDown", "↓", [kmCtrl, kmShift]),
    supportsShiftSelection: false,
    requiresEditorFocus: true,
    requiredFeature: none(LanguageFeature),
  ),
  CommandSpec(
    id: cidCloneCaretAbove,
    group: cgMultiCursor,
    title: "向上增/收列光标",
    defaultMacBinding: kb("ArrowUp", "↑", [kmCtrl, kmShift]),
    supportsShiftSelection: false,
    requiresEditorFocus: true,
    requiredFeature: none(LanguageFeature),
  ),
  CommandSpec(
    id: cidSelectNextOccurrence,
    group: cgMultiCursor,
    title: "选中下一个匹配",
    defaultMacBinding: kb("KeyG", "G", [kmCtrl]),
    supportsShiftSelection: false,
    requiresEditorFocus: true,
    requiredFeature: none(LanguageFeature),
  ),
  CommandSpec(
    id: cidUnselectOccurrence,
    group: cgMultiCursor,
    title: "回退上一个匹配",
    defaultMacBinding: kb("KeyG", "G", [kmCtrl, kmShift]),
    supportsShiftSelection: false,
    requiresEditorFocus: true,
    requiredFeature: none(LanguageFeature),
  ),
  CommandSpec(
    id: cidSelectAllOccurrences,
    group: cgMultiCursor,
    title: "选中全部匹配",
    defaultMacBinding: kb("KeyG", "G", [kmCtrl, kmMeta]),
    supportsShiftSelection: false,
    requiresEditorFocus: true,
    requiredFeature: none(LanguageFeature),
  ),
  # AST 与括号
  CommandSpec(
    id: cidExpandSelection,
    group: cgAstBracket,
    title: "AST 扩大选区",
    defaultMacBinding: kb("KeyE", "E", [kmMeta]),
    supportsShiftSelection: false,
    requiresEditorFocus: true,
    requiredFeature: none(LanguageFeature),
  ),
  CommandSpec(
    id: cidShrinkSelection,
    group: cgAstBracket,
    title: "AST 缩小选区",
    defaultMacBinding: kb("KeyE", "E", [kmShift, kmMeta]),
    supportsShiftSelection: false,
    requiresEditorFocus: true,
    requiredFeature: none(LanguageFeature),
  ),
  CommandSpec(
    id: cidJumpToEnclosingOpenBracket,
    group: cgAstBracket,
    title: "跳到外层左括号",
    defaultMacBinding: kb("BracketLeft", "[", [kmMeta]),
    supportsShiftSelection: true,
    requiresEditorFocus: true,
    requiredFeature: none(LanguageFeature),
  ),
  CommandSpec(
    id: cidJumpToInnerBracket,
    group: cgAstBracket,
    title: "内收左括号",
    defaultMacBinding: kb("BracketLeft", "[", [kmShift, kmMeta]),
    supportsShiftSelection: false,
    requiresEditorFocus: true,
    requiredFeature: none(LanguageFeature),
  ),
  CommandSpec(
    id: cidJumpToMatchingBracket,
    group: cgAstBracket,
    title: "跳到匹配括号",
    defaultMacBinding: kb("BracketRight", "]", [kmMeta]),
    supportsShiftSelection: true,
    requiresEditorFocus: true,
    requiredFeature: none(LanguageFeature),
  ),
  CommandSpec(
    id: cidShowOutline,
    group: cgAstBracket,
    title: "显示大纲",
    defaultMacBinding: kb("F12", "F12", [kmMeta]),
    supportsShiftSelection: false,
    requiresEditorFocus: false,
    requiredFeature: some(lfOutline),
  ),
  CommandSpec(
    id: cidPrevOutlineItem,
    group: cgAstBracket,
    title: "上一个大纲字段",
    defaultMacBinding: kb("ArrowUp", "↑", [kmCtrl]),
    supportsShiftSelection: false,
    requiresEditorFocus: true,
    requiredFeature: some(lfOutline),
  ),
  CommandSpec(
    id: cidNextOutlineItem,
    group: cgAstBracket,
    title: "下一个大纲字段",
    defaultMacBinding: kb("ArrowDown", "↓", [kmCtrl]),
    supportsShiftSelection: false,
    requiresEditorFocus: true,
    requiredFeature: some(lfOutline),
  ),
  # 查找与替换
  CommandSpec(
    id: cidOpenFind,
    group: cgSearch,
    title: "查找",
    defaultMacBinding: kb("KeyF", "F", [kmMeta]),
    supportsShiftSelection: false,
    requiresEditorFocus: false,
    requiredFeature: none(LanguageFeature),
  ),
  CommandSpec(
    id: cidOpenReplace,
    group: cgSearch,
    title: "替换",
    defaultMacBinding: kb("KeyR", "R", [kmMeta]),
    supportsShiftSelection: false,
    requiresEditorFocus: false,
    requiredFeature: none(LanguageFeature),
  ),
]

# 按命令 ID 检索规范元信息
proc getCommandSpec*(id: CommandId): CommandSpec =
  for spec in COMMAND_SPECS:
    if spec.id == id:
      return spec
  COMMAND_SPECS[0]

# 生成默认 macOS 快捷键映射表
proc createDefaultMacBindings*(): Table[CommandId, KeyBinding] =
  result = initTable[CommandId, KeyBinding]()
  for spec in COMMAND_SPECS:
    result[spec.id] = spec.defaultMacBinding

# 快捷键配置结构（包含键位映射表与跳转选中控制符）
type
  KeymapConfig* = object
    bindings*: Table[CommandId, KeyBinding]
    selectionModifier*: Option[KeyModifier]

# 构造默认快捷键配置
proc createDefaultKeymapConfig*(): KeymapConfig =
  KeymapConfig(
    bindings: createDefaultMacBindings(),
    selectionModifier: DEFAULT_SELECTION_MODIFIER,
  )

# 判断命令在当前语言能力集下是否启用
proc isCommandEnabledForLanguage*(id: CommandId, features: set[LanguageFeature]): bool =
  let spec = getCommandSpec(id)
  if spec.requiredFeature.isNone:
    return true
  spec.requiredFeature.get() in features

# 精确匹配物理键位
proc matchesExactBinding*(binding: KeyBinding, ev: KeyEventInput): bool =
  if binding.code != ev.code:
    return false
  sortModifiers(binding.modifiers) == sortModifiers(ev.modifiers)

# 剥离跳转选中控制符后匹配支持扩选的导航命令
proc matchesWithSelectionModifier*(
  binding: KeyBinding,
  ev: KeyEventInput,
  selMod: KeyModifier,
): bool =
  if binding.code != ev.code:
    return false
  if selMod in binding.modifiers:
    return false
  if selMod notin ev.modifiers:
    return false
  var stripped: seq[KeyModifier] = @[]
  for m in ev.modifiers:
    if m != selMod:
      stripped.add(m)
  sortModifiers(stripped) == sortModifiers(binding.modifiers)

# 核心按键匹配入口：精确匹配优先，其次剥离跳转选中控制符匹配导航命令
proc matchCommand*(
  bindings: Table[CommandId, KeyBinding],
  selectionModifier: Option[KeyModifier],
  ev: KeyEventInput,
  features: set[LanguageFeature],
): Option[MatchedCommand] =
  if ev.isComposing:
    return none(MatchedCommand)

  # 第一轮：优先精确匹配（保证 Shift+Cmd+[ 先命中内收左括号，而非拆解为 Cmd+[ + Shift）
  for spec in COMMAND_SPECS:
    if not isCommandEnabledForLanguage(spec.id, features):
      continue
    if spec.id in bindings:
      let b = bindings[spec.id]
      if matchesExactBinding(b, ev):
        return some(MatchedCommand(commandId: spec.id, extendSelection: false))

  # 第二轮：剥离跳转选中控制符后匹配可扩选导航命令
  if selectionModifier.isSome:
    let selMod = selectionModifier.get()
    for spec in COMMAND_SPECS:
      if not isCommandEnabledForLanguage(spec.id, features):
        continue
      if not spec.supportsShiftSelection:
        continue
      if spec.id in bindings:
        let b = bindings[spec.id]
        if matchesWithSelectionModifier(b, ev, selMod):
          return some(MatchedCommand(commandId: spec.id, extendSelection: true))

  none(MatchedCommand)

# 检测某命令当前绑定与同语言启用的其他命令是否存在键位冲突
proc findConflicts*(
  bindings: Table[CommandId, KeyBinding],
  targetId: CommandId,
  features: set[LanguageFeature],
): seq[CommandId] =
  result = @[]
  if not isCommandEnabledForLanguage(targetId, features):
    return
  if targetId notin bindings:
    return
  let target = bindings[targetId]
  for spec in COMMAND_SPECS:
    if spec.id == targetId:
      continue
    if not isCommandEnabledForLanguage(spec.id, features):
      continue
    if spec.id in bindings and isSameKeyBinding(some(bindings[spec.id]), some(target)):
      result.add(spec.id)

# 格式化修饰键为 Mac 符号标签
proc formatModifierSymbol*(m: KeyModifier): string =
  case m
  of kmCtrl: "⌃"
  of kmAlt: "⌥"
  of kmShift: "⇧"
  of kmMeta: "⌘"

# 格式化跳转选中控制符下拉标签
proc formatSelectionModifier*(m: Option[KeyModifier]): string =
  if m.isNone:
    return "无（关闭）"
  case m.get()
  of kmShift: "⇧ Shift"
  of kmCtrl: "⌃ Control"
  of kmAlt: "⌥ Option"
  of kmMeta: "⌘ Command"

# 格式化完整快捷键为展示字符串（例如 ⌘⇧J）
proc formatKeyBinding*(b: KeyBinding): string =
  var parts = ""
  for m in sortModifiers(b.modifiers):
    parts.add(formatModifierSymbol(m))
  parts.add(b.keyLabel)
  parts

# 编译期推导仓库根目录兜底路径（src/model/keymap.nim 向上三级）
const COMPILE_REPO_ROOT = currentSourcePath().parentDir().parentDir().parentDir()

# 查找当前仓库根目录（优先从可执行文件向上定位 .git / config.nims，其次回落编译期路径或当前目录）
proc findRepoRoot*(): string =
  var dir = getAppDir()
  while dir.len > 0:
    if dirExists(dir / ".git") or fileExists(dir / "config.nims"):
      return dir
    let parent = parentDir(dir)
    if parent == dir:
      break
    dir = parent
  if dirExists(COMPILE_REPO_ROOT / ".git") or fileExists(COMPILE_REPO_ROOT / "config.nims"):
    return COMPILE_REPO_ROOT
  getCurrentDir()

# 默认配置文件路径（直接存放在当前仓库根目录下的 keymap.json）
proc keymapConfigPath*(): string =
  findRepoRoot() / "keymap.json"

# 将快捷键配置保存到本地 JSON 文件（支持传入自定义路径以便单元测试隔离）
proc saveKeymapConfig*(cfg: KeymapConfig, customPath = "") =
  let path = if customPath.len > 0: customPath else: keymapConfigPath()
  createDir(parentDir(path))
  var bindingsNode = newJObject()
  for spec in COMMAND_SPECS:
    if spec.id in cfg.bindings:
      let b = cfg.bindings[spec.id]
      var modsNode = newJArray()
      for m in b.modifiers:
        modsNode.add(newJString($m))
      bindingsNode[$spec.id] = %*{
        "code": b.code,
        "keyLabel": b.keyLabel,
        "modifiers": modsNode,
      }
  var root = %*{
    "selectionModifier": (if cfg.selectionModifier.isSome: newJString($cfg.selectionModifier.get()) else: newJNull()),
    "bindings": bindingsNode,
  }
  writeFile(path, pretty(root))

# 解析单个修饰键字符串
proc parseModifier(s: string): Option[KeyModifier] =
  case s
  of "ctrl": some(kmCtrl)
  of "alt": some(kmAlt)
  of "shift": some(kmShift)
  of "meta": some(kmMeta)
  else: none(KeyModifier)

# 从本地 JSON 文件加载快捷键配置，缺失或损坏时回退默认配置
proc loadKeymapConfig*(customPath = ""): KeymapConfig =
  result = createDefaultKeymapConfig()
  let path = if customPath.len > 0: customPath else: keymapConfigPath()
  if not fileExists(path):
    return
  try:
    let root = parseJson(readFile(path))
    if root.hasKey("selectionModifier"):
      let sm = root["selectionModifier"]
      if sm.kind == JNull:
        result.selectionModifier = none(KeyModifier)
      elif sm.kind == JString:
        result.selectionModifier = parseModifier(sm.getStr())
    if root.hasKey("bindings") and root["bindings"].kind == JObject:
      var loaded = initTable[CommandId, KeyBinding]()
      let bObj = root["bindings"]
      for spec in COMMAND_SPECS:
        let key = $spec.id
        if bObj.hasKey(key) and bObj[key].kind == JObject:
          let item = bObj[key]
          var mods: seq[KeyModifier] = @[]
          if item.hasKey("modifiers") and item["modifiers"].kind == JArray:
            for mNode in item["modifiers"]:
              let parsed = parseModifier(mNode.getStr())
              if parsed.isSome:
                mods.add(parsed.get())
          loaded[spec.id] = kb(
            item{"code"}.getStr(spec.defaultMacBinding.code),
            item{"keyLabel"}.getStr(spec.defaultMacBinding.keyLabel),
            mods,
          )
      result.bindings = loaded
  except CatchableError:
    result = createDefaultKeymapConfig()
