// Standalone tests for the JS side of the WASM runtime
// (runtime/jl4-runtime.mjs). The Haskell test suite covers lowering and
// schema; this covers the runtime imports the compiled .wasm calls into.
//
// No WASM toolchain required — we drive the import functions directly
// against a real WebAssembly.Memory, exactly as a compiled module would.
//
//   node runtime/jl4-runtime.test.mjs

import {
  createRuntime,
  runDeontic,
  makeTracePool,
  MemoryLimitError,
  DEFAULT_MAX_HEAP_BYTES,
  DeonticInputError,
  MissingInputError,
  ChoiceInputError,
  evaluationErrorResponse,
  UnsupportedFunctionError,
} from "./jl4-runtime.mjs";

const rt = createRuntime();
const memory = new WebAssembly.Memory({ initial: 4 });
rt.attachMemory(memory);
const { env } = rt.makeImports();

// Box a JS string into the f64-bit-pattern-of-a-pointer the ABI uses;
// unbox the reverse.
const box = (s) => rt.u64ToF64(rt.writeString(s));
const unbox = (f) => rt.readCString(Number(rt.f64ToU64(f)));

let pass = 0;
let fail = 0;
const eq = (name, got, want) => {
  const ok = got === want;
  console.log(
    `${ok ? "ok  " : "FAIL"} ${name}: got ${JSON.stringify(got)} want ${JSON.stringify(want)}`,
  );
  ok ? pass++ : fail++;
};

// Assert that 'fn' throws, optionally matching a predicate on the error.
// Prints ok/FAIL like 'eq' so it slots into the same pass/fail tally.
const throws = (name, fn, pred) => {
  let threw = false;
  let err = null;
  try {
    fn();
  } catch (e) {
    threw = true;
    err = e;
  }
  const ok = threw && (pred ? pred(err) : true);
  console.log(
    `${ok ? "ok  " : "FAIL"} ${name}: ${
      threw
        ? `threw ${err && err.name}: ${err && err.message}`
        : "did NOT throw"
    }`,
  );
  ok ? pass++ : fail++;
};

// Expected-to-fail (TDD): encodes a behavior we intend to implement but
// haven't yet, documenting the target without breaking the suite. `fn`
// returns true iff the DESIRED behavior already holds.
//   throws / returns false → xfail (pending): logged, suite stays green
//   returns true           → XPASS: the feature landed; promote to a real `eq`
let xfailPending = 0;
let xpass = 0;
const xfail = (name, fn) => {
  let ok = false;
  let info = "";
  try {
    ok = fn() === true;
  } catch (e) {
    info = ` (throws ${e && e.name})`;
  }
  if (ok) {
    console.log(`XPASS ${name}: now passes — promote to a real test`);
    xpass++;
  } else {
    console.log(`xfail ${name}: pending${info}`);
    xfailPending++;
  }
};

// --- __l4_str_concat (M1b: was an identity stub) ---
eq("concat", unbox(env.__l4_str_concat(box("foo"), box("bar"))), "foobar");
eq("concat empty lhs", unbox(env.__l4_str_concat(box(""), box("x"))), "x");
eq("concat empty rhs", unbox(env.__l4_str_concat(box("x"), box(""))), "x");
eq(
  "concat unicode",
  unbox(env.__l4_str_concat(box("café "), box("☕"))),
  "café ☕",
);

// --- __l4_to_datetime, __l4_datetime_from_text ---
// Text without a time zone is not read by the clock of this computer.
{
  const tzWas = process.env.TZ;
  process.env.TZ = "America/New_York";
  const f64At = (p) => new DataView(memory.buffer).getFloat64(p, true);
  const utcOf = (mb) => {
    const p = Number(rt.f64ToU64(mb));
    if (f64At(p) === 0) return "NOTHING";
    const dt = Number(rt.f64ToU64(f64At(p + 8)));
    return new Date(f64At(dt) * 1000).toISOString();
  };
  const read = (s) => utcOf(env.__l4_to_datetime(box(s)));
  const readIn = (s, tz) =>
    utcOf(env.__l4_datetime_from_text_in_zone(box(s), box(tz)));
  const utc = "2025-03-31T23:30:00.000Z";
  eq("datetime no zone", read("2025-03-31T23:30:00"), utc);
  eq("datetime no seconds", read("2025-03-31 23:30"), utc);
  eq("datetime Z", read("2025-03-31T23:30:00Z"), utc);
  eq("datetime offset", read("2025-03-31T18:30:00-05:00"), utc);
  eq("datetime not one", read("half past eleven"), "NOTHING");
  const sg = "Asia/Singapore";
  eq("datetime in a zone", readIn("2025-04-01T07:30:00", sg), utc);
  eq("datetime Z in a zone", readIn("2025-03-31T23:30:00Z", sg), utc);
  if (tzWas === undefined) delete process.env.TZ;
  else process.env.TZ = tzWas;
}

// --- __l4_str_len (M1b: was a `() => 0` stub) ---
eq("len ascii", env.__l4_str_len(box("hello")), 5);
eq("len empty", env.__l4_str_len(box("")), 0);

// --- __l4_str_eq (M1b: was comparing pointers, not contents) ---
eq(
  "eq same content, different pointers",
  env.__l4_str_eq(box("abc"), box("abc")),
  1,
);
eq("eq different", env.__l4_str_eq(box("abc"), box("abd")), 0);

// --- __l4_str_cmp (ledger #7: ordered STRING comparison) ---
// Returns -1/0/1, lexicographic by Unicode CODE POINT (Data.Text Ord),
// NOT UTF-16 code units. clears britishcitizen5's date-string ordering.
eq("cmp equal", env.__l4_str_cmp(box("abc"), box("abc")), 0);
eq("cmp less (last char)", env.__l4_str_cmp(box("abc"), box("abd")), -1);
eq("cmp greater (last char)", env.__l4_str_cmp(box("abd"), box("abc")), 1);
// Prefix: shorter sorts first.
eq("cmp prefix a<ab", env.__l4_str_cmp(box("ab"), box("abc")), -1);
eq("cmp prefix ab>a", env.__l4_str_cmp(box("abc"), box("ab")), 1);
// Empty string is the least element.
eq("cmp empty < nonempty", env.__l4_str_cmp(box(""), box("a")), -1);
eq("cmp nonempty > empty", env.__l4_str_cmp(box("a"), box("")), 1);
eq("cmp empty == empty", env.__l4_str_cmp(box(""), box("")), 0);
// Date-string ordering (britishcitizen5's actual use): YYYY-MM-DD sorts
// lexicographically == chronologically.
eq(
  "cmp date before commencement",
  env.__l4_str_cmp(box("1980-01-01"), box("1983-01-01")),
  -1,
);
eq(
  "cmp date equal commencement",
  env.__l4_str_cmp(box("1983-01-01"), box("1983-01-01")),
  0,
);
eq(
  "cmp date after commencement",
  env.__l4_str_cmp(box("1990-06-15"), box("1983-01-01")),
  1,
);
// UNICODE TRAP: astral-plane char vs high-BMP char. "😀" is U+1F600
// (code point 128512), "" is U+E000 (57344). By CODE POINT, 😀 > .
// JS-native `<` on the strings would say 😀 <  (UTF-16 high surrogate
// 0xD83D < 0xE000) — the WRONG answer. str_cmp must return +1.
eq(
  "cmp astral > high-BMP (code point, not code unit)",
  env.__l4_str_cmp(box("😀"), box("")),
  1,
);
eq(
  "cmp high-BMP < astral (symmetric)",
  env.__l4_str_cmp(box(""), box("😀")),
  -1,
);
// Sanity: JS native `<` really does disagree here (documents the trap).
eq("native < disagrees on the trap", "😀" < "", true);
// Two astral chars compare by code point too.
eq(
  "cmp astral vs astral",
  env.__l4_str_cmp(box("😀"), box("😁")), // U+1F600 < U+1F601
  -1,
);

// --- embedded NUL (U+0000) round-trip: str-ordering lane blocker fix ---
// A STRING may legitimately CONTAIN a 0x00 byte. The wire ABI stores
// strings NUL-terminated, so a naive C-string reader truncates at the
// first embedded NUL and would compare truncated prefixes — a silent
// wrong answer vs jl4-service's Data.Text (which keeps the whole string).
// writeString records the exact byte length; readCString recovers it.
const NUL = String.fromCharCode(0); // U+0000, one 0x00 byte in UTF-8
eq("NUL round-trip len", env.__l4_str_len(box("a" + NUL + "b")), 3);
eq("NUL round-trip readback", unbox(box("a" + NUL + "b")), "a" + NUL + "b");
// "a\0" != "a": broken reader truncates both to "a" and reports EQUAL.
eq("cmp a\\0 vs a not-equal", env.__l4_str_cmp(box("a" + NUL), box("a")), 1);
eq("eq a\\0 vs a is false", env.__l4_str_eq(box("a" + NUL), box("a")), 0);
// "a" is a proper prefix of "a\0b": ordered comparison must see it.
eq("cmp a < a\\0b", env.__l4_str_cmp(box("a"), box("a" + NUL + "b")), -1);
// differ only AFTER an embedded NUL: truncating reader would call these
// equal; the length-aware reader compares the full strings.
eq(
  "cmp a\\0b < a\\0c",
  env.__l4_str_cmp(box("a" + NUL + "b"), box("a" + NUL + "c")),
  -1,
);
eq(
  "eq a\\0b vs a\\0c is false",
  env.__l4_str_eq(box("a" + NUL + "b"), box("a" + NUL + "c")),
  0,
);
// bare NUL vs empty must not both read as "".
eq("cmp \\0 > empty", env.__l4_str_cmp(box(NUL), box("")), 1);

// --- __l4_to_string (M4 slice 2b: NUMBER args are rational handles) ---
const num = (decimalText) => env.__l4_rat_parse(box(decimalText));
eq("to_string int", unbox(env.__l4_to_string(num("5"))), "5");
eq("to_string negative int", unbox(env.__l4_to_string(num("-3"))), "-3");
eq("to_string fractional", unbox(env.__l4_to_string(num("3.5"))), "3.5");
eq("to_string zero", unbox(env.__l4_to_string(num("0"))), "0");
// 0.1 + 0.2 = 0.3 exactly (was 0.30000000000000004 under f64)
const r = env.__l4_rat_add(num("0.1"), num("0.2"));
eq("0.1 + 0.2 == 0.3 (rat-exact)", env.__l4_rat_cmp(r, num("0.3")), 0);

// --- composition: a concat result must be a valid string downstream ---
const c = env.__l4_str_concat(box("a"), box("b"));
eq("concat then len", env.__l4_str_len(c), 2);
eq("concat then eq", env.__l4_str_eq(c, box("ab")), 1);

// --- index-carrying string builtins are code-POINT, not code-unit ---
// jl4-service is Data.Text (counts/indexes by Unicode code point); naive
// JS .length/.indexOf/.charAt/.substring count UTF-16 code units. "😀"
// (U+1F600) is one code point but two units, so every astral case below
// is branch-crossing between the two semantics.
const ratEq = (name, gotHandle, wantDecimal) =>
  eq(name, env.__l4_rat_cmp(gotHandle, num(wantDecimal)), 0);
// STRINGLENGTH — Text.length.
ratEq("strlen astral is 1", env.__l4_string_length(box("😀")), "1");
ratEq("strlen mixed", env.__l4_string_length(box("a😀b")), "3");
ratEq("strlen ascii control", env.__l4_string_length(box("hello")), "5");
ratEq("strlen empty", env.__l4_string_length(box("")), "0");
// INDEXOF — prefix length in code points; not-found → -1; empty → 0.
ratEq("indexof after astral", env.__l4_index_of(box("😀x"), box("x")), "1");
ratEq(
  "indexof after two astrals",
  env.__l4_index_of(box("a😀b😀c"), box("c")),
  "4",
);
ratEq(
  "indexof ascii control",
  env.__l4_index_of(box("hello world"), box("world")),
  "6",
);
ratEq("indexof not found", env.__l4_index_of(box("abc"), box("z")), "-1");
ratEq("indexof empty needle", env.__l4_index_of(box("abc"), box("")), "0");
// CHARAT — Text.index by code point; out of bounds (either side) → "".
eq("charat after astral", unbox(env.__l4_char_at(box("😀x"), num("1"))), "x");
eq(
  "charat astral itself (no surrogate split)",
  unbox(env.__l4_char_at(box("a😀b"), num("1"))),
  "😀",
);
eq("charat oob", unbox(env.__l4_char_at(box("hello"), num("5"))), "");
eq("charat negative", unbox(env.__l4_char_at(box("hello"), num("-1"))), "");
// SUBSTRING(s, start, len) — Text.take len (Text.drop start s): the
// third arg is a LENGTH, not an end index (JS .substring("hello",1,3)
// gives "el" — wrong), and both counts are code points.
eq(
  "substring third arg is a length",
  unbox(env.__l4_substring(box("hello"), num("1"), num("3"))),
  "ell",
);
eq(
  "substring astral (code-point slicing)",
  unbox(env.__l4_substring(box("😀😀x"), num("1"), num("2"))),
  "😀x",
);
eq(
  "substring negative start clamps to 0",
  unbox(env.__l4_substring(box("hello"), num("-2"), num("3"))),
  "hel",
);
eq(
  "substring zero len",
  unbox(env.__l4_substring(box("hello"), num("0"), num("0"))),
  "",
);
eq(
  "substring negative len",
  unbox(env.__l4_substring(box("hello"), num("2"), num("-1"))),
  "",
);
eq(
  "substring len overrun clamps",
  unbox(env.__l4_substring(box("hello"), num("3"), num("99"))),
  "lo",
);

// --- M5 slice 2B: makeTracePool stack semantics ---
// enter/exit pairs build a tree; exit on an empty stack saves the popped
// frame as `root`. Mirrors what `<fn>$trace` codegen produces around the
// body root (a single enter/exit pair => one-node root).
{
  const pool = makeTracePool();
  pool.enter(0);
  pool.exit(42, 0); // NUMBER kind
  const r = pool.root;
  eq("trace pool: root.nodeId after single enter/exit", r.nodeId, 0);
  eq("trace pool: root.result.raw", r.result.raw, 42);
  eq("trace pool: root.result.kind", r.result.kind, 0);
  eq("trace pool: root.children empty", r.children.length, 0);
  eq("trace pool: stackDepth after exit", pool.stackDepth, 0);
}
// Nested enter/exit (parent + child): the child must attach to parent
// before parent exits, and root is the parent.
{
  const pool = makeTracePool();
  pool.enter(0); // parent
  pool.enter(1); // child
  pool.exit(7, 1); // child exits → attaches to parent
  pool.exit(99, 0); // parent exits → root
  const r = pool.root;
  eq("trace pool: nested root.nodeId", r.nodeId, 0);
  eq("trace pool: nested children.length", r.children.length, 1);
  eq("trace pool: nested child.nodeId", r.children[0].nodeId, 1);
}
// reset clears both the stack and the saved root.
{
  const pool = makeTracePool();
  pool.enter(0);
  pool.exit(0, 0);
  pool.reset();
  eq("trace pool: reset clears root", pool.root, null);
  eq("trace pool: reset clears stack", pool.stackDepth, 0);
}

// --- M5 slice 2B end-to-end via the createRuntime imports ---
// The `__l4_trace_enter` / `__l4_trace_exit` env imports must route
// through to the per-instance trace pool. Smoke-test that the pool
// receives the calls correctly.
{
  const rt2 = createRuntime();
  rt2.attachMemory(new WebAssembly.Memory({ initial: 2 }));
  const { env: env2 } = rt2.makeImports();
  env2.__l4_trace_enter(0);
  env2.__l4_trace_exit(123, 0);
  // tracePool is internal to the runtime; we verify indirectly by
  // running invokeFunctionWithReasoning on a stub instance below.
  eq("trace ABI: env imports exist", typeof env2.__l4_trace_enter, "function");
  eq(
    "trace ABI: env imports exist (exit)",
    typeof env2.__l4_trace_exit,
    "function",
  );
}

// --- M7 slice 1: per-eval memory cap ----------------------------------
// 'allocBytes' must throw 'MemoryLimitError' once the cumulative
// allocation since 'resetHeap' would push past 'maxHeapBytes'. Catching
// gives the HTTP wrapper a chance to surface a 413 and re-instantiate
// the wasm module on the next request.
{
  // 4 KiB cap leaves room for the bump-pointer's leading 1 KiB
  // reserved region; the test allocates 8 KiB in 1 KiB chunks.
  const tiny = createRuntime({ maxHeapBytes: 4 * 1024 });
  tiny.attachMemory(new WebAssembly.Memory({ initial: 1 }));
  let threw = false;
  let underCapAllocs = 0;
  try {
    for (let i = 0; i < 16; i++) {
      tiny.allocBytes(1024);
      underCapAllocs++;
    }
  } catch (e) {
    threw = e instanceof MemoryLimitError;
  }
  eq("memory cap: throws MemoryLimitError", threw, true);
  eq(
    "memory cap: stopped before exhausting cap",
    underCapAllocs <= 3, // 3 × 1024 = 3072 ≤ 4096-1024 reserved
    true,
  );
  eq(
    "memory cap: peak tracked",
    tiny.getPeakHeapBytes() >= underCapAllocs * 1024,
    true,
  );
  // After resetHeap, the next allocation should succeed again.
  tiny.resetHeap();
  let postReset = -1;
  try {
    postReset = tiny.allocBytes(512);
  } catch {
    postReset = -1;
  }
  eq("memory cap: resetHeap clears state", postReset > 0, true);
  eq("memory cap: resetHeap clears peak", tiny.getPeakHeapBytes(), 512);
}

// Default cap is 64 MiB — published as a public constant so the HTTP
// wrapper and tests stay in sync without hard-coding the number.
eq("memory cap: default constant", DEFAULT_MAX_HEAP_BYTES, 64 * 1024 * 1024);

// --- Deontic: null/absent contract must FAIL LOUD, never FULFILLED ----
// Regression for the silent-wrong-answer bug: a deontic function whose
// 'deonticContract' is null/undefined was returning FULFILLED on the
// trace path (runDeonticInternal walked a null tree). It must throw on
// BOTH the value path (invokeFunction → invokeDeontic) and the trace
// path (invokeFunctionWithReasoning), plus via the exported runDeontic.
{
  const rt3 = createRuntime();
  rt3.attachMemory(new WebAssembly.Memory({ initial: 1 }));
  // Deontic dispatch skips the wasm body, so a stub instance is fine.
  const stubInstance = { exports: {} };
  // A well-formed deontic request (startTime + events present) so the
  // ONLY thing that can go wrong is the missing contract — proving the
  // null-contract guard fires rather than the startTime/events guards.
  const goodArgs = { startTime: 0, events: [] };
  const isDeonticErr = (e) => e instanceof DeonticInputError;

  // null contract
  const metaNull = {
    isDeontic: true,
    deonticContract: null,
    parameters: { properties: {} },
    paramOrder: [],
  };
  throws(
    "deontic: null contract throws on VALUE path",
    () => rt3.invokeFunction(stubInstance, metaNull, goodArgs),
    isDeonticErr,
  );
  throws(
    "deontic: null contract throws on TRACE path",
    () => rt3.invokeFunctionWithReasoning(stubInstance, metaNull, goodArgs),
    isDeonticErr,
  );

  // absent contract (key entirely missing — undefined)
  const metaAbsent = {
    isDeontic: true,
    parameters: { properties: {} },
    paramOrder: [],
  };
  throws(
    "deontic: absent contract throws on VALUE path",
    () => rt3.invokeFunction(stubInstance, metaAbsent, goodArgs),
    isDeonticErr,
  );
  throws(
    "deontic: absent contract throws on TRACE path",
    () => rt3.invokeFunctionWithReasoning(stubInstance, metaAbsent, goodArgs),
    isDeonticErr,
  );

  // Exported runDeontic in isolation also refuses a null contract.
  throws(
    "deontic: runDeontic(null, …) throws (no silent FULFILLED)",
    () => runDeontic(null, 0, [], {}, null),
    isDeonticErr,
  );

  // Sanity: a well-formed MUST contract with no events still produces a
  // residual OBLIGATION (proving the guards above didn't over-fire and
  // that the normal MUST path is unaffected).
  const mustContract = {
    kind: "OBLIGATION",
    modal: "MUST",
    party: "buyer",
    action: "pay",
    deadline: 14,
  };
  const mustResult = runDeontic(mustContract, 0, [], {}, null);
  eq(
    "deontic: MUST contract with no events is a residual OBLIGATION",
    !!(mustResult && mustResult.OBLIGATION),
    true,
  );

  // Task 2: a reached MUSTNOT (prohibition) node must be REFUSED loudly
  // rather than computing the inverted FULFILLED. MUST/MAY fixtures
  // never carry this modal, so they remain unaffected.
  const mustNotContract = {
    kind: "OBLIGATION",
    modal: "MUSTNOT",
    party: "driver",
    action: "speed",
    deadline: 14,
  };
  throws(
    "deontic: MUSTNOT (prohibition) is refused, not inverted",
    () =>
      runDeontic(
        mustNotContract,
        0,
        [{ party: "driver", action: "speed", at: 1 }],
        {},
        null,
      ),
    (e) => e instanceof DeonticInputError && /MUSTNOT/.test(e.message),
  );
}

// ---------------------------------------------------------------------------
// Regression: the three adversarially-found blockers on supported:true deontic
// fixtures. jl4-service is the reference; these lock the runtime to it.
//   1. events are replayed in SUBMISSION order (no sort) — an out-of-order
//      stream must not invert FULFILLED/BREACH.
//   2. every breach serializes as a STRUCTURED object (never bare "BREACH"):
//      explicit LEST BREACH → {reason:"explicit",…}; a MUST lapse with no LEST
//      → {reason:"deadline_missed",…}. (A plain LEST BREACH on a MUST or DO
//      now exports as no LEST: see the note on `sale` below.)
//   3. an unexercised MAY surfaces a residual OBLIGATION, not FULFILLED.
// ---------------------------------------------------------------------------
{
  const jeq = (name, got, want) =>
    eq(name, JSON.stringify(got), JSON.stringify(want));

  // Sale cascade: seller MUST deliver WITHIN 14 (LEST BREACH), then buyer MUST
  // pay WITHIN 30 (LEST BREACH).
  //
  // This contract is written by hand, with an explicit `lest` that names
  // nobody and gives no reason. Since 2026-12-09 the export's contract
  // extraction no longer emits one for a plain LEST BREACH on a MUST or DO
  // (smucclaw/l4-ide#1141, `singlePartyLest` in L4.Syntax): it reads
  // `deontic-sale.l4` as having no `lest`, so its lapse would be a
  // deadline_missed breach naming the party, as jl4-service's is. (The schema
  // leaves a DEONTIC result out today, so no exported contract reaches this
  // runtime yet.) The runtime must still handle a nameless explicit
  // breach, which the export emits for a BREACH written anywhere else (after
  // a HENCE, say), so these tests keep it.
  const sale = {
    kind: "OBLIGATION",
    modal: "MUST",
    party: "the seller",
    action: "deliver the goods",
    partyKind: "name",
    actionKind: "name",
    deadline: 14,
    hence: {
      kind: "OBLIGATION",
      modal: "MUST",
      party: "the buyer",
      action: "pay the invoice",
      partyKind: "name",
      actionKind: "name",
      deadline: 30,
      hence: { kind: "FULFILLED" },
      lest: { kind: "BREACH", by: null, because: null },
    },
    lest: { kind: "BREACH", by: null, because: null },
  };

  // A residual obligation names its party and its action with the plain names
  // the schema carries, observed or not (jl4-service: Backend.Jl4.partyText and
  // actionText; until 2026-10-13 it printed both as source, backticks and all).
  jeq(
    "deontic: unobserved obligation → plain party and action",
    runDeontic(sale, 0, [], {}, null),
    {
      OBLIGATION: {
        action: "deliver the goods",
        deadline: "14",
        modal: "MUST",
        party: "the seller",
      },
    },
  );
  jeq(
    "deontic: residual obligation after an event → plain party and action",
    runDeontic(
      sale,
      0,
      [{ party: "the seller", action: "deliver the goods", at: 5 }],
      {},
      null,
    ),
    {
      OBLIGATION: {
        action: "pay the invoice",
        deadline: "30",
        modal: "MUST",
        party: "the buyer",
      },
    },
  );

  // The trace's source text is L4. The schema carries a bare name plain, so a
  // name with a space is backticked again there, as an event's is; a literal
  // that is already source (an action that carries a value) is left alone.
  {
    const rtT = createRuntime();
    rtT.attachMemory(new WebAssembly.Memory({ initial: 1 }));
    const traced = (contract, events) =>
      rtT.invokeFunctionWithReasoning(
        { exports: {} },
        {
          name: "the-sale-contract",
          isDeontic: true,
          parameters: { properties: {} },
          paramOrder: [],
          deonticContract: contract,
          traceMeta: { fnName: "`the sale contract`" },
        },
        { startTime: 0, events },
      ).reasoning.explanation[0];
    eq(
      "deontic trace: a name with a space is backticked in the source text",
      traced(sale, [
        { party: "the seller", action: "deliver the goods", at: 5 },
      ]),
      "Result: PARTY `the buyer`\nMUST `pay the invoice`\nWITHIN 30\nHENCE FULFILLED\nLEST BREACH",
    );
    // Rule source is a bare string and is printed as given: an action that
    // carries a value, with or without a quote in it.
    const valued = (action) => ({
      kind: "OBLIGATION",
      modal: "MUST",
      party: "Alice",
      partyKind: "name",
      action,
      deadline: 14,
      hence: { kind: "FULFILLED" },
      lest: { kind: "BREACH", by: null, because: null },
    });
    eq(
      "deontic trace: an action that carries a value stays as the source it is",
      traced(valued('say "pay now"'), []),
      'Result: PARTY Alice\nMUST say "pay now"\nWITHIN 14\nHENCE FULFILLED\nLEST BREACH',
    );
    eq(
      "deontic trace: `pay 100` is an application, not a name, and is untouched",
      traced(valued("pay 100"), []),
      "Result: PARTY Alice\nMUST pay 100\nWITHIN 14\nHENCE FULFILLED\nLEST BREACH",
    );
    // L4's printer backticks a name unless it starts with a letter and holds
    // only letters, digits and underscores. A hyphen, a percent sign, a dot, an
    // apostrophe and a leading digit all need the backticks, with or without a
    // space, or the source text does not parse. The same rule spells an event's
    // party and action in the trace.
    const named = (name) => ({
      kind: "OBLIGATION",
      modal: "MUST",
      party: name,
      partyKind: "name",
      action: name,
      actionKind: "name",
      deadline: 14,
      hence: { kind: "FULFILLED" },
      lest: { kind: "BREACH", by: null, because: null },
    });
    const tracedCode = (contract, events) =>
      rtT.invokeFunctionWithReasoning(
        { exports: {} },
        {
          name: "the-sale-contract",
          isDeontic: true,
          parameters: { properties: {} },
          paramOrder: [],
          deonticContract: contract,
          traceMeta: { fnName: "`the sale contract`" },
        },
        { startTime: 0, events },
      ).reasoning.exampleCode[0];
    [
      ["ship-it", true],
      ["50%", true],
      ["x.y", true],
      ["it's", true],
      ["2nd", true],
      ["A", true],
      ["IS", true],
      ["LESS", true],
      ["LIST", true],
      ["a", false],
      ["2nd buyer", true],
      ["the seller", true],
      ["Alice", false],
      ["seller_1", false],
      ["x2", false],
      ["Zoë", false],
    ].forEach(([name, quoted]) => {
      const shown = quoted ? "`" + name + "`" : name;
      eq(
        "deontic trace: the name " +
          name +
          (quoted ? " is" : " is not") +
          " backticked",
        traced(named(name), []),
        "Result: PARTY " +
          shown +
          "\nMUST " +
          shown +
          "\nWITHIN 14\nHENCE FULFILLED\nLEST BREACH",
      );
      eq(
        "deontic trace: an event named " +
          name +
          (quoted ? " is" : " is not") +
          " backticked",
        tracedCode(named("Alice"), [
          { party: name, action: name, at: 5 },
        ]).includes("EVENT OF " + shown + ", " + shown + ", 5"),
        true,
      );
    });
    // A bundle compiled before the kind keys existed carries no partyKind or
    // actionKind. Its literals are printed as given, never backticked again and
    // never a crash.
    const untagged = {
      kind: "OBLIGATION",
      modal: "MUST",
      party: "the seller",
      action: "`deliver the goods`",
      deadline: 14,
      hence: { kind: "FULFILLED" },
      lest: { kind: "BREACH", by: null, because: null },
    };
    eq(
      "deontic trace: a literal with no kind key (older bundle) is printed as given",
      traced(untagged, []),
      "Result: PARTY the seller\nMUST `deliver the goods`\nWITHIN 14\nHENCE FULFILLED\nLEST BREACH",
    );
    eq(
      "deontic: a literal with no kind key (older bundle) is answered as given",
      JSON.stringify(
        rtT.invokeFunction(
          { exports: {} },
          {
            name: "the-sale-contract",
            isDeontic: true,
            parameters: { properties: {} },
            paramOrder: [],
            deonticContract: untagged,
          },
          { startTime: 0, events: [] },
        ),
      ),
      JSON.stringify({
        OBLIGATION: {
          action: "`deliver the goods`",
          deadline: "14",
          modal: "MUST",
          party: "the seller",
        },
      }),
    );
    // The kind keys are siblings of the plain strings, so a runtime that
    // predates them reads a new bundle as it reads an old one. Stripping them
    // models that reader: no answer may depend on them, only the trace text.
    const withoutKinds = JSON.parse(
      JSON.stringify(sale, (k, v) =>
        k === "partyKind" || k === "actionKind" || k === "byKind"
          ? undefined
          : v,
      ),
    );
    eq(
      "deontic: the kind keys are absent from the model of an older runtime",
      JSON.stringify(withoutKinds).includes("Kind"),
      false,
    );
    const streams = [
      [],
      [{ party: "the seller", action: "deliver the goods", at: 5 }],
      [{ party: "the seller", action: "deliver the goods", at: 20 }],
      [
        { party: "the seller", action: "deliver the goods", at: 5 },
        { party: "the buyer", action: "pay the invoice", at: 20 },
      ],
    ];
    streams.forEach((events, i) =>
      eq(
        "deontic: an older runtime reading a new bundle answers the same, stream " +
          i,
        JSON.stringify(runDeontic(withoutKinds, 0, events, {}, null)),
        JSON.stringify(runDeontic(sale, 0, events, {}, null)),
      ),
    );
  }

  // Blocker 1 — out-of-order events must NOT be sorted. deliver@20 precedes
  // deliver@5; the first event (20) is already past the WITHIN-14 deadline, so
  // the seller obligation lapses to its explicit LEST BREACH.
  jeq(
    "deontic: out-of-order events replay in submission order → BREACH",
    runDeontic(
      sale,
      0,
      [
        { party: "the seller", action: "deliver the goods", at: 20 },
        { party: "the seller", action: "deliver the goods", at: 5 },
      ],
      {},
      null,
    ),
    {
      BREACH: {
        anchor: 0,
        detail: null,
        failures: [{ detail: null, party: null, reason: "explicit" }],
        parties: [],
        party: null,
        reason: "explicit",
      },
    },
  );
  // Control: the same multiset in ascending order fulfils the first leg and
  // leaves a residual buyer obligation — proving order is the sole driver.
  eq(
    "deontic: ascending order does NOT breach the seller leg",
    !!runDeontic(
      sale,
      0,
      [
        { party: "the seller", action: "deliver the goods", at: 5 },
        { party: "the seller", action: "deliver the goods", at: 20 },
      ],
      {},
      null,
    ).OBLIGATION,
    true,
  );

  // Blocker 2a — clause-less explicit LEST BREACH serializes as a structured
  // object, never the bare string "BREACH".
  jeq(
    "deontic: clause-less LEST BREACH → structured explicit object",
    runDeontic(
      sale,
      0,
      [{ party: "the seller", action: "deliver the goods", at: 15 }],
      {},
      null,
    ),
    {
      BREACH: {
        anchor: 0,
        detail: null,
        failures: [{ detail: null, party: null, reason: "explicit" }],
        parties: [],
        party: null,
        reason: "explicit",
      },
    },
  );

  // Blocker 2a — explicit LEST BREACH BY p BECAUSE r carries party/detail.
  const repay = {
    kind: "OBLIGATION",
    modal: "MUST",
    party: "the borrower",
    action: "repay loan",
    deadline: 30,
    hence: { kind: "FULFILLED" },
    lest: {
      kind: "BREACH",
      by: "the borrower",
      because: '"loan not repaid"',
    },
  };
  jeq(
    "deontic: explicit BREACH BY/BECAUSE → party + detail",
    runDeontic(
      repay,
      0,
      [{ party: "the borrower", action: "repay loan", at: 100 }],
      {},
      null,
    ),
    {
      BREACH: {
        anchor: 0,
        detail: "loan not repaid",
        failures: [
          {
            detail: "loan not repaid",
            party: "the borrower",
            reason: "explicit",
          },
        ],
        parties: ["the borrower"],
        party: "the borrower",
        reason: "explicit",
      },
    },
  );

  // The party of an explicit BREACH BY. The answer prints it plain, as
  // jl4-service does, and the trace's source text prints it as L4: a name is
  // backticked, and the BREACH node's byKind says it is one. Both trace nodes
  // that print the clause read the kind from the contract, not from the answer.
  {
    const rtB = createRuntime();
    rtB.attachMemory(new WebAssembly.Memory({ initial: 1 }));
    const metaOf = (contract) => ({
      name: "the-loan-contract",
      isDeontic: true,
      parameters: { properties: {} },
      paramOrder: [],
      deonticContract: contract,
      traceMeta: { fnName: "`the loan contract`" },
    });
    const lapsing = (by, byKind) => ({
      kind: "OBLIGATION",
      modal: "MUST",
      party: "the borrower",
      partyKind: "name",
      action: "repay loan",
      actionKind: "name",
      deadline: 30,
      hence: { kind: "FULFILLED" },
      lest: {
        kind: "BREACH",
        by,
        ...(byKind ? { byKind } : {}),
        because: '"not repaid"',
      },
    });
    const late = [{ party: "the borrower", action: "repay loan", at: 40 }];
    const answer = (contract) =>
      JSON.stringify(runDeontic(contract, 0, late, {}, null));
    const breachTrace = (contract, meta = metaOf(contract), args = {}) =>
      rtB.invokeFunctionWithReasoning({ exports: {} }, meta, {
        startTime: 0,
        events: late,
        ...args,
      }).reasoning;
    // The clause is the second child of the call node, the third child of the
    // root.
    const clause = (tree) => tree.children[2].children[1].exampleCode[0];
    const breached = lapsing("the borrower", "name");

    const wire = runDeontic(breached, 0, late, {}, null).BREACH;
    eq(
      "deontic: a BREACH BY party is answered plain",
      JSON.stringify([wire.party, wire.parties, wire.failures[0].party]),
      JSON.stringify(["the borrower", ["the borrower"], "the borrower"]),
    );
    const tree = breachTrace(breached);
    eq(
      "deontic trace: the Result text backticks a BREACH BY name",
      tree.explanation[0],
      'Result: DEONTIC BREACHED:\n  BREACH\n  BY `the borrower`\n  BECAUSE "not repaid"',
    );
    eq(
      "deontic trace: the BREACH clause node backticks a BREACH BY name",
      clause(tree),
      'BREACH BY `the borrower` BECAUSE "not repaid"',
    );
    [
      ["Alice", false],
      ["seller_1", false],
      ["ship-it", true],
      ["2nd buyer", true],
    ].forEach(([name, quoted]) => {
      const shown = quoted ? "`" + name + "`" : name;
      const t = breachTrace(lapsing(name, "name"));
      eq(
        "deontic trace: BREACH BY " +
          name +
          (quoted ? " is" : " is not") +
          " backticked, in the Result text and in the clause",
        t.explanation[0].includes("  BY " + shown + "\n") &&
          clause(t) === "BREACH BY " + shown + ' BECAUSE "not repaid"',
        true,
      );
    });
    // Rule source (a party that is not a bare name) carries no byKind and is
    // printed as given, and so is a bundle compiled before the key existed.
    const sourceParty = breachTrace(lapsing("Person OF `the borrower`"));
    eq(
      "deontic trace: a BREACH BY with no byKind is printed as given (Result)",
      sourceParty.explanation[0],
      'Result: DEONTIC BREACHED:\n  BREACH\n  BY Person OF `the borrower`\n  BECAUSE "not repaid"',
    );
    eq(
      "deontic trace: a BREACH BY with no byKind is printed as given (clause)",
      clause(sourceParty),
      'BREACH BY Person OF `the borrower` BECAUSE "not repaid"',
    );
    eq(
      "deontic trace: an older bundle's BREACH BY name is printed as given",
      clause(breachTrace(lapsing("the borrower"))),
      'BREACH BY the borrower BECAUSE "not repaid"',
    );
    eq(
      "deontic: the byKind key never changes the answer",
      answer(lapsing("the borrower")),
      answer(breached),
    );

    // The parameterised synthesizer prints the clause too.
    const paramMeta = {
      ...metaOf(breached),
      paramOrder: ["flag"],
      parameters: { properties: { flag: { type: "boolean" } } },
    };
    const paramTree = JSON.stringify(
      breachTrace(breached, paramMeta, {
        arguments: { flag: true },
        flag: true,
      }),
    );
    eq(
      "deontic trace (parameterised): a BREACH BY name is backticked",
      paramTree.includes("BY `the borrower`"),
      true,
    );
    eq(
      "deontic trace (parameterised): and never printed bare",
      paramTree.includes("BY the borrower"),
      false,
    );
  }

  // Blocker 2b — a MUST with NO LEST that lapses → deadline_missed breach that
  // names the lapsing event's party/action/time and the obligation's deadline.
  const seatbeltMust = {
    kind: "OBLIGATION",
    modal: "MUST",
    party: { param: "driver" },
    action: "wear seatbelt",
    deadline: 1,
    hence: {
      kind: "OBLIGATION",
      modal: "MAY",
      party: { param: "driver" },
      action: "drive",
      deadline: null,
    },
  };
  const driverMeta = {
    parameters: { properties: { driver: { "x-l4-type": "Driver" } } },
  };
  jeq(
    "deontic: MUST lapse without LEST → deadline_missed structured breach",
    runDeontic(
      seatbeltMust,
      0,
      [{ party: { name: "Alice" }, action: "wear seatbelt", at: 2 }],
      { driver: { name: "Alice" } },
      driverMeta,
    ),
    {
      BREACH: {
        anchor: 0,
        deadline: 1,
        // eventAction is the event's own action name, which the reference
        // renders PLAIN (a9caf2f6 replaced prettyLayout with constructorText
        // in Backend.Jl4). Until 2026-10-13 obligationAction on the very same
        // object kept its backticks, because the reference printed it with
        // prettyLayout of an unevaluated Name; it now prints the plain name
        // too, so the two agree and a client can compare them. The schema
        // literal below is what the compiler emits (`patternToDeonticExpr`).
        eventAction: "wear seatbelt",
        eventParty: { Driver: { name: "Alice" } },
        // The blame list (R-T3): one failure, the anchor, carrying the same
        // party/action/deadline as the scalars.
        failures: [
          {
            action: "wear seatbelt",
            deadline: 1,
            party: { Driver: { name: "Alice" } },
            reason: "deadline_missed",
          },
        ],
        // The obligated party: the reference normalises the breach before
        // serializing it, so this is the EVALUATED record, tagged like
        // eventParty — and the array is its singleton, this runtime
        // modelling one obligation at a time.
        obligatedParties: [{ Driver: { name: "Alice" } }],
        obligatedParty: { Driver: { name: "Alice" } },
        obligationAction: "wear seatbelt",
        reason: "deadline_missed",
        timestamp: 2,
      },
    },
  );

  // Blocker 3 — an unexercised MAY (no matching event, no lapse) surfaces the
  // residual OBLIGATION, NOT FULFILLED. Here the MUST is met at t=1 and the
  // HENCE MAY is never exercised; the residual party is the lazy parameter
  // name ("driver"), not the resolved record (matches jl4-service).
  jeq(
    "deontic: unexercised MAY → residual OBLIGATION (not FULFILLED)",
    runDeontic(
      seatbeltMust,
      0,
      [{ party: { name: "Alice" }, action: "wear seatbelt", at: 1 }],
      { driver: { name: "Alice" } },
      driverMeta,
    ),
    {
      OBLIGATION: {
        action: "drive",
        deadline: null,
        modal: "MAY",
        party: "driver",
      },
    },
  );

  // Minor — a residual MUST with ZERO observed events renders the lazy party
  // name and the original WITHIN literal as a string.
  jeq(
    "deontic: residual MUST at zero events → lazy party + string deadline",
    runDeontic(seatbeltMust, 0, [], { driver: { name: "Alice" } }, driverMeta),
    {
      OBLIGATION: {
        action: "wear seatbelt",
        deadline: "1",
        modal: "MUST",
        party: "driver",
      },
    },
  );
}

// ---------------------------------------------------------------------------
// TDD (expected-fail): bold deontic claims from the docs, not yet realized.
// These encode jl4-core's prohibition semantics (EvaluateLazy/Machine.hs) and
// go RED today because QW2 refuses MUSTNOT loudly. When correct prohibition
// support lands they XPASS — at which point promote them to `eq` and delete
// the "MUSTNOT refused" guard test above. Tracked in
// specs/todo/mlir-parity-fixes.md (deontic semantics, full fix).
// ---------------------------------------------------------------------------
{
  const prohibition = {
    kind: "OBLIGATION",
    modal: "MUSTNOT",
    party: "driver",
    action: "speed",
    deadline: 14,
  };
  // Machine.hs:1038-1042 — the prohibited action performed before the deadline
  // is a VIOLATION → LEST, or immediate BREACH when there is no LEST clause;
  // never FULFILLED (the inversion QW2 currently guards against by refusing).
  xfail(
    "deontic: MUSTNOT + prohibited act before deadline → BREACH (not FULFILLED)",
    () => {
      const r = runDeontic(
        prohibition,
        0,
        [{ party: "driver", action: "speed", at: 1 }],
        {},
        null,
      );
      return r !== "FULFILLED" && !(r && r.OBLIGATION);
    },
  );
  // Machine.hs:983-986 — deadline passes with the prohibited action never taken:
  // the prohibition was RESPECTED → HENCE, defaulting to FULFILLED.
  xfail(
    "deontic: MUSTNOT respected (no prohibited act by deadline) → FULFILLED",
    () => runDeontic(prohibition, 0, [], {}, null) === "FULFILLED",
  );
}

// ---- A required input that is missing or null is refused, as jl4-service
//      refuses it, not marshalled as 0 (UNKNOWN-EVALUATION-SPEC §8 step 3) ----
{
  const rtm = createRuntime();
  rtm.attachMemory(new WebAssembly.Memory({ initial: 4 }));
  const calls = [];
  // A stand-in for a compiled `x AND y`, with and without its trace export,
  // and for a function of `x` and a MAYBE `m`.
  const body = (x, y) => {
    calls.push([x, y]);
    return x && y ? 1 : 0;
  };
  const instance = {
    exports: {
      both: body,
      both$trace: body,
      maybeOne: (x) => {
        calls.push([x]);
        return x ? 1 : 0;
      },
    },
  };
  const both = {
    wasmSymbol: "both",
    parameters: {
      properties: { x: { type: "boolean" }, y: { type: "boolean" } },
      required: ["x", "y"],
      type: "object",
    },
    paramOrder: ["x", "y"],
    returnType: "BOOLEAN",
    returnSchema: { type: "boolean" },
  };
  eq(
    "inputs: all supplied answers",
    rtm.invokeFunction(instance, both, { x: true, y: true }),
    true,
  );
  for (const [label, args, missing] of [
    ["y left out", { x: true }, "y"],
    ["y null", { x: true, y: null }, "y"],
    ["both left out, the first named", {}, "x"],
  ]) {
    throws(
      "inputs: refuses " + label,
      () => rtm.invokeFunction(instance, both, args),
      (e) => e instanceof MissingInputError && e.parameter === missing,
    );
    throws(
      "inputs: refuses " + label + ", with reasoning",
      () => rtm.invokeFunctionWithReasoning(instance, both, args),
      (e) => e instanceof MissingInputError && e.parameter === missing,
    );
  }
  eq("inputs: refused before the wasm body runs", calls.length, 1);
  const maybeOne = {
    wasmSymbol: "maybeOne",
    parameters: {
      properties: { x: { type: "boolean" }, m: { type: "number" } },
      required: ["x"],
      type: "object",
    },
    paramOrder: ["x", "m"],
    returnType: "BOOLEAN",
    returnSchema: { type: "boolean" },
  };
  eq(
    "inputs: a MAYBE input may be left out",
    rtm.invokeFunction(instance, maybeOne, { x: true }),
    true,
  );
  // A record input with a required field left out or null, and a list input
  // with a null element, are refused too, naming the input.
  const person = {
    type: "object",
    properties: {
      age: { type: "number" },
      adult: { type: "boolean" },
      nickname: { type: "string" },
    },
    propertyOrder: ["age", "adult", "nickname"],
    required: ["age", "adult"],
  };
  const ofAge = {
    wasmSymbol: "maybeOne",
    parameters: {
      properties: {
        p: person,
        xs: { type: "array", items: { type: "number" } },
      },
      required: ["p", "xs"],
      type: "object",
    },
    paramOrder: ["p", "xs"],
    returnType: "BOOLEAN",
    returnSchema: { type: "boolean" },
  };
  eq(
    "inputs: a record with its required fields answers, a MAYBE field left out",
    rtm.invokeFunction(instance, ofAge, {
      p: { age: 20, adult: true },
      xs: [1],
    }),
    true,
  );
  for (const [label, args] of [
    ["a record's field left out", { p: { age: 20 }, xs: [1] }],
    ["a record's field null", { p: { age: 20, adult: null }, xs: [1] }],
  ]) {
    throws(
      "inputs: refuses " + label,
      () => rtm.invokeFunction(instance, ofAge, args),
      (e) => e instanceof MissingInputError && e.parameter === "p",
    );
  }
  throws(
    "inputs: refuses a list with a null element",
    () =>
      rtm.invokeFunction(instance, ofAge, {
        p: { age: 20, adult: true },
        xs: [1, null],
      }),
    (e) => e instanceof MissingInputError && e.parameter === "xs",
  );
  const refused = evaluationErrorResponse(new MissingInputError("y"));
  eq("inputs: refused with a 422", refused.status, 422);
  eq(
    "inputs: with jl4-service's own body",
    refused.body,
    '{"contents":{"contents":"Parameter \'y\': missing required parameter","tag":"InterpreterError"},"report":"default","tag":"Error"}',
  );
  eq("inputs: which does not respawn the worker", refused.fatal, false);
}

// --- What stands inside a record or a list is stored as compiled code reads it
{
  const rts = createRuntime();
  const mem = new WebAssembly.Memory({ initial: 4 });
  rts.attachMemory(mem);
  const f64At = (boxed, i) =>
    new DataView(mem.buffer).getFloat64(Number(rts.f64ToU64(boxed)) + i, true);
  const hue = { type: "string", enum: ["red", "amber"] };
  const fields = {
    day: { type: "string", format: "date" },
    hour: { type: "string", format: "time" },
    yes: { type: "boolean" },
    hue,
  };
  const same = {
    supported: true,
    returnType: "BOOLEAN",
    returnSchema: { kind: "scalar", type: "BOOLEAN" },
    paramOrder: ["p", "days", "hues", "day", "hour"],
    parameters: {
      properties: {
        p: { type: "object", properties: fields },
        days: { type: "array", items: fields.day },
        hues: { type: "array", items: hue },
        day: fields.day,
        hour: fields.hour,
      },
    },
    wasmSymbol: "same",
  };
  let seen;
  const instance = {
    exports: {
      memory: mem,
      same: (p, days, hues, day, hour) => {
        seen = {
          "a DATE in a record": f64At(p, 0) === day,
          "a TIME in a record": f64At(p, 8) === hour,
          "a BOOLEAN in a record": f64At(p, 16) === 1,
          "a choice in a record": f64At(p, 24) === 1,
          "a DATE in a list": f64At(days, 0) === day,
          "a choice in a list": f64At(hues, 0) === 1,
        };
        return 1;
      },
    },
  };
  const args = {
    p: { day: "2026-01-05", hour: "10:00:00", yes: true, hue: "amber" },
    days: ["2026-01-05"],
    hues: ["amber"],
    day: "2026-01-05",
    hour: "10:00:00",
  };
  rts.invokeFunction(instance, same, args);
  for (const [what, ok] of Object.entries(seen))
    eq("inputs: " + what + " is the same value as one alone", ok, true);
  throws(
    "inputs: refuses what is none of the choices",
    () => rts.invokeFunction(instance, same, { ...args, hues: ["purple"] }),
    (e) =>
      e instanceof ChoiceInputError &&
      e.message === "Parameter 'hues': \"purple\" is not one of red, amber",
  );
  throws(
    "a value that no branch of a CONSIDER fits is an error",
    () => rts.makeImports().env.__l4_no_branch(),
    (e) => /no branch for it/.test(e.message),
  );
}

// --- Where a deadline that passed leads, and from when it counts -----------
// The same table as the core evaluator (L4.EvaluateLazy.Machine, Contract5),
// for a permission and a duty: a permission not used goes to LEST (default
// FULFILLED), a duty to LEST (default BREACH), and the rule that follows counts
// from the missed deadline, with the event that showed it had passed offered to
// that rule. A prohibition is refused (above), so it has no case here. Each
// verdict here is the one `l4 run` gives for the same #TRACE.
{
  const rule = (modal, action, deadline, hence, lest) => ({
    kind: "OBLIGATION",
    modal,
    party: "Alice",
    partyKind: "name",
    action,
    actionKind: "name",
    deadline,
    ...(hence ? { hence } : {}),
    ...(lest ? { lest } : {}),
  });
  const breach = { kind: "BREACH", by: null, because: null };
  // A breach is an object that names its failures; only that it is one is
  // pinned here.
  const verdict = (contract, events) => {
    const value = runDeontic(contract, 0, events, {}, null);
    return JSON.stringify(
      value !== null && typeof value === "object" && "BREACH" in value
        ? "BREACH"
        : value,
    );
  };
  const at = (party, action, t) => ({ party, action, at: t });
  const FULFILLED = JSON.stringify("FULFILLED");
  const BREACH = JSON.stringify("BREACH");

  const grace = rule(
    "MUST",
    "pay",
    30,
    null,
    rule("MUST", "pay", 14, null, breach),
  );
  eq(
    "deadline: a LEST counts from the missed deadline, so a payment on day 40 is inside its 14 days",
    verdict(grace, [at("Alice", "pay", 40)]),
    FULFILLED,
  );
  eq(
    "deadline: and one on day 50 is after them",
    verdict(grace, [at("Alice", "pay", 50)]),
    BREACH,
  );
  eq(
    "deadline: WITHIN 30 LEST (WITHIN 100) is due at 130, not 100",
    verdict(rule("MUST", "pay", 30, null, rule("MUST", "pay", 100)), [
      at("Alice", "pay", 120),
    ]),
    FULFILLED,
  );
  eq(
    "deadline: a permission not used, with no LEST, is FULFILLED",
    verdict(rule("MAY", "exercise", 5), [at("Bob", "ping", 10)]),
    FULFILLED,
  );
  // A permission whose window has not closed is still waiting, as `l4 run`
  // leaves it: `PARTY Alice MAY exercise WITHIN 5` with no event answers the
  // rule itself, and with an unrelated event at 2, the rule with 3 left.
  const openMay = (deadline) =>
    JSON.stringify({
      OBLIGATION: {
        action: "exercise",
        deadline,
        modal: "MAY",
        party: "Alice",
      },
    });
  eq(
    "deadline: a permission with no event yet is still waiting, not FULFILLED",
    verdict(rule("MAY", "exercise", 5), []),
    openMay("5"),
  );
  eq(
    "deadline: a permission whose window is still open after an event is still waiting",
    verdict(rule("MAY", "exercise", 5), [at("Bob", "ping", 2)]),
    openMay(3),
  );
  eq(
    "deadline: a permission still open does not take its HENCE",
    verdict(rule("MAY", "exercise", 5, rule("MUST", "pay", 3)), [
      at("Bob", "ping", 2),
    ]),
    openMay(3),
  );
  eq(
    "deadline: a permission not used takes its LEST",
    verdict(rule("MAY", "exercise", 5, null, breach), [at("Bob", "ping", 10)]),
    BREACH,
  );
  const optionThenPay = rule("MAY", "exercise", 5, rule("MUST", "pay", 3));
  eq(
    "deadline: a permission not used does not take its HENCE",
    verdict(optionThenPay, [at("Bob", "ping", 10)]),
    FULFILLED,
  );
  eq(
    "deadline: a permission used takes its HENCE",
    verdict(optionThenPay, [at("Alice", "exercise", 2), at("Alice", "pay", 4)]),
    FULFILLED,
  );
}

// --- A function the schema marks "supported": false is not run ------------
// The schema marks a function unsupported when this backend would compute a
// wrong answer for it (a REFUSE it lowers to a number, a lambda it cannot
// compile). Both entry points decline it before touching the instance, and
// the error names the function and the schema's reason and sends the caller
// to jl4-service, so that a caller can tell a decline from a crash.
{
  const rtU = createRuntime();
  rtU.attachMemory(new WebAssembly.Memory({ initial: 1 }));
  const calls = [];
  // Any export the runtime looks up records the call and answers 1.
  const instance = {
    exports: new Proxy(
      {},
      {
        get: (_target, sym) => () => {
          calls.push(String(sym));
          return 1;
        },
      },
    ),
  };
  const reason = "REFUSE is not supported by the WASM backend";
  const plain = {
    name: "eligible",
    wasmSymbol: "eligible",
    supported: false,
    unsupportedReason: reason,
    parameters: { properties: { age: { type: "number" } }, required: ["age"] },
    paramOrder: ["age"],
    returnType: "BOOLEAN",
  };
  const deontic = {
    ...plain,
    name: "the-sale-contract",
    isDeontic: true,
    parameters: { properties: {} },
    paramOrder: [],
    deonticContract: { kind: "FULFILLED" },
  };
  const declined = (label, meta, call) => {
    let err = null;
    try {
      call();
    } catch (e) {
      err = e;
    }
    eq(
      `unsupported (${label}): declined`,
      err && err.name,
      "UnsupportedFunctionError",
    );
    eq(
      `unsupported (${label}): the error names the schema's reason`,
      !!(err && String(err.message).includes(reason)),
      true,
    );
    eq(
      `unsupported (${label}): the message`,
      err && err.message,
      meta.name +
        " is not evaluated by the WASM backend: " +
        reason +
        ". Evaluate it with jl4-service.",
    );
  };
  declined("invokeFunction", plain, () =>
    rtU.invokeFunction(instance, plain, { age: 30 }),
  );
  declined("invokeFunctionWithReasoning", plain, () =>
    rtU.invokeFunctionWithReasoning(instance, plain, { age: 30 }),
  );
  declined("deontic, invokeFunction", deontic, () =>
    rtU.invokeFunction(instance, deontic, { startTime: 0, events: [] }),
  );
  declined("deontic, invokeFunctionWithReasoning", deontic, () =>
    rtU.invokeFunctionWithReasoning(instance, deontic, {
      startTime: 0,
      events: [],
    }),
  );
  eq("unsupported: nothing reached the instance", calls.join(","), "");

  // Positive control: the same function marked supported does reach it.
  calls.length = 0;
  rtU.invokeFunction(instance, { ...plain, supported: true }, { age: 30 });
  eq("supported: the call reaches the instance", calls.join(","), "eligible");
  // The HTTP wrapper answers the decline 501, and the worker's state is
  // untouched, so it does not respawn ('evaluationErrorResponse').
  const notRun = evaluationErrorResponse(new UnsupportedFunctionError(plain));
  eq("unsupported: answered 501", notRun.status, 501);
  eq("unsupported: which does not respawn the worker", notRun.fatal, false);
}

// A DATETIME answer is RFC 3339 in UTC, the text jl4-service answers with
// (card W1, option B): 18:30 in Singapore is 10:30Z. As jl4-service's
// iso8601Show does, it keeps a fraction of a second, without trailing zeros,
// and writes a year of at least four digits, with a sign below 0.
{
  const sgDt = env.__l4_datetime_from_dtz(
    env.__l4_date_from_dmy(num("31"), num("1"), num("2026")),
    env.__l4_time_from_hms(num("18"), num("30"), num("0")),
    box("Asia/Singapore"),
  );
  eq(
    "DATETIME answer is RFC 3339 in UTC",
    rt.unmarshalScalar(sgDt, "DATETIME"),
    "2026-01-31T10:30:00Z",
  );
  const utcDt = (day, month, year, seconds, hour = "10", minute = "30") =>
    env.__l4_datetime_from_dtz(
      env.__l4_date_from_dmy(num(day), num(month), num(year)),
      env.__l4_time_from_hms(num(hour), num(minute), num(seconds)),
      box("UTC"),
    );
  // Far from 1970 a fraction, and from about the year 20240 a whole second,
  // came out a microsecond or more off when the whole instant was rounded.
  for (const [day, month, year, hour, minute, seconds, want] of [
    ["15", "3", "2106", "10", "30", "30.1", "2106-03-15T10:30:30.1Z"],
    ["15", "3", "20240", "10", "30", "1", "20240-03-15T10:30:01Z"],
    ["15", "3", "-16300", "10", "30", "1", "-16300-03-15T10:30:01Z"],
    ["31", "12", "2026", "23", "59", "59.9999996", "2027-01-01T00:00:00Z"],
  ]) {
    eq(
      `DATETIME answer, ${year}-${month}-${day} ${hour}:${minute}:${seconds}`,
      rt.unmarshalScalar(
        utcDt(day, month, year, seconds, hour, minute),
        "DATETIME",
      ),
      want,
    );
  }
  for (const [year, seconds, want] of [
    ["2026", "30.5", "2026-01-31T10:30:30.5Z"],
    ["2026", "30.1", "2026-01-31T10:30:30.1Z"],
    ["2026", "59.999999", "2026-01-31T10:30:59.999999Z"],
    ["2026", "0.000001", "2026-01-31T10:30:00.000001Z"],
    ["99", "0", "0099-01-31T10:30:00Z"],
    ["0", "0", "0000-01-31T10:30:00Z"],
    ["-1", "0", "-0001-01-31T10:30:00Z"],
    ["10000", "0", "10000-01-31T10:30:00Z"],
  ]) {
    eq(
      `DATETIME answer, year ${year}, ${seconds} s`,
      rt.unmarshalScalar(utcDt("31", "1", year, seconds), "DATETIME"),
      want,
    );
  }
}

// The serial number of a TIME is the fraction of the day that has gone by. The
// answers written here are those of `l4 run`.
{
  const same = (name, handle, want) =>
    eq(`${name} is ${want}`, env.__l4_rat_cmp(handle, num(want)), 0);
  const hms = (h, m, s) => env.__l4_time_from_hms(num(h), num(m), num(s));
  const serial = (s) => env.__l4_time_from_serial(num(s));
  for (const [h, m, s, want] of [
    ["12", "0", "0", "0.5"],
    ["0", "0", "0", "0"],
    ["8", "0", "0", "1/3"],
    ["0", "0", "0.1", "1/864000"],
    ["23", "59", "59.123456", "86399123456/86400000000"],
  ])
    same(
      `TIME_SERIAL of ${h}:${m}:${s}`,
      env.__l4_time_serial(hms(h, m, s)),
      want,
    );
  for (const [n, want] of [
    ["0.5", "12:00:00"],
    ["0", "00:00:00"],
    ["1/3", "08:00:00"],
    ["0.999", "23:58:33"],
  ])
    eq(
      `TIME_FROM_SERIAL ${n}`,
      rt.unmarshalScalar(serial(n), "TIME").slice(0, 8),
      want,
    );
  // There and back, both ways.
  for (const [h, m, s] of [
    ["6", "0", "0"],
    ["10", "20", "30.5"],
    ["23", "59", "59.999999"],
  ])
    eq(
      `TIME_FROM_SERIAL (TIME_SERIAL t), t = ${h}:${m}:${s}`,
      env.__l4_time_from_serial(env.__l4_time_serial(hms(h, m, s))),
      hms(h, m, s),
    );
  for (const n of ["0.25", "1/3", "0.999"])
    same(
      `TIME_SERIAL (TIME_FROM_SERIAL ${n})`,
      env.__l4_time_serial(serial(n)),
      n,
    );
  // time.l4: a MINUS b is (TIME_SERIAL a MINUS TIME_SERIAL b) TIMES 86400.
  const minus = (a, b) =>
    env.__l4_rat_mul(
      env.__l4_rat_sub(env.__l4_time_serial(a), env.__l4_time_serial(b)),
      num("86400"),
    );
  for (const [a, b, want] of [
    [["10", "0", "0"], ["9", "0", "0"], "3600"],
    [["9", "0", "0"], ["10", "0", "1"], "-3601"],
    [["23", "59", "59.5"], ["0", "0", "0.25"], "86399.25"],
  ])
    same(
      `${a.join(":")} MINUS ${b.join(":")}, as time.l4 has it`,
      minus(hms(...a), hms(...b)),
      want,
    );
  // The parts of a TIME from a serial number outside the day are what a clock
  // shows, with the whole days taken off.
  for (const [n, h, m, s] of [
    ["1.5", "12", "0", "0"],
    ["1", "0", "0", "0"],
    ["2", "0", "0", "0"],
    ["108", "0", "0", "0"],
    ["-0.25", "18", "0", "0"],
    ["-1", "0", "0", "0"],
    ["0.75", "18", "0", "0"],
  ]) {
    same(`TIME_HOUR (TIME_FROM_SERIAL ${n})`, env.__l4_time_hour(serial(n)), h);
    same(
      `TIME_MINUTE (TIME_FROM_SERIAL ${n})`,
      env.__l4_time_minute(serial(n)),
      m,
    );
    same(
      `TIME_SECOND (TIME_FROM_SERIAL ${n})`,
      env.__l4_time_second(serial(n)),
      s,
    );
  }
  same(
    "TIME_SECOND of 1:00:00.1",
    env.__l4_time_second(hms("1", "0", "0.1")),
    "0.1",
  );
  // 12342.857142857142 seconds: a double does not keep the last of them.
  throws(
    "TIME_FROM_SERIAL (1/7) stops, as its last decimal places would be lost",
    () => serial("1/7"),
    (e) => /more decimal places/.test(e.message),
  );
}

console.log(
  `\n${pass} passed, ${fail} failed, ${xfailPending} xfail (pending), ${xpass} XPASS`,
);
process.exit(fail ? 1 : 0);
