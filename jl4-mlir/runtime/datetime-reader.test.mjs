// Tests of the JS reader of a DATETIME from text (runtime/jl4-runtime.mjs:
// readDatetime, and the imports and marshalling that use it), against the
// interpreter's answers.
//
// The interpreter's answers are test/fixtures/datetime-reader.expected.json,
// written by scripts/gen-datetime-expected.mjs from a built `l4`; this file
// needs no toolchain and runs in CI with the other runtime tests:
//
//   node runtime/datetime-reader.test.mjs
//
// Card Z1b, option B (accepted by Meng 2026-12-04). Where the card leaves a
// choice, decided by Claude 2026-12-05, pending Meng's review.

import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { execFileSync } from "node:child_process";
import {
  createRuntime,
  readDatetime,
  datetimeInTz,
  datetimeLocal,
  KNOWN_ZONE_LIST,
  DatetimeRefusal,
  DatetimeInputError,
  evaluationErrorResponse,
} from "./jl4-runtime.mjs";

const here = path.dirname(fileURLToPath(import.meta.url));
const expectedFile = path.join(
  here,
  "..",
  "test",
  "fixtures",
  "datetime-reader.expected.json",
);
const expected = JSON.parse(fs.readFileSync(expectedFile, "utf8"));

let pass = 0;
let fail = 0;
const eq = (name, got, want) => {
  const ok = got === want;
  if (!ok)
    console.log(
      `FAIL ${name}: got ${JSON.stringify(got)} want ${JSON.stringify(want)}`,
    );
  ok ? pass++ : fail++;
};

// An instant as RFC 3339 in UTC, as the interpreter answers it.
function iso(utcSec) {
  let whole = Math.floor(utcSec);
  let micros = Math.round((utcSec - whole) * 1e6);
  if (micros === 1e6) {
    whole += 1;
    micros = 0;
  }
  const d = new Date(whole * 1000);
  const fraction =
    micros > 0 ? "." + String(micros).padStart(6, "0").replace(/0+$/, "") : "";
  return (
    (d.getUTCFullYear() < 0 ? "-" : "") +
    String(Math.abs(d.getUTCFullYear())).padStart(4, "0") +
    "-" +
    String(d.getUTCMonth() + 1).padStart(2, "0") +
    "-" +
    String(d.getUTCDate()).padStart(2, "0") +
    "T" +
    String(d.getUTCHours()).padStart(2, "0") +
    ":" +
    String(d.getUTCMinutes()).padStart(2, "0") +
    ":" +
    String(d.getUTCSeconds()).padStart(2, "0") +
    fraction +
    "Z"
  );
}
// What TODATETIME gives: "<instant> <zone>", or "refused".
function reading(text, documentZone) {
  try {
    const r = readDatetime(text, documentZone || null);
    return iso(r.utcSec) + " " + r.zone;
  } catch (e) {
    if (e instanceof DatetimeRefusal) return "refused";
    throw e;
  }
}
// The message of a refusal, as the interpreter gives it.
function refusal(text, documentZone) {
  try {
    readDatetime(text, documentZone || null);
    return null;
  } catch (e) {
    if (e instanceof DatetimeRefusal) return e.message;
    throw e;
  }
}

// ---- every text the interpreter reads or refuses, in every document zone ----
let rows = 0;
for (const [zone, doc] of Object.entries(expected.documents)) {
  for (const [text, want] of Object.entries(doc.read)) {
    eq(
      `${zone || "no TIMEZONE"}: ${JSON.stringify(text)}`,
      reading(text, zone),
      want,
    );
    rows++;
  }
  // read by the interpreter, refused here by design (a year that is not four
  // digits, a second 60 with Z, an offset or UTC, more than six digits of fraction)
  for (const [text, want] of Object.entries(doc.readByTheInterpreterOnly)) {
    eq(
      `${zone || "no TIMEZONE"}: ${JSON.stringify(text)} is refused here`,
      reading(text, zone),
      "refused",
    );
    rows++;
  }
}
eq("the expected answers hold rows", rows > 500, true);

// ---- the table, by name ------------------------------------------------------
const SG = "Asia/Singapore";
eq(
  "Z in Singapore",
  reading("2026-01-31T10:30:00Z", SG),
  "2026-01-31T10:30:00Z Asia/Singapore",
);
eq(
  "an offset in Singapore",
  reading("2026-01-31T10:30:00+08:00", SG),
  "2026-01-31T02:30:00Z Asia/Singapore",
);
eq(
  "a space and UTC in Singapore",
  reading("2026-01-31 10:30:00 UTC", SG),
  "2026-01-31T10:30:00Z Asia/Singapore",
);
eq(
  "a space and GMT reads as a space and UTC does",
  reading("2026-01-31 10:30:00 GMT", SG),
  "2026-01-31T10:30:00Z Asia/Singapore",
);
eq(
  "no zone in Singapore",
  reading("2026-01-31T10:30:00", SG),
  "2026-01-31T02:30:00Z Asia/Singapore",
);
eq(
  "no zone, no document zone",
  reading("2026-01-31T10:30:00"),
  "2026-01-31T10:30:00Z Etc/UTC",
);
eq(
  "Z, no document zone",
  reading("2026-01-31T10:30:00Z"),
  "2026-01-31T10:30:00Z Etc/UTC",
);
eq(
  "a time, a space and a name",
  reading("2026-01-31 10:30:00 Asia/Tokyo", SG),
  "2026-01-31T01:30:00Z Asia/Tokyo",
);
eq(
  "a name in brackets, no offset",
  reading("2026-07-01T23:00:00[Asia/Singapore]", "America/Chicago"),
  "2026-07-01T15:00:00Z Asia/Singapore",
);
eq(
  "an offset and a name",
  reading("2026-07-01T23:00:00+08:00[Asia/Singapore]", "America/Chicago"),
  "2026-07-01T15:00:00Z Asia/Singapore",
);
eq(
  "Z and a name",
  reading("2026-07-01T15:00:00Z[Asia/Tokyo]", SG),
  "2026-07-01T15:00:00Z Asia/Tokyo",
);
eq(
  "a fraction of a second",
  reading("2026-01-31T10:30:00.5Z", SG),
  "2026-01-31T10:30:00.5Z Asia/Singapore",
);

// ---- the clock changes: the two-candidate method ----------------------------
const CHI = "America/Chicago";
eq(
  "Chicago, the minute before the gap",
  reading("2026-03-08T01:59:59", CHI),
  "2026-03-08T07:59:59Z America/Chicago",
);
eq(
  "Chicago, the first minute after the gap",
  reading("2026-03-08T03:00:00", CHI),
  "2026-03-08T08:00:00Z America/Chicago",
);
eq("Chicago, the gap", reading("2026-03-08T02:30:00", CHI), "refused");
eq("Chicago, the overlap", reading("2026-11-01T01:30:00", CHI), "refused");
eq(
  "Chicago, just before the overlap",
  reading("2026-11-01T00:59:59", CHI),
  "2026-11-01T05:59:59Z America/Chicago",
);
eq(
  "Chicago, just after the overlap",
  reading("2026-11-01T02:00:00", CHI),
  "2026-11-01T08:00:00Z America/Chicago",
);
eq(
  "an offset picks the first of the repeated hour",
  reading("2026-11-01T01:30:00-05:00[America/Chicago]", SG),
  "2026-11-01T06:30:00Z America/Chicago",
);
eq(
  "an offset picks the second of the repeated hour",
  reading("2026-11-01T01:30:00-06:00[America/Chicago]", SG),
  "2026-11-01T07:30:00Z America/Chicago",
);
eq(
  "Sydney, the gap",
  reading("2026-10-04T02:30:00", "Australia/Sydney"),
  "refused",
);
eq(
  "Sydney, the overlap",
  reading("2026-04-05T02:30:00", "Australia/Sydney"),
  "refused",
);
eq(
  "Sydney, after the gap",
  reading("2026-10-04T03:00:00", "Australia/Sydney"),
  "2026-10-03T16:00:00Z Australia/Sydney",
);

// ---- the refusals, in the interpreter's words --------------------------------
const MSG = (text, why) =>
  "Could not parse datetime string '" + text + "': " + why;
eq(
  "the gap in the document's zone",
  refusal("2026-03-08T02:30:00", CHI),
  MSG(
    "2026-03-08T02:30:00",
    "that local time does not exist in America/Chicago, the time zone of the document: the clocks go forward over it. Write a local time the zone has, or write the time with an offset or Z.",
  ),
);
eq(
  "the overlap in the document's zone",
  refusal("2026-11-01T01:30:00", CHI),
  MSG(
    "2026-11-01T01:30:00",
    "that local time occurs twice in America/Chicago, the time zone of the document, at -05:00 and -06:00, because the clocks go back over it, so a time with no zone does not fix an instant. Write the time with the offset meant, -05:00 or -06:00, or with Z.",
  ),
);
eq(
  "after 2037 in the document's zone",
  refusal("2040-07-01T23:00:00", CHI),
  MSG(
    "2040-07-01T23:00:00",
    "the time zone data this program carries cannot be relied on after 2037 for America/Chicago, the time zone of the document, so a time with no zone then is not read in it. Write the time with its offset, or with Z. The program cannot work out local time in this zone after 2037 however the zone is given.",
  ),
);
eq(
  "a time zone abbreviation",
  refusal("2026-01-31 10:30:00 CST", SG),
  MSG(
    "2026-01-31 10:30:00 CST",
    "the time zone abbreviation 'CST' is not read, because an abbreviation does not fix one offset. Write Z or an offset such as +08:00 after the time.",
  ),
);
eq(
  "a name with no Area/City form",
  refusal("2026-01-31 10:30:00 EST", SG),
  MSG(
    "2026-01-31 10:30:00 EST",
    "the time zone name 'EST' is not read, because a name with no Area/City form is refused as an abbreviation is (EST is -05:00 all year, and CET follows summer time, which a writer of either rarely means). Write Z or an offset such as +08:00 after the time, or an offset and an Area/City name in brackets, as in 2026-07-01T23:00:00-05:00[America/Chicago].",
  ),
);
eq(
  "an offset that is not the zone's",
  refusal("2026-01-31T10:30:00+09:00[Asia/Singapore]", SG),
  MSG(
    "2026-01-31T10:30:00+09:00[Asia/Singapore]",
    "the offset +09:00 is not the offset of Asia/Singapore at that time, which is +08:00. Write the offset the zone has at that time, or leave the zone name out.",
  ),
);
eq(
  "a name the database does not list",
  refusal("2026-07-01T23:00:00[Nowhere/Land]", SG),
  MSG(
    "2026-07-01T23:00:00[Nowhere/Land]",
    "'Nowhere/Land' is not an IANA time zone name. Write a name such as Asia/Singapore or America/Chicago in the brackets, spelt as the time zone database spells it.",
  ),
);
eq(
  "a document zone the program does not list",
  refusal("2026-01-31T10:30:00", "Nowhere/Land"),
  MSG(
    "2026-01-31T10:30:00",
    "it has no zone and no offset, so it is read in the time zone of the document, 'Nowhere/Land', which is not an IANA time zone name this program knows. Write Z or an offset after the time, or give the document a zone the time zone database lists, such as TIMEZONE IS \"Asia/Singapore\".",
  ),
);
eq(
  "a text that is no row of the table",
  refusal("garbage", SG),
  "Could not parse datetime string 'garbage'. Expected ISO-8601 format: YYYY-MM-DDTHH:MM:SS followed by Z or an offset such as +08:00",
);
eq(
  "the second 60 as a local time",
  refusal("2026-01-31T23:59:60", SG),
  MSG(
    "2026-01-31T23:59:60",
    "the second 60 is not read as a local time, which has no leap second. Write a second from 00 to 59.",
  ),
);

// ---- DATETIME_IN_TZ -----------------------------------------------------------
eq(
  "DATETIME_IN_TZ keeps the zone it is given",
  datetimeInTz(1769855400, "America/Chicago"),
  "America/Chicago",
);
for (const [name, tz, secs] of [
  ["a name the list does not have", "Nowhere/Land", 1769855400],
  ["a name in the wrong case", "america/new_york", 1769855400],
  [
    "after 2037 in a zone that still changes its clocks",
    "America/Chicago",
    2217912000,
  ],
]) {
  let msg = null;
  try {
    datetimeInTz(secs, tz);
  } catch (e) {
    msg = e.message;
  }
  eq(`DATETIME_IN_TZ refuses ${name}`, msg !== null, true);
}
eq(
  "DATETIME_IN_TZ after 2037 in a zone that does not change its clocks",
  datetimeInTz(2217912000, "Asia/Singapore"),
  "Asia/Singapore",
);

// ---- the runtime: the document's zone, an input DATETIME, TODATETIME ----------
const rt = createRuntime();
const memory = new WebAssembly.Memory({ initial: 4 });
rt.attachMemory(memory);
const { env } = rt.makeImports();
const box = (s) => rt.u64ToF64(rt.writeString(s));
const unbox = (f) => rt.readCString(Number(rt.f64ToU64(f)));
// A MAYBE DATETIME as the module gives it: null for NOTHING, else the DATETIME answer.
const maybeDatetime = (raw) => {
  const view = new DataView(memory.buffer);
  const p = Number(rt.f64ToU64(raw));
  if (view.getFloat64(p, true) === 0) return null;
  return rt.unmarshalScalar(
    rt.u64ToF64(view.getBigUint64(p + 8, true)),
    "DATETIME",
  );
};
// a module whose `echo` returns its argument, with a TIMEZONE export if it has one
const instance = (zone) => ({
  exports: {
    ...(zone === undefined ? {} : { TIMEZONE: () => box(zone) }),
    echo: (d) => d,
    zone: (d) => env.__l4_datetime_tz(d),
    timeOf: (d) => env.__l4_datetime_time(d),
    dateOf: (d) => env.__l4_datetime_date(d),
    dateInUtc: (d) =>
      env.__l4_datetime_date(env.__l4_datetime_in_tz(d, box("Etc/UTC"))),
  },
});
const meta = (symbol, returnType) => ({
  wasmSymbol: symbol,
  name: symbol,
  paramOrder: ["d"],
  parameters: {
    properties: { d: { type: "string", format: "date-time" } },
    required: ["d"],
  },
  returnType,
  returnSchema: { kind: "scalar", type: returnType.toLowerCase() },
});
const invoke = (zone, symbol, returnType, d) => {
  try {
    return rt.invokeFunction(instance(zone), meta(symbol, returnType), { d });
  } catch (e) {
    return e;
  }
};
eq(
  "an input DATETIME in Singapore, Z",
  invoke(SG, "echo", "DATETIME", "2026-01-31T10:30:00Z"),
  "2026-01-31T10:30:00Z",
);
eq(
  "an input DATETIME in Singapore, no zone",
  invoke(SG, "echo", "DATETIME", "2026-01-31T10:30:00"),
  "2026-01-31T02:30:00Z",
);
eq(
  "an input DATETIME in Singapore, its zone",
  invoke(SG, "zone", "STRING", "2026-01-31T10:30:00Z"),
  "Asia/Singapore",
);
eq(
  "an input DATETIME, no TIMEZONE, its zone",
  invoke(undefined, "zone", "STRING", "2026-01-31T10:30:00Z"),
  "Etc/UTC",
);
eq(
  "an input DATETIME names its own zone",
  invoke(SG, "zone", "STRING", "2026-01-31 10:30:00 Asia/Tokyo"),
  "Asia/Tokyo",
);
// a TIMEZONE export changes between invocations: the zone is read each time
eq(
  "the document's zone is read at each invocation, Chicago",
  invoke(CHI, "echo", "DATETIME", "2026-07-01T23:00:00"),
  "2026-07-02T04:00:00Z",
);
eq(
  "the document's zone is read at each invocation, Singapore again",
  invoke(SG, "echo", "DATETIME", "2026-07-01T23:00:00"),
  "2026-07-01T15:00:00Z",
);
{
  const refused = invoke(CHI, "echo", "DATETIME", "2026-03-08T02:30:00");
  eq(
    "an input DATETIME the zone skips is refused",
    refused instanceof DatetimeInputError,
    true,
  );
  eq("the refusal names the input", refused.parameter, "d");
  eq(
    "the refusal is the service's words",
    refused.message,
    "Parameter 'd': could not read \"2026-03-08T02:30:00\" as a DATETIME: that local time does not exist in America/Chicago, the time zone of the document: the clocks go forward over it. Write a local time the zone has, or write the time with an offset or Z.",
  );
  const r = evaluationErrorResponse(refused);
  eq("the refusal is answered 422", r.status, 422);
  eq("the refusal does not respawn the worker", r.fatal, false);
  eq("the refusal has the service's body", JSON.parse(r.body).tag, "Error");
  eq(
    "garbage is refused with an example",
    invoke(SG, "echo", "DATETIME", "garbage").message,
    'Parameter \'d\': could not read "garbage" as a DATETIME, a string such as "2026-01-31T14:30:00Z"',
  );
  eq(
    "a number is not a DATETIME",
    invoke(SG, "echo", "DATETIME", 5).message,
    "Parameter 'd': a DATETIME is a string such as \"2026-01-31T14:30:00Z\"",
  );
}
// TODATETIME, called as the compiled module calls it, in the zone the last invocation read
invoke(SG, "echo", "DATETIME", "2026-01-31T10:30:00Z");
{
  const just = env.__l4_to_datetime(box("2026-01-31T10:30:00"));
  eq(
    "TODATETIME gives JUST for a text it reads",
    maybeDatetime(just),
    "2026-01-31T02:30:00Z",
  );
  invoke(CHI, "echo", "DATETIME", "2026-07-01T23:00:00");
  eq(
    "TODATETIME gives NOTHING for a gap",
    maybeDatetime(env.__l4_to_datetime(box("2026-03-08T02:30:00"))),
    null,
  );
  eq(
    "TODATETIME gives NOTHING for a name after a space without seconds",
    maybeDatetime(env.__l4_to_datetime(box("2026-01-31 10:30 Asia/Tokyo"))),
    null,
  );
  eq(
    "TODATETIME reads a name after a space with seconds",
    maybeDatetime(env.__l4_to_datetime(box("2026-01-31 10:30:00 Asia/Tokyo"))),
    "2026-01-31T01:30:00Z",
  );
}
{
  // DATETIME_IN_TZ as the compiled module calls it
  const num = (decimalText) => env.__l4_rat_parse(box(decimalText));
  const dt = env.__l4_datetime_from_dtz(
    env.__l4_date_from_dmy(num("31"), num("1"), num("2026")),
    env.__l4_time_from_hms(num("18"), num("30"), num("0")),
    box("Asia/Singapore"),
  );
  const moved = env.__l4_datetime_in_tz(dt, box("America/Chicago"));
  eq(
    "DATETIME_IN_TZ keeps the instant",
    rt.unmarshalScalar(moved, "DATETIME"),
    "2026-01-31T10:30:00Z",
  );
  eq(
    "DATETIME_IN_TZ gives the new zone",
    unbox(env.__l4_datetime_tz(moved)),
    "America/Chicago",
  );
}

// DATETIME_FROM_TEXT, as the compiled module calls it: what TODATETIME reads, and
// the reader's words as an evaluation error where TODATETIME gives NOTHING
{
  invoke(CHI, "echo", "DATETIME", "2026-07-01T23:00:00");
  eq(
    "DATETIME_FROM_TEXT reads in the document's zone",
    rt.unmarshalScalar(
      env.__l4_datetime_from_text(box("2026-07-01T23:00:00")),
      "DATETIME",
    ),
    "2026-07-02T04:00:00Z",
  );
  for (const text of ["garbage", "2026-03-08T02:30:00"]) {
    let msg = null;
    try {
      env.__l4_datetime_from_text(box(text));
    } catch (e) {
      msg = e.message;
    }
    eq(
      `DATETIME_FROM_TEXT stops with the reader's words for ${text}`,
      msg,
      refusal(text, CHI),
    );
  }
}

// ---- the clocks of every zone: this host's Intl against the interpreter's data ----
// expected.zoneClocks holds, for every zone name with a "/" in it, the
// interpreter's instant for local noon on 1 January and 1 July of 2026, 2027
// and 2028. The compiled backend takes its offsets from the host's Intl and the
// interpreter from the tz package's data (the tzdata package 0.2.20260911.0,
// which ships IANA 2026c, as read on 2026-12-06), so the two differ wherever the host's release
// differs from that one, and which zones those are depends on the host:
//   - Node 26.4.0 with tz 2026a: eight zones, the ones in KNOWN_TO_DIFFER;
//   - Node 24.22.3 with tz 2026e (GitHub's runner, 2026-12-06): those eight
//     agree, and America/Winnipeg, America/Rainy_River and Canada/Central give
//     17:00Z for local noon on 1 January 2027 and 2028, where the
//     interpreter's data give 18:00Z.
// So no fixed list of zones can decide pass or fail, and none does. The rule
// (decided by Claude 2026-12-06, pending Meng's review):
//   - a row that matches passes;
//   - a row that differs by exactly 3600 s, in any zone, is noted and not
//     failed; the note names the zones, says which are on KNOWN_TO_DIFFER and
//     which are not, and prints the host's Node and tz versions;
//   - any other difference fails: a difference that is not exactly an hour (a
//     30-minute rule, a zone that moves by two hours), garbage, a refusal;
//   - the test also fails when more than MAX_ZONES_AN_HOUR_OFF of the zones
//     have a row that differs by an hour: a release has moved 8 zones and 3,
//     and a reader that goes wrong (one that ignores summer time moves the
//     summer rows of every zone that keeps it, July in the north and January
//     in the south) moves far more.
// KNOWN_TO_DIFFER is the record of the zones measured on Node 26.4.0 with tz
// 2026a; it only labels the note, and a listed zone that agrees on this host
// is noted too. What still fails is a host-data change that is not exactly an
// hour, and a release that moves more than MAX_ZONES_AN_HOUR_OFF zones at once.
{
  const KNOWN_TO_DIFFER = new Set([
    "Africa/Casablanca",
    "Africa/El_Aaiun",
    "America/Edmonton",
    "America/Inuvik",
    "America/Vancouver",
    "America/Yellowknife",
    "Canada/Mountain",
    "Canada/Pacific",
  ]);
  const MAX_ZONES_AN_HOUR_OFF = 40;
  const days = expected.zoneClockDays;
  const zones = Object.keys(expected.zoneClocks);
  eq(
    "the zone clocks cover every zone name with a slash",
    zones.length,
    KNOWN_ZONE_LIST.filter((z) => z.includes("/")).length,
  );
  const anHourOff = new Map();
  const failing = new Set();
  let rows = 0;
  for (const zone of zones)
    days.forEach((day, i) => {
      const text = `${day}T12:00:00[${zone}]`;
      const got = reading(text, null).split(" ")[0];
      const want = expected.zoneClocks[zone][i];
      rows++;
      if (got === want) {
        pass++;
        return;
      }
      if (Math.abs(Date.parse(got) - Date.parse(want)) === 3600 * 1000) {
        anHourOff.set(zone, (anHourOff.get(zone) || 0) + 1);
      } else {
        failing.add(zone);
        eq(`the zone clock ${text}`, got, want);
      }
    });
  eq("the zone clocks hold rows", rows > 3000, true);
  const host = `Node ${process.versions.node}, tz ${process.versions.tz}`;
  const names = [...anHourOff.keys()];
  eq(
    `at most ${MAX_ZONES_AN_HOUR_OFF} of the ${zones.length} zones differ by an hour from the interpreter's data (this host, ${host}: ${names.length}: ${names.join(", ")})`,
    names.length <= MAX_ZONES_AN_HOUR_OFF,
    true,
  );
  for (const zone of KNOWN_TO_DIFFER)
    if (!anHourOff.has(zone) && !failing.has(zone))
      console.log(
        `NOTE ${zone} is on the list of zones measured to differ on Node 26.4.0 (tz 2026a), and agrees on this host (${host})`,
      );
  if (names.length) {
    const listed = names.filter((z) => KNOWN_TO_DIFFER.has(z));
    const others = names.filter((z) => !KNOWN_TO_DIFFER.has(z));
    console.log(
      `NOTE this host's Intl (${host}) differs from the interpreter's time zone data by an hour in ${[...anHourOff.values()].reduce((a, b) => a + b, 0)} of ${rows} rows, in ${names.length} zones; on the list measured on Node 26.4.0 (tz 2026a): ${listed.join(", ") || "none"}; not on it: ${others.join(", ") || "none"}`,
    );
  }
}

// ---- a second 60 in brackets, the year 0000 ----------------------------------
for (const text of [
  "2026-01-31T10:30:60[Asia/Singapore]",
  "2026-01-31T10:30:60.5[Asia/Singapore]",
  "2026-12-31T23:59:60[America/Chicago]",
])
  eq(
    `the second 60 in brackets, ${text}`,
    refusal(text, SG),
    MSG(
      text,
      "the second 60 is not read as a local time, which has no leap second. Write a second from 00 to 59.",
    ),
  );
eq(
  "the year 0000, Z",
  reading("0000-01-01T00:00:00Z", SG),
  "0000-01-01T00:00:00Z Asia/Singapore",
);
// the year 0000 as a local time: before 0001-01-01 the host's Intl gives the
// year of the era, and the reader turns it back (the interpreter's instants,
// at the local mean time its data give for the year 0 in each zone)
eq(
  "the year 0000, no zone",
  reading("0000-06-15T12:00:00", SG),
  "0000-06-15T05:04:35Z Asia/Singapore",
);
eq(
  "the year 0000, a name in brackets",
  reading("0000-06-15T12:00:00[Asia/Singapore]", SG),
  "0000-06-15T05:04:35Z Asia/Singapore",
);
eq(
  "the year 0000, a name after a space",
  reading("0000-01-01 00:00:00 Asia/Singapore", SG),
  "-0001-12-31T17:04:35Z Asia/Singapore",
);
eq(
  "the year 0000, in Chicago",
  reading("0000-06-15T12:00:00[America/Chicago]", SG),
  "0000-06-15T17:50:36Z America/Chicago",
);

// ---- the clock of a DATETIME in its own zone: DATETIME_DATE and DATETIME_TIME ----
{
  const t = Date.UTC(2026, 0, 31, 10, 30, 0) / 1000;
  const clock = (zone) => datetimeLocal(t, zone);
  eq("the clock in Singapore, time", clock(SG).secs, 18 * 3600 + 30 * 60);
  eq("the clock in Singapore, day", clock(SG).days, Math.floor(t / 86400));
  eq("the clock in Chicago, time", clock(CHI).secs, 4 * 3600 + 30 * 60);
  eq("the clock in UTC, time", clock("UTC").secs, 10 * 3600 + 30 * 60);
  eq(
    "the clock of a DATETIME with no zone is UTC's",
    clock("").secs,
    10 * 3600 + 30 * 60,
  );
  eq(
    "the clock in a zone Intl cannot work with is UTC's",
    clock("Factory").secs,
    10 * 3600 + 30 * 60,
  );
  eq(
    "the clock in a zone that is not one is UTC's",
    clock("Nowhere/Land").secs,
    10 * 3600 + 30 * 60,
  );
  // before 0001-01-01 local time the host's Intl gives the year of the era (1 BC
  // is "1"), so the first hours of year 1 west of Greenwich and all of year 0
  // were a year off; the days are the interpreter's (DATETIME_DATE of these two
  // instants), the hours are the whole hours of the local mean time
  const day = (iso) => Date.parse(iso) / 86400000;
  const yearZero = Date.parse("0000-06-15T12:00:00Z") / 1000;
  eq(
    "the local day in Singapore at 0000-06-15T12:00:00Z",
    datetimeLocal(yearZero, SG).days,
    day("0000-06-15T00:00:00Z"),
  );
  eq(
    "the local hour in Singapore at 0000-06-15T12:00:00Z",
    Math.floor(datetimeLocal(yearZero, SG).secs / 3600),
    18,
  );
  const startOfYearOne = Date.parse("0001-01-01T03:00:00Z") / 1000;
  eq(
    "the local day in Chicago at 0001-01-01T03:00:00Z is still in the year 0",
    datetimeLocal(startOfYearOne, CHI).days,
    day("0000-12-31T00:00:00Z"),
  );
  eq(
    "the local hour in Chicago at 0001-01-01T03:00:00Z",
    Math.floor(datetimeLocal(startOfYearOne, CHI).secs / 3600),
    21,
  );
  // across midnight, the local day moves
  const late = Date.UTC(2026, 0, 31, 23, 30, 0) / 1000;
  eq(
    "the local day moves in Singapore",
    datetimeLocal(late, SG).days,
    Math.floor(late / 86400) + 1,
  );
  // after 2037, in a zone that still changes its clocks, the interpreter's data
  // stops (smucclaw/l4-ide#1134: it answers hour 17 for this instant in Chicago)
  // and the host's does not: this answers the host's, hour 18, and the README
  // lists the difference (decided by Claude 2026-12-06, pending Meng's review)
  const summer2040 = Date.UTC(2040, 6, 1, 23, 0, 0) / 1000;
  eq(
    "after 2037 in Chicago the host's clock is read: hour 18",
    datetimeLocal(summer2040, CHI).secs / 3600,
    18,
  );
}
const timeOf = (zone, d) => invoke(zone, "timeOf", "TIME", d);
const dateOf = (zone, d) => invoke(zone, "dateOf", "DATE", d);
eq(
  "DATETIME_TIME of an input Z in Singapore",
  timeOf(SG, "2026-01-31T10:30:00Z"),
  "18:30:00",
);
eq(
  "DATETIME_TIME of a zone-less input in Singapore",
  timeOf(SG, "2026-01-31T10:30:00"),
  "10:30:00",
);
eq(
  "DATETIME_TIME of an input Z, no TIMEZONE",
  timeOf(undefined, "2026-01-31T10:30:00Z"),
  "10:30:00",
);
eq(
  "DATETIME_DATE of an input in Chicago after midnight UTC",
  dateOf(CHI, "2026-02-01T03:30:00Z"),
  "2026-01-31",
);
eq(
  "DATETIME_DATE of an input Z in Singapore",
  dateOf(SG, "2026-01-31T23:30:00Z"),
  "2026-02-01",
);
eq(
  "DATETIME_DATE of an input in the year 0 in Singapore",
  dateOf(SG, "0000-06-15T12:00:00Z"),
  "0000-06-15",
);
eq(
  "DATETIME_DATE of an input at the start of the year 1 in Chicago",
  dateOf(CHI, "0001-01-01T03:00:00Z"),
  "0000-12-31",
);
// a DATE before the year 0 has its sign first and four digits, as jl4-service
// writes it (measured: DATE_FROM_DMY 31 12 -1 is "-0001-12-31", 1 1 -10 is
// "-0010-01-01"); formatDate printed "00-1-12-31" and "0-10-01-01"
eq(
  "DATETIME_DATE of the year -1 in Chicago",
  dateOf(CHI, "0000-01-01T00:00:00Z"),
  "-0001-12-31",
);
eq(
  "DATETIME_DATE of a year-0 local time east of Greenwich, moved to UTC",
  invoke(SG, "dateInUtc", "DATE", "0000-01-01T00:00:00[Asia/Singapore]"),
  "-0001-12-31",
);

// ---- the host's own zone does not matter ------------------------------------
// The reader never reads the host's clock zone: the answers under TZ=UTC and
// under TZ=America/Chicago, and two others, are the same.
{
  const script = `
    import fs from "node:fs";
    import { readDatetime, DatetimeRefusal } from ${JSON.stringify(path.join(here, "jl4-runtime.mjs"))};
    const e = JSON.parse(fs.readFileSync(${JSON.stringify(expectedFile)}, "utf8"));
    const out = [];
    for (const [zone, doc] of Object.entries(e.documents))
      for (const text of [...Object.keys(doc.read), ...Object.keys(doc.readByTheInterpreterOnly)]) {
        try { const r = readDatetime(text, zone || null); out.push(r.utcSec + " " + r.zone); }
        catch (x) { out.push(x instanceof DatetimeRefusal ? "refused" : "CRASH"); }
      }
    console.log(JSON.stringify(out));
  `;
  const answers = {};
  for (const tz of [
    "UTC",
    "America/Chicago",
    "Asia/Singapore",
    "Pacific/Auckland",
  ])
    answers[tz] = execFileSync(
      process.execPath,
      ["--input-type=module", "-e", script],
      {
        env: { ...process.env, TZ: tz },
        encoding: "utf8",
        maxBuffer: 1 << 26,
      },
    );
  for (const tz of ["America/Chicago", "Asia/Singapore", "Pacific/Auckland"])
    eq(
      `the answers under TZ=${tz} are those under TZ=UTC`,
      answers[tz] === answers.UTC,
      true,
    );
  eq(
    "the host-zone check read some answers",
    JSON.parse(answers.UTC).length > 500,
    true,
  );
}

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
