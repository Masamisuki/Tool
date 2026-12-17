(() => {
  // Only rewrite requests that ask YouTube to translate captions (tlang=...).
  // YouTube (2026) answers any timedtext request containing tlang with a 429
  // "Sorry..." anti-bot page, regardless of cookies. We remove tlang and mark
  // the request with ytx=<target>, then translate the original captions locally.
  function getVals(url, name) {
    const re = new RegExp("[?&]" + name + "=([^&#]*)", "g");
    const out = [];
    let m;
    while ((m = re.exec(url))) out.push(m[1]);
    return out;
  }

  try {
    const raw = ($request && $request.url) || "";
    const tlangVals = getVals(raw, "tlang");
    if (!tlangVals.length) return $done({});

    const ytxVals = getVals(raw, "ytx");
    let target = tlangVals[tlangVals.length - 1];
    if (!target && ytxVals.length) target = ytxVals[0];
    try { target = decodeURIComponent(target.replace(/\+/g, " ")); } catch (e) {}
    if (!target) return $done({});

    let out = raw.replace(/([?&])(?:tlang|ytx)=[^&#]*/g, "$1");
    const hashIdx = out.indexOf("#");
    let base = hashIdx >= 0 ? out.slice(0, hashIdx) : out;
    const hash = hashIdx >= 0 ? out.slice(hashIdx) : "";
    base = base.replace(/\?&/g, "?").replace(/&{2,}/g, "&").replace(/[?&]+$/, "");
    const sep = base.includes("?") ? "&" : "?";
    const finalUrl = base + sep + "ytx=" + encodeURIComponent(target) + hash;
    console.log("YouTube timedtext request: tlang -> ytx (" + target + ")");
    $done({ url: finalUrl, headers: $request.headers });
  } catch (e) {
    console.log("YouTube timedtext request: " + e);
    try { $done({}); } catch (e2) {}
  }
})();
