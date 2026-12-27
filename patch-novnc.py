#!/usr/bin/env python3
"""noVNC 一步粘贴补丁（?v=10）。

目标：本地复制 -> 点远程输入框 -> Ctrl+V，中英文完整粘贴，
不经过剪贴板面板过渡，本地用 Chrome / Firefox 都行。

原理（实测结论，详见 docs/原理.md）：
1. 捕获阶段拦截 Ctrl/Cmd+V，但不 preventDefault，让浏览器
   paste 事件照常触发——它的 clipboardData 不需要任何权限，
   Chrome 和 Firefox 都给。
2. 拿到文本后先 clipboardPasteFrom(text) 同步到远程 X 剪贴板。
   TigerVNC 支持 RFB 扩展剪贴板：客户端先发 Notify，
   服务器回 Request，客户端再 Provide UTF-8 数据，
   整个往返需要时间，所以等 700ms 再发远程 Ctrl+V。
   只同步不发远程 Ctrl+V 会粘到旧内容，看起来像桥不通。
3. 远程 Ctrl+V 按键带 code（ControlLeft / KeyV），
   并等用户物理松开 Ctrl 后再发，避免叠加成快捷键。
4. 逐字 sendKey 打字只作兜底（剪贴板同步抛错时）：
   实测在真实网络下会丢尾、丢中文，不可靠，不能当主路径。
5. 剪贴板面板常显作最后兜底；入口与 import 链统一 ?v=10
   绕开边缘缓存的旧 JS。

用法：python3 patch-novnc.py <novnc目录>
重复运行安全：已打补丁则跳过；锚点找不到只警告不报错。
"""
import pathlib
import sys

MARKER = "CLIPBOARD-DIRECT-V10"

# 注入到 app/ui.js 末尾的自包含逻辑。只依赖 UI.rfb 公开接口：
# clipboardPasteFrom(text) 同步剪贴板，sendKey(keysym, code, down) 发键。
INJECT = r"""
// ===== CLIPBOARD-DIRECT-V10 one-step paste =====
(function () {
    var modsDown = new Set();
    var waitingText = null;
    var waitTimer = null;

    function rfb() {
        return (window.UI && UI.rfb) || null;
    }

    function sendRemotePaste() {
        var r = rfb();
        if (!r) return false;
        r.sendKey(0xffe3, "ControlLeft", true);
        setTimeout(function () {
            r.sendKey(0x76, "KeyV", true);
            setTimeout(function () {
                r.sendKey(0x76, "KeyV", false);
                r.sendKey(0xffe3, "ControlLeft", false);
            }, 60);
        }, 60);
        return true;
    }

    // 兜底：逐字打字。已知会丢尾/丢中文，仅剪贴板路径抛错时用。
    function typeTextFallback(text) {
        var r = rfb();
        if (!r) return;
        var mods = [[0xffe3, "ControlLeft"], [0xffe4, "ControlRight"],
                    [0xffeb, "MetaLeft"], [0xffec, "MetaRight"],
                    [0xffe7, "AltLeft"], [0xffe8, "AltRight"],
                    [0xffe1, "ShiftLeft"], [0xffe2, "ShiftRight"]];
        mods.forEach(function (m) { r.sendKey(m[0], m[1], false); });
        var chars = Array.from(text);
        var i = 0;
        (function step() {
            if (i >= chars.length) return;
            var cp = chars[i++].codePointAt(0);
            if (cp === 10 || cp === 13) {
                r.sendKey(0xff0d, "Enter", true);
                r.sendKey(0xff0d, "Enter", false);
            } else if (cp >= 32) {
                var ks = cp <= 0xff ? cp : 0x01000000 | cp;
                r.sendKey(ks, null, true);
                setTimeout(function () { r.sendKey(ks, null, false); }, 5);
            }
            setTimeout(step, cp > 255 ? 50 : 15);
        })();
    }

    function deliver(text) {
        var r = rfb();
        if (!r || !text) return;
        var ok = false;
        try {
            r.clipboardPasteFrom(text);
            ok = true;
        } catch (e) { ok = false; }
        if (ok) {
            // 等扩展剪贴板 Notify->Request->Provide 往返完成
            setTimeout(function () {
                if (!sendRemotePaste()) typeTextFallback(text);
            }, 700);
        } else {
            typeTextFallback(text);
        }
    }

    function queueDeliver(text) {
        if (modsDown.size === 0) { deliver(text); return; }
        waitingText = text;
        clearTimeout(waitTimer);
        waitTimer = setTimeout(function () {
            // 超时兜底：用户一直按着修饰键也照常粘贴
            if (waitingText) { var t = waitingText; waitingText = null; deliver(t); }
        }, 1500);
    }

    var MOD_CODES = ["ControlLeft", "ControlRight", "MetaLeft", "MetaRight",
                     "AltLeft", "AltRight", "ShiftLeft", "ShiftRight"];

    window.addEventListener("keydown", function (e) {
        if (MOD_CODES.indexOf(e.code) >= 0) modsDown.add(e.code);
        var isPaste = (e.ctrlKey || e.metaKey) && !e.altKey && e.code === "KeyV";
        if (!isPaste || e.repeat) return;
        // 本地输入框（剪贴板面板等）里正常粘贴，不拦截
        var el = document.activeElement;
        if (el && (el.tagName === "TEXTAREA" || el.tagName === "INPUT")) return;
        // 只 stopPropagation 阻止远程先收到 Ctrl+V；
        // 不 preventDefault，paste 事件才能带 clipboardData 触发。
        e.stopPropagation();
        // 隐藏 textarea 同步聚焦，确保 paste 事件投递到页面
        var ta = document.getElementById("clipboard-direct-v10");
        if (!ta) {
            ta = document.createElement("textarea");
            ta.id = "clipboard-direct-v10";
            ta.style.cssText = "position:fixed;opacity:0;pointer-events:none;";
            document.body.appendChild(ta);
        }
        ta.value = "";
        ta.focus();
        // 800ms 内没等到 paste 事件，退回 async clipboard API
        setTimeout(function () {
            if (ta.dataset.got === "1") { ta.dataset.got = ""; return; }
            if (navigator.clipboard && navigator.clipboard.readText) {
                navigator.clipboard.readText()
                    .then(function (t) { if (t) queueDeliver(t); })
                    .catch(function () {});
            }
        }, 800);
    }, true);

    window.addEventListener("keyup", function (e) {
        if (MOD_CODES.indexOf(e.code) >= 0) modsDown.delete(e.code);
        if (modsDown.size === 0 && waitingText) {
            var t = waitingText;
            waitingText = null;
            clearTimeout(waitTimer);
            setTimeout(function () { deliver(t); }, 30);
        }
    }, true);

    window.addEventListener("paste", function (e) {
        var el = document.activeElement;
        var inPanel = el && (el.tagName === "TEXTAREA" || el.tagName === "INPUT")
                      && el.id !== "clipboard-direct-v10";
        if (inPanel) return;
        var text = e.clipboardData &&
            (e.clipboardData.getData("text/plain") ||
             e.clipboardData.getData("text"));
        if (!text) return;
        e.preventDefault();
        var ta = document.getElementById("clipboard-direct-v10");
        if (ta) { ta.dataset.got = "1"; ta.blur(); }
        queueDeliver(text);
    }, true);
})();
// ===== /CLIPBOARD-DIRECT-V10 =====
"""


def patch_soft(path, old, new, label):
    if not path.exists():
        print(f"WARN {label}: {path} not found, skipped")
        return
    s = path.read_text()
    if new in s:
        print(f"OK {label}: already applied")
        return
    if old not in s:
        print(f"WARN {label}: anchor not found, skipped")
        return
    path.write_text(s.replace(old, new, 1))
    print(f"OK {label}: applied")


def main():
    if len(sys.argv) < 2:
        print("usage: patch-novnc.py <novnc-dir>")
        return 1
    novnc = pathlib.Path(sys.argv[1])

    # import 链统一 ?v=10，绕开边缘缓存旧 JS
    patch_soft(novnc / "vnc.html", 'from "./app/ui.js"',
               'from "./app/ui.js?v=10"', "vnc.html ui.js?v=10")
    patch_soft(novnc / "app" / "ui.js", 'from "../core/rfb.js"',
               'from "../core/rfb.js?v=10"', "ui.js rfb.js?v=10")
    patch_soft(novnc / "core" / "rfb.js", 'from "./clipboard.js"',
               'from "./clipboard.js?v=10"', "rfb.js clipboard.js?v=10")

    # 注入一步粘贴逻辑到 ui.js 末尾（UI 对象在同模块作用域内）
    ui = novnc / "app" / "ui.js"
    if ui.exists():
        s = ui.read_text()
        if MARKER in s:
            print("OK paste logic: already applied")
        else:
            ui.write_text(s + "\n" + INJECT + "\n")
            print("OK paste logic: applied")
    else:
        print(f"WARN paste logic: {ui} not found, skipped")
    return 0


if __name__ == "__main__":
    sys.exit(main())
