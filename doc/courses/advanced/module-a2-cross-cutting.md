# Module A2: Cross-cutting concerns

In this module, you'll learn patterns for concerns that span multiple rules: timing, notices, appeals, and escalation. Find a full working example at the end.

## Learning Objectives

By the end of this module, you will be able to:

- Model complex timing requirements
- Implement notice-and-cure patterns
- Build appeal procedures
- Create escalation chains

---

## Cross-Cutting Concerns

Some patterns appear repeatedly across legal rules:

| Concern           | Example                                        |
| ----------------- | ---------------------------------------------- |
| **Timing**        | "within 30 days", "as soon as practicable"     |
| **Notices**       | "Commissioner may issue notice", "cure period" |
| **Appeals**       | "may appeal within 21 days"                    |
| **Escalation**    | Warning → Penalty → Suspension → Removal       |
| **Grace Periods** | "10-day grace period before late fee"          |

Rather than copy-paste these patterns, we create reusable abstractions.

### The Performer Rule in Cross-Cutting Patterns

Whenever an action carries an actor field, L4 enforces that the `PARTY` in an
obligation matches the action's _performer_ (the first actor-typed field in
positional order). This is especially relevant to **notice-and-cure** and
**duplex notification** patterns where two actors alternate obligations.

**Duplex notification** — one action type, two directions, performer = first slot:

```l4
DECLARE Actor IS ONE OF
    RegulatorActor
    SubjectActor

DECLARE NotifyAction HAS
    sender   IS AN Actor    -- first actor field = performer
    receiver IS AN Actor
    message  IS A STRING

-- Pinned in each direction
`regulator notifies subject` MEANS NotifyAction OF RegulatorActor, SubjectActor, "notice issued"
`subject notifies regulator` MEANS NotifyAction OF SubjectActor, RegulatorActor, "cure completed"

-- ✅ ping-pong: each actor obligated to its own pinned action
GIVETH A DEONTIC Actor NotifyAction
`notification exchange` MEANS
    PARTY RegulatorActor
    MUST `regulator notifies subject`
    WITHIN 7
    HENCE
        PARTY SubjectActor
        MUST `subject notifies regulator`
        WITHIN 14
        HENCE FULFILLED
        LEST BREACH BY SubjectActor BECAUSE "failed to acknowledge notice"
    LEST BREACH BY RegulatorActor BECAUSE "failed to issue notice"
```

The `sender` field is first, so `RegulatorActor` is the performer of
`regulator notifies subject` and `SubjectActor` is the performer of
`subject notifies regulator`. Swapping the parties would produce:

```
An actor may only perform its own actions.
  `regulator notifies subject` is performed by `RegulatorActor`, not by `SubjectActor`.
```

For the full performer-rule reference including parameterised (rule-applied)
actions and procurement chains, see
[Actors and Actions](../../concepts/legal-modeling/actors-and-actions.md).

---

## Timing Patterns

### Basic Deadlines

```l4
-- Simple deadline: fixed number of days
GIVEN party IS AN Actor
      action IS AN Action
      deadline IS A NUMBER
GIVETH A DEONTIC Actor Action
`obligation within days` MEANS
    PARTY party
    MUST action
    WITHIN deadline
    HENCE FULFILLED
    LEST BREACH
```

### Relative Deadlines

Deadlines relative to events:

```l4
-- "Within 30 days of receiving notice"
GIVEN party IS AN Actor
      action IS AN Action
      `the trigger date` IS A NUMBER  -- Day number when trigger occurred
      `the day limit` IS A NUMBER
GIVETH A DEONTIC Actor Action
`obligation after trigger` MEANS
    PARTY party
    MUST action
    WITHIN (`the trigger date` + `the day limit`)
    HENCE FULFILLED
    LEST BREACH
```

### "As Soon As Practicable"

Vague statutory language requires interpretation:

```l4
-- Common interpretations of "as soon as practicable"
DECLARE `Practicable Deadline` IS ONE OF
    Immediate  -- Within 24 hours
    Prompt     -- Within 7 days
    Reasonable -- Within 14 days
    Extended   -- Within 30 days

GIVEN timing IS A `Practicable Deadline`
GIVETH A NUMBER
`practicable days` MEANS
    CONSIDER timing
    WHEN Immediate THEN 1
    WHEN Prompt THEN 7
    WHEN Reasonable THEN 14
    WHEN Extended THEN 30
```

### Business Days vs Calendar Days

```l4
-- Rough conversion: 5 business days ≈ 7 calendar days
GIVEN `business days` IS A NUMBER
GIVETH A NUMBER
`to calendar days` MEANS
    (`business days` * 7) / 5

-- 10 business days
`ten business days` MEANS `to calendar days` 10  -- ≈ 14 calendar days
```

---

## Notice-and-Cure Pattern

Many regulations follow a notice-and-cure pattern:

1. **Violation detected**
2. **Notice issued** with deadline
3. **Cure period** to fix the issue
4. **Consequence** if not cured

### Generic Notice-and-Cure

```l4
GIVEN regulator IS AN Actor
      regulated IS AN Actor
      violation IS A STRING
      `the cure period` IS A NUMBER
      `the consequence` IS AN Action
GIVETH A DEONTIC Actor Action
`notice and cure` MEANS
    PARTY regulator
    MAY `issue warning notice` violation
    HENCE
        PARTY regulated
        MUST `cure violation`
        WITHIN `the cure period`
        HENCE FULFILLED
        LEST
            PARTY regulator
            MAY `the consequence`
            HENCE BREACH BY regulated BECAUSE "failed to cure violation"
    -- If notice not issued, no further action required
```

### Real Example: Required Steps Notice

From the Jersey Charities Law:

```l4
-- Article 27: Required Steps Notice procedure

DECLARE `Required Steps Notice`
    HAS `the notice id` IS A STRING
        `the issued date` IS A NUMBER
        `the steps` IS A LIST OF STRING
        `the deadline` IS A NUMBER

GIVEN charity IS A `Registered Charity`
      notice IS A `Required Steps Notice`
GIVETH A DEONTIC Actor Action
`required steps procedure` MEANS
    -- Commissioner issues notice
    PARTY `the Commissioner`
    MUST `serve Required Steps Notice`
    WITHIN 30
    HENCE (
        -- Charity must comply
        PARTY `the charity` charity
        MUST `take required steps` notice
        WITHIN notice's `the deadline`
        HENCE
            -- If complied, Commissioner MUST publish
            PARTY `the Commissioner`
            MUST `publish compliance`
            WITHIN 14
            HENCE FULFILLED
            LEST BREACH BY `the Commissioner` BECAUSE "failed to publish compliance"
        LEST
            -- If not complied, Commissioner MAY deregister
            PARTY `the Commissioner`
            MAY `deregister charity`
            HENCE BREACH BY (`the charity` charity) BECAUSE "failed to take required steps"
        )
    LEST BREACH BY `the Commissioner` BECAUSE "failed to serve notice"
```

---

## Appeal Procedures

Appeals are a special pattern: they suspend the original decision and create a new proceeding.

### Generic Appeal Structure

```l4
-- Standard appeal pattern
DECLARE `Appeal Outcome` IS ONE OF
    `appeal allowed`
    `appeal dismissed`
    `appeal partially allowed` HAS `the modifications` IS A STRING

GIVEN appellant IS AN Actor
      `the appeal deadline` IS A NUMBER
GIVETH A DEONTIC Actor Action
`right to appeal` MEANS
    PARTY appellant
    MAY `lodge appeal`
    WITHIN `the appeal deadline`
    HENCE
        -- Appeal body must decide
        PARTY `the appeal body`
        MUST `determine appeal`
        WITHIN 90  -- Typical statutory deadline
        HENCE FULFILLED
        LEST BREACH BY `the appeal body` BECAUSE "failed to determine appeal in time"
```

### Appeal with Suspension Effect

```l4
-- Appeal suspends the original decision
GIVEN decision IS A Decision
      appellant IS AN Actor
      `the appeal deadline` IS A NUMBER
GIVETH A DEONTIC Actor Action
`suspensive appeal` MEANS
    PARTY appellant
    MAY `lodge appeal against` decision
    WITHIN `the appeal deadline`
    HENCE
        -- Appeal must be determined
        PARTY `the appeal body`
        MUST `determine appeal against` decision
        WITHIN 90
        HENCE FULFILLED
        LEST BREACH BY `the appeal body` BECAUSE "failed to determine appeal"
```

### Real Example: Charity Decision Appeals

Article 33 lets a charity appeal a decision of the Commissioner to the Royal Court within 21 days. What happens next depends on what the court decides, so the court's action carries its outcome (`` `decide the appeal` HAS `the outcome` IS A `Court Decision` ``), and the rule names that outcome and passes it on:

```l4
-- What the Royal Court's decision leads to
GIVEN outcome IS A `Court Decision`
GIVETH A DEONTIC Actor Action
`the effect of the court's decision` MEANS
    CONSIDER outcome
    WHEN Upheld THEN FULFILLED
    WHEN Quashed THEN
        PARTY  `the Commissioner`
        MUST   `withdraw the decision`
        WITHIN 7
    WHEN Varied `the new decision` THEN
        PARTY  `the Commissioner`
        MUST   `make the varied decision` `the new decision`
        WITHIN 7

-- Article 33: Appeal Commissioner decision to Royal Court
GIVEN charity IS A `Registered Charity`
      decision IS A `Commissioner Decision`
GIVETH A DEONTIC Actor Action
`appeal commissioner decision` MEANS
    PARTY  `the charity` charity
    MAY    `appeal to the Royal Court` decision
    WITHIN 21  -- 21 days from notification
    HENCE
        -- No statutory deadline for the hearing, so no WITHIN
        PARTY `the Royal Court`
        MUST  `decide the appeal` outcome
        HENCE `the effect of the court's decision` outcome
```

In ``MUST `decide the appeal` outcome``, `outcome` is a new name: it matches whatever outcome the court's event carries, and `HENCE` can use it. In ``MAY `appeal to the Royal Court` decision``, `decision` is already defined, as an input of the rule, so it means that decision: the rule only matches an appeal against it. The tests at the end of the [example file](module-a2-cross-cutting-examples.l4) run an appeal that is quashed and one that is varied.

---

## Escalation Chains

Many enforcement regimes have graduated responses:

### Generic Escalation

```l4
-- Escalation: Warning → Fine → Suspension → Removal

GIVEN subject IS AN Actor
GIVETH A DEONTIC Actor Action
`escalation chain` MEANS
    -- Level 1: Warning
    PARTY `the regulator`
    MAY `issue warning`
    HENCE
        PARTY subject
        MUST `comply with warning`
        WITHIN 30
        HENCE FULFILLED
        LEST
            -- Level 2: Fine
            PARTY `the regulator`
            MAY `impose fine`
            HENCE
                PARTY subject
                MUST `pay fine and comply`
                WITHIN 14
                HENCE FULFILLED
                LEST
                    -- Level 3: Suspension
                    PARTY `the regulator`
                    MAY `suspend registration`
                    HENCE
                        PARTY subject
                        MUST `remedy and apply for reinstatement`
                        WITHIN 60
                        HENCE FULFILLED
                        LEST
                            -- Level 4: Removal
                            PARTY `the regulator`
                            MUST `remove from register`
                            HENCE BREACH
```

### Escalation with Bypass

Sometimes serious violations skip early steps:

```l4
GIVEN violation IS A Violation
      subject IS AN Actor
GIVETH A DEONTIC Actor Action
`enforcement response` MEANS
    IF violation's `the severity` EQUALS Critical
    THEN
        -- Immediate suspension for critical violations, within a day
        PARTY `the regulator`
        MUST `suspend immediately`
        WITHIN 1
        HENCE FULFILLED
        LEST BREACH BY `the regulator` BECAUSE "failed to suspend critical violation"
    ELSE IF violation's `the severity` EQUALS Serious
         THEN
             -- Skip warning for serious violations, go straight to fine
             PARTY `the regulator`
             MAY `impose fine`
             HENCE
                 PARTY subject
                 MUST `pay fine and comply`
                 WITHIN 14
                 HENCE FULFILLED
                 LEST BREACH BY subject BECAUSE "failed to pay fine"
         ELSE
             -- Start with warning for minor violations
             `escalation chain` subject
```

---

## Grace Periods

Grace periods delay consequences:

```l4
-- Payment with grace period before late fee applies
GIVEN debtor IS AN Actor
      amount IS A NUMBER
      `the due date` IS A NUMBER
      `the grace period` IS A NUMBER
      `the late fee rate` IS A NUMBER
GIVETH A DEONTIC Actor Action
`payment with grace` MEANS
    PARTY debtor
    MUST `pay` amount
    WITHIN `the due date`
    HENCE FULFILLED
    LEST
        -- Grace period with late fee
        PARTY debtor
        MUST `pay with late fee` `the late amount`
        WITHIN `the grace period`
        HENCE FULFILLED
        LEST BREACH BY debtor BECAUSE "failed to pay within grace period"
    WHERE
        `the late amount` MEANS amount * (1 + `the late fee rate`)
```

The grace period's `WITHIN` counts from the missed deadline, so it is `` `the grace period` `` itself, not the due date plus the grace period.

---

## Exercise: Model a Procedure

Encode this procedure:

> **Licence Renewal Procedure:**
>
> 1. Licence holder must apply for renewal 30 days before expiry
> 2. If not applied in time, 14-day grace period with late fee
> 3. After grace period, licence suspended
> 4. Suspended licence can be reinstated within 60 days by paying reinstatement fee
> 5. After 60 days, licence is revoked with right to appeal within 21 days

<details>
<summary>Solution</summary>

```l4
-- Separate party type for licence procedures
DECLARE `Licence Party` IS ONE OF
    Holder HAS `the holder name` IS A STRING

-- Licence actions
DECLARE `Licence Action` IS ONE OF
    `apply for renewal`
    `apply with late fee`
    `apply for reinstatement`
    `lodge licence appeal`

GIVEN holder IS A `Licence Party`
      `the expiry date` IS A NUMBER
GIVETH A DEONTIC `Licence Party` `Licence Action`
`licence renewal procedure` MEANS
    PARTY holder
    MUST `apply for renewal`
    WITHIN (`the expiry date` - 30)  -- 30 days before expiry
    HENCE FULFILLED
    LEST
        -- Grace period with late fee
        PARTY holder
        MUST `apply with late fee`
        WITHIN 14  -- 14 day grace period, from when the first deadline is missed
        HENCE FULFILLED
        LEST
            -- Reinstatement period after suspension
            -- DO: an option. Doing it leads to HENCE, letting the time pass to LEST.
            -- (A MAY would do the same here. Left without a LEST, a MAY's
            -- passed deadline ends FULFILLED, and a DO's ends in a breach.)
            PARTY holder
            DO `apply for reinstatement`
            WITHIN 60
            HENCE FULFILLED
            LEST
                -- Revocation with appeal right
                PARTY holder
                MAY `lodge licence appeal`
                WITHIN 21
                HENCE FULFILLED
                -- If no appeal filed, licence is revoked
```

</details>

---

## Full Example

[module-a2-cross-cutting-examples.l4](module-a2-cross-cutting-examples.l4)

---

## Summary

| Pattern             | When to Use                              |
| ------------------- | ---------------------------------------- |
| **Timing**          | Any deadline requirement                 |
| **Notice-and-Cure** | Violations with opportunity to fix       |
| **Appeals**         | Decisions that can be challenged         |
| **Escalation**      | Graduated enforcement responses          |
| **Grace Periods**   | Soft deadlines with delayed consequences |

Key principle: **Abstract common patterns** into reusable functions rather than duplicating code.

---

Next, [Module A3: Contracts in depth](module-a3-contracts.md) covers complex payment terms, recursive obligations and penalty structures.
