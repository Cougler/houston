// Houston's terminal dock — the web half.
//
// Trellis (github.com/DanFessler/trellis) draws the panels, tab bars,
// dividers and drag previews in a transparent WKWebView laid over the
// terminal area. Each view's content is an empty, transparent hole; the
// native side (TerminalDock.swift) positions a ghostty surface under every
// hole from the rects this file reports. Trellis owns the LAYOUT, Houston
// owns the PANES: a view id is a pane's UUID.
//
// One page hosts a workspace per sidebar terminal (keyed by its tab id),
// stacked; only the displayed one is visible. Hidden ones stay laid out so
// their rects are fresh the moment they're shown.
//
// Built by scripts/build-dock.sh into Sources/Houston/Resources/dock.

import { createWorkspace, layout as L } from "@danfessler/trellis";

const post = (message) => window.webkit?.messageHandlers?.dock?.postMessage(message);

/** tabId → { host, ws, lastLayout, lastMap, lastFocus, epoch, dead, panelOf } */
const spaces = new Map();
let displayed = null;
let config = { theme: "dark", tokens: {} };
let pointerDown = false;

const menus = new Map();
let menuSeq = 0;

const PLUS =
  '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><path d="M12 5v14M5 12h14"/></svg>';

// Built-in panel menu items Houston has no surface for: nothing restores a
// hidden panel, and floating is off (a float's hole would show the docked
// chrome beneath it, painted over its own terminal).
const UNSUPPORTED = new Set(["hide", "float", "dock"]);

function viewTypes(tabId) {
  return {
    terminal: {
      title: "Terminal",
      // The content is a native view: it can't be CSS-scaled, so it always
      // lays out at its panel's real size.
      scaling: false,
      tabbar: "always",
      allow: { floating: false },
      mount(_element, view, parts) {
        const add = document.createElement("button");
        add.type = "button";
        add.className = "houston-add";
        add.setAttribute("aria-label", "New terminal tab");
        add.innerHTML = PLUS;
        add.addEventListener("click", (event) => {
          event.stopPropagation();
          post({ type: "newTab", tab: tabId, id: view.id });
        });
        parts.accessory.append(add);
      },
      menu: (view) => [
        { id: "houston-new-tab", label: "New Tab", run: () => post({ type: "newTab", tab: tabId, id: view.id }) },
        {
          id: "houston-split-right",
          label: "Split Right",
          run: () => post({ type: "split", tab: tabId, id: view.id, edge: "right" }),
        },
        {
          id: "houston-split-down",
          label: "Split Down",
          run: () => post({ type: "split", tab: tabId, id: view.id, edge: "bottom" }),
        },
      ],
    },
  };
}

/** The panel holding `viewId`, from the document tree. */
function panelOfView(node, viewId) {
  if (!node) return null;
  if (node.kind === "panel") return node.views.includes(viewId) ? node : null;
  if (node.kind === "stage") return panelOfView(node.child, viewId);
  for (const child of node.children) {
    const found = panelOfView(child, viewId);
    if (found) return found;
  }
  return null;
}

function findPanel(node, panelId) {
  if (!node) return null;
  if (node.kind === "panel") return node.id === panelId ? node : null;
  if (node.kind === "stage") return findPanel(node.child, panelId);
  for (const child of node.children) {
    const found = findPanel(child, panelId);
    if (found) return found;
  }
  return null;
}

function refreshVisibility() {
  for (const [tabId, space] of spaces) {
    // A lone pane is drawn natively, edge to edge — no chrome at all.
    const on = tabId === displayed && space.ws.views().length > 1;
    space.host.classList.toggle("houston-on", on);
  }
}

/** Tell native which pane should hold the keyboard. Held while a pointer
 * is down (the release re-syncs): moving first responder mid-press would
 * fight the drag. `epoch` is the last native focus change this page has
 * seen — native drops a report that raced a newer one of its own. */
function syncFocus(tabId, force = false) {
  const space = spaces.get(tabId);
  if (!space || pointerDown) return;
  const id = space.ws.getSnapshot().focusedView;
  if (!id || (!force && id === space.lastFocus)) return;
  space.lastFocus = id;
  post({ type: "focus", tab: tabId, id, epoch: space.epoch });
}

function showMenu(tabId, request) {
  const token = String(++menuSeq);
  menus.set(token, request);
  const serialize = (entries, prefix) =>
    entries.map((entry, index) =>
      entry === "separator"
        ? { separator: true }
        : {
            key: prefix + index,
            label: entry.label,
            disabled: !!entry.disabled,
            checked: !!entry.checked,
            items: entry.items ? serialize(entry.items, `${prefix}${index}.`) : null,
          },
    );
  post({
    type: "menu",
    tab: tabId,
    token,
    x: request.x,
    y: request.y,
    align: request.align,
    entries: serialize(request.entries, ""),
  });
}

// ---------------------------------------------------------------- measuring
//
// Native frames follow the DOM: every view's shell rect is reported whenever
// it changes. Measuring runs in bursts rather than forever, so an idle dock
// costs nothing: each trigger starts a per-frame loop that runs until the
// layout has held still for QUIET frames. Counted in frames, not time —
// WebKit suspends frames while the window is hidden, and a clock would run
// out before an animation parked there ever played.

const QUIET = 60;
let quiet = 0;
let raf = 0;

function kick() {
  quiet = 0;
  if (!raf) raf = requestAnimationFrame(loop);
}

function loop() {
  raf = 0;
  quiet = measureAll() ? 0 : quiet + 1;
  if (quiet < QUIET) raf = requestAnimationFrame(loop);
}

/** True when any workspace's layout changed since the last report. */
function measureAll() {
  let changed = false;
  for (const [tabId, space] of spaces) changed = measure(tabId, space) || changed;
  return changed;
}

function measure(tabId, space) {
  const root = space.ws.element;
  // A panel in the user's hand: its card is drawn opaque here and its
  // native view hides, so other panels' chrome never shows through it.
  const lifted = new Set();
  for (const tab of root.querySelectorAll('[data-trellis-part="panel"][data-lifted] [data-trellis-part="tab"]'))
    lifted.add(tab.dataset.view);

  const views = [];
  for (const surface of space.ws.surfaces()) {
    const shell = surface.content.parentElement;
    if (!shell) continue;
    const id = surface.view.id;
    space.panelOf.set(id, surface.view.panelId);
    const isLifted = lifted.has(id);
    shell.classList.toggle("houston-lifted", isLifted);
    const rect = shell.getBoundingClientRect();
    views.push({
      id,
      x: rect.left,
      y: rect.top,
      w: rect.width,
      h: rect.height,
      // The size Trellis lays the content out at — the terminal's grid
      // size. Differs from the rect mid-zoom, when content is scaled.
      cw: surface.content.offsetWidth,
      ch: surface.content.offsetHeight,
      visible: surface.view.visible,
      lifted: isLifted,
    });
  }

  const dragging = root.hasAttribute("data-dragging");
  // A pane native closed mid-drag can ride back in on the drag's own copy
  // of the document; finish the job once the drag lets go.
  if (!dragging && space.dead.size) {
    for (const view of views) if (space.dead.has(view.id)) void space.ws.close(view.id, { force: true });
  }

  const payload = {
    type: "layout",
    tab: tabId,
    dragging,
    resizing: root.hasAttribute("data-resizing"),
    views,
  };
  let changed = false;
  const json = JSON.stringify(payload);
  if (json !== space.lastLayout) {
    space.lastLayout = json;
    post(payload);
    changed = true;
  }
  return measureMap(tabId, space) || changed;
}

/** The layout as a map, for Houston's Map module: every panel's rect in
 * WORLD units (the whole layout is 0–1, whatever is zoomed), and the
 * camera — the part of that world on screen right now. */
function measureMap(tabId, space) {
  const ws = space.ws;
  const round = (value) => Math.round(value * 1e4) / 1e4;
  const panels = [];
  for (const [id, entry] of ws.getLayoutRects()) {
    if (entry.node.kind !== "panel") continue;
    panels.push({
      id,
      x: round(entry.rect.x),
      y: round(entry.rect.y),
      w: round(entry.rect.w),
      h: round(entry.rect.h),
      views: entry.node.views,
      selected: entry.node.selected,
      title: ws.view(entry.node.selected)?.title ?? "",
    });
  }
  const snapshot = ws.getSnapshot();
  const camera = ws.navigation.camera;
  const payload = {
    type: "map",
    tab: tabId,
    width: ws.element.clientWidth,
    height: ws.element.clientHeight,
    camera: { x: round(camera.x), y: round(camera.y), w: round(camera.w), h: round(camera.h) },
    framed: !!snapshot.framed,
    focused: snapshot.focusedView,
    panels,
  };
  const json = JSON.stringify(payload);
  if (json === space.lastMap) return false;
  space.lastMap = json;
  post(payload);
  return true;
}

// ---------------------------------------------------------------- workspaces

function ensure(tabId, seed) {
  let space = spaces.get(tabId);
  if (space) return space;

  const host = document.createElement("div");
  host.className = "houston-space";
  host.dataset.tab = tabId;
  document.body.append(host);

  const ws = createWorkspace(host, {
    types: viewTypes(tabId),
    floating: false,
    navigation: "focus",
    detail: false,
    theme: config.theme,
    tokens: config.tokens,
    label: "Terminals",
    defaultLayout: L.panel(L.view("terminal", { id: seed.id, title: seed.title })),
    panelMenu: (entries) => entries.filter((entry) => entry === "separator" || !UNSUPPORTED.has(entry.id)),
    renderMenu: (request) => showMenu(tabId, request),
  });

  space = { host, ws, lastLayout: "", lastMap: "", lastFocus: seed.id, epoch: 0, dead: new Set(), panelOf: new Map() };
  spaces.set(tabId, space);

  ws.on("close", (view) => {
    post({ type: "closed", tab: tabId, id: view.id });
    refreshVisibility();
    const panelId = space.panelOf.get(view.id);
    space.panelOf.delete(view.id);
    const hadFocus = space.lastFocus === view.id;
    setTimeout(() => {
      if (!spaces.has(tabId)) return;
      // Trellis hands focus to its first panel, silently. Closing the
      // focused tab should leave the keyboard where it was: on the tab
      // that took its place, if its panel survived.
      const heir = hadFocus ? findPanel(ws.getDocument().root, panelId) : null;
      if (heir) ws.focus(heir.selected);
      syncFocus(tabId, true);
    }, 0);
    kick();
  });
  ws.on("open", () => {
    refreshVisibility();
    kick();
  });
  ws.on("focus", () => {
    syncFocus(tabId);
    kick();
  });
  ws.on("change", () => kick());
  ws.on("navigate", () => kick());
  ws.on("camera", () => kick());
  ws.subscribe(() => kick());

  refreshVisibility();
  kick();
  return space;
}

// ---------------------------------------------------------------- native API

window.HoustonDock = {
  /** Colors follow the terminal theme: { theme, vars, tokens }. */
  configure(next) {
    config = { theme: next.theme, tokens: next.tokens ?? {} };
    for (const [key, value] of Object.entries(next.vars ?? {}))
      document.documentElement.style.setProperty(key, value);
    for (const space of spaces.values()) space.ws.update({ theme: config.theme, tokens: config.tokens });
    kick();
  },

  /** Registers a terminal's first pane. Idempotent. */
  seed(tabId, id, title) {
    ensure(tabId, { id, title });
  },

  /** Adds a pane: beside another (`edge`), or as a tab after it. */
  open(tabId, id, title, placement, epoch) {
    const space = spaces.get(tabId);
    if (!space) return;
    space.epoch = epoch;
    const ws = space.ws;
    let target = "side";
    const anchor = placement ? ws.view(placement.beside ?? placement.into) : null;
    if (anchor && placement.beside) {
      target = { beside: anchor.panelId, edge: placement.edge, share: 0.5 };
    } else if (anchor) {
      const panel = panelOfView(ws.getDocument().root, anchor.id);
      const index = panel ? panel.views.indexOf(anchor.id) + 1 : undefined;
      target = { into: anchor.panelId, index };
    }
    // Native focuses the pane it just made; don't echo the focus back.
    space.lastFocus = id;
    ws.open("terminal", { id, title, placement: target, focus: true });
    refreshVisibility();
    kick();
  },

  close(tabId, id) {
    const space = spaces.get(tabId);
    if (!space) return;
    space.dead.add(id);
    void space.ws.close(id, { force: true }).then(() => {
      refreshVisibility();
      kick();
    });
  },

  destroy(tabId) {
    const space = spaces.get(tabId);
    if (!space) return;
    spaces.delete(tabId);
    space.ws.destroy();
    space.host.remove();
    if (displayed === tabId) displayed = null;
  },

  setTitle(tabId, id, title) {
    spaces.get(tabId)?.ws.setTitle(id, title);
  },

  /** A pane took the keyboard natively (a click into its terminal). */
  focus(tabId, id, epoch) {
    const space = spaces.get(tabId);
    if (!space) return;
    space.epoch = epoch;
    space.lastFocus = id;
    if (space.ws.getSnapshot().focusedView !== id) space.ws.focus(id);
    kick();
  },

  /** Which terminal's workspace is on screen (null: none). */
  display(tabId) {
    displayed = tabId;
    refreshVisibility();
    kick();
  },

  /** Maximize a pane's panel, or restore it. */
  toggleFrame(tabId, id) {
    spaces.get(tabId)?.ws.navigation.toggle(id);
    kick();
  },

  run(tabId, command) {
    spaces.get(tabId)?.ws.run(command);
    kick();
  },

  /** The native menu closed; `key` is the picked entry's path, or null. */
  menuDone(token, key) {
    const request = menus.get(token);
    if (!request) return;
    menus.delete(token);
    if (key) {
      let entries = request.entries;
      let item = null;
      for (const index of key.split(".")) {
        item = entries[Number(index)];
        entries = item?.items ?? [];
      }
      item?.run?.();
    }
    request.close();
    kick();
  },
};

// ---------------------------------------------------------------- page wiring

window.addEventListener(
  "pointerdown",
  () => {
    pointerDown = true;
    kick();
  },
  true,
);
for (const type of ["pointerup", "pointercancel"])
  window.addEventListener(
    type,
    () => {
      pointerDown = false;
      kick();
      // After Trellis's own handlers: a press on a tab bar or divider never
      // takes the keyboard from the terminals, but a tab click may have
      // changed which one should hold it.
      setTimeout(() => {
        if (displayed) syncFocus(displayed, true);
      }, 0);
    },
    true,
  );
window.addEventListener(
  "pointermove",
  (event) => {
    if (event.buttons) kick();
  },
  true,
);
window.addEventListener("dblclick", () => kick(), true);
window.addEventListener("resize", () => kick());
document.addEventListener("visibilitychange", () => kick());
// No WebKit context menu (Reload, Inspect…) on the chrome. Trellis's own
// tab-bar handler has already routed its menu to `renderMenu`.
window.addEventListener("contextmenu", (event) => event.preventDefault());
// A slow safety net under the bursts.
setInterval(measureAll, 1000);

window.addEventListener("error", (event) => post({ type: "error", message: String(event.message) }));
window.addEventListener("unhandledrejection", (event) =>
  post({ type: "error", message: String(event.reason?.message ?? event.reason) }),
);

post({ type: "ready" });
