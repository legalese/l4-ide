/** What the circle at the end of the ladder says. Pure, so its wording is tested without a
 *  browser. */
import type { Verdict } from '@repo/ladder-core'

export interface Lamp {
  readonly tone: 'yes' | 'no' | 'unk'
  readonly label: string
  readonly detail?: string
}

export function lampOf(
  verdict: Verdict | undefined,
  questionsLeft: number | undefined,
  declined?: string,
  stopsAt?: { readonly missing: readonly string[] },
  refusesWith?: string
): Lamp {
  if (declined !== undefined) return { tone: 'unk', label: 'no answer' }
  // evaluation refuses on these answers: the rule gives none, and says why
  if (refusesWith !== undefined)
    return { tone: 'unk', label: 'no answer', detail: refusesWith }
  // evaluation stops at a CONSIDER with no branch for the case: the rule gives no answer
  if (stopsAt)
    return {
      tone: 'unk',
      label: 'no answer',
      ...(stopsAt.missing.length > 0
        ? { detail: `no branch for ${stopsAt.missing.join(' or ')}` }
        : {}),
    }
  switch (verdict) {
    case 'Holds':
      return { tone: 'yes', label: 'holds' }
    case 'Complies':
      return { tone: 'yes', label: 'complies' }
    case 'Fails':
      return { tone: 'no', label: 'does not hold' }
    case 'InBreach':
      return { tone: 'no', label: 'in breach' }
    case 'NotApplicable':
      return { tone: 'unk', label: 'does not apply' }
    default:
      return {
        tone: 'unk',
        label: 'not decided',
        ...(questionsLeft !== undefined && questionsLeft > 0
          ? {
              detail: `${questionsLeft} ${questionsLeft === 1 ? 'question' : 'questions'} left`,
            }
          : {}),
      }
  }
}
