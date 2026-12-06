import type { Me } from "../api";
import { errorMessage, isAccessLost } from "../lib/format";
import { errorState } from "../ui";

export interface Ctx {
  me: Me;
  /** Navigates to a hash route such as "#/members?q=ada". */
  go: (hash: string) => void;
  /** The session can no longer use the dashboard (revoked, suspended…). */
  accessLost: (err: unknown) => void;
}

export interface View {
  /** Reload data (live updates); keeps filters and page. */
  refresh?: () => void;
  dispose?: () => void;
}

/** Error panel; signs out when the account lost access. */
export function failure(ctx: Ctx, err: unknown, retry: () => void) {
  if (isAccessLost(err)) ctx.accessLost(err);
  return errorState(errorMessage(err), retry);
}
