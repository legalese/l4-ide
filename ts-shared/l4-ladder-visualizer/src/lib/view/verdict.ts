/** What the verdict bar says. Pure, so its wording is tested without a browser. */
import type { Verdict } from '@repo/ladder-core'

export type VerdictTone = 'holds' | 'fails' | 'open' | 'declined'

export interface VerdictText {
  readonly text: string
  readonly detail?: string
  readonly tone: VerdictTone
}

export function verdictText(
  verdict: Verdict | undefined,
  questionsLeft: number | undefined,
  declined?: string
): VerdictText {
  if (declined !== undefined)
    return { text: 'No answer', detail: declined, tone: 'declined' }
  switch (verdict) {
    case 'Holds':
      return { text: 'Holds', tone: 'holds' }
    case 'Complies':
      return { text: 'Complies', tone: 'holds' }
    case 'Fails':
      return { text: 'Does not hold', tone: 'fails' }
    case 'InBreach':
      return { text: 'In breach', tone: 'fails' }
    case 'NotApplicable':
      return { text: 'Does not apply', tone: 'open' }
    default:
      return {
        text: 'Not decided',
        ...(questionsLeft !== undefined && questionsLeft > 0
          ? {
              detail: `${questionsLeft} ${questionsLeft === 1 ? 'question' : 'questions'} left`,
            }
          : {}),
        tone: 'open',
      }
  }
}
