import { api, type ApartmentDetail, type ApartmentRow } from "../api";
import { activityText, displayName, formatDate, formatDateTime } from "../lib/format";
import { avatar, copyButton, debounce, empty, h, loading, mount, pager, roleBadge, statusBadge } from "../ui";
import { failure, type Ctx, type View } from "./context";

const LIMIT = 25;

export function apartmentsView(root: HTMLElement, ctx: Ctx, query: string): View {
  const q = new URLSearchParams(query);
  let search = (q.get("q") ?? "").slice(0, 100);
  let offset = Math.max(0, Number(q.get("offset")) || 0);
  const results = h("div", { class: "results" });

  const load = async () => {
    const p = new URLSearchParams();
    if (search) p.set("q", search);
    if (offset) p.set("offset", String(offset));
    history.replaceState(null, "", `#/apartments${p.size ? "?" + p : ""}`);
    if (!results.hasChildNodes()) mount(results, loading("Loading apartments…"));
    try {
      const page = await api.listApartments(search, LIMIT, offset);
      mount(results, table(page.rows), pager(page.total, LIMIT, offset, (o) => {
        offset = o;
        void load();
      }));
    } catch (err) {
      mount(results, failure(ctx, err, load));
    }
  };

  const table = (rows: ApartmentRow[]) =>
    rows.length === 0
      ? empty("No apartments found")
      : h("div", { class: "table-scroll" },
          h("table", { class: "data-table" },
            h("thead", {}, h("tr", {},
              h("th", {}, "Apartment"), h("th", { class: "num" }, "Members"), h("th", {}, "Main Admin"),
              h("th", {}, "Created"), h("th", {}, "Status"))),
            h("tbody", {}, ...rows.map((a) =>
              h("tr", { class: "clickable", tabindex: 0, onclick: () => ctx.go(`#/apartments/${a.id}`),
                        onkeydown: (e: Event) => { if ((e as KeyboardEvent).key === "Enter") ctx.go(`#/apartments/${a.id}`); } },
                h("td", { "data-label": "Apartment" },
                  h("a", { href: `#/apartments/${a.id}` }, a.name),
                  h("div", { class: "muted small mono" }, a.id)),
                h("td", { class: "num", "data-label": "Members" }, a.member_count),
                h("td", { "data-label": "Main Admin" },
                  a.main_admin
                    ? h("a", { href: `#/members/${a.main_admin.id}`, onclick: (e: Event) => e.stopPropagation() },
                        displayName(a.main_admin.name))
                    : h("span", { class: "muted" }, "—")),
                h("td", { "data-label": "Created" }, formatDate(a.created_at)),
                h("td", { "data-label": "Status" },
                  h("span", { class: `badge ${a.status === "active" ? "badge-active" : "badge-muted"}` },
                    h("span", { class: "dot", "aria-hidden": "true" }), a.status === "active" ? "Active" : "Empty")))))));

  const input = h("input", { type: "search", placeholder: "Search by name or ID", value: search,
    "aria-label": "Search apartments", maxlength: 100 });
  input.addEventListener("input", debounce(() => {
    search = input.value.trim();
    offset = 0;
    results.replaceChildren();
    void load();
  }, 300));

  mount(root, h("div", { class: "page" },
    h("header", { class: "page-head" },
      h("div", {}, h("h1", {}, "Apartments"),
        h("p", { class: "muted" }, "Apartments and their members. Chats, voice notes, expenses and files are not shown here."))),
    h("div", { class: "filters", role: "search" }, h("label", { class: "field grow" }, h("span", {}, "Search"), input)),
    results));
  void load();
  return { refresh: load };
}

export function apartmentView(root: HTMLElement, ctx: Ctx, id: string): View {
  const load = async () => {
    if (!root.hasChildNodes()) mount(root, loading("Loading apartment…"));
    try {
      mount(root, render(await api.getApartment(id)));
    } catch (err) {
      mount(root, failure(ctx, err, load));
    }
  };

  const render = (a: ApartmentDetail) =>
    h("div", { class: "page" },
      h("a", { href: "#/apartments", class: "back" }, "← All apartments"),
      h("header", { class: "card profile-head" },
        h("div", { class: "grow" },
          h("h1", {}, a.name),
          h("p", { class: "muted mono-row" }, h("code", {}, a.id), copyButton(a.id, "Copy ID")),
          h("p", { class: "muted small" },
            `Created ${formatDateTime(a.created_at)} · ${a.members.length} member${a.members.length === 1 ? "" : "s"} · `
            + `Invitation code ${a.invite_active ? "active" : "turned off"}`))),
      h("section", { class: "card" }, h("h3", {}, "Members"),
        a.members.length === 0 ? empty("No members") :
          h("div", { class: "table-scroll" }, h("table", { class: "data-table" },
            h("thead", {}, h("tr", {}, h("th", {}, "Member"), h("th", {}, "Role"), h("th", {}, "Joined"), h("th", {}, "Status"))),
            h("tbody", {}, ...a.members.map((m) =>
              h("tr", { class: "clickable", tabindex: 0, onclick: () => ctx.go(`#/members/${m.user_id}`),
                        onkeydown: (e: Event) => { if ((e as KeyboardEvent).key === "Enter") ctx.go(`#/members/${m.user_id}`); } },
                h("td", { "data-label": "Member" }, h("div", { class: "person" }, avatar(m.name, m.avatar_url, m.email),
                  h("div", {}, h("a", { href: `#/members/${m.user_id}` }, displayName(m.name)),
                    h("div", { class: "muted small" }, m.email ?? "—")))),
                h("td", { "data-label": "Role" }, roleBadge(m.role)),
                h("td", { "data-label": "Joined" }, formatDate(m.joined_at)),
                h("td", { "data-label": "Status" }, statusBadge(m.status)))))))),
      h("section", { class: "card" }, h("h3", {}, "Membership history"),
        a.membership_history.length === 0 ? empty("No recorded membership changes") :
          h("ul", { class: "timeline" }, ...a.membership_history.map((e) => h("li", {},
            h("span", {}, activityText({ type: e.action, user_name: e.user_name, apartment_name: a.name })),
            h("time", { class: "muted small" }, formatDateTime(e.at)))))));

  void load();
  return { refresh: load };
}
