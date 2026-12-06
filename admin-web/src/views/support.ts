import { api, type SupportRequest } from "../api";
import {
  displayName,
  errorMessage,
  formatDateTime,
  relativeTime,
  SUPPORT_STATUSES,
  supportCategoryLabel,
  supportStatusFromQuery,
  supportStatusLabel,
  type SupportStatus,
} from "../lib/format";
import { copyButton, debounce, dialog, empty, h, loading, mount, pager, toast } from "../ui";
import { failure, type Ctx, type View } from "./context";

export const SUPPORT_EMAIL = "support.ellimate@gmail.com";
const LIMIT = 25;

/** Support inbox: requests members send from Help & Support → "Send a
 *  request in the app" (migration 018). Replies go by email. */
export function supportView(root: HTMLElement, ctx: Ctx, query: string): View {
  let status: SupportStatus | "" = query ? supportStatusFromQuery(query) : "open";
  let search = new URLSearchParams(query).get("q")?.slice(0, 100) ?? "";
  let offset = 0;
  const results = h("div", {});
  const counts = h("p", { class: "muted" });

  const syncUrl = () => {
    const q = new URLSearchParams();
    q.set("status", status || "all");
    if (search.trim()) q.set("q", search.trim());
    history.replaceState(null, "", `#/support?${q}`);
  };

  const load = async () => {
    if (!results.hasChildNodes()) mount(results, loading("Loading requests…"));
    try {
      const page = await api.listSupport(status, search, LIMIT, offset);
      counts.textContent = `${page.open} open · ${page.in_progress} in progress`;
      mount(results,
        page.rows.length === 0
          ? empty(status === "open" && !search ? "No open requests" : "No requests match",
              status === "open" && !search ? "New requests from the app appear here automatically." : "Try another status or search.")
          : h("div", { class: "support-list" }, ...page.rows.map(card)),
        pager(page.total, LIMIT, offset, (o) => { offset = o; void load(); }));
    } catch (err) {
      mount(results, failure(ctx, err, load));
    }
  };

  const reload = () => { offset = 0; syncUrl(); void load(); };

  const update = async (r: SupportRequest) => {
    const select = h("select", { "aria-label": "Status" },
      ...SUPPORT_STATUSES.map((s) => h("option", { value: s, selected: s === r.status }, supportStatusLabel(s))));
    const note = h("textarea", { rows: 4, maxlength: 2000, placeholder: "Only Super Admins see this note." });
    note.value = r.admin_note ?? "";
    const form = await dialog({
      title: "Update request",
      confirmLabel: "Save",
      body: [
        h("p", { class: "muted" }, r.subject),
        h("label", { class: "field" }, h("span", {}, "Status"), select),
        h("label", { class: "field" }, h("span", {}, "Internal note (not shown to the member)"), note),
      ],
    });
    if (!form) return;
    try {
      const res = await api.updateSupport(r.id, select.value as SupportStatus, note.value);
      toast(res.changed ? `Marked ${supportStatusLabel(res.status).toLowerCase()}` : "Nothing changed");
      void load();
    } catch (err) {
      toast(errorMessage(err), "error");
    }
  };

  const card = (r: SupportRequest) => {
    const who = displayName(r.user_name);
    const replySubject = `Re: ${r.subject}`;
    return h("article", { class: "card support-item" },
      h("div", { class: "support-head" },
        h("div", { class: "grow" },
          h("h3", {}, r.subject),
          h("p", { class: "muted small" },
            `${supportCategoryLabel(r.category)} · ${relativeTime(r.created_at)} (${formatDateTime(r.created_at)})`)),
        h("span", { class: `badge badge-support-${r.status}` }, supportStatusLabel(r.status))),
      h("p", { class: "support-message" }, r.message),
      h("p", { class: "small" },
        "From ", h("a", { href: `#/members/${r.user_id}` }, who),
        r.user_email ? ` · ${r.user_email}` : "",
        r.apartment_id && r.apartment_name
          ? h("span", {}, " · ", h("a", { href: `#/apartments/${r.apartment_id}` }, r.apartment_name))
          : " · no apartment",
        r.app_version ? ` · app ${r.app_version}` : ""),
      r.admin_note ? h("p", { class: "support-note small" }, h("strong", {}, "Note: "), r.admin_note) : null,
      h("div", { class: "row" },
        r.user_email
          ? h("a", {
              class: "btn btn-primary",
              href: `mailto:${encodeURIComponent(r.user_email)}?subject=${encodeURIComponent(replySubject)}`,
            }, "Reply by email")
          : null,
        h("button", { class: "btn", type: "button", onclick: () => void update(r) }, "Update status")));
  };

  const statusSelect = h("select", { "aria-label": "Status" },
    h("option", { value: "", selected: status === "" }, "All requests"),
    ...SUPPORT_STATUSES.map((s) => h("option", { value: s, selected: s === status }, supportStatusLabel(s))));
  statusSelect.addEventListener("change", () => { status = statusSelect.value as SupportStatus | ""; reload(); });
  const searchInput = h("input", { type: "search", placeholder: "Search subject, message, name or email", value: search, maxlength: 100 });
  const onSearch = debounce(() => { search = searchInput.value; reload(); }, 300);
  searchInput.addEventListener("input", onSearch);

  mount(root, h("div", { class: "page" },
    h("header", { class: "page-head" },
      h("div", {}, h("h1", {}, "Support"),
        h("p", { class: "muted" }, "Requests members send from the app (Help & Support → Send a request). Reply by email; status changes are recorded in the audit log."),
        counts)),
    h("div", { class: "filters", role: "search" },
      h("label", { class: "field grow" }, h("span", {}, "Search"), searchInput),
      h("label", { class: "field" }, h("span", {}, "Status"), statusSelect)),
    results,
    h("section", { class: "card" },
      h("h3", {}, "Support mailbox"),
      h("p", {}, "Members can still email support, and suspended accounts can only use email:"),
      h("p", { class: "mono-row" }, h("a", { href: `mailto:${SUPPORT_EMAIL}` }, SUPPORT_EMAIL), copyButton(SUPPORT_EMAIL)))));
  void load();
  return { refresh: load };
}
