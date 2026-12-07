# nim-sdl2-idea-style-editor-demo

## 简介

本 Demo 使用 Nim 2.4.2 搭配 SDL2、macOS CoreGraphics/CoreText 与 Tree-sitter C 解析引擎，从零构建一个原生桌面版 IDEA 风格代码编辑器。完整演示 33 条可定制且支持单个键位实时录制的快捷键、可逆列光标与多匹配选区、AST 扩缩选区栈、非代码假括号过滤、Outline 结构大纲、查找替换与语言能力裁剪。

## 快速开始

### 环境要求

1. macOS（依赖系统内置 CoreGraphics / CoreText / CoreFoundation 框架）
2. Nim 2.4.2（`/usr/local/bin/nim`）
3. SDL2 运行库（可通过 Homebrew 安装 `sdl2`）与 `~/.nimble/pkgs2/sdl2-*` Nim 绑定包

### 运行

```bash
# 1. 编译并运行核心逻辑单元测试
nim c -r -o:bin/test_editor tests/test_editor.nim

# 2. 编译发布版桌面可执行程序
nim c -d:release -o:bin/nim-idea-editor src/main.nim

# 3. 启动桌面编辑器
./bin/nim-idea-editor
```

## 注意事项

- 快捷键绑定会自动持久化到 `~/.config/nim-idea-style-editor-demo/keymap.json`，在右侧面板点击任意快捷键徽章即可进入实时录制模式，按 `Esc` 取消录制，按 `Backspace` 解除绑定。
- 切换到 `Plain Text` 纯文本模式后，编辑器会根据能力端口自动隐藏注释、格式化与大纲相关命令，不再拦截 `⌘/`、`⌥⌘L`、`⌘F12`、`⌃↑`、`⌃↓`。
- 仓库内 `vendor/tree-sitter/` 已内嵌精简版 Tree-sitter C 运行时与 TypeScript / Python / Go / Markdown 语法解析器源码，无需额外拉取外部动态库即可静态编译。

## 教程

### 1. 关键概念、背景

主流 IDE（如 JetBrains IDEA）的编辑效率核心在于“可逆状态栈”与“物理键位分层协议”：

- 可逆状态栈：包含按行锚点延伸的可逆列光标栈（`⌃⇧↓`/`⌃⇧↑` 越过起点自动收回）、连续多匹配历史栈（`⌃G`/`⌃⇧G`）、AST 扩缩选区栈（`⌘E`/`⇧⌘E`）与外层括号回退栈（`⌘[`/`⇧⌘[`）。
- 物理键位分层匹配：先执行精确匹配，再剥离“跳转选中控制符（默认 `Shift`）”匹配支持扩选的导航命令，从而保证 `⇧⌘[` 准确命中“内收左括号”，而 `⇧⌘←` 自动扩展选区到智能行首。
- 能力裁剪端口：命令通过声明依赖 `comment` / `outline` / `ast` / `format` 能力，在纯文本模式下自动退化并放行按键。

### 2. Demo 原理

整体分为三层独立协作模块：

- 文档与状态机层（`src/model/`）：全部采用 UTF-8 字节偏移与纯函数演算，支持中文与英文混排下的多光标合并、Smart Home、行编辑、搜索替换及 200 步带打字合并的 Undo/Redo 快照。
- Tree-sitter 语义层（`src/lang/`）：通过 Nim `{.compile: ...}` 将 Tree-sitter C 运行时与 4 种语言静态链接进二进制，单遍 `TSTreeCursor` 遍历即可产出语法高亮跨度、注释/字符串非代码区间、Outline 大纲树与祖先 AST 作用域。
- 原生 Retina 渲染层（`src/ui/`）：使用 SDL2 接管窗口与高精度键盘/鼠标/IME 输入，并通过 CoreGraphics 翻转坐标系与 CoreText 单行 `CTLine` 混排完成 Menlo + 苹方中文字体的亚像素渲染与精确点击命中。

### 3. 关键代码解读

- `src/model/keymap.nim`：定义 33 条命令规格与 `matchCommand` 两阶段匹配算法，同时提供 `findConflicts` 同语言冲突检测与 JSON 配置读写。
- `src/model/document.nim` 与 `src/model/history.nim`：封装选区归一化 `normalizeSelections`、行操作纯函数及包含 `selectionHistory` / `bracketHistory` / `occurrenceHistory` / `columnCaretAnchor` 的状态迁移器。
- `src/lang/treesitter_ffi.nim` 与 `src/lang/analyzer.nim`：直接对接 `ts_parser_parse_string` 与 `ts_tree_cursor_new`，在避免正则误判的同时为 `⌘[` / `⌘]` 提供精确的非代码区间过滤。
- `src/ui/canvas.nim` 与 `src/main.nim`：维护 UTF-8 字节与 CoreText UTF-16 码元的双向映射，确保在包含中文注释与字符串的源码中点击定位、框选和光标闪烁坐标严丝合缝。
