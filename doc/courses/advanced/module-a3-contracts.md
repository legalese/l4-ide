# Module A3: Contracts in depth

In this module, you'll learn advanced contract modeling including complex payment terms, recursive obligations, and penalty structures. Find the full working example at the bottom.

## Learning Objectives

By the end of this module, you will be able to:

- Model complex payment schedules
- Implement recursive payment obligations
- Create penalty and interest calculations
- Handle multi-party contracts
- End an agreement, and keep what outlasts it

---

## Contract Modeling Principles

Well-modeled contracts in L4 follow these principles:

1. **Clear parties**: Who has obligations?
2. **Precise actions**: What must be done?
3. **Explicit conditions**: When do obligations apply?
4. **Complete paths**: Every scenario leads to FULFILLED or BREACH
5. **Testable**: Use #TRACE to verify behavior

---

## Case Study: Promissory Note

We'll build a complete promissory note with:

- Principal and interest
- Monthly installments
- Late payment penalties
- Default provisions

### Step 1: Define Types

```l4
-- Money type with currency
DECLARE Money
    HAS `the amount` IS A NUMBER
        `the currency` IS A STRING

-- Currency constructors
GIVEN n IS A NUMBER
GIVETH A Money
USD MEANS Money WITH `the amount` IS n, `the currency` IS "USD"

GIVEN n IS A NUMBER
GIVETH A Money
SGD MEANS Money WITH `the amount` IS n, `the currency` IS "SGD"

-- Party types
DECLARE Party IS ONE OF
    `the borrower party` HAS `the borrower` IS A Borrower
    `the lender party` HAS `the lender` IS A Lender

-- Borrower can be individual or company
DECLARE Borrower IS ONE OF
    `individual borrower` HAS `the person` IS A Person
    `corporate borrower` HAS `the company` IS A Company

DECLARE Lender IS ONE OF
    `individual lender` HAS `the person` IS A Person
    `institutional lender` HAS `the company` IS A Company

-- Payment record
DECLARE Payment
    HAS `the amount` IS A Money
        `the due date` IS A NUMBER  -- Days from commencement

-- Penalty terms
DECLARE `Penalty Terms`
    HAS `the penalty rate` IS A NUMBER
        `the grace period` IS A NUMBER  -- in days
```

### Step 2: Define Loan Terms

```l4
DECLARE `Loan Terms`
    HAS `the principal` IS A Money
        `the annual interest rate` IS A NUMBER
        `the number of installments` IS A NUMBER
        `the days until default` IS A NUMBER
        `the penalty terms` IS A `Penalty Terms`

-- Example loan
`the example loan` MEANS `Loan Terms` WITH
    `the principal`              IS USD 25000
    `the annual interest rate`   IS 0.15             -- 15% annual interest
    `the number of installments` IS 12               -- 12 monthly installments
    `the days until default`     IS 30               -- Default after 30 days late
    `the penalty terms`          IS `Penalty Terms` WITH
                                      `the penalty rate` IS 0.05   -- 5% penalty
                                      `the grace period` IS 10
```

### Step 3: Calculate Payment Schedule

```l4
-- Monthly interest rate
GIVEN terms IS A `Loan Terms`
GIVETH A NUMBER
`monthly rate` MEANS terms's `the annual interest rate` / 12

-- Power function for calculations
GIVEN base IS A NUMBER
      exp IS A NUMBER
GIVETH A NUMBER
`power` MEANS
    IF exp = 0
    THEN 1
    ELSE IF exp = 1
         THEN base
         ELSE base * `power` base (exp - 1)

-- Monthly payment using amortization formula
-- PMT = P × (r(1+r)^n) / ((1+r)^n - 1)
GIVEN terms IS A `Loan Terms`
GIVETH A Money
`monthly payment amount` MEANS
    Money WITH `the amount` IS payment, `the currency` IS terms's `the principal`'s `the currency`
    WHERE
        p MEANS terms's `the principal`'s `the amount`
        r MEANS `monthly rate` terms
        n MEANS terms's `the number of installments`
        `the compound factor` MEANS `power` (1 + r) n
        payment MEANS p * (r * `the compound factor`) / (`the compound factor` - 1)
```

---

## Recursive Payment Obligations

The key insight: **payment obligations are recursive**. After each payment, there's another payment (until paid off).

```l4
-- Actions for the loan contract
DECLARE `Loan Action` IS ONE OF
    `pay installment` HAS `the recipient` IS A Lender
                          `the amount` IS A Money

-- Validate payment amount
GIVEN paid IS A Money
      expected IS A Money
GIVETH A BOOLEAN
`is valid payment` MEANS
    paid's `the currency` EQUALS expected's `the currency`
    AND paid's `the amount` >= (expected's `the amount` - 0.05)  -- Allow small rounding

-- The recursive payment obligation
GIVEN terms IS A `Loan Terms`
      debtor IS A Borrower
      creditor IS A Lender
      outstanding IS A Money  -- Remaining balance
GIVETH A DEONTIC Party `Loan Action`
`payment obligation` MEANS
    IF outstanding's `the amount` > 0
    THEN
        PARTY `the borrower party` debtor
        MUST `pay installment` creditor
                               `the amount paid` PROVIDED `the amount paid`'s `the amount` >= `the payment due`'s `the amount`
        WITHIN `the next due date`
        HENCE
            -- Recursive call with reduced balance
            `payment obligation` terms debtor creditor `the new outstanding balance`
        LEST
            -- Late: apply penalty
            `late payment handling` terms debtor creditor outstanding
    ELSE FULFILLED
    WHERE
        -- Calculate next payment
        `the payment due` MEANS `calculate next payment` terms outstanding
        `the next due date` MEANS `calculate due date` terms outstanding
        -- After payment, reduce outstanding (simplified)
        `the new outstanding balance` MEANS Money WITH
            `the amount`   IS outstanding's `the amount` - `the payment due`'s `the amount`
            `the currency` IS outstanding's `the currency`
```

### Late Payment with Penalty

```l4
GIVEN terms IS A `Loan Terms`
      debtor IS A Borrower
      creditor IS A Lender
      outstanding IS A Money
GIVETH A DEONTIC Party `Loan Action`
`late payment handling` MEANS
    -- Grace period with penalty interest
    PARTY `the borrower party` debtor
    MUST `pay installment` creditor
                           `the amount paid` PROVIDED `the amount paid`'s `the amount` >= `the payment with penalty`'s `the amount`
    WITHIN (`the next due date` + terms's `the penalty terms`'s `the grace period`)
    HENCE
        -- Continue with remaining payments
        `payment obligation` terms debtor creditor `the new outstanding balance`
    LEST
        -- Default: full balance due
        `default handling` terms debtor creditor outstanding
    WHERE
        `the base payment` MEANS `calculate next payment` terms outstanding
        `the penalty amount` MEANS `the base payment`'s `the amount` * terms's `the penalty terms`'s `the penalty rate`
        `the payment with penalty` MEANS Money WITH
            `the amount`   IS `the base payment`'s `the amount` + `the penalty amount`
            `the currency` IS `the base payment`'s `the currency`
        `the next due date` MEANS `calculate due date` terms outstanding
        `the new outstanding balance` MEANS Money WITH
            `the amount`   IS outstanding's `the amount` - `the payment with penalty`'s `the amount`
            `the currency` IS outstanding's `the currency`
```

### Default: Full Balance Due

```l4
GIVEN terms IS A `Loan Terms`
      debtor IS A Borrower
      creditor IS A Lender
      outstanding IS A Money
GIVETH A DEONTIC Party `Loan Action`
`default handling` MEANS
    PARTY `the borrower party` debtor
    MUST `pay installment` creditor
                           outstanding  -- Full balance required
    WITHIN terms's `the days until default`
    HENCE FULFILLED
    LEST BREACH BY (`the borrower party` debtor) BECAUSE "loan default"
```

---

## Testing with #TRACE

### Happy Path: All Payments On Time

```l4
-- Define test parties
`Alice the borrower` MEANS `individual borrower` (Person WITH `the name` IS "Alice")
`Bob the lender` MEANS `individual lender` (Person WITH `the name` IS "Bob")

#TRACE `payment obligation` `the example loan` `Alice the borrower` `Bob the lender` (USD 25000) AT 0 WITH
    PARTY (`the borrower party` `Alice the borrower`) DOES `pay installment` `Bob the lender` (USD 2256.46) AT 30
    PARTY (`the borrower party` `Alice the borrower`) DOES `pay installment` `Bob the lender` (USD 2256.46) AT 60
    PARTY (`the borrower party` `Alice the borrower`) DOES `pay installment` `Bob the lender` (USD 2256.46) AT 90
    -- ... continue for all 12 payments
```

### Late Payment Scenario

```l4
-- First payment on time, second payment late (in grace period)
#TRACE `payment obligation` `the example loan` `Alice the borrower` `Bob the lender` (USD 25000) AT 0 WITH
    PARTY (`the borrower party` `Alice the borrower`) DOES `pay installment` `Bob the lender` (USD 2256.46) AT 30
    -- Second payment late with penalty
    PARTY (`the borrower party` `Alice the borrower`) DOES `pay installment` `Bob the lender` (USD 2369.28) AT 75
```

### Default Scenario

```l4
-- Borrower stops paying
#TRACE `payment obligation` `the example loan` `Alice the borrower` `Bob the lender` (USD 25000) AT 0 WITH
    PARTY (`the borrower party` `Alice the borrower`) DOES `pay installment` `Bob the lender` (USD 2256.46) AT 30
    -- No more payments... contract should reach BREACH
```

---

## Actor-Correctness and the Performer Rule

L4 enforces that the `PARTY` named in an obligation is the _performer_ of the
action — the actor in the first actor-typed field of the action record (subject-first
canon). This catches assignment errors and models the principal/agent distinction.

### Procurement: higher-order actions

Law often says "X undertakes to _procure_ that Y performs action_Y". L4 models
this with a recursive action type — an outer `Procure` wrapping an inner action,
with the procurer in the first slot:

```l4
DECLARE Actor IS ONE OF
    Buyer
    Seller
    LogisticsProvider

DECLARE ContractAction IS ONE OF
    Perform HAS who      IS AN Actor, verb  IS A STRING
    Procure HAS procurer IS AN Actor, inner IS A ContractAction

-- Leaf actions
deliverByLogistics     MEANS Perform OF LogisticsProvider, "deliver goods"

-- Seller procures that LogisticsProvider delivers
sellerProcuresDelivery MEANS Procure OF Seller, deliverByLogistics

-- ✅ Seller bears the procurement obligation (procurer = first slot = Seller)
GIVETH A DEONTIC Actor ContractAction
`seller arranges delivery` MEANS
    PARTY Seller
    MUST sellerProcuresDelivery
    WITHIN 14
    HENCE FULFILLED
    LEST BREACH BY Seller BECAUSE "seller failed to arrange delivery"

-- ❌ rejected: `sellerProcuresDelivery` is performed by `Seller`, not by `Buyer`
-- bad MEANS PARTY Buyer MUST sellerProcuresDelivery WITHIN 14 ...
```

Procurement nests — `Procure(X, Procure(Y, ...))` models a delegation chain. A
**non-delegable duty** is modelled by requiring a bare `Perform` (no `Procure`
wrapper) in the obligation slot: the obligated party must perform personally.

See [Actors and Actions](../../concepts/legal-modeling/actors-and-actions.md) for
the full performer-rule reference, duplex actions, and parameterised
(rule-applied) actions.

---

## Multi-Party Contracts

Some contracts involve more than two parties:

```l4
-- Escrow arrangement: Buyer, Seller, Escrow Agent
DECLARE `Escrow Party` IS ONE OF `the buyer`, `the seller`, `the escrow agent`

DECLARE `Escrow Action` IS ONE OF
    `deposit funds` HAS `the amount` IS A Money
    `deliver goods`
    `release funds to seller`
    `return funds to buyer`

GIVEN amount IS A Money
GIVETH A DEONTIC `Escrow Party` `Escrow Action`
`escrow arrangement` MEANS
    -- Buyer deposits funds
    PARTY `the buyer`
    MUST `deposit funds` amount
    WITHIN 7
    HENCE
        -- Seller delivers goods
        PARTY `the seller`
        MUST `deliver goods`
        WITHIN 14
        HENCE
            -- Escrow releases to seller
            PARTY `the escrow agent`
            MUST `release funds to seller`
            WITHIN 3
            HENCE FULFILLED
            LEST BREACH BY `the escrow agent` BECAUSE "escrow agent failed to release funds"
        LEST
            -- Seller didn't deliver, return funds
            PARTY `the escrow agent`
            MUST `return funds to buyer`
            WITHIN 3
            HENCE BREACH BY `the seller` BECAUSE "seller failed to deliver goods"
            LEST BREACH BY `the escrow agent` BECAUSE "escrow agent failed to return funds"
    LEST BREACH BY `the buyer` BECAUSE "buyer failed to deposit funds"
```

---

## Parallel Obligations with RAND

When multiple obligations must all be fulfilled:

```l4
-- Types for service contract examples
DECLARE `Service Party` IS ONE OF Provider, Client

DECLARE `Contract Action` IS ONE OF
    `deliver service`
    `provide documentation`
    `ship goods`
    `arrange pickup`
    `make payment`

-- Service contract: Provider must deliver service AND provide documentation
GIVETH A DEONTIC `Service Party` `Contract Action`
`service delivery` MEANS
    (PARTY Provider MUST `deliver service` WITHIN 30 HENCE FULFILLED LEST BREACH BY Provider BECAUSE "failed to deliver service")
    RAND
    (PARTY Provider MUST `provide documentation` WITHIN 30 HENCE FULFILLED LEST BREACH BY Provider BECAUSE "failed to provide documentation")
```

Both obligations must be fulfilled for the contract to be fulfilled.

---

## Alternative Obligations with ROR

When fulfilling any one obligation is sufficient:

```l4
-- Delivery options: Ship OR pickup
GIVETH A DEONTIC `Service Party` `Contract Action`
`delivery options` MEANS
    (PARTY Provider MUST `ship goods` WITHIN 14 HENCE FULFILLED LEST BREACH BY Provider BECAUSE "failed to ship")
    ROR
    (PARTY Provider MUST `arrange pickup` WITHIN 7 HENCE FULFILLED LEST BREACH BY Provider BECAUSE "failed to arrange pickup")
```

Either shipping or arranging pickup fulfills the delivery obligation.

---

## Practical Patterns

### Minimum Payment

```l4
-- Credit card style: Pay minimum or full balance
DECLARE `Card Party` IS ONE OF Cardholder, Bank

DECLARE `Card Action` IS ONE OF
    `pay` HAS `the payment amount` IS A NUMBER

GIVEN balance IS A Money
      `the minimum percentage` IS A NUMBER
GIVETH A DEONTIC `Card Party` `Card Action`
`credit payment` MEANS
    PARTY Cardholder
    MUST `pay` `the amount paid` PROVIDED `the amount paid` >= `the minimum payment`
    WITHIN 30
    HENCE
        IF `the amount paid` >= balance's `the amount`
        THEN FULFILLED  -- Paid in full
        ELSE `credit payment` `the new balance` `the minimum percentage`  -- Recurse with new balance
    LEST BREACH BY Cardholder BECAUSE "missed credit card payment"
    WHERE
        `the minimum payment` MEANS balance's `the amount` * `the minimum percentage`
        `the new balance` MEANS Money WITH `the amount` IS balance's `the amount` - `the minimum payment`, `the currency` IS balance's `the currency`
```

### Milestone-Based Payment

```l4
DECLARE Milestone IS ONE OF
    Design
    Development
    Testing
    Delivery

DECLARE `Milestone Action` IS ONE OF
    `complete milestone` HAS `the completed milestone` IS A Milestone
    `pay milestone` HAS `the paid milestone` IS A Milestone

GIVEN milestones IS A LIST OF Milestone
GIVETH A DEONTIC `Service Party` `Milestone Action`
`milestone payments` MEANS
    CONSIDER milestones
    WHEN EMPTY THEN FULFILLED
    WHEN m FOLLOWED BY rest THEN
        PARTY Provider
        MUST `complete milestone` m
        WITHIN 30
        HENCE
            PARTY Client
            MUST `pay milestone` m
            WITHIN 14
            HENCE `milestone payments` rest  -- Recurse
            LEST BREACH BY Client BECAUSE "client failed to pay milestone"
        LEST BREACH BY Provider BECAUSE "provider failed to complete milestone"
```

---

## Ending an Agreement, and What Outlasts It

An agreement for services usually has three kinds of clause, and its end treats them differently:

- **the service itself**, which stops;
- **money that was earned**, which is still to be paid;
- **promises for afterwards**, such as secrecy, which go on.

An ending line, `UNTIL` or `EXPIRES`, ends everything that is written under it.
So the service goes under the line, and the other two stand beside it, joined with `RAND`:

```l4
DECLARE `Support Action` IS ONE OF
    `run the help desk for a month`
    `pay the monthly fee`
    `give notice` HAS `the last day` IS A NUMBER
    `disclose client data`

-- What ends: a month of service, and the next, and the next.
GIVETH A DEONTIC `Service Party` `Support Action`
`the monthly service` MEANS
    PARTY Provider
    MUST `run the help desk for a month`
    WITHIN 30
    HENCE `the monthly service`
    LEST BREACH BY Provider BECAUSE "the help desk was not run"

-- What outlasts it: the fee for a month that was worked.
GIVETH A DEONTIC `Service Party` `Support Action`
`the fee for each month worked` MEANS
    PARTY Provider
    MAY `run the help desk for a month`
    WITHIN 30
    HENCE (PARTY Client
           MUST `pay the monthly fee`
           WITHIN 14
           LEST BREACH BY Client BECAUSE "the monthly fee was not paid")
          RAND `the fee for each month worked`

-- And this: the client's data stays secret, for two years from the start.
GIVETH A DEONTIC `Service Party` `Support Action`
`the client's data stays secret` MEANS
    PARTY Provider
    SHANT `disclose client data`
    WITHIN 730
    LEST BREACH BY Provider BECAUSE "client data was disclosed"

GIVETH A DEONTIC `Service Party` `Support Action`
`the support agreement` MEANS
    (EXPIRES ON end
        WHEN PARTY Client DOES `give notice` end PROVIDED end AT LEAST (THE TIME OF THE ACTION PLUS 30)
     EXPIRES ON 365
        `the monthly service`)
    RAND `the fee for each month worked`
    RAND `the client's data stays secret`
```

Four things in it are worth a second look.

- **The fee is a clause of its own.** If it stood in the `HENCE` of the service, it would be under the ending line, and the last month's fee would be lost with the service. L4 warns of that when it checks the file. The clause says `MAY`, because the duty to run the help desk is already in the service; all it adds is that _if_ a month is worked, a fee is due.
- **The clause starts itself again after its `HENCE`**, as the service does, so that a fee falls due after every month worked and not only after the first.
- **It does not end with the service.** That is its purpose, but it also means that a month worked after the last day still earns a fee, if it comes within 30 days of the month before.
- **One payment meets every fee that is open.** If two months are worked before either is paid for, a single `` `pay the monthly fee` `` settles both, because nothing in the act says which month it is for. Where that can happen, give the act a detail for the month.

Here the client gives notice on day 40 for day 75, and does not pay for the last month:

```l4
-- Notice on day 40 for day 75. The last month was worked by day 74, so its fee
-- is due by day 88, although the service has ended by then. It is not paid.
#TRACE `the support agreement` AT 0 WITH
    PARTY Provider DOES `run the help desk for a month` AT 28
    PARTY Client   DOES `pay the monthly fee`           AT 35
    PARTY Client   DOES `give notice` 75                AT 40
    PARTY Provider DOES `run the help desk for a month` AT 55
    PARTY Client   DOES `pay the monthly fee`           AT 60
    PARTY Provider DOES `run the help desk for a month` AT 74
    WAITUNTIL 90
```

```
Result:
  DEONTIC BREACHED:
    BREACH
    BY Client
    BECAUSE "the monthly fee was not paid"
    AT 88

Notes:
  The last day, 75, is over. Ended unfinished: PARTY Provider MUST `run the help desk for a month`, due by 104.
```

The service ended on day 75, and the fee was still due on day 88.

If you have not met `UNTIL` and `EXPIRES` before, [How a Contract Ends](../../tutorials/obligations/how-a-contract-ends.md) takes them one at a time, and shows how to end a contract because the other side has failed.
A clause such as "the provider shall maintain insurance" is neither a service nor a ban: see [Keeping Something So](../../tutorials/obligations/keeping-something-so.md).

---

## Exercise: Model a Security Deposit

Encode this clause:

> **Security Deposit Return:** At the end of the lease, the landlord must either
> (a) refund the deposit in full within 14 days, or
> (b) send an itemized list of deductions within 7 days and refund the balance within 21 days.
> Failing both, the landlord is in breach.

Hint: two alternative obligation chains joined with ROR.

<details>
<summary>Solution</summary>

```l4
DECLARE `Tenancy Party` IS ONE OF
    `the landlord`
    `the tenant`

DECLARE `Tenancy Action` IS ONE OF
    `refund the deposit in full`
    `send an itemized list of deductions`
    `refund the balance`

GIVETH A DEONTIC `Tenancy Party` `Tenancy Action`
`deposit return obligation` MEANS
    (PARTY `the landlord`
     MUST `refund the deposit in full`
     WITHIN 14
     HENCE FULFILLED
     LEST BREACH BY `the landlord` BECAUSE "failed to refund the deposit")
    ROR
    (PARTY `the landlord`
     MUST `send an itemized list of deductions`
     WITHIN 7
     HENCE
        PARTY `the landlord`
        MUST `refund the balance`
        WITHIN 21
        HENCE FULFILLED
        LEST BREACH BY `the landlord` BECAUSE "failed to refund the balance"
     LEST BREACH BY `the landlord` BECAUSE "failed to account for deductions")

-- Full refund on time
#TRACE `deposit return obligation` AT 0 WITH
    PARTY `the landlord` DOES `refund the deposit in full` AT 10

-- Itemized deductions then balance refunded
#TRACE `deposit return obligation` AT 0 WITH
    PARTY `the landlord` DOES `send an itemized list of deductions` AT 5
    PARTY `the landlord` DOES `refund the balance` AT 20
```

</details>

---

### Full Example

[module-a3-contracts-examples.l4](module-a3-contracts-examples.l4)

---

## Summary

| Pattern                   | Use Case                            |
| ------------------------- | ----------------------------------- |
| **Recursive obligations** | Installment payments, subscriptions |
| **Penalty structures**    | Late fees, interest                 |
| **Default acceleration**  | Full balance on default             |
| **Multi-party**           | Escrow, three-way agreements        |
| **RAND**                  | Multiple parallel obligations       |
| **ROR**                   | Alternative ways to fulfill         |
| **UNTIL**, **EXPIRES**    | Ending an agreement                 |
| **RAND beside the end**   | Earned fees, secrecy, warranties    |

Key insight: Complex contracts are **compositions of simpler patterns**, often with recursion for repeated obligations.

---

Next, [Module A4: Production patterns](module-a4-production.md) shows how to structure, test and ship a real rulebase.
