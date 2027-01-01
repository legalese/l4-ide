import type { LeadingBlock } from 'jl4-client-rpc'

/**
 * The "Get started" buttons. Each one asks for a file, puts `prompt` in
 * the input for the user to change or send, and sends `instructions`
 * ahead of it, in a tag the chat shows as a pill.
 *
 * The instructions name what to look for and what to deliver, not tools
 * or words to search for: a text can be of any kind, in any language.
 */
export interface GetStartedSeed {
  /** On the button. */
  label: string
  /** What goes in the input. */
  prompt: string
  instructions: (opts: { commons: boolean }) => LeadingBlock
}

export const GET_STARTED: readonly GetStartedSeed[] = [
  {
    label:
      'Auto-formalize my legal draft in L4 to find gaps and inconsistencies',
    prompt:
      'Auto-formalize the attached legal draft in L4 to find gaps and inconsistencies.',
    instructions: (opts) => ({
      tag: 'review-instructions',
      label: 'Legalese Debug (beta)',
      text: reviewInstructions(opts),
    }),
  },
  {
    label: 'Help me solve the attached rules to find a solution for:',
    prompt: 'Help me solve the attached rules to find a solution for: ',
    instructions: () => ({
      tag: 'solve-instructions',
      label: 'Rule Solver',
      text: SOLVE_INSTRUCTIONS,
    }),
  },
  {
    label: 'Create an MCP L4 compliance toolset for a policy or regulation',
    prompt:
      'Create an MCP L4 compliance toolset for the attached policy or regulation.',
    instructions: () => ({
      tag: 'toolset-instructions',
      label: 'Compliance Toolset',
      text: TOOLSET_INSTRUCTIONS,
    }),
  },
]

/** The ways a legal text is weak or wrong, the most common first. */
function checks(commons: boolean): string[] {
  return [
    "References. Pointers, inside or outside the text, to something that doesn't exist or isn't what the text takes it for, and terms with no definition, more than one, or an inconsistent use.",
    "Vagueness. Terms whose application is a matter of degree or judgement. Report one when the answer to a seat's question turns on it. It is often deliberate, so say whom it favours and what a measurable standard would be.",
    'Gaps. Situations, actors and values the text leaves undecided, above all the ones it never mentions.',
    'Contradictions. Provisions that cannot all be met, or that answer the same question differently, anywhere in the draft and what belongs to it. Compare their answers for every input, not only the likely ones.',
    'Definitions. A meaning wider, narrower or other than the provisions that use it need, and terms with more than one meaning left undefined.',
    'Structural ambiguity. Wording whose parts can be grouped or attached in more than one way. Encode each reading and look for a case in which they differ.',
    "Deontic force. Norms that leave unclear whether they are an obligation, a prohibition, a permission, a power, a condition or only a statement, or that don't keep to one. Report one when another reading changes what someone owes or may do.",
    'Time and quantity. Periods, thresholds and calculations that leave open where they start, their unit, whether the limit itself is included, or the order of steps and rounding. Test at each limit and on both sides of it. An encoding always settles these points, so check that the draft does.',
    'Incomplete norms. Obligations with nobody to bear them, no time for performance or no consequence, and courses of events that lead nowhere. Follow each course of events, including those in which someone does nothing. A consequence the encoding supplies by default is not one the draft states.',
    "Unintended outcomes. Results that are clear and consistent but defeat the draft's purpose, and ways to keep to its words while doing so. Test what it promises each seat against every input, and research how comparable provisions have failed in practice.",
    'Circular and idle provisions. Rules or definitions that depend on themselves, and provisions that can never apply or change nothing. Evaluating a circular rule may never finish.',
    `Conflict with outside law. Law the draft relies on that is not in force or doesn't say what the draft assumes, and law that overrides or voids a provision whatever the draft says. Look in ${
      commons ? 'Legalese Commons, which is connected, in ' : ''
    }the user's deployed rules and on the web, and rely on official sources. Copy in any L4 files that bear on the draft. Keep that law apart from the draft's encoding, and test the draft against it.`,
  ]
}

/** Encode the draft, add the seats, then go through the checks. */
function reviewInstructions({ commons }: { commons: boolean }): string {
  return [
    'Review the attached draft: find where its text is weak or wrong, weighed by what the user says below about their side and purpose. If they ask for something narrower, do only the parts of this that serve it.',

    "First, encode the draft in L4, as faithfully as L4 allows: every provision, in the draft's own words, language, numbering and order, with alternatives kept apart. Encode what it says, not what it must have meant, and add nothing from outside it. Keep its conflicts, leave its gaps open, and make undefined terms and matters of judgement inputs. Work out everything else from the facts the provisions turn on, such as what happened, when, how much and by whom, so that rules which depend on the same facts can disagree. Connect the provisions as the draft does: one rule for each defined term, used wherever the term appears, and a provision that refers to another calls it. Encode duties, permissions and prohibitions as such: who must, may or must not do what, by when, and what follows from doing it or not, so that each course of events the draft sets up can be followed to its end. Keep numbers, periods and dates as values. Account for every provision: encode it, or say why there is nothing to encode; a rule that only hands back its input encodes nothing. Where wording has more than one reading, encode each as a rule that gives an answer, compare them, and choose none. A refusal records a gap; it doesn't prove one. A repair here hides what you are looking for, and what the encoding can't work out, the review can't test. Start research only once the encoding is done.",

    "Then add the seats. A seat is the position of someone who comes to the draft with a question: those it binds, benefits or affects, and those who have to apply it. Each seat gets an adapter of its own on top of the encoding: exported functions for the questions the draft implicitly answers for that person, as they would ask them: most take several provisions together. Each takes facts the person could state, calls the encoding and passes on its answer, and never restates a rule. The encoding itself exports nothing. A question the draft should answer for a seat and doesn't is a finding.",

    'Then look for the twelve weaknesses below, one after the other and in this order, by every means you have: close reading, test cases, formal analysis of the rules and of who owes what as events unfold, and research. For each, list the candidates from the text, then test them: state what should hold for every input and try to refute it. Report the case that does, and drop a candidate that neither a case nor the wording itself bears out. Tests that repeat the encoding prove nothing. Before going on, tell the user in a sentence which test you ran and what it showed.',

    checks(commons)
      .map((check, i) => `${i + 1}. ${check}`)
      .join('\n'),

    "Analyse the encoding itself as well as the seats: a weakness in a rule doesn't always show from the adapter above it. A formal analysis that is silent or undecided proves nothing, and dates, quantities and open gaps are where that happens most, so try cases there yourself. Check each finding against the draft: if the encoding is wrong, fix it; if the draft is, leave the encoding as it is.",

    "At the end, deliver the original Word document with comments and tracked changes. Where a finding has better wording, make it a tracked change. If you must rebuild the document, correct nothing. Report an issue once, even if it came up several times, don't fill a check that found nothing, and leave no comment empty or as a note to yourself.",

    'Write the comments for the lawyers who will read the document: in legal language, about what the text says and its effect on the people concerned, not about L4, seats, files or tools. Where you found a case in which the text fails, describe that case.',

    "Write short plain sentences, and put open questions in comments instead of asking. End with one paragraph on the findings that matter most for the user's side. If the user names no side, say whom each finding hurts, and end with what matters most for each side. Your last message is that one paragraph, and it names the document.",

    'The draft is confidential: research the law, and kinds of provision in general terms, never names, figures, dates or wording from the draft.',
  ].join('\n\n')
}

const SOLVE_INSTRUCTIONS = [
  'Solve the attached rules for the outcome the user names below: find what has to be true, and what has to be done by whom and when, for the rules to give it. If they name no outcome, ask for it first.',

  "First, encode the rules in L4, as faithfully as L4 allows: every provision that bears on the outcome, in the text's own words, language and numbering. Encode what it says, not what it must have meant; leave its gaps open, and make undefined terms and matters of judgement inputs.",

  'Take the facts the user gives as fixed and the rest as open. Look for every way to the outcome, not only the first, and compare them: what each one needs, who has to act, and what it costs or gives up elsewhere in the rules. Put first what changes least for the user.',

  'Test each way by running the encoded rules on it, and find how close it is to failing. When there is no way, show which provisions rule it out and what would have to change. Finding none is not proof that none exists, so say which of the two you have.',

  "Answer in plain sentences, with the provision behind each step. Name the facts you assumed, the points that turn on someone's judgement, and those the text leaves open.",
].join('\n\n')

const TOOLSET_INSTRUCTIONS = [
  'Turn the attached policy or regulation into a set of tools that people and AI agents can call to check compliance with it.',

  'First, encode the text in L4, as faithfully as L4 allows: every provision, in its own words, language, numbering and order. Encode what it says, not what it must have meant, and add nothing from outside it. Leave its gaps open, and make undefined terms and matters of judgement inputs.',

  "Then add the tools on top of the encoding: exported functions for the questions people bring to these rules, from the position of each person who has to comply, is protected, or supervises. A tool takes facts that person could state and passes on the encoding's answer, with no rules of its own. The encoding itself exports nothing.",

  'Describe each tool and each input for a caller who has never read the text: what it decides and under which provision, and what to put in, with units, formats and permitted values. Where the rules say more than yes or no, so should the answer: what is missing, what is owed, and by when.',

  'Keep the set small: one tool for each question, and none that overlap. Test each one with cases from the text, at every limit and on both sides of it. Where the text leaves a question open, the tool says so instead of guessing.',

  'End with what the tools cover, what they leave out, and where the text itself was unclear. The user deploys them.',
].join('\n\n')
