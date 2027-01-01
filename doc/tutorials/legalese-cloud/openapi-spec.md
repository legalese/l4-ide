# Call rules over REST

Call a deployment's rules from your own application as a plain REST API, and generate a client from its OpenAPI document. No model is involved: the same inputs always give the same result, which is what back-end workflows, batch jobs and audited systems need.

**Before you start:** a deployment ([Deploy your rules](../deploying-rules/exporting-rules-for-deployment.md)). For API keys, permissions and self-hosted addresses, see [Choose an integration](README.md).

The examples use the `insurance-premium` deployment from [Deploy your rules](../deploying-rules/exporting-rules-for-deployment.md). Replace `{orgSlug}` with your organization and `sk_...` with an API key.

---

## Names in the API

In addresses and arguments, spaces in names become hyphens: the rule `` `qualifies for discount` `` is called as `qualifies-for-discount`, and the field `` `risk score` `` is passed as `"risk-score"`. If two rule names differ only in punctuation, such as `` `section 33D(1)` `` and `` `section 33D-1` ``, each address ends in a short code. Copy it from the document.

## List the rules

```bash
curl https://api.legalese.cloud/{orgSlug}/insurance-premium/functions \
  -H "Authorization: Bearer sk_..."
```

## Run a rule

Send the rule's inputs under `arguments` to `/functions/{name}/evaluation`:

```bash
curl -X POST https://api.legalese.cloud/{orgSlug}/insurance-premium/functions/qualifies-for-discount/evaluation \
  -H "Authorization: Bearer sk_..." \
  -H "Content-Type: application/json" \
  -d '{
    "arguments": {
      "applicant": {
        "age": 35,
        "risk-score": 0.4,
        "existing-customer": true
      }
    }
  }'
```

```json
{
  "contents": { "presumed": [], "result": { "value": true } },
  "report": "default",
  "tag": "SimpleResponse"
}
```

The answer is in `value`, under `result`. With the same applicant, `calculate-premium` gives `{ "value": 1400 }`.

`presumed` lists the inputs the call left out that took a default (`NOTHING` for a `MAYBE`) and that the answer used; here there are none. `report` says which report the answer carries; the default report is the only one so far.

`contents` has one more list, `warnings`, only when `arguments` held a name that matches no input of the rule, such as a misspelt input or one the rule no longer has.
The answer is the one it would be without the name.
Each entry says which name was ignored and, when one is close, the input it may misspell:

```json
{
  "contents": {
    "presumed": ["factor"],
    "result": { "value": 30 },
    "warnings": [
      "Unknown parameter 'factro' (did you mean 'factor'?). A name that matches no input is ignored, and the answer does not use it. Presumption hard refuses such a name"
    ]
  },
  "report": "default",
  "tag": "SimpleResponse"
}
```

A response with nothing to warn of has no `warnings` key at all.
A refusal has none either, because it has no place for one: `presumed` still lists the input that a misspelt name left out.
A case of the batch endpoint has `@warnings` instead.
Only a name at the top of `arguments` is looked at, not a misspelt field inside a record input.

## Read the answer

What `value` holds depends on what the rule gives back:

| The rule gives back                                    | `value` is                                                                                                                  |
| ------------------------------------------------------ | --------------------------------------------------------------------------------------------------------------------------- |
| `TRUE` or `FALSE`                                      | `true` or `false`                                                                                                           |
| a number                                               | that number; one that is not whole comes back as a decimal, to about 16 significant digits: a third is `0.3333333333333333` |
| a string                                               | that string                                                                                                                 |
| a `DATE`                                               | the date as text, year first: `"2026-01-31"`                                                                                |
| a `TIME`                                               | the time as text: `"14:30:00"`                                                                                              |
| a `DATETIME`                                           | the moment as text, in UTC: `"2026-01-31 14:30:00 UTC"`                                                                     |
| `NOTHING`, from a `MAYBE`                              | `null`                                                                                                                      |
| `JUST` a value, from a `MAYBE`                         | the value itself, with nothing around it                                                                                    |
| a list                                                 | a JSON array, even when the list has only one item                                                                          |
| one of a list of choices, such as `` `under review` `` | the name as a string, without backticks: `"under review"`                                                                   |
| a record, such as a `Pair` of `left` and `right side`  | an object with one key, the record's name, holding its fields: `{"Pair": {"left": 5, "right side": 6}}`                     |
| a choice that carries data, such as `Card` with a fee  | an object with one key, the choice's name, holding its fields: `{"Card": {"card fee": 2}}`; send it the same way            |
| `LEFT` or `RIGHT` of a value, from an `EITHER`         | an object with one key, `LEFT` or `RIGHT`, holding the value in an array of one: `{"RIGHT": [5]}`; send it the same way     |

A type with only one choice, named like the type, such as ``DECLARE `Deposit Refund` IS ONE OF `Deposit Refund` HAS amount IS A NUMBER``, is a record: it comes back as a record does, `{"Deposit Refund": {"amount": 40}}`, and you send its fields alone, `{"amount": 40}`.

An input of a basic type is sent like this: a `BOOLEAN` as `true` or `false`, a `NUMBER` as a number, a `STRING` in quotes, a `DATE` as text such as `"2026-01-31"`, a `TIME` as `"14:30:00"`, and a `DATETIME` as `"2026-01-31T14:30:00Z"`; an answer can be sent back as it is.
Without the `Z`, a `DATETIME` is in the time zone that the rules set with `TIMEZONE IS`, or in UTC if they set none.
Any other value, such as `"TRUE"` for a `BOOLEAN` or `5` for a `STRING`, is refused with status 422 and a message that names the input: `Parameter 'b': a BOOLEAN is true or false`.

An input that is one of a list of choices is sent as one of its names.
Any other value, such as a name the type does not have, a number or `true`, is refused with status 422 and a message that names the input and the names it takes: ``Parameter 'payer': a `Party` is one of the strings "Landlord", "Tenant", the names of its constructors``.

An input of type `EITHER` is sent as it is answered: `{"the claim": {"RIGHT": [2000]}}` or `{"the claim": {"LEFT": ["withdrawn"]}}`, the value in an array of one.
Any other form, such as a bare `2000`, `{"RIGHT": 2000}` without the array, or an object with both keys, is refused with status 422 and a message that names the input:

```json
{
  "contents": {
    "contents": "Parameter 'the claim': an EITHER is written {\"LEFT\": [value]} or {\"RIGHT\": [value]}",
    "tag": "InterpreterError"
  },
  "tag": "Error"
}
```

Five things to know:

- Field names inside an answer are spelled as the rule spells them, spaces included; they are not turned into hyphens.
- A rule that gives back a `MAYBE` of a `MAYBE` answers `null` both for `NOTHING` and for `JUST NOTHING`, so the two cannot be told apart.
- Each rule's description includes a `returnSchema` for its answer. It does not show the record's name around a record's fields, or that a `MAYBE` answer can be `null`; go by the table above for those two.
- A list answer comes back whole, each list up to 100,000 items, as far as the service's own limits on an evaluation allow (`--eval-timeout` and `--max-eval-memory-mb` stop a list that long first, with their usual 500, unless they are raised). All the lists of one answer together are limited too, to a hundred times that and at most a million items. A longer list is not returned: the call fails with status 422 and a message that names the limit, so a list never comes back cut short with `null`s in place of the rest. Before the change that fixed this, an answer of around 200 items or more could end with two `null`s and still have status 200.
- A rule can decline to answer, with a reason its author wrote ([REFUSE](../../reference/control-flow/REFUSE.md)). The call then has no `value`: it answers with status 200 and `{"contents": {"contents": "…", "presumed": [], "tag": "EvaluatorRefused"}, "report": "default", "tag": "Refused"}`, the reason under `contents.contents`. Tell it from an answer by `"tag": "Refused"`; a 422 is only an evaluation that stops with an error.

## Ask only the questions that matter

The query-plan endpoint takes the inputs you have so far and returns the inputs that are still needed, ranked by how much they can change the result:

```bash
curl -X POST https://api.legalese.cloud/{orgSlug}/insurance-premium/functions/calculate-premium/query-plan \
  -H "Authorization: Bearer sk_..." \
  -H "Content-Type: application/json" \
  -d '{"arguments": {"applicant": {"existing-customer": true}}}'
```

## Evaluating many cases at once

Sometimes you have a list of cases rather than one: every row of a spreadsheet of applicants, say, or every claim in last month's file.
You can send them all in one request, to the rule's batch operation; the spec lists it beside the rule's ordinary operation, under a path that ends in `/evaluation/batch`.
Give each case an `@id` of your own, such as its row number, so that you can match each answer to its row.
The `@id` must be a whole number, and every case needs one; the service does not check that they are all different. For a rule that takes three yes-or-no facts:

```json
{
  "outcomes": [],
  "cases": [
    { "@id": 1, "walks": true, "eats": true, "drinks": true },
    { "@id": 2, "walks": false, "eats": true, "drinks": true }
  ]
}
```

The request must include `outcomes`; an empty list is fine, because every case comes back with the rule's whole answer.

The request as a whole has to be well formed before any case is looked at. If one case has no `@id`, or an `@id` that is not a whole number (`"APP-0042"`, or `1.5`), or `outcomes` is missing, the service turns the whole request away with an error, and no case is evaluated.

Each case comes back with its own answer, under its `@id`, in the order you sent them:

```json
{ "@id": 1, "@presumed": [], "value": true }
```

What else a case can carry:

- **`@error`**: the case failed, and the message says why, for example a fact the rule needs that the case left out. Once the request has been accepted, a case that fails does not spoil the others: they still get their answers.
- **`@limit`**, beside `@error`: the service stopped the case because it took longer than the service allows (`"time"`) or used more memory than it allows (`"memory"`). Sending it again may give an answer, for a `"time"` case especially when the service is less busy. A `"memory"` stop does not depend on what earlier cases worked out, so the same case sent again under the same limit is stopped again; a `"time"` stop can differ from one try to the next, because the time limit is measured on the clock and depends on how busy the service is. <!-- ruled by Meng 2026-11-26 (CLEANSLATE), smucclaw/l4-ide#1116 -->
- **`@refused`**: the rule itself declined to answer this case, and says why. A case turned away before the rules ran is an `@error`, not `@refused`.
- **`@presumed`**: the usual values the case's answer rests on, as [Facts a case leaves out](../getting-started/l4-cli/batch.md#facts-a-case-leaves-out) describes them. An empty list means the answer rests only on what the case supplied.
- **`@warnings`**: one entry for each name in an answered case that matches no input of the rule, as the `warnings` of an `/evaluation` answer lists them. A case with none has no `@warnings` at all, and a refused or errored case has none.

For every detail of the request and the response, see the [decision service's own documentation](../../../jl4-service/README.md#batch-evaluation).

## Turn the defaults off

Some inputs have a usual value: the input is a `MAYBE`, the rule uses the usual value when a request leaves that input out, and `presumed` says so (see [Defaults without `TYPICALLY`](../../reference/types/defaults-without-typically.md)).
To have a rule use no default at all, send `"presumption": "hard"`.
The input the request leaves out is then missing, as it would be if it had no usual value.
That holds whether or not the rules would have read it.
A request to `/evaluation` is answered with HTTP status 422 and a message that names the input, such as `Parameter 'c': missing required parameter (a MAYBE left out is NOTHING only while presumption is soft)`.
The value `"soft"` is the default: it uses the defaults, as a request without the field does.

`"hard"` also refuses a name in `arguments` that matches no input of the rule, wherever it is.
The message names it, and the nearest input when one is close: `Unknown parameter 'factro' (did you mean 'factor'?). Presumption is hard, so a name that matches no input is refused rather than ignored`.
A batch case that has one is an `@error` in the same words.
Without `"hard"` the name is ignored and the answer lists it under `warnings`, except where the request leaves out an input that has a default: the request is refused then too, in case the name misspells the input left out.
A name sent with the value `null` counts as sent.

In a request to `/evaluation`, `presumption` sits beside `arguments`, not inside it:

```json
{
  "arguments": {
    "applicant": { "age": 35, "risk-score": 0.4, "existing-customer": true }
  },
  "presumption": "hard"
}
```

In a batch request it sits at the top of the request body, beside `outcomes` and `cases`, and applies to every case:

```json
{
  "outcomes": [],
  "cases": [{ "@id": 1, "walks": true, "eats": true, "drinks": true }],
  "presumption": "hard"
}
```

A batch request is still answered with status 200, and a case that leaves such an input out is an `@error` naming it, while the other cases are answered:

```json
{
  "@error": "Parameter 'b': missing required parameter (a MAYBE left out is NOTHING only while presumption is soft)",
  "@id": 1,
  "@presumed": []
}
```

In the `summary` (the part of the batch response that counts the cases), that case is counted in `casesIgnored`, the cases that failed with an `@error`, and not in `casesProcessed`.
Without `"presumption": "hard"` the same case is answered with the default, and its `@presumed` lists `b`.
Each case still carries its own `@presumed`.
A default that the rules take inside their own text is still used, and still listed, under `"hard"`, because no request could have supplied it.
The two values are accepted in any capitalisation, and any other value is an error.
A deployment has no setting that makes `"hard"` the default: each request, batch request or tool call sends the switch itself.
An AI agent sets the same switch through [MCP](ai-agents.md#telling-a-rule-not-to-assume-anything).

## Generate a client from the OpenAPI document

Every deployment publishes an OpenAPI document, with one operation per exported rule: the `GIVEN` inputs as the request body and the rule's result as the response.

```bash
curl https://api.legalese.cloud/{orgSlug}/insurance-premium/openapi.json \
  -H "Authorization: Bearer sk_..."
```

Give the address to any OpenAPI tool, or import it into Postman, Insomnia or Swagger UI:

```bash
openapi-generator-cli generate \
  -i https://api.legalese.cloud/{orgSlug}/insurance-premium/openapi.json \
  -g typescript-fetch -o ./generated
```

The document is regenerated on every redeploy. Run the generator again after a deploy that changes a rule's inputs or result.
