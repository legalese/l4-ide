// gen-datetime-expected.mjs -- the interpreter's answers for the texts the JS
// DATETIME reader (runtime/jl4-runtime.mjs: readDatetime) is tested against.
//
// For each document time zone (and one with none) this writes an .l4 file that
// reads every text with TODATETIME, runs it with the `l4` you name, and records
// the instant and the zone of each reading, or "refused". The result is
// test/fixtures/datetime-reader.expected.json, which runtime/datetime-reader.test.mjs
// checks the JS reader against, in CI, with no toolchain.
//
//   node jl4-mlir/scripts/gen-datetime-expected.mjs --l4 <path to l4> [--check]
//
// With --check it writes nothing and exits 1 where the interpreter's answers
// differ from the committed file: run it when the interpreter's reader changes
// (jl4-core/src/L4/EvaluateLazy/Machine.hs, readDatetimeText), and regenerate.
// JL4_LIBRARY_PATH must point at jl4-core/libraries of the same checkout.
//
// Card Z1b, option B; decided by Claude 2026-12-05, pending Meng's review.

import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { execFileSync } from "node:child_process";
import { KNOWN_ZONE_LIST } from "../runtime/jl4-runtime.mjs";

const here = path.dirname(fileURLToPath(import.meta.url));
const outFile = path.join(
  here,
  "..",
  "test",
  "fixtures",
  "datetime-reader.expected.json",
);

const argv = process.argv.slice(2);
const l4 = argv[argv.indexOf("--l4") + 1];
const check = argv.includes("--check");
if (!l4 || argv.indexOf("--l4") < 0) {
  console.error(
    "usage: node gen-datetime-expected.mjs --l4 <path to l4> [--check]",
  );
  process.exit(2);
}

// The documents: a name for the document's zone, or "" when it declares none.
const documents = [
  "Asia/Singapore",
  "",
  "America/Chicago",
  "Australia/Sydney",
  "Nowhere/Land",
];

// The texts both readers read, and must read the same.
const texts = [
  // Z, an offset, UTC or GMT straight after the time, or a space and UTC or GMT: the instant the text names, in the document's zone
  "2026-01-31T10:30:00Z",
  "2026-01-31T10:30:00z",
  "2026-01-31T10:30:00+08:00",
  "2026-01-31T10:30:00+0800",
  "2026-01-31T10:30:00-05:00",
  "2026-01-31T10:30:00-00:00",
  "2026-01-31T10:30:00UTC",
  "2026-01-31T10:30:00GMT",
  "2026-01-31 10:30:00 UTC",
  "2026-01-31 10:30:00 GMT",
  "2026-01-31 10:30:00 utc",
  "2026-01-31T10:30:00.5Z",
  "2026-01-31T10:30:00.123456Z",
  "2026-01-31T10:30:00.Z",
  "2026-01-31 10:30Z",
  "2026-01-31 10:30 UTC",
  "2026-01-31 10:30 GMT",
  "2026-01-31T10:30Z",
  "2026-01-31  10:30:00Z",
  "2026-01-31t10:30:00Z",
  " 2026-01-31T10:30:00Z ",
  "2040-01-15T12:00:00Z",
  "2040-07-01T12:00:00Z",
  // no zone, no offset: that clock time in the document's zone
  "2026-01-31T10:30:00",
  "2026-01-31 10:30:00",
  "2026-01-31 10:30",
  "2026-01-31T10:30",
  "2026-01-31T10:30:00.25",
  "2026-1-31T10:30:00",
  "2026-01-3T10:30:00",
  "2026-07-01T23:00:00",
  "2040-07-01T23:00:00",
  "2040-01-15T12:00:00",
  // a gap, an overlap and the instants either side of them (Chicago: 8 March and 1 November; Sydney: 4 October and 5 April)
  "2026-03-08T01:59:59",
  "2026-03-08T02:00:00",
  "2026-03-08T02:30:00",
  "2026-03-08T03:00:00",
  "2026-11-01T00:59:59",
  "2026-11-01T01:00:00",
  "2026-11-01T01:30:00",
  "2026-11-01T02:00:00",
  "2026-10-04T01:59:59",
  "2026-10-04T02:30:00",
  "2026-10-04T03:00:00",
  "2026-04-05T01:59:59",
  "2026-04-05T02:30:00",
  "2026-04-05T03:00:00",
  // a time with seconds, a space and an Area/City name
  "2026-01-31 10:30:00 Asia/Tokyo",
  "2026-07-01 23:00:00 America/Chicago",
  "2026-07-01 23:00:00.5 America/Chicago",
  "2026-03-08 02:30:00 America/New_York",
  "2026-11-01 01:30:00 America/Chicago",
  "2040-07-01 23:00:00 America/Chicago",
  "2040-07-01 23:00:00 Asia/Tokyo",
  "2026-01-31T10:30:00 Asia/Tokyo",
  "2026-01-31 10:30 Asia/Tokyo",
  "2026-01-31 10:30:00 america/chicago",
  "2026-01-31 10:30:00 Asia/Nowhere",
  "2026-01-31 23:59:60 Asia/Tokyo",
  // a second 60 as a local time is refused in every spelling, at an ordinary minute too
  "2026-01-31T10:30:60",
  "2026-01-31T10:30:60.5",
  "2026-01-31 10:30:60 Asia/Tokyo",
  "2026-01-31T10:30:60[Asia/Singapore]",
  "2026-01-31T23:59:60[America/Chicago]",
  // and with Z, an offset, UTC or GMT it is the second after it
  "2026-07-01T23:59:60Z",
  "2026-07-01T10:30:60+08:00",
  "2026-07-01 23:59:60 UTC",
  "2026-12-31T23:59:60Z",
  "2026-12-31T23:59:60.5Z",
  "2026-12-31 23:59:60 GMT",
  "2026-12-31T23:59:60UTC",
  "2027-01-01T07:59:60+08:00",
  "2026-12-31T18:59:60-05:00",
  "2027-01-01T07:59:60+08:00[Asia/Singapore]",
  // the year 0000
  "0000-01-01T00:00:00Z",
  "0000-01-01T00:00:00+08:00",
  // the year 0000 as a local time: before 0001-01-01 Intl names the year of the era
  "0000-06-15T12:00:00",
  "0000-01-01T00:00:00",
  "0000-02-29T00:00:00",
  "0000-12-31T23:00:00",
  "0000-06-15T12:00:00[Asia/Singapore]",
  "0000-06-15T12:00:00[America/Chicago]",
  "0000-06-15T12:00:00Z[Asia/Singapore]",
  "0000-06-15T12:00:00+08:00[Asia/Singapore]",
  "0000-01-01 00:00:00 Asia/Singapore",
  "0000-06-15 12:00:00 America/Chicago",
  "0001-01-01T00:00:00[America/Chicago]",
  // a name with no Area/City form, other than UTC and GMT
  "2026-01-31 10:30:00 EST",
  "2026-07-01 10:30:00 CET",
  "2026-01-31 10:30:00 Singapore",
  "2026-01-31 10:30:00 Japan",
  // an abbreviation the list does not have
  "2026-01-31 10:30:00 CST",
  "2026-01-31T10:30:00CST",
  "2026-01-31 10:30:00 UTC+8",
  // a name in brackets
  "2026-07-01T23:00:00[Asia/Singapore]",
  "2026-07-01T23:00:00[America/Chicago]",
  "2026-07-01T23:00:00[!Asia/Singapore]",
  "2026-07-01T23:00:00+08:00[Asia/Singapore]",
  "2026-07-01T15:00:00Z[Asia/Tokyo]",
  "2026-01-31T10:30:00Z[America/Chicago]",
  "2026-11-01T01:30:00-05:00[America/Chicago]",
  "2026-11-01T01:30:00-06:00[America/Chicago]",
  "2026-11-01T01:30:00-07:00[America/Chicago]",
  "2026-03-08T02:30:00-06:00[America/Chicago]",
  "2026-03-08T02:30:00[America/New_York]",
  "2026-11-01T01:30:00[America/Chicago]",
  "2026-07-01T23:00:00+02:00[CET]",
  "2026-07-01T23:00:00[CET]",
  "2026-07-01T23:00:00[EST]",
  "2026-07-01T23:00:00[Singapore]",
  "2026-07-01T23:00:00[GMT]",
  "2026-07-01T23:00:00[UTC]",
  "2026-07-01T23:00:00[Etc/UTC]",
  "2026-07-01T23:00:00[Factory]",
  "2026-07-01T23:00:00[Nowhere/Land]",
  "2026-07-01T23:00:00[america/chicago]",
  "2026-07-01T23:00:00[]",
  "2026-01-31T10:30:00+09:00[Asia/Singapore]",
  "2040-07-01T23:00:00[America/Chicago]",
  "2040-07-01T23:00:00[Asia/Tokyo]",
  "2040-07-01T12:00:00Z[America/Chicago]",
  "2040-07-01T12:00:00Z[Asia/Tokyo]",
  "2026-07-01T23:00:00 [Asia/Singapore]",
  "2026-07-01T23:00:00[Asia/Singapore][x]",
  "2026-07-01T23:00:00[Asia/Singapore] ",
  // refused whatever the zone
  "",
  "garbage",
  "2026-01-31",
  "10:30",
  "2026-02-30T10:30:00Z",
  "2026-13-01T10:30:00Z",
  "2026-01-31T24:00:00Z",
  "2026-01-31T10:30:00ZZ",
  "2026-01-31T23:59:60",
  "2026-01-31 10:30:5",
  "2026-01-3110:30:00Z",
  " x",
  "2026-07-01T10:30:00 [Asia/Tokyo]",
];

// The texts the interpreter reads and the JS reader refuses, by design: a year
// that is not four digits, a fraction of more than six digits. The test checks the JS reader refuses each.
const refusedHere = [
  "26-01-31T10:30:00Z",
  "20261-01-31T10:30:00Z",
  "2026-07-01T10:30:00.1234567Z",
  "2026-07-01T10:30:00.5000000009+08:00",
  "2026-07-01T10:30:00.1234567",
  "2026-07-01T10:30:00.1234567[Asia/Tokyo]",
];

function probeSource(zone, list) {
  const decl = zone ? `TIMEZONE IS ${JSON.stringify(zone)}\n` : "";
  let src =
    `IMPORT prelude\n\n${decl}\nGIVEN s IS A STRING\nGIVETH A STRING\n\`probe\` s MEANS\n` +
    `  CONSIDER TODATETIME s\n  WHEN JUST d THEN CONCAT (JSONENCODE d), " ", DATETIME_TZ d\n  WHEN NOTHING THEN "refused"\n\n`;
  for (const t of list) src += `#EVAL \`probe\` ${JSON.stringify(t)}\n`;
  return src;
}
function interpret(zone, list, dir) {
  const file = path.join(dir, `probe-${zone.replace(/\W/g, "_") || "none"}.l4`);
  fs.writeFileSync(file, probeSource(zone, list));
  const out = execFileSync(l4, ["run", file], {
    encoding: "utf8",
    maxBuffer: 1 << 28,
    env: process.env,
    stdio: ["ignore", "pipe", "pipe"],
  });
  const lines = out.split("\n");
  const answers = [];
  for (let i = 0; i < lines.length; i++)
    if (lines[i] === "Result:") answers.push(JSON.parse(lines[i + 1].trim()));
  if (answers.length !== list.length)
    throw new Error(
      `${zone || "none"}: ${answers.length} answers for ${list.length} texts`,
    );
  // "\"2026-01-31T10:30:00Z\" Asia/Singapore" -> "2026-01-31T10:30:00Z Asia/Singapore"
  return answers.map((a) => {
    if (a === "refused") return a;
    const m = /^"(.*)" (.*)$/s.exec(a);
    return `${JSON.parse(`"${m[1]}"`)} ${m[2]}`;
  });
}

// The clocks of the zones: for every zone name with a "/" in it (the others are
// aliases and old fixed zones), the instants of local noon on 1 January and
// 1 July of 2026, 2027 and 2028, read as a name in brackets with no offset
// (the local time in that zone), so a difference between the interpreter's
// time zone data and this host's Intl shows as a difference of instants.
const zoneClockDays = [
  "2026-01-01",
  "2026-07-01",
  "2027-01-01",
  "2027-07-01",
  "2028-01-01",
  "2028-07-01",
];
const zoneClockZones = KNOWN_ZONE_LIST.filter((z) => z.includes("/"));
const zoneClockTexts = zoneClockZones.flatMap((z) =>
  zoneClockDays.map((d) => `${d}T12:00:00[${z}]`),
);

const dir = fs.mkdtempSync(path.join(os.tmpdir(), "datetime-expected-"));
const result = {
  generator: "node jl4-mlir/scripts/gen-datetime-expected.mjs --l4 <l4>",
  documents: {},
  zoneClockDays,
  zoneClocks: {},
};
const all = [...texts, ...refusedHere];
for (const zone of documents) {
  const answers = interpret(zone, all, dir);
  result.documents[zone] = { read: {}, readByTheInterpreterOnly: {} };
  all.forEach((t, i) => {
    (i < texts.length
      ? result.documents[zone].read
      : result.documents[zone].readByTheInterpreterOnly)[t] = answers[i];
  });
}
{
  const answers = interpret("", zoneClockTexts, dir);
  zoneClockZones.forEach((z, i) => {
    result.zoneClocks[z] = zoneClockDays.map((_, j) => {
      const a = answers[i * zoneClockDays.length + j];
      return a === "refused" ? a : a.split(" ")[0];
    });
  });
}
fs.rmSync(dir, { recursive: true, force: true });
const text = JSON.stringify(result, null, 2) + "\n";
if (check) {
  const have = fs.existsSync(outFile) ? fs.readFileSync(outFile, "utf8") : "";
  if (have !== text) {
    console.error("the interpreter's answers differ from " + outFile);
    process.exit(1);
  }
  console.log("datetime-reader.expected.json is current");
} else {
  fs.writeFileSync(outFile, text);
  console.log(
    "wrote " +
      outFile +
      " (" +
      all.length +
      " texts, " +
      documents.length +
      " documents)",
  );
}
