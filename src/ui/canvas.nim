# src/ui/canvas.nim
# 基于 CoreGraphics + CoreText 的高分屏离屏画布封装：支持圆角矩形、裁剪、CJK 自动回退字体测量与单行多色渲染

import std/[options, unicode]
import sdl2

# 链接 macOS 原生绘图与文本排版框架
{.passL: "-framework CoreGraphics -framework CoreText -framework CoreFoundation".}

# CoreFoundation / CoreGraphics / CoreText C 类型映射
type
  CGFloat* = cdouble
  CFIndex* = clong
  CFAllocatorRef = pointer
  CFTypeRef = pointer
  CFStringRef = pointer
  CFDictionaryRef = pointer
  CFAttributedStringRef = pointer
  CFMutableAttributedStringRef = pointer
  CGColorSpaceRef = pointer
  CGColorRef = pointer
  CGContextRef = pointer
  CTFontRef* = pointer
  CTLineRef = pointer

  CGPoint* {.bycopy.} = object
    x*: CGFloat
    y*: CGFloat

  CGSize* {.bycopy.} = object
    width*: CGFloat
    height*: CGFloat

  CGRect* {.bycopy.} = object
    origin*: CGPoint
    size*: CGSize

  CFRange* {.bycopy.} = object
    location*: CFIndex
    length*: CFIndex

  CGAffineTransform* {.bycopy.} = object
    a*, b*, c*, d*, tx*, ty*: CGFloat

const
  kCFStringEncodingUTF8 = 0x08000100'u32
  # macOS CoreGraphics: 32Little = 2 << 12 (0x2000), 32Big = 4 << 12 (0x4000)
  kCGBitmapByteOrder32Host =
    when system.cpuEndian == littleEndian: 2'u32 shl 12
    else: 4'u32 shl 12
  kCGImageAlphaPremultipliedFirst = 2'u32

# 导入 CoreFoundation / CoreGraphics / CoreText 底层函数
proc CGColorSpaceCreateDeviceRGB(): CGColorSpaceRef {.importc, cdecl.}
proc CGColorSpaceRelease(cs: CGColorSpaceRef) {.importc, cdecl.}
proc CGColorCreateGenericRGB(r, g, b, a: CGFloat): CGColorRef {.importc, cdecl.}
proc CGColorRelease(c: CGColorRef) {.importc, cdecl.}
proc CGBitmapContextCreate(
  data: pointer, width, height, bitsPerComponent, bytesPerRow: csize_t,
  space: CGColorSpaceRef, bitmapInfo: uint32
): CGContextRef {.importc, cdecl.}
proc CGContextRelease(c: CGContextRef) {.importc, cdecl.}
proc CGContextSaveGState(c: CGContextRef) {.importc, cdecl.}
proc CGContextRestoreGState(c: CGContextRef) {.importc, cdecl.}
proc CGContextTranslateCTM(c: CGContextRef, tx, ty: CGFloat) {.importc, cdecl.}
proc CGContextScaleCTM(c: CGContextRef, sx, sy: CGFloat) {.importc, cdecl.}
proc CGContextClipToRect(c: CGContextRef, rect: CGRect) {.importc, cdecl.}
proc CGContextSetRGBFillColor(c: CGContextRef, r, g, b, a: CGFloat) {.importc, cdecl.}
proc CGContextSetRGBStrokeColor(c: CGContextRef, r, g, b, a: CGFloat) {.importc, cdecl.}
proc CGContextSetLineWidth(c: CGContextRef, w: CGFloat) {.importc, cdecl.}
proc CGContextFillRect(c: CGContextRef, rect: CGRect) {.importc, cdecl.}
proc CGContextStrokeRect(c: CGContextRef, rect: CGRect) {.importc, cdecl.}
proc CGContextBeginPath(c: CGContextRef) {.importc, cdecl.}
proc CGContextMoveToPoint(c: CGContextRef, x, y: CGFloat) {.importc, cdecl.}
proc CGContextAddLineToPoint(c: CGContextRef, x, y: CGFloat) {.importc, cdecl.}
proc CGContextAddArc(c: CGContextRef, x, y, radius, startAngle, endAngle: CGFloat, clockwise: cint) {.importc, cdecl.}
proc CGContextClosePath(c: CGContextRef) {.importc, cdecl.}
proc CGContextFillPath(c: CGContextRef) {.importc, cdecl.}
proc CGContextStrokePath(c: CGContextRef) {.importc, cdecl.}
proc CGContextSetTextMatrix(c: CGContextRef, t: CGAffineTransform) {.importc, cdecl.}
proc CGContextSetTextPosition(c: CGContextRef, x, y: CGFloat) {.importc, cdecl.}

proc CFStringCreateWithCString(alloc: CFAllocatorRef, cStr: cstring, enc: uint32): CFStringRef {.importc, cdecl.}
proc CFStringGetLength(s: CFStringRef): CFIndex {.importc, cdecl.}
proc CFRelease(cf: CFTypeRef) {.importc, cdecl.}
proc CFDictionaryCreate(
  alloc: CFAllocatorRef, keys: ptr pointer, values: ptr pointer, numValues: CFIndex,
  keyCallbacks, valueCallbacks: pointer
): CFDictionaryRef {.importc, cdecl.}
proc CFAttributedStringCreate(alloc: CFAllocatorRef, str: CFStringRef, attrs: CFDictionaryRef): CFAttributedStringRef {.importc, cdecl.}
proc CFAttributedStringCreateMutable(alloc: CFAllocatorRef, maxLen: CFIndex): CFMutableAttributedStringRef {.importc, cdecl.}
proc CFAttributedStringReplaceString(astr: CFMutableAttributedStringRef, range: CFRange, str: CFStringRef) {.importc, cdecl.}
proc CFAttributedStringSetAttribute(astr: CFMutableAttributedStringRef, range: CFRange, attrName: CFStringRef, value: CFTypeRef) {.importc, cdecl.}

proc CTFontCreateWithName(name: CFStringRef, size: CGFloat, matrix: pointer): CTFontRef {.importc, cdecl.}
proc CTFontGetAscent(font: CTFontRef): CGFloat {.importc, cdecl.}
proc CTFontGetDescent(font: CTFontRef): CGFloat {.importc, cdecl.}
proc CTLineCreateWithAttributedString(astr: CFAttributedStringRef): CTLineRef {.importc, cdecl.}
proc CTLineDraw(line: CTLineRef, ctx: CGContextRef) {.importc, cdecl.}
proc CTLineGetTypographicBounds(line: CTLineRef, ascent, descent, leading: ptr CGFloat): CGFloat {.importc, cdecl.}
proc CTLineGetOffsetForStringIndex(line: CTLineRef, charIndex: CFIndex, secondaryOffset: ptr CGFloat): CGFloat {.importc, cdecl.}
proc CTLineGetStringIndexForPosition(line: CTLineRef, position: CGPoint): CFIndex {.importc, cdecl.}

var kCTFontAttributeName {.importc: "kCTFontAttributeName".}: pointer
var kCTForegroundColorAttributeName {.importc: "kCTForegroundColorAttributeName".}: pointer
var kCFTypeDictionaryKeyCallBacks {.importc: "kCFTypeDictionaryKeyCallBacks".}: byte
var kCFTypeDictionaryValueCallBacks {.importc: "kCFTypeDictionaryValueCallBacks".}: byte

# 通用颜色结构（0..255 RGBA）
type
  UiColor* = object
    r*, g*, b*, a*: uint8

  # 逻辑像素矩形区域
  UiRect* = object
    x*, y*, w*, h*: float

  # 可点击热区记录（用于统一处理按钮、列表项与编辑器命中判定）
  HitZone* = object
    id*: string
    rect*: UiRect
    cursor*: SystemCursor

  # 文本着色的局部跨度（基于当前行内 UTF-8 字节区间）
  LineColorRun* = object
    startByte*: int
    endByte*: int
    color*: UiColor

  # 字体句柄封装，附带基础度量
  UiFont* = object
    ctFont*: CTFontRef
    size*: float
    ascent*: float
    descent*: float

  # 离屏渲染画布状态
  Canvas* = ref object
    widthLogical*: int
    heightLogical*: int
    widthPx*: int
    heightPx*: int
    scale*: float
    pixels*: seq[uint32]
    colorSpace*: CGColorSpaceRef
    cgCtx*: CGContextRef
    texture*: TexturePtr
    hits*: seq[HitZone]
    # 常用界面与代码字体
    fontCode*: UiFont
    fontUi*: UiFont
    fontUiBold*: UiFont
    fontSmall*: UiFont
    fontMonoSmall*: UiFont

# 颜色构造方法
proc rgb*(r, g, b: uint8, a: uint8 = 255): UiColor =
  UiColor(r: r, g: g, b: b, a: a)

# 十六进制整数构造颜色（如 0x1E1F22）
proc hex*(v: uint32, a: uint8 = 255): UiColor =
  UiColor(
    r: uint8((v shr 16) and 0xFF),
    g: uint8((v shr 8) and 0xFF),
    b: uint8(v and 0xFF),
    a: a,
  )

# 判断点是否在矩形内
proc contains*(r: UiRect, px, py: float): bool =
  px >= r.x and px <= r.x + r.w and py >= r.y and py <= r.y + r.h

# 加载指定名称和字号的 macOS 系统字体
proc loadUiFont(name: string, size: float): UiFont =
  let cfName = CFStringCreateWithCString(nil, name.cstring, kCFStringEncodingUTF8)
  let ctFont = CTFontCreateWithName(cfName, CGFloat(size), nil)
  CFRelease(cfName)
  UiFont(
    ctFont: ctFont,
    size: size,
    ascent: float(CTFontGetAscent(ctFont)),
    descent: float(CTFontGetDescent(ctFont)),
  )

# 创建与 SDL2 Renderer 绑定的高分屏画布
proc newCanvas*(renderer: RendererPtr, logicalW, logicalH, pxW, pxH: int): Canvas =
  let scale = if logicalW > 0: float(pxW) / float(logicalW) else: 1.0
  let cs = CGColorSpaceCreateDeviceRGB()
  var pixels = newSeq[uint32](max(1, pxW * pxH))
  let ctx = CGBitmapContextCreate(
    addr pixels[0],
    csize_t(pxW),
    csize_t(pxH),
    8,
    csize_t(pxW * 4),
    cs,
    kCGBitmapByteOrder32Host or kCGImageAlphaPremultipliedFirst,
  )
  # 将坐标系翻转为左上角 (0, 0) 向下的逻辑像素坐标
  CGContextTranslateCTM(ctx, 0.0, CGFloat(pxH))
  CGContextScaleCTM(ctx, CGFloat(scale), CGFloat(-scale))
  CGContextSetTextMatrix(ctx, CGAffineTransform(a: 1.0, b: 0.0, c: 0.0, d: -1.0, tx: 0.0, ty: 0.0))

  let tex = createTexture(renderer, SDL_PIXELFORMAT_ARGB8888, SDL_TEXTUREACCESS_STREAMING, cint(pxW), cint(pxH))

  Canvas(
    widthLogical: logicalW,
    heightLogical: logicalH,
    widthPx: pxW,
    heightPx: pxH,
    scale: scale,
    pixels: pixels,
    colorSpace: cs,
    cgCtx: ctx,
    texture: tex,
    hits: @[],
    fontCode: loadUiFont("Menlo", 13.5),
    fontUi: loadUiFont("PingFangSC-Regular", 13.0),
    fontUiBold: loadUiFont("PingFangSC-Semibold", 13.0),
    fontSmall: loadUiFont("PingFangSC-Regular", 11.5),
    fontMonoSmall: loadUiFont("Menlo", 11.5),
  )

# 窗口尺寸或 DPI 变化时重建底层像素缓冲与纹理
proc resize*(canvas: Canvas, renderer: RendererPtr, logicalW, logicalH, pxW, pxH: int) =
  if canvas.widthPx == pxW and canvas.heightPx == pxH and canvas.widthLogical == logicalW and canvas.heightLogical == logicalH:
    return
  if canvas.cgCtx != nil:
    CGContextRelease(canvas.cgCtx)
  if canvas.texture != nil:
    destroyTexture(canvas.texture)

  let scale = if logicalW > 0: float(pxW) / float(logicalW) else: 1.0
  canvas.widthLogical = logicalW
  canvas.heightLogical = logicalH
  canvas.widthPx = max(1, pxW)
  canvas.heightPx = max(1, pxH)
  canvas.scale = scale
  canvas.pixels = newSeq[uint32](canvas.widthPx * canvas.heightPx)
  canvas.cgCtx = CGBitmapContextCreate(
    addr canvas.pixels[0],
    csize_t(canvas.widthPx),
    csize_t(canvas.heightPx),
    8,
    csize_t(canvas.widthPx * 4),
    canvas.colorSpace,
    kCGBitmapByteOrder32Host or kCGImageAlphaPremultipliedFirst,
  )
  CGContextTranslateCTM(canvas.cgCtx, 0.0, CGFloat(canvas.heightPx))
  CGContextScaleCTM(canvas.cgCtx, CGFloat(scale), CGFloat(-scale))
  CGContextSetTextMatrix(canvas.cgCtx, CGAffineTransform(a: 1.0, b: 0.0, c: 0.0, d: -1.0, tx: 0.0, ty: 0.0))
  canvas.texture = createTexture(renderer, SDL_PIXELFORMAT_ARGB8888, SDL_TEXTUREACCESS_STREAMING, cint(canvas.widthPx), cint(canvas.heightPx))

# 释放画布占用的图形上下文与纹理资源
proc destroy*(canvas: Canvas) =
  if canvas.fontCode.ctFont != nil: CFRelease(canvas.fontCode.ctFont)
  if canvas.fontUi.ctFont != nil: CFRelease(canvas.fontUi.ctFont)
  if canvas.fontUiBold.ctFont != nil: CFRelease(canvas.fontUiBold.ctFont)
  if canvas.fontSmall.ctFont != nil: CFRelease(canvas.fontSmall.ctFont)
  if canvas.fontMonoSmall.ctFont != nil: CFRelease(canvas.fontMonoSmall.ctFont)
  if canvas.cgCtx != nil: CGContextRelease(canvas.cgCtx)
  if canvas.colorSpace != nil: CGColorSpaceRelease(canvas.colorSpace)
  if canvas.texture != nil: destroyTexture(canvas.texture)

# 开始新一帧绘制，清空上一帧点击热区
proc beginFrame*(canvas: Canvas, bgColor: UiColor) =
  canvas.hits.setLen(0)
  CGContextSetRGBFillColor(
    canvas.cgCtx,
    CGFloat(bgColor.r) / 255.0,
    CGFloat(bgColor.g) / 255.0,
    CGFloat(bgColor.b) / 255.0,
    CGFloat(bgColor.a) / 255.0,
  )
  CGContextFillRect(
    canvas.cgCtx,
    CGRect(origin: CGPoint(x: 0, y: 0), size: CGSize(width: float(canvas.widthLogical), height: float(canvas.heightLogical))),
  )

# 将内存像素上传到 SDL 纹理并呈现到屏幕
proc endFrame*(canvas: Canvas, renderer: RendererPtr) =
  discard updateTexture(canvas.texture, nil, addr canvas.pixels[0], cint(canvas.widthPx * 4))
  discard renderer.clear()
  discard renderer.copy(canvas.texture, nil, nil)
  renderer.present()

# 注册当前帧可点击区域
proc registerHit*(canvas: Canvas, id: string, rect: UiRect, cursor = SDL_SYSTEM_CURSOR_HAND) =
  canvas.hits.add(HitZone(id: id, rect: rect, cursor: cursor))

# 根据鼠标位置逆序命中（后绘制的上层浮层优先）
proc hitTest*(canvas: Canvas, x, y: float): Option[HitZone] =
  for i in countdown(canvas.hits.len - 1, 0):
    if canvas.hits[i].rect.contains(x, y):
      return some(canvas.hits[i])
  none(HitZone)

# 压入矩形裁剪区
proc pushClip*(canvas: Canvas, rect: UiRect) =
  CGContextSaveGState(canvas.cgCtx)
  CGContextClipToRect(
    canvas.cgCtx,
    CGRect(origin: CGPoint(x: rect.x, y: rect.y), size: CGSize(width: rect.w, height: rect.h)),
  )

# 恢复裁剪状态
proc popClip*(canvas: Canvas) =
  CGContextRestoreGState(canvas.cgCtx)

proc setFill(ctx: CGContextRef, c: UiColor) =
  CGContextSetRGBFillColor(ctx, CGFloat(c.r) / 255.0, CGFloat(c.g) / 255.0, CGFloat(c.b) / 255.0, CGFloat(c.a) / 255.0)

proc setStroke(ctx: CGContextRef, c: UiColor) =
  CGContextSetRGBStrokeColor(ctx, CGFloat(c.r) / 255.0, CGFloat(c.g) / 255.0, CGFloat(c.b) / 255.0, CGFloat(c.a) / 255.0)

# 绘制实心矩形
proc fillRect*(canvas: Canvas, r: UiRect, c: UiColor) =
  if r.w <= 0 or r.h <= 0: return
  setFill(canvas.cgCtx, c)
  CGContextFillRect(canvas.cgCtx, CGRect(origin: CGPoint(x: r.x, y: r.y), size: CGSize(width: r.w, height: r.h)))

# 绘制矩形边框
proc strokeRect*(canvas: Canvas, r: UiRect, c: UiColor, lineWidth = 1.0) =
  if r.w <= 0 or r.h <= 0: return
  setStroke(canvas.cgCtx, c)
  CGContextSetLineWidth(canvas.cgCtx, CGFloat(lineWidth))
  CGContextStrokeRect(canvas.cgCtx, CGRect(origin: CGPoint(x: r.x + 0.5, y: r.y + 0.5), size: CGSize(width: max(0.0, r.w - 1.0), height: max(0.0, r.h - 1.0))))

# 构建圆角矩形路径
proc addRoundedPath(ctx: CGContextRef, r: UiRect, radius: float) =
  let rad = min(radius, min(r.w * 0.5, r.h * 0.5))
  let x0 = r.x
  let y0 = r.y
  let x1 = r.x + r.w
  let y1 = r.y + r.h
  const pi = 3.141592653589793
  CGContextBeginPath(ctx)
  CGContextMoveToPoint(ctx, x0 + rad, y0)
  CGContextAddLineToPoint(ctx, x1 - rad, y0)
  CGContextAddArc(ctx, x1 - rad, y0 + rad, rad, -pi / 2.0, 0.0, 0)
  CGContextAddLineToPoint(ctx, x1, y1 - rad)
  CGContextAddArc(ctx, x1 - rad, y1 - rad, rad, 0.0, pi / 2.0, 0)
  CGContextAddLineToPoint(ctx, x0 + rad, y1)
  CGContextAddArc(ctx, x0 + rad, y1 - rad, rad, pi / 2.0, pi, 0)
  CGContextAddLineToPoint(ctx, x0, y0 + rad)
  CGContextAddArc(ctx, x0 + rad, y0 + rad, rad, pi, pi * 1.5, 0)
  CGContextClosePath(ctx)

# 绘制实心圆角矩形
proc fillRoundedRect*(canvas: Canvas, r: UiRect, radius: float, c: UiColor) =
  if r.w <= 0 or r.h <= 0: return
  setFill(canvas.cgCtx, c)
  addRoundedPath(canvas.cgCtx, r, radius)
  CGContextFillPath(canvas.cgCtx)

# 绘制圆角矩形描边
proc strokeRoundedRect*(canvas: Canvas, r: UiRect, radius: float, c: UiColor, lineWidth = 1.0) =
  if r.w <= 0 or r.h <= 0: return
  setStroke(canvas.cgCtx, c)
  CGContextSetLineWidth(canvas.cgCtx, CGFloat(lineWidth))
  addRoundedPath(canvas.cgCtx, UiRect(x: r.x + 0.5, y: r.y + 0.5, w: max(0.0, r.w - 1.0), h: max(0.0, r.h - 1.0)), radius)
  CGContextStrokePath(canvas.cgCtx)

# 将行内 UTF-8 字节索引映射为 CoreText 使用的 UTF-16 码元索引
proc utf8ByteToUtf16*(s: string, byteIdx: int): int =
  let clamped = max(0, min(byteIdx, s.len))
  var i = 0
  var utf16Count = 0
  while i < clamped:
    var r: Rune
    fastRuneAt(s, i, r, doInc = true)
    if int(r) > 0xFFFF:
      utf16Count += 2
    else:
      utf16Count += 1
  utf16Count

# 将 CoreText 返回的 UTF-16 码元索引映射回安全 UTF-8 字节索引
proc utf16ToUtf8Byte*(s: string, utf16Idx: int): int =
  if utf16Idx <= 0:
    return 0
  var i = 0
  var utf16Count = 0
  while i < s.len:
    if utf16Count >= utf16Idx:
      return i
    var r: Rune
    let prevI = i
    fastRuneAt(s, i, r, doInc = true)
    let step16 = if int(r) > 0xFFFF: 2 else: 1
    if utf16Count + step16 > utf16Idx:
      return prevI
    utf16Count += step16
  s.len

# 构造单色属性串并生成 CTLine
proc createSimpleCTLine(text: string, font: UiFont, c: UiColor): CTLineRef =
  let cfStr = CFStringCreateWithCString(nil, text.cstring, kCFStringEncodingUTF8)
  let cgColor = CGColorCreateGenericRGB(
    CGFloat(c.r) / 255.0,
    CGFloat(c.g) / 255.0,
    CGFloat(c.b) / 255.0,
    CGFloat(c.a) / 255.0,
  )
  var keys = [kCTFontAttributeName, kCTForegroundColorAttributeName]
  var vals = [cast[pointer](font.ctFont), cast[pointer](cgColor)]
  let attrs = CFDictionaryCreate(
    nil, addr keys[0], addr vals[0], 2,
    addr kCFTypeDictionaryKeyCallBacks, addr kCFTypeDictionaryValueCallBacks,
  )
  let astr = CFAttributedStringCreate(nil, cfStr, attrs)
  result = CTLineCreateWithAttributedString(astr)
  CFRelease(astr)
  CFRelease(attrs)
  CGColorRelease(cgColor)
  CFRelease(cfStr)

# 绘制单行单色文本（topY 为文本行框顶部坐标，内部自动换算基线）
proc drawText*(canvas: Canvas, text: string, x, topY, boxHeight: float, font: UiFont, c: UiColor) =
  if text.len == 0:
    return
  let line = createSimpleCTLine(text, font, c)
  let baselineY = topY + (boxHeight + font.ascent - font.descent) * 0.5
  CGContextSetTextPosition(canvas.cgCtx, CGFloat(x), CGFloat(baselineY))
  CTLineDraw(line, canvas.cgCtx)
  CFRelease(line)

# 绘制单行多段语法高亮文本（整行共享单个 CTLine，保证字符间距与中文回退严格对齐）
proc drawStyledLine*(
  canvas: Canvas,
  text: string,
  runs: openArray[LineColorRun],
  x, topY, lineHeight: float,
  font: UiFont,
  defaultColor: UiColor,
) =
  if text.len == 0:
    return
  let cfStr = CFStringCreateWithCString(nil, text.cstring, kCFStringEncodingUTF8)
  let total16 = CFStringGetLength(cfStr)
  let mAttr = CFAttributedStringCreateMutable(nil, total16)
  CFAttributedStringReplaceString(mAttr, CFRange(location: 0, length: 0), cfStr)

  # 先为整行设置基础字体与默认前景色
  let fullRange = CFRange(location: 0, length: total16)
  CFAttributedStringSetAttribute(mAttr, fullRange, cast[CFStringRef](kCTFontAttributeName), font.ctFont)
  let defCg = CGColorCreateGenericRGB(
    CGFloat(defaultColor.r) / 255.0,
    CGFloat(defaultColor.g) / 255.0,
    CGFloat(defaultColor.b) / 255.0,
    CGFloat(defaultColor.a) / 255.0,
  )
  CFAttributedStringSetAttribute(mAttr, fullRange, cast[CFStringRef](kCTForegroundColorAttributeName), defCg)
  CGColorRelease(defCg)

  # 依次为语法高亮跨度叠加局部颜色属性
  for run in runs:
    if run.endByte <= run.startByte:
      continue
    let u16Start = utf8ByteToUtf16(text, run.startByte)
    let u16End = utf8ByteToUtf16(text, run.endByte)
    if u16End > u16Start and u16End <= int(total16):
      let cgCol = CGColorCreateGenericRGB(
        CGFloat(run.color.r) / 255.0,
        CGFloat(run.color.g) / 255.0,
        CGFloat(run.color.b) / 255.0,
        CGFloat(run.color.a) / 255.0,
      )
      CFAttributedStringSetAttribute(
        mAttr,
        CFRange(location: CFIndex(u16Start), length: CFIndex(u16End - u16Start)),
        cast[CFStringRef](kCTForegroundColorAttributeName),
        cgCol,
      )
      CGColorRelease(cgCol)

  let line = CTLineCreateWithAttributedString(mAttr)
  let baselineY = topY + (lineHeight + font.ascent - font.descent) * 0.5
  CGContextSetTextPosition(canvas.cgCtx, CGFloat(x), CGFloat(baselineY))
  CTLineDraw(line, canvas.cgCtx)
  CFRelease(line)
  CFRelease(mAttr)
  CFRelease(cfStr)

# 测量单行文本总渲染宽度
proc measureTextWidth*(text: string, font: UiFont): float =
  if text.len == 0:
    return 0.0
  let line = createSimpleCTLine(text, font, rgb(255, 255, 255))
  var asc, desc, lead: CGFloat
  result = float(CTLineGetTypographicBounds(line, addr asc, addr desc, addr lead))
  CFRelease(line)

# 计算行内指定 UTF-8 字节列位置对应的水平像素偏移量
proc byteColToX*(lineText: string, byteCol: int, font: UiFont): float =
  if byteCol <= 0 or lineText.len == 0:
    return 0.0
  let u16Idx = utf8ByteToUtf16(lineText, byteCol)
  let line = createSimpleCTLine(lineText, font, rgb(255, 255, 255))
  result = float(CTLineGetOffsetForStringIndex(line, CFIndex(u16Idx), nil))
  CFRelease(line)

# 将行内水平像素偏移量命中转换为最接近的 UTF-8 字节列偏移量
proc xToByteCol*(lineText: string, relX: float, font: UiFont): int =
  if relX <= 0.0 or lineText.len == 0:
    return 0
  let line = createSimpleCTLine(lineText, font, rgb(255, 255, 255))
  let u16Idx = int(CTLineGetStringIndexForPosition(line, CGPoint(x: CGFloat(relX), y: 0.0)))
  CFRelease(line)
  utf16ToUtf8Byte(lineText, u16Idx)
