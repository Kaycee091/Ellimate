import "./styles.css";
import type { RealtimeChannel } from "@supabase/supabase-js";
import { api, configured, currentSession, subscribePlatformChanges, supabase, type Me } from "./api";
import { displayName, errorMessage } from "./lib/format";
import { NAV, parseRoute } from "./lib/router";
import { avatar, empty, h, loading, mount, toast } from "./ui";
import { activityView, auditView } from "./views/activity";
import { apartmentView, apartmentsView } from "./views/apartments";
import type { Ctx, View } from "./views/context";
import { memberView } from "./views/member";
import { membersView } from "./views/members";
import { overviewView } from "./views/overview";
import { supportView, SUPPORT_EMAIL } from "./views/support";

const app = document.getElementById("app")!;
let view: View | null = null;
let channel: RealtimeChannel | null = null;
let me: Me | null = null;

// ------------------------------------------------------------------ login
function loginScreen(message?: string) {
  teardown();
  const email = h("input", { type: "email", name: "email", autocomplete: "username", required: true });
  const password = h("input", { type: "password", name: "password", autocomplete: "current-password", required: true });
  const error = h("p", { class: "field-error", role: "alert" }, message ?? "");
  const submit = h("button", { type: "submit", class: "btn btn-primary btn-block" }, "Sign in");
  const form = h("form", { class: "login-card card", novalidate: true },
    h("div", { class: "brand" }, h("span", { class: "brand-mark", "aria-hidden": "true" }, "E"),
      h("div", {}, h("strong", {}, "ElliMate"), h("span", { class: "muted small" }, "Platform administration"))),
    h("h1", {}, "Sign in"),
    h("p", { class: "muted small" }, "Super Admins only. Use your ElliMate account."),
    h("label", { class: "field" }, h("span", {}, "Email"), email),
    h("label", { class: "field" }, h("span", {}, "Password"), password),
    error, submit);
  form.addEventListener("submit", async (e) => {
    e.preventDefault();
    error.textContent = "";
    if (!email.value.trim() || !password.value) {
      error.textContent = "Enter your email and password.";
      return;
    }
    submit.disabled = true;
    submit.textContent = "Signing in…";
    try {
      const { error: authError } = await supabase.auth.signInWithPassword({
        email: email.value.trim(),
        password: password.value,
      });
      password.value = "";
      if (authError) throw authError;
      await enter();
    } catch (err) {
      error.textContent = errorMessage(err);
    } finally {
      submit.disabled = false;
      submit.textContent = "Sign in";
    }
  });
  mount(app, h("main", { class: "login" }, form));
  email.focus();
}

// The server decides: a signed-in account that is not a Super Admin is
// signed out again and sees nothing.
async function enter() {
  mount(app, loading("Checking access…"));
  let who: Me;
  try {
    who = await api.whoami();
  } catch (err) {
    await supabase.auth.signOut();
    return loginScreen(errorMessage(err));
  }
  if (!who.is_platform_admin) {
    await supabase.auth.signOut();
    return loginScreen("This account is not a platform administrator. Apartment admin rights do not give access to this dashboard.");
  }
  me = who;
  shell();
}

async function signOut(message?: string) {
  teardown();
  await supabase.auth.signOut().catch(() => undefined);
  me = null;
  location.hash = "#/";
  loginScreen(message);
}

function teardown() {
  view?.dispose?.();
  view = null;
  if (channel) {
    void supabase.removeChannel(channel);
    channel = null;
  }
}

// ------------------------------------------------------------------ shell
let content: HTMLElement;
let navLinks: HTMLAnchorElement[] = [];
let lastRefresh = 0;
let pendingRefresh: number | undefined;

function shell() {
  const user = me!;
  content = h("main", { id: "content", class: "content", tabindex: -1 });
  navLinks = NAV.map((n) => h("a", { href: n.href, "data-name": n.name, class: "nav-link" }, n.label));
  const menuButton = h("button", { class: "menu-button", "aria-label": "Menu", "aria-expanded": "false", type: "button" }, "☰");
  const sidebar = h("nav", { class: "sidebar", "aria-label": "Sections" },
    h("div", { class: "brand" }, h("span", { class: "brand-mark", "aria-hidden": "true" }, "E"),
      h("div", {}, h("strong", {}, "ElliMate"), h("span", { class: "muted small" }, "Platform admin"))),
    ...navLinks,
    h("div", { class: "sidebar-foot muted small" }, "Support: ", h("a", { href: `mailto:${SUPPORT_EMAIL}` }, SUPPORT_EMAIL)));
  menuButton.addEventListener("click", () => {
    const open = sidebar.classList.toggle("open");
    menuButton.setAttribute("aria-expanded", String(open));
  });
  sidebar.addEventListener("click", (e) => {
    if ((e.target as HTMLElement).closest("a")) {
      sidebar.classList.remove("open");
      menuButton.setAttribute("aria-expanded", "false");
    }
  });

  const live = h("span", { class: "live", title: "Live updates" }, h("span", { class: "dot", "aria-hidden": "true" }), "Live");
  const topbar = h("header", { class: "topbar" },
    menuButton,
    h("div", { class: "grow" }),
    live,
    h("div", { class: "me" }, avatar(user.name, user.avatar_url, user.email, 28),
      h("span", { class: "me-name" }, displayName(user.name ?? user.email))),
    h("button", { class: "btn btn-ghost", type: "button", onclick: () => signOut() }, "Sign out"));

  mount(app, h("a", { href: "#content", class: "skip" }, "Skip to content"),
    h("div", { class: "layout" }, sidebar, h("div", { class: "main" }, topbar, content)));

  // Live: refetch the open page when something changes on the platform.
  channel = subscribePlatformChanges(() => {
    const wait = Math.max(0, 3000 - (Date.now() - lastRefresh));
    window.clearTimeout(pendingRefresh);
    pendingRefresh = window.setTimeout(() => {
      lastRefresh = Date.now();
      view?.refresh?.();
    }, wait);
  });
  route();
}

function route() {
  if (!me) return;
  const r = parseRoute(location.hash);
  view?.dispose?.();
  content.replaceChildren();
  for (const a of navLinks) {
    const active = a.dataset.name === r.section;
    a.classList.toggle("active", active);
    if (active) a.setAttribute("aria-current", "page");
    else a.removeAttribute("aria-current");
  }
  const ctx: Ctx = {
    me,
    go: (hash) => { location.hash = hash; },
    accessLost: () => void signOut("Your access to the admin dashboard has ended."),
  };
  switch (r.name) {
    case "overview": view = overviewView(content, ctx); break;
    case "members": view = membersView(content, ctx, r.query); break;
    case "member": view = memberView(content, ctx, r.id!); break;
    case "apartments": view = apartmentsView(content, ctx, r.query); break;
    case "apartment": view = apartmentView(content, ctx, r.id!); break;
    case "activity": view = activityView(content, ctx); break;
    case "audit": view = auditView(content, ctx); break;
    case "support": view = supportView(content, ctx, r.query); break;
    default:
      view = null;
      mount(content, empty("Page not found", "Use the menu to choose a section."));
  }
  content.focus({ preventScroll: true });
  window.scrollTo(0, 0);
}

window.addEventListener("hashchange", route);
// Coming back to the tab: refresh (also catches a lost session).
document.addEventListener("visibilitychange", () => {
  if (document.visibilityState === "visible" && me) view?.refresh?.();
});

supabase.auth.onAuthStateChange((event) => {
  if (event === "SIGNED_OUT" && me) {
    me = null;
    teardown();
    loginScreen("You have been signed out.");
  }
});

// ------------------------------------------------------------------ start
(async () => {
  if (!configured) {
    mount(app, h("main", { class: "login" }, h("div", { class: "card login-card" },
      h("h1", {}, "Not configured"),
      h("p", {}, "Run ", h("code", {}, "npm run config"), " (reads the project URL and public key from ../.env.json)."))));
    return;
  }
  const session = await currentSession();
  if (session) await enter();
  else loginScreen();
})().catch((err) => {
  toast(errorMessage(err), "error");
  loginScreen();
});
