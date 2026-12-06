import { api, type ApartmentRow, type UserRow } from "../api";
import {
  displayName,
  filtersFromQuery,
  filtersToQuery,
  formatDate,
  relativeTime,
  type MemberFilters,
} from "../lib/format";
import { avatar, debounce, empty, h, loading, mount, pager, roleBadge, statusBadge } from "../ui";
import { failure, type Ctx, type View } from "./context";

const LIMIT = 25;

export function membersView(root: HTMLElement, ctx: Ctx, query: string): View {
  const filters: MemberFilters = filtersFromQuery(query);
  let offset = Math.max(0, Number(new URLSearchParams(query).get("offset")) || 0);
  let apartments: ApartmentRow[] = [];
  const results = h("div", { class: "results" });

  const sync = () => {
    const q = filtersToQuery(filters);
    const withOffset = offset ? `${q ? q + "&" : ""}offset=${offset}` : q;
    history.replaceState(null, "", `#/members${withOffset ? "?" + withOffset : ""}`);
  };

  const load = async () => {
    sync();
    if (!results.hasChildNodes()) mount(results, loading("Loading members…"));
    try {
      const page = await api.listUsers(filters, LIMIT, offset);
      if (page.total > 0 && page.rows.length === 0 && offset > 0) {
        offset = 0;
        return load();
      }
      mount(results, table(page.rows), pager(page.total, LIMIT, offset, (o) => {
        offset = o;
        void load();
      }));
    } catch (err) {
      mount(results, failure(ctx, err, load));
    }
  };
  const reload = () => {
    offset = 0;
    results.replaceChildren();
    void load();
  };

  const table = (rows: UserRow[]) => {
    if (rows.length === 0) {
      return empty("No members match these filters", "Try clearing the search or filters.");
    }
    return h("div", { class: "table-scroll" },
      h("table", { class: "data-table" },
        h("thead", {}, h("tr", {},
          h("th", {}, "Member"), h("th", {}, "Apartment & role"), h("th", {}, "Registered"),
          h("th", {}, "Last sign-in"), h("th", {}, "Status"))),
        h("tbody", {}, ...rows.map((u) =>
          h("tr", { class: "clickable", tabindex: 0, onclick: () => ctx.go(`#/members/${u.id}`),
                    onkeydown: (e: Event) => { if ((e as KeyboardEvent).key === "Enter") ctx.go(`#/members/${u.id}`); } },
            h("td", { "data-label": "Member" },
              h("div", { class: "person" }, avatar(u.name, u.avatar_url, u.email),
                h("div", {},
                  h("a", { href: `#/members/${u.id}`, class: "person-name" }, displayName(u.name),
                    u.is_super_admin ? h("span", { class: "badge badge-super" }, "Super Admin") : null),
                  h("div", { class: "muted small" }, u.email ?? "—")))),
            h("td", { "data-label": "Apartment" },
              u.memberships.length === 0
                ? h("span", { class: "muted" }, "Not in an apartment")
                : h("div", { class: "stack" }, ...u.memberships.map((m) =>
                    h("div", {}, h("a", { href: `#/apartments/${m.apartment_id}`, onclick: (e: Event) => e.stopPropagation() },
                      m.apartment_name), " ", roleBadge(m.role))))),
            h("td", { "data-label": "Registered" }, formatDate(u.created_at)),
            h("td", { "data-label": "Last sign-in" }, relativeTime(u.last_sign_in_at)),
            h("td", { "data-label": "Status" }, statusBadge(u.status)))))));
  };

  // ---- filter bar ----
  const search = h("input", {
    type: "search", placeholder: "Search name or email", value: filters.search,
    "aria-label": "Search members by name or email", maxlength: 100,
  });
  search.addEventListener("input", debounce(() => {
    filters.search = search.value;
    reload();
  }, 300));

  const aptSelect = h("select", { "aria-label": "Filter by apartment" },
    h("option", { value: "" }, "All apartments"));
  aptSelect.addEventListener("change", () => {
    filters.apartmentId = aptSelect.value;
    if (aptSelect.value) {
      filters.withoutApartment = false;
      noApt.checked = false;
    }
    reload();
  });

  const status = h("select", { "aria-label": "Filter by account status" },
    h("option", { value: "" }, "Any status"),
    h("option", { value: "active", selected: filters.status === "active" }, "Active"),
    h("option", { value: "suspended", selected: filters.status === "suspended" }, "Suspended"));
  status.addEventListener("change", () => {
    filters.status = status.value as MemberFilters["status"];
    reload();
  });

  const from = h("input", { type: "date", value: filters.registeredFrom, "aria-label": "Registered from" });
  const to = h("input", { type: "date", value: filters.registeredTo, "aria-label": "Registered until" });
  from.addEventListener("change", () => { filters.registeredFrom = from.value; reload(); });
  to.addEventListener("change", () => { filters.registeredTo = to.value; reload(); });

  const noApt = h("input", { type: "checkbox", checked: filters.withoutApartment });
  noApt.addEventListener("change", () => {
    filters.withoutApartment = noApt.checked;
    if (noApt.checked) {
      filters.apartmentId = "";
      aptSelect.value = "";
    }
    reload();
  });

  const clear = h("button", { class: "btn btn-ghost", type: "button", onclick: () => ctx.go("#/members") }, "Clear filters");

  mount(root, h("div", { class: "page" },
    h("header", { class: "page-head" },
      h("div", {}, h("h1", {}, "Members"),
        h("p", { class: "muted" }, "Every registered ElliMate account (each person counted once)."))),
    h("div", { class: "filters", role: "search" },
      h("label", { class: "field grow" }, h("span", {}, "Search"), search),
      h("label", { class: "field" }, h("span", {}, "Apartment"), aptSelect),
      h("label", { class: "field" }, h("span", {}, "Status"), status),
      h("label", { class: "field" }, h("span", {}, "Registered from"), from),
      h("label", { class: "field" }, h("span", {}, "until"), to),
      h("label", { class: "check" }, noApt, h("span", {}, "Not in an apartment")),
      clear),
    results));

  // Apartment names for the filter (first 100; search covers the rest).
  api.listApartments("", 100, 0).then((p) => {
    apartments = p.rows;
    for (const a of apartments) {
      aptSelect.append(h("option", { value: a.id, selected: a.id === filters.apartmentId }, a.name));
    }
  }).catch(() => { /* the list still works without the filter */ });

  void load();
  return { refresh: load };
}
