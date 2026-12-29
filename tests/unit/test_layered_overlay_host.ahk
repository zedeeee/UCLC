#Requires AutoHotkey v2.0
#SingleInstance Force
#Warn All, StdOut

#Include ..\..\src\shell\overlay\LayeredOverlayHost.ahk

OnError(_TestOnError)

_TestOnError(err, mode) {
    _out("[ERROR] " . err.Message . " @ " . err.File . ":" . err.Line . " (mode=" . mode . ")")
    ExitApp(1)
    return 1
}

; Headless unit tests for Phase 3 Wave 1 unified GDI+ layered overlay base.
; Zero MsgBox, zero focus steal, exit code 0 = all pass, 1 = one or more failures.

g_passed := 0
g_failed := 0

_out(text) {
    FileAppend(text . "`n", "*", "UTF-8")
}

_check(cond, label, detail := "") {
    global g_passed, g_failed
    if (cond) {
        g_passed += 1
        _out("[PASS] " . label)
    } else {
        g_failed += 1
        _out("[FAIL] " . label . (detail != "" ? " | " . detail : ""))
    }
}

_CountGuiResources(flag) {
    hproc := DllCall("GetCurrentProcess", "Ptr")
    return DllCall("GetGuiResources", "Ptr", hproc, "UInt", flag, "UInt")
}

_InvokeSafe(target, method_name, args*) {
    try {
        fn := ObjBindMethod(target, method_name)
        v := fn.Call(args*)
        if IsSet(v)
            return v
    } catch as e {
        return ""
    }
    return ""
}

class _MouseRecorder {
    __New() {
        this.calls := []
    }

    Call(x, y, wParam := 0) {
        this.calls.Push({ x: x, y: y, wParam: wParam })
    }
}

class _TestSceneDrawer {
    __New(cache, font) {
        this.cache := cache
        this.font := font
    }

    Call(canvas, w, h) {
        canvas.FillRectGradient(0, 0, w, h, 0xFF2B3140, 0xFF151922, 1, this.cache)
        canvas.FillRoundRect(6, 6, w - 12, h - 12, 8, 0xCC3A4254, this.cache)
        canvas.StrokeRoundRect(6, 6, w - 12, h - 12, 8, 0xFF7D86A0, 1.0)
        canvas.FillEllipse(12, 12, 10, 10, 0xFFFF7300, this.cache)
        canvas.DrawEllipse(12, 12, 10, 10, 0xFFFFFFFF, 1.0)
        canvas.DrawLine(28, 16, w - 12, 16, 0x80FFFFFF, 1.0)
        canvas.DrawArc(10, 10, 14, 14, 0, 180, 0xFF00FFAA, 1.5)
        canvas.DrawText("Overlay", this.font, 28, 10, w - 36, 20, 0xFFFFFFFF, this.cache.fmt_near, this.cache)
        m := canvas.MeasureText("Overlay", this.font, 200, 40, this.cache.fmt_near)
        if (m.w > 0)
            canvas.FillRect(10, h - 10, Min(m.w, w - 20), 2, 0xFF00FFAA, this.cache)
    }
}

TestRuntime() {
    _check(GdipRuntime.RefCount() == 0, "GdipRuntime: 初始 RefCount == 0")
    _check(!GdipRuntime.IsActive(), "GdipRuntime: 初始未激活")
    _check(GdipRuntime.Acquire() == true, "GdipRuntime: Acquire 成功")
    _check(GdipRuntime.RefCount() == 1, "GdipRuntime: Acquire 后 RefCount == 1")
    _check(GdipRuntime.IsActive(), "GdipRuntime: Acquire 后激活")
    _check(_GdipRuntime.Acquire() == true, "_GdipRuntime: 兼容别名 Acquire 成功")
    _check(GdipRuntime.RefCount() == 2, "_GdipRuntime: 别名共享 RefCount == 2")
    _check(_GdipRuntime.RefCount() == 2, "_GdipRuntime: 别名 RefCount 一致")
    _check(_GdipRuntime.IsActive(), "_GdipRuntime: 别名 IsActive")
    _check(GdipRuntime.Release() == true, "GdipRuntime: Release 第一次")
    _check(GdipRuntime.RefCount() == 1, "GdipRuntime: Release 后 RefCount == 1")
    _check(_GdipRuntime.Release() == true, "_GdipRuntime: 别名 Release 第二次")
    _check(GdipRuntime.RefCount() == 0, "GdipRuntime: 全部释放后 RefCount == 0")
    _check(!GdipRuntime.IsActive(), "GdipRuntime: 释放后未激活")
    _check(GdipRuntime.Release() == false, "GdipRuntime: 额外 Release 安全返回 false")
    _check(_GdipRuntime.Release() == false, "_GdipRuntime: 额外别名 Release 安全返回 false")
    _check(GdipRuntime.RefCount() == 0, "GdipRuntime: 额外 Release 后 RefCount 仍为 0")
}

TestDib() {
    surf := DibSurface()
    _check(surf.Ensure(120, 40) == true, "DibSurface: Ensure 120x40")
    _check(surf.w == 120 && surf.h == 40, "DibSurface: 尺寸记录 120x40")
    _check(surf.hdc != 0 && surf.hbm != 0 && surf.p_bits != 0, "DibSurface: 句柄与像素指针有效")
    hdc0 := surf.hdc
    hbm0 := surf.hbm
    bits0 := surf.p_bits
    _check(surf.Ensure(120, 40) == true, "DibSurface: 同尺寸 Ensure 复用")
    _check(surf.hdc == hdc0 && surf.hbm == hbm0 && surf.p_bits == bits0, "DibSurface: 同尺寸零重分配（hdc/hbm/p_bits 不变）")
    _check(surf.Ensure(160, 50) == true, "DibSurface: 变尺寸 Ensure")
    _check(surf.w == 160 && surf.h == 50, "DibSurface: 重分配后新尺寸 160x50")
    _check(surf.hdc != 0 && surf.hbm != 0 && surf.p_bits != 0, "DibSurface: 重分配后句柄有效")
    surf.Release()
    _check(surf.hdc == 0 && surf.hbm == 0 && surf.hbm_old == 0 && surf.p_bits == 0 && surf.w == 0 && surf.h == 0, "DibSurface: Release 清零全部字段")
    threw := false
    try surf.Ensure(0, 10)
    catch as e
        threw := true
    _check(threw, "DibSurface: 非法尺寸抛错")
}

TestCache() {
    rc0 := GdipRuntime.RefCount()
    cache := GdipResourceCache()
    _check(GdipRuntime.RefCount() == rc0 + 1, "GdipResourceCache: 持有运行时引用")
    _check(cache.fmt_near != 0 && cache.fmt_center != 0 && cache.fmt_far != 0, "GdipResourceCache: InitFormats 创建 near/center/far")
    extra_fmt := cache.CreateStringFormat(2, 1, 3, 0x1000)
    _check(extra_fmt != 0, "GdipResourceCache: CreateStringFormat 额外格式")
    b1 := cache.GetSolidBrush(0xFF112233)
    b2 := cache.GetSolidBrush(0xFF112233)
    b3 := cache.GetSolidBrush(0xFF445566)
    _check(b1 != 0 && b1 == b2, "GdipResourceCache: SolidBrush 缓存命中同指针")
    _check(b3 != 0 && b3 != b1, "GdipResourceCache: 不同颜色不同画刷")
    g1 := cache.GetGradientBrush(0, 0, 100, 40, 0xFF000000, 0xFFFFFFFF, 1)
    g2 := cache.GetGradientBrush(0, 0, 100, 40, 0xFF000000, 0xFFFFFFFF, 1)
    g3 := cache.GetGradientBrush(0, 0, 100, 40, 0xFF000000, 0xFF00FF00, 1)
    _check(g1 != 0 && g1 == g2, "GdipResourceCache: GradientBrush 缓存命中同指针")
    _check(g3 != 0 && g3 != g1, "GdipResourceCache: 不同渐变参数不同指针")
    fam := cache.CreateFamily(["Segoe UI", "Microsoft YaHei UI", "Arial"])
    _check(fam != 0, "GdipResourceCache: CreateFamily")
    font := cache.CreateFont(fam, 14, 0)
    font_bold := cache.CreateFont(fam, 14, 1)
    _check(font != 0 && font_bold != 0 && font != font_bold, "GdipResourceCache: CreateFont regular/bold")
    _check(cache._font_res.Length >= 3, "GdipResourceCache: 字体资源已追踪")
    _check(cache._grad_cache.Count == 2, "GdipResourceCache: 渐变画刷缓存计数 == 2")
    cache.ReleaseGradients()
    _check(cache._grad_cache.Count == 0, "GdipResourceCache: ReleaseGradients 清空渐变缓存")
    _check(cache._font_res.Length >= 3, "GdipResourceCache: ReleaseGradients 保留字体资源")
    _check(cache._solid_cache.Count > 0, "GdipResourceCache: ReleaseGradients 保留实底画刷缓存")
    _check(GdipResourceCache.MAX_GRADIENT_CACHE == 256, "GdipResourceCache: MAX_GRADIENT_CACHE == 256")
    Loop GdipResourceCache.MAX_GRADIENT_CACHE {
        gb := cache.GetGradientBrush(0, 0, 10 + A_Index, 20, 0xFF000000, 0xFFFFFFFF, 1)
    }
    _check(cache._grad_cache.Count == GdipResourceCache.MAX_GRADIENT_CACHE, "GdipResourceCache: 达到上限 256")
    gb_over := cache.GetGradientBrush(0, 0, 1000, 20, 0xFF000000, 0xFFFFFFFF, 1)
    _check(gb_over != 0 && cache._grad_cache.Count == 1, "GdipResourceCache: 超过上限自动淘汰并插入新渐变画刷")
    cache.ReleaseFonts()
    _check(cache._font_res.Length == 0, "GdipResourceCache: ReleaseFonts 清空字体追踪")
    _check(cache._grad_cache.Count == 0, "GdipResourceCache: ReleaseFonts 清空渐变缓存")
    _check(cache._solid_cache.Count > 0, "GdipResourceCache: ReleaseFonts 保留实底画刷缓存")
    _check(cache.fmt_near != 0, "GdipResourceCache: ReleaseFonts 保留格式")
    cache.DisposeAll()
    _check(GdipRuntime.RefCount() == rc0, "GdipResourceCache: DisposeAll 释放运行时引用")
    _check(cache.fmt_near == 0 && cache._solid_cache.Count == 0 && cache._formats.Length == 0, "GdipResourceCache: DisposeAll 清理全部资源")
    cache.DisposeAll()
    _check(GdipRuntime.RefCount() == rc0, "GdipResourceCache: DisposeAll 幂等")
}

TestLwa() {
    rc0 := GdipRuntime.RefCount()
    fg0 := DllCall("GetForegroundWindow", "Ptr")
    win := LayeredOverlayWindow({ present_mode: "lwa", alpha: 255, dwm_mode: "round", dwm_border_color: 0x0044403E })
    _check(win.Hwnd() != 0, "LWA: 宿主 HWND 创建")
    _check(IsObject(win.Gui()), "LWA: Gui() 返回宿主对象")
    _check(win.Gui() is _LayeredGuiHost, "LWA: 宿主为 _LayeredGuiHost 子类")
    _check(GdipRuntime.RefCount() == rc0 + 1, "LWA: 持有 GdipRuntime 引用")
    ex := DllCall("GetWindowLongPtrW", "Ptr", win.Hwnd(), "Int", -20, "Ptr")
    _check((ex & 0x80000) != 0, "LWA: WS_EX_LAYERED 已设置")
    _check((ex & 0x08000000) != 0, "LWA: WS_EX_NOACTIVATE 已设置")
    _check((ex & 0x20) != 0, "LWA: 默认 click_through 设置 WS_EX_TRANSPARENT")
    dwm := win.GetDwmResults()
    _check(IsObject(dwm) && dwm.HasProp("corner") && dwm.HasProp("border"), "LWA: DWM 结果可读取")
    cache := GdipResourceCache()
    fam := cache.CreateFamily(["Segoe UI", "Arial"])
    font := cache.CreateFont(fam, 14, 0)
    drawer := _TestSceneDrawer(cache, font)
    _check(win.RenderAndPresent(220, 80, 60, 60, drawer, 5, 0xFF1E2433) == true, "LWA: 首次渲染呈现")
    _check(win.GetRenderCount() == 1, "LWA: 首次渲染 render_count == 1")
    _check(win.IsVisible(), "LWA: 渲染后可见")
    rect := win.GetRect()
    _check(rect.x == 60 && rect.y == 60 && rect.w == 220 && rect.h == 80, "LWA: GetRect 记录位置尺寸")
    _check(win.SetAlpha(180) == true, "LWA: SetAlpha(180)")
    _check(win.GetAlpha() == 180, "LWA: GetAlpha == 180")
    _check(win.GetRenderCount() == 1, "LWA: SetAlpha O(1) 不增加 render_count")
    _check(win.RenderAndPresent(240, 90, 70, 70, drawer, 5, 0xFF1E2433) == true, "LWA: 二次渲染（尺寸变化）")
    _check(win.GetRenderCount() == 2, "LWA: 二次渲染 render_count == 2")
    fg1 := DllCall("GetForegroundWindow", "Ptr")
    _check(fg1 == fg0, "LWA: 渲染全程零焦点抢占")
    win.MoveNoActivate(90, 100)
    rect2 := win.GetRect()
    _check(rect2.x == 90 && rect2.y == 100, "LWA: MoveNoActivate 更新位置")
    _check(win.Hide() == true && !win.IsVisible(), "LWA: Hide 隐藏")
    _check(win.Destroy() == true, "LWA: Destroy 首次成功")
    _check(win.Destroy() == false, "LWA: Destroy 幂等")
    _check(win.Hwnd() == 0, "LWA: Destroy 后 HWND 清零")
    _check(GdipRuntime.RefCount() == rc0 + 1, "LWA: Destroy 后仅缓存持有引用")
    cache.DisposeAll()
    _check(GdipRuntime.RefCount() == rc0, "LWA: 缓存释放后运行时引用归位")
}

TestUlw() {
    rc0 := GdipRuntime.RefCount()
    fg0 := DllCall("GetForegroundWindow", "Ptr")
    recA := _MouseRecorder()
    recB := _MouseRecorder()
    winA := LayeredOverlayWindow({ present_mode: "ulw", alpha: 255, click_through: false, on_mouse_down: recA })
    winB := LayeredOverlayWindow({ present_mode: "ulw", alpha: 255, click_through: false, on_mouse_down: recB })
    _check(winA.Hwnd() != 0 && winB.Hwnd() != 0 && winA.Hwnd() != winB.Hwnd(), "ULW: 双实例独立 HWND")
    _check(GdipRuntime.RefCount() == rc0 + 2, "ULW: 双实例各持有一个运行时引用")
    exA := DllCall("GetWindowLongPtrW", "Ptr", winA.Hwnd(), "Int", -20, "Ptr")
    _check((exA & 0x80000) != 0 && (exA & 0x08000000) != 0, "ULW: WS_EX_LAYERED/NOACTIVATE 已设置")
    _check((exA & 0x20) == 0, "ULW: click_through=false 未设置 WS_EX_TRANSPARENT")

    cache := GdipResourceCache()
    fam := cache.CreateFamily(["Segoe UI", "Arial"])
    font := cache.CreateFont(fam, 14, 0)
    drawer := _TestSceneDrawer(cache, font)

    _check(winA.RenderAndPresent(200, 70, 80, 120, drawer, 5, "") == true, "ULW: winA 渲染（透明清屏默认）")
    _check(winB.RenderAndPresent(180, 60, 320, 120, drawer, 5, "") == true, "ULW: winB 渲染（透明清屏默认）")
    _check(winA.IsVisible() && winB.IsVisible(), "ULW: 双实例均可见")
    _check(winA.GetRenderCount() == 1 && winB.GetRenderCount() == 1, "ULW: 双实例 render_count == 1")
    _check(winA.GetRect().x == 80 && winB.GetRect().x == 320, "ULW: 双实例独立定位")
    _check(winA.SetAlpha(180) == true, "ULW: SetAlpha(180) 实时更新")
    _check(winA.GetAlpha() == 180, "ULW: GetAlpha == 180")
    _check(winA.GetRenderCount() == 1, "ULW: SetAlpha 不增加 render_count")

    _check(winA._OnMouseActivate(0, 0, 0x0021, winA.Hwnd()) == 3, "ULW: WM_MOUSEACTIVATE 返回 MA_NOACTIVATE(3)")
    _check(DllCall("SendMessageW", "Ptr", winB.Hwnd(), "UInt", 0x0021, "Ptr", 0, "Ptr", 0, "Ptr") == 3, "ULW: 多实例 OnMessage 透传至 winB 返回 MA_NOACTIVATE(3)")
    mismatch_act := _InvokeSafe(winA, "_OnMouseActivate", 0, 0, 0x0021, winB.Hwnd())
    _check(mismatch_act == "" || mismatch_act == false, "ULW: WM_MOUSEACTIVATE 非本窗 HWND 不吞消息")
    lp := (15 << 16) | 25
    mismatch_down := _InvokeSafe(winA, "_OnLButtonDown", 0, lp, 0x0201, winB.Hwnd())
    _check(mismatch_down == "" || mismatch_down == false, "ULW: WM_LBUTTONDOWN 非本窗 HWND 不吞消息")
    _check(recA.calls.Length == 0 && recB.calls.Length == 0, "ULW: 非本窗 HWND 不触发回调")
    down_ret := winA._OnLButtonDown(0x0004, lp, 0x0201, winA.Hwnd())
    _check(down_ret == 1, "ULW: 本窗 WM_LBUTTONDOWN 命中返回 1")
    _check(recA.calls.Length == 1 && recA.calls[1].x == 25 && recA.calls[1].y == 15, "ULW: 回调收到客户端坐标 (25,15)")
    _check(recA.calls[1].wParam == 0x0004, "ULW: 回调收到 wParam = 0x0004 (MK_SHIFT)")
    _check(recB.calls.Length == 0, "ULW: 兄弟实例回调未被误触发")
    msg_down_b := DllCall("SendMessageW", "Ptr", winB.Hwnd(), "UInt", 0x0201, "Ptr", 0x0004, "Ptr", lp, "Ptr")
    _check(msg_down_b == 1 && recB.calls.Length == 1 && recB.calls[1].wParam == 0x0004, "ULW: 多实例 OnMessage WM_LBUTTONDOWN 透传至 winB 并携带 MK_SHIFT")
    fg1 := DllCall("GetForegroundWindow", "Ptr")
    _check(fg1 == fg0, "ULW: 渲染与消息处理零焦点抢占")

    _check(winA.Destroy() == true, "ULW: 销毁 winA")
    _check(winB.Hwnd() != 0 && winB.IsVisible(), "ULW: 销毁 winA 后 winB 仍存活可见")
    _check(winB._OnMouseActivate(0, 0, 0x0021, winB.Hwnd()) == 3, "ULW: winA 销毁后 winB 的 WM_MOUSEACTIVATE 仍生效")
    _check(winB._OnLButtonDown(0, lp, 0x0201, winB.Hwnd()) == 1 && recB.calls.Length == 2 && recB.calls[2].wParam == 0, "ULW: winA 销毁后 winB 鼠标回调仍生效")
    _check(winB.RenderAndPresent(190, 64, 330, 130, drawer, 5, "") == true, "ULW: winA 销毁后 winB 仍可渲染")
    _check(winB.GetRenderCount() == 2 && winB.IsVisible(), "ULW: winB 二次渲染成功")
    winB.Destroy()
    _check(GdipRuntime.RefCount() == rc0 + 1, "ULW: 双窗口销毁后仅缓存持有引用")
    cache.DisposeAll()
    _check(GdipRuntime.RefCount() == rc0, "ULW: 运行时引用归位")
}

TestHandleLeak() {
    cache := GdipResourceCache()
    fam := cache.CreateFamily(["Segoe UI", "Arial"])
    font := cache.CreateFont(fam, 14, 0)
    drawer := _TestSceneDrawer(cache, font)
    w_lwa := LayeredOverlayWindow({ present_mode: "lwa", alpha: 200 })
    w_ulw := LayeredOverlayWindow({ present_mode: "ulw", alpha: 255 })

    ; 预热一帧，使 DIB/字体/窗口/GDI+ 一次性分配稳定后再取基线
    w_lwa.RenderAndPresent(180, 64, 40, 40, drawer, 5, 0xFF1E2433)
    w_ulw.RenderAndPresent(180, 64, 260, 40, drawer, 5, "")
    gdi_before := _CountGuiResources(0)
    user_before := _CountGuiResources(1)

    Loop 100 {
        idx := A_Index
        ww := 160 + Mod(idx, 3) * 8
        hh := 56 + Mod(idx, 2) * 6
        x := 40 + Mod(idx, 5)
        y := 40 + Mod(idx, 4)
        w_lwa.RenderAndPresent(ww, hh, x, y, drawer, 5, 0xFF1E2433)
        w_ulw.RenderAndPresent(ww, hh, x + 240, y, drawer, 5, "")
        w_lwa.SetAlpha(110 + Mod(idx, 100))
        w_lwa.MoveNoActivate(x, y + 80)
        w_ulw.MoveNoActivate(x + 240, y + 80)
    }

    w_lwa.Destroy()
    w_ulw.Destroy()
    cache.DisposeAll()

    gdi_after := _CountGuiResources(0)
    user_after := _CountGuiResources(1)
    delta_gdi := gdi_after - gdi_before
    delta_user := user_after - user_before
    _check(delta_gdi <= 2, "HandleLeak: 100 帧后 GDI 句柄增量 <= 2", "delta=" . delta_gdi . " before=" . gdi_before . " after=" . gdi_after)
    _check(delta_user <= 2, "HandleLeak: 100 帧后 USER 句柄增量 <= 2", "delta=" . delta_user . " before=" . user_before . " after=" . user_after)
}

TestHitAndClamp() {
    reg := HitRegionRegistry()
    _check(reg.Count() == 0, "HitRegionRegistry: 初始为空")
    _check(reg.Add({ x: 10, y: 10, w: 40, h: 20, id: "a" }) == true, "HitRegionRegistry: Add a")
    _check(reg.Add({ x: 20, y: 15, w: 40, h: 20, id: "b" }) == true, "HitRegionRegistry: Add b")
    _check(reg.Count() == 2, "HitRegionRegistry: Count == 2")
    _check(reg.Regions().Length == 2, "HitRegionRegistry: Regions 长度 2")
    hit := reg.HitTestClient(25, 20)
    _check(IsObject(hit) && hit.id == "b", "HitRegionRegistry: 后添加者优先命中 b")
    hit_a := reg.HitTestClient(12, 12)
    _check(IsObject(hit_a) && hit_a.id == "a", "HitRegionRegistry: 仅 a 区域命中 a")
    miss := reg.HitTestClient(0, 0)
    _check(miss == "", "HitRegionRegistry: 未命中返回空串")
    hit_s := reg.HitTestScreen(125, 220, { x: 100, y: 200, w: 300, h: 200 })
    _check(IsObject(hit_s) && hit_s.id == "b", "HitRegionRegistry: 屏幕坐标换算命中 b")
    miss_s := reg.HitTestScreen(10, 10, { x: 100, y: 200, w: 300, h: 200 })
    _check(miss_s == "", "HitRegionRegistry: 屏幕坐标未命中返回空串")
    _check(HitRegionRegistry.IsPointInRect(20, 20, { x: 10, y: 10, w: 40, h: 20 }), "IsPointInRect: 矩形内部命中")
    _check(!HitRegionRegistry.IsPointInRect(50, 20, { x: 10, y: 10, w: 40, h: 20 }), "IsPointInRect: 右边界外（半开区间）")
    _check(!HitRegionRegistry.IsPointInRect(9, 9, { x: 10, y: 10, w: 40, h: 20 }, 0), "IsPointInRect: 左上外部未命中")
    _check(HitRegionRegistry.IsPointInRect(9, 9, { x: 10, y: 10, w: 40, h: 20 }, 2), "IsPointInRect: pad 扩展后命中")
    _check(HitRegionRegistry.IsPointInRect(49, 29, { left: 10, top: 10, right: 50, bottom: 30 }), "IsPointInRect: LTRB 矩形命中")
    _check(!HitRegionRegistry.IsPointInRect(50, 30, { left: 10, top: 10, right: 50, bottom: 30 }), "IsPointInRect: LTRB 右/下边界外")
    reg.Clear()
    _check(reg.Count() == 0 && reg.Regions().Length == 0, "HitRegionRegistry: Clear 清空")

    wa := { left: -1920, top: -200, right: 0, bottom: 880 }
    c1 := OverlayClampHelper.ClampRectToWorkArea(-2000, -300, 400, 200, wa)
    _check(c1.x == -1920 && c1.y == -200 && c1.w == 400 && c1.h == 200, "Clamp: 负坐标多屏左/上夹取")
    c2 := OverlayClampHelper.ClampRectToWorkArea(500, 1000, 400, 200, wa)
    _check(c2.x == -400 && c2.y == 680, "Clamp: 右/下边界夹取")
    c3 := OverlayClampHelper.ClampRectToWorkArea(-2000, 1000, 400, 200, wa, 10)
    _check(c3.x == -1910 && c3.y == 670, "Clamp: margin 10 生效")
    wa_map := Map("left", 0, "top", 0, "right", 1280, "bottom", 720)
    c4 := OverlayClampHelper.ClampRectToWorkArea(1200, 650, 200, 100, wa_map)
    _check(c4.x == 1080 && c4.y == 620, "Clamp: Map 工作区支持")

    u := OverlayClampHelper.ComputeUnionBounds([{ x: 10, y: 20, w: 30, h: 40 }, { left: 60, top: 5, right: 100, bottom: 80 }])
    _check(u.valid == true && u.left == 10 && u.top == 5 && u.right == 100 && u.bottom == 80, "UnionBounds: 混合矩形联合包围盒")
    u_empty := OverlayClampHelper.ComputeUnionBounds([])
    _check(u_empty.valid == false, "UnionBounds: 空数组 valid=false")
    _check(OverlayClampHelper.ContainsPoint(u, 50, 40), "ContainsPoint: 内部命中")
    _check(!OverlayClampHelper.ContainsPoint(u, 50, 95), "ContainsPoint: 外部未命中")
    _check(OverlayClampHelper.ContainsPoint(u, 50, 88, 10), "ContainsPoint: pad 扩展命中")
    _check(!OverlayClampHelper.ContainsPoint(u_empty, 0, 0), "ContainsPoint: 无效包围盒恒 false")
}

TestGcDelete() {
    rc0 := GdipRuntime.RefCount()
    w := LayeredOverlayWindow({ present_mode: "ulw", alpha: 255, click_through: false })
    c := GdipResourceCache()
    fam := c.CreateFamily(["Segoe UI", "Arial"])
    font := c.CreateFont(fam, 14, 0)
    _check(w.RenderAndPresent(160, 60, 50, 50, _TestSceneDrawer(c, font), 5, "") == true, "GC: ULW 渲染 1 帧成功")
    _check(GdipRuntime.RefCount() == rc0 + 2, "GC: 释放前 RefCount == rc0 + 2")
    w := ""
    c := ""
    _check(GdipRuntime.RefCount() == rc0, "GC: 丢弃 ULW 窗口与资源缓存引用后 __Delete 自动归还运行时引用", "expected=" . rc0 . " actual=" . GdipRuntime.RefCount())

    ; 同时验证 LWA 模式无显式 Destroy() 时也可正常触发 __Delete()
    wl := LayeredOverlayWindow({ present_mode: "lwa", alpha: 200 })
    _check(GdipRuntime.RefCount() == rc0 + 1, "GC: LWA 构造后 RefCount == rc0 + 1")
    wl := ""
    _check(GdipRuntime.RefCount() == rc0, "GC: 丢弃 LWA 窗口引用后 __Delete 自动归还运行时引用", "expected=" . rc0 . " actual=" . GdipRuntime.RefCount())
}

RunTest(name, fn) {
    try {
        fn.Call()
    } catch as e {
        _check(false, name . " 执行异常", e.Message . " @ " . e.File . ":" . e.Line)
    }
}

RunTest("GdipRuntime", TestRuntime)
RunTest("DibSurface", TestDib)
RunTest("GdipResourceCache", TestCache)
RunTest("LayeredOverlayWindow lwa", TestLwa)
RunTest("LayeredOverlayWindow ulw", TestUlw)
RunTest("GC __Delete reachability", TestGcDelete)
RunTest("HandleLeak", TestHandleLeak)
RunTest("HitRegionRegistry/OverlayClampHelper", TestHitAndClamp)

_out("[SUMMARY] test_layered_overlay_host: " . g_passed . " passed, " . g_failed . " failed")
ExitApp(g_failed > 0 ? 1 : 0)
