L4 in brief. Write only what this guide shows; the checker reads exactly this dialect.

Layout matters: indent a continuation line further than the line it continues. "--" starts a comment that runs to the end of the line. A name in backticks may contain spaces, so write names that read like the source: `the applicant is eligible`. Types: NUMBER, STRING, BOOLEAN (TRUE, FALSE), DATE, LIST OF t, MAYBE t.

1. Types you declare. A record has named fields; an enum lists its cases, and a case may carry fields.

```l4
DECLARE Applicant HAS
    `age`       IS A NUMBER
    `a local` IS A BOOLEAN

DECLARE Status IS ONE OF Pending, Approved, Refused

DECLARE Payment IS ONE OF
    `by card`
    `by transfer` HAS `reference` IS A STRING
```

2. Decisions. Write GIVEN (the inputs) and GIVETH (the type of the answer) directly above each rule; a GIVEN applies to the one rule that follows it, so repeat it for every rule that needs the input. DECIDE name IF is for a yes/no answer; DECIDE name IS or name MEANS gives any value. Read a field with 's. When a rule says something about its input, write it as the sentence, with the input where the sentence puts it (mixfix): ``DECIDE applicant `may apply` IF``, called as `` `the first applicant` `may apply` ``.

```l4
GIVEN applicant IS AN Applicant
GIVETH A BOOLEAN
DECIDE applicant `may apply` IF
        applicant's `age` AT LEAST 18
    AND applicant's `a local`

GIVEN n IS A NUMBER
GIVETH A NUMBER
`double of` MEANS n TIMES 2

#EVAL `double of` 21
#ASSERT `double of` 4 EQUALS 8
```

3. Choices. IF ... THEN ... ELSE ...; BRANCH for several cases in order (OTHERWISE last, every arm indented further than BRANCH); CONSIDER to match the cases of an enum.

```l4
DECLARE Status IS ONE OF Pending, Approved, Refused

GIVEN age IS A NUMBER
GIVETH A NUMBER
DECIDE `ticket price` IS
    BRANCH
        IF age LESS THAN 5  THEN 0
        IF age LESS THAN 16 THEN 6
        OTHERWISE                12

GIVEN status IS A Status
GIVETH A STRING
DECIDE `describe` IS
    CONSIDER status
    WHEN Pending  THEN "waiting"
    WHEN Approved THEN "granted"
    OTHERWISE          "not granted"

#ASSERT `ticket price` 10 EQUALS 6
#ASSERT `describe` Approved EQUALS "granted"
```

4. Logic and numbers. AND, OR, NOT, EQUALS, GREATER THAN, LESS THAN, AT LEAST, AT MOST, PLUS, MINUS, TIMES, DIVIDED BY, MODULO. Put brackets round every mixed AND/OR group, and write NOT (a AND b) or (NOT a) AND b, never NOT a AND b. 2% means 0.02. With IMPORT prelude: min, max, sum, count, filter, map, elem, any, all.

```l4
IMPORT prelude

GIVEN a IS A BOOLEAN, b IS A BOOLEAN, c IS A BOOLEAN
GIVETH A BOOLEAN
DECIDE `either route` IF
    (a AND b) OR (NOT c)

GIVEN amounts IS A LIST OF NUMBER
GIVETH A NUMBER
DECIDE `total with 10% added` IS sum amounts TIMES 110%

#ASSERT `total with 10% added` (LIST 100, 100) EQUALS 220
#ASSERT `either route` TRUE FALSE TRUE EQUALS FALSE
```

5. Missing values. MAYBE t holds JUST value or NOTHING. To say a rule gives no answer for a case, use REFUSE "reason".

```l4
GIVEN income IS A MAYBE NUMBER
GIVETH A NUMBER
DECIDE `income or zero` IS
    CONSIDER income
    WHEN NOTHING THEN 0
    WHEN JUST x  THEN x

GIVEN n IS A NUMBER
GIVETH A NUMBER
DECIDE `rate for` IS
    IF n EQUALS 1 THEN 10
    ELSE REFUSE "no rate is stated for this case"

#ASSERT `income or zero` NOTHING EQUALS 0
#ASSERT `income or zero` (JUST 7) EQUALS 7
#ASSERT REFUSED `rate for` 2
```

6. Dates. IMPORT daydate first. Date takes DAY, then MONTH, then YEAR, so write the date in a comment beside it. DATE PLUS n adds n days; dates compare with AT LEAST, AT MOST, EQUALS.

```l4
IMPORT daydate

GIVEN notice IS A DATE
GIVETH A DATE
DECIDE `reply due` IS notice PLUS 30

-- 15 January 2025 plus 30 days is 14 February 2025
#ASSERT `reply due` (Date 15 1 2025) EQUALS Date 14 2 2025
#ASSERT Date 14 2 2025 AT MOST Date 1 3 2025
```

7. Obligations with deadlines (use only when the text says who must, may or shall not do something by when). PARTY says who; MUST, MAY or SHANT says what; WITHIN counts days from when the obligation starts; HENCE is what follows when it is done; LEST is what follows when the time runs out. Write BECAUSE "reason" on every BREACH. Declare the parties and the acts as enums first. Do not put LEST on a MAY. Use #TRACE to test: each event says who did what, at what day.

```l4
DECLARE Party IS ONE OF Buyer, Seller
DECLARE Act IS ONE OF
    pay HAS amount IS A NUMBER
    deliver

`sale` MEANS
    PARTY Buyer
    MUST pay 100
    WITHIN 14
    HENCE (
        PARTY Seller
        MUST deliver
        WITHIN 7
        HENCE FULFILLED
        LEST BREACH BY Seller BECAUSE "goods not delivered within 7 days of payment"
    )
    LEST BREACH BY Buyer BECAUSE "payment not made within 14 days"

#TRACE `sale` AT 0 WITH
    PARTY Buyer DOES pay 100 AT 3
    PARTY Seller DOES deliver AT 6
```

8. Labels from the source. When the text numbers its items, carry each item's label as a quoted string on the same line as its condition, joined by `...` (three ASCII dots), and put the words that introduce the list (the chapeau) as a quoted string first. `..` starts each item of a list; the LAST item starts with the keyword itself, `OR` for "any of" (or `AND` for "all of"), as the text spells it. The logic map prints the labels and the chapeau beside the boxes.

```l4
DECLARE Transfer HAS
    `to the issuer of the securities`  IS A BOOLEAN
    `to an accredited investor`        IS A BOOLEAN
    `to a member of the family`        IS A BOOLEAN

GIVEN transfer IS A Transfer
GIVETH A BOOLEAN
transfer `falls within an exception` MEANS
        "unless such securities are transferred:"
    ..  "(1)" ... transfer's `to the issuer of the securities`
    ..  "(2)" ... transfer's `to an accredited investor`
    OR  "(3)" ... transfer's `to a member of the family`

#ASSERT (Transfer WITH `to the issuer of the securities` IS FALSE, `to an accredited investor` IS TRUE, `to a member of the family` IS FALSE) `falls within an exception`
#ASSERT NOT (Transfer WITH `to the issuer of the securities` IS FALSE, `to an accredited investor` IS FALSE, `to a member of the family` IS FALSE) `falls within an exception`
```

Never write these; the checker rejects them or reads them differently:

- a GIVEN above several rules or above a "§" heading (repeat it on each rule); TYPICALLY; a DECLARE with no fields; SET OF or any set function; EVERY or WHOSE; RECORD, COMMIT, ATTEST, RECALL; any line starting with "@" (leave annotations out); IMPORT hierarchy; field names used bare without the input ("applicant's age", never just "age", for a record input); MUST DO (write MUST); WITHIN ... OF THE DEADLINE; AFTER; BREACH BY LIST; MAY with LEST; calling a rule inside a MUST action (write the act instead); an input's name inside an action (use PROVIDED: MUST pay amount PROVIDED amount AT LEAST 10); YMD (use Date day month year); RULES EFFECTIVE DATE; EVAL UNDER ... forms; IS INTEGER.
