// The L4 Notebook page: the person's side of a notebook that Claude also edits through MCP.
//
// Two independent choices, made at load:
//   where the notebook lives: ROOM (served at /n/<code> by our server: poll it once a second, save typing with the
//     version pin) or OFFLINE (opened from disk: the notebook is kept in this browser, and the person moves it to and
//     from Claude with "Copy for Claude" and "Paste from Claude");
//   who checks and draws: the page's own engine when it carries one (window.L4PageEngine, standalone build), else the
//     server (/api/view).
// Text from the server or from a paste is never markup, except the maps' SVG, which is sanitised before it is inserted.
"use strict";

const $ = (id) => document.getElementById(id);
async function api(name, args = {}) {
  const r = await fetch(`/api/${name}`, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify(args),
  });
  if (r.status === 429)
    throw Object.assign(new Error("the server asked us to slow down"), {
      status: 429,
    });
  const body = await r.json().catch(() => ({ error: `HTTP ${r.status}` }));
  if (r.status !== 200)
    throw Object.assign(new Error(body.error || `HTTP ${r.status}`), {
      status: r.status,
    });
  return body;
}

// ---------------------------------------------------------------- landing page
if (document.body.classList.contains("landing")) {
  $("start").addEventListener("click", async () => {
    try {
      const r = await api("new_notebook");
      if (r.isError) throw new Error(r.error);
      location.href = `/n/${r.notebook}`;
    } catch (e) {
      $("landing-error").textContent =
        `Could not start a notebook: ${e.message}`;
    }
  });
  $("open-form").addEventListener("submit", (ev) => {
    ev.preventDefault();
    const code = $("open-code").value.trim().toLowerCase();
    if (/^[a-z2-9]{4}-[a-z2-9]{4}-[a-z2-9]{4}$/.test(code))
      location.href = `/n/${code}`;
    else $("landing-error").textContent = "A code looks like abcd-efgh-jkmn.";
  });
}

// ---------------------------------------------------------------- notebook page
if (document.body.classList.contains("nb")) {
  const params = new URLSearchParams(location.search);
  const served =
    /^https?:$/.test(location.protocol) &&
    /^\/n(\/[a-z2-9-]+)?$/.test(location.pathname);
  const ROOM = served;
  const m = /^\/n\/([a-z2-9-]+)$/.exec(location.pathname);
  const code = ROOM && m ? m[1] : null;
  const nb = code ? { notebook: code } : {};
  const ENGINE = window.L4PageEngine
    ? window.L4PageEngine.create({
        timeoutMs: Number(params.get("engineTimeout")) || 20000,
      })
    : null;
  const OFFLINE_KEY = "l4-notebook-offline-v1";
  const MARK = /^-- %% cell ([A-Za-z0-9_-]{1,32})\s*$/;

  if (ROOM) {
    $("code").textContent = code || "(this computer)";
    $("tell").textContent = code
      ? `Tell Claude: "use notebook ${code}"`
      : "Claude reaches this notebook through the app on this computer";
    $("copy").addEventListener("click", () =>
      navigator.clipboard?.writeText(code || ""),
    );
    // Only a notebook on a server of many (it has a code) is deleted after a while; the one on the person's own computer is not.
    if (code) $("hosted-notice").hidden = false;
  } else {
    $("code").closest(".code-box").hidden = true;
    $("tell").textContent =
      "Working on this computer only. Move the notebook to and from Claude with the two buttons.";
  }

  // Download .l4 (ruled 2026-12-04): the person takes the notebook away as one plain file, the cells as they are on
  // this page (typing not yet saved included), in the same text "Copy for Claude" gives, so it can be pasted back.
  $("download").addEventListener("click", () => {
    const a = document.createElement("a");
    a.href = URL.createObjectURL(
      new Blob([notebookText()], { type: "text/plain;charset=utf-8" }),
    );
    a.download = code ? `l4-notebook-${code}.l4` : "l4-notebook.l4";
    document.body.appendChild(a);
    a.click();
    a.remove();
    setTimeout(() => URL.revokeObjectURL(a.href), 30_000);
  });

  const SAVE_MS = 700,
    POLL_MS = 1000,
    VIEW_MS = 350;
  let V = -1; // the newest notebook version whose cells this page has taken in (ROOM)
  let order = []; // cell ids in order
  const cells = new Map(); // id -> {id, el, ta, pre, text (as last known on the server), rev, dirty, timer, conflict}
  let saving = 0,
    lastError = null,
    pollBusy = false,
    nextLocalId = 1;

  const status = (s, cls = "") => {
    const el = $("status");
    el.textContent = s;
    el.className = "status " + cls;
  };
  const activity = (s) => {
    const el = $("activity");
    el.textContent = s;
    el.classList.remove("pulse");
    void el.offsetWidth;
    el.classList.add("pulse");
  };

  // ---- a light L4 highlighter, for reading only (the checker is the authority)
  const KW = new Set(
    (
      "GIVEN GIVETH DECIDE MEANS IF THEN ELSE AND OR NOT IS A AN THE DECLARE HAS ONE OF WHERE CONSIDER WHEN " +
      "OTHERWISE BRANCH LIST MAYBE JUST NOTHING PARTY MUST MAY SHANT WITHIN HENCE LEST BREACH BY BECAUSE FULFILLED IMPORT AT " +
      "LEAST MOST GREATER LESS THAN EQUALS PLUS MINUS TIMES DIVIDED MODULO TRUE FALSE REFUSE DOES WITH PROVIDED LET IN " +
      "NUMBER STRING BOOLEAN DATE"
    ).split(" "),
  );
  const esc = (s) =>
    s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
  function highlight(src) {
    return (
      src
        .split("\n")
        .map((line) => {
          let out = "",
            i = 0;
          const re =
            /(--.*$)|(`[^`]*`?)|("(?:[^"\\]|\\.)*"?)|(#[A-Z]+)|(\b\d+(?:\.\d+)?%?)|([A-Za-z_][A-Za-z0-9_']*)/g;
          let mm;
          while ((mm = re.exec(line))) {
            out += esc(line.slice(i, mm.index));
            i = re.lastIndex;
            const [t] = mm;
            if (mm[1]) out += `<span class="h-c">${esc(t)}</span>`;
            else if (mm[2]) out += `<span class="h-n">${esc(t)}</span>`;
            else if (mm[3]) out += `<span class="h-s">${esc(t)}</span>`;
            else if (mm[4]) out += `<span class="h-d">${esc(t)}</span>`;
            else if (mm[5]) out += `<span class="h-num">${esc(t)}</span>`;
            else
              out += KW.has(t) ? `<span class="h-k">${esc(t)}</span>` : esc(t);
          }
          return out + esc(line.slice(i));
        })
        .join("\n") + "\n"
    );
  }

  // ---- cells
  function makeCell(id) {
    const el = document.createElement("div");
    el.className = "cell";
    el.dataset.id = id;
    el.innerHTML =
      '<div class="cell-head"><span class="cell-id"></span><span class="cell-note"></span>' +
      '<span class="cell-tools"><button type="button" class="ins">+ below</button><button type="button" class="del">delete</button></span></div>' +
      '<div class="ed"><pre aria-hidden="true"></pre><textarea spellcheck="false" autocapitalize="off" autocomplete="off"></textarea></div>' +
      '<div class="conflict" hidden></div><ul class="diags"></ul>';
    el.querySelector(".cell-id").textContent = id;
    const c = {
      id,
      el,
      ta: el.querySelector("textarea"),
      pre: el.querySelector("pre"),
      text: "",
      rev: 0,
      dirty: false,
      timer: null,
      conflict: null,
      inflight: null,
    };
    c.ta.setAttribute("aria-label", `L4 cell ${id}`);
    c.ta.addEventListener("input", () => {
      paint(c);
      viewSoon();
      if (!ROOM) {
        saveOfflineSoon();
        return;
      }
      c.dirty = true;
      status("editing…");
      clearTimeout(c.timer);
      c.timer = setTimeout(() => save(c), SAVE_MS);
    });
    c.ta.addEventListener("blur", () => {
      if (ROOM && c.dirty) {
        clearTimeout(c.timer);
        save(c);
      }
    });
    if (ROOM)
      for (const ev of ["keyup", "click", "focus"])
        c.ta.addEventListener(ev, () => selectionSoon(c));
    el.querySelector(".ins").addEventListener("click", () =>
      structural([{ op: "insert", after: id, text: "" }]),
    );
    el.querySelector(".del").addEventListener("click", () => {
      if (c.ta.value.trim() && !confirmDelete(c)) return;
      structural([{ op: "delete", cell: id }]);
    });
    cells.set(id, c);
    return c;
  }
  // A delete needs a second press within 3 s when the cell has text (no browser dialog: they block the page).
  function confirmDelete(c) {
    const b = c.el.querySelector(".del");
    if (b.dataset.armed) return true;
    b.dataset.armed = "1";
    b.textContent = "press again to delete";
    setTimeout(() => {
      delete b.dataset.armed;
      b.textContent = "delete";
    }, 3000);
    return false;
  }
  function paint(c) {
    c.pre.innerHTML = highlight(c.ta.value);
    c.ta.style.height = "auto";
    c.ta.style.height = Math.max(c.ta.scrollHeight, 44) + "px";
  }
  function setText(c, text) {
    if (c.ta.value === text) return;
    const focused = document.activeElement === c.ta;
    const { selectionStart: a, selectionEnd: b } = c.ta;
    c.ta.value = text;
    if (focused) {
      const n = text.length;
      c.ta.setSelectionRange(Math.min(a, n), Math.min(b, n));
    }
    paint(c);
  }
  function flash(c, who) {
    c.el.classList.remove("flash");
    void c.el.offsetWidth;
    c.el.classList.add("flash");
    c.el.querySelector(".cell-note").textContent = `changed by ${who}`;
    setTimeout(() => {
      c.el.querySelector(".cell-note").textContent = "";
    }, 6000);
  }
  function layoutCells() {
    const box = $("cells");
    for (const id of order) box.appendChild(cells.get(id).el);
    for (const [id, c] of cells)
      if (!order.includes(id)) {
        c.el.remove();
        cells.delete(id);
      }
  }
  const currentCells = () =>
    order.map((id) => ({ id, text: cells.get(id).ta.value }));

  // ---- ROOM: taking in the server's notebook
  function takeIn(nbState) {
    const lastOther = [...(nbState.recent || [])]
      .reverse()
      .find((h) => h.version > V && h.actor !== "page");
    order = nbState.cells.map((x) => x.id);
    for (const sc of nbState.cells) {
      let c = cells.get(sc.id);
      const fresh = !c;
      if (fresh) c = makeCell(sc.id);
      if (c.conflict) {
        c.rev = Math.max(c.rev, sc.rev);
        continue;
      }
      if (c.dirty) {
        // The server may already hold the text this page is still saving (a poll's reply can overtake the save's reply):
        // that is our own edit, not a collision.
        if (c.inflight != null && sc.text === c.inflight) {
          c.text = sc.text;
          c.rev = sc.rev;
          if (c.ta.value === sc.text) c.dirty = false;
          continue;
        }
        // The person is typing in a cell that someone else changed: keep their words, and ask.
        if (sc.rev > c.rev && sc.text !== c.text)
          showConflict(
            c,
            sc.text,
            sc.rev,
            "Claude changed this cell while you were typing.",
          );
        continue;
      }
      if (sc.text !== c.ta.value) {
        setText(c, sc.text);
        if (V >= 0 && lastOther) flash(c, lastOther.actor);
      }
      c.text = sc.text;
      c.rev = sc.rev;
    }
    for (const [id, c] of cells)
      if (!order.includes(id) && c.dirty) {
        order.push(id); // keep it on screen until the person decides
        showConflict(
          c,
          null,
          nbState.version,
          "Claude deleted this cell while you were typing.",
        );
      }
    layoutCells();
    for (const c of cells.values()) paint(c);
    if (lastOther && V >= 0) {
      const lag = Date.now() - Date.parse(lastOther.at);
      activity(
        `${lastOther.actor === "claude" ? "Claude" : lastOther.actor} made version ${lastOther.version}; it reached this page ${(lag / 1000).toFixed(1)} s later`,
      );
    }
    const changed = nbState.version !== V;
    V = nbState.version;
    if (changed) viewSoon(0);
  }

  function showConflict(c, serverText, rev, why) {
    c.conflict = { serverText, rev };
    const box = c.el.querySelector(".conflict");
    box.hidden = false;
    box.textContent = "";
    const p = document.createElement("p");
    p.textContent =
      why + " Your text is kept in the cell above; nothing is lost yet.";
    box.appendChild(p);
    if (serverText != null) {
      const pre = document.createElement("pre");
      pre.textContent = serverText;
      box.appendChild(pre);
    }
    const mine = document.createElement("button");
    mine.type = "button";
    mine.textContent = "Keep mine";
    const theirs = document.createElement("button");
    theirs.type = "button";
    theirs.textContent = serverText == null ? "Let it go" : "Use Claude's";
    box.append(mine, theirs);
    mine.addEventListener("click", async () => {
      const r = await api("read", nb);
      const exists = r.cells.some((x) => x.id === c.id);
      const ops = exists
        ? [{ op: "replace", cell: c.id, text: c.ta.value }]
        : [
            {
              op: "insert",
              after: r.cells[r.cells.length - 1].id,
              id: c.id + "b",
              text: c.ta.value,
            },
          ];
      clearConflict(c);
      await send(c, r.version, ops);
    });
    theirs.addEventListener("click", () => {
      clearConflict(c);
      c.dirty = false;
      if (serverText == null) {
        c.el.remove();
        cells.delete(c.id);
        order = order.filter((x) => x !== c.id);
      } else {
        setText(c, serverText);
        c.text = serverText;
        c.rev = rev;
      }
      status(`in step · version ${V}`, "ok");
      viewSoon();
    });
    status("your edit and Claude's collided: choose in the cell", "warn");
  }
  function clearConflict(c) {
    c.conflict = null;
    const box = c.el.querySelector(".conflict");
    box.hidden = true;
    box.textContent = "";
  }

  // ---- ROOM: saving the person's edits. The pin is the version at which this cell was last known.
  async function save(c) {
    if (c.dirty && !c.conflict)
      await send(c, c.rev, [{ op: "replace", cell: c.id, text: c.ta.value }]);
  }
  async function send(c, base, ops) {
    const sent = c.ta.value;
    c.inflight = sent;
    saving++;
    status("saving…");
    try {
      const r = await api("edit", { ...nb, base_version: base, ops });
      if (r.ok) {
        if (c.ta.value === sent) c.dirty = false;
        c.text = sent;
        c.rev = r.version;
        if (r.version === V + 1) V = r.version; // nothing else happened in between; otherwise the next poll catches up
        status(`saved · version ${r.version}`, "ok");
      } else if (r.conflict) {
        const cur = r.current?.cells?.find((x) => x.id === c.id);
        showConflict(
          c,
          cur ? cur.text : null,
          r.current?.version ?? V,
          cur
            ? "Claude changed this cell while you were typing."
            : "Claude deleted this cell while you were typing.",
        );
      } else {
        status(`not saved: ${r.error || r.message}`, "err");
      }
    } catch (e) {
      status(`not saved (${e.message}); will retry`, "err");
      c.timer = setTimeout(() => save(c), 3000);
    } finally {
      saving--;
      if (c.inflight === sent) c.inflight = null;
    }
  }
  async function structural(ops) {
    if (!ROOM) {
      offlineStructural(ops);
      return;
    }
    try {
      const r = await api("edit", { ...nb, base_version: Math.max(V, 0), ops });
      if (!r.ok)
        status(
          r.conflict
            ? "the notebook changed; try again"
            : `not done: ${r.error || r.message}`,
          "warn",
        );
      await poll();
    } catch (e) {
      status(`not done: ${e.message}`, "err");
    }
  }

  // ---- ROOM: where the person is working (Claude can read it)
  let selTimer = null;
  function selectionSoon(c) {
    clearTimeout(selTimer);
    selTimer = setTimeout(() => {
      const before = c.ta.value.slice(0, c.ta.selectionStart),
        upto = c.ta.value.slice(0, c.ta.selectionEnd);
      api("set_selection", {
        ...nb,
        cell: c.id,
        line_from: before.split("\n").length,
        line_to: upto.split("\n").length,
      }).catch(() => {});
    }, 1200);
  }

  // ---- OFFLINE: the notebook kept in this browser, moved to and from Claude by hand
  function freshId() {
    let id;
    do {
      id = `c${nextLocalId++}`;
    } while (cells.has(id));
    return id;
  }
  function setOfflineCells(list) {
    for (const c of cells.values()) c.el.remove();
    cells.clear();
    order = [];
    for (const x of list) {
      const c = makeCell(x.id);
      setText(c, x.text);
      order.push(x.id);
    }
    layoutCells();
    for (const c of cells.values()) paint(c);
    saveOffline();
    viewSoon(0);
  }
  let offTimer = null;
  const saveOfflineSoon = () => {
    clearTimeout(offTimer);
    offTimer = setTimeout(saveOffline, 400);
  };
  function saveOffline() {
    try {
      localStorage.setItem(OFFLINE_KEY, JSON.stringify(currentCells()));
    } catch {
      /* private mode: nothing kept */
    }
    status("kept in this browser · not connected to Claude", "warn");
  }
  function offlineStructural(ops) {
    const list = currentCells();
    for (const o of ops) {
      if (o.op === "insert") {
        const at =
          o.after == null ? 0 : list.findIndex((x) => x.id === o.after) + 1;
        list.splice(at, 0, { id: freshId(), text: o.text || "" });
      }
      if (o.op === "delete" && list.length > 1)
        list.splice(
          list.findIndex((x) => x.id === o.cell),
          1,
        );
    }
    setOfflineCells(list);
  }
  /** The notebook as text for Claude: one L4 block, cells marked with "-- %% cell <id>" lines (comments, so it still checks). */
  function notebookText() {
    return (
      currentCells()
        .map((c) => `-- %% cell ${c.id}\n${c.text.replace(/\s+$/, "")}`)
        .join("\n\n") + "\n"
    );
  }
  /** Back from Claude: the last ```l4 block (or any fenced block, or the whole paste), split at the cell marks. */
  function parsePaste(raw) {
    const blocks = [...raw.matchAll(/```[^\n]*\n([\s\S]*?)```/g)];
    const l4 = [...raw.matchAll(/```l4[^\n]*\n([\s\S]*?)```/g)];
    const text = (
      l4.length
        ? l4[l4.length - 1][1]
        : blocks.length
          ? blocks[blocks.length - 1][1]
          : raw
    ).replace(/\r\n/g, "\n");
    const list = [];
    let cur = null;
    for (const line of text.split("\n")) {
      const mk = MARK.exec(line);
      if (mk) {
        cur = { id: mk[1], lines: [] };
        list.push(cur);
        continue;
      }
      if (!cur) {
        if (!line.trim()) continue;
        cur = { id: "c1", lines: [] };
        list.push(cur);
      }
      cur.lines.push(line);
    }
    const seen = new Set();
    return list
      .map((x) => {
        let id = x.id;
        while (seen.has(id)) id += "b";
        seen.add(id);
        return { id, text: x.lines.join("\n").replace(/^\n+|\s+$/g, "") };
      })
      .filter((x, _i, a) => x.text || a.length === 1);
  }
  function offlineUi() {
    const bar = document.createElement("div");
    bar.className = "offline-bar";
    bar.innerHTML =
      '<button type="button" id="copy-out">Copy for Claude</button> <button type="button" id="paste-in">Paste from Claude</button>' +
      '<div id="xfer" class="xfer" hidden><p id="xfer-help"></p><textarea id="xfer-text" spellcheck="false"></textarea>' +
      '<div><button type="button" id="xfer-use">Use this</button> <button type="button" id="xfer-close">Close</button></div></div>';
    $("cells").before(bar);
    const show = (help, text, use) => {
      $("xfer").hidden = false;
      $("xfer-help").textContent = help;
      $("xfer-text").value = text;
      $("xfer-use").hidden = !use;
      $("xfer-text").focus();
      $("xfer-text").select();
    };
    $("copy-out").addEventListener("click", async () => {
      const msg =
        'Here is my L4 Notebook. Cells start at lines "-- %% cell <id>"; keep those lines, and give me back the whole notebook as one l4 block.\n\n```l4\n' +
        notebookText() +
        "```\n";
      // Show the text first, so it is there even if the clipboard refuses; then try the clipboard.
      show("Copy this, and paste it into your chat with Claude.", msg, false);
      try {
        await navigator.clipboard.writeText(msg);
        $("xfer-help").textContent =
          "Copied. Paste it into your chat with Claude. (It is also below, if you need it.)";
      } catch {
        /* the box is the fallback */
      }
    });
    $("paste-in").addEventListener("click", () =>
      show(
        'Paste Claude\'s whole reply here, then press "Use this". The notebook is replaced by the L4 in it.',
        "",
        true,
      ),
    );
    $("xfer-close").addEventListener("click", () => {
      $("xfer").hidden = true;
    });
    $("xfer-use").addEventListener("click", () => {
      const list = parsePaste($("xfer-text").value);
      if (!list.length || !list.some((x) => x.text)) {
        $("xfer-help").textContent = "No L4 found in that text.";
        return;
      }
      setOfflineCells(list);
      $("xfer").hidden = true;
      for (const c of cells.values()) flash(c, "your paste");
      activity(
        `Took in ${list.length} cell${list.length === 1 ? "" : "s"} from the paste.`,
      );
    });
  }

  // ---- the right-hand side: maps, results, problems
  function sanitizeSvg(svgText) {
    const doc = new DOMParser().parseFromString(svgText, "image/svg+xml");
    const svg = doc.documentElement;
    if (!svg || svg.nodeName !== "svg") return null;
    for (const bad of svg.querySelectorAll(
      "script, foreignObject, iframe, object, embed",
    ))
      bad.remove();
    for (const el of [svg, ...svg.querySelectorAll("*")])
      for (const a of [...el.attributes]) {
        if (
          /^on/i.test(a.name) ||
          /^\s*javascript:/i.test(a.value) ||
          (/href$/i.test(a.name) && !a.value.startsWith("#"))
        )
          el.removeAttribute(a.name);
      }
    return document.importNode(svg, true);
  }
  const plain = (name) => String(name).replaceAll("`", "");
  const muted = (box, text) => {
    const p = document.createElement("p");
    p.className = "muted";
    p.textContent = text;
    box.appendChild(p);
  };
  // A map is drawn at the renderer's own size, so its words stay readable (about 14 px). Scaled down to the panel, the map
  // of one real section (Singapore's Protection from Harassment Act, s 3) had words 2 px high. A wide map scrolls sideways
  // in its panel, keeping its place when the map is redrawn. Clicking the map (or "Enlarge") shows it across the whole
  // window like a photo in a gallery, first fitted to the window (where a long section's words are again too small to
  // read); the scroll wheel, a trackpad's two-finger scroll and a pinch zoom about the pointer, and dragging moves it.
  function sizeMap(svg, scale) {
    const vb = svg.viewBox?.baseVal;
    if (!vb || !vb.width || !vb.height) return;
    svg.style.width = `${vb.width * scale}px`;
    svg.style.height = `${vb.height * scale}px`;
  }
  function fitScale(svg, box) {
    const vb = svg.viewBox?.baseVal,
      cs = getComputedStyle(box);
    if (!vb || !vb.width || !vb.height) return 1;
    const w =
        box.clientWidth -
        parseFloat(cs.paddingLeft) -
        parseFloat(cs.paddingRight),
      h =
        box.clientHeight -
        parseFloat(cs.paddingTop) -
        parseFloat(cs.paddingBottom);
    return Math.min(1, w / vb.width, h / vb.height);
  }
  const showHint = (fig) => {
    const box = fig.querySelector(".map-scroll"),
      hint = fig.querySelector(".map-hint");
    if (box && hint && !fig.closest("#processes"))
      hint.hidden = box.scrollWidth <= box.clientWidth + 1;
  };
  addEventListener("resize", () => {
    for (const fig of $("maps").querySelectorAll(".map")) showHint(fig);
    // The process graphs are fitted to the panel's width, so they follow it.
    for (const fig of $("processes").querySelectorAll(".map")) {
      const svg = fig.querySelector(".map-scroll svg");
      if (!svg) continue;
      sizeMap(svg, panelScale(svg));
      const hint = fig.querySelector(".map-hint");
      if (hint) hint.hidden = panelScale(svg) >= 0.999;
    }
  });
  /** The scale that fits an SVG to the width of the right-hand panel, never above its own size. */
  const panelScale = (svg) => {
    const vb = svg.viewBox?.baseVal,
      w = $("processes").clientWidth;
    return vb && vb.width && w ? Math.min(1, w / vb.width) : 1;
  };
  // Zoom runs from 400% (a box's words about 56 px) down to 10%, or lower if that is what fits the whole map in the window.
  const ZOOMS = [
      0.1, 0.15, 0.2, 0.25, 0.33, 0.5, 0.67, 0.8, 1, 1.25, 1.5, 2, 3, 4,
    ],
    MAX_ZOOM = ZOOMS.at(-1);
  let viewing = null,
    viewScale = 1;
  const viewBody = $("map-view-body"),
    viewDlg = $("map-view");
  const viewSvg = () => viewBody.querySelector("svg");
  const minZoom = () => {
    const svg = viewSvg();
    return Math.min(ZOOMS[0], svg ? fitScale(svg, viewBody) : 1);
  };
  function applyZoom() {
    const svg = viewSvg();
    if (svg) sizeMap(svg, viewScale);
    $("map-view-zoom").textContent = `${Math.round(viewScale * 100)}%`;
  }
  /** Zoom to `next`, keeping the point of the map under (x, y) where it is (as far as the scroll range allows). */
  function zoomAt(next, x, y) {
    const svg = viewSvg();
    if (!svg) return;
    next = Math.max(minZoom(), Math.min(MAX_ZOOM, next));
    if (Math.abs(next - viewScale) < 1e-4) return;
    const a = svg.getBoundingClientRect(),
      fx = (x - a.left) / a.width,
      fy = (y - a.top) / a.height;
    viewScale = next;
    applyZoom();
    const b = svg.getBoundingClientRect();
    viewBody.scrollLeft += b.left + fx * b.width - x;
    viewBody.scrollTop += b.top + fy * b.height - y;
  }
  const zoomAtCentre = (next) => {
    const r = viewBody.getBoundingClientRect();
    zoomAt(next, r.left + r.width / 2, r.top + r.height / 2);
  };
  const fitView = () => {
    const svg = viewSvg();
    if (svg) {
      viewScale = fitScale(svg, viewBody);
      applyZoom();
      viewBody.scrollLeft = 0;
      viewBody.scrollTop = 0;
    }
  };
  function showInView(svgText, name, fit) {
    const left = viewBody.scrollLeft,
      top = viewBody.scrollTop;
    viewBody.textContent = "";
    $("map-view-title").textContent = plain(name);
    $("map-view-reset").hidden = !whatIf.has(name);
    const node = svgText ? sanitizeSvg(svgText) : null;
    if (!node) {
      muted(viewBody, "This rule has no map now.");
      return;
    }
    viewBody.appendChild(node);
    if (fit) fitView();
    else {
      applyZoom();
      viewBody.scrollLeft = left;
      viewBody.scrollTop = top;
    } // a redraw keeps the zoom and place
  }
  // A process graph has no boxes to try, so its window does not say so.
  const helpEl = document.querySelector(".map-view-help"),
    HELP_MAP = helpEl.textContent,
    HELP_GRAPH = "Scroll or pinch to zoom, drag to move.";
  function openView(mp) {
    viewing = mp.function;
    helpEl.textContent = mp.process ? HELP_GRAPH : HELP_MAP;
    if (!viewDlg.open) viewDlg.showModal();
    showInView(svgFor(mp), mp.function, true);
  }
  $("map-view-out").addEventListener("click", () =>
    zoomAtCentre(
      [...ZOOMS].reverse().find((z) => z < viewScale - 0.001) ?? minZoom(),
    ),
  );
  $("map-view-in").addEventListener("click", () =>
    zoomAtCentre(ZOOMS.find((z) => z > viewScale + 0.001) ?? MAX_ZOOM),
  );
  $("map-view-fit").addEventListener("click", fitView);
  $("map-view-close").addEventListener("click", () => viewDlg.close());
  $("map-view-reset").addEventListener("click", () => {
    if (viewing !== null) {
      whatIf.delete(viewing);
      redrawMap(viewing);
    }
  });
  viewDlg.addEventListener("close", () => {
    viewing = null;
  });
  // The wheel zooms, as in a photo viewer: a mouse wheel, a trackpad's two-finger scroll, and a pinch (which browsers send as
  // a wheel event with ctrlKey, about exp(-deltaY / 100) per event, hence 0.01). A mouse wheel notch (deltaY about 100) is
  // about 16%. A mostly sideways two-finger swipe moves the map sideways instead.
  viewBody.addEventListener(
    "wheel",
    (e) => {
      e.preventDefault();
      const unit =
          e.deltaMode === 1
            ? 16
            : e.deltaMode === 2
              ? viewBody.clientHeight
              : 1,
        dx = e.deltaX * unit,
        dy = e.deltaY * unit;
      if (!e.ctrlKey && Math.abs(dx) > Math.abs(dy)) {
        viewBody.scrollLeft += dx;
        return;
      }
      zoomAt(
        viewScale *
          Math.exp(
            -Math.max(-300, Math.min(300, dy)) * (e.ctrlKey ? 0.01 : 0.0015),
          ),
        e.clientX,
        e.clientY,
      );
    },
    { passive: false },
  );
  // Safari sends a trackpad pinch as gesture events, not as ctrl-wheel.
  let gestureFrom = 1;
  viewBody.addEventListener("gesturestart", (e) => {
    e.preventDefault();
    gestureFrom = viewScale;
  });
  viewBody.addEventListener("gesturechange", (e) => {
    e.preventDefault();
    zoomAt(gestureFrom * e.scale, e.clientX, e.clientY);
  });
  // Drag with the mouse to move the map (a touch screen scrolls it natively). A press becomes a drag only once it has moved
  // more than 4 px, and only then is the pointer captured: a press that does not move is a click, and a click on a box
  // tries a value (below), so it must still reach the box.
  let press = null,
    dragged = false;
  const onOwnScrollbar = (e) => {
    const r = viewBody.getBoundingClientRect();
    return (
      e.target === viewBody &&
      (e.clientX - r.left >= viewBody.clientLeft + viewBody.clientWidth ||
        e.clientY - r.top >= viewBody.clientTop + viewBody.clientHeight)
    );
  };
  viewBody.addEventListener("pointerdown", (e) => {
    if (e.button !== 0 || e.pointerType === "touch" || onOwnScrollbar(e))
      return; // a classic scrollbar's thumb drags as usual
    press = {
      x: e.clientX,
      y: e.clientY,
      left: viewBody.scrollLeft,
      top: viewBody.scrollTop,
      id: e.pointerId,
    };
    dragged = false;
    e.preventDefault(); // no text selection while dragging
  });
  viewBody.addEventListener("pointermove", (e) => {
    if (!press) return;
    const dx = e.clientX - press.x,
      dy = e.clientY - press.y;
    if (!dragged && Math.hypot(dx, dy) > 4) {
      dragged = true;
      viewBody.setPointerCapture(press.id);
      viewBody.classList.add("dragging");
    }
    if (dragged) {
      viewBody.scrollLeft = press.left - dx;
      viewBody.scrollTop = press.top - dy;
    }
  });
  const endPress = () => {
    press = null;
    viewBody.classList.remove("dragging");
  };
  viewBody.addEventListener("pointerup", endPress);
  viewBody.addEventListener("pointercancel", endPress);
  viewBody.addEventListener("click", (e) => {
    if (dragged || viewing === null) return;
    const box = e.target.closest?.("[data-value]"),
      mp = shown.get(viewing);
    if (box && mp) tryBox(mp, Number(box.dataset.value));
  });
  // A click on the dark backdrop around the window closes it; a drag that merely ends there does not.
  const onBackdrop = (e) => {
    const r = viewDlg.getBoundingClientRect();
    return (
      e.target === viewDlg &&
      (e.clientX < r.left ||
        e.clientX > r.right ||
        e.clientY < r.top ||
        e.clientY > r.bottom)
    );
  };
  let downOnBackdrop = false;
  viewDlg.addEventListener("pointerdown", (e) => {
    downOnBackdrop = onBackdrop(e);
  });
  viewDlg.addEventListener("click", (e) => {
    if (downOnBackdrop && onBackdrop(e)) viewDlg.close();
    downOnBackdrop = false;
  });
  // What-if values: clicking a box cycles it unknown -> true -> false -> unknown, and the map is redrawn with the current
  // flowing through it, so the person can close the circuit. Every map is drawn with the current on from the first draw
  // (all boxes unknown), so a click changes values and never the look. The values live in this page only: they are not
  // saved in the notebook and Claude does not see them. Reset sets every box back to unknown. A value survives a redraw only
  // where the box at that position still has the same words. Needs the page that carries the engine and the renderer
  // (window.L4Ladder, with each map's funDecl); without them a click on a box just opens the map full-window.
  const whatIf = new Map(); // function name -> Map(node id -> {label, value})
  const NEXT_VALUE = { UnknownV: "TrueV", TrueV: "FalseV", FalseV: "UnknownV" };
  const shown = new Map(); // function name -> the map as last drawn ({function, cell, svg, error, funDecl})
  const canTry = (mp) =>
    !!(mp && mp.funDecl && window.L4Ladder && window.L4Ladder.labels);
  function keepMatchingValues(mp) {
    const w = whatIf.get(mp.function);
    if (!w) return;
    if (!canTry(mp)) {
      whatIf.delete(mp.function);
      return;
    }
    const now = new Map(window.L4Ladder.labels(mp.funDecl));
    for (const [id, x] of w) if (now.get(id) !== x.label) w.delete(id);
    if (!w.size) whatIf.delete(mp.function);
  }
  function svgFor(mp) {
    const w = whatIf.get(mp.function);
    if (!w || !canTry(mp)) return mp.svg;
    try {
      return window.L4Ladder.render(mp.funDecl, {
        showCurrent: true,
        valuation: [...w].map(([id, x]) => [id, x.value]),
      });
    } catch {
      return mp.svg;
    }
  }
  function tryBox(mp, id) {
    if (!canTry(mp)) return false;
    const label = new Map(window.L4Ladder.labels(mp.funDecl)).get(id);
    if (label === undefined) return false;
    let w = whatIf.get(mp.function);
    if (!w) whatIf.set(mp.function, (w = new Map()));
    const value = NEXT_VALUE[w.get(id)?.value ?? "UnknownV"];
    if (value === "UnknownV") w.delete(id);
    else w.set(id, { label, value });
    if (!w.size) whatIf.delete(mp.function);
    redrawMap(mp.function);
    return true;
  }
  function figureFor(mp) {
    const fig = document.createElement("figure");
    fig.className = "map";
    fig.dataset.fn = mp.function;
    const cap = document.createElement("figcaption");
    const title = document.createElement("span");
    title.textContent =
      plain(mp.function) + (mp.cell ? `  (cell ${mp.cell})` : "");
    cap.appendChild(title);
    if (mp.process && mp.engine) {
      // The graph is drawn by a different L4 build from the one that checks the notebook: say which.
      const eng = document.createElement("span");
      eng.className = "map-engine small";
      eng.textContent = `engine build ${mp.engine}`;
      eng.title =
        "The L4 build that drew this graph. It is not the build that checks this notebook.";
      cap.appendChild(eng);
    }
    fig.appendChild(cap);
    if (mp.pending) {
      muted(fig, "Drawing…");
      return fig;
    }
    const svgText = svgFor(mp),
      node = svgText ? sanitizeSvg(svgText) : null;
    if (node) {
      if (whatIf.has(mp.function)) {
        const reset = document.createElement("button");
        reset.type = "button";
        reset.className = "map-reset";
        reset.textContent = "Reset values";
        reset.title =
          "Set every box back to unknown. The values you tried are only in this page: they are not saved and Claude does not see them.";
        reset.addEventListener("click", () => {
          whatIf.delete(mp.function);
          redrawMap(mp.function);
        });
        cap.appendChild(reset);
      }
      const big = document.createElement("button");
      big.type = "button";
      big.className = "map-big";
      big.textContent = "Enlarge";
      big.addEventListener("click", () => openView(mp));
      cap.appendChild(big);
      const box = document.createElement("div");
      box.className = "map-scroll";
      box.appendChild(node);
      fig.appendChild(box);
      // A process graph is often thousands of pixels wide (one of 29 states: 3,000 by 2,500), so a 1:1 window onto it would show
      // a corner of white space: it is shown fitted to the panel's width, as a thumbnail of its shape, and the full-window
      // view (Enlarge, or a click) is where its words are read. Smaller ones stay at their own size.
      sizeMap(node, mp.process ? panelScale(node) : 1);
      // A click on a box tries a value; a click elsewhere on the map opens it full-window. A press that moves (selecting
      // text, dragging a scrollbar) does neither.
      let down = null;
      node.addEventListener("pointerdown", (e) => {
        down = [e.clientX, e.clientY];
      });
      node.addEventListener("click", (e) => {
        const still =
          !down || Math.hypot(e.clientX - down[0], e.clientY - down[1]) <= 4;
        down = null;
        if (!still) return;
        const hit = e.target.closest?.("[data-value]");
        if (!(hit && tryBox(mp, Number(hit.dataset.value)))) openView(mp);
      });
      node.setAttribute("aria-hidden", "true"); // keyboard and screen-reader users have the Enlarge button
      const tip = document.createElementNS(
        "http://www.w3.org/2000/svg",
        "title",
      );
      tip.textContent = canTry(mp)
        ? "Click a box to try it true or false; click elsewhere to see the map full-window"
        : mp.process
          ? "Click to see the graph full-window"
          : "Click to see the map full-window";
      node.prepend(tip);
      const hint = document.createElement("p");
      hint.className = "map-hint small";
      hint.hidden = true;
      hint.textContent = mp.process
        ? "Shown smaller than its real size: click it, or Enlarge, to read it full-window."
        : "This map is wider than the panel: scroll sideways, or click it to see it full-window.";
      // A process graph's hint is true whenever it was scaled down; a map's whenever it is wider than the panel (showHint).
      if (mp.process) hint.hidden = panelScale(node) >= 0.999;
      fig.appendChild(hint);
    } else {
      const p = document.createElement("p");
      p.className = "error";
      p.textContent = mp.error || "could not draw this rule";
      fig.appendChild(p);
    }
    return fig;
  }
  /** Redraw one map in place (after a what-if click or Reset), keeping its sideways place, and the full-window view if open. */
  function redrawMap(fn) {
    const mp = shown.get(fn);
    if (!mp) return;
    const old = [...$("maps").querySelectorAll("figure.map")].find(
      (f) => f.dataset.fn === fn,
    );
    if (old) {
      const left = old.querySelector(".map-scroll")?.scrollLeft || 0,
        fig = figureFor(mp);
      old.replaceWith(fig);
      const box = fig.querySelector(".map-scroll");
      if (box) box.scrollLeft = left;
      showHint(fig);
    }
    if (viewing === fn) showInView(svgFor(mp), fn, false);
  }
  function renderView(v) {
    const maps = $("maps");
    const scrolled = new Map(
      [...maps.querySelectorAll(".map")].map((f) => [
        f.dataset.fn,
        f.querySelector(".map-scroll")?.scrollLeft || 0,
      ]),
    );
    maps.textContent = "";
    shown.clear();
    for (const fn of [...whatIf.keys()])
      if (!v.maps.some((m) => m.function === fn)) whatIf.delete(fn);
    if (!v.maps.length)
      muted(
        maps,
        v.clean
          ? "No decision rule to draw yet."
          : "Fix the problems below to see the maps.",
      );
    for (const mp of v.maps) {
      shown.set(mp.function, mp);
      keepMatchingValues(mp);
      const fig = figureFor(mp);
      maps.appendChild(fig);
      const box = fig.querySelector(".map-scroll");
      if (box) box.scrollLeft = scrolled.get(mp.function) || 0;
      showHint(fig);
    }
    if (viewing !== null) {
      const mp = shown.get(viewing) ?? procShown.get(viewing);
      showInView(mp ? svgFor(mp) : null, viewing, false);
    }
    const res = $("results");
    res.textContent = "";
    if (!v.results.length) muted(res, "No #EVAL or #ASSERT lines.");
    else {
      const ul = document.createElement("ul");
      for (const r of v.results) {
        const li = document.createElement("li");
        li.className = r.success ? "" : "error";
        li.textContent = `cell ${r.cell ?? "?"}, line ${r.line ?? "?"}: ${r.result}`;
        ul.appendChild(li);
      }
      res.appendChild(ul);
    }
    const pr = $("problems");
    pr.textContent = "";
    for (const c of cells.values())
      c.el.querySelector(".diags").textContent = "";
    if (!v.diagnostics.length) muted(pr, "None: the notebook checks clean.");
    else {
      const ul = document.createElement("ul");
      for (const d of v.diagnostics) {
        const li = document.createElement("li");
        li.className = d.severity === "error" ? "error" : "";
        li.textContent = `${d.cell ? `cell ${d.cell}, line ${d.line}` : "notebook"}: ${d.message}`;
        ul.appendChild(li);
        const c = d.cell && cells.get(d.cell);
        if (c) {
          const li2 = document.createElement("li");
          li2.className = li.className;
          li2.textContent = `line ${d.line}: ${d.message}`;
          c.el.querySelector(".diags").appendChild(li2);
        }
      }
      pr.appendChild(ul);
    }
    $("engine-note").textContent = v.local
      ? `checked in this page (engine ${v.engine || ""})`
      : "checked by the server";
    processesSoon();
  }

  // ---- the Processes block: the compiler's own state graph of each regulative rule (PARTY ... MUST/MAY ... HENCE/LEST).
  // Drawn by the SERVER, from a second, newer L4 build than the one that checks the notebook (the page that carries an
  // engine carries only the checking one, so its size does not grow). A server without that build answers {available:false}
  // and the block never appears. Opened from disk there is no server to ask, and no block.
  // The server draws one rule per call (each call checks the whole notebook again, seconds on a big one), so the page asks
  // for the list of rules, then for each in turn; it stops when the notebook has moved on and starts again. Figures from the
  // last round stay on screen, dimmed, until each is replaced.
  const procHead = $("processes-head"),
    procBox = $("processes"),
    procNote = $("processes-note");
  const procShown = new Map(); // function -> the drawing as last received ({function, cell, engine, svg, error, process})
  let procFor = -1,
    procBusy = false,
    procAgain = false,
    procOff = false,
    procTimer = null;
  const procFigs = () => [...procBox.querySelectorAll("figure.map")];
  function procSay(text) {
    procNote.hidden = !text;
    procNote.textContent = text || "";
  }
  function procClear() {
    for (const f of procFigs()) f.remove();
    procShown.clear();
  }
  /** Put the figure for `entry` in the block: replacing the one there (keeping its scroll place), or appending. */
  // Graphviz titles each node and edge with its number, which would show as a tooltip ("12", "3->4"). They are taken out of the
  // SVG text once, here, so that the figure in the panel and the full-window view (which draws from the same entry) agree.
  const withoutTitles = (svg) =>
    typeof svg === "string"
      ? svg.replace(/<title>[\s\S]*?<\/title>/g, "")
      : svg;
  function procPut(entry) {
    if (entry.svg) entry = { ...entry, svg: withoutTitles(entry.svg) };
    const old = procFigs().find((f) => f.dataset.fn === entry.function),
      prev = procShown.get(entry.function);
    procShown.set(entry.function, entry);
    const same =
      old &&
      prev &&
      !prev.pending &&
      !entry.pending &&
      prev.svg === entry.svg &&
      prev.error === entry.error &&
      prev.cell === entry.cell &&
      prev.engine === entry.engine;
    if (same) {
      old.classList.remove("stale");
      return;
    }
    const sc = old?.querySelector(".map-scroll"),
      keep = sc ? [sc.scrollLeft, sc.scrollTop] : null;
    const fig = figureFor(entry);
    if (old) old.replaceWith(fig);
    else procBox.appendChild(fig);
    const box = fig.querySelector(".map-scroll");
    if (box && keep) {
      box.scrollLeft = keep[0];
      box.scrollTop = keep[1];
    }
    showHint(fig);
    if (viewing === entry.function && !entry.pending)
      showInView(svgFor(entry), entry.function, false);
  }
  function procOrder(names) {
    const have = procFigs().map((f) => f.dataset.fn);
    if (have.join("\n") === names.join("\n")) return;
    for (const fn of names) {
      const f = procFigs().find((x) => x.dataset.fn === fn);
      if (f) procBox.appendChild(f); // moves it, so the block follows the notebook's order
    }
  }
  let procOmitted = 0; // rules the server left out because the notebook has more than it draws
  function procLimit() {
    const stubs = [...procShown.values()].some((e) => e.dead_ends > 0);
    procSay(
      [
        procOmitted > 0
          ? `Drawn: ${procShown.size} of the notebook's ${procShown.size + procOmitted} rules (the server draws only so many for one notebook).`
          : "",
        stubs
          ? 'A box that begins "HENCE of" is where a rule takes what follows as an input: the drawing stops there, although the rule goes on.'
          : "",
      ]
        .filter(Boolean)
        .join(" "),
    );
  }
  function processesSoon(ms = 1200) {
    if (!ROOM || procOff) return;
    clearTimeout(procTimer);
    procTimer = setTimeout(refreshProcesses, ms);
  }
  async function refreshProcesses() {
    if (!ROOM || procOff || V < 0) return;
    if (procBusy) {
      procAgain = true;
      return;
    }
    if (V === procFor) return;
    procBusy = true;
    procAgain = false;
    let retryMs = 1500;
    try {
      const list = await api("processes", { ...nb, list: true });
      if (list.available === false) {
        procOff = true; // this server has no drawing engine: no block, and no more asking
        return;
      }
      procHead.hidden = procBox.hidden = false;
      if (list.busy) {
        // The one drawing engine every notebook shares has its hands full: wait, and ask again.
        procSay("The drawing engine is busy; trying again shortly.");
        retryMs = 5000;
        procAgain = true;
        return;
      }
      if (list.isError)
        throw new Error(
          list.error || "the server could not list the processes",
        );
      procOmitted = list.omitted || 0;
      if (list.errors > 0) {
        procClear();
        procSay("Fix the problems below to see the process graphs.");
        procFor = list.version;
        return;
      }
      const names = list.functions.map((f) => f.function);
      if (!names.length) {
        procClear();
        procSay(
          "A process graph appears here for each regulative rule (PARTY … MUST or MAY …) once the notebook checks clean.",
        );
        procFor = list.version;
        return;
      }
      for (const f of procFigs()) {
        if (!names.includes(f.dataset.fn)) {
          procShown.delete(f.dataset.fn);
          f.remove();
        } else f.classList.add("stale");
      }
      for (const f of list.functions)
        if (!procShown.has(f.function))
          procPut({
            function: f.function,
            cell: f.cell,
            process: true,
            pending: true,
          });
      procOrder(names);
      procLimit();
      let done = true;
      for (const f of list.functions) {
        if (V > list.version) {
          done = false; // the notebook moved on: start again from its new version
          break;
        }
        let r;
        try {
          r = await api("processes", { ...nb, function: f.function });
        } catch (e) {
          if (e.status === 429) {
            procSay("The server asked us to slow down; trying again shortly.");
            retryMs = 10000;
            procAgain = true;
            done = false;
            break;
          }
          procPut({
            function: f.function,
            cell: f.cell,
            process: true,
            error: `could not draw this rule (${e.message})`,
          });
          continue;
        }
        if (r.busy) {
          procSay("The drawing engine is busy; trying again shortly.");
          retryMs = 5000;
          procAgain = true;
          done = false;
          break;
        }
        if (r.version !== list.version) {
          done = false;
          break;
        }
        const e = r.processes?.[0];
        procPut(
          e
            ? { ...e, process: true }
            : {
                function: f.function,
                cell: f.cell,
                process: true,
                error: r.error || "no drawing",
              },
        );
        procLimit();
      }
      if (done) procFor = list.version;
      else procAgain = true;
    } catch (e) {
      if (e.status === 404)
        procOff = true; // an older server that has no such call
      else if (e.status === 429) {
        procHead.hidden = procBox.hidden = false;
        procSay("The server asked us to slow down; trying again shortly.");
        retryMs = 10000;
        procAgain = true;
      } else {
        procHead.hidden = procBox.hidden = false;
        procSay(`The process graphs could not be drawn: ${e.message}`);
        retryMs = 5000;
        procAgain = true;
      }
    } finally {
      procBusy = false;
      if (procAgain) processesSoon(retryMs);
    }
  }
  // Opened from a file there is no server to ask, so no block: the page cannot know whether a server it is not connected to has
  // a drawing engine, and a message sending the person to one that may have none would be wrong as often as right.
  // With the page's own engine: check what is on screen now, as the person types. Without it: ask the server per version.
  let viewTimer = null,
    viewSeq = 0,
    serverViewFor = -1,
    viewBusy = false;
  function viewSoon(ms = VIEW_MS) {
    clearTimeout(viewTimer);
    viewTimer = setTimeout(refreshView, ms);
  }
  async function refreshView() {
    if (ENGINE) {
      const seq = ++viewSeq;
      try {
        const v = await ENGINE.view(currentCells(), V);
        if (seq === viewSeq) renderView(v);
      } catch (e) {
        if (seq === viewSeq) {
          $("problems").textContent = "";
          muted($("problems"), `The engine could not finish: ${e.message}`);
        }
      }
      return;
    }
    if (!ROOM || viewBusy || serverViewFor === V) return;
    viewBusy = true;
    try {
      const v = await api("view", nb);
      if (!v.isError) {
        serverViewFor = v.version;
        renderView(v);
      } else if (v.error) status(v.error, "err");
    } catch {
      /* the next poll tries again */
    } finally {
      viewBusy = false;
    }
  }

  // ---- ROOM: the poll loop
  async function poll() {
    if (pollBusy) return;
    pollBusy = true;
    try {
      const r = await api("read", { ...nb, since_version: Math.max(V, 0) });
      if (r.isError) {
        status(r.error, "err");
        return;
      }
      if (!r.unchanged || V < 0)
        takeIn(r.unchanged ? await api("read", nb) : r);
      lastError = null;
      if (!saving && ![...cells.values()].some((c) => c.dirty || c.conflict))
        status(`in step · version ${V}`, "ok");
      if (!ENGINE) refreshView();
    } catch (e) {
      if (lastError !== e.message)
        status(`not connected (${e.message}); retrying`, "err");
      lastError = e.message;
    } finally {
      pollBusy = false;
    }
  }

  const note = document.createElement("p");
  note.id = "engine-note";
  note.className = "small";
  $("problems").after(note);
  $("add-end").addEventListener("click", () =>
    structural([
      { op: "insert", after: order[order.length - 1] ?? null, text: "" },
    ]),
  );
  if (ROOM) {
    poll();
    setInterval(poll, POLL_MS);
  } else {
    offlineUi();
    let kept = null;
    try {
      kept = JSON.parse(localStorage.getItem(OFFLINE_KEY) || "null");
    } catch {
      kept = null;
    }
    setOfflineCells(
      Array.isArray(kept) && kept.length ? kept : [{ id: "c1", text: "" }],
    );
    nextLocalId = cells.size + 1;
  }
}
