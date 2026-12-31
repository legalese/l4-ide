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
  const readIn = (s, tz) => utcOf(env.__l4_datetime_from_text(box(s), box(tz)));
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

// --- Deontic: a bare party / action name is a plain string plus a kind key --
// The schema carries a bare name and rule source alike as a string and says
// which in the obligation's sibling key partyKind / actionKind ("name"). The
// answer's wire prints the string as it is; the trace's source text backticks a
// tagged name that has a space, so that it stays L4, and prints anything else
// as given.
{
  const sale = {
    kind: "OBLIGATION",
    modal: "MUST",
    party: "the seller",
    partyKind: "name",
    action: "deliver the goods",
    actionKind: "name",
    deadline: 14,
    hence: {
      kind: "OBLIGATION",
      modal: "MUST",
      party: "the buyer",
      partyKind: "name",
      action: "pay the invoice",
      actionKind: "name",
      deadline: 30,
      hence: { kind: "FULFILLED" },
      lest: { kind: "BREACH", by: null, because: null },
    },
    lest: { kind: "BREACH", by: null, because: null },
  };
  const rtD = createRuntime();
  rtD.attachMemory(new WebAssembly.Memory({ initial: 1 }));
  const metaOf = (contract) => ({
    name: "the-sale-contract",
    isDeontic: true,
    parameters: { properties: {} },
    paramOrder: [],
    deonticContract: contract,
    traceMeta: { fnName: "`the sale contract`" },
  });
  const answer = (contract, events) =>
    JSON.stringify(runDeontic(contract, 0, events, {}, null));
  const traced = (contract, events) =>
    rtD.invokeFunctionWithReasoning({ exports: {} }, metaOf(contract), {
      startTime: 0,
      events,
    }).reasoning.explanation[0];
  const delivered = [
    { party: "the seller", action: "deliver the goods", at: 5 },
  ];

  eq(
    "deontic: an obligation names its party and action plain",
    answer(sale, []),
    JSON.stringify({
      OBLIGATION: {
        action: "deliver the goods",
        deadline: "14",
        modal: "MUST",
        party: "the seller",
      },
    }),
  );
  eq(
    "deontic trace: a tagged name with a space is backticked in the source text",
    traced(sale, delivered),
    "Result: PARTY `the buyer`\nMUST `pay the invoice`\nWITHIN 30\nHENCE FULFILLED\nLEST BREACH",
  );

  // Rule source is a string with no kind key and is printed as given.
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
    rtD.invokeFunctionWithReasoning({ exports: {} }, metaOf(contract), {
      startTime: 0,
      events,
    }).reasoning.exampleCode[0];
  [
    ["ship-it", true],
    ["50%", true],
    ["x.y", true],
    ["it's", true],
    ["2nd", true],
    ["2nd buyer", true],
    ["the seller", true],
    ["Alice", false],
    ["seller_1", false],
    ["x2", false],
    ["Zoë", false],
  ].forEach(([name, quoted]) => {
    const shown = quoted ? "`" + name + "`" : name;
    const verb = quoted ? " is" : " is not";
    eq(
      "deontic trace: the name " + name + verb + " backticked",
      traced(named(name), []),
      "Result: PARTY " +
        shown +
        "\nMUST " +
        shown +
        "\nWITHIN 14\nHENCE FULFILLED\nLEST BREACH",
    );
    eq(
      "deontic trace: an event named " + name + verb + " backticked",
      tracedCode(named("Alice"), [
        { party: name, action: name, at: 5 },
      ]).includes("EVENT OF " + shown + ", " + shown + ", 5"),
      true,
    );
  });

  // A bundle compiled before the kind keys existed has none. Its literals are
  // printed as given: never backticked again, never an error.
  const older = {
    kind: "OBLIGATION",
    modal: "MUST",
    party: "`the seller`",
    action: "`deliver the goods`",
    deadline: 14,
    hence: { kind: "FULFILLED" },
    lest: { kind: "BREACH", by: null, because: null },
  };
  eq(
    "deontic trace: a literal with no kind key (older bundle) is printed as given",
    traced(older, []),
    "Result: PARTY `the seller`\nMUST `deliver the goods`\nWITHIN 14\nHENCE FULFILLED\nLEST BREACH",
  );

  // The kind keys are siblings of the plain strings, so a runtime that
  // predates them reads a new bundle as it reads an old one. Stripping them
  // models that reader: no answer may depend on them, only the trace text.
  const withoutKinds = JSON.parse(
    JSON.stringify(sale, (k, v) =>
      k === "partyKind" || k === "actionKind" || k === "byKind" ? undefined : v,
    ),
  );
  eq(
    "deontic: the kind keys are gone from the model of an older runtime",
    JSON.stringify(withoutKinds).includes("Kind"),
    false,
  );
  [
    [],
    delivered,
    [{ party: "the seller", action: "deliver the goods", at: 20 }],
    [
      { party: "the seller", action: "deliver the goods", at: 5 },
      { party: "the buyer", action: "pay the invoice", at: 20 },
    ],
  ].forEach((events, i) =>
    eq(
      "deontic: an older runtime reading a new bundle answers the same, stream " +
        i,
      answer(withoutKinds, events),
      answer(sale, events),
    ),
  );

  // The party of an explicit BREACH BY. The answer prints it plain, as
  // jl4-service does, and the trace's source text prints it as L4: a name is
  // backticked, and the BREACH node's byKind says it is one. Both trace nodes
  // that print the clause read the kind from the contract, not from the answer.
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
  const breachTrace = (contract, meta = metaOf(contract), args = {}) =>
    rtD.invokeFunctionWithReasoning({ exports: {} }, meta, {
      startTime: 0,
      events: late,
      ...args,
    }).reasoning;
  const breached = lapsing("the borrower", "name");
  eq(
    "deontic: a BREACH BY party is answered plain",
    answer(breached, late),
    JSON.stringify({
      BREACH: {
        detail: "not repaid",
        party: "the borrower",
        reason: "explicit",
      },
    }),
  );
  const tree = breachTrace(breached);
  eq(
    "deontic trace: the Result text backticks a BREACH BY name",
    tree.explanation[0],
    'Result: DEONTIC BREACHED:\n  BREACH\n  BY `the borrower`\n  BECAUSE "not repaid"',
  );
  eq(
    "deontic trace: the BREACH clause node backticks a BREACH BY name",
    tree.children[2].children[1].exampleCode[0],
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
        t.children[2].children[1].exampleCode[0] ===
          "BREACH BY " + shown + ' BECAUSE "not repaid"',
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
    sourceParty.children[2].children[1].exampleCode[0],
    'BREACH BY Person OF `the borrower` BECAUSE "not repaid"',
  );
  const olderBreach = breachTrace(lapsing("the borrower"));
  eq(
    "deontic trace: an older bundle's BREACH BY name is printed as given",
    olderBreach.children[2].children[1].exampleCode[0],
    'BREACH BY the borrower BECAUSE "not repaid"',
  );
  eq(
    "deontic: the byKind key never changes the answer",
    answer(lapsing("the borrower"), late),
    answer(breached, late),
  );

  // The parameterised synthesizer prints the clause too.
  const paramMeta = {
    ...metaOf(breached),
    paramOrder: ["flag"],
    parameters: { properties: { flag: { type: "boolean" } } },
  };
  const paramTree = JSON.stringify(
    breachTrace(breached, paramMeta, { arguments: { flag: true }, flag: true }),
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

// --- Where a deadline that passed leads, and from when it counts -----------
// The same table as the core evaluator (L4.EvaluateLazy.Machine, Contract5):
// a kept prohibition goes on to HENCE, a permission not used to LEST
// (default FULFILLED), a duty to LEST (default BREACH), and the rule that
// follows counts from the missed deadline, with the event that showed it had
// passed offered to that rule. Each verdict here is the one `l4 run` gives
// for the same #TRACE.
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
  const verdict = (contract, events) =>
    JSON.stringify(runDeontic(contract, 0, events, {}, null));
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
  eq(
    "deadline: a prohibition kept to its deadline is FULFILLED",
    verdict(rule("MUSTNOT", "smoke", 5), [at("Bob", "ping", 10)]),
    FULFILLED,
  );
  eq(
    "deadline: a prohibition broken is a breach",
    verdict(rule("MUSTNOT", "smoke", 5), [at("Alice", "smoke", 2)]),
    BREACH,
  );
  const keptThenPay = rule("MUSTNOT", "smoke", 5, rule("MUST", "pay", 3));
  eq(
    "deadline: a kept prohibition's HENCE counts from its deadline, and gets the event that showed it",
    verdict(keptThenPay, [at("Alice", "pay", 7)]),
    FULFILLED,
  );
  eq(
    "deadline: so that HENCE is due at 8",
    verdict(keptThenPay, [at("Alice", "pay", 9)]),
    BREACH,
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
}

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
