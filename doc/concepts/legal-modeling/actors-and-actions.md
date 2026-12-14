# Actors, Actions, and Agreement

How L4 decides **who may perform which action** in a regulative rule — the
latest syntax and semantics, with worked examples of what type-checks (✅) and
what is rejected (❌).

This page extends [Regulative Rules](regulative-rules.md). Every example here is
checked against the current compiler. For the research background (thematic
roles, STIT logic, agency law) see
[`ACTOR-ACTIONS-THEORY.md`](ACTOR-ACTIONS-THEORY.md).

---

## Use value-actor (one style, by design)

There are, historically, two ways to attach an actor to an action. **Use
value-actor.** We single out one style not because the other is unsupported — it
works fine, and the check behind it is still live — but for a human reason: a
language is kinder when there is _one obvious way_. A rule author shouldn't have
to carry two competing forms in their head, and someone fluent in one style
shouldn't have to come to grips with the other just to read a colleague's
contract. So the older **type-indexed** style is **deprecated as a surface — do
not use it in new models**; it is kept _operational_ only so existing contracts
keep type-checking.

- **Value-actor — use this.** The actor is a _value_ the action carries
  (`DECLARE Actor IS ONE OF Eater, Drinker`; `eat MEANS Action OF Eater, …`).
  This page is about this style. It is also the more general encoding: it drives
  events natively and is the _only_ one that supports duplex actions,
  parameterised actions, and higher-order procurement. Its actor check is
  value-level (see [boundaries](#7-what-is-not-checked-boundaries)).

- **Type-indexed — deprecated, don't use.** The actor is a phantom _type_ index
  (`DECLARE Action who …`; `eat : Action Eater`; `DEONTIC Eater (Action Eater)`),
  with agreement as a type equality. The system still accepts it — and it has a
  niche strength, the check being _always_ static, even across modules — but it
  is a _second form to learn_, more verbose, and cannot express duplex,
  parameterised, or procured actions. New models should not use it.

Reach for **value-actor** every time. The two are not desugarings of each
other — value-actor is the more general encoding, type-indexed the narrower
special case kept alive operationally — so there is, deliberately, one way to do
this.

---

## 1. Actors are values; actions carry them

A contract has type `DEONTIC <PartyType> <ActionType>`. The modern, recommended
encoding makes **actors ordinary values** of one type, and **actions records
that carry their actor(s)**:

```l4
DECLARE Actor IS ONE OF Eater, Drinker        -- actors are VALUES

DECLARE Action HAS
  actor IS AN Actor
  verb  IS A STRING

eat   MEANS Action OF Eater,   "eat"           -- positional construction
drink MEANS Action OF Drinker, "drink"

GIVETH DEONTIC Actor Action                    -- monomorphic head: ONE party type, ONE action type
```

Because the head `DEONTIC Actor Action` names one real type, the contract
**drives mixed-actor events natively** — no special machinery is required for
the ball to pass between actors. The cost is that "who may do what" becomes a
value-level rule, described next.

> **Older style still works.** A flat union with no actor field
> (`DECLARE Action IS ONE OF payRent, evict`) remains valid; it simply carries
> no actor, so the agreement rule below does not apply to it.

---

## 2. The rule: a party may only perform its own actions

> **A `PARTY p MUST a` obligation — and a `PARTY p DOES a` event — requires `p`
> to be the action `a`'s _performer_.**

The performer is the **first actor-typed field, in positional order** (the
"subject-first" canon — see §3).

✅ **Works** — each actor is obligated to its own action:

```l4
GIVETH DEONTIC Actor Action
`eater eats`     MEANS PARTY Eater   MUST eat   WITHIN 30
`drinker drinks` MEANS PARTY Drinker MUST drink WITHIN 10
```

❌ **Rejected** — a Drinker obligated to an Eater action:

```l4
GIVETH DEONTIC Actor Action
bad MEANS PARTY Drinker MUST eat WITHIN 30
```

```
An actor may only perform its own actions.

  `eat` is performed by `Eater`, not by `Drinker`.
```

The same check fires on **events**, which is what makes cross-actor _driving_
correct:

❌ **Rejected** — a Drinker doing an Eater action in a trace:

```l4
GIVETH DEONTIC Actor Action
contract MEANS PARTY Eater MUST eat WITHIN 30
#TRACE contract AT 0 WITH
  PARTY Drinker DOES eat AT 5        -- `eat` is performed by `Eater`, not by `Drinker`
```

✅ **Works & drives** — the legitimate ping-pong runs to `FULFILLED`:

```l4
GIVETH DEONTIC Actor Action
pingpong MEANS
  PARTY Eater    MUST eat    WITHIN 30
  HENCE PARTY Drinker MUST drink WITHIN 10 HENCE FULFILLED LEST FULFILLED
  LEST  FULFILLED

#TRACE pingpong AT 0 WITH
  PARTY Eater   DOES eat   AT 5
  PARTY Drinker DOES drink AT 8        -- Result: FULFILLED
```

### The action can be written out in the obligation

So far the action in an obligation has been a name (`eat`) or a call to a rule (`send Alice Bob`, section 5).
It can also be the action's own constructor, applied to its fields, written where the obligation names the act.
The performer is the first actor field, as in section 3, and the same check applies.

```l4
DECLARE Who IS ONE OF `the Council`, `the Committee`
DECLARE Direction IS ONE OF dismiss, `refer back`
DECLARE Step IS ONE OF
    `give a direction` HAS `by` IS A Who
                           `the direction` IS A Direction
```

✅ **Works** — the Committee gives the direction.
A field after the performer may be a name of your own, as `d` is here: it takes whichever direction was given, and the `HENCE` can branch on it.

```l4
GIVETH A DEONTIC Who Step
direct MEANS
    PARTY `the Committee` MUST `give a direction` `the Committee` d WITHIN 10
    HENCE CONSIDER d
          WHEN dismiss THEN FULFILLED
          WHEN `refer back` THEN BREACH
```

❌ **Rejected** — the Council cannot be obligated to give a direction that is the Committee's.
It makes no difference that `d` is a name and not a direction: the check reads the first actor field, and that field is the Committee.

```l4
GIVETH A DEONTIC Who Step
bad MEANS PARTY `the Council` MUST `give a direction` `the Committee` d WITHIN 10
```

```
  `give a direction` is performed by `the Committee`, not by `the Council`.
```

Only a bare member of the party type in the performer field is compared.
Where that field holds a name the obligation introduces, an input of the rule, a call, or a constructor with fields of its own, the check has nothing to compare and says nothing; section 7 lists these.
A field after the performer is never read in its place.
Take an action `copy to` with a `by` field and then a `to` field.
`` PARTY `the Council` MUST `copy to` x `the Committee` `` is accepted when `x` is a name of your own: `x` may be the Council, and the Committee is only the recipient.

---

## 3. One actor or several? (the performer canon)

An action may name **one** actor or **several** — and this is a modelling choice
you make when you `DECLARE` it.

- **One-actor action** — a single actor field (e.g. `eat`, below: `actor IS AN
Actor`). That actor is the performer; the obligation falls on them, full stop.

  ```l4
  DECLARE Action HAS actor IS AN Actor, verb IS A STRING
  eat MEANS Action OF Eater, "eat"        -- Eater is the (only) performer
  ```

- **Multi-actor action** — several actor fields (e.g. `SendMessage`, with a
  `from` _and_ a `to`). Exactly one of them is the **performer** — by canon, the
  **first actor in positional order** — and that is the only one the obligation
  binds. The other actor fields (recipient, object, …) are **participants**:
  recorded in the action as data, but _not themselves obligated_.

  ```l4
  DECLARE SendMessage HAS
    from IS AN Actor          -- first actor field = the performer
    to   IS AN Actor          -- a participant: recorded, but not obligated
    body IS A STRING
  ```

The first-actor rule mirrors English Subject–Verb–Object order: `PARTY Alice MUST
send Alice Bob` reads "Alice sends Bob". Being positional, it makes a multi-actor
action **duplex**: one type carries both directions, and whoever sits in the
first slot is the performer.

```l4
DECLARE Actor IS ONE OF Alice, Bob
DECLARE SendMessage HAS
  from IS AN Actor          -- first actor field = the performer
  to   IS AN Actor
  body IS A STRING

aliceToBob MEANS SendMessage OF Alice, Bob, "hi"
bobToAlice MEANS SendMessage OF Bob, Alice, "yo"
```

✅ **Works** — each direction binds its first-slot actor:

```l4
GIVETH DEONTIC Actor SendMessage
fwd MEANS PARTY Alice MUST aliceToBob WITHIN 10    -- performer Alice ✓
rev MEANS PARTY Bob   MUST bobToAlice WITHIN 10    -- performer Bob   ✓ (duplex)
```

❌ **Rejected** — wrong direction; `aliceToBob` is performed by Alice:

```l4
wrong MEANS PARTY Bob MUST aliceToBob WITHIN 10
```

```
  `aliceToBob` is performed by `Alice`, not by `Bob`.
```

> **Canon, not bug.** The order-dependence _is_ the convention — like the
> last-antecedent rule in statutory interpretation. To make Bob the performer,
> construct the message with Bob first. The diagnostic always names the
> performer, so the rule is visible exactly where you'd trip on it.

**An action whose first actor field is its object.**
The canon looks at fields, not at the verb, so an action that names only the person it is done to has that person as its performer.
In an obligation this is refused, as the same action in an event always was:

```l4
DECLARE Who IS ONE OF Employer, Alice
DECLARE Act IS ONE OF
    hire HAS employee IS A Who

GIVETH A DEONTIC Who Act
bad MEANS PARTY Employer MUST hire Alice WITHIN 10
```

```
  `hire` is performed by `Alice`, not by `Employer`.
```

Write the action with its performer first, and the object after it:

```l4
DECLARE Act IS ONE OF
    hire HAS employer IS A Who
             employee IS A Who

GIVETH A DEONTIC Who Act
good MEANS PARTY Employer MUST hire Employer Alice WITHIN 10
```

---

## 4. Two construction styles: positional `OF` and prepositional `WITH`

The same performer is selected whether you build the action positionally or with
named parameters. Read the named fields aloud and they are prepositions —
_from_, _to_, _by_ — the markers of thematic roles.

✅ Both **work** and select `from`/first-slot as the performer:

```l4
positional   MEANS SendMessage OF Alice, Bob, "hi"
prepositional MEANS SendMessage WITH from IS Alice, to IS Bob, body IS "hi"

GIVETH DEONTIC Actor SendMessage
p1 MEANS PARTY Alice MUST positional   WITHIN 10    -- ✓
p2 MEANS PARTY Alice MUST prepositional WITHIN 10   -- ✓
```

> **Note.** With named `WITH` construction of a data constructor the performer is
> the first actor field _as declared_, whatever order you write the fields in,
> whether the construction is a pinned constant, an event, or a parenthesised
> action of an obligation. A rule called with named inputs, `` `copy by rule` WITH sender IS x, … ``,
> is not: it is read by name, in the order the inputs are written, because the
> order a rule lists its inputs in says nothing about the fields of the act it
> builds. The one exception is a call that leaves an input out to a `TYPICALLY`
> default, which is read in the order the rule declares its inputs (section 7).
> Positional `OF` is the canonical form and is always
> correct; keying the performer to a role name (e.g. always `from`) is a planned
> refinement. See the theory note, §3.

---

## 5. Who may perform: one actor, some actors, any actor

Three gradations, all expressed through the actor **type** and how an action
names its performer:

- **one specific actor** — _pin_ it in the action (see _Pinned_ below);
- **any actor** — leave the performer _open_, a parameter any member of the
  actor type can fill (see _Unpinned_ below);
- **some actors** — declare an actor **type** that names exactly that cast (see
  _A named cast_ below).

An action can **pin** specific actors, or leave them open and take them as
arguments (overloading / "duplex by parameter").

**Pinned** — actors fixed in the definition (as above):

```l4
aliceToBob MEANS SendMessage OF Alice, Bob, "hi"
```

**Unpinned** — a function over actors, supplied at the use site. Calling a
rule in the action slot is read the way any other action is: L4 evaluates the
call and compares the result against the event.

```l4
GIVEN from IS AN Actor
      to   IS AN Actor
GIVETH A SendMessage
send from to MEANS SendMessage OF from, to, "hi"
```

✅ **Works** — performer read from the call-site arguments:

```l4
GIVETH DEONTIC Actor SendMessage
okFwd MEANS PARTY Alice MUST send Alice Bob WITHIN 10   -- performer Alice ✓
okRev MEANS PARTY Bob   MUST send Bob Alice WITHIN 10   -- performer Bob   ✓ (duplex)
```

❌ **Rejected** — wrong performer at the call site:

```l4
bad MEANS PARTY Bob MUST send Alice Bob WITHIN 10
```

```
  `send` is performed by `Alice`, not by `Bob`.
```

Before this rule shipped, the action slot had to be written
`MUST EXACTLY send Alice Bob`: the bare applied form was read as a pattern
nothing defines, and the check refused it ("I could not find a definition for
the identifier `send`"). `EXACTLY` still parses and still works — it is just
not needed here any more.

**A named cast (some actors).** To allow a _specific subset_ of actors and no
others, declare an actor **type** that lists exactly them, and use it as the
DEONTIC's actor parameter. There is no subtyping — you choose the cast when you
declare the type — so a non-member is a plain type error.

```l4
DECLARE Tenant IS ONE OF Renter, Landlord       -- the cast: these two, nobody else
DECLARE TAction HAS actor IS A Tenant, verb IS A STRING
GIVEN who IS A Tenant
GIVETH A TAction
negotiate who MEANS TAction OF who, "negotiate"

GIVETH DEONTIC Tenant TAction
okR MEANS PARTY Renter   MUST negotiate Renter   WITHIN 5   -- ✓
okL MEANS PARTY Landlord MUST negotiate Landlord WITHIN 5   -- ✓
-- PARTY Court … is a type error: Court is not a Tenant.
```

---

## 6. Procurement: higher-order actions and the principal/agent line

Law routinely says "X undertakes to **procure** that Y performs action*Y". That
is a \_higher-order* action — one action wrapping another — modelled as a
recursive action type:

```l4
DECLARE Actor IS ONE OF X, Y, Z

DECLARE Action IS ONE OF
  Perform HAS who      IS AN Actor, verb  IS A STRING
  Procure HAS procurer IS AN Actor, inner IS AN Action     -- wraps an Action

shipByY       MEANS Perform OF Y, "ship"
xProcuresShip MEANS Procure OF X, shipByY                  -- X procures that Y ships
```

The outer obligation binds the **procurer**; the inner action keeps its own
performer. So the principal/agent distinction is type-checked:

✅ **Works** — X bears the procurement obligation:

```l4
GIVETH DEONTIC Actor Action
goodProcure MEANS PARTY X MUST xProcuresShip WITHIN 10   -- performer X ✓
```

❌ **Rejected** — a stranger cannot procure _this_ instance:

```l4
strangerProcure MEANS PARTY Z MUST xProcuresShip WITHIN 10
```

```
  `xProcuresShip` is performed by `X`, not by `Z`.
```

❌ **Rejected** — X cannot directly _perform_ Y's action, only _procure_ it:

```l4
xCannotPerform MEANS PARTY X MUST shipByY WITHIN 10
```

```
  `shipByY` is performed by `Y`, not by `X`.
```

Procurement nests (`procure_X(procure_Y(...))` — a delegation chain). To model a
**non-delegable duty**, require a bare `Perform` (no `Procure` wrapper) in that
obligation slot: the party must do it personally.

---

## 7. What is not checked (boundaries)

The check only ever _rejects_; it changes nothing about what a contract does.
It is silent (the obligation is left to runtime) when:

- **the actor is computed**, not a statically-known constructor;
- **the action has no actor field** (flat-union / legacy actions): nothing to
  check, so older contracts are untouched;
- **the action is a named constant declared in another file** and brought in
  with `IMPORT` (constant bodies are not yet threaded through imports); an
  action written out with its fields is checked whichever file declares its
  constructor;
- **the party is quantified**: under `EVERY m IN …` the party is the bound member, and the check is not run;
- **the party type takes a type parameter** (`DECLARE Party a IS ONE OF …`, a contract over `Party NUMBER`): no reading of any kind compares its members.

When the action of an obligation is written out as a constructor with its fields (see "The action can be written out in the obligation" in section 2), or an event or a parenthesised action is written as a named construction (`` `give a direction` WITH `by` IS x, … ``), it is also silent when:

- **the performer field is not a bare member of the party type.**
  A name the obligation introduces (`d`), an input of the rule, a constant, a call, and a constructor with fields of its own are all things the check cannot compare with the party.
  It stops at the first actor field, and a field after it is never taken for the performer, so a recipient that is a member of the party type does not make the obligation fail.
- **the party is not a bare member of the party type.**
  An input, a constant, and a constructor with fields (`Person "Ms Ng"`) are not compared.

A call to a rule (`send Alice Bob`, section 5), a pinned action built from other names (`act MEANS SendMessage OF who, Bob, "hi"`, with `who MEANS Alice`), and an event whose action is written with its fields in order (`PARTY p DOES …`) are read differently, and less carefully.
Their arguments, and the party of the event, are read by name, not by value.
An input, or a constant defined as a member (`who`), is compared as if it were a member of its own.
So `PARTY Alice MUST send x Bob` is rejected as "performed by `x`, not by `Alice`", although `x` may be Alice when the rule runs.
The same holds for an event: with `` chair MEANS `the Council` ``, the event ``PARTY chair DOES `give a direction` `the Council` dismiss`` is rejected as "performed by `the Council`, not by `chair`".
An argument that is itself a call is passed over, and the next argument of the party type is read as the performer.
A rule called with named inputs (`` `copy by rule` WITH sender IS x, … ``) is read by name in the order its inputs are written, and not in the order the rule lists them: that order says nothing about the fields of the act it builds.
The exception is a call that leaves an input out to a `TYPICALLY` default: the checker fills the default in, and the call is then read in the order the rule declares its inputs.
That exception is a known limit, and it is wrong in the same way.
Take a rule `message to` that lists `recipient` first and `sender` second, with `sender` `TYPICALLY Alice`, building a message whose first actor field is the sender, and ``a3 MEANS `message to` WITH recipient IS Bob``.
The message is from Alice, yet `PARTY Alice MUST a3` is rejected as "performed by `Bob`", because the recipient is the first input the rule declares.
It is not new: a build of `unstable` at commit `7c8a28c41b`, before the named-construction readings of this section, refuses it the same way.
In an obligation, writing the action out as a constructor with its fields, with or without brackets around it, leaves an input alone.
Wrapping it in `EXACTLY` does not: ``MUST EXACTLY (`copy to` w B1)`` is read like a call, by name, and is rejected as "performed by `w`" when `w` is an input.
An event written with named fields is read the same careful way, on the constructor's declared fields, whatever order they are written in.
An event written with its fields in order is not.

It compares actors as values and not as types, so it is a complement to, not a
replacement for, the type-level `checkPartyActionAgreement` used by
type-indexed (`Action Eater`) actions.

---

## See also

- [Regulative Rules](regulative-rules.md) — the five slots, events, outcomes
- [Regulative keyword reference](../../reference/regulative/README.md) —
  `PARTY`, `MUST`, `MAY`, `SHANT`, `WITHIN`, `HENCE`, `LEST`, `PROVIDED`,
  `EXACTLY`
- [`specs/done/DEONTIC-PARTY-ACTION-AGREEMENT-SPEC.md`](../../../specs/done/DEONTIC-PARTY-ACTION-AGREEMENT-SPEC.md)
  — the implementation spec
- [`ACTOR-ACTIONS-THEORY.md`](ACTOR-ACTIONS-THEORY.md)
  — theory & bibliography (thematic roles, STIT, agency law)
