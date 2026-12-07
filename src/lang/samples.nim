# src/lang/samples.nim
# 内置 5 套可切换语言定义与开箱即用示例代码（TypeScript / Python / Go / Markdown / Plain Text）

import std/options
import ../model/types

# 语言列表配置（有序展示在顶部语言切换选择器）
let LANGUAGES*: seq[LanguageSemantics] = @[
  LanguageSemantics(
    id: langTypeScript,
    label: "TypeScript",
    fileName: "taskFormatter.ts",
    commentPrefix: some("//"),
    features: {lfComment, lfOutline, lfAst, lfFormat},
  ),
  LanguageSemantics(
    id: langPython,
    label: "Python",
    fileName: "task_formatter.py",
    commentPrefix: some("#"),
    features: {lfComment, lfOutline, lfAst, lfFormat},
  ),
  LanguageSemantics(
    id: langGo,
    label: "Go",
    fileName: "task_formatter.go",
    commentPrefix: some("//"),
    features: {lfComment, lfOutline, lfAst, lfFormat},
  ),
  LanguageSemantics(
    id: langMarkdown,
    label: "Markdown",
    fileName: "guide.md",
    commentPrefix: some("//"),
    features: {lfComment, lfOutline, lfAst, lfFormat},
  ),
  LanguageSemantics(
    id: langPlainText,
    label: "Plain Text",
    fileName: "notes.txt",
    commentPrefix: none(string),
    features: {},
  ),
]

# TypeScript 示例源码（含注释假括号、嵌套回调与多光标测试标识符）
const TS_SAMPLE* = """// 示例：包含 (注释里的假括号) 与嵌套结构，用于测试 AST 与括号跳转
export interface TaskItem {
  id: number
  title: string
  tags: string[]
}

export class TaskFormatter {
  private readonly prefix: string

  constructor(prefix: string) {
    this.prefix = prefix
  }

  formatItem(item: TaskItem): string {
    const cleanTitle = item.title.trim()
    // 字符串中的 "[测试]" 不应干扰外层括号匹配
    return `[${this.prefix}] ${cleanTitle} (${item.tags.length})`
  }

  renderAll(items: TaskItem[]): string[] {
    const activeItems = items.filter((item) => {
      return item.title.length > 0 && item.tags.length > 0
    })

    return activeItems.map((item) => this.formatItem(item))
  }
}

const sampleItems: TaskItem[] = [
  { id: 1, title: "实现 AST 扩大选区", tags: ["ast", "select"] },
  { id: 2, title: "支持 IDEA 可逆多光标", tags: ["cursor", "keymap"] },
  { id: 3, title: "高亮全部匹配标识符", tags: ["highlight", "search"] },
]

const formatter = new TaskFormatter("IDEA")
for (const line of formatter.renderAll(sampleItems)) {
  console.log(line)
}
"""

# Python 示例源码
const PYTHON_SAMPLE* = """# 示例：包含 (注释里的假括号) 与缩进块，演示 Python 大纲与编辑操作
from dataclasses import dataclass


@dataclass
class TaskItem:
    id: int
    title: str
    tags: list[str]


class TaskFormatter:
    prefix: str

    def __init__(self, prefix: str) -> None:
        self.prefix = prefix

    def format_item(self, item: TaskItem) -> str:
        clean_title = item.title.strip()
        # 字符串中的 "[测试]" 不应干扰括号匹配
        return f"[{self.prefix}] {clean_title} ({len(item.tags)})"

    def render_all(self, items: list[TaskItem]) -> list[str]:
        active = [item for item in items if item.title and item.tags]
        return [self.format_item(item) for item in active]


sample_items = [
    TaskItem(1, "实现 Python 语法高亮", ["python", "outline"]),
    TaskItem(2, "支持 IDEA 可逆多光标", ["cursor", "keymap"]),
    TaskItem(3, "演示字段上下快速跳转", ["ctrl-up", "ctrl-down"]),
]

formatter = TaskFormatter("IDEA")
for text in formatter.render_all(sample_items):
    print(text)
"""

# Go 示例源码
const GO_SAMPLE* = """// 示例：包含 (注释里的假括号) 与结构体，演示 Go 大纲与字段跳转
package main

import (
	"fmt"
	"strings"
)

type TaskItem struct {
	ID    int
	Title string
	Tags  []string
}

type TaskFormatter struct {
	prefix string
}

func (f *TaskFormatter) FormatItem(item TaskItem) string {
	cleanTitle := strings.TrimSpace(item.Title)
	// 字符串中的 "[测试]" 不应干扰括号匹配
	return fmt.Sprintf("[%s] %s (%d)", f.prefix, cleanTitle, len(item.Tags))
}

func (f *TaskFormatter) RenderAll(items []TaskItem) []string {
	result := make([]string, 0, len(items))
	for _, item := range items {
		if item.Title != "" && len(item.Tags) > 0 {
			result = append(result, f.FormatItem(item))
		}
	}
	return result
}

var sampleItems = []TaskItem{
	{ID: 1, Title: "实现 Go 结构体大纲", Tags: []string{"go", "struct"}},
	{ID: 2, Title: "支持 Ctrl+上下跳字段", Tags: []string{"outline", "jump"}},
}

func main() {
	formatter := &TaskFormatter{prefix: "IDEA"}
	for _, line := range formatter.RenderAll(sampleItems) {
		fmt.Println(line)
	}
}
"""

# Markdown 示例源码
const MARKDOWN_SAMPLE* = """# IDEA 风格编辑器 Markdown 语法全览

这份文档同时演示 `⌘F12` 大纲层级、`⌃↑/⌃↓` 标题跳转与 `⌘E` 章节级扩选。

## 1. 行内文本样式与链接

- **加粗重点**、*斜体强调*、***粗斜体组合*** 与 ~~已废弃写法~~
- 行内代码片段：`normalizeSelections(selections, text.len)`
- 普通链接：[Freewind Demos](https://github.com/freewind-demos)

## 2. 多光标与快捷键能力

1. 按 `⌘←` 在缩进处触发 Smart Home
2. 按 `⌘[` / `⌘]` 在 `[链接文本](地址)` 括号间跳转
3. 按 `⌃G` 连续选中相同的 `TaskItem` 关键词

## 3. 代码块嵌套展示

```typescript
export function greet(name: string): string {
  return `Hello, ${name}!`
}
```
"""

# 纯文本模式示例（演示能力裁剪后自动隐藏注释/大纲/格式化）
const PLAIN_TEXT_SAMPLE* = """纯文本模式演示：能力驱动裁剪生效

1. 右侧边栏已自动隐藏“注释/取消注释”、“格式化代码”、“显示大纲”与“大纲跳转”。
2. 此时按下 ⌘/、⌥⌘L、⌘F12、⌃↑、⌃↓ 不会被编辑器快捷键拦截。
3. 依然完整保留以下基础与多光标能力：
   - ⌘← / ⌘→ Smart Home 与行尾跳转
   - ⌥← / ⌥→ 按词跳转，搭配 ⇧ 可直接扩展选区
   - ⌃⇧↑ / ⌃⇧↓ 可逆列光标延伸
   - ⌃G / ⌃⇧G / ⌃⌘G 连续匹配选中与回退
   - ⌘E / ⇧⌘E 退化为 词 -> 行 -> 段落 -> 全文 的层次扩缩选区
"""

# 根据语言枚举获取默认语言配置
proc getLanguageMeta*(lang: LanguageId): LanguageSemantics =
  for item in LANGUAGES:
    if item.id == lang:
      return item
  LANGUAGES[0]

# 根据语言枚举获取对应开箱示例文本
proc getLanguageSample*(lang: LanguageId): string =
  case lang
  of langTypeScript: TS_SAMPLE
  of langPython: PYTHON_SAMPLE
  of langGo: GO_SAMPLE
  of langMarkdown: MARKDOWN_SAMPLE
  of langPlainText: PLAIN_TEXT_SAMPLE
