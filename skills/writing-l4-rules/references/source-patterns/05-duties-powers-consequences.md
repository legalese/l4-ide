# 5. Duties, powers and consequences

One area of the phrasebook. The index, the preamble and the other ten areas are in
[source-patterns.md](../source-patterns.md).

<a id="e5-1"></a>

## 5.1 "may be granted", "may be made", "may be revoked" — the passive `may`

**If the source says**

> `-- "8.--(1) Probate may be granted to any executor appointed by a will."`
>
> — `jl4/examples/canon/sg/succession/sg-paa.l4:432`, encoded at `:450` as
> `` `probate may be granted to` p MEANS … ``, a `GIVETH A BOOLEAN`.

**It is doing** stating an **eligibility test**, not conferring a permission. Read who holds the
permission: in "the applicant may be granted a licence", the applicant is the grammatical subject
but the _object_ of the granting. Whatever discretion there is belongs to the Registrar, and the
sentence in front of you is about whether this applicant is inside the class the Registrar may
grant to. The same is true of "an order may be made", "a caveat may be entered", "registration may
be revoked".

**Write** a `GIVETH A BOOLEAN` decision, in the source's own words, with no deontic in it. The
corpus does this twice over: `` `probate may be granted to` `` above, and
`` `registration may be granted` person … `` (`jl4/examples/canon/uk/bna-1981/bna.l4:461`).

```l4
-- 6.—(1) The applicant may be granted a licence if the applicant is 18 years
--        of age or older and has not been disqualified under section 9.
@ref Licensing Act s 6(1)
GIVEN `the person` IS AN Applicant
GIVETH A BOOLEAN
`s 6(1) — a licence may be granted to` `the person` MEANS
        `the person`'s `age in years` AT LEAST 18
    AND NOT `the person`'s `been disqualified under section 9`
```

_(Neither feature; checked on the section-`GIVEN` binary, exit 0.)_

**Reach for `MAY` only where the section goes on to say what the office-holder may do**, and then
the `PARTY` is that office-holder — never the person the passive put in front:

```l4
@ref Licensing Act s 6(1)
GIVEN `the person` IS AN Applicant
GIVETH A DEONTIC `A party under this Part` `An act under this Part`
`s 6(1) — the Registrar may grant a licence to` `the person` MEANS
    IF   `s 6(1) — a licence may be granted to` `the person`
    THEN PARTY  `the Registrar of Licences`
         MAY    `grant a licence to the applicant`
         WITHIN 30
    ELSE FULFILLED
```

`GIVETH A DEONTIC` takes two **type** names, and both may be backticked multi-word names, as here.

**Not** `PARTY the-applicant MAY be-granted-a-licence`, which is what the mechanical rule
"statutory _may_ → `MAY`" produces on this sentence. It puts the permission in the wrong party's
hands, and it turns a constitutive test — the thing every later section will want to consult as a
boolean — into a deontic that cannot be `EQUALS`-compared and has to be exercised with `#TRACE`.

**The tell.** Ask _who is permitted to do what_. If the answer is "nobody in this sentence — it says
when a thing is permissible", it is a boolean. Active voice with a named actor ("the Registrar may
refuse an application", "the tenant may terminate") is the real permission.

**See** [regulative.md](../regulative.md) for `MUST`/`MAY` polarity, and
[drafting-patterns.md](../drafting-patterns.md), "Mandatory vs discretionary", whose Part I / Part II
examples are both _active_ — "the court shall make an order" / "the court may make an order" — which
is why they do not raise this trap and this entry does.

---

<a id="e5-2"></a>

## 5.2 "shall", "must" — the duty, and the "must" that is only a condition

**If the source says**

> `"Upon the grant of any probate or letters of administration, the grantee shall take an oath in the prescribed form, faithfully to administer the estate and to account for the same."`
>
> — Probate and Administration Act 1934 s 28(1), quoted at
> `jl4/examples/canon/sg/succession/cleanroom/probate-administration-act.l4:2716`

**It is doing** one of two quite different jobs, and the whole encoding turns on which. Either it
**imposes a duty** — there is a party who owes it, an act they owe, and an omission that is a wrong
— or it states a **condition** that some other rule consults, in which case the sentence has no
addressee and nothing turns on omission. The corpus states the test from the duty's side at
`probate-administration-act.l4:2684-2688`: "the difference between 'shall' and 'may' is the only
thing some of them decide. A constitutive predicate cannot carry that difference: it is TRUE or
FALSE either way." Read that backwards for the other case: where nothing turns on the difference, a
predicate carries everything the sentence decides.

**Three questions, in order.** Does the sentence name a **party**? Does it name an **act** that
party performs? Would **omitting** the act have a consequence this encoding is meant to produce?
Three yeses is a duty; anything else is a boolean. The corpus records a "no" at each of the first
and third. On the first, `jl4/examples/legal/ny-environmental-7.3.l4:211-213`: "The following two
functions are implemented as passive evaluations as no actor is defined in the text. It might be an
implied obligation of the commission to act, but it is not written as such." On the third,
§ 227.100(a)(4) — "The issuer complies with the requirements in section 4A(b) of the Securities Act
… and the related requirements in this part"
(`source/part227.txt:120` of the `us/regcf` subject in `legalese/commons`) — is a duty imposed by another statute,
but _here_ it is a condition of an exemption, so the encoding reads it off a record as a `BOOLEAN`
field (`regcf-denovo.l4:1535-1536`, over the field declared at `:832`) and it is no obligation at
all.

**Write** the duty as the five-keyword rule, and the condition as an ordinary predicate. Both of
these are one file:

```l4
-- (a) A DUTY: a named party, a named act, and an omission that is a breach.
@ref Probate and Administration Act 1934 s 28(1)
GIVETH A DEONTIC `A party under this Part` `An act under this Part`
`s 28(1) — the grantee shall take an oath` MEANS
    PARTY `the grantee`
    MUST  `take an oath in the prescribed form`
    HENCE FULFILLED

-- (b) NOT A DUTY: "no grant shall be made unless the applicant has attained
--     21 years of age" names no actor and no act -- it is a CONDITION on a
--     later rule, so it is a BOOLEAN.
@ref Probate and Administration Act 1934 s 6(2)
GIVEN `the applicant's age in years` IS A NUMBER
GIVETH A BOOLEAN
`s 6(2) — a grant may be made to the applicant` `the applicant's age in years` MEANS
    `the applicant's age in years` AT LEAST 21
```

_(Probe `d01-shall-duty.l4`, exit 0, no errors. `PARTY`, `MUST` and the act name are the only
required parts; `WITHIN`, `HENCE` and `LEST` all default — see [regulative.md](../regulative.md).)_

**Not** a duty for the sake of fidelity to the word "shall". Everything downstream gets harder: an
obligation is a `DEONTIC` value, and a `DEONTIC` cannot be `EQUALS`-compared, so the assertion you
reach for does not run —

```
assertion could not be evaluated:
Trying to check equality on types that do not support it
These were the values you tried to compare:
  PARTY `the grantee` MUST `take an oath in the prescribed form` HENCE FULFILLED
  FULFILLED
```

at Error severity, exit 1 (probe `d01b-anti-deontic-equals.l4`). Duties are exercised with `#TRACE`,
not asserted; a condition wrongly promoted to a duty takes its own assertions with it. This is not a
general warning about structured values: records, `LIST`s and `EITHER` values all compare fine, and
the only other thing that draws the same diagnostic is a function value, printed as `<function>`
(measured 2026-09-05, probe `v-equals-types.l4`).

**See** entry [5.12](#e5-12) for the sentence whose subject is a thing ("is due", "is payable"), which fails the first of the three questions in a way that still type-checks, and entry [5.14](#e5-14) for the sentence whose subject is the beneficiary ("must receive"), which names a party who is not the one who acts; [regulative.md](../regulative.md), "The five-keyword skeleton" and the `HENCE`/`LEST` default
table, and [drafting-patterns.md](../drafting-patterns.md), "Exercising a DEONTIC", for the
assert-the-boolean, trace-the-deontic division of labour.

---

<a id="e5-3"></a>

## 5.3 "must not", "shall not", "no person shall" — the prohibition

**If the source says**

> `@ref § 227.206(a) last sentence — "No solicitation or acceptance of money or other consideration ... is permitted until the offering statement is filed"`
>
> — `jl4/examples/canon/us/regcf/cleanroom/regcf-denovo.l4:2068`, encoded at `:2078-2082`

**It is doing** forbidding an act, which is not the same as obliging an omission: for a prohibition,
**doing the act is the failure**, and the deadline passing quietly is the good outcome. `SHANT`
carries that polarity. `MUST NOT` is accepted and behaves identically (probe `d02c-mustnot.l4`: the
same event produces the same breach record under both spellings). A residual prints either of them
back as `MUST NOT`.

**Write** `SHANT`, with the offence-creating words in the `BECAUSE` string, and — this is the part
that goes wrong — **no `WITHIN` unless the source states a period**:

```l4
-- UNDEADLINED: the rule states no period, so the prohibition holds for the
-- life of the contract.
@ref 17 CFR 227.204(a)(1)
GIVETH A DEONTIC `Reg CF party` `Reg CF act`
`the issuer must not advertise the terms of the offering` MEANS
    PARTY `the issuer`
    SHANT `advertise the terms of the offering`
    HENCE FULFILLED
    LEST  BREACH BY `the issuer`
          BECAUSE "§ 227.204(a)(1): the terms of the offering were advertised"
```

_(Probe `d02-shant.l4`, exit 0. Advertising at 400 gives `DEONTIC BREACHED` with that reason. With
no event at all the trace prints the standing prohibition back, `PARTY … MUST NOT … HENCE FULFILLED
LEST (BREACH …)` — probe `d02b-shant-noevent.l4`.)_

**Not** a `WITHIN` borrowed from a neighbouring rule. **`SHANT … WITHIN n` sunsets at `n`**: after
the deadline the prohibition is spent and the act is free. The same file, same events, with
`WITHIN 365` added and the act at 400, returns `FULFILLED` (probe `d02-shant.l4`, second trace).
This is not hypothetical — `jl4/examples/canon/us/regcf/regcf.l4:636-639` records it as a defect that
shipped and was removed, in the encoder's own words:

```text
`SHANT ... WITHIN n` SUNSETS at n, so the borrowed deadline made
the prohibition expire after a year and an issuer advertising on day 400
evaluated to FULFILLED. Removed 2026-07-28. An unqualified SHANT holds for
the life of the contract, which is what the rule says.
```

**Not** a boolean `` `the issuer did not advertise` `` either, where the source creates an offence or
a contractual default: a prohibition that nobody can breach produces no breach record, and the
`BECAUSE` string is the only part of the encoding an auditor reads.

**See** [regulative.md](../regulative.md), "Deontic modals" for the keyword and "`HENCE` and `LEST`
— the success and failure paths", whose table is where the polarity actually lives, and "`WITHIN` —
deadlines"; entry [4.3](04-dates-and-periods.md#e4-3) for the unit the number does not carry; entry
[5.7](#e5-7) for what to do with the penalty the prohibition attracts; and entry [5.16](#e5-16) for
"must not be required to", which looks like a prohibition and is a property of the routes.

---

<a id="e5-4"></a>

## 5.4 "the court may", "the tenant may terminate" — the active permission

**If the source says**

> `"the LEST arm is therefore a PERMISSION and not a penalty — s 55(1) says letters "may be granted to the Public Trustee" — so it is a MAY, and an unexercised MAY collapses to FULFILLED rather than to a breach"`
>
> — the encoding's note at
> `jl4/examples/canon/sg/succession/cleanroom/probate-administration-act.l4:2752-2755`, on
> Probate and Administration Act 1934 s 55(1)(c)

**It is doing** conferring a power on a **named actor** — the mark of the real permission, and what
separates this from the passive "may be granted" of entry [5.1](#e5-1). Not exercising it is not a
wrong, so an unexercised `MAY` is `FULFILLED`, not a breach. That is the whole content of
"discretionary": the contrast the corpus draws at `probate-administration-act.l4:2783-2786` is
between s 18(1) and s 25(2), which are permissive, and s 27, "the one place in this Act where a
further grant is compelled."

**Write** `MAY`, with the office-holder as the `PARTY`:

```l4
@ref Probate and Administration Act 1934 s 55(1)(c)
GIVETH A DEONTIC `A party under this Act` `An act under this Act`
`s 55(1) — letters of administration may be granted to the Public Trustee` MEANS
    PARTY  `the court`
    MAY    `grant letters of administration with or without the will annexed to the Public Trustee`
    WITHIN 30
```

_(Probe `d03-may.l4`, exit 0. Two traces: the court grants at 10 → `FULFILLED`; the court never
acts and the clock is advanced past the deadline with `(WAITUNTIL 31)` → `FULFILLED`. A
permission cannot be breached by not using it.)_

**Not** `MUST`, on the theory that a court told it "may" act will act. The identical rule written
`MUST`, on the identical events, breaches:

```
DEONTIC BREACHED:
  party
    NEVERMATCHESPARTY
  who did action
    NEVERMATCHESACT
  at
    31
  surpassed the deadline of party
    `the court`
  who had to do obligatory action
    MUST `grant letters of administration with or without the will annexed to the Public Trustee`
  before their deadline, which was at
    30
```

(probe `d03b-may-as-must.l4`, exit 0 — a breach in a trace is a **result**, not an error, so nothing
in the exit code tells you the modality is wrong). `NEVERMATCHESPARTY` and `NEVERMATCHESACT` are the
sentinels for "the deadline expired and nothing matched"; read them as "nobody did it".

**See** [drafting-patterns.md](../drafting-patterns.md), "Mandatory vs discretionary", whose Part I /
Part II housing-possession pair is the same contrast in one statute; [regulative.md](../regulative.md)
for the `HENCE`/`LEST` defaults that make a `MAY` benign; entry [5.1](#e5-1) for the passive "may",
which is not this; and entry [5.17](#e5-17) for "the tenant may terminate" where the lease itself is
encoded: a `MAY terminate` there records a right and ends nothing.

---

<a id="e5-5"></a>

## 5.5 "is entitled to", "is not required to", "it shall not be necessary"

**If the source says**

> `DECIDE \`entitled to be registered under subsection (4)\` person IF …`
>
> — `jl4/examples/canon/uk/bna-1981/bna.l4:433`, on British Nationality Act 1981 s 1(4); and, for the
> negative, `` `s 64(1) — it shall not be necessary for the Public Trustee to give notice of his
intention to distribute the estate` `` at
> `jl4/examples/canon/sg/succession/cleanroom/probate-administration-act.l4:2678`

**It is doing** stating a **status**, not conferring a power. "Is entitled to" says the applicant is
inside a class; whatever the office-holder then does about it is a separate provision. "Is not
required to" and "it shall not be necessary" say a duty **does not arise** — which is a fact about
the world, not a permission to omit. Both are booleans. The corpus is explicit about keeping them
apart: `bna.l4:24-27` encodes subsections (3), (3A) and (4) as "BOOLEAN entitlement predicates …
with the s 41A good-character restriction as a separate grant-gate predicate, not folded into the
s 1 entitlements."

**Write** the entitlement as one predicate and the gate on acting upon it as another, so a reader
can see which provision each belongs to:

```l4
-- (a) THE ENTITLEMENT. A right is a BOOLEAN test, not a permission.
@ref British Nationality Act 1981 s 1(4)
GIVEN person IS A PersonProfile
GIVETH A BOOLEAN
DECIDE `entitled to be registered under subsection (4)` IF
        person's `born in the United Kingdom after commencement`
    AND person's `the first ten years of that person's life`

-- (c) "it shall not be necessary to ..." -- a negative duty is also a BOOLEAN:
--     the duty simply does not arise.
@ref Probate and Administration Act 1934 s 64(1)
GIVEN `the total value of the property administered by the Public Trustee` IS A NUMBER
GIVETH A BOOLEAN
`s 64(1) — it shall not be necessary to give notice of intention to distribute`
        `the total value of the property administered by the Public Trustee` MEANS
    `the total value of the property administered by the Public Trustee` AT MOST 10_000
```

_(Probe `d04-entitled.l4`, exit 0, three assertions satisfied. The middle predicate, the s 41A
grant gate, takes the entitlement as an ordinary `BOOLEAN` parameter and conjoins the character
requirement — the shape at `bna.l4:458-463`.)_

**Not** an entitlement written as the holder's permission. `` PARTY `the applicant` MAY `be
registered as a British citizen` `` is the wrong party (entry [5.1](#e5-1)) and it also takes the
predicate out of reach of the assertions that prove it:

```
An ASSERT directive is expected to be of type

  BOOLEAN

but is here of type

  DEONTIC OF Applicant, `An act under this Act`
```

exit 1 (probe `d04b-entitled-as-deontic.l4`). The `OF` in that printed type is how the checker
renders an applied type constructor; it is not something you write.

**Not** a `MAY` for "is not required to". A permission to omit and a duty that never arose are
different legal animals and they export differently — entry [2.1](02-conditions-and-logic.md#e2-1)
makes the same point about exemptions, with the corpus's own words.

**See** [drafting-patterns.md](../drafting-patterns.md), "Constitutive limbs (the predicate tree)";
entry [5.1](#e5-1) for the passive "may", the commonest way an entitlement gets mis-encoded.

---

<a id="e5-6"></a>

## 5.6 "if P fails to do so, P must …" — the reparation that follows a breach

**If the source says**

> `"If the investor fails to reconfirm his or her investment within those five business days, the intermediary within five business days thereafter must: …"`
>
> — `17 CFR 227.304(c)(1)`, at
> `source/part227.txt:632` of the `us/regcf` subject in `legalese/commons`, encoded at
> `jl4/examples/canon/us/regcf/cleanroom/regcf-denovo.l4:2384-2404`, which the encoder calls "the richest
> deontic chain in the part: notice -> reconfirm within five business days -> else cancel, notify
> and refund within a further five" (`:2386-2387`)

**It is doing** attaching a **second obligation** to the failure of the first. Legal drafting
chains these routinely, and the chain is the point: a failure at step one does not end the matter,
it opens step two, and only a failure at the last step is a wrong nobody can cure. `LEST` is that
link. `HENCE` is its opposite — the obligation that follows **performance**.

**Write** the chain nested, one `LEST` per rung, and let only the last rung reach `BREACH`:

```l4
@ref 17 CFR 227.304(c)(1)
GIVETH A DEONTIC `Reg CF party` `Reg CF act`
`the material change reconfirmation chain` MEANS
    PARTY  `the intermediary`
    MUST   `give or send the investor notice of the material change`
    WITHIN `five business days`
    HENCE  ( PARTY  `the investor`
             MUST   `reconfirm the investment commitment`
             WITHIN `five business days`
             HENCE  FULFILLED
             LEST   ( PARTY  `the intermediary`
                      MUST   `direct the refund of investor funds`
                      WITHIN `five business days`
                      HENCE  FULFILLED
                      LEST   BREACH BY `the intermediary`
                             BECAUSE "§ 227.304(c)(1)(ii): the refund was not directed within five business days of the failure to reconfirm" ) )
    LEST   BREACH BY `the intermediary`
           BECAUSE "§ 227.304(c)(1): the investor was not given notice of the material change"
```

_(Probe `d05-fails-to.l4`, exit 0, three traces. Everyone performs → `FULFILLED`. The investor lets
the reconfirmation period lapse and the intermediary refunds in time → `FULFILLED`, by the second
rung. Nobody refunds → `DEONTIC BREACHED … BECAUSE "§ 227.304(c)(1)(ii) …"`, naming the rung that
failed.)_

`` `five business days` `` in that snippet is **not** a unit the language understands. `WITHIN` takes
a bare number here (`IMPORT periods` has no word for business days); this is an ordinary definition
sitting in the same file —

```l4
GIVETH A NUMBER
`five business days` MEANS 5
```

— which is how one period is recorded once and read at three depths of the chain. Copy the chain
without it and the file does not check: `I could not find a definition for the identifier` /
`` `five business days` ``, once per `WITHIN`, exit 1 (measured 2026-09-05, probe
`v-fbd-undefined.l4`). Entry [4.3](04-dates-and-periods.md#e4-3) has the bare-number form and the
reason `WITHIN 5 days` — and, since the `OF` anchor was built on 2026-09-15, `WITHIN 5 days OF …`
too — checks only once `days` is defined. `IMPORT periods` defines it, as a calendar period, which
runs only on a trace that starts at a date; a business day is none of its words.
On a trace that starts at a date, that `5` counts calendar days, which is the mistake entry
[4.10](04-dates-and-periods.md#e4-10) names under **Not**: with 25 December 2026 and 1 January
2027 holidays, a reconfirmation on Wednesday 30 December 2026, three business days after a notice
on Thursday the 24th, is six calendar days after it, so the `5` counts it late and the chain moves
on to the refund duty. To count business days, compute each rung's last day with the `calendar`
library and anchor its `WITHIN 0 OF` on it, as entry 4.10 describes, counting from `THE ARMING` on
the notice, `THE JOIN` on the reconfirmation and `THE DEADLINE` on the refund.
Under a `MUST`'s `LEST`, `THE JOIN` is refused, and the refusal offers `THE DEADLINE` or `THE ARMING` instead.
Passed to `add business days`, or to `PLUS` as in `THE JOIN PLUS 5`, it also makes `l4 run` report the function it is passed to as ambiguous (`check/ambiguous-identifier`, naming `add business days`, or `__PLUS__` for `PLUS`); with `add business days` that error comes before the refusal (`check/lifecycle-unavailable`), so fix the anchor, not the call.
Anchoring the refund rung on `THE DEADLINE` clears both.
So does `THE ARMING`, but on the refund rung that is the day of the notice, so a refund on Monday 11 January 2027, the fifth business day after a reconfirmation deadline of 4 January, is reported as breached, with no error.
(Measured 2026-12-06 with the `l4` of prerelease `unstable-20261206-2dfaca0`, and again with that of `unstable-20261206-d9bbb37`, which gives the same output.)

The snippet is the corpus chain with one rung dropped for length — the corpus interposes a duty to
notify the investor of the cancellation before the refund duty, and guards the reconfirmation with
`PROVIDED commitment's \`reconfirmed within five business days of receipt of the notice\``. Give
**every** rung its own `BECAUSE`: the breach record carries one reason, and it is the only place the
trace says which limb of a chain several rungs deep gave way.

**Not** the reparation hung on `HENCE`. The keywords are easy to swap and the type-checker cannot
tell them apart, so the file runs and the answers invert: with the refund duty on `HENCE`, an
investor who **does** reconfirm, in time, triggers a refund duty and the un-refunded case reads

```
DEONTIC BREACHED:
  party
    NEVERMATCHESPARTY
  who did action
    NEVERMATCHESACT
  at
    20
  surpassed the deadline of party
    `the intermediary`
  who had to do obligatory action
    MUST `direct the refund of investor funds`
  before their deadline, which was at
    7
```

(probe `d05b-hence-swap.l4`, exit 0 — performing the duty produced the breach). **Not** the
consequence written as a second, free-standing rule: nothing then connects it to the failure, and a
trace of the first rule stops at `BREACH` without ever reaching it.

**See** [regulative.md](../regulative.md), "`HENCE` and `LEST` — the success and failure paths" (its
table gives the defaults per modal, which is where the polarity actually lives), and "Recursive
obligations" for a chain that re-emits itself — `jl4/examples/legal/promissory-note.l4:88-127` is
that shape, three rungs deep: pay, then pay with penalty, then pay everything outstanding.

---

<a id="e5-7"></a>

## 5.7 "commits an offence and is liable to a fine not exceeding $1,000"

**If the source says**

> `"Any person who, without lawful authority, removes or attempts to remove from Singapore any portion of the property of which a receiver has been appointed under section 39, or destroys, conceals, or refuses to yield up the same to the receiver, shall be guilty of an offence and shall be liable on conviction by a Magistrates' Court to a fine not exceeding $1,000 or to imprisonment for a term not exceeding 6 months or to both."`
>
> — Probate and Administration Act 1934 s 42, at
> `PAA1934.txt:842-853` (the `pdftotext -layout` rendering legalese/commons's `subjects/sg/succession/encodings/cleanroom-2026-08/source/fetch-sso.py` re-creates byte for byte), whose running
> header between `:845` and `:849` the quotation elides. **No offence in `jl4/examples/legal/` and `jl4/examples/canon/`
> is encoded**. The word "offence" appears there in exactly three `.l4` files, and in each it
> is a scope-out: that module lists "the s 42 offence" among the provisions it deliberately leaves
> out (`probate-administration-act.l4:2884-2885`), as does its earlier draft (`sg-paa.l4:1082`), and
> the Jersey charities module puts "offences" out of scope in its opening note
> (`jl4/examples/canon/je/charities-2014/charity-test.l4:21-23`). The count is of
> `jl4/examples/legal/` and `jl4/examples/canon/` only. `jl4/experiments/`, which entry [5.10](#e5-10) draws on for the
> housing grounds, holds offence vocabulary of its own — `macma2.l4` declares an `Offence` type and
> predicates over it — but no offence-creating rule: not one of its files that mentions an offence
> carries a `SHANT` or a `MUST NOT`. The pattern below is therefore written from the source, not
> lifted from an encoding.

**It is doing** three separable things in one sentence, and they take three different shapes.
**(1)** It forbids conduct — regulative. **(2)** It says the conduct constitutes an offence, which
is a test over elements — constitutive. **(3)** It fixes the **maximum** sentence, which bounds a
discretion the court exercises; the sentence actually passed is a fact about a case, not a
consequence the rules compute.

**Write** all three, and keep the ceiling a ceiling:

```l4
-- (2) THE OFFENCE. Whether the conduct IS the offence is constitutive: a
--     BOOLEAN over the elements the section states.
@ref Probate and Administration Act 1934 s 42
GIVEN c IS A `Conduct under section 42`
GIVETH A BOOLEAN
DECIDE `s 42 — guilty of an offence` IF
        c's `acted without lawful authority`
    AND (   c's `removed or attempted to remove from Singapore property of which a receiver was appointed under section 39`
         OR c's `destroyed, concealed or refused to yield up the property to the receiver` )

-- (3) THE PENALTY IS A CEILING, NOT AN AMOUNT. "not exceeding $1,000" bounds
--     the court's discretion; the sentence actually passed is an input.
@ref Probate and Administration Act 1934 s 42
GIVETH A NUMBER
`the section 42 maximum fine in Singapore dollars` MEANS 1_000
```

_(Probe `d06-offence.l4`, exit 0, three assertions satisfied. The full probe adds the prohibition —
``PARTY `any person` SHANT `remove from Singapore …` … LEST BREACH BY … BECAUSE "s 42: …"`` — and
a `` `s 42 — the fine is within the maximum` `` predicate that tests a sentence against the ceiling,
satisfied at 500 and refuted at 1,500.)_

**Not** a duty to pay the maximum. Written as ``MUST `pay a fine` 1_000``, an offender
fined $500 by the court — a sentence s 42 plainly permits — who pays it in full produces

```
DEONTIC BREACHED:
  BREACH
  BY `the offender`
  BECAUSE "s 42: the fine was not paid"
```

(probe `d06b-fine-as-duty.l4`, exit 0; quoted without the `AT` line that `l4 run` adds after the reason, the instant the breach took effect). The encoding has converted a maximum into a tariff and a
lawful sentence into a default. **Not** a deadline for paying it either, unless the section gives
one — see entry [5.9](#e5-9).

**Note what you are taking on.** Offence provisions bring in the criminal standard of proof, mental
elements ("wilfully", "knowingly"), defences and sentencing practice, none of which the shape above
models. If the scope of the encoding is civil liability or compliance, say in the module's own
comments that offences are out of scope, as the corpus does, rather than encoding a fragment of one.

**See** entry [5.3](#e5-3) for the prohibition half; [drafting-patterns.md](../drafting-patterns.md),
`Statutory tables as DATA`, the shape to reach for where the penalties are a schedule of rows
rather than one ceiling.

---

<a id="e5-8"></a>

## 5.8 "by giving five business days' notice" — the notice, and the period it opens

**If the source says**

> `@ref § 227.304(b)(3) — "at least five business days after the notice ... is provided"`
>
> — `jl4/examples/canon/us/regcf/cleanroom/regcf-denovo.l4:2353`, beside the three things the notice must
> say at `:2353-2359`

**It is doing** two things a drafter writes as one clause. The notice has **contents** the law
prescribes — constitutive, a predicate over what it said. And giving it **starts a clock**: the
period runs from the notice, not from the start of the relationship. In a contract the same
sentence usually does a third thing, conferring the power to give the notice at all ("either party
may terminate by giving 14 days' written notice"), which is entry [5.4](#e5-4)'s `MAY`, or, where the
contract that it ends is encoded too, the notice line of entry [5.17](#e5-17).

**Write** the contents as a predicate, hang it on the notice act as a `PROVIDED` guard, and put the
period **inside** the `HENCE`, where the clock re-anchors at the event:

```l4
@ref 17 CFR 227.304(b)(2)-(3)
GIVEN n IS A Notice
GIVETH A DEONTIC `Reg CF party` `Reg CF act`
`the early-close notice and the period it opens` MEANS
    PARTY  `the issuer`
    MUST   `give notice of the new, anticipated deadline of the offering`
           PROVIDED `304(b)(2) — the early-close notice says what it must` n
    WITHIN 30
    HENCE  ( PARTY  `the investor`
             MAY    `cancel the investment commitment`
             WITHIN `five business days` )
    LEST   BREACH BY `the issuer`
           BECAUSE "§ 227.304(b)(2): the early-close notice was not given, or did not say what (i) to (iii) require"
```

_(Probe `d07-notice.l4`, exit 0. The notice is given at 20 and the clock advanced to 24; the
residual prints ``PARTY `the investor` MAY `cancel the investment commitment` WITHIN 1 HENCE
FULFILLED`` — one day left of the five, counted from the notice. That `WITHIN 1` is the whole
point of nesting.)_

A notice that does not say what the law requires **is not a notice**: the `PROVIDED` guard rejects
the event, the outer deadline runs on, and the outer `LEST` fires. Measured — the same rule given
`` `a notice that omits the cancellation right` ``, the notice event at 20 and the clock advanced to
31 (probe `d07c-bad-notice.l4`, exit 0; the `AT 30` line is from a reduced copy of the rule, run on an `l4` that includes the change of smucclaw/l4-ide#1167):

```text
DEONTIC BREACHED:
  BREACH
  BY `the issuer`
  BECAUSE "§ 227.304(b)(2): the early-close notice was not given, or did not say what (i) to (iii) require"
  AT 30
```

That is usually the right legal answer, and it is why the contents predicate belongs on the act
rather than in a separate rule nobody consults.

**Not** the two duties laid side by side. Written flat —

```l4
`the notice and the reconfirmation window, flattened` MEANS
    (PARTY `the issuer`   MUST `give or send the investor notice of the material change` WITHIN 30
                          HENCE FULFILLED LEST BREACH)
    RAND
    (PARTY `the investor` MUST `reconfirm the investment commitment` WITHIN 5
                          HENCE FULFILLED LEST BREACH)
```

— both clocks start at the trace's own `AT 0`, so the second party's window closes on day 5 whatever
the notice does. On events the nested form fulfils (notice at 20, reconfirmation at 24), the
flattened form returns `DEONTIC BREACHED`, naming `the investor`'s deadline of 5, missed and seen
at the notice on day 20, and the nested one `FULFILLED` — the two directives are in one file,
probe `d07b-notice-flat.l4`, exit 0; the flattened form re-measured on 2026-12-09, after a plain
`LEST BREACH` came to name the party as a missing `LEST` does. `RAND` is for duties that genuinely
run in parallel; a period measured from an event is not one of them.

**See** [regulative.md](../regulative.md), "PROVIDED and action patterns — reference and wildcard matching", and
"Composition: `RAND` and `ROR`"; entry [4.3](04-dates-and-periods.md#e4-3) for the unit that `WITHIN
5` does not record — "five business days" and "five days" are the same `5` here, and only your
comment says which — and entry [5.6](#e5-6) for the `` `five business days` `` definition the block
above depends on.

---

<a id="e5-9"></a>

## 5.9 "shall …", with no time stated

**If the source says**

> `"the probate shall be revoked, and a new probate shall be granted of the will and codicil together"`
>
> — Probate and Administration Act 1934 s 12(2), quoted at
> `jl4/examples/canon/sg/succession/cleanroom/probate-administration-act.l4:2769` and encoded
> at `:2774-2780`

**It is doing** imposing a duty and saying nothing about when. Most statutory duties are like this.
The corpus states the rule at `probate-administration-act.l4:2690-2694`: of the four duties in that
Act, one is dated by another section, and "the other three duties are undated in the Act, so they
carry no `WITHIN`; writing one in would be inventing a period Parliament did not enact."

**Write** no `WITHIN`. The duty then stands until it is performed, and a trace with no matching
event prints it back rather than reporting a breach:

```l4
-- s 12(2) says the probate "shall be revoked, and a new probate shall be
-- granted"; it names no period, so the rule carries no WITHIN.
@ref Probate and Administration Act 1934 s 12(2)
GIVETH A DEONTIC `A party under this Act` `An act under this Act`
`s 12(2) — the probate shall be revoked and a new probate granted` MEANS
    PARTY `the court`
    MUST  `revoke the probate and grant a new probate of the will and codicil together`
    HENCE FULFILLED

-- Not yet performed: the duty stands, and the trace prints it back.
#TRACE `s 12(2) — the probate shall be revoked and a new probate granted` AT 0 WITH
    (WAITUNTIL 900)
```

_(Probe `d08-no-deadline.l4`, exit 0. Performed at 900 → `FULFILLED`; the clock advanced to 900 with
nothing done → ``PARTY `the court` MUST `revoke the probate …` HENCE FULFILLED``, the standing
obligation. `(WAITUNTIL n)` is how a trace moves the clock without an event.)_

**Not** a deadline you supply because the shape looks bare. Add `WITHIN 30` to the rule above and a
court that acts on day 40 — compliance, on any reading of s 12(2) — is reported as

```
DEONTIC BREACHED:
  BREACH
  BY `the court`
  BECAUSE "s 12(2): the probate was not revoked within 30 days"
  AT 30
```

(probe `d08b-invented-deadline.l4`, exit 0; the `AT 30` line is from a reduced copy of the rule, run on an `l4` that includes the change of smucclaw/l4-ide#1167). Nothing in the language marks the 30 as invented, so
the false period propagates into every projection of the file.

Where a deadline for the duty lives in **another section**, take it, and say in a comment that the
two come from different provisions — the corpus does exactly this for s 29(7), dated by s 55(1)(c)
(`probate-administration-act.l4:2750-2752`).

**See** [regulative.md](../regulative.md), "`WITHIN` — deadlines" and "`#TRACE` — simulating contract
execution"; entry [4.3](04-dates-and-periods.md#e4-3), which measures the residual and the
`WITH`-block-with-no-events form at length.

---

<a id="e5-10"></a>

## 5.10 "termination for breach" — the breach is a fact, the remedy is the duty

**If the source says**

> `"Both at the date of the service of the notice under section 8 of this Act relating to the proceedings for possession and at the date of the hearing— … (b) if rent is payable monthly, at least three months' rent is unpaid;"`
>
> — Housing Act 1988 Sch 2 Ground 8 (as amended), carried verbatim at
> `jl4/experiments/housing-act-ground-8.l4:138-139` and `:150`, with the remedy at `:174-177`

**It is doing** naming a **default** and attaching a **remedy** to it. The trap is the word
"breach": `BREACH` in L4 is what a trace reports when a modelled obligation goes undischarged, and
that is a different object from the contractual or statutory default that entitles a party to
terminate. The default is almost always a **fact** — arrears at two dates, a milestone missed, a
warranty untrue — that the rules test. The remedy is the duty or power that fact unlocks.

**Write** the default as a predicate and the remedy as a guarded deontic, exactly as the corpus does:

```l4
@ref Housing Act 1988 Sch 2 Ground 8
GIVEN claim IS A Ground8Claim
GIVETH A BOOLEAN
`Ground 8 made out` MEANS
        "Both at the date of the service of the notice under section 8 of this Act relating to the proceedings for possession and at the date of the hearing—"
    ... `per-period threshold met` claim (claim's `rent unpaid at the date of service of the section 8 notice`)
    AND `per-period threshold met` claim (claim's `rent unpaid at the date of the hearing`)

@ref Housing Act 1988 Sch 2 Part I; Ground 8
GIVEN claim IS A Ground8Claim
GIVETH A DEONTIC Actor Action
`ground 8 possession order` MEANS
    IF   `Ground 8 made out` claim
    THEN PARTY Court MUST `order possession` WITHIN 30
    ELSE FULFILLED
```

_(Probe `d09-termination.l4`, exit 0. `` `per-period threshold met` `` is the corpus's own helper,
at `jl4/experiments/housing-act-ground-8.l4:137-140`, carrying the Ground 8 (a) and (b)
alternatives; the probe reproduces it. `#ASSERT` lands on `` `Ground 8 made out` `` — satisfied on
three months' arrears at both dates, refuted where the tenant pays down before the hearing — and
`#TRACE` exercises the order. That division, assert the fact and trace the remedy, is forced: a
`DEONTIC` cannot be asserted, entry [5.2](#e5-2).)_

The `ELSE FULFILLED` arm matters: where the ground is not made out there is no duty, and
`FULFILLED` is how a deontic-valued rule says "nothing is owed here".

**Not** a rule that reads the breach out of a trace. Feeding an obligation into an `IF` does not
type-check:

```
The condition in IF-THEN-ELSE and BRANCH-IF-THEN-OTHERWISE constructs is expected to be of type

  BOOLEAN

but is here of type

  DEONTIC OF Actor, Action
```

exit 1 (probe `d09b-breach-as-fact.l4`). Traces are exercised at the boundary and their results do
not flow back into the rules; if a later rule needs to know that a party defaulted, the default has
to be a fact the rules can see.

**Where the obligation itself is encoded**, and the target is `unstable`, the default need not be a
fact handed in: the ending line can ask what became of the duty, `PROVIDED EVER FAILED (…)`. Entry
[5.17](#e5-17) has it.

**Escalating remedies** — grace period, then penalty, then acceleration of the whole debt — are the
`LEST` chain of entry [5.6](#e5-6), not three separate rules;
`jl4/examples/legal/promissory-note.l4:88-127` is the worked instance, ending at
`` `All Outstanding Debts` `` and then `BREACH`.

**See** [drafting-patterns.md](../drafting-patterns.md), "Mandatory vs discretionary" and "Exercising
a DEONTIC"; [regulative.md](../regulative.md), "`BREACH`, `FULFILLED`, and `BECAUSE`"; entry
[5.6](#e5-6) for the chain, and entry [5.3](#e5-3) for the prohibition whose breach this often is.

---

<a id="e5-11"></a>

## 5.11 Reading a duty back: the `#TRACE` event block

**If the source says** nothing — this entry is the mechanics of exercising everything else in the
area. A `DECIDE` is tested with `#ASSERT`; a `DEONTIC` cannot be, because its answer is a state
machine and not a boolean. `#TRACE` is how you run one, and the entries above use it a dozen times
without ever stating its shape.

**It is doing** replaying a duty against a history. You give the clock a start (`AT 0`), then a
`WITH` block of what happened, and the result is what the duty has become: `FULFILLED`, a
`DEONTIC BREACHED` with its `BECAUSE` string, or — if nothing has resolved it yet — the residual
obligation printed back at you.

**Write** one event per line inside the `WITH` block, in the order they happen. There are exactly
two kinds, and they may be mixed freely:

```l4
-- Paid on day 12, inside the 30-day deadline: the first rung discharges.
#TRACE `cl 4 -- the Company must pay each invoice` AT 0 WITH
    PARTY `the Company` DOES `pay the invoice` AT 12

-- Paid exactly ON the deadline: still in time.
#TRACE `cl 4 -- the Company must pay each invoice` AT 0 WITH
    PARTY `the Company` DOES `pay the invoice` AT 30

-- The clock advanced and nothing done: WAITUNTIL moves time without an act.
#TRACE `cl 4 -- the Company must pay each invoice` AT 0 WITH
    (WAITUNTIL 31)

-- Both kinds in one block, in the order they happen: the deadline passes
-- un-met, and the reparation is then performed.
#TRACE `cl 4 -- the Company must pay each invoice` AT 0 WITH
    (WAITUNTIL 45)
    PARTY `the Company` DOES `pay the unpaid amount with interest` AT 50
```

_(Probe `r6-trace-block.l4`, exit 0, no errors.)_ The four results, in order: `FULFILLED`;
`FULFILLED`; the second rung standing as
``PARTY `the Company` MUST `pay the unpaid amount with interest` HENCE FULFILLED LEST (BREACH BY …)``;
and `FULFILLED` again, the chain discharged on its second rung.

Six facts, all measured on that probe, none of them stated anywhere else:

- **`(WAITUNTIL n)` is built in.** It is not a prelude name and it needs no `IMPORT`. The
  parentheses are the house form and what the corpus writes; a bare `WAITUNTIL n` on its
  own line also parses and gives the same result (measured 2026-09-05, both forms solo and mixed
  with an act).
- **The two kinds mix, in one block, in authored order.** A clock advance may precede an act, which
  is the only way to show a `LEST` chain fulfilling on its second rung.
  `jl4/examples/ok/deontic-breach-semantics.l4:131-133` stacks two waits and an act in one block.
- **The deadline is inclusive.** An act `AT 30` against `WITHIN 30` is timely; `(WAITUNTIL 30)`
  leaves the duty standing with `WITHIN 0` remaining; `(WAITUNTIL 31)` is what expires it.
  Entry [4.3](04-dates-and-periods.md#e4-3) carries this too, because it is the reading a source's
  "within 30 days" leaves you to make.
- **A rule that takes arguments is applied before `AT`.** `#TRACE rule arg AT 0 WITH` is the one
  shape the other entries show; **more than one argument is equally legal** —
  ``#TRACE `cl 6(1) — …` `the Contractor` `a disclosure to the world` AT 0 WITH`` runs, and
  produces the breach. Parenthesise a constructed argument.
- **A block with no events, only a comment, is legal**, and prints the standing obligation; a
  `#TRACE` with the `WITH` dropped altogether is a parse error. Entry
  [4.3](04-dates-and-periods.md#e4-3) quotes both.
- **`#TRACE` is the exception to the one-line rule for directives.** Its events belong on the
  following lines, indented; only `#ASSERT REFUSED … BECAUSE` is otherwise allowed to wrap.

**Not** `#ASSERT` over a `DEONTIC`. There is nothing to compare it against — a deontic is not
`EQUALS`-comparable — and the trace result is not a fact the rules can read back. Entry
[5.10](#e5-10) says what to do when a later rule needs to know that a party defaulted.

**Not** a trace whose events invent a deadline the instrument does not state. If the source fixes no
further date after the first, the second rung carries no `WITHIN` and stands until performed — entry
[5.9](#e5-9). Putting the first rung's number on the second turns a rule that suppresses a
consequence into a second deadline, which is [4.11](04-dates-and-periods.md#e4-11)'s error in a
different costume.

**See** [regulative.md](../regulative.md), "`WITHIN` — deadlines", entry [5.6](#e5-6) for the `LEST`
chain these traces exercise, and `jl4/examples/ok/deontic-breach-semantics.l4`, which is the
language's own regression test for every case above.

---

<a id="e5-12"></a>

## 5.12 "is due", "is payable", "shall be paid" — the "must be" that is somebody's "must do"

**If the source says**

> `"The Hirer will bring each machine back to the depot. A machine is due back by the seventh day after pickup."`
>
> — invented for this entry, an equipment-hire agreement: no real contract's wording is reproduced here

**It is doing** one job in two sentences.
There is one duty (the Hirer brings each machine back) and one term of that duty (when: by the seventh day after pickup).
The full stop between them is a drafting habit, not a boundary between two rules.

The second sentence is also a different kind of sentence.
Its subject is a thing ("a machine"), and its verb states a condition ("is due back"), not an act.
Logicians call the difference ought-to-be against ought-to-do.
`PARTY … MUST …` is ought-to-do only: an addressee performs an act, and leaving it undone is a breach.
So a sentence of the "X is due", "X is payable", "X shall be paid" family is never a rule of its own.
It is one of three things:

1. **A term of someone's duty**, the commonest case.
   Find the party who does the act and attach the sentence to that duty: its `WITHIN`, its `AFTER`, its condition or its exception.
2. **A state that other rules read.**
   Nobody's omission turns on it, so it is a `DECIDE` (a date function such as `return due date`, or a predicate), by the three questions of entry [5.2](#e5-2).
   A deeming is this case: "a booking confirmation sent by post is treated as received two days after posting" is a function from the method of sending and the dates to the date the confirmation counts as received, entry [7.1](07-presumptions-and-defaults.md#e7-1), and not an obligation of the confirmation.
3. **A duty whose agent the passive hides**: "no machine shall be released before the deposit has cleared" is a prohibition on whoever releases machines.
   Recover that party from the contract and write the duty on them (entry [5.3](#e5-3)).
   The sibling in which the beneficiary is the subject and the agent is named in a `from` or `by` phrase ("the Owner must receive the fee from the Hirer") is entry [5.14](#e5-14).

**A person can be the subject and the verb still a state.**
"The Hirer is not required to return a machine that the Owner has refused to collect" says that a duty does not arise.
It is a condition that the Hirer's duty to return reads, not an act for a `PARTY Hirer MUST …` to perform (entry [5.5](#e5-5), "is not required to").
"The Owner bears the cost of delivery to the depot" and "the Owner carries the risk of loss while a machine is in transit" allocate a cost or a risk, and nobody's omission on a given day breaches them, so they are not rules with a `PARTY` either.
Ask entry 5.2's second question of the verb phrase, not of the subject: `bear the cost of`, `carry the risk of` and `not be required to` are not acts.

**"Has until the third day to claim" gives time; it does not impose a duty.**
"The Owner has until the third day after return to claim for damage" grants the Owner a period and says nothing that makes a late claim a breach.
What the text attaches to the end of the period (a later claim is not accepted) is the consequence.
Encode the period as a date function such as `last day to claim`, read by the rule that decides whether a claim is accepted, and write `PARTY Owner MUST claim … WITHIN 3` only where the text says the Owner will claim or attaches a breach to not claiming.
The act-or-state test lets this sentence through, because claiming is an act.
Read the phrase that carries the modal ("has until … to"), not only the act after it.
Entry [4.11](04-dates-and-periods.md#e4-11) is the nearest: a grace period is a later date that times the consequence, and it does not move the duty's own deadline.

**A role named by what someone does is not a party of its own.**
"The party that cancels the hire must pay the cancellation fee within 3 days" names its party by an act, and so do "the indemnifying party" and "the recipient".
Do not add such a description to `Role`: a breach of a rule whose `PARTY` is the description names the description, not the Hirer or the Owner.
Take the party as an input of type `Role`:

```l4
GIVEN canceller IS A Role
GIVETH A DEONTIC Role Act
`the cancelling party pays` canceller MEANS
  PARTY canceller MUST `pay the cancellation fee` WITHIN 3
```

With the Hirer as `canceller` and only the Owner acting, the trace reports "surpassed the deadline of party Hirer" (probe `entry-probes/e5-12-relative-role.l4`, `l4 run` exit 0, no lint about the rule, `unstable` build at `c9fac6b8ca`, 2026-12-17).
This shape is for an act that is plainly owed.
A requirement of form ("must be in writing") is a different question: whether it is a duty at all, or only a condition of the act's effect, is the question of entries [5.2](#e5-2) and [2.4](02-conditions-and-logic.md#e2-4); answer it before writing either shape.

The person-subject and period cases were found in a whole-contract encoding on 2026-12-12 and 2026-12-13, and the role case in the way that encoding's notice rule was repaired (it added a description to its `Role`); the wording is decided by Claude 2026-12-17, pending Meng's review.

**Do not cut a duty at its full stop.**
A sentence that adds only a time, a condition or an exception to the duty imposed by the sentence before it belongs on that duty.
The test is the one entry 5.2 uses, applied across sentences: the same party, the same act, and the second sentence says only when, whether or how long.
Keep two sentences apart when the party, the act or the consequence of omitting it differs.
A rule numbered by sentence in your own file (`Return rule 1`, `Return rule 2`) is the tell.

Mathematics shows the same trap.
A definition of a prime number laid out as seven bullets (whole, positive, greater than 1, divisible by 1, divisible by itself, no other positive divisors, and "equivalently" exactly two positive factors) is one predicate.
Several bullets restate others, and "equivalently" offers a second definition of the same concept, not an eighth condition.
An encoder who wrote one definition per bullet would copy the layout faithfully and make the result harder to read, to test and to check.
Limbs of one test are leaves of one rule, as `encoding-a-subject` asks.
Restatements are not limbs, and where the source offers an equivalent form, assert that the two agree instead of conjoining them.

**Write** the duty with its own time, and take the pickup date as an input:

```l4
IMPORT daydate

DECLARE Role IS ONE OF Hirer, Owner
DECLARE Act IS ONE OF `return the machine`, `hand over the machine`

GIVEN `pickup date` IS A DATE
GIVETH A DEONTIC Role Act
`The Hirer returns` MEANS
  PARTY Hirer MUST `return the machine` WITHIN 7 OF `pickup date`
```

Run with the pickup date 10 May 2026, `#TRACE` gives `FULFILLED` for a return on 17 May and `DEONTIC BREACHED` for one on 18 May.
(Probe `entry-probes/e5-12-mustbe.l4`, `l4 run` exit 0, no lint about the rule, `unstable` build at `c9fac6b8ca`, 2026-12-17.)
`WITHIN … OF` and DATE timestamps in a `#TRACE` are read by `unstable` only: `l4 check` on `main` 1.7.116 stops at `WITHIN 7 OF` with `parse/unexpected-OF`.

**Two ways to place the pickup.**
The encoding above takes the pickup date as a date the case supplies.
The other way makes the pickup an act, a `MAY` whose `HENCE` is the return duty.
The sentence never says that anyone hands a machine over, but "pickup" takes it for granted, and a reader supplies it without being told.
The encoding should too, as a type checker infers a type nobody wrote; linguists call it accommodating a presupposition:

```l4
GIVETH A DEONTIC Role Act
`The Hirer returns after the Owner hands over` MEANS
  PARTY Owner MAY `hand over the machine`
  HENCE PARTY Hirer MUST `return the machine` WITHIN 7
```

No `OF` is needed: under `HENCE` the next duty's window starts at the act that completed the one before ([regulative.md](../regulative.md), "`WITHIN` — deadlines").
Leave the `MAY` without a `WITHIN` here.
With one, the two dialects part when the permission lapses unused: `unstable` takes the `LEST` (commit `04223450a7`, 2026-07-06) and `main` continues with the `HENCE`, which arms the Hirer's duty although nothing was handed over.
On `unstable` every trace of probe `entry-probes/e5-12-may-hence-lapse.l4` gives `FULFILLED` (build at `c9fac6b8ca`, 2026-12-17); on `1.7.116 (main, e6f53e1, 2026-12-14)` every trace gives the Hirer's duty, still waiting (`l4 run` exit 0 on both).
`main`'s source says the same (`jl4-core/src/L4/EvaluateLazy/Machine.hs:927-929` at `f6bdc39dd`, 2026-12-16: a `DMay` whose deadline has passed continues with the followup).
Handover on 10 May, return on 17 May: `FULFILLED`; return on 18 May: `DEONTIC BREACHED` (probe `entry-probes/e5-12-mustbe.l4`).
Use the chain when the first sentence makes the duty arise at the pickup, as "bring each machine back" does.
The handover is an act the contract takes for granted, and when another clause regulates handing over (who may or must do it, by when, on what condition) the chain joins the two.
Record the supplied act in the fork register with the words that presuppose it, so that a reviewer can see it was inferred and not stated; that is a record, not a reason to leave it out.
Use the input-date shape when the case supplies the date from outside the contract.

**The first sentence decides.**
Had the first sentence been "The Hirer will name an operator for the machine" and the second "The name is due 3 days after the booking date", the duty would exist whether or not a booking date is known, and the booking would only time it.
The chain loses that duty when no booking is confirmed: the Hirer names an operator on 1 September with nothing confirmed, and the `MAY` is still waiting, so the Hirer is bound to nothing.
Write the duty once, with a deadline when a booking date is known:

```l4
GIVEN `booking date` IS A MAYBE DATE
GIVETH A DEONTIC Role Act
`The Hirer names an operator` MEANS
  CONSIDER `booking date`
    WHEN JUST d THEN PARTY Hirer MUST `name an operator` WITHIN 3 OF d
    WHEN NOTHING THEN PARTY Hirer MUST `name an operator`
```

Booked 10 May: a name given on 13 May is `FULFILLED` and on 14 May `DEONTIC BREACHED`.
No booking date: the duty is still owed on 20 June, and a name given on 1 September is `FULFILLED` ([5.9](#e5-9): a duty with no time stands until performed).
(Probe `entry-probes/e5-12-operator.l4`, `l4 run` exit 0, no lint about the rule, `unstable` build at `c9fac6b8ca`, 2026-12-17; its `Role` and `Act` are those above with `name an operator`, `confirm the booking` and `inspect the depot`.)
Supplying the booking must not make a duty conditional on it unless the text does; where the text states the duty outright and uses the booking only to time it, keep the duty outright and leave the untimed case untimed.
The text is silent there, so the encoding is silent, and the critique pass of `encoding-a-subject` (step 8) lists the gap as an opportunity for improvement.
What may be supplied, and what may not, is in `encoding-a-subject` ("Supply what the text takes for granted").
When another clause counts from the same pickup date (a late-return charge, a damage-claim window), take the date as an input in both clauses until a contract can read its own history; the norm log, `specs/todo/NORM-LOG-SPEC.md` in the l4-ide repository, is that work, and its status header says how much is built.

**Not** a rule for the second sentence, with the thing as its party:

```l4
GIVEN `pickup date` IS A DATE
GIVETH A DEONTIC Role Act
`Machines are due back` MEANS
  PARTY `all machines` MUST `be due back` WITHIN 7 OF `pickup date`
```

(With `all machines` added to `Role`, and `be due back` and `inspect the depot` to `Act`.)
This checks and runs, exit 0, with no lint about the rule (rule `Machines are due back` of probe `entry-probes/e5-12-mustbe.l4`), because `DEONTIC Role Act` accepts any value of `Role`, a thing included.
It is wrong in three ways that a green run does not show:

- **The only event you can write is one nobody performs.**
  The trace that fulfils it has `PARTY all machines DOES be due back`, so the test of the rule tests nothing about the Hirer.
- **The breach lands on the wrong name.**
  Nobody returns the machine and the Owner inspects the depot on 20 June: the result is `DEONTIC BREACHED` with "surpassed the deadline of party `all machines`".
  The same trace against the Hirer's rule above reports "surpassed the deadline of party Hirer".
- **The Hirer's own duty is left without a time.**
  The sentence before it, `PARTY Hirer MUST return the machine`, now has no `WITHIN`, so it stands until performed ([5.9](#e5-9)) and cannot be late.

**A caution about the sentence the renderer prints.**
Since legalese/l4-ide#1019 (merged 2026-12-12), `l4 render --format text` on `unstable` prints the second shape as "… provides that Owner may hand over the machine. If that is done, Hirer must return the machine within 7." (probe `entry-probes/e5-12-chain-render.l4`, build at `c9fac6b8ca`, 2026-12-17).
`main` 1.7.116 still prints "Whether or not that is done," there, which reverses the logic: the return duty arises only once the machine is handed over, and the trace says so.
Do not bend the encoding to make the printed sentence read better, which is what produces the "Not" shape above: keep the logic, and record the gap in the fork register or as a feature request.

**See** entries [5.2](#e5-2) (the three questions), [5.3](#e5-3) (the prohibition), [5.9](#e5-9) (a duty with no time) and [5.14](#e5-14) (the beneficiary as subject); [regulative.md](../regulative.md) for `WITHIN`, `HENCE` and the anchors `THE JOIN`, `THE DEADLINE` and `THE ARMING`.

---

<a id="e5-13"></a>

## 5.13 "pay each charge", "accepted only while the charges outstanding come to no more than …" — the running tally

**If the source says**

> `"A member's court booking is accepted only while the charges outstanding on the member's account come to no more than 50. The Club may charge a member for each court hire, and the member must pay each charge in full within 14 days."`
>
> — invented for this entry, the rules of a sports club: no real contract's wording is reproduced here

**It is doing** two things over one account.
Each charge gives the Member a duty to pay that charge, and those duties run side by side.
The booking is gated on a balance, everything charged less everything paid, which no single charge's rule knows.
So the duties write the account and the gate reads it ([state-ledger.md](../state-ledger.md); `unstable` only: `main` 1.7.116 rejects the three `e5-13` probes with a parse error on the line that holds `RECALL ALL`).

**Write** each hire as a permission whose performance records the amount and arms the duty to pay it, the payment as a duty whose performance records what was paid, and the gate as a read of both totals.
Number the hires: each side of a `RAND` is offered every event, so two copies of one unnumbered hire rule both take the first charge and record it twice, and the tally counts both (see "Where this stops" below).

```l4
IMPORT prelude
IMPORT daydate

DECLARE Role IS ONE OF Club, Member
DECLARE Act IS ONE OF
  charge HAS number IS A NUMBER, amount IS A NUMBER
  pay HAS number IS A NUMBER, amount IS A NUMBER
  `book a court`

`outstanding limit` MEANS 50

GIVEN `reading` IS A NUMBER
GIVETH A NUMBER
`amount outstanding` `reading` MEANS
  (sum (RECALL ALL OFFICIAL's `amounts charged`)) MINUS (sum (RECALL ALL OFFICIAL's `amounts paid`))

GIVEN `reading` IS A NUMBER
GIVETH A BOOLEAN
`account is within the limit` `reading` MEANS (`amount outstanding` `reading`) AT MOST `outstanding limit`

GIVEN n IS A NUMBER
GIVETH A DEONTIC Role Act
`court hire` n MEANS
  PARTY Club MAY charge n owed
  HENCE COMMIT `amounts charged` IS owed
        PARTY Member MUST pay n owed WITHIN 14
        HENCE COMMIT `amounts paid` IS owed
              FULFILLED

GIVETH A DEONTIC Role Act
`the Member's booking` MEANS
  PARTY Member MAY `book a court`
  HENCE IF `account is within the limit` 0
        THEN FULFILLED
        ELSE `the Member's booking`

GIVETH A DEONTIC Role Act
`two hires, then a booking` MEANS
  `court hire` 1
  RAND `court hire` 2
  RAND `the Member's booking`
```

`owed` is a fresh name, bound to the amount the charge carries; in `pay n owed` it refers to that amount, so only payment in full matches ([regulative.md](../regulative.md), "Reference and wildcard names").
The tally takes a parameter, as every reader here does; since legalese/l4-ide#1237 a definition with no parameters is also read again once the ledger has changed ([state-ledger.md](../state-ledger.md)).
With charges of 120 on 1 May 2026 and 80 on 1 June:

- both paid on time, then a booking on 20 June: `FULFILLED`;
- a booking on 10 June with the 80 unpaid: the booking has no effect, the duty to pay the 80 is owed before 15 June, and the Member may book again;
- the 80 paid on 12 June and a booking again on 14 June: `FULFILLED`;
- bookings on 10 and 11 June, then the 80 paid on 12 June: neither booking had effect, and the Member may still book;
- a second charge of 40 left unpaid and a booking on 10 June: the booking is accepted, because 40 is within the limit, and the duty to pay the 40, due before 15 June, stays open;
- 100 paid against the 120 charge alone: the payment does not match, and the duty is `DEONTIC BREACHED` at its deadline, 15 May.

(Probe `entry-probes/e5-13-club-tally.l4`, `l4 run` exit 0, six traces, no lint about the rule, `unstable` build at `c9fac6b8ca`, 2026-12-17.)
A waiting duty prints as written, `MUST pay n owed`, without the charge's number and amount.

**Where this stops.**

- The number of hires is fixed by the rule.
  The obvious way to allow any number, an `ROR` of charging, paying and booking that calls itself, stops at run time, because its sides read each other's records (probe `entry-probes/e5-13-tally-ror.l4`: all four traces stop with an error and `l4 run` exits 1).
  That is a refusal that is kept on purpose: the `ROR` runs more than one copy of itself on every event, so charges and payments would be recorded more than once (the first trace would record the charge of 80 three times and its payment five times) and the sum would count every one.
  Meng's ruling of 2026-12-24 (NORM-LOG-SPEC N19, legalese/l4-ide#1252) that two records, one on each side of an "and", are two records and a `RECALL ALL` lists both, is for a `RAND`; across an `ROR` it is still refused, assumed and not ruled.
  `l4 check` warns there (`lint/starts-again-beside-open-sides`, legalese/l4-ide#1304): the rule starts itself again from inside an `ROR` while another side records, and an `ROR` drops its other sides only when one is fulfilled, which a side that starts the rule again is not, so every copy that is open records again; it says the same of the shape written with `RAND`, which `l4 run` does not stop.
  The warning for reads across the sides (`lint/sibling-ledger-read`) is for an `ROR` that runs one side after the other, which this one does not (NORM-LOG-SPEC N18's skip, 2026-12-17).
  Number the hires and join them with `RAND`, as above; a tally written as a `RAND` of charging, paying and booking that calls itself counts every record of every copy, so do not write that either.
- Unnumbered hires on a `RAND` are two copies of one rule, and each copy takes the first charge and records it.
  Until 2026-12-24 that stopped at run time with the error "The two sides of a RAND read each other's records"; now, by Meng's ruling of that day, `l4 run` exits 0 and counts both records (probe `entry-probes/e5-13-tally-unnumbered.l4`), and `l4 check` warns "This RAND has the same rule on both sides" (code `lint/same-rule-on-both-sides`).
  The tally is then wrong: in the probe's second trace the ledger holds the charge of 120 and its payment twice and the charge of 80 not at all, so the booking with 80 unpaid is accepted, where the numbered tally leaves it waiting.
  Number the hires (a charge number in the act), so that each copy takes only its own, and the warning goes.
- A record is stamped with the time the evaluation ran, not the trace's date, so "the balance on 1 June" cannot be read from the stamps; put a date a clause needs into the recorded value.
- A clause whose answer is a date, such as "the booking takes effect once the account is within the limit", is a different problem: the answer is the later of the booking and the day the balance came down, and that needs dates inside the records.
- Read the first sentence first (entry [5.12](#e5-12)): "bring each machine back" makes each duty arise at its pickup; "name an operator" does not, and then the booking only times a duty that exists without it.

Meng suggested this pattern on 2026-12-12 ("i guess once we get this right we can save the invoice-payment pattern to an l4 cookbook so future encodings can benefit from this point of reference"); the entry is decided by Claude 2026-12-17, pending Meng's review.

**See** [state-ledger.md](../state-ledger.md) for `COMMIT` and `RECALL ALL`; `doc/reference/regulative/consequences.md` in the l4-ide repository, the list headed "What this does **not** promise", for which orders of reads and records a `RAND` or an `ROR` refuses.

---

<a id="e5-14"></a>

## 5.14 "must receive", "is to be paid", "shall be given" — the beneficiary is the subject, the duty is the giver's

**If the source says**

> `"The Bakery must receive payment for each order from the Caterer within 14 days after delivery."`
>
> — invented for this entry, a bakery supplying a caterer: no real contract's wording is reproduced here

**It is doing** the opposite of what its grammar suggests.
The subject is the Bakery and the modal is `must`, so the sentence reads as a duty of the Bakery.
It is a duty of the Caterer: the Caterer must pay, and the Bakery is the one who benefits.
Verbs of receiving (`receive`, `be paid`, `be given`, `be supplied with`) make the beneficiary the grammatical subject, and the person who has to act appears in a `from` or `by` phrase, or nowhere.
Entry [5.12](#e5-12) covers the passive whose agent is missing ("shall be paid"); this entry covers the sentences in which the beneficiary is the subject and the agent, if named, sits in a `from` or `by` phrase ("must receive … from", "is to be paid by").
`obtain … from` is not on the list.
In "the Hirer must obtain the Owner's written consent" the Owner owes no consent: the sentence gives the Owner no duty, and the Hirer's duty (or the condition that consent exist before a later act) is the subject's own.
How to encode it was not probed here.
It is also why the question below comes with [5.2](#e5-2)'s third: the Owner's consent is the act that would make the sentence true, and it is the Owner's duty only if omitting it would be a wrong.

**Ask of the sentence: whose act makes this true?**
The sentence is true when the Caterer's money has reached the Bakery.
Nothing the Bakery does makes it true, and nothing the Bakery fails to do makes it false.
It is made false by the Caterer's silence.
There are three answers to the question, and only the first is this entry (only the first was probed):

- The other party's act (pay, deliver, give, refund): the duty is theirs, and the beneficiary is the recipient of the act (entry [6.1](06-parties-and-things.md#e6-1)).
- The subject's own act (collect, sign for, accept delivery, take possession): the duty is the subject's, and the verb names it.
  Entry [5.2](#e5-2)'s third question settles it: would the contract treat the subject's omission as a wrong?
- Both: the sentence needs the other party to tender and the subject to accept.
  Ask [5.2](#e5-2)'s third question of each act separately, and give each act that an omission would make a wrong its own duty on its own performer.

**Write** the duty on the party who acts, and put the beneficiary's deadline on it:

```l4
IMPORT daydate

DECLARE Role IS ONE OF Bakery, Caterer
DECLARE Act IS ONE OF `pay for the order`, `receive payment`, `deliver the order`

GIVEN `delivery date` IS A DATE
GIVETH A DEONTIC Role Act
`The Caterer pays` MEANS
  PARTY Caterer MUST `pay for the order` WITHIN 14 OF `delivery date`
```

Delivery on 10 May 2026: a payment on 20 May is `FULFILLED`; a payment on 25 May is `DEONTIC BREACHED` with "surpassed the deadline of party Caterer"; no payment and a Bakery act on 1 June is `DEONTIC BREACHED`, again "surpassed the deadline of party Caterer".
(Rule `The Caterer pays` of probe `entry-probes/e5-14-receive.l4`, `l4 run` exit 0, no lint about the rule, `unstable` build at `57c641084d`, 2026-12-17.)
`WITHIN … OF` and DATE timestamps are read by `unstable` only: `l4 check` on `main` 1.7.116 stops at `WITHIN 14 OF` with `parse/unexpected-OF`.
Date the payment event with the day the money reaches the Bakery.
If the contract measured to dispatch, the sentence would say "send" and not "receive"; record which reading you took in the fork register.

**Not** the rule on the sentence's subject:

```l4
GIVEN `delivery date` IS A DATE
GIVETH A DEONTIC Role Act
`The Bakery receives` MEANS
  PARTY Bakery MUST `receive payment` WITHIN 14 OF `delivery date`
```

This checks and runs, exit 0, with no lint about the rule, because `DEONTIC Role Act` accepts any `Role` for any act.
It is wrong in three ways that a green run does not show:

- **The payment is not an event the rule sees.**
  The Caterer pays on 20 May, and the result is still ``PARTY Bakery MUST `receive payment` BEFORE 2026-05-24, Sunday HENCE FULFILLED``.
- **The breach lands on the creditor.**
  The Caterer pays on 20 May and the Bakery does something else on 1 June: `DEONTIC BREACHED`, "surpassed the deadline of party Bakery", although the Caterer paid on time.
- **The only event that fulfils it is the Bakery's own.**
  `PARTY Bakery DOES receive payment` gives `FULFILLED` with no payment from the Caterer, so a test of the rule tests nothing about the Caterer.

(Rule `The Bakery receives` of the same probe, four traces, same build.)

**What catches it is the act's shape, not the rule.**
When the act is a record whose first actor-typed field is the performer ([6.1](06-parties-and-things.md#e6-1)), `PARTY Bakery MUST` over an act performed by the Caterer is refused: `check/regulative-actor-mismatch`, "`the Caterer's payment` is performed by `Caterer`, not by `Bakery`", exit 1 (probe `entry-probes/e5-14-receive-typed.l4`, `unstable` build at `57c641084d`).
`main` 1.7.116 passes that file (`Check succeeded.`, exit 0).
With plain constructors, as in the probe above, no build stops the Bakery's rule.
So ask the question; do not rely on the checker.

Meng raised this sentence shape on 2026-12-17: "we need to make sure our encoder is able to extract the correct sense from natural language sentences like … It looks like an obligation on the vendor. It isn't."
The entry is decided by Claude 2026-12-17, pending Meng's review.

**See** entries [5.2](#e5-2) (the three questions), [5.12](#e5-12) (the passive that hides its agent) and [6.1](06-parties-and-things.md#e6-1) (performer and recipient).
The critique pass of `encoding-a-subject` ([second-pass.md](../../../encoding-a-subject/references/second-pass.md)) carries this question for every `MUST`.

---

<a id="e5-15"></a>

## 5.15 "must offer", "must provide", "must make available" — the standing offer is a check on the terms, and the act of offering is a duty

**If the source says**

> `"The Merchant's order form must always offer at least two ways to receive the seeds: collection from the yard, delivery to an address, or another way agreed in writing."`
>
> — invented for this entry, a seed merchant: no real contract's wording is reproduced here

**It is doing** a requirement on the set-up, and it is met by what the form shows.
Entry [5.2](#e5-2)'s three questions sort it: is there a party, an act that party performs, and a consequence of omitting it?
The subject is a thing, the order form, and the sentence is true or false of what the form shows: no party has an act to perform, and nothing has to happen first.
A form that shows one way on Tuesday fails the sentence on Tuesday, and the check on the offer is what catches that.
Whatever software or form shows the terms satisfies the sentence, or does not, by what it shows.
That is a statement about the shape of a record, so it is a function of the record.
It is not a step in the contract's state machine, and it is not a trace.

**The same verb can carry a duty.**
Here the sentence has a party, an act, a trigger and a time:

> `"If the way the Customer chose to receive the seeds becomes unavailable, the Merchant must, within 3 days, offer the Customer at least two ways to receive them."`

The Merchant's omission is a wrong, so by 5.2's questions it is a duty, and the encoding splits it in two.
What a compliant offer contains is the function used for the form.
Making the offer is the duty, and its `PROVIDED` calls that function.
A sentence with no stated time can be a duty too ([5.9](#e5-9)); the test is the three questions, not the clock.

**Ask of the sentence:** is it true or false of a record that exists before anyone acts, or does it need a party to do something that is theirs to do, such that leaving it undone is a wrong?
If the second, it is a duty with the check inside it.
If the first, it is a check on the terms.
The clock is not the test ([5.9](#e5-9)): "always" and "within 3 days" are both times, and 5.2's three questions are what decide.

**Write** a record of the offer and a function that checks it:

```l4
IMPORT prelude

DECLARE Way IS ONE OF
  `collection from the yard`
  `delivery to an address`
  `another way agreed in writing`

DECLARE Offer HAS
  ways IS A LIST OF Way

GIVEN offer IS AN Offer
GIVETH A BOOLEAN
`the offer complies` offer MEANS
  count (nub (offer's ways)) AT LEAST 2
```

Four `#ASSERT`s, all satisfied: a collection and a delivery complies; a collection and another way agreed in writing complies; a collection alone does not; a collection listed twice does not.
(Probe `entry-probes/e5-15-offer.l4`, `l4 run` exit 0, `unstable` build at `57c641084d`, 2026-12-17.)
Each clause was measured by breaking it: without `nub`, the listed-twice case fails; with `AT LEAST 1`, the one-way case and the listed-twice case fail.

**Where the check belongs.**
It belongs on the input: the function takes the offer as its input, so whatever shows or stores the offer can call it, and the encoding's own tests are `#ASSERT`s over sample offers, as above.
It is a validity check on the terms, and it is run on each offer.
It does not belong in a `#TRACE`.
(Marking the function `@export` for a decision service was not run here.)

**Write** the triggered sentence as a duty whose guard calls the function:

```l4
DECLARE Role IS ONE OF Merchant, Customer
DECLARE Act IS ONE OF
  `make an offer` HAS offer IS AN Offer

GIVETH A DEONTIC Role Act
`The Merchant offers new ways` MEANS
  PARTY Merchant MUST `make an offer` made PROVIDED `the offer complies` made WITHIN 3
```

A compliant offer on day 1 is `FULFILLED`.
No offer by day 10 is `DEONTIC BREACHED`, "surpassed the deadline of party Merchant".
An offer of one way on day 1, with time passing to day 10, is also `DEONTIC BREACHED` with "surpassed the deadline of party Merchant": the guard rejects the offer, the rule does not recognise it as an event, and the breach reads as silence although the Merchant did offer.
So the duty says that the offer was missing and never says why, and the function run on its own (`#ASSERT`, or the check on the form) is where the content is judged.
(Probe `entry-probes/e5-15-offer.l4`, the first three traces, same build.)

**Not** the standing sentence as a duty:

```l4
GIVETH A DEONTIC Role Act
`The order form offers` MEANS
  PARTY Merchant MUST `make an offer` made PROVIDED `the offer complies` made
```

It checks and runs, and it has no `WITHIN`, because the sentence has no time to give it.
It is `FULFILLED` only by an event in which the Merchant makes a compliant offer, which no one performs in the course of the dealing: the form exists before any order.
A non-compliant offer is not recognised, and the trace is still waiting at day 100: no breach and no verdict.
With nothing done the trace is the same waiting duty at day 100.
The rule never breaches, so it never reports a form that offers one way.
(Probe `entry-probes/e5-15-offer.l4`, the last three traces, same build.
`main` 1.7.116 gives the same verdicts for every trace and assertion in the file; it prints the `PROVIDED` guard of a waiting or breached duty without the outer parentheses.)

Meng raised this sentence shape on 2026-12-17: "the first part of "must offer" is trivially satisfied by whatever shopping cart interface does the checkout; it is not a big-step state transition, but more of a thing that is part of the operational software."
The entry is decided by Claude 2026-12-17, pending Meng's review.

**See** entry [5.16](#e5-16) for the sentence that often follows ("must not be required to"), which constrains the routes and can be one more clause of this check; [5.9](#e5-9) (a duty with no time); [drafting-patterns.md](../drafting-patterns.md) for functions over records; and [regulative.md](../regulative.md) for what a `DEONTIC` rule is for.

---

<a id="e5-16"></a>

## 5.16 "must not be required to" — a route that avoids the act, not a prohibition

**If the source says**

> `"When the Operator cancels a sailing, it must give each affected Passenger a refund of the fare or a place on a replacement sailing. The Passenger must not be required to accept a replacement sailing."`
>
> — invented for this entry, a ferry operator: no real contract's wording is reproduced here

**It is doing** something about the contract's shape in its second sentence.
It says that some route to a good ending avoids the Passenger accepting a replacement sailing.
In graph terms the act A, the Passenger's acceptance, must not be a dominator of `FULFILLED`: it must not lie on every path to it.
It is not a duty and not a prohibition.
A `SHANT` governs what a party does, and here nobody does anything wrong when the Passenger accepts: the Passenger who chooses the replacement sailing has done nothing that the sentence forbids.

**Ask of the sentence:** what would the Operator have to do to require it?
If the answer is an act (a demand, a refusal to refund unless the Passenger accepts), that act is the Operator's and entry [5.3](#e5-3) applies: `PARTY Operator SHANT require the passenger to take a replacement sailing`.
If the answer is "nothing: it is what the terms leave the Passenger with", the requirement is the shape of the terms.
That is this entry.

**Write** the routes as alternatives, each one owed, and check the property on the drawn graph:

```l4
DECLARE Role IS ONE OF Operator, Passenger
DECLARE Act IS ONE OF
  `refund the fare`
  `take a place on a replacement sailing`
  `carry the passenger on the replacement sailing`

GIVETH A DEONTIC Role Act
`remedy, a replacement sailing or the refund` MEANS
  (PARTY Passenger MUST `take a place on a replacement sailing` WITHIN 7
   HENCE PARTY Operator MUST `carry the passenger on the replacement sailing` WITHIN 30)
  ROR (PARTY Operator MUST `refund the fare` WITHIN 14)
```

```text
$ l4 state-graph --dominators e5-16-route.l4      # the part for this rule
remedy, a replacement sailing or the refund
  Every path to FULFILLED passes through: nothing in particular (there is more than one route).
  Every path to BREACH passes through:
    - the deadline passing on PARTY Operator `refund the fare` (MUST, WITHIN 14)
```

The pass is the line "nothing in particular" under `FULFILLED`.
The same file's rule with the replacement sailing as the only route prints, under `FULFILLED`, ``PARTY Passenger `take a place on a replacement sailing` (MUST, WITHIN 7)`` and the Operator's carrying.
That listing is the failure: A is a dominator, and the Passenger is required.
The `MUST` on the Passenger's branch says what completes that route.
It is not a demand: the `ROR` is fulfilled by the other branch, and the Passenger who does nothing while the Operator refunds is never in breach (the day-3 trace below).
(Probe `entry-probes/e5-16-route.l4`, `l4 state-graph --dominators` exit 0, `unstable` build at `57c641084d`, 2026-12-17.)

**The pass is necessary and not sufficient, so ask three questions.**
STATE-GRAPH.md says "nothing in particular" means only that the drawing shows more than one route (`doc/reference/regulative/STATE-GRAPH.md`, "What the answer does not know"): the other route may not be live, and it may not be owed.

1. Is A absent from the `FULFILLED` list?
2. Does a `#TRACE` reach `FULFILLED` without A, with the remedy actually given?
   The Operator refunds on day 3 and the Passenger does nothing: `FULFILLED`.
   The same trace on the replacement-sailing-only rule is `DEONTIC BREACHED`, the Passenger's duty missed at day 7.
3. Does the trace in which the Passenger does only what the other route asks of them end in `DEONTIC BREACHED` naming whoever owes the alternative?
   Where the other route asks nothing of the Passenger, that is the silence trace, in which nobody does anything and time passes beyond every deadline.
   On the two-route rule it ends at day 20, on the Operator's refund deadline of day 14.
   Where the route asks the Passenger to ask (`ROR (PARTY Passenger MAY ask for a refund HENCE PARTY Operator MUST refund the fare WITHIN 14)`), the trace is the Passenger asking on day 3 and doing nothing more: `DEONTIC BREACHED`, Operator, deadline 17.
   That rule passes, although its silence trace is the residual ``PARTY Passenger MAY `ask for a refund` HENCE (…)``: nothing is owed to a Passenger who never asks, and asking on day 3 and a refund on day 5 is `FULFILLED`.
   Anything else means the alternative is not owed: `FULFILLED`, because a lapsed permission released everyone, or a residual that is still waiting after the Passenger has done their part.

**Two ways to fail question 3, and `--dominators` sees neither.**

- **An alternative that is permitted and not owed.**
  `… ROR (PARTY Operator MAY refund the fare)` prints "nothing in particular" under `FULFILLED`, and `No path reaches BREACH from the start state`; a refund on day 3 is `FULFILLED`.
  The Passenger has nothing more to do for that route, and the silence trace to day 40 is the residual ``PARTY Operator MAY `refund the fare` HENCE FULFILLED``: the Operator can decline, so the only route the Passenger can insist on is still A.
- **A permission with a deadline.**
  A `MAY … WITHIN` draws a `lapses` arrow to `FULFILLED` (STATE-GRAPH.md, "What the answer does not know", item 4).
  Written as the only route (`PARTY Passenger MAY … WITHIN 7`), it prints "nothing in particular" under `FULFILLED`, and its silence trace to day 10 is `FULFILLED` with no remedy given.
  Written as one side of the `ROR` against the owed refund, the lapse at day 7 fulfils the whole `ROR` and the refund is released: the silence trace is `FULFILLED`.
  Written without a `WITHIN`, the only-route permission lists both acts again, because no lapse arrow is drawn.

Do not drop a deadline the source gives in order to suit the tool ([5.12](#e5-12): do not bend the encoding).
Keep it, and say with a `LEST` what the lapse owes:

```l4
GIVETH A DEONTIC Role Act
`remedy, seven days to take a replacement sailing, else the refund` MEANS
  PARTY Passenger MAY `take a place on a replacement sailing` WITHIN 7
  HENCE PARTY Operator MUST `carry the passenger on the replacement sailing` WITHIN 30
  LEST
          PARTY Operator MUST `refund the fare` WITHIN 14
```

Its silence trace to day 40 is `DEONTIC BREACHED`, "surpassed the deadline of party Operator", `MUST` `` `refund the fare` ``, deadline 21 (7 and 14).
For question 2 the witness is a refund after the lapse: the Operator's refund on day 10 is `FULFILLED`.
A refund on day 3 is ignored, and the trace to day 40 is the same `DEONTIC BREACHED` with deadline 21, so only the Passenger's lapse opens the refund and an Operator who refunds early would have to refund again.
`--dominators` still says "nothing in particular" for both endings, so for such a rule the traces are the check.
(Probe `entry-probes/e5-16-route.l4`, same build.
The `LEST` arm on its own line, indented deeper than the `HENCE` arm, is the layout `main` 1.7.116 reads.
`main` 1.7.116 prints seven of this probe's nineteen traces differently, from two causes.
A lapsed permission continues with its `HENCE`, entry [5.12](#e5-12): the permission-only rule ends in the waiting carry duty, and so do the `LEST` rule's three traces, with its `LEST` arm printed.
And `main` keeps a lost `ROR` alternative in the printed result, as its breach `OR` the remaining obligation, where `unstable` prints the remaining obligation alone (STATE-GRAPH.md, "Both, or one of", the parenthesis about a single missed deadline under `ROR`).
On `main` the silence trace of the permitted-refund rule is `DEONTIC BREACHED` (Passenger, `MUST` `` `take a place on a replacement sailing` ``, deadline 7) `OR` ``PARTY Operator MAY `refund the fare` HENCE FULFILLED``, and that of the permission-against-refund rule is ``PARTY Operator MUST `carry the passenger on the replacement sailing` WITHIN 30 HENCE FULFILLED`` `OR` `DEONTIC BREACHED` (Operator, `MUST` `` `refund the fare` ``, deadline 14).
The Passenger-asks rule's silence trace shows the same `OR` on `main`, with the Passenger's missed deadline of day 7 in front of the residual.
`main` has no `--dominators` at all, only `Invalid option`.
The probe file reads on `main`, so a deposit that targets `main` can be checked with an `unstable` binary.)

**Who chooses is not measured.**
The `ROR` says either route will do, and not who picks: the Operator can still refund after the Passenger has taken the replacement sailing (the Passenger takes it on day 2, the Operator refunds on day 5: `FULFILLED`).
A rule in which the Passenger chooses was measured only through the `MAY` variants above.

**Not** `PARTY Passenger SHANT take a place on a replacement sailing`.
It checks and runs, and it forbids the opposite of what the sentence protects: a Passenger who takes the place on day 2 is `DEONTIC BREACHED`, "violated the prohibition binding party Passenger".
The dominators answer for it lists, on every path to `FULFILLED`, ``PARTY Passenger refraining from `take a place on a replacement sailing` (SHANT)``: the Passenger is now required to refrain.
The version on the Operator (`PARTY Operator SHANT require the passenger to take a replacement sailing`) is right only where requiring is an act someone performs.
A trace in which the Passenger takes the replacement sailing and nobody demands anything leaves that rule standing and untouched: it never notices which routes the terms left.
(All three from probe `entry-probes/e5-16-route.l4`, same build.)

**Nothing asserts a non-dominator automatically today.**
`l4 state-graph` prints the answer and exits 0 (`jl4/app/L4/Cli/StateGraph.hs:106-108`), the directives are five, `#EVAL`, `#EVALTRACE`, `#CHECK`, `#TRACE` and `#ASSERT` (`jl4-core/src/L4/Lexer.hs:102-109`), and a grep for imports of `L4.StateGraph.Dominators` over every `.hs` file finds that print, the DOT drawing code and the module's own test (`jl4-core/test/DominatorsSpec.hs`), and nothing that checks.
Nor does `l4 prove`, which refuses regulative rules (`jl4/app/L4/Cli/Prove.hs:118-119`).
So the check is a CLI run whose printed output an encoder, or a test script, reads, with the two traces beside it.
A script has to fail closed on each of these:

- a rule name that matches nothing (exit status 0);
- a file that does not type-check (exit status 1, so the script must read the status as well as the text);
- a rule whose map draws no `FULFILLED` at all: it prints no `FULFILLED` line, because `renderGraphDominators` answers only for the terminal states that exist (`jl4-core/src/L4/StateGraph/Dominators.hs:353-357`), so "A is not under `FULFILLED`" is then trivially true (exit status 0);
- `No path reaches FULFILLED from the start state.` (`Dominators.hs:341`, exit status 0);
- the line `PARTY … refraining from A (SHANT)`, which names A and means the opposite of a route.

The marked file of the next paragraph shows the third case: three of its four rules print no `FULFILLED` line at all.

**A neighbour that does exit non-zero: `l4 explore --reachable`.**
`unstable` only.
It asserts that a state where a property holds is reachable, and exits 4 when none is.
The property is a rule over ledger cells, so each route marks itself with a `COMMIT`, and the property is the encoder's, not a dominator test.
Mark A itself and the other route, and ask for "the other route, without A":
`l4 explore e5-16-route-explore.l4 --contract 'remedy, a replacement sailing or the refund' --reachable 'refunded without a replacement sailing'` exits 0, with the Operator's refund as the witness.
For the replacement-sailing-only permission it exits 4, "no state of the 5 states explored satisfies it".
For a rule where the refund comes only after the Passenger took the replacement sailing it exits 4, although the plain property `refunded` holds there (exit 0), which is why the A marker is part of the property.
It tests reachable, not owed: for the permitted-refund rule the verdict is "1 holds", with the refund as the witness, and the exit status is 2 only because the run is partial (time cannot run out on a permission with no `WITHIN`).
(Probe `entry-probes/e5-16-route-explore.l4`, same build.)
Two cautions.
The two sides of an `ROR` must write different cells: one cell written with two values stops the evaluation and `l4 explore` exits 2 (smucclaw/l4-ide#1069).
And the `COMMIT`s blind the dominators answer, because the map stops at them, so the marked file is a second copy of the contract, kept only for `explore`.
Remake it by hand whenever the contract changes, because a stale copy tests the old contract; nothing generates the copy or compares the two.
`main` 1.7.116 has no `l4 explore`: `l4 explore --help` prints the top-level help.

**Where the routes are data, not graph.**
When the alternatives are a list in a notice or form, as in entry [5.15](#e5-15), the requirement is one more clause of the notice's check, run per notice:

```l4
GIVEN notice IS A `Cancellation notice`
GIVETH A BOOLEAN
`a remedy that is not a replacement sailing` notice MEANS
  any (GIVEN remedy YIELD NOT (`is a place on a replacement sailing` remedy)) (notice's remedies)
```

It sits beside "at least two different remedies" in `the notice complies`, and six `#ASSERT`s are all satisfied.
Breaking each clause fails a case: without `nub`, a remedy listed twice; with `AT LEAST 1`, a single remedy and a remedy listed twice; with this clause replaced by `TRUE`, a notice that lists the two replacement sailings and nothing else.
That last case is why the clause exists: where only one option is a burden, "at least two different" already implies an option that is not, and the clause is needed once two or more options are burdens.
(Probe `entry-probes/e5-16-route-data.l4`, `l4 run` exit 0, same build; `main` 1.7.116 reads it and satisfies the same six.)
When the alternatives are branches of the contract's regulative rule, the requirement is the check above, run once per contract.
Use the one where the alternatives are written.
If they are written in both places, run both: they check different objects, the notice and the contract, and either can pass while the other fails.

Meng raised this sentence shape on 2026-12-17: "The second part, "buyer must not be required to pick up", looks like a SHANT, but it's really a higher-order requirement that there be some other route through the graph -- similar to our 'dominator' idea".
The entry is decided by Claude 2026-12-17, pending Meng's review.

**See** [STATE-GRAPH.md](../../../../doc/reference/regulative/STATE-GRAPH.md) ("Asking what has to happen: `--dominators`" and "What the answer does not know"); [explore.md](../../../../doc/reference/regulative/explore.md) ("Checking properties"); entries [5.3](#e5-3) (the prohibition), [5.5](#e5-5) ("is not required to", a duty that does not arise) and [5.15](#e5-15) (the offer).

---

<a id="e5-17"></a>

## 5.17 "continues until", "may terminate", "survives termination" — the end of a contract, and what outlasts it

**Target `unstable` only**, from 2026-12-27; [dialects.md](../dialects.md#since-the-census-endings-and-lasting-duties) says what `main` answers.

**If the source says**

> `"This Agreement continues for 365 days, unless the Customer ends it earlier by at least 30 days' notice. The Customer may end it at once while a missed clean has not been made good. Clauses 5 (Price) and 9 (Confidentiality) survive."`
>
> — invented for this entry, a cleaning contract: no real contract's wording is reproduced here

**It is doing** three things to everything else in the contract: it sets a last day, it gives powers to end earlier, and it lists what those do not touch.
None of the three is a duty of anybody.

**Write** the endings as lines over the part that they end, and what survives beside it:

```l4
GIVETH A DEONTIC Role Act
`the agreement` MEANS
    (EXPIRES ON end
        WHEN PARTY Customer DOES `give notice to end on` end PROVIDED end AT LEAST (THE TIME OF THE ACTION PLUS 30)
     UNTIL PARTY Customer DOES `end the agreement at once` PROVIDED OUTSTANDING (PARTY Cleaner MUST `make good the missed clean`)
     EXPIRES ON 365
        `cl 2 -- a clean every week`)
    RAND `cl 5 -- the price of each clean`
    RAND `cl 9 -- confidentiality`
```

The first line that comes true ends `cl 2`, and nothing else.
Ended at once on day 14, when the clean due by day 13 had been missed, the run says "Kept, for an earlier failure: PARTY Cleaner MUST `make good the missed clean`, due by 16", and the price of the first clean is still owed.
The same act on day 10, with nothing missed, ends nothing.
(Probe `entry-probes/e5-17-ending.l4`, a build of `unstable` at `56f4968018`, 2026-12-27.)

**Read the survival clause against the rule, and not only for itself.**
L4 keeps what is owed because somebody failed, and drops everything else that is under the line.
So an earned price has to stand beside, whether or not the source says that it survives, and so has a ban that outlasts the term.
A source that says that accrued payments do _not_ survive is the rare one, and for it the price goes under the line.

**The price clause is a `MAY`.**
`cl 5` says `PARTY Cleaner MAY clean the offices … HENCE` the Customer must pay, because the duty to clean is already in `cl 2`; one act counts on both sides of the `RAND`.
Give it a `WITHIN` at least as long as the longest wait between two cleans, here 7 days and 3 to make good and 7 more, or it lapses while the contract runs and later cleans go unpaid with no warning.
The clause does not end with the service, so a clean done after the last day, within that `WITHIN`, also earns a price; say so, or end the clause too if the source forbids it.
And two prices open at the same time are both met by one payment: with weekly cleans and 30 days to pay, that is the usual case, so let the act say which clean it pays for, or keep a tally (entry [5.13](#e5-13)).

**Not** the power as an alternative, `… ROR (PARTY Customer MAY end the agreement at once)`.
Using the permission fulfils the whole `ROR`: a clean missed by day 7 and an ending on day 8 is `FULFILLED`, and the duty to make it good is gone.
`l4 check` warns of it (`lint/exit-by-ror`).

**Not** a bare `MAY terminate` among the other clauses.
It is performed, and the other clauses go on.

**See** `doc/reference/regulative/UNTIL.md`; [regulative.md](../regulative.md#ending-a-contract-until-and-expires-target-unstable); entry [5.10](#e5-10) for a default that is a fact given to the rules.

---

<a id="e5-18"></a>

## 5.18 "shall maintain", "shall keep", "at all times" — a duty that something is so

**Target `unstable` only**, from 2026-12-27, and an `l4` that has the `lasting` library.

**If the source says**

> `"The Cleaner shall maintain public liability cover throughout the term, from no later than the fifth day."`
>
> — invented for this entry, a cleaning contract: no real contract's wording is reproduced here

**It is doing** something that no single act settles.
The sentence is about how things stand on every day of the term, and it can be broken on a day when nobody does anything, because the cover ran out.

**Ask of the sentence:** what act begins the state, and what act or day ends it?

- Both have an answer (a policy is taken out and runs out; a register is set up and given up; works start and stop): it is this entry.
- Neither has one ("keep the Customer's affairs confidential", "act honestly at all times"): each wrong is an act by itself, so it is a ban, entry [5.3](#e5-3), with an ending line for the term.
- One act settles it after all ("keep a copy of this notice for the inspector's visit", met by showing it): a `MUST`, entry [5.2](#e5-2).

**Write** what each act does to the state, and then the duty:

```l4
GIVEN act IS AN Act
GIVETH A `Change`
`cl 7 -- what each act does to the cover` act MEANS
    CONSIDER act
    WHEN `take out cover through` day THEN `in order at least through` day
    WHEN `cancel the cover`           THEN `out of order`
    OTHERWISE `no change`

GIVETH A DEONTIC Role Act
`cl 7 -- the Cleaner shall maintain cover` MEANS
    `lasting duty` WITH
        `liable, whoever acts`     IS Cleaner
        `what each act changes`    IS `cl 7 -- what each act does to the cover`
        `watched from`             IS 0
        `at first it is`           IS `out of order`
        `must be in order from`    IS 5
        `must be in order through` IS `no end`
        `if it is out of order`    IS `one failure ends the duty`
        `the consequence`          IS BREACH BY Cleaner BECAUSE "cl 7: no cover"
```

Under `EXPIRES ON 365`, cover through day 100 that nobody renews is a breach at 101, the first day without it.
Renewed on day 90 through day 365, it is `FULFILLED`.
Cancelled by the Insurer on day 50, it is the Cleaner's breach at 50.
(Probe `entry-probes/e5-18-lasting.l4`, same build.)

**Questions the source seldom answers, for the fork register:** is the person excused when somebody else ended the state; does a lapse that is put right at once count; does one failure end the duty or does each one count; is a gap of a day a gap.
The library answers the first "no", and takes your word for the others in `if it is out of order`.

**Not** `PARTY Cleaner MUST take out cover through any day WITHIN 5`.
It answers `FULFILLED` on day 2 and says nothing about the 200 days without cover that follow (probe, T1).

**See** `doc/reference/libraries/lasting.md`, "What it does not do", before you rely on it for two policies or a running balance; [regulative.md](../regulative.md#a-duty-that-something-is-so-lasting-target-unstable).

---

<a id="e5-19"></a>

## 5.19 "may … or must …", "must … or may …" — an "or" that is seldom an `ROR`

**Target `unstable`** for the rows with `UNTIL` or `EXPIRES`.
`main` 1.7.126 gives the same answers as `unstable` for the wrong `ROR`, for the `LEST` of the permission and for the `ROR` of two `MUST`s (2026-12-30); the other rows were not run on it.

**If the source says**

> `"If the flat is flooded, the Landlord may end the lease within 20 days, or must repair the flat within 60 days."`
>
> — invented for this entry: no real contract's wording is reproduced here

**It is doing** one of several things, and the word "or" does not say which.
`ROR` is the obvious translation and is usually wrong: a `MAY` that nobody uses is `FULFILLED` when its time is over, an `ROR` is `FULFILLED` as soon as one side is, so when nobody acts the lapse of the permission settles the clause and the duty is never owed.
L4 reads that as written (Meng, 2026-12-30), so the encoder has to choose the right shape.

**Ask of the sentence, in this order:**

1. If nobody does anything, is somebody in breach? If not, and using either side settles the whole clause at once, `ROR` with the `MAY` is right. A notice that ends the contract after a time is an `EXPIRES`, and not a side of an `ROR`: the `ROR` would be over on the day of the notice.
2. If so, what is the permission there to do: call the duty off, do the same job another way, apply only on some fact, open only once the duty is missed, or only say that the duty may be done early (then write the duty alone)?
3. Where both `UNTIL` and `LEST` look possible: does doing the duty early count? Under `UNTIL` it does; in the `LEST` of a permission the duty has not begun, so an early act is passed over and the party is in breach later.

**Write**

| What the text says                                               | What to write                                                                                                     | If nobody acts                                                                                                    |
| ---------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------- |
| may end the lease in 20 days, or must repair in 60               | `UNTIL PARTY p DOES … WITHIN 20` over the duty                                                                    | breach on day 60                                                                                                  |
| the same, and the repair is not owed before day 20               | the duty as the `LEST` of the `MAY`, `WITHIN 60 OF THE ARMING`                                                    | breach on day 60                                                                                                  |
| must repair the machine, or may replace it instead               | `ROR`, with `MUST` on both sides                                                                                  | breach                                                                                                            |
| must sell no bread for 180 days, or must pay $20,000             | `ROR` of a `SHANT` and a `MUST`                                                                                   | no breach: doing nothing keeps the ban                                                                            |
| must return the deposit, or may set it against what is owed      | an input for what is owed, an `IF`, and the amount that is left                                                   | breach, unless the whole of it is owed                                                                            |
| must hand back or shred, but may keep what the law says          | `IF` for the exception; `ROR` of two `MUST`s for the first "or"                                                   | breach, except for those                                                                                          |
| must pay in 30 days, or with a fee in 14 more                    | `LEST` ([5.6](#e5-6))                                                                                             | breach on day 44                                                                                                  |
| the tenant must pay, or the guarantor if the tenant does not     | `LEST`                                                                                                            | breach by the guarantor                                                                                           |
| the tenant or the guarantor must pay, whichever is asked         | `ROR`, with `MUST` on both sides; a late fee goes in the `LEST` of both, or the breach names only one of them     | breach by both                                                                                                    |
| must pay, or the other side may end the lease                    | `UNTIL … PROVIDED EVER FAILED (…)` over the duty, whose last `LEST` is a `MUST` with no `WITHIN` ([5.17](#e5-17)) | the debt stays open, never a breach; with `LEST BREACH`, a breach, and the answer then shows nothing of an ending |
| must insure, or the other side may, at the first one's expense   | in the `LEST`: `UNTIL PARTY q DOES …` over a last chance to do the duty, and `HENCE` the cost                     | breach, after the last chance                                                                                     |
| must bring it back or pay for it; if neither, a bill may be sent | the row above for each way, joined with `ROR`                                                                     | breach, after the last chance                                                                                     |
| if it is late, the other side may give more time                 | the same, with `HENCE` the duty again                                                                             | breach, after the last chance                                                                                     |
| must take the next sailing, or may ask for the fare back         | `ROR`, with the `MAY` ([5.16](#e5-16))                                                                            | no breach                                                                                                         |
| may confirm, change or cancel                                    | `ROR`, with `MAY` on every side                                                                                   | no breach                                                                                                         |
| one side may end it by a month's notice, or it ends on day 365   | `EXPIRES ON end WHEN PARTY p DOES …` and `EXPIRES ON 365`, one under the other ([5.17](#e5-17))                   | no breach                                                                                                         |
| may pay back early, or must pay back by day 90                   | the duty alone, `WITHIN 90`: any act before the last day counts                                                   | breach on day 90                                                                                                  |
| must pay, and the other side may visit                           | `RAND`                                                                                                            | breach                                                                                                            |
| must repair, or must replace in 14 days (no day for the first)   | ask for the day; `EXPIRES ON` if one day is meant for both                                                        | never a breach until there is a last day                                                                          |

```l4
GIVETH A DEONTIC Actor Action
`repair, until the lease is ended` MEANS
    UNTIL PARTY `Ms Ng` DOES `End the lease` WITHIN 20
        PARTY  `Ms Ng`
        MUST   `Repair the flat`
        WITHIN 60
        LEST   BREACH BY `Ms Ng` BECAUSE "the flat was not repaired"
```

Nobody acting is a breach on day 60; ended on day 10 it is `FULFILLED`; repaired on day 10 it is `FULFILLED`; ended on day 30 it is still a breach on day 60.
(`doc/tutorials/obligations/when-the-text-says-or.l4` in the l4-ide repository runs every row but the two guarantors', the notice and the ones with `EVER FAILED`, which are in `when-the-text-says-or-for-cause.l4` beside it; a build of `unstable`, 2026-12-30.)
What the calling off itself sets off ("or may pay in lieu") is a `HENCE` in the column of the `UNTIL`.
On `main`, which has no `UNTIL` line and no `OF THE ARMING`, write the `LEST` form with the days that are left (`WITHIN 40`), and say in `NOTES.md` that an early repair is not taken.

**"If neither is done, the other side may …"** has two shorter forms, and each loses an answer.
With the bill as a bare `MAY` in both `LEST`s, nobody acting is never a breach.
With the choice `RAND` a `MAY … PROVIDED EVER FAILED (…) AND EVER FAILED (…)`, the breach is dated on the clause's own day and stays one after the bill was paid.
Say in `NOTES.md` which answer the form gives up; in the form of the table, the last chance is a period that the source does not give.

**A sum that may not exist** (a share per delivery, when there were none) goes in the duty, `MUST pay (…)`, where it is worked out only when a payment is offered.
In an `IF` or a `WITHIN` it is worked out at once, and the error stops the run whatever anybody does.
Where the sum is owed by itself and not as one side of an `ROR`, test the count first (`IF n EQUALS 0 THEN FULFILLED ELSE …`), or nobody paying is a breach of a duty to pay a sum that does not exist.

**Test** each such clause with the trace in which nobody acts, `(WAITUNTIL …)` past the last date, before any other.

**Not** `(PARTY p MAY … WITHIN 20) ROR (PARTY p MUST … WITHIN 60)`.
It is `FULFILLED` in all of those histories.
`l4 check` warns of it (`lint/exit-by-ror`), also where the permission has something in its `HENCE`, but not where it is used by its name or where such an `ROR` is under an `EXPIRES`, and it also warns where the answer to question 1 is "no" and the `ROR` is right.

**Not** the `MAY` with its `WITHIN` taken off.
The permission then stays open for ever, and the missed duty is dropped from the answer without a breach.

**See** `doc/tutorials/obligations/when-the-text-says-or.md`, one recipe for each row; `doc/reference/regulative/consequences.md`, "RAND and ROR"; [regulative.md](../regulative.md#ending-a-contract-until-and-expires-target-unstable).
