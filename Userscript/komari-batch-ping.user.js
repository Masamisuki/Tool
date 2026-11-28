// ==UserScript==
// @name         Komari 探针批量添加延迟监测
// @namespace    http://tampermonkey.net/
// @version      1.0
// @description  在 Komari 后台延迟检测页面添加批量导入面板，支持一键批量添加三网/全国延迟监测节点
// @author       Assistant
// @match        *://*/admin*
// @grant        none
// ==/UserScript==

(function () {
    'use strict';

    // 默认预设三网延迟监测节点（可按需修改）
    const DEFAULT_LIST = `广东电信,tcp,gd-ct-v4.ip.zxinc.org:80,60
广东联通,tcp,gd-cu-v4.ip.zxinc.org:80,60
广东移动,tcp,gd-cm-v4.ip.zxinc.org:80,60
上海电信,tcp,sh-ct-v4.ip.zxinc.org:80,60
上海联通,tcp,sh-cu-v4.ip.zxinc.org:80,60
上海移动,tcp,sh-cm-v4.ip.zxinc.org:80,60
北京电信,tcp,bj-ct-v4.ip.zxinc.org:80,60
北京联通,tcp,bj-cu-v4.ip.zxinc.org:80,60
北京移动,tcp,bj-cm-v4.ip.zxinc.org:80,60`;

    function injectUI() {
        if (document.getElementById('komari-batch-ping-btn')) return;
        // 仅在包含 ping 或 延迟 相关路径/页面时显示
        if (!location.href.includes('ping') && !document.body.innerText.includes('延迟')) return;

        const btn = document.createElement('button');
        btn.id = 'komari-batch-ping-btn';
        btn.innerText = '⚡ 批量添加延迟监测';
        Object.assign(btn.style, {
            position: 'fixed',
            bottom: '24px',
            right: '24px',
            zIndex: '9999',
            padding: '10px 16px',
            backgroundColor: '#2563eb',
            color: '#fff',
            border: 'none',
            borderRadius: '8px',
            cursor: 'pointer',
            fontWeight: 'bold',
            boxShadow: '0 4px 12px rgba(0,0,0,0.15)'
        });

        btn.onclick = openModal;
        document.body.appendChild(btn);
    }

    function openModal() {
        if (document.getElementById('komari-batch-modal')) return;

        const overlay = document.createElement('div');
        overlay.id = 'komari-batch-modal';
        Object.assign(overlay.style, {
            position: 'fixed',
            inset: '0',
            backgroundColor: 'rgba(0,0,0,0.5)',
            zIndex: '10000',
            display: 'flex',
            alignItems: 'center',
            justifyContent: 'center'
        });

        const box = document.createElement('div');
        Object.assign(box.style, {
            backgroundColor: '#fff',
            color: '#1f2937',
            padding: '20px',
            borderRadius: '10px',
            width: '540px',
            maxWidth: '90vw',
            boxShadow: '0 10px 25px rgba(0,0,0,0.2)'
        });

        box.innerHTML = `
            <h3 style="margin:0 0 8px 0;font-size:18px;">批量添加 Komari 延迟监测</h3>
            <p style="margin:0 0 10px 0;font-size:12px;color:#6b7280;">
                每行一条，格式：<b>名称,类型(icmp/tcp/http),目标地址,间隔秒数</b>（自动关联全部服务器）
            </p>
            <textarea id="komari-ping-textarea" rows="10" style="width:100%;box-sizing:border-box;padding:8px;border:1px solid #d1d5db;border-radius:6px;font-family:monospace;font-size:13px;">${DEFAULT_LIST}</textarea>
            <div id="komari-ping-log" style="margin-top:8px;font-size:12px;color:#059669;max-height:80px;overflow:auto;"></div>
            <div style="margin-top:14px;display:flex;justify-content:flex-end;gap:10px;">
                <button id="komari-ping-cancel" style="padding:6px 14px;border:1px solid #d1d5db;background:#fff;border-radius:6px;cursor:pointer;">关闭</button>
                <button id="komari-ping-submit" style="padding:6px 14px;border:none;background:#2563eb;color:#fff;border-radius:6px;cursor:pointer;">开始批量导入</button>
            </div>
        `;

        overlay.appendChild(box);
        document.body.appendChild(overlay);

        document.getElementById('komari-ping-cancel').onclick = () => overlay.remove();
        document.getElementById('komari-ping-submit').onclick = startBatchImport;
    }

    async function startBatchImport() {
        const submitBtn = document.getElementById('komari-ping-submit');
        const logEl = document.getElementById('komari-ping-log');
        const lines = document.getElementById('komari-ping-textarea').value
            .split('\n')
            .map(l => l.trim())
            .filter(Boolean);

        submitBtn.disabled = true;
        logEl.innerHTML = '正在获取服务器列表...<br>';

        try {
            // 获取当前面板所有服务器 UUID
            const clientRes = await fetch('/api/admin/client/list');
            const clientData = await clientRes.json();
            const list = Array.isArray(clientData) ? clientData : (clientData.data || []);
            const clients = list.map(c => c.uuid).filter(Boolean);

            if (!clients.length) {
                logEl.innerHTML += '<span style="color:#dc2626;">未获取到任何服务器，请确认已登录后台且至少有一台在线/已添加节点。</span><br>';
                submitBtn.disabled = false;
                return;
            }

            logEl.innerHTML += `已获取 ${clients.length} 台服务器，开始导入 ${lines.length} 条任务...<br>`;

            for (const line of lines) {
                const [name, type = 'tcp', target, interval = '60'] = line.split(',').map(s => s.trim());
                if (!name || !target) continue;

                const payload = {
                    name,
                    type: type.toLowerCase(),
                    target,
                    interval: parseInt(interval, 10) || 60,
                    clients
                };

                const res = await fetch('/api/admin/ping/add', {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json' },
                    body: JSON.stringify(payload)
                });

                if (res.ok) {
                    logEl.innerHTML += `✅ 成功：${name} (${target})<br>`;
                } else {
                    const errText = await res.text();
                    logEl.innerHTML += `❌ 失败：${name} - ${errText}<br>`;
                }
            }
            logEl.innerHTML += '<b>导入完成，请刷新页面查看！</b>';
        } catch (err) {
            logEl.innerHTML += `<span style="color:#dc2626;">请求异常：${err.message}</span>`;
        } finally {
            submitBtn.disabled = false;
        }
    }

    setInterval(injectUI, 1500);
})();
