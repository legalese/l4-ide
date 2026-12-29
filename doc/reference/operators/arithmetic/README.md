# Arithmetic

The arithmetic operators work on `NUMBER`. Each has a word form and a symbol form, except `MODULO`, which has only the word.

| Word         | Symbol | Operation                | Example              |
| ------------ | ------ | ------------------------ | -------------------- |
| `PLUS`       | `+`    | addition                 | `5 PLUS 3` is `8`    |
| `MINUS`      | `-`    | subtraction              | `10 - 4` is `6`      |
| `TIMES`      | `*`    | multiplication           | `6 TIMES 7` is `42`  |
| `DIVIDED BY` | `/`    | division                 | `10 / 4` is `2.5`    |
| `MODULO`     |        | remainder after division | `17 MODULO 5` is `2` |

**Example file:** [arithmetic-example.l4](arithmetic-example.l4)

## A sum of inputs with no stated type

A module other than your file can give `PLUS` and `MINUS` further meanings.
Among the libraries these are the prelude, for [sets](../../libraries/sets.md), and `daydate` and `time`, for dates and times.
Where nothing says what either side is, the number meaning is read, unless a further meaning also takes a number in one of the two places:

```l4
IMPORT prelude

`total` MEANS
  GIVEN x, y
  YIELD x + y        -- x and y are numbers
```

The set meanings and the time library's `TIME - TIME` take no number.
`daydate` does.
It has `DATE + NUMBER`, `NUMBER + DATE` and `DATE + DATE`, and `DATE - NUMBER`, `NUMBER - DATE` and `DATE - DATE`.
So a sum or difference of two inputs with no stated type is reported as ambiguous in any file that imports `daydate`, directly or through one of these libraries, which import it: `actus`, `actus-daycount`, `actus-schedule`, `calendar`, `datetime`, `excel-date`, `holdings`, `lasting`, `legal-persons`, `periods` and `stretches`.
Declare the inputs with `GIVEN` there.

A `+` or `-` that another module of your own defines is treated the same way.
A definition in the file you are checking is not: it stays in the running, and the sum is ambiguous.

A further meaning is read where one side is known to be of its type: with `s` declared `SET OF NUMBER`, `s + y` is a union, and `y` is a set.

A rule with no stated types has one type for each input in the whole file.
Reading the operator as the one on numbers therefore settles those inputs, even for a call further down:

```
IMPORT time

`gap` MEANS
  GIVEN x, y
  YIELD x - y

#EVAL `gap` 7 3
#EVAL `gap` (`Time` 10) (`Time` 9)     -- refused
```

The last line is a type error, on each input.
The message for the first one, in a file called `gap.l4`, is:

```
The first input of function

  gap (defined at gap.l4:3:1-6)

is expected to be of type

  NUMBER

but is here of type

  TIME

`gap` states no type for this input, so the `-` in it was read as the one on numbers.
```

Declare the inputs (`GIVEN x IS A TIME`, `y IS A TIME`) if the rule is about times.
Today a call written above the rule can settle its inputs, so the same file may load in one order and not in the other.
That is a fault ([#1653](https://github.com/legalese/l4-ide/issues/1653)), not a way to write the rule: declare the inputs.

The same reading can settle which of your own definitions of another name applies.
With `describe` defined both on a `NUMBER` and on a `SET OF NUMBER`, `describe (x + y)` is the one on numbers, and a call on two sets is a type error.

`EQUALS` takes any type, so here the file has to say what at least one side is: declare the inputs.
If nothing does, or what it says is a set, the `EQUALS` is reported as ambiguous.
Some tools reprint a module without its `#EVAL` lines, so do not leave the type to a `#EVAL` alone.

The comparisons (`LESS THAN` and the others) have a meaning each for numbers, text and truth values, so on two inputs with no stated type they are reported as ambiguous.

## Exact numbers

Arithmetic is exact: `(1 / 3) * 3 = 1` and `0.1 + 0.2 = 0.3` are both TRUE.
A result that has no finite decimal form, such as `1 / 3`, is shown rounded (`0.3333333333333333`), but the value itself is exact.

`MODULO` works on whole numbers only: `7 MODULO 2.5` stops evaluation with an error.
A negative number in an expression needs parentheses: `(-3) * 4`.

## Precedence

`TIMES`, `DIVIDED BY` and `MODULO` bind more tightly than `PLUS` and `MINUS`, and operators of the same level are applied from left to right:

```l4
#EVAL 2 + 3 * 4        -- 14
#EVAL (2 + 3) * 4      -- 20
#EVAL 10 - 4 - 3       -- 3
```

The full table, with comparisons and logical operators, is in [Operators: Precedence](../README.md#precedence).

## A sum over several lines

Where two neighbouring operators and their operands do not all start on one line, L4 groups them by column and not by the table of precedence: the operator further right binds tighter, and operators in one column keep the usual precedence.
That is deliberate, and for `AND` and `OR` it is what lets a list of conditions read like a clause ([Several lines](../logical.md#several-lines)).
For arithmetic it can change the amount, and nothing in the result tells you.
Here is one sum written five ways:

```l4
`on one line` MEANS 200 TIMES 1 PLUS 7                 -- 207

`operator at the end of a line` MEANS
    200 TIMES 1 PLUS
    7                                                  -- 1600, which is 200 TIMES (1 PLUS 7)

`second line indented further` MEANS
    200 TIMES 1
          PLUS 7                                       -- 1600

`operators in one column` MEANS
    200
    TIMES 1
    PLUS 7                                             -- 207

`with brackets` MEANS
    (200 TIMES 1) PLUS
    7                                                  -- 207
```

In the second and third rules `PLUS` stands further right than `TIMES`, so `PLUS` takes its operands first, and the sum is `200 TIMES (1 PLUS 7)`.
Two deductions, `100 MINUS 10 MINUS` with `5` on the next line, are `100 MINUS (10 MINUS 5)`, which is `95`; on one line they are `85`.

To write a sum over several lines so that it means what it says:

- put each operator at the start of its line, all in one column, and the usual precedence applies; or
- put brackets round each group you mean, wherever the lines break.

`l4 check`, `l4 run` and the editor warn where this happened: `lint/arithmetic-layout-changed` says that the layout groups the arithmetic otherwise than precedence would, as if the operators were on one line, and names both groupings.
It warns only where the value can differ, so `100 PLUS 10 MINUS` with `5` on the next line, which is `105` either way, draws none.
The file is still checked and run, and the exit status does not change.
Brackets silence it, and so do operators at line starts, all in one column.
`AND` and `OR` grouped by their columns draw none, since that is what the layout is for.
A function you declare as an infix operator with `@infixl`, `@infixr` or `@infix` is not checked: the warning does not fire for it, whatever its layout.

The check has these limits:

- It reads each operand as one unit.
  An operand that takes what follows it when everything is on one line, such as the last input of a call written with `OF`, the `ELSE` branch of an `IF` or the last arm of a `BRANCH`, is not looked into: an operator on the next line, further left, belongs to the sum, as it reads, and the warning does not say that on one line it would have belonged to the `ELSE` branch or the call.
- It judges two groupings to be the same value by exact arithmetic on numbers.
  Where `PLUS` and `MINUS` are your own overloads, or are the union and difference of sets, or a date with a fraction of a day, a regrouping that is the same number can be a different value, and draws no warning.
- A run with a `MODULO` in it draws the warning for any regrouping, even one that keeps the value.

See [Arithmetic over several lines that the layout groups otherwise](../../errors/README.md#arithmetic-over-several-lines-that-the-layout-groups-otherwise).

**Example file:** [several-lines-example.l4](several-lines-example.l4), where three of the rules draw the warning

## More functions

Rounding (`ROUND`, `FLOOR`, `CEILING`, `TRUNC`) and functions such as `SQRT` are [built-in functions](../../builtins/README.md). The [math](../../libraries/math.md) library adds more.

## Related pages

- [Comparisons](../comparisons/README.md)
- [Types](../../types/README.md): `NUMBER`
