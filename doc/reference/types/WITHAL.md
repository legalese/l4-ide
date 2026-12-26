# `WITHAL` — a record with all of its usual values

**`WITHAL` has been removed from L4.**
`Paint WITHAL` built a record from the usual value that `TYPICALLY` gave each of its fields, and `TYPICALLY` has been removed too (see [`TYPICALLY`](TYPICALLY.md)).
A file that still uses `WITHAL` does not check: the checker reports an error for each use, with the code `check/withal-removed`.
The word is still read, so that an old file gets an explanation and not a parse error.

The first line of the error is:

```
WITHAL has been removed from L4. Write out every field of the record instead.
```

Its second line names the record that was built, and its third says what to write: every field of the record, as in `Paint WITH colour IS Red, coats IS 2, rush IS FALSE`, where `Paint WITHAL` stood.
Its last line is the address of the page [Defaults without `TYPICALLY`](defaults-without-typically.md).

A record that is wanted many times with a few fields changed is written out once, under a name, and copied with [`BUT WITH`](record-update.md).
Recipe 2 of [Defaults without `TYPICALLY`](defaults-without-typically.md#2-a-record-whose-fields-have-usual-values) shows it on a file you can run.
