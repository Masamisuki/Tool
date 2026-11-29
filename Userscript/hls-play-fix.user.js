// ==UserScript==
// @name         HLS 播放检测修复（Safari 原生）
// @namespace    http://tampermonkey.net/
// @version      1.0
// @description  当网站误判 Safari 不支持 HLS 时，纠正检测并用原生 video 播放页面中的 m3u8 流
// @author       Assistant
// @match        *://*/*
// @grant        none
// ==/UserScript==

(function () {
    'use strict';

    // Safari 原生支持 HLS，覆盖 canPlayType 让网站的检测通过
    const origCanPlay = HTMLMediaElement.prototype.canPlayType;
    HTMLMediaElement.prototype.canPlayType = function (type) {
        if (/mpegurl|m3u8|x-mpegurl/i.test(type)) return 'probably';
        return origCanPlay.call(this, type);
    };

    // 从页面里找出 m3u8 地址
    function findM3U8() {
        // 1) 标准 JSON-LD 里的 contentUrl
        const scripts = document.querySelectorAll('script[type="application/ld+json"]');
        for (const s of scripts) {
            try {
                const data = JSON.parse(s.textContent);
                const list = Array.isArray(data) ? data : [data];
                for (const item of list) {
                    for (const key of ['contentUrl', 'embedUrl', 'url']) {
                        const u = item && item[key];
                        if (typeof u === 'string' && /\.m3u8/i.test(u)) {
                            return u.replace(/&amp;/g, '&').split('?')[0];
                        }
                    }
                }
            } catch (e) { /* 忽略解析失败的 JSON-LD */ }
        }
        // 2) 页面源码里出现的 m3u8
        const html = document.documentElement.innerHTML;
        const m = html.match(/https?:\/\/[^"'\s<>]+\.m3u8[^"'\s<>]*/i);
        return m ? m[0].replace(/&amp;/g, '&').split('?')[0] : null;
    }

    // 用原生 video 接管播放
    function injectPlayer() {
        if (document.getElementById('hls-fix-video')) return;
        const url = findM3U8();
        if (!url) return;

        // 找到播放器容器：优先 .player-box，其次 video/iframe 的父节点
        let box = document.querySelector('.player-box');
        if (!box) {
            const anchor = document.querySelector('video, iframe');
            box = anchor && anchor.parentElement;
        }
        if (!box) return;

        // 隐藏网站自己弹的「不支持 HLS」提示
        document.querySelectorAll('div,section,p,span').forEach(el => {
            const txt = el.textContent || '';
            if (/不支持HLS|不支持.*(HLS|播放组件)|请更换.*Chrome/.test(txt) && el.children.length <= 2) {
                el.style.setProperty('display', 'none', 'important');
            }
        });

        const v = document.createElement('video');
        v.id = 'hls-fix-video';
        v.controls = true;
        v.autoplay = true;
        v.playsInline = true;
        v.setAttribute('webkit-playsinline', '');
        v.style.cssText = 'width:100%;height:100%;background:#000;object-fit:contain;';
        v.src = url;
        box.style.position = box.style.position || 'relative';
        box.prepend(v);
        console.log('[HLS Fix] 已注入原生播放器:', url);
    }

    // 页面结构可能异步渲染，定时重试
    setTimeout(injectPlayer, 1200);
    setInterval(injectPlayer, 4000);
})();
