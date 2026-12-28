#!/usr/bin/env python3
"""noVNC 1.6.0：本地中文输入拓展与 UTF-8 一步粘贴，入口 ?v=12。

云端 fcitx5/XIM 是默认输入方式。本补丁提供独立的本机输入法面板，
并修复本地 Ctrl/Cmd+V。TigerVNC 扩展剪贴板按远程请求提供 UTF-8；先通知，再发送远程 Ctrl+V，
等 Request/Provide 完成后才处理下一段，避免懒加载和固定延时竞态。
重复应用安全；升级时移除旧 V10 注入。锚点缺失直接报错，不安装残缺补丁。
"""
from pathlib import Path
import re
import sys

MARKER = 'ALTARE-INPUT-V12'
METHOD = '''    // ALTARE-CLIPBOARD-V12: reject legacy Latin-1 clipboard fallback.
    clipboardPasteFromUTF8(text) {
        if (this._rfbConnectionState !== 'connected' || this._viewOnly) {
            throw new Error('连接尚未就绪或处于只读模式');
        }
        if (!this._clipboardServerCapabilitiesFormats[extendedClipboardFormatText] ||
            !this._clipboardServerCapabilitiesActions[extendedClipboardActionNotify] ||
            !this._clipboardServerCapabilitiesActions[extendedClipboardActionProvide]) {
            throw new Error('服务器尚未协商 UTF-8 扩展剪贴板，请确认使用 TigerVNC');
        }
        this.clipboardPasteFrom(text);
    }

'''
INJECT = r'''
// ===== ALTARE-INPUT-V12 =====
(function () {
    // UI is an ES module variable, not window.UI.
    const modifiers = new Map([
        ['ControlLeft', 0xffe3], ['ControlRight', 0xffe4],
        ['MetaLeft', 0xffeb], ['MetaRight', 0xffec],
        ['AltLeft', 0xffe9], ['AltRight', 0xffea],
        ['ShiftLeft', 0xffe1], ['ShiftRight', 0xffe2],
    ]);
    const down = new Set();
    let chain = Promise.resolve();
    let proxy = null;
    let panel = null;
    let input = null;
    let status = null;
    let composing = false;
    let pasteAttempt = 0;
    const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
    function report(message, error = false) {
        if (status) status.textContent = message;
        if (error) UI.showStatus(message, 'error');
    }
    function connected() {
        if (!UI.connected || !UI.rfb || UI.rfb.viewOnly) {
            throw new Error('请先连接远程桌面并关闭只读模式');
        }
        return UI.rfb;
    }
    async function paste(text, connection) {
        if (!text) return;
        const r = connected();
        if (r !== connection) throw new Error('连接已变化，请重新发送');
        // Wait for physical Ctrl/Meta release; never overlap two paste jobs.
        const deadline = Date.now() + 2000;
        while (down.size && Date.now() < deadline) await sleep(20);
        if (connected() !== r) throw new Error('连接已变化，请重新发送');
        modifiers.forEach((keysym, code) => r.sendKey(keysym, code, false));
        // TigerVNC requests the text when the remote application pastes.
        // Wait for that request's UTF-8 Provide before allowing the next job.
        let finish;
        const provided = new Promise(resolve => { finish = resolve; });
        const onProvided = e => { if (e.detail.text === text) finish(true); };
        const onDisconnect = () => finish(false);
        r.addEventListener('clipboardsent', onProvided);
        r.addEventListener('disconnect', onDisconnect);
        const timeout = setTimeout(() => finish(false), 12000);
        try {
            r.clipboardPasteFromUTF8(text);
            await sleep(80);
            if (connected() !== r) throw new Error('连接已变化，请重新发送');
            r.sendKey(0xffe3, 'ControlLeft', true);
            r.sendKey(0x76, 'KeyV', true);
            await sleep(40);
            r.sendKey(0x76, 'KeyV', false);
            r.sendKey(0xffe3, 'ControlLeft', false);
            if (!await provided) throw new Error('远程应用未请求剪贴板，请确认输入框焦点后重试');
            await sleep(300);
        } finally {
            clearTimeout(timeout);
            r.removeEventListener('clipboardsent', onProvided);
            r.removeEventListener('disconnect', onDisconnect);
            r.sendKey(0x76, 'KeyV', false);
            r.sendKey(0xffe3, 'ControlLeft', false);
        }
        report('已发送到远程输入框');
    }
    function enqueue(text) {
        let r;
        try { r = connected(); } catch (e) { report(e.message, true); return; }
        // Keep each job's clipboard text until its Ctrl+V has been processed.
        chain = chain.then(() => paste(text, r)).catch(e => {
            if (input) { input.value = text + input.value; panel.hidden = false; }
            report(e.message + '；文本已保留，可重试或使用远程右键粘贴', true);
        });
    }
    function sendInput() {
        if (composing || !input.value) return;
        const text = input.value;
        input.value = '';
        enqueue(text);
        input.focus();
    }
    function isRemoteTarget(el) {
        return el === proxy || (el && el.tagName === 'CANVAS' &&
            document.getElementById('noVNC_container').contains(el));
    }
    function build() {
        const box = document.createElement('div');
        box.id = 'altare-input-tools';
        box.style.cssText = 'position:fixed;right:12px;bottom:12px;z-index:10000;' +
            'font:14px sans-serif;color:white;max-width:calc(100vw - 24px)';
        const cloud = document.createElement('button');
        cloud.type = 'button';
        cloud.textContent = '云端拼音切换';
        cloud.title = '向远程 Chrome 发送 Ctrl+Space';
        cloud.addEventListener('click', () => {
            chain = chain.then(async () => {
                const r = connected();
                modifiers.forEach((sym, code) => r.sendKey(sym, code, false));
                r.sendKey(0xffe3, 'ControlLeft', true);
                r.sendKey(0x20, 'Space', true);
                await sleep(80);
                r.sendKey(0x20, 'Space', false);
                r.sendKey(0xffe3, 'ControlLeft', false);
                r.focus();
                report('已向云端发送 Ctrl+Space');
            }).catch(e => report(e.message, true));
        });
        box.appendChild(cloud);
        const toggle = document.createElement('button');
        toggle.textContent = '中文输入（本地拓展）';
        toggle.type = 'button';
        toggle.setAttribute('aria-expanded', 'false');
        box.appendChild(toggle);
        panel = document.createElement('div');
        panel.hidden = true;
        panel.style.cssText = 'background:#222;padding:12px;width:320px;max-width:calc(100vw - 48px)';
        panel.innerHTML = '<p style="margin:0 0 8px">先点远程输入框，再用本机输入法在这里输入。Enter 发送，Shift+Enter 换行。</p>';
        input = document.createElement('textarea');
        input.id = 'altare-local-input';
        input.rows = 3;
        input.setAttribute('aria-label', '本地中文输入');
        input.style.cssText = 'box-sizing:border-box;width:100%;font:16px sans-serif';
        panel.appendChild(input);
        const send = document.createElement('button');
        send.type = 'button';
        send.textContent = '发送到远程输入框';
        send.addEventListener('click', sendInput);
        panel.appendChild(send);
        status = document.createElement('div');
        status.setAttribute('role', 'status');
        panel.appendChild(status);
        box.appendChild(panel);
        document.body.appendChild(box);
        toggle.addEventListener('click', () => {
            panel.hidden = !panel.hidden;
            toggle.setAttribute('aria-expanded', String(!panel.hidden));
            if (!panel.hidden) input.focus();
            else if (UI.rfb) UI.rfb.focus();
        });
        // Let the native input method own all intermediate composition events.
        input.addEventListener('compositionstart', () => { composing = true; });
        input.addEventListener('compositionend', () => { composing = false; });
        input.addEventListener('keydown', e => {
            e.stopPropagation();
            if (e.isComposing || composing || e.keyCode === 229) return;
            if (e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); sendInput(); }
        });
        proxy = document.createElement('textarea');
        proxy.id = 'altare-paste-proxy';
        proxy.setAttribute('aria-label', '剪贴板粘贴');
        proxy.tabIndex = -1;
        proxy.style.cssText = 'position:fixed;width:1px;height:1px;opacity:0;pointer-events:none;bottom:0';
        document.body.appendChild(proxy);
    }
    window.addEventListener('keydown', e => {
        if (modifiers.has(e.code)) down.add(e.code);
        if (!isRemoteTarget(document.activeElement)) return;
        if (!(e.ctrlKey || e.metaKey) || e.altKey || e.code !== 'KeyV') return;
        // Stop noVNC's keyboard handler, allow native paste's clipboardData.
        e.stopImmediatePropagation();
        if (e.repeat) { e.preventDefault(); return; }
        const attempt = ++pasteAttempt;
        proxy.value = '';
        proxy.focus({preventScroll: true});
        // Some browsers don't deliver paste from a canvas shortcut.
        setTimeout(() => {
            if (attempt !== pasteAttempt) return;
            if (!navigator.clipboard || !navigator.clipboard.readText) {
                report('本机未提供剪贴板权限，请使用中文输入面板或远程右键粘贴', true);
                if (UI.rfb) UI.rfb.focus();
                return;
            }
            navigator.clipboard.readText().then(text => {
                if (attempt !== pasteAttempt) return;
                ++pasteAttempt;
                enqueue(text);
                if (UI.rfb) UI.rfb.focus();
            }).catch(() => {
                if (attempt !== pasteAttempt) return;
                report('无法读取本机剪贴板，请使用中文输入面板或远程右键粘贴', true);
                if (UI.rfb) UI.rfb.focus();
            });
        }, 500);
    }, true);
    window.addEventListener('keyup', e => { down.delete(e.code); }, true);
    window.addEventListener('blur', () => { down.clear(); });
    window.addEventListener('paste', e => {
        if (!isRemoteTarget(document.activeElement)) return;
        const text = e.clipboardData && e.clipboardData.getData('text/plain');
        if (!text) return;
        e.preventDefault();
        e.stopImmediatePropagation();
        ++pasteAttempt;
        enqueue(text);
        if (UI.rfb) UI.rfb.focus();
    }, true);
    if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', build, {once: true});
    } else build();
})();
// ===== /ALTARE-INPUT-V12 =====
'''


def version_import(text, module, label):
    pattern = r'(from\s+[\'\"])' + re.escape(module) + r'(?:\?v=\d+)?([\'\"])'
    result, count = re.subn(pattern, lambda m: m[1] + module + '?v=12' + m[2], text)
    if count != 1:
        raise ValueError(f'{label}: expected one import anchor, found {count}')
    return result


def main():
    if len(sys.argv) != 2:
        print('usage: patch-novnc.py <novnc-dir>', file=sys.stderr)
        return 1
    base = Path(sys.argv[1])
    # Prepare all edits before writing, so an unknown upstream layout fails cleanly.
    html_path, ui_path, rfb_path = base / 'vnc.html', base / 'app/ui.js', base / 'core/rfb.js'
    try:
        html = version_import(html_path.read_text(), './app/ui.js', 'vnc.html')
        ui = version_import(ui_path.read_text(), '../core/rfb.js', 'ui.js')
        ui = re.sub(r'\n// ===== CLIPBOARD-DIRECT-V10.*?// ===== /CLIPBOARD-DIRECT-V10 =====\n?', '', ui, flags=re.S)
        ui = re.sub(r'\n// ===== ALTARE-INPUT-V(?:11|12) =====.*?// ===== /ALTARE-INPUT-V(?:11|12) =====\n?', '', ui, flags=re.S)
        if 'CLIPBOARD-DIRECT-V10' in ui or MARKER in ui:
            raise ValueError('ui.js: incomplete old injection; restore noVNC 1.6.0 before patching')
        ui = ui.rstrip() + '\n' + INJECT
        rfb = rfb_path.read_text()
        rfb = re.sub(r'    // ALTARE-CLIPBOARD-V(?:11|12):.*?\n(?=    clipboardPasteFrom\(text\))', '', rfb, flags=re.S)
        anchor = '    clipboardPasteFrom(text) {'
        if rfb.count(anchor) != 1:
            raise ValueError('rfb.js: clipboard method anchor missing')
        rfb = rfb.replace(anchor, METHOD + anchor, 1)
        provide = 'RFB.messages.extendedClipboardProvide(this._sock, [extendedClipboardFormatText], [this._clipboardText]);'
        if 'ALTARE-CLIPBOARD-SENT-V12' not in rfb:
            if rfb.count(provide) != 1:
                raise ValueError('rfb.js: clipboard request anchor missing')
            rfb = rfb.replace(provide, provide + '''
                        // ALTARE-CLIPBOARD-SENT-V12: requested by the remote application.
                        this.dispatchEvent(new CustomEvent("clipboardsent", {detail: {text: this._clipboardText}}));''', 1)
    except (OSError, ValueError) as error:
        print(f'ERROR: {error}', file=sys.stderr)
        return 1
    html_path.write_text(html)
    ui_path.write_text(ui)
    rfb_path.write_text(rfb)
    print('OK noVNC local IME + UTF-8 clipboard (?v=12)')
    return 0


if __name__ == '__main__':
    sys.exit(main())
