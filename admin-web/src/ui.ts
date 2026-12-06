// Tiny DOM helpers. All user data goes in as text nodes (never innerHTML),
// so names, emails or reasons cannot inject markup.
import { initials, safeImageUrl, roleLabel, statusLabel, pageInfo } from "./lib/format";

type Child = Node | string | number | null | undefined | false;
type Attrs = Record<string, string | number | boolean | EventListener | null | undefined>;

export function h<K extends keyof HTMLElementTagNameMap>(
  tag: K,
  attrs: Attrs = {},
  ...children: (Child | Child[])[]
): HTMLElementTagNameMap[K] {
  const el = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs)) {
    if (v == null || v === false) continue;
    if (k.startsWith("on") && typeof v === "function") {
      el.addEventListener(k.slice(2).toLowerCase(), v as EventListener);
    } else if (k === "class") {
      el.className = String(v);
    } else if (v === true) {
      el.setAttribute(k, "");
    } else {
      el.setAttribute(k, String(v));
    }
  }
  for (const c of children.flat()) {
    if (c == null || c === false) continue;
    el.append(c instanceof Node ? c : document.createTextNode(String(c)));
  }
  return el;
}

export function mount(parent: Element, ...nodes: Node[]) {
  parent.replaceChildren(...nodes);
}

export function svgEl<K extends keyof SVGElementTagNameMap>(
  tag: K,
  attrs: Record<string, string | number> = {},
): SVGElementTagNameMap[K] {
  const el = document.createElementNS("http://www.w3.org/2000/svg", tag);
  for (const [k, v] of Object.entries(attrs)) el.setAttribute(k, String(v));
  return el;
}

export function loading(label = "Loading…") {
  return h("div", { class: "state", role: "status", "aria-live": "polite" },
    h("div", { class: "spinner", "aria-hidden": "true" }), h("p", {}, label));
}

export function empty(title: string, hint?: string) {
  return h("div", { class: "state" }, h("p", { class: "state-title" }, title), hint ? h("p", { class: "muted" }, hint) : null);
}

export function errorState(message: string, retry?: () => void) {
  return h("div", { class: "state state-error", role: "alert" },
    h("p", { class: "state-title" }, message),
    retry ? h("button", { class: "btn", onclick: () => retry() }, "Try again") : null);
}

export function avatar(name: string | null | undefined, url: string | null | undefined, email?: string | null, size = 36) {
  const src = safeImageUrl(url);
  const fallback = h("span", { class: "avatar", style: `width:${size}px;height:${size}px`, "aria-hidden": "true" },
    initials(name, email));
  if (!src) return fallback;
  const img = h("img", {
    class: "avatar", src, alt: "", width: size, height: size, loading: "lazy", referrerpolicy: "no-referrer",
  });
  img.addEventListener("error", () => img.replaceWith(fallback));
  return img;
}

export function statusBadge(status: string | null | undefined) {
  const s = status === "suspended" ? "suspended" : "active";
  return h("span", { class: `badge badge-${s}` },
    h("span", { class: "dot", "aria-hidden": "true" }), statusLabel(s));
}

export function roleBadge(role: string) {
  return h("span", { class: `badge badge-role-${role}` }, roleLabel(role));
}

export function pager(total: number, limit: number, offset: number, go: (offset: number) => void) {
  const p = pageInfo(total, limit, offset);
  return h("div", { class: "pager" },
    h("span", { class: "muted" }, total === 0 ? "No results" : `${p.from}–${p.to} of ${total.toLocaleString("en-US")}`),
    h("div", { class: "pager-buttons" },
      h("button", { class: "btn btn-ghost", disabled: !p.hasPrev, onclick: () => go(Math.max(0, offset - limit)) }, "← Previous"),
      h("span", { class: "muted" }, `Page ${p.page} of ${p.pages}`),
      h("button", { class: "btn btn-ghost", disabled: !p.hasNext, onclick: () => go(offset + limit) }, "Next →")));
}

let toastTimer: number | undefined;
export function toast(message: string, kind: "ok" | "error" = "ok") {
  let el = document.getElementById("toast");
  if (!el) {
    el = h("div", { id: "toast", role: "status", "aria-live": "polite" });
    document.body.append(el);
  }
  el.className = `toast toast-${kind} show`;
  el.textContent = message;
  window.clearTimeout(toastTimer);
  toastTimer = window.setTimeout(() => el?.classList.remove("show"), 4000);
}

/** A modal dialog; resolves with the form values or null when cancelled. */
export function dialog(opts: {
  title: string;
  body: (Node | string)[];
  confirmLabel: string;
  danger?: boolean;
  /** Returns an error message, or null when the input is fine. */
  validate?: (form: HTMLFormElement) => string | null;
}): Promise<HTMLFormElement | null> {
  return new Promise((resolve) => {
    const error = h("p", { class: "field-error", role: "alert" });
    const form = h("form", { method: "dialog", class: "dialog-form" },
      h("h2", {}, opts.title),
      ...opts.body.map((b) => (typeof b === "string" ? h("p", {}, b) : b)),
      error,
      h("div", { class: "dialog-actions" },
        h("button", { type: "button", class: "btn btn-ghost", value: "cancel" }, "Cancel"),
        h("button", { type: "submit", class: opts.danger ? "btn btn-danger" : "btn btn-primary" }, opts.confirmLabel)));
    const dlg = h("dialog", { class: "dialog", "aria-label": opts.title }, form);
    document.body.append(dlg);
    const close = (value: HTMLFormElement | null) => {
      dlg.close();
      dlg.remove();
      resolve(value);
    };
    form.querySelector<HTMLButtonElement>("button[value=cancel]")!.addEventListener("click", () => close(null));
    dlg.addEventListener("cancel", (e) => {
      e.preventDefault();
      close(null);
    });
    form.addEventListener("submit", (e) => {
      e.preventDefault();
      const problem = opts.validate?.(form) ?? null;
      if (problem) {
        error.textContent = problem;
        return;
      }
      close(form);
    });
    dlg.showModal();
    form.querySelector<HTMLElement>("textarea, input, button[type=submit]")?.focus();
  });
}

export function copyButton(text: string, label = "Copy") {
  return h("button", {
    class: "btn btn-ghost btn-small",
    type: "button",
    onclick: async () => {
      try {
        await navigator.clipboard.writeText(text);
        toast("Copied");
      } catch {
        toast("Could not copy", "error");
      }
    },
  }, label);
}

export function link(href: string, ...children: Child[]) {
  return h("a", { href }, ...children);
}

/** Debounces a callback (search boxes). */
export function debounce<A extends unknown[]>(fn: (...a: A) => void, ms: number) {
  let t: number | undefined;
  return (...a: A) => {
    window.clearTimeout(t);
    t = window.setTimeout(() => fn(...a), ms);
  };
}
