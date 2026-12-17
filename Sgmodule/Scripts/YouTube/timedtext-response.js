(() => {
  const UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36";
  const CACHE_PREFIX = "YTSubV3_";
  const CACHE_TTL = 7 * 24 * 3600 * 1000;
  const MAX_BATCH_TEXTS = 45;
  const MAX_BATCH_CHARS = 3500;
  const DEADLINE_MS = 6800;
  const MAX_CACHE_CHARS = 300000;

  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

  function unchanged() {
    try { $done({}); } catch (e) {}
  }

  function getParam(url, name) {
    const m = new RegExp("[?&]" + name + "=([^&#]*)").exec(url || "");
    if (!m) return null;
    try { return decodeURIComponent(m[1].replace(/\+/g, " ")); } catch (e) { return m[1]; }
  }

  function mapLang(lang) {
    if (!lang) return "zh-CN";
    const l = String(lang).trim().toLowerCase();
    if (l === "zh-hans" || l === "zh-cn" || l === "zh") return "zh-CN";
    if (l === "zh-hant" || l === "zh-tw" || l === "zh-hk") return "zh-TW";
    return String(lang).trim();
  }

  function safeKey(s) {
    return String(s || "").replace(/[^A-Za-z0-9_-]/g, "_").slice(0, 80);
  }

  function decodeEntities(s) {
    const named = { amp: "&", lt: "<", gt: ">", quot: '"', apos: "'", nbsp: " " };
    return String(s).replace(/&(#x?[0-9a-fA-F]+|[a-zA-Z]+);/g, (m, g) => {
      if (g[0] === "#") {
        try {
          const code = g[1] === "x" || g[1] === "X" ? parseInt(g.slice(2), 16) : parseInt(g.slice(1), 10);
          if (Number.isFinite(code) && code > 0) return String.fromCodePoint(code);
        } catch (e) {}
        return m;
      }
      return Object.prototype.hasOwnProperty.call(named, g) ? named[g] : m;
    });
  }

  function escapeXml(s) {
    return String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
  }

  function xmlInnerText(inner) {
    return decodeEntities(
      String(inner)
        .replace(/<br\s*\/?>/gi, " ")
        .replace(/<[^>]*>/g, "")
    ).replace(/\s+/g, " ").trim();
  }

  function jsonEventText(ev) {
    if (!ev || !Array.isArray(ev.segs)) return "";
    let s = "";
    for (const seg of ev.segs) if (seg && typeof seg.utf8 === "string") s += seg.utf8;
    return s.replace(/\s+/g, " ").trim();
  }

  function translateBatch(texts, tl, timeoutSec) {
    return new Promise((resolve, reject) => {
      const body = texts.map((t) => "q=" + encodeURIComponent(t)).join("&");
      const url = "https://translate.googleapis.com/translate_a/t?client=dict-chrome-ex&sl=auto&tl=" + encodeURIComponent(tl);
      try {
        $httpClient.post(
          {
            url: url,
            headers: {
              "Content-Type": "application/x-www-form-urlencoded; charset=UTF-8",
              "User-Agent": UA,
              Accept: "*/*",
              "Accept-Language": "en-US,en;q=0.9",
            },
            body: body,
            timeout: timeoutSec,
            "auto-redirect": false,
          },
          function (error, response, data) {
            if (error) return reject(new Error("network " + error));
            if (!response || Number(response.status) !== 200) return reject(new Error("HTTP " + (response && response.status)));
            try {
              const arr = JSON.parse(data);
              if (texts.length === 1 && Array.isArray(arr) && arr.length === 2 && typeof arr[0] === "string") {
                return resolve([arr[0]]);
              }
              if (!Array.isArray(arr) || arr.length !== texts.length) {
                return reject(new Error("bad count " + (Array.isArray(arr) ? arr.length : typeof arr)));
              }
              const out = arr.map((item) =>
                Array.isArray(item) ? (typeof item[0] === "string" ? item[0] : "") : typeof item === "string" ? item : ""
              );
              if (out.some((s) => typeof s !== "string" || !s)) return reject(new Error("empty translation"));
              resolve(out);
            } catch (e) {
              reject(e);
            }
          }
        );
      } catch (e) {
        reject(e);
      }
    });
  }

  function buildBatches(texts) {
    const batches = [];
    let cur = [];
    let chars = 0;
    for (const t of texts) {
      if (cur.length && (cur.length >= MAX_BATCH_TEXTS || chars + t.length > MAX_BATCH_CHARS)) {
        batches.push(cur);
        cur = [];
        chars = 0;
      }
      cur.push(t);
      chars += t.length;
    }
    if (cur.length) batches.push(cur);
    return batches;
  }

  async function translateAll(unique, tl) {
    const map = new Map();
    const batches = buildBatches(unique);
    const deadline = Date.now() + DEADLINE_MS;
    let next = 0;

    async function worker() {
      while (true) {
        const bi = next++;
        if (bi >= batches.length) return;
        if (Date.now() >= deadline) {
          console.log("YouTube captions: deadline reached, untranslated=" + (unique.length - map.size));
          return;
        }
        const batch = batches[bi];
        let ok = false;
        for (let attempt = 0; attempt < 2 && !ok; attempt++) {
          const remain = deadline - Date.now();
          if (remain < 800) break;
          try {
            const res = await translateBatch(batch, tl, Math.min(12, Math.max(2, Math.ceil(remain / 1000))));
            for (let i = 0; i < batch.length; i++) map.set(batch[i], res[i]);
            ok = true;
          } catch (e) {
            console.log("YouTube captions: batch " + bi + " failed: " + e);
            if (attempt === 0) await sleep(450);
          }
        }
      }
    }

    await Promise.all([worker(), worker()]);
    return map;
  }

  function collectXml(body) {
    const texts = [];
    let m;
    const reP = /<p\b[^>]*>([\s\S]*?)<\/p>/g;
    while ((m = reP.exec(body))) {
      const t = xmlInnerText(m[1]);
      if (t) texts.push(t);
    }
    if (!texts.length) {
      const reT = /<text\b[^>]*>([\s\S]*?)<\/text>/g;
      while ((m = reT.exec(body))) {
        const t = xmlInnerText(m[1]);
        if (t) texts.push(t);
      }
    }
    return texts;
  }

  function applyXml(body, map) {
    let changed = 0;
    let out = body.replace(/<p\b([^>]*)>([\s\S]*?)<\/p>/g, (m, attrs, inner) => {
      const raw = xmlInnerText(inner);
      const tr = map.get(raw);
      if (!tr) return m;
      changed++;
      return "<p" + attrs + ">" + escapeXml(tr) + "</p>";
    });
    if (!changed) {
      out = body.replace(/<text\b([^>]*)>([\s\S]*?)<\/text>/g, (m, attrs, inner) => {
        const raw = xmlInnerText(inner);
        const tr = map.get(raw);
        if (!tr) return m;
        changed++;
        return "<text" + attrs + ">" + escapeXml(tr) + "</text>";
      });
    }
    return { body: out, changed: changed > 0 };
  }

  function collectVtt(body) {
    const texts = [];
    for (const line of String(body).split(/\r?\n/)) {
      const s = line.trim();
      if (!s || /^WEBVTT/.test(s) || /^NOTE/.test(s) || s.includes("-->") || /^\d+$/.test(s)) continue;
      const t = decodeEntities(s.replace(/<[^>]*>/g, "")).replace(/\s+/g, " ").trim();
      if (t) texts.push(t);
    }
    return texts;
  }

  function applyVtt(body, map) {
    let changed = false;
    const out = String(body).split(/\r?\n/).map((line) => {
      const s = line.trim();
      if (!s || /^WEBVTT/.test(s) || /^NOTE/.test(s) || s.includes("-->") || /^\d+$/.test(s)) return line;
      const raw = decodeEntities(s.replace(/<[^>]*>/g, "")).replace(/\s+/g, " ").trim();
      const tr = map.get(raw);
      if (!tr) return line;
      changed = true;
      return tr;
    }).join("\n");
    return { body: out, changed };
  }

  (async () => {
    try {
      const body = $response && typeof $response.body === "string" ? $response.body : "";
      if (!body || Number($response.status) !== 200) return unchanged();

      const url = ($request && $request.url) || "";
      const target = getParam(url, "ytx") || getParam(url, "tlang");
      if (!target) return unchanged();
      const tl = mapLang(target);
      console.log("YouTube captions translate: target=" + target + " tl=" + tl);

      const videoId = getParam(url, "v") || "";
      const srcLang = getParam(url, "lang") || "";
      const kindParam = getParam(url, "kind") || "";
      const fmtParam = getParam(url, "format") || getParam(url, "fmt") || "";
      const cacheKey = CACHE_PREFIX + safeKey([videoId, tl, srcLang, kindParam, fmtParam].join("_"));
      if (videoId) {
        try {
          const cached = JSON.parse($persistentStore.read(cacheKey) || "null");
          if (cached && typeof cached.b === "string" && typeof cached.t === "number" && Date.now() - cached.t < CACHE_TTL) {
            console.log("YouTube captions: cache hit " + cacheKey);
            return $done({ body: cached.b });
          }
        } catch (e) {}
      }

      let kind = "";
      if (/^\s*\{/.test(body) && body.includes('"events"')) kind = "json3";
      else if (/<p\b[^>]*>/.test(body) || /<text\b[^>]*>/.test(body)) kind = "xml";
      else if (/^\s*WEBVTT/.test(body)) kind = "vtt";
      if (!kind) {
        console.log("YouTube captions: unsupported subtitle format");
        return unchanged();
      }

      let obj = null;
      let texts = [];
      if (kind === "json3") {
        try {
          obj = JSON.parse(body);
          if (!obj || !Array.isArray(obj.events)) return unchanged();
          for (const ev of obj.events) {
            const t = jsonEventText(ev);
            if (t) texts.push(t);
          }
        } catch (e) {
          return unchanged();
        }
      } else if (kind === "xml") {
        texts = collectXml(body);
      } else {
        texts = collectVtt(body);
      }

      const unique = Array.from(new Set(texts));
      if (!unique.length) return unchanged();
      console.log("YouTube captions: cues=" + texts.length + " unique=" + unique.length + " format=" + kind);

      const map = await translateAll(unique, tl);
      if (!map.size) {
        console.log("YouTube captions: no translation obtained");
        return unchanged();
      }

      let newBody = body;
      let changed = false;
      if (kind === "json3") {
        for (const ev of obj.events) {
          const raw = jsonEventText(ev);
          const tr = map.get(raw);
          if (tr) {
            ev.segs = [{ utf8: tr }];
            changed = true;
          }
        }
        if (changed) newBody = JSON.stringify(obj);
      } else if (kind === "xml") {
        const r = applyXml(body, map);
        newBody = r.body;
        changed = r.changed;
      } else {
        const r = applyVtt(body, map);
        newBody = r.body;
        changed = r.changed;
      }

      if (!changed) return unchanged();
      console.log("YouTube captions: translated " + map.size + "/" + unique.length + " lines");
      if (videoId && map.size === unique.length && newBody.length <= MAX_CACHE_CHARS) {
        try {
          $persistentStore.write(JSON.stringify({ t: Date.now(), b: newBody }), cacheKey);
        } catch (e) {}
      }
      $done({ body: newBody });
    } catch (e) {
      console.log("YouTube captions translate error: " + e);
      unchanged();
    }
  })();
})();
