# config.nims
# Nim 编译器配置：自动接入本机 ~/.nimble/pkgs2/ 下的 sdl2 包并启用 ORC 内存管理

import std/[os, strutils]

# 启用 ORC 内存管理与多线程支持，适配 macOS GUI 与 C FFI 场景
switch("mm", "orc")
switch("threads", "on")

# 直接链接本机 Homebrew / 系统路径下的 SDL2 动态库，避免 macOS dlopen 找不到 libSDL2.dylib
when defined(macosx):
  switch("dynlibOverride", "libSDL2.dylib")
  switch("passL", "-L/usr/local/lib -L/opt/homebrew/lib -lSDL2 -Wl,-rpath,/usr/local/lib -Wl,-rpath,/opt/homebrew/lib")

# 自动搜索用户主目录 ~/.nimble/pkgs2/ 下的 sdl2 包路径并添加到模块搜索路径
let pkgsDir = getHomeDir() / ".nimble" / "pkgs2"
if dirExists(pkgsDir):
  for kind, path in walkDir(pkgsDir):
    if kind == pcDir and extractFilename(path).startsWith("sdl2-"):
      switch("path", path)
      break
