import type { DutyTreeFailure, DutyTreeInfo } from 'jl4-client-rpc'

/**
 * What the Duty tree tab shows when `l4/dutyTree` fails: the server's sentence as it is, in
 * the place of the tree. A tree drawn before stays under it only when it is an edit that
 * failed, and the server says that it just cannot read the rule now.
 */
export function notDrawn(
  e: unknown,
  edited: boolean
): Pick<DutyTreeInfo, 'tree' | 'why' | 'keep'> {
  const data = (e as { data?: DutyTreeFailure } | undefined)?.data
  return {
    tree: null,
    why: e instanceof Error ? e.message : String(e),
    keep: edited && data?.unread === true,
  }
}
