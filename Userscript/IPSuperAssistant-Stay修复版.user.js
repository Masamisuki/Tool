// ==UserScript==
// @name         IPSuperAssistant (Stay 修复版)
// @namespace    http://tampermonkey.net/
// @version      1.1
// @description  IPSuper.com 专业模式扩展（Stay 修复版：补 @grant unsafeWindow，见下方说明）
// @author       IPSuper
// @homepage     https://ipsuper.com/
// @supportURL   https://ipsuper.com/contact
// @match        https://ipsuper.com/*
// @icon         https://ipsuper.com/apple-icon-76x76.png
// @license      GPL-3.0
// @grant        GM_xmlhttpRequest
// @grant        unsafeWindow
// @run-at       document-start
// @connect      *
// @connect      ipsuper.com
// @connect      primevideo.com
// @connect      openai.com
// @connect      chatgpt.com
// @connect      indazn.com
// @connect      bamgrid.com
// @connect      ip2location.com
// @connect      db-ip.com
// @connect      ipwhois.io
// @connect      ipdata.co
// @connect      ping0.cc
// @connect      ippure.com
// @connect      netflix.com
// @connect      reddit.com
// @connect      tiktok.com
// @connect      youtube.com
// ==/UserScript==

// 修复说明：
// 原版只声明了 @grant GM_xmlhttpRequest，没有声明 unsafeWindow。
// Stay 的源码里，脚本只有声明了 unsafeWindow 才会以页面模式注入；
// 否则走沙箱模式，而沙箱里 unsafeWindow 根本不存在，
// 脚本第一行就报 unsafeWindow 未定义，gmFetch 挂不上去，
// 网站检测不到插件，专业模式一直禁用、只能用简易模式。
// 油猴那边不声明也能用，所以原版在油猴上没问题。
// 这个版本补了 @grant unsafeWindow，并把赋值写成兼容两种写法，
// 同时去掉了 @downloadURL/@updateURL，避免 Stay 自动更新回原版。

(function() {
    'use strict';
    unsafeWindow.gmFetch = (typeof GM !== 'undefined' && GM.xmlHttpRequest) || GM_xmlhttpRequest;
})();
