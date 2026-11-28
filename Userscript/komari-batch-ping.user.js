// ==UserScript==
// @name         Komari 探针批量添加延迟监测（省级节点可选）
// @namespace    http://tampermonkey.net/
// @version      1.1
// @description  在 Komari 后台延迟检测页面添加批量导入面板，可勾选 Zstatic CDN 省级三网节点一键导入
// @author       Assistant
// @match        *://*/admin*
// @grant        none
// ==/UserScript==

(function () {
    'use strict';

    // 省级节点数据（31 省 × 3 运营商 = 93 条）
    // 来源：Zstatic CDN  https://www.zstaticcdn.com/api/v1/DescribeAllNodes
    const PROVINCE_NODES = [{"province":"河北","carriers":{"mobile":"he-cm-v4.ip.zstaticcdn.com:80","unicom":"he-cu-v4.ip.zstaticcdn.com:80","telecom":"he-ct-v4.ip.zstaticcdn.com:80"}},{"province":"山西","carriers":{"mobile":"sx-cm-v4.ip.zstaticcdn.com:80","unicom":"sx-cu-v4.ip.zstaticcdn.com:80","telecom":"sx-ct-v4.ip.zstaticcdn.com:80"}},{"province":"辽宁","carriers":{"mobile":"ln-cm-v4.ip.zstaticcdn.com:80","unicom":"ln-cu-v4.ip.zstaticcdn.com:80","telecom":"ln-ct-v4.ip.zstaticcdn.com:80"}},{"province":"吉林","carriers":{"mobile":"jl-cm-v4.ip.zstaticcdn.com:80","unicom":"jl-cu-v4.ip.zstaticcdn.com:80","telecom":"jl-ct-v4.ip.zstaticcdn.com:80"}},{"province":"黑龙江","carriers":{"mobile":"hl-cm-v4.ip.zstaticcdn.com:80","unicom":"hl-cu-v4.ip.zstaticcdn.com:80","telecom":"hl-ct-v4.ip.zstaticcdn.com:80"}},{"province":"江苏","carriers":{"mobile":"js-cm-v4.ip.zstaticcdn.com:80","unicom":"js-cu-v4.ip.zstaticcdn.com:80","telecom":"js-ct-v4.ip.zstaticcdn.com:80"}},{"province":"浙江","carriers":{"mobile":"zj-cm-v4.ip.zstaticcdn.com:80","unicom":"zj-cu-v4.ip.zstaticcdn.com:80","telecom":"zj-ct-v4.ip.zstaticcdn.com:80"}},{"province":"安徽","carriers":{"mobile":"ah-cm-v4.ip.zstaticcdn.com:80","unicom":"ah-cu-v4.ip.zstaticcdn.com:80","telecom":"ah-ct-v4.ip.zstaticcdn.com:80"}},{"province":"福建","carriers":{"mobile":"fj-cm-v4.ip.zstaticcdn.com:80","unicom":"fj-cu-v4.ip.zstaticcdn.com:80","telecom":"fj-ct-v4.ip.zstaticcdn.com:80"}},{"province":"江西","carriers":{"mobile":"jx-cm-v4.ip.zstaticcdn.com:80","unicom":"jx-cu-v4.ip.zstaticcdn.com:80","telecom":"jx-ct-v4.ip.zstaticcdn.com:80"}},{"province":"山东","carriers":{"mobile":"sd-cm-v4.ip.zstaticcdn.com:80","unicom":"sd-cu-v4.ip.zstaticcdn.com:80","telecom":"sd-ct-v4.ip.zstaticcdn.com:80"}},{"province":"河南","carriers":{"mobile":"ha-cm-v4.ip.zstaticcdn.com:80","unicom":"ha-cu-v4.ip.zstaticcdn.com:80","telecom":"ha-ct-v4.ip.zstaticcdn.com:80"}},{"province":"湖北","carriers":{"mobile":"hb-cm-v4.ip.zstaticcdn.com:80","unicom":"hb-cu-v4.ip.zstaticcdn.com:80","telecom":"hb-ct-v4.ip.zstaticcdn.com:80"}},{"province":"湖南","carriers":{"mobile":"hn-cm-v4.ip.zstaticcdn.com:80","unicom":"hn-cu-v4.ip.zstaticcdn.com:80","telecom":"hn-ct-v4.ip.zstaticcdn.com:80"}},{"province":"广东","carriers":{"mobile":"gd-cm-v4.ip.zstaticcdn.com:80","unicom":"gd-cu-v4.ip.zstaticcdn.com:80","telecom":"gd-ct-v4.ip.zstaticcdn.com:80"}},{"province":"海南","carriers":{"mobile":"hi-cm-v4.ip.zstaticcdn.com:80","unicom":"hi-cu-v4.ip.zstaticcdn.com:80","telecom":"hi-ct-v4.ip.zstaticcdn.com:80"}},{"province":"四川","carriers":{"mobile":"sc-cm-v4.ip.zstaticcdn.com:80","unicom":"sc-cu-v4.ip.zstaticcdn.com:80","telecom":"sc-ct-v4.ip.zstaticcdn.com:80"}},{"province":"贵州","carriers":{"mobile":"gz-cm-v4.ip.zstaticcdn.com:80","unicom":"gz-cu-v4.ip.zstaticcdn.com:80","telecom":"gz-ct-v4.ip.zstaticcdn.com:80"}},{"province":"云南","carriers":{"mobile":"yn-cm-v4.ip.zstaticcdn.com:80","unicom":"yn-cu-v4.ip.zstaticcdn.com:80","telecom":"yn-ct-v4.ip.zstaticcdn.com:80"}},{"province":"陕西","carriers":{"mobile":"sn-cm-v4.ip.zstaticcdn.com:80","unicom":"sn-cu-v4.ip.zstaticcdn.com:80","telecom":"sn-ct-v4.ip.zstaticcdn.com:80"}},{"province":"甘肃","carriers":{"mobile":"gs-cm-v4.ip.zstaticcdn.com:80","unicom":"gs-cu-v4.ip.zstaticcdn.com:80","telecom":"gs-ct-v4.ip.zstaticcdn.com:80"}},{"province":"青海","carriers":{"mobile":"qh-cm-v4.ip.zstaticcdn.com:80","unicom":"qh-cu-v4.ip.zstaticcdn.com:80","telecom":"qh-ct-v4.ip.zstaticcdn.com:80"}},{"province":"内蒙古","carriers":{"mobile":"nm-cm-v4.ip.zstaticcdn.com:80","unicom":"nm-cu-v4.ip.zstaticcdn.com:80","telecom":"nm-ct-v4.ip.zstaticcdn.com:80"}},{"province":"广西","carriers":{"mobile":"gx-cm-v4.ip.zstaticcdn.com:80","unicom":"gx-cu-v4.ip.zstaticcdn.com:80","telecom":"gx-ct-v4.ip.zstaticcdn.com:80"}},{"province":"西藏","carriers":{"mobile":"xz-cm-v4.ip.zstaticcdn.com:80","unicom":"xz-cu-v4.ip.zstaticcdn.com:80","telecom":"xz-ct-v4.ip.zstaticcdn.com:80"}},{"province":"宁夏","carriers":{"mobile":"nx-cm-v4.ip.zstaticcdn.com:80","unicom":"nx-cu-v4.ip.zstaticcdn.com:80","telecom":"nx-ct-v4.ip.zstaticcdn.com:80"}},{"province":"新疆","carriers":{"mobile":"xj-cm-v4.ip.zstaticcdn.com:80","unicom":"xj-cu-v4.ip.zstaticcdn.com:80","telecom":"xj-ct-v4.ip.zstaticcdn.com:80"}},{"province":"北京","carriers":{"mobile":"bj-cm-v4.ip.zstaticcdn.com:80","unicom":"bj-cu-v4.ip.zstaticcdn.com:80","telecom":"bj-ct-v4.ip.zstaticcdn.com:80"}},{"province":"天津","carriers":{"mobile":"tj-cm-v4.ip.zstaticcdn.com:80","unicom":"tj-cu-v4.ip.zstaticcdn.com:80","telecom":"tj-ct-v4.ip.zstaticcdn.com:80"}},{"province":"上海","carriers":{"mobile":"sh-cm-v4.ip.zstaticcdn.com:80","unicom":"sh-cu-v4.ip.zstaticcdn.com:80","telecom":"sh-ct-v4.ip.zstaticcdn.com:80"}},{"province":"重庆","carriers":{"mobile":"cq-cm-v4.ip.zstaticcdn.com:80","unicom":"cq-cu-v4.ip.zstaticcdn.com:80","telecom":"cq-ct-v4.ip.zstaticcdn.com:80"}}];

    const CARRIERS = [
        { key: 'telecom', label: '电信' },
        { key: 'unicom',  label: '联通' },
        { key: 'mobile',  label: '移动' }
    ];

    // 默认选中广东 / 上海 / 北京三网（沿用旧版预设，可随时清空）
    const DEFAULT_PROVINCES = ['广东', '上海', '北京'];
    const nodeKey = (province, carrier) => province + '|' + carrier;
    const selected = new Set();

    PROVINCE_NODES.forEach(n => {
        if (DEFAULT_PROVINCES.indexOf(n.province) !== -1) {
            CARRIERS.forEach(c => {
                if (n.carriers[c.key]) selected.add(nodeKey(n.province, c.key));
            });
        }
    });

    function injectUI() {
        if (document.getElementById('komari-batch-ping-btn')) return;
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

    function ensureStyle() {
        if (document.getElementById('komari-batch-style')) return;
        const style = document.createElement('style');
        style.id = 'komari-batch-style';
        style.textContent = `
            #komari-batch-modal * { box-sizing: border-box; }
            .komari-grid { display:grid; grid-template-columns:repeat(auto-fill,minmax(170px,1fr)); gap:8px;
                max-height:270px; overflow:auto; padding:2px; }
            .komari-prov { border:1px solid #e5e7eb; border-radius:8px; padding:8px; background:#f9fafb; }
            .komari-prov-title { font-size:12px; font-weight:700; color:#374151; margin-bottom:6px; }
            .komari-carrier { display:block; font-size:12px; color:#4b5563; padding:2px 0; cursor:pointer; }
            .komari-carrier input { margin-right:5px; vertical-align:-1px; }
            .komari-carrier:hover { color:#2563eb; }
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
            width: '680px', maxWidth: '94vw', maxHeight: '92vh', overflow: 'auto',
            boxShadow: '0 10px 25px rgba(0,0,0,0.2)'
        });

        box.innerHTML = `
            <h3 style="margin:0 0 6px 0;font-size:18px;">批量添加 Komari 延迟监测 · 省级节点</h3>
            <p style="margin:0 0 12px 0;font-size:12px;color:#6b7280;line-height:1.6;">
                节点来源：<a href="https://www.zstaticcdn.com/" target="_blank" rel="noopener" style="color:#2563eb;">Zstatic CDN</a>
                省级节点（共 ${PROVINCE_NODES.length * 3} 条）。勾选后自动生成导入清单，导入时自动关联全部服务器。
            </p>
            <div style="display:flex;gap:8px;align-items:center;flex-wrap:wrap;margin-bottom:10px;">
                <input id="komari-search" class="komari-input" placeholder="搜索省份…" style="flex:1;min-width:120px;">
                <button class="komari-btn" id="komari-sel-all">全选</button>
                <button class="komari-btn" id="komari-sel-none">清空</button>
                <button class="komari-btn" id="komari-sel-inv">反选</button>
                <label style="font-size:12px;color:#4b5563;">间隔
                    <input id="komari-interval" class="komari-input" type="number" min="1" value="60" style="width:60px;">
                    秒
                </label>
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
            PROVINCE_NODES.forEach(n => {
                CARRIERS.forEach(c => {
                    const ep = n.carriers[c.key];
                    if (!ep || !selected.has(nodeKey(n.province, c.key))) return;
                    lines.push(n.province + c.label + ',tcp,' + ep + ',' + sec);
                });
            });
            textarea.value = lines.join('\n');
            document.getElementById('komari-count').textContent = '已勾选 ' + selected.size + ' 个节点';
        }

        grid.addEventListener('change', e => {
            const el = e.target;
            if (!el || el.type !== 'checkbox' || !el.dataset.key) return;
            if (el.checked) selected.add(el.dataset.key);
            else selected.delete(el.dataset.key);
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
            logEl.innerHTML = '<span style="color:#dc2626;">请先勾选至少一个节点。</span>';
            return;
        }

        submitBtn.disabled = true;
        logEl.innerHTML = '正在获取服务器列表...<br>';

        try {
            const clientRes = await fetch('/api/admin/client/list');
            const clientData = await clientRes.json();
            const list = Array.isArray(clientData) ? clientData : (clientData.data || []);
            const clients = list.map(c => c.uuid).filter(Boolean);

            if (!clients.length) {
                logEl.innerHTML += '<span style="color:#dc2626;">未获取到任何服务器，请确认已登录后台且至少有一台在线/已添加节点。</span><br>';
                submitBtn.disabled = false;
                return;
            }

            logEl.innerHTML += '已获取 ' + clients.length + ' 台服务器，开始导入 ' + lines.length + ' 条任务...<br>';

            let ok = 0, fail = 0;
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
                    ok++;
                    logEl.innerHTML += '✅ 成功：' + name + ' (' + target + ')<br>';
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
