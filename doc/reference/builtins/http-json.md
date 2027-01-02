# HTTP and JSON

Built-in functions for calling web APIs and for turning L4 values into JSON and back. They need no `IMPORT`.

**Example:** [http-json-example.l4](http-json-example.l4)

## Where HTTP requests are allowed

`FETCH` and `POST` make a real request every time they are evaluated, and only when their result is needed. They accept `https://` addresses only. Where L4 runs in safe mode, as it does in the browser, both give an error instead of making a request.

## When a request fails

In `l4 run`, a request that fails, for example because the server can't be reached, hides the results of every directive in the file, not only that one.
[When there are no results](../../tutorials/getting-started/l4-cli/run.md#when-there-are-no-results) says what to do.

## FETCH

`FETCH url` sends a GET request and gives the response body as a STRING.

```l4
DECIDE uuid IS FETCH "https://www.uuidtools.com/api/generate/v4"
```

Query parameters can be written in the address: `"https://api.example.com/search?q=lease"`.

## POST

`POST url headers body` sends a POST request and gives the response body as a STRING. All three inputs are STRINGs.

- `headers` holds one header per line, each written `Name: value`. Separate the lines with `\n`: `"content-type: application/json\nauthorization: Bearer abc"`. Use `""` for no headers.
- `body` is sent as it is; build JSON with `JSONENCODE`.

```l4
DECIDE response IS
  POST
    "https://api.example.com/data"
    "content-type: application/json"
    "{\"name\": \"test\"}"
```

## ENV

`ENV name` reads an environment variable of the process that evaluates the file. It gives `JUST` the value, or `NOTHING` when the variable is not set. Use it to keep API keys out of your files.

```l4
DECIDE `the API key` IS
  CONSIDER ENV "API_KEY"
  WHEN JUST key THEN key
  WHEN NOTHING THEN ""
```

## JSONENCODE

`JSONENCODE value` gives the JSON text for any value.

| L4 value                                                | JSON                                                                                 |
| ------------------------------------------------------- | ------------------------------------------------------------------------------------ |
| NUMBER                                                  | a number                                                                             |
| STRING                                                  | a string, with escapes                                                               |
| BOOLEAN                                                 | `true` or `false`                                                                    |
| DATE, TIME, DATETIME                                    | a string, written as below                                                           |
| LIST                                                    | an array                                                                             |
| record (`DECLARE ... HAS`)                              | an object with one entry per field                                                   |
| constructor without fields, such as `Red`               | its name as a string: `"Red"`                                                        |
| constructor with fields, of a type that is not a record | its name as the one key, its fields as an object: `{"Injury": {"days off work": 3}}` |
| `NOTHING`                                               | `null`                                                                               |
| `JUST x`                                                | the JSON for `x`                                                                     |
| `LEFT x`, `RIGHT x`                                     | the side as the one key, the value in an array: `{"LEFT": [x]}`                      |
| an EVENT                                                | an object: `{"party": "Ann", "action": "delivery", "at": 3}`                         |

A `WAITUNTIL` is an event that nobody acted in, so its party and its action are `null`: `{"party": null, "action": null, "at": 10}`.

Ruled 2026-12-04, card E1b, option (a), Meng, no note: every surface is to write an EITHER as `{"LEFT": [x]}` or `{"RIGHT": [x]}` (J3, option B), a constructor with fields as `{"Injury": {...}}` (J1, option A), and a record as its fields alone. The conditions are (1) `JSONENCODE` writes J3-B, which this page's table says and the tests pin; (2) `JSONENCODE` and `l4 batch` write J1-A, in two commits that each revert alone, after #779 reaches `unstable`; (3) then `JSONDECODE (JSONENCODE x)` is `x` for every sum; (4) `main` follows by a later main-bound PR, not #779, with a release-note line that a rule that POSTs an EITHER or such a constructor sends a different body, and with #779's lines on this page for the two forms changing with it. Conditions (1) to (3) have landed on `unstable`. `JSONENCODE` writes both forms (the table above). `l4 batch` writes a result's constructor with fields as `{"Injury": {"days off work": 3}}`, but that half came with #779 itself rather than in a commit of its own, so it cannot be reverted alone. What `JSONENCODE` writes for a type declared with `IS ONE OF`, and for an EITHER, decodes back (`jl4/examples/ok/jsonencode-tagged-constructors.l4`, `jl4/examples/ok/json-encode-either.l4`); a `MAYBE` of a `MAYBE` does not, since `JUST NOTHING` and `NOTHING` are both written `null`. "A record as its fields alone" is what `JSONENCODE` writes; an answer is another matter, and `l4 batch` and `jl4-service` answer a record in its envelope, `{"Person": {...}}`, by card J2, option A (2026-10-15). Condition (4) has not landed: `main` still writes the older forms.

A DATE is written as `"2026-01-31"` and a TIME as `"10:30:00"`, with the fraction of a second after the seconds when there is one (`"10:30:00.5"`).
A DATETIME is written as RFC 3339 in UTC, whatever timezone it carries: 10:30 on 31 January 2026 in `Asia/Singapore` is `"2026-01-31T02:30:00Z"`, with the fraction of a second after the seconds when there is one (`"2026-01-31T02:30:00.5Z"`).
A year before 1000 keeps its four digits (`"0099-01-31T10:30:00Z"`), as RFC 3339 requires.
A year outside 0000 to 9999 is written with a sign or with more digits (`"-0001-01-31T10:30:00Z"`, `"10000-01-31T10:30:00Z"`), which RFC 3339 does not allow; `l4 batch` reads both back, measured on the branch of legalese/l4-ide#860.
Meng ruled on 2026-11-22 (card W1, option B) that every writer of a DATETIME as JSON uses this text; this page describes `JSONENCODE`, and the other writers' pages say what they write. `jl4-service` and the compiled backend answer with this text too, the compiled backend rounding a fraction of a second to the microsecond (it holds the instant as a 64-bit float of seconds, so before 1834 or after 2105 that fraction can be a microsecond or more off); their older answer, `"2026-01-31 10:30:00 UTC"`, is still read by `Datetime`, `TODATETIME`, `JSONDECODE` and `l4 batch` (see [datetime](../libraries/datetime.md)).
It differs from `TOSTRING`, which writes a DATETIME in its own timezone with the offset from UTC (`"2026-01-31T10:30:00+0800"`, and `"...+0000"` for UTC).
`JSONDECODE` reads each of these back at the same type.

```l4
DECLARE Person HAS
  name IS A STRING
  age IS A NUMBER

DECIDE alice IS Person WITH name IS "Alice", age IS 30

-- {"name":"Alice","age":30}
DECIDE `alice as JSON` IS JSONENCODE alice
```

## JSONDECODE

`JSONDECODE text` reads JSON text. It gives `RIGHT value`, or `LEFT message` when the text is not valid JSON. JSON that is valid but does not fit the expected type, such as a record with a field missing or a string where a number belongs, stops the evaluation with an error naming the problem.
The error shows the value it refused as JSON, compactly: `Expected JSON number but got: "abc"`.
A value longer than 200 characters is cut there, and the message ends by saying how much of it is shown, such as `... (the first 200 of 1834 characters)`.

The type you expect guides the decoding, so say it, with `GIVETH` or by the way the result is used.
A `JSONDECODE` with no type to go by is an error in `l4 check`, `check/jsondecode-no-type`, and the message shows how to write the type (ruled by Meng 2026-12-29, old smucclaw/l4-ide#993).
Before that it ran untyped and could build no record: a JSON object came back as `RIGHT OF NOTHING`, with no message and exit status 0.
This is the error for `#EVAL JSONDECODE "{\"x\": 1}"` written on its own, and for a rule with no `GIVETH` that nothing else gives a type.
The decoder reads the type the rest of the module settles, so a decode whose result a `CONSIDER` takes apart as a record, or that is handed to a rule whose type is written, is typed.
A rule cannot ask only whether a text is JSON.
Every decode names the type it reads, so a rule that decodes in order to answer `TRUE` or `FALSE` asks whether the text is JSON of that type, and JSON of another shape, such as `42` where a record is wanted, stops the evaluation with an error.
Write the question for the shape the rule goes on to use: decode under a `GIVETH AN EITHER STRING <the record>` and answer `TRUE` for `RIGHT` and `FALSE` for `LEFT`, as `reads as a person` does in [the example file](http-json-example.l4).
Ruled by Meng 2026-12-29: no built-in for the question alone, because none of the files of Commons or of the examples asks it, apart from that one documentation example.

How each kind of JSON decodes:

- A JSON object decodes to a record whose field names match its keys. Keys the record does not declare are ignored, except for a number with a power of more than nine digits (below).
- An array decodes to a LIST, a number to a NUMBER, a string to a STRING, `true` and `false` to a BOOLEAN.
- A number with a power of ten above 1024 or below -1024, such as `1e5000`, stops the evaluation with an error.
  The power is the number after `e`, less one for each digit after the decimal point, so `1e1025` is refused and `1.0e1025` is not.
  Nought is taken, unless its power has more than nine digits.
  A power with more than nine digits, such as the one in `1e18446744073709551617`, is refused with the same error, whatever number it belongs to: it is too long for a machine integer, and is not read as another power.
  The text is read as JSON first, so a text that is not JSON is `LEFT` whatever it has in it (`"error id 3e1234567890"`).
  Where it is JSON, every number in it is looked at for such a power, so it stops the evaluation also in a key the record does not declare, which is otherwise ignored.
  The power is counted by its value, not by its digits: `1e+00000000000002` is `100`.
- `null` decodes to `NOTHING` for a MAYBE type; any other value decodes to `JUST` it.
- A DATE, a TIME and a DATETIME decode from a string. A DATE is written year first, `"2026-01-31"` or `"2026-1-5"`, or as `TODATE` reads one, such as `"31/01/2026"`. A date with a time after it, such as `"2026-01-31T10:30:00Z"`, is refused, as `TODATE` refuses it. A TIME is written as `TOTIME` reads one, `"14:30"`, `"14:30:00"` or `"14:30:15.5"`, or with a field of one digit, `"1:5"`; a second 60 is the second after it, so `"12:30:60"` is 12:31:00. A time followed by `Z`, an offset such as `+08:00`, or the name of a zone, such as `"14:30:00Z"` or `"14:30:00 Asia/Singapore"`, is refused, as `TOTIME` refuses it, because a TIME has no zone. A DATETIME is read from the text `TODATETIME` reads ([the text a DATETIME is read from](../libraries/datetime.md#the-text-a-datetime-is-read-from)): a date, `T` or a space, the time (with its seconds, which may be left out before `Z`, `UTC` or a space and `UTC` or `GMT`), and then `Z`, an offset, or the word `UTC` or `GMT`, as in `"2026-01-31T10:30:00+08:00"`, or a space and `UTC` or `GMT` (`UTC` is the text `jl4-service` answered with until it wrote RFC 3339), as in `"2026-01-31 10:30:00 UTC"`. It is read as the instant that names, and takes the document's timezone (`Etc/UTC` when the document has none), unless the name of a zone follows in brackets, `"2026-01-31T10:30:00+08:00[Asia/Singapore]"`, when it takes that zone. A date and a time with nothing after them, `"2026-01-31T10:30:00"`, is that clock time in the document's timezone (Meng, 2026-12-04, card Z1b, option B), and one with seconds and the name of a zone after a space, `"2026-01-31 10:30:00 Asia/Singapore"`, or the name of a zone in brackets and no offset, `"2026-01-31T10:30:00[Asia/Singapore]"`, is that local time in that zone, which it takes, unless the name has no `/` in it, other than `UTC` and `GMT` (`"2026-01-31 10:30:00 EST"` is refused, as an abbreviation is) (decided by Claude 2026-12-05, pending Meng's review). A clock time its zone skips or has twice, or has from 2038-01-01Z on in a zone that still changes its clocks, is refused with a message that says which, and so is a clock time in a document whose timezone the program does not list; it is never read as UTC (decided by Claude 2026-12-05, pending Meng's review). A string in another form, or a value that is not a string, stops the evaluation with an error.
- A string with a constructor's name decodes to that constructor of an enumeration. Any other value for an enumeration, a name it does not have, a number, `true` or `null`, stops the evaluation with an error naming the type and the strings it takes: ``Expected a `Party` written as one of the strings "Landlord", "Tenant", the names of its constructors, but got: "Lodger"``. A constructor that carries fields is an object keyed by its name, `{"Card": {"card fee": 2}}`, the form a deployed rule publishes and `JSONENCODE` writes; its bare name, or any other form, stops the evaluation with an error naming the type's constructors.
- A type with one constructor only, named like the type and carrying fields, such as ``DECLARE `Deposit Refund` IS ONE OF `Deposit Refund` HAS amount IS A NUMBER``, is a record: it decodes from its fields alone, `{"amount": 40}`, which is how `JSONENCODE` writes it and the form a deployed rule publishes.
- `{"LEFT": [v]}` decodes to `LEFT v` and `{"RIGHT": [v]}` to `RIGHT v` for an EITHER type, the form a deployed rule publishes. Any other JSON for an EITHER, such as a bare `5` or an object with both keys, stops the evaluation with `Expected an EITHER written {"LEFT": [value]} or {"RIGHT": [value]}`, as a string for a NUMBER does. A value inside the array that does not fit that side's type is refused with the side and the place in its path, as a list element is: `Expected JSON number for field 'e.RIGHT[0]' but got: "x"` for a record's field `e`. `null` or `{}` given for the whole EITHER, as a record's field, is refused as not known, naming the field. `JSONENCODE` writes the same form (the table above), so what it writes at an EITHER decodes back, a `Box OF NUMBER` or a constructor with fields on one side included: `RIGHT (Card 2)` is written `{"RIGHT":[{"Card":{"fee":2}}]}`.
- An EVENT decodes from an object with its party, its action and its time, `{"party": "Ann", "action": "delivery", "at": 3}`. When the party and the action are both `null`, it is a `WAITUNTIL`; when only one of them is, the evaluation stops with an error, unless that one's type is a MAYBE.
- A type that takes a type decodes as the type does, with what it is given in place of its parameters: with `DECLARE Box a HAS value IS AN a`, `{"value": 5}` decodes to a `Box OF NUMBER`, and with `DECLARE Pick a IS ONE OF Skip, Take HAS item IS AN a`, `"Skip"` and `{"Take": {"item": 5}}` decode to a `Pick OF NUMBER`.
- A type declared as another name for a type (`DECLARE Year IS A NUMBER`) decodes as that type, and so does one for a MAYBE: with `DECLARE MaybeYear IS A MAYBE NUMBER`, `null` decodes to `NOTHING` and `2026` to `JUST 2026`.

- A name declared for an EITHER (`DECLARE Outcome IS AN EITHER STRING Point`) decodes as the EITHER does, whether the decode is written for the name or for the EITHER spelled out: `JSONDECODE` of `{"x": 1}` is `RIGHT (Point OF 1)` for both, because the result of `JSONDECODE` is itself an `EITHER STRING`, and the text to decode is the `Point`, not another `EITHER`.

```l4
DECLARE Person HAS
  name IS A STRING
  age IS A NUMBER

GIVETH AN EITHER STRING Person
parsed MEANS JSONDECODE "{\"name\":\"Bob\",\"age\":25}"

DECIDE person IS
  CONSIDER parsed
  WHEN RIGHT p THEN p
  WHEN LEFT problem THEN Person WITH name IS "Unknown", age IS 0
```

A rule that works for any type, written with `GIVEN a IS A TYPE`, cannot decode into `a`.
When the rules run nothing says which type `a` is, so the decoder would have nothing to go by, and L4 refuses such a decode before anything runs.
Decode in a rule whose `GIVETH` names the type, and hand the decoded value on to the rule that works for any type.

## Example: an authenticated request

```l4
DECLARE `payment request` HAS
  amount   IS A NUMBER
  currency IS A STRING

GIVEN `the request` IS A `payment request`
GIVETH A STRING
`send` `the request` MEANS
  CONSIDER ENV "PAYMENTS_API_KEY"
  WHEN JUST key THEN
    POST
      "https://api.example.com/payments"
      (CONCAT "content-type: application/json\nauthorization: Bearer ", key)
      (JSONENCODE `the request`)
  WHEN NOTHING THEN "PAYMENTS_API_KEY is not set"
```

## See also

- [llm](../libraries/llm.md): calls to Anthropic, OpenAI and OpenRouter built on `POST`.
- [Coercions](../types/coercions.md): `TOSTRING`, `TONUMBER` and other conversions.
