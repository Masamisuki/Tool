// ==UserScript==
// @name         Komari 探针批量添加延迟监测（省级节点可选 · IPv4/IPv6）
// @namespace    http://tampermonkey.net/
// @version      1.8
// @description  仅在 Komari 后台 /admin/ping 延迟监测页面显示批量导入面板，IPv4 关联全部服务器，IPv6/双栈不关联，均默认开启
// @author       Assistant
// @match        *://*/admin/ping*
// @grant        none
// ==/UserScript==

(function () {
    'use strict';

    // 省级节点数据（31 省 × 3 运营商 = 93 条）
    // 来源：Zstatic CDN  https://www.zstaticcdn.com/api/v1/DescribeAllNodes
    // 接口只返回 v4 地址；IPv6 / 双栈由站点的规则把 "v4" 替换为 "v6" / "dualstack"
    const PROVINCE_NODES = [{"province":"河北","carriers":{"mobile":"he-cm-v4.ip.zstaticcdn.com:80","unicom":"he-cu-v4.ip.zstaticcdn.com:80","telecom":"he-ct-v4.ip.zstaticcdn.com:80"}},{"province":"山西","carriers":{"mobile":"sx-cm-v4.ip.zstaticcdn.com:80","unicom":"sx-cu-v4.ip.zstaticcdn.com:80","telecom":"sx-ct-v4.ip.zstaticcdn.com:80"}},{"province":"辽宁","carriers":{"mobile":"ln-cm-v4.ip.zstaticcdn.com:80","unicom":"ln-cu-v4.ip.zstaticcdn.com:80","telecom":"ln-ct-v4.ip.zstaticcdn.com:80"}},{"province":"吉林","carriers":{"mobile":"jl-cm-v4.ip.zstaticcdn.com:80","unicom":"jl-cu-v4.ip.zstaticcdn.com:80","telecom":"jl-ct-v4.ip.zstaticcdn.com:80"}},{"province":"黑龙江","carriers":{"mobile":"hl-cm-v4.ip.zstaticcdn.com:80","unicom":"hl-cu-v4.ip.zstaticcdn.com:80","telecom":"hl-ct-v4.ip.zstaticcdn.com:80"}},{"province":"江苏","carriers":{"mobile":"js-cm-v4.ip.zstaticcdn.com:80","unicom":"js-cu-v4.ip.zstaticcdn.com:80","telecom":"js-ct-v4.ip.zstaticcdn.com:80"}},{"province":"浙江","carriers":{"mobile":"zj-cm-v4.ip.zstaticcdn.com:80","unicom":"zj-cu-v4.ip.zstaticcdn.com:80","telecom":"zj-ct-v4.ip.zstaticcdn.com:80"}},{"province":"安徽","carriers":{"mobile":"ah-cm-v4.ip.zstaticcdn.com:80","unicom":"ah-cu-v4.ip.zstaticcdn.com:80","telecom":"ah-ct-v4.ip.zstaticcdn.com:80"}},{"province":"福建","carriers":{"mobile":"fj-cm-v4.ip.zstaticcdn.com:80","unicom":"fj-cu-v4.ip.zstaticcdn.com:80","telecom":"fj-ct-v4.ip.zstaticcdn.com:80"}},{"province":"江西","carriers":{"mobile":"jx-cm-v4.ip.zstaticcdn.com:80","unicom":"jx-cu-v4.ip.zstaticcdn.com:80","telecom":"jx-ct-v4.ip.zstaticcdn.com:80"}},{"province":"山东","carriers":{"mobile":"sd-cm-v4.ip.zstaticcdn.com:80","unicom":"sd-cu-v4.ip.zstaticcdn.com:80","telecom":"sd-ct-v4.ip.zstaticcdn.com:80"}},{"province":"河南","carriers":{"mobile":"ha-cm-v4.ip.zstaticcdn.com:80","unicom":"ha-cu-v4.ip.zstaticcdn.com:80","telecom":"ha-ct-v4.ip.zstaticcdn.com:80"}},{"province":"湖北","carriers":{"mobile":"hb-cm-v4.ip.zstaticcdn.com:80","unicom":"hb-cu-v4.ip.zstaticcdn.com:80","telecom":"hb-ct-v4.ip.zstaticcdn.com:80"}},{"province":"湖南","carriers":{"mobile":"hn-cm-v4.ip.zstaticcdn.com:80","unicom":"hn-cu-v4.ip.zstaticcdn.com:80","telecom":"hn-ct-v4.ip.zstaticcdn.com:80"}},{"province":"广东","carriers":{"mobile":"gd-cm-v4.ip.zstaticcdn.com:80","unicom":"gd-cu-v4.ip.zstaticcdn.com:80","telecom":"gd-ct-v4.ip.zstaticcdn.com:80"}},{"province":"海南","carriers":{"mobile":"hi-cm-v4.ip.zstaticcdn.com:80","unicom":"hi-cu-v4.ip.zstaticcdn.com:80","telecom":"hi-ct-v4.ip.zstaticcdn.com:80"}},{"province":"四川","carriers":{"mobile":"sc-cm-v4.ip.zstaticcdn.com:80","unicom":"sc-cu-v4.ip.zstaticcdn.com:80","telecom":"sc-ct-v4.ip.zstaticcdn.com:80"}},{"province":"贵州","carriers":{"mobile":"gz-cm-v4.ip.zstaticcdn.com:80","unicom":"gz-cu-v4.ip.zstaticcdn.com:80","telecom":"gz-ct-v4.ip.zstaticcdn.com:80"}},{"province":"云南","carriers":{"mobile":"yn-cm-v4.ip.zstaticcdn.com:80","unicom":"yn-cu-v4.ip.zstaticcdn.com:80","telecom":"yn-ct-v4.ip.zstaticcdn.com:80"}},{"province":"陕西","carriers":{"mobile":"sn-cm-v4.ip.zstaticcdn.com:80","unicom":"sn-cu-v4.ip.zstaticcdn.com:80","telecom":"sn-ct-v4.ip.zstaticcdn.com:80"}},{"province":"甘肃","carriers":{"mobile":"gs-cm-v4.ip.zstaticcdn.com:80","unicom":"gs-cu-v4.ip.zstaticcdn.com:80","telecom":"gs-ct-v4.ip.zstaticcdn.com:80"}},{"province":"青海","carriers":{"mobile":"qh-cm-v4.ip.zstaticcdn.com:80","unicom":"qh-cu-v4.ip.zstaticcdn.com:80","telecom":"qh-ct-v4.ip.zstaticcdn.com:80"}},{"province":"内蒙古","carriers":{"mobile":"nm-cm-v4.ip.zstaticcdn.com:80","unicom":"nm-cu-v4.ip.zstaticcdn.com:80","telecom":"nm-ct-v4.ip.zstaticcdn.com:80"}},{"province":"广西","carriers":{"mobile":"gx-cm-v4.ip.zstaticcdn.com:80","unicom":"gx-cu-v4.ip.zstaticcdn.com:80","telecom":"gx-ct-v4.ip.zstaticcdn.com:80"}},{"province":"西藏","carriers":{"mobile":"xz-cm-v4.ip.zstaticcdn.com:80","unicom":"xz-cu-v4.ip.zstaticcdn.com:80","telecom":"xz-ct-v4.ip.zstaticcdn.com:80"}},{"province":"宁夏","carriers":{"mobile":"nx-cm-v4.ip.zstaticcdn.com:80","unicom":"nx-cu-v4.ip.zstaticcdn.com:80","telecom":"nx-ct-v4.ip.zstaticcdn.com:80"}},{"province":"新疆","carriers":{"mobile":"xj-cm-v4.ip.zstaticcdn.com:80","unicom":"xj-cu-v4.ip.zstaticcdn.com:80","telecom":"xj-ct-v4.ip.zstaticcdn.com:80"}},{"province":"北京","carriers":{"mobile":"bj-cm-v4.ip.zstaticcdn.com:80","unicom":"bj-cu-v4.ip.zstaticcdn.com:80","telecom":"bj-ct-v4.ip.zstaticcdn.com:80"}},{"province":"天津","carriers":{"mobile":"tj-cm-v4.ip.zstaticcdn.com:80","unicom":"tj-cu-v4.ip.zstaticcdn.com:80","telecom":"tj-ct-v4.ip.zstaticcdn.com:80"}},{"province":"上海","carriers":{"mobile":"sh-cm-v4.ip.zstaticcdn.com:80","unicom":"sh-cu-v4.ip.zstaticcdn.com:80","telecom":"sh-ct-v4.ip.zstaticcdn.com:80"}},{"province":"重庆","carriers":{"mobile":"cq-cm-v4.ip.zstaticcdn.com:80","unicom":"cq-cu-v4.ip.zstaticcdn.com:80","telecom":"cq-ct-v4.ip.zstaticcdn.com:80"}}];

    const CARRIERS = [
        { key: 'telecom', label: '电信' },
        { key: 'unicom',  label: '联通' },
        { key: 'mobile',  label: '移动' }
    ];

    // 协议后缀与显示名（与 Zstatic CDN 页面一致）
    const PROTOCOLS = [
        { key: 'ipv4', suffix: 'v4',        label: 'IPv4', name: 'IPv4' },
        { key: 'ipv6', suffix: 'v6',        label: 'IPv6', name: 'IPv6' },
        { key: 'dual', suffix: 'dualstack', label: '双栈', name: '' }
    ];

    const nodeKey = (province, carrier) => province + '|' + carrier;
    const selected = new Set();                       // 勾选的 省|运营商（保留勾选先后顺序）
    const protocols = new Set(['ipv4']);              // 默认 IPv4，可多选（保留勾选先后顺序）

    // 由 key 反查节点信息，便于按勾选顺序生成清单
    const NODE_MAP = new Map();
    PROVINCE_NODES.forEach(n => CARRIERS.forEach(c => {
        if (n.carriers[c.key]) {
            NODE_MAP.set(nodeKey(n.province, c.key), {
                province: n.province, label: c.label, ep: n.carriers[c.key]
            });
        }
    }));
    const PROTO_MAP = new Map(PROTOCOLS.map(p => [p.key, p]));

    // 只在 Komari 后台「监控 → 延迟监测」(/admin/ping) 页面显示
    function isPingPage() {
        const paths = [location.pathname, location.hash.replace(/^#/, '')];
        return paths.some(p => /(^|\/)admin\/ping\/?$/.test(p.split('?')[0]));
    }

    function injectUI() {
        const existing = document.getElementById('komari-batch-ping-btn');

        // 离开延迟监测页面时，移除按钮和面板（适配后台单页应用导航）
        if (!isPingPage()) {
            if (existing) existing.remove();
            const modal = document.getElementById('komari-batch-modal');
            if (modal) modal.remove();
            return;
        }

        if (existing) return;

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

    function ensureStyle() {
        if (document.getElementById('komari-batch-style')) return;
        const style = document.createElement('style');
        style.id = 'komari-batch-style';
        style.textContent = `
            #komari-batch-modal * { box-sizing: border-box; }
            .komari-grid { display:grid; grid-template-columns:repeat(auto-fill,minmax(170px,1fr)); gap:8px;
                max-height:240px; overflow:auto; padding:2px; }
            .komari-prov { border:1px solid #e5e7eb; border-radius:8px; padding:8px; background:#f9fafb; }
            .komari-prov-title { font-size:12px; font-weight:700; color:#374151; margin-bottom:6px; }
            .komari-carrier { display:block; font-size:12px; color:#4b5563; padding:2px 0; cursor:pointer; }
            .komari-carrier input { margin-right:5px; vertical-align:-1px; }
            .komari-carrier:hover { color:#2563eb; }
            .komari-proto { display:inline-flex; align-items:center; gap:4px; padding:4px 10px;
                border:1px solid #d1d5db; border-radius:999px; font-size:12px; color:#4b5563;
                background:#fff; cursor:pointer; user-select:none; }
            .komari-proto input { margin:0; }
            .komari-proto:has(input:checked) { border-color:#2563eb; background:#eff6ff; color:#2563eb; }
            .komari-btn { padding:6px 12px; border:1px solid #d1d5db; background:#fff; border-radius:6px;
                cursor:pointer; font-size:12px; color:#374151; }
            .komari-btn:hover { border-color:#2563eb; color:#2563eb; }
            .komari-input { padding:6px 8px; border:1px solid #d1d5db; border-radius:6px; font-size:12px; }
        `;
        document.head.appendChild(style);
    }

    function openModal() {
        if (document.getElementById('komari-batch-modal')) return;
        ensureStyle();

        const overlay = document.createElement('div');
        overlay.id = 'komari-batch-modal';
        Object.assign(overlay.style, {
            position: 'fixed', inset: '0', backgroundColor: 'rgba(0,0,0,0.5)',
            zIndex: '10000', display: 'flex', alignItems: 'center', justifyContent: 'center'
        });

        const box = document.createElement('div');
        Object.assign(box.style, {
            backgroundColor: '#fff', color: '#1f2937', padding: '20px', borderRadius: '10px',
            width: '700px', maxWidth: '94vw', maxHeight: '92vh', overflow: 'auto',
            boxShadow: '0 10px 25px rgba(0,0,0,0.2)'
        });

        box.innerHTML = `
            <h3 style="margin:0 0 6px 0;font-size:18px;">批量添加 Komari 延迟监测 · 省级节点</h3>
            <p style="margin:0 0 12px 0;font-size:12px;color:#6b7280;line-height:1.6;">
                节点来源：<a href="https://www.zstaticcdn.com/" target="_blank" rel="noopener" style="color:#2563eb;">Zstatic CDN</a>
                省级节点（31 省 × 3 运营商）。<b>默认不勾选任何节点，请自行选择。</b>IPv6 / 双栈仅省级节点支持。
            </p>
            <div style="border:1px solid #e5e7eb;border-radius:8px;padding:8px 10px;margin-bottom:12px;font-size:12px;color:#4b5563;line-height:1.7;">
                <b>导入设置：</b>IPv4 节点自动关联<b>全部现有服务器</b>；IPv6 / 双栈节点<b>不勾选任何服务器</b>；所有任务均勾选「默认开启」，新加入的服务器会自动启用。
            </div>
            <div id="komari-proto-bar" style="display:flex;gap:8px;align-items:center;flex-wrap:wrap;margin-bottom:10px;">
                <span style="font-size:12px;color:#6b7280;">协议：</span>
                ${PROTOCOLS.map(p => '<label class="komari-proto"><input type="checkbox" data-proto="' + p.key + '"' + (protocols.has(p.key) ? ' checked' : '') + '> ' + p.label + '</label>').join('')}
                <span style="width:12px;"></span>
                <label style="font-size:12px;color:#4b5563;">间隔
                    <input id="komari-interval" class="komari-input" type="number" min="1" value="60" style="width:60px;">
                    秒
                </label>
            </div>
            <div style="display:flex;gap:8px;align-items:center;flex-wrap:wrap;margin-bottom:10px;">
                <input id="komari-search" class="komari-input" placeholder="搜索省份…" style="flex:1;min-width:140px;">
                <button class="komari-btn" id="komari-sel-all">全选</button>
                <button class="komari-btn" id="komari-sel-none">清空</button>
                <button class="komari-btn" id="komari-sel-inv">反选</button>
            </div>
            <div id="komari-grid" class="komari-grid"></div>
            <div style="margin-top:12px;font-size:12px;color:#6b7280;">
                <span id="komari-count"></span>（清单可手动修改，导入以文本框内容为准）
            </div>
            <textarea id="komari-ping-textarea" rows="7" style="width:100%;margin-top:6px;padding:8px;border:1px solid #d1d5db;border-radius:6px;font-family:monospace;font-size:12px;line-height:1.5;"></textarea>
            <div id="komari-ping-log" style="margin-top:8px;font-size:12px;color:#059669;max-height:90px;overflow:auto;"></div>
            <div style="margin-top:14px;display:flex;justify-content:flex-end;gap:10px;">
                <button id="komari-ping-cancel" class="komari-btn">关闭</button>
                <button id="komari-ping-submit" style="padding:6px 14px;border:none;background:#2563eb;color:#fff;border-radius:6px;cursor:pointer;">开始批量导入</button>
            </div>
        `;

        overlay.appendChild(box);
        document.body.appendChild(overlay);

        const grid = document.getElementById('komari-grid');
        const search = document.getElementById('komari-search');
        const interval = document.getElementById('komari-interval');
        const textarea = document.getElementById('komari-ping-textarea');
        const protoBar = document.getElementById('komari-proto-bar');

        function renderGrid() {
            const kw = search.value.trim();
            let html = '';
            PROVINCE_NODES.forEach(n => {
                if (kw && n.province.indexOf(kw) === -1) return;
                let line = '<div class="komari-prov"><div class="komari-prov-title">' + n.province + '</div>';
                CARRIERS.forEach(c => {
                    const ep = n.carriers[c.key];
                    if (!ep) return;
                    const key = nodeKey(n.province, c.key);
                    line += '<label class="komari-carrier" title="' + ep + '">'
                         + '<input type="checkbox" data-key="' + key + '"' + (selected.has(key) ? ' checked' : '') + '>'
                         + n.province + c.label + '</label>';
                });
                html += line + '</div>';
            });
            grid.innerHTML = html || '<div style="font-size:12px;color:#9ca3af;padding:12px;">没有匹配的省份</div>';
        }

        function renderText() {
            const sec = Math.max(1, parseInt(interval.value, 10) || 60);
            const lines = [];
            // Set 保留插入顺序：按用户勾选的先后生成，而不是表格固定顺序
            selected.forEach(key => {
                const node = NODE_MAP.get(key);
                if (!node) return;
                protocols.forEach(pk => {
                    const p = PROTO_MAP.get(pk);
                    if (!p) return;
                    const target = node.ep.replace('v4', p.suffix);
                    lines.push(node.province + node.label + p.name + ',tcp,' + target + ',' + sec);
                });
            });
            textarea.value = lines.join('\n');
            document.getElementById('komari-count').textContent =
                '已勾选 ' + selected.size + ' 个节点 × ' + protocols.size + ' 种协议 = ' + lines.length + ' 条任务（按勾选顺序生成）';
        }

        grid.addEventListener('change', e => {
            const el = e.target;
            if (!el || el.type !== 'checkbox' || !el.dataset.key) return;
            if (el.checked) selected.add(el.dataset.key);
            else selected.delete(el.dataset.key);
            renderText();
        });

        protoBar.addEventListener('change', e => {
            const el = e.target;
            if (!el || el.type !== 'checkbox' || !el.dataset.proto) return;
            if (el.checked) protocols.add(el.dataset.proto);
            else protocols.delete(el.dataset.proto);
            renderText();
        });

        search.addEventListener('input', renderGrid);
        interval.addEventListener('input', renderText);

        document.getElementById('komari-sel-all').onclick = () => {
            PROVINCE_NODES.forEach(n => CARRIERS.forEach(c => {
                if (n.carriers[c.key]) selected.add(nodeKey(n.province, c.key));
            }));
            renderGrid(); renderText();
        };
        document.getElementById('komari-sel-none').onclick = () => {
            selected.clear(); renderGrid(); renderText();
        };
        document.getElementById('komari-sel-inv').onclick = () => {
            const all = new Set();
            PROVINCE_NODES.forEach(n => CARRIERS.forEach(c => {
                if (n.carriers[c.key]) all.add(nodeKey(n.province, c.key));
            }));
            const next = new Set();
            all.forEach(k => { if (!selected.has(k)) next.add(k); });
            selected.clear();
            next.forEach(k => selected.add(k));
            renderGrid(); renderText();
        };

        document.getElementById('komari-ping-cancel').onclick = () => overlay.remove();
        document.getElementById('komari-ping-submit').onclick = startBatchImport;

        renderGrid();
        renderText();
    }

    async function startBatchImport() {
        const submitBtn = document.getElementById('komari-ping-submit');
        const logEl = document.getElementById('komari-ping-log');
        const lines = document.getElementById('komari-ping-textarea').value
            .split('\n')
            .map(l => l.trim())
            .filter(Boolean);

        if (!lines.length) {
            logEl.innerHTML = '<span style="color:#dc2626;">请先勾选节点并选择至少一种协议。</span>';
            return;
        }

        submitBtn.disabled = true;
        logEl.innerHTML = '开始导入 ' + lines.length + ' 条任务（IPv4 → 全部服务器；IPv6/双栈 → 不勾选服务器；默认开启：是）...<br>';

        try {
            // IPv4 任务需要关联全部现有服务器；IPv6 / 双栈任务不关联
            let allClients = [];
            try {
                const clientRes = await fetch('/api/admin/client/list');
                const clientData = await clientRes.json();
                const list = Array.isArray(clientData) ? clientData : (clientData.data || []);
                allClients = list.map(c => c && c.uuid).filter(Boolean);
            } catch (err) {
                logEl.innerHTML += '<span style="color:#d97706;">获取服务器列表失败，IPv4 任务将无法关联现有服务器。</span><br>';
            }

            let ok = 0, fail = 0;
            for (const line of lines) {
                const [name, type = 'tcp', target, interval = '60'] = line.split(',').map(s => s.trim());
                if (!name || !target) continue;

                // 由目标地址判断协议：只有 IPv4 关联全部服务器
                const isIPv4 = /-v4(?:\.|:)/.test(target);
                const payload = {
                    name,
                    type: type.toLowerCase(),
                    target,
                    interval: parseInt(interval, 10) || 60,
                    clients: isIPv4 ? allClients : [],
                    default_on: true
                };

                const res = await fetch('/api/admin/ping/add', {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json' },
                    body: JSON.stringify(payload)
                });

                if (res.ok) {
                    ok++;
                    logEl.innerHTML += '✅ 成功：' + name + ' (' + target + ') · 服务器 ' + payload.clients.length + ' 台<br>';
                } else {
                    fail++;
                    const errText = await res.text();
                    logEl.innerHTML += '❌ 失败：' + name + ' - ' + errText + '<br>';
                }
                logEl.scrollTop = logEl.scrollHeight;
            }
            logEl.innerHTML += '<b>导入完成：成功 ' + ok + ' 条，失败 ' + fail + ' 条。请刷新页面查看！</b>';
        } catch (err) {
            logEl.innerHTML += '<span style="color:#dc2626;">请求异常：' + err.message + '</span>';
        } finally {
            submitBtn.disabled = false;
        }
    }

    setInterval(injectUI, 1500);
})();
