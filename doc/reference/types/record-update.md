# BUT WITH

`BUT WITH` makes a copy of a [record](DECLARE.md#records) with something changed.
You name a record you already have, then give only the fields that differ.
Every field you do not mention is copied over.

```l4
DECLARE Person HAS
  name  IS A STRING
  age   IS A NUMBER
  email IS A STRING

alice MEANS Person WITH name IS "Alice", age IS 30, email IS "alice@example.com"

`alice next year` MEANS alice BUT WITH age IS 31

#EVAL `alice next year`     -- Person OF "Alice", 31, "alice@example.com"
#EVAL alice                 -- Person OF "Alice", 30, "alice@example.com"
```

`alice` does not change.
`BUT WITH` makes a second record; it never edits the first one.

**Example file:** [record-update-example.l4](record-update-example.l4)

## When to use it

Legal work often asks about the same case with one thing different: _this applicant, but born three years later_, or _the worked example, but with the second condition not met_.
Written with `BUT WITH`, the difference is the only thing on the page.

It also lets you keep the usual values of a record in one place.
Write the usual record once, give it a name, and copy it wherever one case differs:

```l4
DECLARE Paint HAS
  colour IS A STRING
  coats  IS A NUMBER
  rush   IS A BOOLEAN

`the usual paint job` MEANS Paint WITH colour IS "white", coats IS 2, rush IS FALSE

`the hallway` MEANS `the usual paint job` BUT WITH colour IS "grey"
`the shopfront` MEANS `the usual paint job` BUT WITH coats IS 3, rush IS TRUE
```

## How to write it

```
<record> BUT WITH <field> IS <value>, <field> IS <value>, …
```

Give at least one field.
Separate them with commas, or put each on its own line:

```l4
DECLARE Person HAS
  name  IS A STRING
  age   IS A NUMBER

alice MEANS Person WITH name IS "Alice", age IS 30

`someone else` MEANS alice BUT WITH
  name IS "Bao"
  age  IS 52
```

The record before `BUT WITH` is either a name or an expression in brackets, and only that record is copied.
In `alice EQUALS bao BUT WITH age IS 30`, it is `bao` that is copied.

To copy a field reached with `'s`, or what a function gives back, put it in brackets:

```l4
DECLARE Person HAS
  name IS A STRING
  age  IS A NUMBER

DECLARE Household HAS
  head IS A Person

`the Tans` MEANS Household WITH head IS (Person WITH name IS "Wei", age IS 44)

GIVEN p IS A Person
GIVETH A Person
`a year older` p MEANS p BUT WITH age IS p's age PLUS 1

`the head, renamed` MEANS (`the Tans`'s head) BUT WITH name IS "Wei Ling"
`two years older` MEANS (`a year older` (`the Tans`'s head)) BUT WITH name IS "Wei"
```

## A copy inside a copy

To change a field of a record that is itself a field, copy the inner record too:

```l4
DECLARE Address HAS
  street IS A STRING
  city   IS A STRING

DECLARE Company HAS
  address IS AN Address
  staff   IS A NUMBER

`the company` MEANS Company WITH
  address IS (Address WITH street IS "1 High Street", city IS "Leeds")
  staff   IS 12

`after the move` MEANS `the company` BUT WITH
  address IS (`the company`'s address) BUT WITH city IS "York"
```

An inner `BUT WITH` that separates its fields with commas must have brackets around the whole of it.
Without them, a comma could belong to either list, and L4 refuses:

```l4
`moved and grown` MEANS `the company` BUT WITH
  address IS ((`the company`'s address) BUT WITH street IS "2 Low Road", city IS "York")
  staff IS 20
```

## A new record inside a copy

A record built with [`WITH`](DECLARE.md#records) needs brackets inside a `BUT WITH` if it separates its fields with commas:

```l4
DECLARE Payment HAS
  amount IS A NUMBER
  status IS A STRING

DECLARE Invoice HAS
  payment IS A Payment
  status  IS A STRING

`the invoice` MEANS Invoice WITH
  payment IS (Payment WITH amount IS 0, status IS "due")
  status  IS "open"

`once paid` MEANS `the invoice` BUT WITH payment IS (Payment WITH amount IS 100, status IS "received"), status IS "paid"
```

The brackets say where the new payment ends.
L4 refuses `` `the invoice` BUT WITH payment IS Payment WITH amount IS 100, status IS "paid" ``, because the new payment would take `status IS "paid"` for itself and the invoice would stay open.

Written one field to a line, with no commas, the new record needs no brackets.

## A copy given to a function

In a list of inputs after `OF`, a `BUT WITH` always needs brackets.
Say with them whether you are changing an input or changing what comes back:

```l4
DECLARE Person HAS
  name IS A STRING
  age  IS A NUMBER

GIVEN p IS A Person
      q IS A Person
GIVETH A Person
`the elder` p q MEANS IF p's age GREATER THAN q's age THEN p ELSE q

wei MEANS Person WITH name IS "Wei", age IS 44
bao MEANS Person WITH name IS "Bao", age IS 52

`if Bao were younger` MEANS `the elder` OF wei, (bao BUT WITH age IS 30)
`the elder, renamed` MEANS (`the elder` OF wei, bao) BUT WITH name IS "Elder"
```

`` `the elder` OF wei, bao BUT WITH age IS 30 `` could be read either way, so L4 refuses it.

## What L4 checks

- **The record must have one shape.** A type declared with `HAS` has one set of fields. A type declared `IS ONE OF` with several alternatives does not say which fields there are to copy, so `BUT WITH` is refused on it, and on a plain alternative such as a colour.
- **Every field you give must be a field of that record**, and the value must have the field's type.
- **A field can be given once.**
- **A [computed field](DECLARE.md#computed-fields) cannot be given.** It is worked out from the other fields each time, so after a copy it is worked out from the new ones. In the example file, moving `` `as at year` `` forward changes `age`, and that changes `` `is an adult` ``.
- **The type of the record must be known** where `BUT WITH` is written. A function input written without a type is not enough; add `IS A …` to it.

## Actions in rules

An action in a [regulative rule](../regulative/README.md) can be a copy of another action.
L4 still checks that the party is the one who performs it, reading the copied fields as well as the ones you wrote:

```l4
DECLARE Actor IS ONE OF Alice, Bob

DECLARE Message HAS
  sender    IS AN Actor
  recipient IS AN Actor
  text      IS A STRING

greeting MEANS Message OF Alice, Bob, "hello"
farewell MEANS greeting BUT WITH text IS "goodbye"

GIVETH DEONTIC Actor Message
`say goodbye` MEANS PARTY Alice MUST farewell WITHIN 7
```

`farewell` does not say who sends it, so the sender is the one `greeting` has, which is Alice.
Writing `PARTY Bob MUST farewell` is an error.

## Limits

- One `BUT WITH` takes one list of fields. To copy a copy, give the first one a name and copy that.
- Only a name or a bracketed expression can come before `BUT WITH`.
- `BUT` is a reserved word. To use it as a name, write it between backticks: `` `BUT` ``.

## What other tools see

Running a rule, and exporting it to another system, treat `BUT WITH` as the record written out in full, with every field.
So a trace of a run (`#EVALTRACE`) shows your `BUT WITH`, and under it the whole record it stands for.
Where the part before `BUT WITH` is more than a name, the trace also shows a name `_updateBase` that L4 made to hold it.
The editor, `l4 format`, `l4 nlg` and `l4 render` show the `BUT WITH` as you wrote it.
Where a field is read from the copy, `l4 nlg` and `l4 render` put brackets round it, as in "(the applicant but with age is 41)'s age".

## See also

- [DECLARE](DECLARE.md#records): declaring a record and building one with `WITH`
