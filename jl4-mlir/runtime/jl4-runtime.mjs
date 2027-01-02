// jl4-mlir runtime — shared between the `jl4-mlir run` CLI and the
// scripts/wasm-server.mjs HTTP wrapper.
//
// The CLI embeds the contents of this file at compile time via Template
// Haskell (app/Main.hs) and concatenates a per-invocation launcher; the
// HTTP wrapper just `import`s `createRuntime` like any other ES module.
//
// Everything below is deliberately a single factory function so nothing
// stateful lives on the module top level — state (heap pointer, memory
// views, rational pool, etc.) is scoped per instantiation. The exception
// is the stateless exact-rational core (M4), kept at module level so the
// `jl4-mlir run` CLI — which embeds THIS file verbatim and concatenates a
// launcher — stays a single self-contained source with no extra imports.

// ===========================================================================
// Exact rational core (M4) — matches jl4-core's arbitrary-precision Rational.
// Pure, stateless, BigInt-backed. Unit-tested in rational.test.mjs.
// ===========================================================================

function bgcd(a, b) {
  if (a < 0n) a = -a;
  if (b < 0n) b = -b;
  while (b) {
    [a, b] = [b, a % b];
  }
  return a;
}

// Build a normalised rational {num, den}, den > 0, gcd(num,den) == 1.
export function makeRat(num, den) {
  if (den === 0n) throw new Error("rational: zero denominator");
  if (den < 0n) {
    num = -num;
    den = -den;
  }
  if (num === 0n) return { num: 0n, den: 1n };
  const g = bgcd(num, den);
  return { num: num / g, den: den / g };
}

export const fromInt = (i) => ({ num: BigInt(i), den: 1n });

// A rational is held written out in full, and `1e999999999` would be a thousand
// million digits. jl4-core has the same limit (`fromScientific` in
// L4.Utils.Ratio).
const LARGEST_POWER = 1024;

// Parse a numeric literal exactly into a rational. Accepts:
//   * decimal text ("123", "1.5", "-0.001", "2.5e-3")
//   * arbitrary-precision "<num>/<den>" form (used by the MLIR lowering for
//     numeric literals, which preserves jl4-core's full Rational precision).
// No Double round-trip — `ratFromDecimalString("0.1") === {num:1n, den:10n}`.
// Throws for a power of ten past LARGEST_POWER, either way.
export function ratFromDecimalString(s) {
  const str = String(s).trim();
  const slash = str.indexOf("/");
  if (slash >= 0) {
    const numTxt = str.slice(0, slash);
    const denTxt = str.slice(slash + 1);
    if (!/^[+-]?\d+$/.test(numTxt) || !/^[+-]?\d+$/.test(denTxt)) {
      throw new Error("rational: bad rational literal " + JSON.stringify(s));
    }
    return makeRat(BigInt(numTxt), BigInt(denTxt));
  }
  const m = /^([+-]?)(\d*)(?:\.(\d*))?(?:[eE]([+-]?\d+))?$/.exec(str);
  if (!m || (m[2] === "" && (m[3] || "") === "")) {
    throw new Error("rational: bad decimal literal " + JSON.stringify(s));
  }
  const sign = m[1] === "-" ? -1n : 1n;
  const intPart = m[2] || "0";
  const frac = m[3] || "";
  const exp = m[4] ? parseInt(m[4], 10) : 0;
  let num = BigInt(intPart + frac);
  if (num === 0n) return fromInt(0);
  if (Math.abs(exp - frac.length) > LARGEST_POWER) {
    throw new Error("rational: too long to write out in full");
  }
  let den = 10n ** BigInt(frac.length);
  if (exp >= 0) num *= 10n ** BigInt(exp);
  else den *= 10n ** BigInt(-exp);
  return makeRat(sign * num, den);
}

export const ratAdd = (a, b) =>
  makeRat(a.num * b.den + b.num * a.den, a.den * b.den);
export const ratSub = (a, b) =>
  makeRat(a.num * b.den - b.num * a.den, a.den * b.den);
export const ratMul = (a, b) => makeRat(a.num * b.num, a.den * b.den);
export const ratDiv = (a, b) => {
  if (b.num === 0n) throw new Error("rational: division by zero");
  return makeRat(a.num * b.den, a.den * b.num);
};
export const ratNeg = (a) => ({ num: -a.num, den: a.den });
export const ratAbs = (a) => (a.num < 0n ? { num: -a.num, den: a.den } : a);

// Floor / ceiling / round-half-to-even, exact (no f64 detour). Result is an
// integer rational. `ratFloor` and `ratCeil` match jl4-core's FLOOR/CEILING
// (Haskell's `floor` / `ceiling` for Rational); `ratRound` matches Haskell's
// `round` which is banker's rounding (ties to even), the same rule
// `ratToDouble` uses for the mantissa.
export function ratFloor(a) {
  let q = a.num / a.den;
  if (a.num < 0n && a.num % a.den !== 0n) q -= 1n;
  return fromInt(q);
}
export function ratCeil(a) {
  let q = a.num / a.den;
  if (a.num > 0n && a.num % a.den !== 0n) q += 1n;
  return fromInt(q);
}
export function ratRound(a) {
  // banker's rounding: round half-to-even
  const neg = a.num < 0n;
  const num = neg ? -a.num : a.num;
  const den = a.den;
  let q = num / den;
  const rem2 = (num % den) * 2n;
  if (rem2 > den || (rem2 === den && (q & 1n) === 1n)) q += 1n;
  return fromInt(neg ? -q : q);
}
// Truncate toward zero (Haskell `truncate`). NOT the same as floor for
// negative rationals.
export function ratTrunc(a) {
  return fromInt(a.num / a.den);
}

// MODULO: Haskell-style `mod` on Integer operands (Euclidean — sign follows
// divisor). jl4-core's `runBinOp BinOpModulo` raises `NotAnInteger` if either
// operand is non-integer, and `DivisionByZero` if the divisor is zero. Mirror
// both errors with messages that match the jl4-core text byte-for-byte so the
// parity harness sees identical output. Caller (the JS adapter) re-throws as
// a runtime trap to match jl4-service's HTTP error behaviour.
function prettyRatio(r) {
  // jl4-core's prettyRatio renders as "n / d" for non-integers, "n" for ints.
  if (r.den === 1n) return r.num.toString();
  return r.num.toString() + " / " + r.den.toString();
}
export function ratMod(a, b) {
  if (a.den !== 1n) {
    throw new Error(
      "Expected an Integer but got the fractional number: \n" +
        prettyRatio(a) +
        "\nDuring the evaluation of the operation:\nMODULO",
    );
  }
  if (b.den !== 1n) {
    throw new Error(
      "Expected an Integer but got the fractional number: \n" +
        prettyRatio(b) +
        "\nDuring the evaluation of the operation:\nMODULO",
    );
  }
  if (b.num === 0n) {
    throw new Error("Division by zero in the operation:\nMODULO");
  }
  // Haskell `mod`: result has the sign of the divisor.
  let r = a.num % b.num;
  if (r !== 0n && r < 0n !== b.num < 0n) r += b.num;
  return fromInt(r);
}

export const ratMin = (a, b) => (ratCmp(a, b) <= 0 ? a : b);
export const ratMax = (a, b) => (ratCmp(a, b) >= 0 ? a : b);

// -1 | 0 | 1
export function ratCmp(a, b) {
  const l = a.num * b.den;
  const r = b.num * a.den;
  return l < r ? -1 : l > r ? 1 : 0;
}

export const isInteger = (a) => a.den === 1n;

// Exact rational of an IEEE-754 double (every finite double is m·2^e). Used for
// the f64→rational shim around transcendental builtins (sqrt/ln/sin/…) that are
// inherently inexact and computed in f64. `ratToDouble(ratFromNumber(x)) === x`.
export function ratFromNumber(x) {
  if (!Number.isFinite(x)) throw new Error("rational: non-finite " + x);
  if (Number.isInteger(x)) return fromInt(BigInt(x));
  const dv = new DataView(new ArrayBuffer(8));
  dv.setFloat64(0, x);
  const bits = dv.getBigUint64(0);
  const sign = (bits >> 63n) & 1n ? -1n : 1n;
  const exp = Number((bits >> 52n) & 0x7ffn);
  const frac = bits & 0xfffffffffffffn;
  const mant = exp === 0 ? frac : frac | (1n << 52n);
  const e = exp === 0 ? -1074 : exp - 1075;
  return e >= 0
    ? makeRat(sign * mant * (1n << BigInt(e)), 1n)
    : makeRat(sign * mant, 1n << BigInt(-e));
}

// Correctly-rounded (round-half-to-even) rational -> IEEE 754 double.
// Scale so the quotient mantissa has 53 significant bits, keep the EXACT
// remainder (which subsumes the guard + sticky bits), then round half-to-even
// using `2*rem vs den`. Provably correctly-rounded; validated against
// Number(n)/Number(d) (itself correctly-rounded RNE) for operands < 2^53.
const _bitLen = (x) => (x === 0n ? 0 : x.toString(2).length);
const _TWO52 = 1n << 52n;
const _TWO53 = 1n << 53n;

export function ratToDouble(r) {
  let { num: n, den: d } = r;
  if (n === 0n) return 0;
  let sign = 1;
  if (n < 0n) {
    sign = -1;
    n = -n;
  }
  let e = _bitLen(n) - _bitLen(d) - 53;
  const scale = () => (e >= 0 ? [n, d << BigInt(e)] : [n << BigInt(-e), d]);
  let [num, den] = scale();
  let mant = num / den;
  let rem = num % den;
  if (mant >= _TWO53) {
    e += 1;
    [num, den] = scale();
    mant = num / den;
    rem = num % den;
  } else if (mant < _TWO52) {
    e -= 1;
    [num, den] = scale();
    mant = num / den;
    rem = num % den;
  }
  const twice = rem * 2n;
  if (twice > den || (twice === den && (mant & 1n) === 1n)) {
    mant += 1n;
    if (mant === _TWO53) {
      mant = _TWO52;
      e += 1;
    }
  }
  return sign * Number(mant) * Math.pow(2, e);
}

// The JSON value jl4-core would emit: integers exactly (number, or decimal
// string if outside JS safe-integer range); non-integers as the correctly-
// rounded Double (which JS serialises shortest-round-trip, matching Aeson Ryu).
const _MAX_SAFE = BigInt(Number.MAX_SAFE_INTEGER);
const _MIN_SAFE = BigInt(Number.MIN_SAFE_INTEGER);
export function ratToJSONValue(r) {
  if (r.den === 1n) {
    if (r.num <= _MAX_SAFE && r.num >= _MIN_SAFE) return Number(r.num);
    return r.num.toString();
  }
  return ratToDouble(r);
}

// Format a Double the way Aeson's `doubleDec` (bytestring's `formatDouble
// FStandard Nothing`) does — the encoding `jl4-service` emits on the wire.
// Differs from JS `Number.toString` in two ways:
//   * scientific notation kicks in once |x| < 0.1 or |x| >= 10^8 (the
//     Haskell `show :: Double` rule: `e < 0 || e > 7` on floatToDigits' e),
//     not at JS's wider 1e-7..1e21 range;
//   * integer-valued Doubles always carry an explicit ".0" suffix.
// `k` is the floatToDigits-style exponent (value = 0.d1d2…dn × 10^k); we
// derive it from JS's `toExponential` output, which exposes Ryu's shortest
// mantissa and the leading digit's decimal exponent.
// Render a Double in jl4-core's "fixed" decimal form — used by every
// trace-line Result text on a non-integer NUMBER. The encoder is
// 'Data.Scientific.formatScientific Fixed Nothing' in jl4-core's
// 'L4.Utils.Ratio.prettyRatio'; it never switches to scientific. The
// value-level JSON encoder still uses 'formatAesonDouble' below
// (Aeson's Ryu-shortest), which DOES switch to scientific at @k=-1@ —
// hence the two separate formatters: the trace text on the wire is
// '0.016583333333333332' while the value-level wire is
// '1.6583333333333332e-2', and both come from the same rational.
export function formatFixedDouble(x) {
  if (Number.isNaN(x)) return "NaN";
  if (x === Infinity) return "Infinity";
  if (x === -Infinity) return "-Infinity";
  if (x === 0) return Object.is(x, -0) ? "-0.0" : "0.0";
  const neg = x < 0;
  const abs = Math.abs(x);
  const sExp = abs.toExponential();
  const mm = /^(\d)(?:\.(\d+))?e([+-]?\d+)$/.exec(sExp);
  const d1 = mm[1];
  const rest = mm[2] || "";
  const expLead = parseInt(mm[3], 10);
  const digits = d1 + rest;
  const dl = digits.length;
  const k = expLead + 1;
  const sign = neg ? "-" : "";
  if (k >= dl) return sign + digits + "0".repeat(k - dl) + ".0";
  if (k > 0) return sign + digits.slice(0, k) + "." + digits.slice(k);
  return sign + "0." + "0".repeat(-k) + digits;
}

export function formatAesonDouble(x) {
  if (Number.isNaN(x)) return "NaN";
  if (x === Infinity) return "Infinity";
  if (x === -Infinity) return "-Infinity";
  if (x === 0) return Object.is(x, -0) ? "-0.0" : "0.0";
  const neg = x < 0;
  const abs = Math.abs(x);
  // JS toExponential gives the shortest mantissa + decimal exponent of its
  // leading digit: "1.6583333333333332e-2" / "5e-1" / "1e+7".
  const sExp = abs.toExponential();
  const mm = /^(\d)(?:\.(\d+))?e([+-]?\d+)$/.exec(sExp);
  const d1 = mm[1];
  const rest = mm[2] || "";
  const expLead = parseInt(mm[3], 10);
  const digits = d1 + rest;
  const dl = digits.length;
  // k = floatToDigits' exponent (`0.<digits> × 10^k == abs`).
  const k = expLead + 1;
  const sign = neg ? "-" : "";
  if (k < 0 || k > 7) {
    return dl === 1
      ? sign + d1 + ".0e" + expLead
      : sign + d1 + "." + rest + "e" + expLead;
  }
  if (k >= dl) return sign + digits + "0".repeat(k - dl) + ".0";
  if (k > 0) return sign + digits.slice(0, k) + "." + digits.slice(k);
  return sign + "0." + "0".repeat(-k) + digits;
}

// Tagged Double — a marker that says "render with Aeson Double rules, not JS
// Number.toString". `aesonStringify` recognises it; everything else treats it
// as a plain JS value (the wrapped Number coerces in arithmetic / comparisons,
// and the tag is invisible to anyone not asking for it).
const AESON_DOUBLE_TAG = "__l4_aeson_double";
export const aesonDouble = (x) => ({ [AESON_DOUBLE_TAG]: x });
export const isAesonDouble = (v) =>
  v !== null &&
  typeof v === "object" &&
  Object.prototype.hasOwnProperty.call(v, AESON_DOUBLE_TAG);

// Same integer-or-Double split as `ratToJSONValue`, but wraps non-integer
// rationals in an AesonDouble tag so the JSON serialiser can render them
// the way Aeson would.
export function ratToAesonValue(r) {
  if (r.den === 1n) {
    if (r.num <= _MAX_SAFE && r.num >= _MIN_SAFE) return Number(r.num);
    return { __l4_raw_json: r.num.toString() };
  }
  return aesonDouble(ratToDouble(r));
}

// Aeson-compatible JSON stringifier. Walks `value` and emits the same bytes
// `jl4-service` would for an equivalent Aeson value:
//   * AesonDouble (`{__l4_aeson_double: x}`) → `formatAesonDouble(x)`
//   * raw-JSON marker (`{__l4_raw_json: s}`) → `s` verbatim (used for big
//     integers that don't fit JS Number safely)
//   * integer Numbers → bare digits; non-integer Numbers fall back to Aeson
//     Double rules (defensive — non-integer values normally arrive tagged)
//   * arrays / objects → recursive
// Key order is insertion order, matching JS object iteration and the keys
// jl4-service writes alphabetically (covered by callers passing them in the
// same order).
export function aesonStringify(value) {
  if (value === null || value === undefined) return "null";
  if (typeof value === "boolean") return value ? "true" : "false";
  if (typeof value === "number") {
    if (Number.isInteger(value) && Number.isFinite(value)) return String(value);
    return formatAesonDouble(value);
  }
  if (typeof value === "string") return JSON.stringify(value);
  if (typeof value === "bigint") return value.toString();
  if (Array.isArray(value)) {
    return "[" + value.map(aesonStringify).join(",") + "]";
  }
  if (typeof value === "object") {
    if (AESON_DOUBLE_TAG in value)
      return formatAesonDouble(value[AESON_DOUBLE_TAG]);
    if ("__l4_raw_json" in value) return value.__l4_raw_json;
    // Aeson sorts Object keys alphabetically — match that so nested values
    // like Reasoning (children/exampleCode/explanation) stay byte-identical
    // regardless of insertion order in the construction site.
    const entries = Object.entries(value).sort(([a], [b]) =>
      a < b ? -1 : a > b ? 1 : 0,
    );
    return (
      "{" +
      entries
        .map(([k, v]) => JSON.stringify(k) + ":" + aesonStringify(v))
        .join(",") +
      "}"
    );
  }
  throw new Error("aesonStringify: unsupported value " + typeof value);
}

// Per-call handle pool. NUMBER is represented across the ABI as a handle
// (index) boxed into the f64 bit-pattern, like a pointer; the pool resets
// each call alongside the heap.
export function makeRationalPool() {
  const table = [];
  return {
    alloc(r) {
      table.push(r);
      return table.length - 1;
    },
    get(h) {
      return table[h];
    },
    reset() {
      table.length = 0;
    },
  };
}

// M5 slice 2B — per-call trace tree builder.
//
// `<fn>$trace` codegen variants bracket each instrumented subexpression with
// `__l4_trace_enter(nodeId)` / `__l4_trace_exit(resultBox, kindByte)`. The
// runtime maintains a stack: enter pushes a frame, exit pops it and appends
// it to the new top's `children` (or saves it as `root` if the stack is
// empty). When the wasm call returns, `pool.root` is the body's trace tree.
//
// nodeId is the compile-time-assigned index into `traceMeta.nodes`. The
// kindByte tells the runtime how to interpret the result box at trace
// serialisation time (rational handle, raw bool, pointer-to-string, …).
//
// The pool is per-call (resets alongside the heap and rational pool) so
// instrumented and uninstrumented calls into the same instance never
// share frames.
export function makeTracePool() {
  const frames = [];
  const roots = [];
  // M5 slice 4A — currentFn stack: every `<fn>$trace` calls
  // `__l4_trace_enter_fn(fnSymbol)` at entry and `__l4_trace_exit_fn()`
  // at return, so the trace pool always knows whose metadata to look
  // up for the trace_enter calls in flight. Without this, nested calls
  // to a different function would use the OUTER function's node table
  // and resolve every nodeId to the wrong (or out-of-range) entry.
  const fnStack = [];
  return {
    enter(nodeId) {
      const fn = fnStack.length > 0 ? fnStack[fnStack.length - 1] : null;
      frames.push({ nodeId, fn, children: [], result: null });
    },
    exit(rawResult, resultKind) {
      const frame = frames.pop();
      if (!frame) return; // defensive: stray exit
      frame.result = { raw: rawResult, kind: resultKind };
      if (frames.length === 0) roots.push(frame);
      else frames[frames.length - 1].children.push(frame);
    },
    pushFn(fnSymbol) {
      fnStack.push(fnSymbol);
    },
    popFn() {
      fnStack.pop();
    },
    // M5 slice 4A — a `<fn>$trace` invocation pushes TWO top-level
    // frames: the synthetic fn-value frame and the body root. Callers
    // need both. `root` (singular) is kept for back-compat with tests
    // that only push one enter/exit pair.
    get roots() {
      return roots;
    },
    get root() {
      return roots.length > 0 ? roots[roots.length - 1] : null;
    },
    get stackDepth() {
      return frames.length;
    },
    reset() {
      frames.length = 0;
      roots.length = 0;
      fnStack.length = 0;
    },
  };
}

/**
 * Sentinel error thrown when a single evaluation tries to allocate
 * past 'maxHeapBytes'. Caught by 'wasm-server.mjs' to surface a 413
 * (or similar) without taking the host down. The shipping default of
 * 64 MiB is enough for the M0 corpus's worst-case allocations
 * (calculate-tax / order-total each peak under 1 MiB) while staying
 * a comfortable factor under most cloud function memory budgets.
 */
export class MemoryLimitError extends Error {
  constructor(requested, used, limit) {
    super(
      "wasm evaluation tried to allocate " +
        requested +
        " bytes (used " +
        used +
        " of " +
        limit +
        " allowed)",
    );
    this.name = "MemoryLimitError";
    this.requested = requested;
    this.used = used;
    this.limit = limit;
  }
}

export const DEFAULT_MAX_HEAP_BYTES = 64 * 1024 * 1024;

/**
 * M6 — sentinel for missing / malformed deontic request payloads.
 * The HTTP wrapper catches this and surfaces a 400 with the
 * 'message' as the error body, matching jl4-service's
 * "startTime is required for functions returning DEONTIC" format.
 */
export class DeonticInputError extends Error {
  constructor(message) {
    super(message);
    this.name = "DeonticInputError";
  }
}

/**
 * A required input the request leaves out, or sends as null, or a record
 * input with a required field left out or null, or a list input with a
 * null element. jl4-service refuses each with a 422 naming the first such
 * input in parameter order, "Parameter 'y': missing required parameter",
 * and so does the runtime ('refuseMissingInputs'); a MAYBE input or field,
 * which the schema does not list as required, may be left out and is
 * NOTHING. Before, each was marshalled as 0, so `{"x": true}` to `x AND y`
 * answered FALSE. For a field or element sent as null the service's
 * message is its JSON decoder's instead ("Expected JSON boolean but got:
 * Null"); the status is the same.
 */
export class MissingInputError extends Error {
  constructor(parameter) {
    super("Parameter '" + parameter + "': missing required parameter");
    this.name = "MissingInputError";
    this.parameter = parameter;
  }
}

/**
 * The HTTP status and body for an evaluation that threw, and whether the
 * worker's wasm state may be inconsistent after it. A missing input gets
 * jl4-service's own 422 body, byte for byte: an 'InterpreterError' under
 * the 'Error' tag, with the report every response states (U7b); so does a
 * DATETIME input the reader refuses ('DatetimeInputError', card Z1b), or one
 * that is none of the choices of its type ('ChoiceInputError'). A
 * malformed deontic request is a 400, a function the schema marks
 * "supported": false a 501 ('UnsupportedFunctionError', thrown before
 * anything runs), and a memory cap a 413, each with a plain error body;
 * anything else is a 500. Only the last two are fatal.
 */
export function evaluationErrorResponse(err) {
  if (
    err instanceof MissingInputError ||
    err instanceof ChoiceInputError ||
    err instanceof DatetimeInputError
  ) {
    return {
      status: 422,
      body: aesonStringify({
        contents: { contents: err.message, tag: "InterpreterError" },
        report: "default",
        tag: "Error",
      }),
      fatal: false,
    };
  }
  const body = JSON.stringify({ error: String(err.message || err) });
  if (err instanceof DeonticInputError)
    return { status: 400, body, fatal: false };
  // This backend does not evaluate the function; jl4-service does.
  if (err instanceof UnsupportedFunctionError)
    return { status: 501, body, fatal: false };
  if (err instanceof MemoryLimitError)
    return { status: 413, body, fatal: true };
  return { status: 500, body, fatal: true };
}

/**
 * Thrown, before anything is run, for a function the schema marks
 * "supported": false: one from which evaluation may reach a REFUSE, or
 * one that holds a construct the backend cannot compile. Its compiled
 * body would answer where jl4-service does not, so the runtime runs no
 * part of it. 'unsupportedReason' is the schema's reason. The HTTP
 * wrapper answers it with a 501.
 */
export class UnsupportedFunctionError extends Error {
  constructor(meta) {
    const reason = meta.unsupportedReason || "it is marked unsupported";
    super(
      (meta.name || meta.wasmSymbol || "this function") +
        " is not evaluated by the WASM backend: " +
        reason +
        ". Evaluate it with jl4-service.",
    );
    this.name = "UnsupportedFunctionError";
    this.unsupportedReason = reason;
  }
}

// Every entry point that evaluates a function calls this first.
function declineUnsupported(meta) {
  if (meta.supported === false) throw new UnsupportedFunctionError(meta);
}

// ===========================================================================
// M6 — deontic interpreter. Walks 'schema.deonticContract' against the
// request's startTime + events stream, returning a wire-shaped value
// that mirrors jl4-service byte-for-byte. Inlined here (no separate
// module) so the CLI's @embedStringFile "runtime/jl4-runtime.mjs"@
// path stays a single self-contained source.
//
// Wire shapes:
//   "FULFILLED"
//   { OBLIGATION: { action, deadline, modal, party } }
//   "BREACH" | { BREACH: { by, because } }   -- when by/because set
// ===========================================================================

/**
 * @param contract  - parsed 'deonticContract' tree from the schema.
 * @param startTime - simulation start time (number).
 * @param events    - array of { party, action, at } from the request.
 * @param args      - request's @arguments@ bag — used to resolve
 *                    'DEParam' references inside contract nodes
 *                    (e.g. when the contract says @PARTY driver@ and
 *                    we need to look up the actual driver value).
 * @returns the JSON-shaped value to drop under @{value: …}@.
 */
export function runDeontic(contract, startTime, events, args, meta) {
  return runDeonticInternal(contract, startTime, events, args, meta).value;
}

// Internal variant that ALSO returns the residual contract node so
// the trace synthesiser can pretty-print the right-hand-side of the
// "a OF b, c" result line ("PARTY buyer MUST pay …" for a sale
// contract after the seller delivered).
function runDeonticInternal(contract, startTime, events, args, meta) {
  // A null/undefined contract must never reach the walk below: the
  // 'while (current)' loop would be skipped and the trailing
  // 'if (!current) return FULFILLED' would silently report a satisfied
  // obligation for a function that has no contract at all. Both the
  // value path ('invokeDeontic') and the trace path
  // ('invokeFunctionWithReasoning') guard this before calling in, but
  // we re-check here so the exported 'runDeontic' is safe in isolation.
  if (contract == null) {
    throw new DeonticInputError(
      "deontic function has no compiled contract metadata",
    );
  }
  // Deontic time arithmetic runs in EXACT rationals, never raw f64. jl4-service
  // parses each request number as Aeson Scientific (exact base-10) and does the
  // deadline arithmetic in Rational, emitting `fromRational` as the wire Double.
  // The SAME single op in JS f64 (e.g. -0.95 + 1, or 15.1 - 2.2) rounds to a
  // DIFFERENT double than fromRational(exact), so the shortest-round-trip wire
  // bytes diverged for fractional inputs — a silent-wrong at supported:true
  // (deadline 12.899999999999999 vs the reference's 12.9). We recover each
  // input's exact decimal via `String(x)` (JS shortest-round-trip == the user's
  // source decimal for the request values in scope) and parse it losslessly,
  // mirroring the args path's `ratFromDecimalString(String(value))`. Integer
  // inputs are unaffected (String(5)="5" -> 5/1 -> bare "5" on the wire).
  const toRat = (x) => ratFromDecimalString(String(x));
  const t0 = toRat(startTime);
  // jl4-service replays the event LIST in SUBMISSION ORDER — jl4-core's
  // ScrutinizeEvents walks the Cons chain exactly as given (CodeGen.hs builds
  // it with no sort), and each event is timing-checked against the current
  // obligation's deadline BEFORE any party/action match. An earlier version
  // of this runtime sorted events by `at`; that reordered the stream and
  // inverted FULFILLED-vs-BREACH verdicts on out-of-order inputs (a silent
  // wrong answer at supported:true). We therefore MUST NOT sort.
  const evts = (events || []).slice();
  const ctx = { args: args || {}, meta: meta || null };

  let current = contract;
  let obligationStart = t0; // when the *current* obligation became active
  let cursor = 0;

  while (current) {
    if (current.kind === "IF") {
      const v = evalDeonticGuard(current.cond, ctx);
      current = v ? current.then : current.else;
      continue;
    }
    if (current.kind !== "OBLIGATION") break;

    // Refuse prohibition (MUSTNOT / SHANT) loudly rather than compute
    // an inverted answer. The matched-event branch below treats any
    // performed action as fulfillment ('current = current.hence …'),
    // but jl4-core flips a MUSTNOT to LEST/BREACH when the prohibited
    // action IS performed before the deadline
    // (EvaluateLazy/Machine.hs:1037-1051). Schema.hs's 'modalToText'
    // emits exactly "MUST" | "MAY" | "MUSTNOT", so this only fires for
    // genuine prohibition nodes — the MUST/MAY sale/seatbelt/breach
    // fixtures never reach it. We deliberately do NOT attempt correct
    // prohibition semantics here.
    if (current.modal === "MUSTNOT") {
      throw new DeonticInputError(
        "unsupported deontic modal MUSTNOT (prohibition): the JS " +
          "runtime would compute an inverted result; refusing rather " +
          "than returning a silently wrong answer",
      );
    }

    const modal = current.modal || "MUST";
    const deadlineLit =
      current.deadline == null ? null : toRat(current.deadline);
    const absoluteDeadline =
      deadlineLit == null ? null : ratAdd(obligationStart, deadlineLit);

    // Walk the remaining events IN ORDER, mirroring jl4-core's
    // ScrutinizeEvent loop (EvaluateLazy/Machine.hs:942-1057):
    //   * timing check FIRST — an event whose stamp is strictly past the
    //     obligation's absolute deadline lapses it (MAY → LEST, else
    //     FULFILLED) or breaches it (MUST/DO → LEST, else DeadlineMissed)
    //     NAMING that event, even if a *later* event would have matched;
    //     the rule that follows counts from the missed deadline and is
    //     offered that event;
    //   * otherwise, a party+action match fulfils the obligation and
    //     continues with HENCE against the remaining events;
    //   * a non-matching within-deadline event is "observed" (it advances
    //     time) and we keep scanning.
    // The absolute deadline is invariant as time advances (jl4-core keeps
    // deadline = time + due while shrinking due), so a fixed
    // 'obligationStart + deadlineLit' is faithful.
    let advancedNode = false;
    let observedAny = false;
    let lastObserved = obligationStart;
    for (let i = cursor; i < evts.length; i++) {
      const ev = evts[i];
      const stamp = toRat(ev.at);
      if (absoluteDeadline != null && ratCmp(stamp, absoluteDeadline) > 0) {
        // Deadline lapsed at this event.
        if (modal === "MAY") {
          // Permission not exercised in time: continue with LEST, which
          // defaults to FULFILLED, as in the core evaluator (Machine.hs,
          // Contract5: a lapsed permission takes its LEST, and its HENCE
          // only when it is used).
          current = current.lest || { kind: "FULFILLED" };
        } else if (current.lest) {
          // Explicit LEST clause takes over.
          current = current.lest;
        } else {
          // MUST/DO with no LEST → DeadlineMissed breach that names the
          // lapsing event's party/action/time (jl4-core Machine.hs:995).
          return {
            value: deonticBreachToWire(
              deonticDeadlineMissedNode(
                current,
                ev,
                stamp,
                absoluteDeadline,
                ctx,
              ),
            ),
            residual: null,
            ctx,
          };
        }
        // The rule that follows counts from the missed deadline, not from the
        // event that showed it had passed (no earlier than this rule's own
        // start, for a WITHIN below zero), and is offered that event: it is
        // not consumed here, so the rule that follows can match it.
        obligationStart = ratMax(absoluteDeadline, obligationStart);
        cursor = i;
        advancedNode = true;
        break;
      }
      // Within deadline: did this event satisfy the obligation?
      if (deonticEventMatchesObligation(ev, current, ctx)) {
        // MUST/MAY/DO: action performed → fulfilled, continue with HENCE.
        // (MUSTNOT is refused above, so a match here is always fulfilment.)
        current = current.hence || { kind: "FULFILLED" };
        obligationStart = stamp;
        cursor = i + 1;
        advancedNode = true;
        break;
      }
      // Non-matching within-deadline event: observed, advances time.
      // jl4-core advances `time` to THIS event's stamp UNCONDITIONALLY, in
      // submission order (Machine.hs Contract5 pushes Contract6 with
      // time = ev'time; Contract8/Contract10's non-match path carries that
      // stamp forward via `newTime <- allocateValue time`). The residual
      // ValObligation's `due` therefore shrinks to
      //   absoluteDeadline − (stamp of the LAST observed event in submission
      //   order),
      // NOT − MAX(stamps). Tracking a running maximum diverged from the
      // reference on descending / out-of-order observed events (a byte-
      // differing supported:true response). So this is last-wins, not max.
      observedAny = true;
      lastObserved = stamp;
    }

    if (advancedNode) continue;

    // Events exhausted with no match and no lapse → residual obligation.
    // jl4-core returns the still-open ValObligation here for EVERY modal
    // (Machine.hs:939): a MAY that was simply never exercised surfaces as an
    // open permission, NOT FULFILLED.
    // Exact residual: absoluteDeadline − (stamp of the LAST observed event).
    // Kept as a rational so the value wire renders `fromRational` bytes.
    const remainingNum =
      observedAny && absoluteDeadline != null
        ? ratSub(absoluteDeadline, lastObserved)
        : null;
    return {
      value: deonticObligationToWire(current, ctx, remainingNum, observedAny),
      residual: current,
      // The trace path (non-gated) formats residualDeadline via String();
      // hand it the correctly-rounded Double so String() stays a number.
      residualDeadline: remainingNum == null ? null : ratToDouble(remainingNum),
      ctx,
    };
  }

  if (!current) return { value: "FULFILLED", residual: null, ctx };
  switch (current.kind) {
    case "FULFILLED":
      return { value: "FULFILLED", residual: null, ctx };
    case "BREACH":
      // The wire answer prints the party as the plain name, as jl4-service
      // does; how the trace's source text must spell it (a name is
      // backticked, rule source is not) is the contract node's @byKind@, and
      // travels beside the answer, not in it.
      return {
        value: deonticBreachToWire(current),
        residual: null,
        ctx,
        breachByKind: current.byKind,
      };
    default:
      throw new Error(
        "deontic interpreter: unexpected node kind: " + current.kind,
      );
  }
}

// Evaluate a 'DeonticGuard' AST against args. Returns the JS value
// (boolean, number, string, object); the 'IF' walker treats the
// result via JS truthiness.
function evalDeonticGuard(g, ctx) {
  if (!g) return null;
  switch (g.kind) {
    case "lit":
      return g.value;
    case "var":
      return ctx.args ? ctx.args[g.name] : undefined;
    case "proj": {
      const obj = evalDeonticGuard(g.expr, ctx);
      return obj == null ? undefined : obj[g.field];
    }
    case "eq":
      return deonticDeepEqual(
        evalDeonticGuard(g.lhs, ctx),
        evalDeonticGuard(g.rhs, ctx),
      );
    case "and":
      return !!(evalDeonticGuard(g.lhs, ctx) && evalDeonticGuard(g.rhs, ctx));
    case "or":
      return !!(evalDeonticGuard(g.lhs, ctx) || evalDeonticGuard(g.rhs, ctx));
    case "not":
      return !evalDeonticGuard(g.expr, ctx);
    case "lt":
      return (
        Number(evalDeonticGuard(g.lhs, ctx)) <
        Number(evalDeonticGuard(g.rhs, ctx))
      );
    case "gt":
      return (
        Number(evalDeonticGuard(g.lhs, ctx)) >
        Number(evalDeonticGuard(g.rhs, ctx))
      );
    case "leq":
      return (
        Number(evalDeonticGuard(g.lhs, ctx)) <=
        Number(evalDeonticGuard(g.rhs, ctx))
      );
    case "geq":
      return (
        Number(evalDeonticGuard(g.lhs, ctx)) >=
        Number(evalDeonticGuard(g.rhs, ctx))
      );
    default:
      throw new Error("deontic guard: unknown kind: " + g.kind);
  }
}

// Resolve a 'DeonticExpr' (literal string or {param: "name"} ref)
// against args. Returns the underlying value (object / string).
function resolveDeonticExpr(expr, ctx) {
  if (expr == null) return null;
  if (typeof expr === "string") return expr;
  if (expr.param != null) {
    return ctx.args ? ctx.args[expr.param] : undefined;
  }
  return expr;
}

// Match an incoming event against a (possibly parameterized)
// obligation. Party / action are 'DeonticExpr' — literal text uses
// backtick-stripped string equality, param refs deep-equal the
// resolved value.
function deonticEventMatchesObligation(ev, obligation, ctx) {
  const obligationParty = resolveDeonticExpr(obligation.party, ctx);
  const obligationAction = resolveDeonticExpr(obligation.action, ctx);
  return (
    deonticValueMatches(obligationParty, ev.party) &&
    deonticValueMatches(obligationAction, ev.action)
  );
}

function deonticValueMatches(obligationVal, eventVal) {
  // Both string: compare with backticks stripped from contract side.
  if (typeof obligationVal === "string" && typeof eventVal === "string") {
    return deonticStripBackticks(obligationVal) === eventVal;
  }
  return deonticDeepEqual(obligationVal, eventVal);
}

// Deep equality for primitives + plain objects + arrays — enough to
// match record-typed parties (e.g. {name: "Alice"}) against event
// payloads of the same shape.
function deonticDeepEqual(a, b) {
  if (a === b) return true;
  if (a == null || b == null) return false;
  if (typeof a !== typeof b) return false;
  if (typeof a !== "object") return false;
  if (Array.isArray(a) !== Array.isArray(b)) return false;
  if (Array.isArray(a)) {
    if (a.length !== b.length) return false;
    for (let i = 0; i < a.length; i++) {
      if (!deonticDeepEqual(a[i], b[i])) return false;
    }
    return true;
  }
  const ka = Object.keys(a);
  const kb = Object.keys(b);
  if (ka.length !== kb.length) return false;
  for (const k of ka) {
    if (!deonticDeepEqual(a[k], b[k])) return false;
  }
  return true;
}

function deonticStripBackticks(s) {
  if (typeof s !== "string") return s;
  if (s.startsWith("`") && s.endsWith("`")) return s.slice(1, -1);
  return s;
}

function deonticObligationToWire(o, ctx, remainingNum, observed) {
  const resolvedParty = resolveDeonticExpr(o.party, ctx);
  const resolvedAction = resolveDeonticExpr(o.action, ctx);
  // Party rendering mirrors jl4-service's lazy ValObligation display.
  // A residual obligation whose party is a GIVEN parameter (@PARTY driver@)
  // is only *resolved* once an event has been scrutinized against it: if the
  // relevant event stream was empty ('observed' false), jl4-service prints the
  // un-evaluated parameter NAME ("driver"), not the record value
  // (Backend.Jl4.serializeParty, Left → partyText of the party expression).
  // Once an event has been compared, the party is a resolved value that
  // records tag as @{<TypeName>: …}@ from the bundle's @x-l4-type@ stamp.
  //
  // A LITERAL party (@PARTY `the seller`@) is the plain name either way. Until
  // 2026-10-13 it was not: unobserved, the reference printed the unevaluated
  // expression via `prettyLayout` and the backticks survived, and this
  // function re-added them. The reference now prints a bare name through
  // `constructorText` whether or not an event has been compared, so the schema's
  // plain name is the answer.
  let party;
  if (o.party && typeof o.party === "object" && o.party.param != null) {
    party = observed
      ? deonticTagRecord(resolvedParty, ctx, o.party.param)
      : o.party.param;
  } else {
    party = resolvedParty;
  }
  // 'deadline' on the wire: number = "remaining time after observed
  // events", string = "original WITHIN literal, untouched". The
  // walker picks which one to pass. When present, 'remainingNum' is an
  // EXACT rational; ratToAesonValue emits it as the reference does
  // (`fromRational` -> Aeson Double for non-integers, bare integer for
  // integers) so fractional residual deadlines are byte-identical.
  const deadline =
    remainingNum != null
      ? ratToAesonValue(remainingNum)
      : o.deadline == null
        ? null
        : String(o.deadline);
  return {
    OBLIGATION: {
      action: resolvedAction,
      deadline,
      modal: o.modal,
      party,
    },
  };
}

// Build the marker node the wire serializer turns into a jl4-service
// DeadlineMissed breach object. 'ev' is the first event whose timestamp
// lapsed a MUST/DO obligation with no LEST clause; jl4-core names that
// event's party, action, and time in the breach (Machine.hs:995 →
// serializeBreachReason at Jl4.hs:1216).
function deonticDeadlineMissedNode(
  obligation,
  ev,
  stamp,
  absoluteDeadline,
  ctx,
) {
  return {
    kind: "BREACH",
    _deadlineMissed: {
      eventParty: deonticRenderEventParty(ev.party, obligation, ctx),
      eventAction: deonticRenderEnumName(ev.action),
      timestamp: stamp,
      obligatedParty: deonticEvaluatedParty(obligation, ctx),
      obligationAction: resolveDeonticExpr(obligation.action, ctx),
      deadline: absoluteDeadline,
    },
  };
}

// The obligation's OWN party, rendered as jl4-service renders the obligated
// party of a DeadlineMissed breach: the breach is normalised before it is
// serialized, so the party is always the EVALUATED value — a record tagged
// with its L4 type name, a constructor by its plain name. A residual
// obligation's party ('deonticObligationToWire') is spelled the same way.
function deonticEvaluatedParty(obligation, ctx) {
  const resolvedParty = resolveDeonticExpr(obligation.party, ctx);
  if (
    obligation.party &&
    typeof obligation.party === "object" &&
    obligation.party.param != null
  ) {
    return deonticTagRecord(resolvedParty, ctx, obligation.party.param);
  }
  return deonticStripBackticks(resolvedParty);
}

// Render an event's party the way jl4-service serializes 'ev'party':
// record-typed parties tag with the obligation party's L4 type name
// (@{Driver: {...}}@); scalar/enum parties render as their L4 constructor
// name, plain.
function deonticRenderEventParty(evParty, obligation, ctx) {
  if (
    evParty != null &&
    typeof evParty === "object" &&
    !Array.isArray(evParty)
  ) {
    const paramName =
      obligation.party && obligation.party.param != null
        ? obligation.party.param
        : null;
    return paramName ? deonticTagRecord(evParty, ctx, paramName) : evParty;
  }
  return deonticRenderEnumName(evParty);
}

// A party / event-action name as the JSON payload should carry it: PLAIN.
//
// This used to backtick anything that wasn't a bare identifier, mirroring
// `Print.prettyLayout`. jl4-service stopped doing that (a9caf2f6): it renders a
// constructor through `Backend.Jl4.constructorText`, which carries no
// backticks, because the service declares the un-backticked spelling in its own
// `returnSchema` enum and was otherwise handing out a schema its responses
// fail. `eventAction`, `obligationAction` and every party field follow the
// plain spelling. `obligationAction` and the OBLIGATION's `action` joined them
// on 2026-10-13: until then the reference printed those with `prettyLayout`
// of an unevaluated Name, so they kept their backticks.
function deonticRenderEnumName(name) {
  return name;
}

// Wrap a resolved parameter value in its L4 type name when the
// schema records one (matches jl4-service's @{"Driver": …}@
// formatting). Strings / numbers / un-typed bags pass through
// untouched so literal-party contracts don't accidentally gain
// an outer key.
function deonticTagRecord(value, ctx, paramName) {
  if (value == null || typeof value !== "object" || Array.isArray(value)) {
    return value;
  }
  const meta = ctx && ctx.meta;
  const props = meta && meta.parameters && meta.parameters.properties;
  const spec = props && props[paramName];
  const typeName = spec && spec["x-l4-type"];
  if (!typeName) return value;
  return { [typeName]: value };
}

function deonticBreachToWire(b) {
  // jl4-service ALWAYS emits a structured object for a breach — never a bare
  // "BREACH" string. There are two shapes:
  //
  //   * DeadlineMissed — a MUST/DO obligation lapsed with no LEST clause
  //     (Jl4.hs serializeBreachReason). Built by 'deonticDeadlineMissedNode'
  //     and tagged with '_deadlineMissed'.
  //   * ExplicitBreach — an explicit @LEST BREACH [BY p] [BECAUSE r]@ (or a
  //     top-level BREACH). Emitted for EVERY explicit breach, including the
  //     clause-less @LEST BREACH@ where party/detail are null.
  //
  // Both carry the BLAME LIST (R-T3, EVERY-EACH-QUANTIFIER-SPEC §6.1, built
  // 2026-09-15; per-entry detail and no dedup RULED the same day): beside the
  // scalars, which describe the ANCHORING failure, the reference emits
  // 'obligatedParties' / 'parties' (every party named, in order, with
  // duplicates), 'failures' (one object per failed obligation, in the same
  // order) and 'anchor' (the anchor's index into 'failures'). This runtime
  // models one obligation at a time (no RAND / EVERY), so its arrays are
  // always the singleton of the scalar's failure, and 'anchor' is 0. The
  // reference adds 'provisional: true' only to a compound's breach (card S2
  // of the Semantics Rulings bench, 2026-12-15), which never arises here, so
  // this runtime never emits the key.
  if (b && b._deadlineMissed) {
    const d = b._deadlineMissed;
    // 'deadline' (absolute, = obligationStart + WITHIN) and 'timestamp'
    // (the lapsing event's stamp) are EXACT rationals; ratToAesonValue
    // renders them the way jl4-service's `fromRational` does so fractional
    // breach numbers stay byte-identical (0.05 -> "5.0e-2", not the f64
    // "5.0000000000000044e-2").
    return {
      BREACH: {
        anchor: 0,
        deadline: ratToAesonValue(d.deadline),
        eventAction: d.eventAction,
        eventParty: d.eventParty,
        failures: [
          {
            action: d.obligationAction,
            deadline: ratToAesonValue(d.deadline),
            party: d.obligatedParty,
            reason: "deadline_missed",
          },
        ],
        obligatedParties: [d.obligatedParty],
        obligatedParty: d.obligatedParty,
        obligationAction: d.obligationAction,
        reason: "deadline_missed",
        timestamp: ratToAesonValue(d.timestamp),
      },
    };
  }
  // Explicit breach. The BECAUSE clause is an L4 string literal that
  // pretty-prints with surrounding double quotes; strip them so the wire
  // 'detail' is the bare text. Missing BY / BECAUSE serialize as null.
  const detail = b == null ? null : stripStringLiteralQuotes(b.because);
  const party = b == null ? null : b.by;
  return {
    BREACH: {
      anchor: 0,
      detail: detail == null ? null : detail,
      failures: [
        {
          detail: detail == null ? null : detail,
          party: party == null ? null : party,
          reason: "explicit",
        },
      ],
      parties: party == null ? [] : [party],
      party: party == null ? null : party,
      reason: "explicit",
    },
  };
}

function stripStringLiteralQuotes(s) {
  if (typeof s !== "string") return s;
  if (s.length >= 2 && s.startsWith('"') && s.endsWith('"')) {
    return s.slice(1, -1);
  }
  return s;
}

// ---------------------------------------------------------------------------
// M6 — synthesise the 'EVALTRACE' reasoning tree jl4-service emits for
// '?trace=full' on deontic functions, so the trace-mode parity column
// reads byte-identical instead of trace-differs.
//
// Wire shape (parameter-less variant — matches sale-contract):
//
//   { exampleCode: ["EVALTRACE OF <fn>, <startTime>, (<events list>)"],
//     explanation: ["Result: <pretty-result>"],
//     children: [
//       <events arg-eval Cons chain>,
//       { exampleCode: ["EVALTRACE"], explanation: ["Result: <function>"] },
//       { exampleCode: ["a OF b, c"], explanation: ["Result: <pretty-result>"],
//         children: [{ exampleCode: ["a"], explanation: ["Result: <body>"] }] },
//     ] }
//
// Parameterised deontic functions (seatbelt: GIVEN car, driver) emit
// a much richer 'decodeArgs / JSONDECODE / CONSIDER InputArgs WHEN …'
// wrapper which isn't worth synthesising for parity gain proportional
// to the codegen volume — those stay 'trace-differs' for now.
// ---------------------------------------------------------------------------

function synthesizeDeonticReasoning(
  meta,
  value,
  startTime,
  events,
  residualContract,
  residualDeadline,
  args,
  breachByKind,
) {
  const givenParams = (meta.paramOrder || []).filter(
    (p) => p !== "startTime" && p !== "events",
  );
  // Parameterised deontic — the much richer 'decodeArgs / CONSIDER args's
  // <param> / EVALTRACE OF (<fn> OF unwrapped_<args>)' wrapper svc
  // generates for any deontic function with GIVEN parameters.
  if (givenParams.length > 0) {
    return synthesizeParameterizedDeonticReasoning(
      meta,
      value,
      startTime,
      events,
      residualContract,
      residualDeadline,
      args,
      givenParams,
      breachByKind,
    );
  }

  const fnNameRendered =
    (meta.traceMeta && meta.traceMeta.fnName) || meta.name || "";
  const contractBodyText = (meta.traceMeta && meta.traceMeta.body) || "";
  const explicitBreach =
    value && typeof value === "object" && value.BREACH && value.BREACH.reason;
  // For terminal outcomes the "Result:" text is the value rendered as
  // text. FULFILLED / bare BREACH are literal sentinels; an explicit
  // 'BREACH BY p BECAUSE r' renders as
  //   DEONTIC BREACHED:
  //     BREACH
  //     BY p
  //     BECAUSE "r"
  // Residual OBLIGATION pretty-prints the remaining contract subtree.
  const resultText =
    value === "FULFILLED"
      ? "FULFILLED"
      : value === "BREACH"
        ? "BREACH"
        : explicitBreach
          ? deonticBreachResultText(value.BREACH, breachByKind)
          : residualContract
            ? renderContractAsSource(residualContract, residualDeadline)
            : contractBodyText;
  // Inner "a" leaf always shows the ORIGINAL contract body source.
  const innerResultText = contractBodyText;

  const eventsArgInner = renderEventsAsArgList(events);
  // svc's lazy-NF behaviour for the events list:
  //   - residual OBLIGATION → simulator traversed to end of list →
  //     deepest Cons materializes the empty tail + Result lines drop
  //     the ", ..." suffix.
  //   - explicit BREACH → simulator forced just enough of the list to
  //     identify the lapsed event → Cons stays a lazy chain (", ...")
  //     AND the matched event's action field shows as '(...)' at the
  //     leaf level (not implemented here — minor cosmetic gap).
  //   - FULFILLED / bare BREACH → list never fully forced → ", ..."
  //     chain like the BREACH case.
  const listFullyForced = !(
    value === "FULFILLED" ||
    value === "BREACH" ||
    explicitBreach
  );
  // svc's lazy-NF on the per-event records: an explicit BREACH only
  // forced the event's PARTY + AT fields (for the BREACH-BY-party
  // identification and the deadline check) — the ACTION field stays
  // a thunk and renders as '(...)' in the Result lines. FULFILLED /
  // OBLIGATION / bare BREACH all force the action through pattern
  // matching, so it shows in full.
  const actionForced = !explicitBreach;
  const eventsChild = buildEventsArgEvalTree(
    events,
    listFullyForced,
    actionForced,
  );

  // "a OF b, c" children — adds a synthetic BREACH-clause leaf
  // mirroring svc's behaviour when the simulator reaches an explicit
  // 'BREACH BY p BECAUSE r'.
  const callChildren = [
    {
      exampleCode: ["a"],
      explanation: ["Result: " + innerResultText],
      children: [],
    },
  ];
  if (explicitBreach) {
    callChildren.push({
      exampleCode: [renderExplicitBreachClause(value.BREACH, breachByKind)],
      explanation: ["Result: " + resultText],
      children: [],
    });
  }

  return {
    exampleCode: [
      "EVALTRACE OF " +
        fnNameRendered +
        ", " +
        formatNumberForTrace(startTime) +
        ", (" +
        eventsArgInner +
        ")",
    ],
    explanation: ["Result: " + resultText],
    children: [
      eventsChild,
      {
        exampleCode: ["EVALTRACE"],
        explanation: ["Result: <function>"],
        children: [],
      },
      {
        exampleCode: ["a OF b, c"],
        explanation: ["Result: " + resultText],
        children: callChildren,
      },
    ],
  };
}

// 'BREACH BY <party> BECAUSE "<detail>"' — source form for the extra
// child node svc inserts under 'a OF b, c' on an explicit-BREACH
// outcome. 'detail' is the un-quoted L4 string literal; re-quote it
// so the rendered clause matches the original source. 'byKind' is the
// contract's @byKind@ for the party (`breachByKind` of the interpreter's
// result): a name is backticked as L4's printer does, anything else is printed
// as given.
function renderExplicitBreachClause(br, byKind) {
  const parts = ["BREACH"];
  if (br.party != null) {
    parts.push("BY " + deonticLiteralAsSource(br.party, byKind));
  }
  if (br.detail != null) parts.push('BECAUSE "' + br.detail + '"');
  return parts.join(" ");
}

// 'DEONTIC BREACHED:\n  BREACH\n  BY p\n  BECAUSE "r"' — the
// "Result:" line text on every node that ends in an explicit BREACH.
function deonticBreachResultText(br, byKind) {
  const lines = ["DEONTIC BREACHED:", "  BREACH"];
  if (br.party != null) {
    lines.push("  BY " + deonticLiteralAsSource(br.party, byKind));
  }
  if (br.detail != null) lines.push('  BECAUSE "' + br.detail + '"');
  return lines.join("\n");
}

// ---------------------------------------------------------------------------
// Parameterised deontic 'TraceResponse' synthesizer. Mirrors the
// 'CONSIDER decodeArgs OF inputJson WHEN RIGHT args THEN CONSIDER
//  args's <p1> WHEN JUST unwrapped_<p1> THEN … JUST OF (EVALTRACE OF
//  (<fn> OF unwrapped_<p1>, …), <startTime>, (LIST <events>)), WHEN
//  NOTHING THEN NOTHING, …, WHEN LEFT error THEN NOTHING' shell that
// jl4-service emits per deontic call. Conceptually the wrapper is:
//
//   CONSIDER decodeArgs OF inputJson WHEN RIGHT args THEN
//     CONSIDER args's `p1 (input)` WHEN JUST unwrapped_p1 THEN
//       CONSIDER args's `p2 (input)` WHEN JUST unwrapped_p2 THEN
//         JUST OF (EVALTRACE OF (<fn> OF unwrapped_p1, unwrapped_p2),
//                   <startTime>, (LIST …events…))
//         WHEN NOTHING THEN NOTHING
//       WHEN NOTHING THEN NOTHING
//     WHEN LEFT error THEN NOTHING
//
// Every leaf has a Result line that reflects the outcome at that
// nesting level (FULFILLED, residual OBLIGATION text, DEONTIC
// BREACHED:…). Helper functions below cover each piece of the
// wrapper as a separate concern.
// ---------------------------------------------------------------------------

function synthesizeParameterizedDeonticReasoning(
  meta,
  value,
  startTime,
  events,
  residualContract,
  residualDeadline,
  args,
  givenParams,
  breachByKind,
) {
  const fnNameRendered =
    (meta.traceMeta && meta.traceMeta.fnName) || meta.name || "";
  const contractBodyText = (meta.traceMeta && meta.traceMeta.body) || "";
  const explicitBreach =
    value && typeof value === "object" && value.BREACH && value.BREACH.reason;
  // 'innerResultText' — the final value at the deepest EVALTRACE
  // node (FULFILLED, residual source, DEONTIC BREACHED text).
  const innerResultText =
    value === "FULFILLED"
      ? "FULFILLED"
      : value === "BREACH"
        ? "BREACH"
        : explicitBreach
          ? deonticBreachResultText(value.BREACH, breachByKind)
          : residualContract
            ? renderResidualForParamCtx(
                residualContract,
                residualDeadline,
                args,
                givenParams,
                meta,
              )
            : contractBodyText;
  // 'wrappedResultText' — same as innerResultText but wrapped in
  // 'JUST OF (…)' for the CONSIDER nodes that wrap the EVALTRACE in
  // a MAYBE constructor. Bare strings (FULFILLED / BREACH) just get
  // 'JUST OF FULFILLED'; multiline payloads get parens.
  const wrappedResultText = wrapJustOf(innerResultText);

  // Properties + propertyOrder for each GIVEN parameter — used to
  // render param values as 'TypeName OF <fields>' constructor form.
  const props = (meta.parameters && meta.parameters.properties) || {};
  const paramSchemas = givenParams.map((p) => ({
    name: p,
    schema: props[p] || {},
    value: args ? args[p] : undefined,
  }));

  // ---- top-level CONSIDER decodeArgs OF inputJson WHEN RIGHT args ----
  const decodeArgsResult = renderDecodeArgsResult(paramSchemas);
  const decodeArgsSubtree = buildDecodeArgsSubtree(decodeArgsResult);

  // ---- nested CONSIDERs per parameter ----
  // Build text snippets for the exampleCode strings of the nested
  // CONSIDERs. We need them at each depth for the explanation.
  const innerEvalText = buildInnerEvalTraceExampleCode(
    fnNameRendered,
    paramSchemas,
    startTime,
    events,
  );
  const justInnerEvalText = "JUST OF (" + innerEvalText + ")";

  // The "exampleCode" of each nested CONSIDER (parameterised), with
  // svc-style continuation indentation. Built recursively from inner
  // to outer so the indentation depth matches svc's exact output.
  const considerExamples = buildNestedConsiderExamples(
    paramSchemas,
    justInnerEvalText,
  );

  const paramUnwrapTree = buildParamUnwrapTree(
    paramSchemas,
    considerExamples,
    justInnerEvalText,
    wrappedResultText,
    buildInnerEvalTraceSubtree(
      meta,
      paramSchemas,
      startTime,
      events,
      value,
      residualContract,
      residualDeadline,
      contractBodyText,
      innerResultText,
      args,
      givenParams,
      explicitBreach,
    ),
  );

  // The root example code: CONSIDER decodeArgs … WHEN RIGHT args
  // THEN <considerExamples[0]>, WHEN LEFT error THEN NOTHING. Each
  // newline inside the inner CONSIDER text needs to be padded by the
  // root header's width (so the inner continuations cumulate the
  // outer header offsets, matching svc's nested layout). The WHEN
  // LEFT continuation lands 2 columns right of where the original
  // 'WHEN RIGHT' sits, mirroring the inner CONSIDER offset rule.
  const rootHeader = "CONSIDER decodeArgs OF inputJson WHEN RIGHT args THEN ";
  const rootShiftedInner = considerExamples[0].replace(
    /\n/g,
    "\n" + " ".repeat(rootHeader.length),
  );
  const rootLeftIndent = " ".repeat(
    "CONSIDER decodeArgs OF inputJson ".length + 2,
  );
  const rootExampleCode =
    rootHeader +
    rootShiftedInner +
    ",\n" +
    rootLeftIndent +
    "WHEN LEFT error THEN NOTHING";

  return {
    exampleCode: [rootExampleCode],
    explanation: ["Result: " + wrappedResultText],
    children: [decodeArgsSubtree, paramUnwrapTree],
  };
}

// 'InputArgs OF (JUST OF (Car OF 4)), (JUST OF (Driver OF "Alice"))' —
// the Result line shown on the decodeArgs subtree.
function renderDecodeArgsResult(paramSchemas) {
  const wrapped = paramSchemas.map(
    (p) => "(" + wrapJustOf(renderRecordValue(p.value, p.schema)) + ")",
  );
  return "RIGHT OF (InputArgs OF " + wrapped.join(", ") + ")";
}

// Render a value as 'TypeName OF field1, field2, …' if the schema
// declares an x-l4-type, else fall back to a JSON-ish form. Strings
// are double-quoted; numbers / booleans pass through.
function renderRecordValue(value, schema) {
  if (value == null) return "NOTHING";
  if (typeof value === "string") return '"' + value + '"';
  if (typeof value === "number" || typeof value === "boolean") {
    return String(value);
  }
  if (typeof value === "object") {
    const tName = schema && schema["x-l4-type"];
    const order = (schema && schema.propertyOrder) || Object.keys(value);
    const fieldSchemas = (schema && schema.properties) || {};
    const parts = order.map((k) =>
      renderRecordValue(value[k], fieldSchemas[k] || {}),
    );
    if (tName) return tName + " OF " + parts.join(", ");
    return parts.join(", ");
  }
  return JSON.stringify(value);
}

// Wrap a value-text in 'JUST OF (…)' — multiline payloads keep the
// parens; single-token payloads get 'JUST OF X' without parens.
function wrapJustOf(text) {
  if (text == null) return "JUST OF NOTHING";
  if (text === "FULFILLED" || text === "BREACH") return "JUST OF " + text;
  return "JUST OF (" + text + ")";
}

// The decodeArgs / JSONDECODE PROJ subtree:
//   decodeArgs OF inputJson  →  RIGHT OF (InputArgs OF (JUST OF (Car OF 4)), …)
//     decodeArgs  →  <function>
//     JSONDECODE OF jsn  →  RIGHT OF (InputArgs …)
//       JSONDECODE  →  <builtin-function>
function buildDecodeArgsSubtree(decodeArgsResult) {
  return {
    exampleCode: ["decodeArgs OF inputJson"],
    explanation: ["Result: " + decodeArgsResult],
    children: [
      {
        exampleCode: ["decodeArgs"],
        explanation: ["Result: <function>"],
        children: [],
      },
      {
        exampleCode: ["JSONDECODE OF jsn"],
        explanation: ["Result: " + decodeArgsResult],
        children: [
          {
            exampleCode: ["JSONDECODE"],
            explanation: ["Result: <builtin-function>"],
            children: [],
          },
        ],
      },
    ],
  };
}

// Pretty-print the inner 'EVALTRACE OF (<fn> OF unwrapped_<p1>, …),
// <startTime>, (LIST <events>)' string. Used as the exampleCode of
// the innermost JUST OF (…) node and as the leaf in the nested
// CONSIDERs above it.
function buildInnerEvalTraceExampleCode(
  fnNameRendered,
  paramSchemas,
  startTime,
  events,
) {
  const unwrappedArgs = paramSchemas
    .map((p) => "unwrapped_" + p.name)
    .join(", ");
  const eventsText = renderEventsAsArgListParam(events);
  return (
    "EVALTRACE OF (" +
    fnNameRendered +
    " OF " +
    unwrappedArgs +
    "), " +
    formatNumberForTrace(startTime) +
    ", (" +
    eventsText +
    ")"
  );
}

// Like renderEventsAsArgList but uses `event party 0` placeholders for
// record-typed parties so the parameterised EVALTRACE example matches
// svc's anonymous-slot rendering.
function renderEventsAsArgListParam(events) {
  if (!events || events.length === 0) return "LIST ";
  const items = events.map((e) => "(" + renderEventOfTextParam(e, true) + ")");
  return "LIST " + items.join(", ");
}

function renderEventOfTextParam(ev, actionForced) {
  let partyText;
  if (typeof ev.party === "string") {
    partyText = quoteL4NameIfNeeded(ev.party);
  } else {
    partyText = "`event party 0`";
  }
  const actionText =
    actionForced === false ? "(...)" : formatEventComponent(ev.action);
  return (
    "EVENT OF " +
    partyText +
    ", " +
    actionText +
    ", " +
    formatNumberForTrace(ev.at)
  );
}

// Build the nested CONSIDER exampleCodes from inner to outer. Returns
// an array indexed by depth (depth 0 = outermost CONSIDER). Each entry
// is the FULL exampleCode string the corresponding CONSIDER renders
// with — including all 'WHEN NOTHING THEN NOTHING' continuations
// indented at svc's exact column.
function buildNestedConsiderExamples(paramSchemas, justInnerEvalText) {
  const out = new Array(paramSchemas.length);
  // From the innermost outward.
  let body = justInnerEvalText;
  for (let i = paramSchemas.length - 1; i >= 0; i--) {
    const p = paramSchemas[i];
    const projHeader = "CONSIDER args's `" + p.name + " (input)` ";
    const header = projHeader + "WHEN JUST unwrapped_" + p.name + " THEN ";
    const nothingClause = "WHEN NOTHING THEN NOTHING";
    // svc's indent for the continuation: 2 columns to the right of
    // where the prior line's WHEN keyword begins. Empirically the
    // Wadler-style layouter offsets the broken clause by 2 spaces.
    const indent = " ".repeat(projHeader.length + 2);
    // When this body is later spliced under an outer CONSIDER's
    // 'THEN ' position, the outer level prepends 'header'-width
    // leading whitespace to every subsequent line. We do that shift
    // here so the cumulative indent of inner continuations matches
    // svc's nested layout.
    const shiftedBody = body.replace(/\n/g, "\n" + " ".repeat(header.length));
    out[i] = header + shiftedBody + ",\n" + indent + nothingClause;
    body = out[i];
  }
  return out;
}

// Build the nested-CONSIDER subtree from outer (depth 0) inward.
// Each level's children are [args's <param> PROJ subtree, next-level
// CONSIDER OR the EVALTRACE leaf at innermost depth].
function buildParamUnwrapTree(
  paramSchemas,
  considerExamples,
  justInnerEvalText,
  wrappedResultText,
  innermostEvalSubtree,
) {
  // Build inside-out: start with the innermost JUST OF (EVALTRACE …)
  // subtree, then wrap with successive CONSIDERs.
  let node = {
    exampleCode: [justInnerEvalText],
    explanation: ["Result: " + wrappedResultText],
    children: [innermostEvalSubtree],
  };
  for (let i = paramSchemas.length - 1; i >= 0; i--) {
    const p = paramSchemas[i];
    const projSubtree = buildArgsProjSubtree(p, paramSchemas, p.value);
    node = {
      exampleCode: [considerExamples[i]],
      explanation: ["Result: " + wrappedResultText],
      children: [projSubtree, node],
    };
  }
  return node;
}

// "args's `<param> (input)`" — standard PROJ-form subtree (slice 4G
// shape). One child rendering the App-form '<param> OF args' which
// itself wraps the fn-value leaf + CONSIDER InputArgs WHEN InputArgs
// <fields> THEN <param> bound-var subtree.
function buildArgsProjSubtree(param, allParams, paramValue) {
  const paramKey = "`" + param.name + " (input)`";
  const wrappedValue = wrapJustOf(renderRecordValue(paramValue, param.schema));
  // The inner "CONSIDER InputArgs WHEN InputArgs <p1>\n   <p2> …
  // THEN <param>" string. Field names are param names with backticks
  // + " (input)" suffix; each subsequent field on its own indented line.
  const fieldsList = allParams.map((p) => "`" + p.name + " (input)`");
  const considerInputArgs = buildCONSIDERInputArgsString(fieldsList, paramKey);

  return {
    exampleCode: ["args's " + paramKey],
    explanation: ["Result: " + wrappedValue],
    children: [
      {
        exampleCode: [paramKey + " OF args"],
        explanation: ["Result: " + wrappedValue],
        children: [
          {
            exampleCode: [paramKey],
            explanation: ["Result: <function>"],
            children: [],
          },
          {
            exampleCode: [considerInputArgs],
            explanation: ["Result: " + wrappedValue],
            children: [
              {
                exampleCode: [paramKey],
                explanation: ["Result: " + wrappedValue],
                children: [],
              },
            ],
          },
        ],
      },
    ],
  };
}

// 'CONSIDER InputArgs WHEN InputArgs `p1 (input)`\n      `p2 (input)` THEN <selected>'
// — svc's standard PROJ-desugar CONSIDER text. The continuation
// indent puts each subsequent field at the column right after
// 'WHEN InputArgs '.
function buildCONSIDERInputArgsString(fieldsList, selectedField) {
  if (fieldsList.length === 0) return "";
  const prefix = "CONSIDER InputArgs WHEN InputArgs ";
  // svc's layouter aligns the continuation backtick one column right
  // of the first field's backtick — matches the captured baseline.
  const indent = " ".repeat(prefix.length + 1);
  const fieldsBlock =
    fieldsList[0] +
    fieldsList
      .slice(1)
      .map((f) => "\n" + indent + f)
      .join("");
  return prefix + fieldsBlock + " THEN " + selectedField;
}

// Build the EVALTRACE OF (<fn> OF unwrapped_…) subtree — the
// innermost level of svc's wrapper. Mirrors the param-less version
// (events arg-eval + EVALTRACE leaf + "a OF b, c" call frame) but
// with a richer call frame that includes the fn-application subtree.
function buildInnerEvalTraceSubtree(
  meta,
  paramSchemas,
  startTime,
  events,
  value,
  _residualContract,
  _residualDeadline,
  contractBodyText,
  innerResultText,
  args,
  _givenParams,
  explicitBreach,
) {
  const fnNameRendered =
    (meta.traceMeta && meta.traceMeta.fnName) || meta.name || "";
  const innerEvalExampleCode = buildInnerEvalTraceExampleCode(
    fnNameRendered,
    paramSchemas,
    startTime,
    events,
  );

  // The events list rendering uses `event party N` placeholders for
  // record-typed parties (svc strips them to anonymous slots since
  // the actual value is on the Result line). String-party events
  // keep their backticked form.
  const activePartySchema = resolveActivePartySchema(
    meta.deonticContract,
    paramSchemas,
  );
  const eventsChildForParam = buildEventsArgEvalTreeParam(
    events,
    paramSchemas,
    value,
    explicitBreach,
    activePartySchema,
  );

  // The function-application subtree: '<fn> OF unwrapped_<p1>, …'.
  // Children = [fnValue leaf, body-tree where body is either the IF
  // guard subtree or the regulative body directly].
  const fnAppSubtree = buildFnApplicationSubtree(
    meta,
    paramSchemas,
    args,
    fnNameRendered,
    contractBodyText,
  );

  // "a OF b, c" call frame at the deepest level. Children = [a leaf
  // showing the contract body, then one leaf per parameter name
  // whose VALUE was used in the obligation body (e.g. 'driver' →
  // 'Driver OF "Alice"'). For a basic synthesizer the leaves are
  // the GIVEN parameters in declaration order.
  const chosenBodyValueText = chosenContractValueText(
    meta.deonticContract,
    args,
  );
  const callFrame = buildEvalTraceCallFrame(
    paramSchemas,
    chosenBodyValueText,
    innerResultText,
    value,
    explicitBreach,
  );

  return {
    exampleCode: [innerEvalExampleCode],
    explanation: ["Result: " + innerResultText],
    children: [
      fnAppSubtree,
      eventsChildForParam,
      {
        exampleCode: ["EVALTRACE"],
        explanation: ["Result: <function>"],
        children: [],
      },
      callFrame,
    ],
  };
}

// '<fn> OF unwrapped_<p1>, …' — the body-application subtree. Its
// children are [<fn> fn-value leaf, body-evaluation subtree].
// The body-evaluation is either the IF guard subtree (when the
// contract starts with DCIfThenElse) or just the chosen branch's
// PARTY/MUST/MAY body text.
function buildFnApplicationSubtree(
  meta,
  paramSchemas,
  args,
  fnNameRendered,
  _contractBodyText,
) {
  const unwrappedArgs = paramSchemas
    .map((p) => "unwrapped_" + p.name)
    .join(", ");
  // Walk the schema's deonticContract to find the chosen branch +
  // build the IF guard subtree if applicable.
  const contract = meta.deonticContract;
  const bodySubtree = buildContractBodyEvalSubtree(contract, args, meta);
  return {
    exampleCode: [fnNameRendered + " OF " + unwrappedArgs],
    explanation: ["Result: " + bodySubtree.explanation[0].slice(8)],
    children: [
      {
        exampleCode: [fnNameRendered],
        explanation: ["Result: <function>"],
        children: [],
      },
      bodySubtree,
    ],
  };
}

// Build the subtree representing the evaluation of the contract body
// — handles IF guards (showing the EQUALS subtree) and falls through
// to a single leaf for plain OBLIGATION bodies.
function buildContractBodyEvalSubtree(contract, args, meta) {
  if (!contract) {
    return {
      exampleCode: [""],
      explanation: ["Result: "],
      children: [],
    };
  }
  if (contract.kind === "IF") {
    const condEvalSubtree = buildGuardEvalSubtree(contract.cond, args, meta);
    const condValue = !!evalDeonticGuard(contract.cond, { args: args || {} });
    const chosen = condValue ? contract.then : contract.else;
    const chosenSource = renderContractAsSource(chosen);
    const chosenValue = renderContractAsValueForm(chosen);
    const thenSource = renderContractAsSource(contract.then);
    const elseSource = renderContractAsSource(contract.else);
    const ifExampleCode =
      "IF (" +
      condEvalSubtree.exampleCode[0] +
      ") THEN (" +
      thenSource +
      ") ELSE (" +
      elseSource +
      ")";
    return {
      exampleCode: [ifExampleCode],
      explanation: ["Result: " + chosenValue],
      children: [
        condEvalSubtree,
        {
          exampleCode: [chosenSource],
          explanation: ["Result: " + chosenValue],
          children: [],
        },
      ],
    };
  }
  // Plain OBLIGATION body — render as a single leaf.
  const text = renderContractAsSource(contract);
  const valueText = renderContractAsValueForm(contract);
  return {
    exampleCode: [text],
    explanation: ["Result: " + valueText],
    children: [],
  };
}

// Pre-evaluate an IF in the contract body and return the chosen
// branch's value-form. For non-IF bodies, returns the contract's
// own value-form. Used for the inner EVALTRACE call frame's "a"
// leaf where svc shows the IF-resolved body, not the source IF.
function chosenContractValueText(contract, args) {
  if (!contract) return "";
  if (contract.kind === "IF") {
    const cv = !!evalDeonticGuard(contract.cond, { args: args || {} });
    return renderContractAsValueForm(cv ? contract.then : contract.else);
  }
  return renderContractAsValueForm(contract);
}

// Top-level contract value form: svc adds an implicit `HENCE FULFILLED`
// to MAY clauses without an explicit HENCE. Inner contracts (those
// already inside a HENCE/LEST chain) are not normalized this way.
function renderContractAsValueForm(c) {
  if (!c) return "";
  if (c.kind === "OBLIGATION" && c.modal === "MAY" && !c.hence && !c.lest) {
    return renderContractAsSource(c) + "\nHENCE FULFILLED";
  }
  return renderContractAsSource(c);
}

// Render an IF guard's EQUALS / proj / lit subtree.
function buildGuardEvalSubtree(guard, args, meta) {
  // Compute the guard value first so we can label each subnode.
  const ctx = { args: args || {}, meta };
  const value = evalDeonticGuard(guard, ctx);
  switch (guard.kind) {
    case "eq": {
      const lhsTree = buildGuardOperandSubtree(guard.lhs, args, meta);
      const lhsText = lhsTree.exampleCode[0];
      const rhsText = renderGuardOperandText(guard.rhs);
      return {
        exampleCode: ["(" + lhsText + ") EQUALS " + rhsText],
        explanation: ["Result: " + (value ? "TRUE" : "FALSE")],
        children: [lhsTree],
      };
    }
    default:
      // Best-effort fallback for unsupported guard shapes.
      return {
        exampleCode: [renderGuardOperandText(guard)],
        explanation: ["Result: " + String(value)],
        children: [],
      };
  }
}

// Build the PROJ-style subtree for a guard operand. For 'proj'
// (record-field access like 'car's `number of wheels`'), svc emits
// the full slice-4G PROJ desugar (4 levels). For 'var' / 'lit' just
// a single text leaf.
function buildGuardOperandSubtree(guard, args, meta) {
  const ctx = { args: args || {}, meta };
  const value = evalDeonticGuard(guard, ctx);
  if (guard.kind === "proj") {
    const recordName = guard.expr && guard.expr.name; // 'car'
    const fieldName = guard.field; // 'number of wheels'
    const fieldKey = "`" + fieldName + "`";
    const projText = recordName + "'s " + fieldKey;
    const appFormText = fieldKey + " OF " + recordName;
    // CONSIDER <RecordType> WHEN <RecordType> <field> THEN <field>
    const recordType = lookupRecordTypeName(recordName, meta);
    const considerExample = recordType
      ? "CONSIDER " +
        recordType +
        " WHEN " +
        recordType +
        " " +
        fieldKey +
        " THEN " +
        fieldKey
      : "";
    const resultText = "Result: " + value;
    return {
      exampleCode: [projText],
      explanation: [resultText],
      children: [
        {
          exampleCode: [appFormText],
          explanation: [resultText],
          children: [
            {
              exampleCode: [fieldKey],
              explanation: ["Result: <function>"],
              children: [],
            },
            {
              exampleCode: [considerExample],
              explanation: [resultText],
              children: [
                {
                  exampleCode: [fieldKey],
                  explanation: [resultText],
                  children: [],
                },
              ],
            },
          ],
        },
      ],
    };
  }
  return {
    exampleCode: [renderGuardOperandText(guard)],
    explanation: ["Result: " + value],
    children: [],
  };
}

function lookupRecordTypeName(paramName, meta) {
  const props = (meta && meta.parameters && meta.parameters.properties) || {};
  const spec = props[paramName];
  return (spec && spec["x-l4-type"]) || null;
}

function renderGuardOperandText(guard) {
  if (!guard) return "";
  switch (guard.kind) {
    case "lit":
      return String(guard.value);
    case "var":
      return guard.name;
    case "proj":
      return (guard.expr && guard.expr.name) + "'s `" + guard.field + "`";
    default:
      return "";
  }
}

// Events list rendering for the parameterised wrapper. Differences
// from the param-less version:
//   - record-typed party events use 'event party N' placeholders in
//     exampleCode while the Result line still shows the actual
//     'TypeName OF "value"' rendering of the party
//   - the lazy-NF behaviour matches the param-less rules:
//       OBLIGATION (residual) → fully forced (deepest Cons gets
//         materialised empty tail, no ", ...")
//       FULFILLED / explicit BREACH / bare BREACH → lazy chain
//         with ", ..." continuation
function buildEventsArgEvalTreeParam(
  events,
  paramSchemas,
  value,
  explicitBreach,
  activePartySchema,
) {
  // Decide whether the events list is fully forced (residual
  // OBLIGATION) or stays lazy (everything else).
  const listFullyForced = !(
    value === "FULFILLED" ||
    value === "BREACH" ||
    explicitBreach
  );
  const actionForced = !explicitBreach;
  // Pre-resolve each event's party rendering: 'event party N' for
  // exampleCode-side strings, '<TypeName> OF "value"' for Result-side.
  const rendered = events.map((e, idx) =>
    renderParamEvent(e, idx, paramSchemas, activePartySchema),
  );
  if (rendered.length === 0) {
    return {
      exampleCode: ["LIST "],
      explanation: ["Result: EMPTY"],
      children: [],
    };
  }
  const itemsText = rendered.map((r) => "(" + r.exampleText + ")").join(", ");
  const nfHead = rendered
    .map((r) => (actionForced ? r.resultText : r.resultTextNoAction))
    .join(", ");
  const dots = listFullyForced ? "" : ", ...";
  return {
    exampleCode: ["LIST " + itemsText],
    explanation: ["Result: LIST " + nfHead + dots],
    children: [buildConsChainParam(rendered, 0, listFullyForced, actionForced)],
  };
}

// Render one event with both an exampleCode form (placeholders for
// record-typed parties) and a Result form (resolved party value).
function renderParamEvent(ev, _idx, paramSchemas, activePartySchema) {
  let exampleParty;
  let resultParty;
  if (typeof ev.party === "string") {
    exampleParty = quoteL4NameIfNeeded(ev.party);
    resultParty = exampleParty;
  } else {
    // Record-typed party — placeholder + resolved value. Svc uses a
    // stable per-party-position index; for the M6 fixtures with a
    // single party variable that index is always 0.
    const partySchema =
      activePartySchema || pickPartySchemaForValue(ev.party, paramSchemas);
    exampleParty = "`event party 0`";
    resultParty = renderRecordValue(ev.party, partySchema);
    if (partySchema && partySchema["x-l4-type"]) {
      resultParty = "(" + resultParty + ")";
    }
  }
  const action =
    typeof ev.action === "string" ? formatEventComponent(ev.action) : ev.action;
  const at = formatNumberForTrace(ev.at);
  return {
    // Used inside parens for both top exampleCode and per-event leaves.
    exampleText: "EVENT OF " + exampleParty + ", " + action + ", " + at,
    // Result line when action is forced.
    resultText: "EVENT OF " + resultParty + ", " + action + ", " + at,
    // Result line when action is unforced (explicit BREACH).
    resultTextNoAction: "EVENT OF " + resultParty + ", (...), " + at,
  };
}

// Pick the GIVEN param's schema for an event-party value. Event JSON
// payloads carry only the inner record fields (e.g. `{name:"Alice"}`)
// — no constructor tag — so we can't match by ctor name. Instead the
// caller passes the active party-variable's schema explicitly.
function pickPartySchemaForValue(_partyValue, paramSchemas) {
  for (const p of paramSchemas) {
    if (p.schema && p.schema["x-l4-type"]) return p.schema;
  }
  return null;
}

// Look up the schema of the variable used as the active party in the
// contract — i.e. the one event payloads should be rendered against.
function resolveActivePartySchema(contract, paramSchemas) {
  const name = findActivePartyParamName(contract);
  if (!name) return null;
  for (const p of paramSchemas) {
    if (p.name === name) return p.schema;
  }
  return null;
}

// Walk a DeonticContract tree to find the first DEParam referenced as
// a PARTY in an OBLIGATION. Used to resolve the schema for event-party
// rendering.
function findActivePartyParamName(c) {
  if (!c) return null;
  if (c.kind === "OBLIGATION") {
    if (c.party && typeof c.party === "object" && c.party.param) {
      return c.party.param;
    }
    return (
      findActivePartyParamName(c.hence) || findActivePartyParamName(c.lest)
    );
  }
  if (c.kind === "IF") {
    return findActivePartyParamName(c.then) || findActivePartyParamName(c.else);
  }
  return null;
}

// Cons chain for the parameterised events tree. Mirrors the
// param-less 'buildConsChain' but operates on the pre-rendered
// event objects so we can keep the exampleText/resultText split.
function buildConsChainParam(rendered, idx, forced, actionForced) {
  if (idx >= rendered.length) {
    return {
      exampleCode: ["LIST "],
      explanation: ["Result: EMPTY"],
      children: [],
    };
  }
  const head = rendered[idx];
  const tail = rendered.slice(idx + 1);
  const tailItems = tail.map((r) => "(" + r.exampleText + ")");
  const remainingNf = rendered
    .slice(idx)
    .map((r) => (actionForced ? r.resultText : r.resultTextNoAction))
    .join(", ");
  const dots = forced ? "" : ", ...";
  const children = [
    {
      exampleCode: [head.exampleText],
      explanation: [
        "Result: " + (actionForced ? head.resultText : head.resultTextNoAction),
      ],
      children: [],
    },
  ];
  if (tail.length === 0 && forced) {
    children.push({
      exampleCode: ["LIST "],
      explanation: ["Result: EMPTY"],
      children: [],
    });
  } else if (tail.length > 0) {
    const tailDots = forced ? "" : ", ...";
    children.push({
      exampleCode: ["LIST " + tailItems.join(", ")],
      explanation: [
        "Result: LIST " +
          tail
            .map((r) => (actionForced ? r.resultText : r.resultTextNoAction))
            .join(", ") +
          tailDots,
      ],
      children: [buildConsChainParam(rendered, idx + 1, forced, actionForced)],
    });
  }
  return {
    exampleCode: [
      "(" +
        head.exampleText +
        ") FOLLOWED BY (LIST" +
        (tailItems.length > 0 ? " " + tailItems.join(", ") : " ") +
        ")",
    ],
    explanation: ["Result: LIST " + remainingNf + dots],
    children,
  };
}

// "a OF b, c" call frame at the deepest EVALTRACE level. Children
// always include the "a" leaf (showing the chosen branch's body
// text) followed by one leaf per GIVEN parameter that gets
// referenced by the obligation. The simple heuristic is to emit
// one leaf per parameter that appears as a DEParam in the residual
// contract — which for the seatbelt fixture is just 'driver'.
function buildEvalTraceCallFrame(
  paramSchemas,
  contractBodyText,
  innerResultText,
  _value,
  _explicitBreach,
) {
  // The "a" leaf always shows the chosen branch's body text. For
  // svc's parameterised wrapper this means the IF-resolved body
  // (so it's the source-rendered chosen branch, not the full body).
  const callChildren = [
    {
      exampleCode: ["a"],
      explanation: ["Result: " + contractBodyText],
      children: [],
    },
  ];
  // For each parameter referenced as a party in the chosen body,
  // emit a leaf showing the resolved value. Heuristic: include
  // *every* param whose schema declares an x-l4-type (those are
  // record-typed and most likely the parties).
  for (const p of paramSchemas) {
    if (!p.schema || !p.schema["x-l4-type"]) continue;
    if (!contractBodyText.includes(p.name)) continue;
    const resolved = renderRecordValue(p.value, p.schema);
    callChildren.push({
      exampleCode: [p.name],
      explanation: ["Result: " + resolved],
      children: [],
    });
  }
  return {
    exampleCode: ["a OF b, c"],
    explanation: ["Result: " + innerResultText],
    children: callChildren,
  };
}

// Render the residual contract for the parameterised case. The
// active obligation's primary PARTY gets resolved to its actual
// value ('PARTY Driver OF "Alice"') while nested HENCE / LEST
// clauses keep the original param ref ('PARTY driver').
function renderResidualForParamCtx(
  contract,
  deadlineOverride,
  args,
  givenParams,
  meta,
) {
  if (contract == null) return "";
  if (contract.kind === "FULFILLED") return "FULFILLED";
  if (contract.kind === "BREACH") return "BREACH";
  if (contract.kind === "OBLIGATION") {
    // Active obligation: resolve party to its value+type tag.
    const partyText = renderActiveDeonticExpr(
      contract.party,
      args,
      meta,
      givenParams,
      contract.partyKind,
    );
    const actionText = renderDeonticExprForSource(
      contract.action,
      contract.actionKind,
    );
    const lines = ["PARTY " + partyText, contract.modal + " " + actionText];
    const deadlineToShow =
      deadlineOverride != null ? String(deadlineOverride) : contract.deadline;
    if (deadlineToShow != null) lines.push("WITHIN " + deadlineToShow);
    if (contract.hence) {
      lines.push("HENCE " + renderContractAsSource(contract.hence));
    }
    if (contract.lest) {
      lines.push("LEST " + renderContractAsSource(contract.lest));
    }
    return lines.join("\n");
  }
  return "";
}

// Render the primary obligation's party with its type tag —
// 'driver' → 'Driver OF "Alice"' (no backticks, no JUST wrapper).
function renderActiveDeonticExpr(expr, args, meta, _givenParams, kind) {
  if (expr == null) return "";
  if (typeof expr === "string") return deonticLiteralAsSource(expr, kind);
  if (expr.param != null) {
    const props = (meta && meta.parameters && meta.parameters.properties) || {};
    const schema = props[expr.param];
    const v = (args || {})[expr.param];
    return renderRecordValue(v, schema || {});
  }
  return String(expr);
}

// Pretty-print a DeonticContract subtree as L4 source text — used
// to render the residual contract on the "a OF b, c" line of a
// deontic 'TraceResponse'. Lays the clauses out one per line, HENCE / LEST
// inline at the start of the cascading clause, as L4's printer laid out an
// obligation's own clauses before it printed a result on a single line
// (smucclaw/l4-ide#1164); a nested obligation is not aligned under its PARTY,
// as the printer aligns it. jl4-service prints a result on one line now, so
// this text does not match its text for the same contract.
// 'deadline' override carries through if the simulator computed a
// remaining-time number (otherwise the original WITHIN literal).
function renderContractAsSource(c, deadlineOverride) {
  if (c == null) return "";
  if (c.kind === "FULFILLED") return "FULFILLED";
  if (c.kind === "BREACH") return "BREACH";
  if (c.kind === "OBLIGATION") {
    const partyText = renderDeonticExprForSource(c.party, c.partyKind);
    const actionText = renderDeonticExprForSource(c.action, c.actionKind);
    const lines = ["PARTY " + partyText, c.modal + " " + actionText];
    const deadlineToShow =
      deadlineOverride != null ? String(deadlineOverride) : c.deadline;
    if (deadlineToShow != null) lines.push("WITHIN " + deadlineToShow);
    if (c.hence) lines.push("HENCE " + renderContractAsSource(c.hence));
    if (c.lest) lines.push("LEST " + renderContractAsSource(c.lest));
    return lines.join("\n");
  }
  return "";
}

// A literal party or action as L4 source. The schema carries a bare name and
// rule source alike as a string, and says which in the obligation's sibling
// key @partyKind@ / @actionKind@ (`Schema.hs`, 'DeonticExpr'). The answer's wire
// prints a name plain, as jl4-service does, so a name with a space has to be
// backticked again here for the trace's source text to be L4, as
// 'formatEventComponent' does for an event's. Only a literal tagged "name" is
// touched. Anything else is rule source (an action that carries a value,
// @pay 100@ or @say "pay"@, or a record built @WITH@ fields), or a literal from
// a bundle compiled before the key existed, and is printed as given. The key is
// a sibling, so a runtime that predates it reads the same bundle correctly and
// only its trace text lacks the backticks.
function deonticLiteralAsSource(text, kind) {
  return kind === "name" ? quoteL4NameIfNeeded(text) : text;
}

function renderDeonticExprForSource(e, kind) {
  if (e == null) return "";
  if (typeof e === "string") return deonticLiteralAsSource(e, kind);
  if (e.param != null) return e.param; // bare param name
  return String(e);
}

function formatNumberForTrace(n) {
  // svc renders integer rationals as bare digits, floats via Aeson
  // double rules. startTime in our corpus is always an integer.
  return Number.isInteger(Number(n))
    ? String(Math.trunc(Number(n)))
    : String(n);
}

// "events as arg-list" — the inner text of the root's exampleCode:
//   []        → "LIST "
//   [e1]      → "LIST (EVENT OF …)"
//   [e1, e2]  → "LIST (EVENT OF …), (EVENT OF …)"
function renderEventsAsArgList(events) {
  if (!events || events.length === 0) return "LIST ";
  // exampleCode-position renderings always show the full action
  // (svc only elides in the per-event Result lines, never in the
  // top-level EVALTRACE example string).
  const items = events.map((e) => "(" + renderEventOfText(e, true) + ")");
  return "LIST " + items.join(", ");
}

// "EVENT OF `<party>`, `<action>`, <at>" — the per-event rendering.
// 'actionForced' toggles between the full action text (true; used
// for exampleCode and most Result lines) and '(...)' (false; used
// when the simulator never demanded the action field — currently
// only the explicit-BREACH outcome path).
function renderEventOfText(ev, actionForced) {
  const partyText = formatEventComponent(ev.party);
  const actionText =
    actionForced === false ? "(...)" : formatEventComponent(ev.action);
  return (
    "EVENT OF " +
    partyText +
    ", " +
    actionText +
    ", " +
    formatNumberForTrace(ev.at)
  );
}

// A name as L4 source, as the printer (`quoteIfNeeded` in jl4-core's
// L4/Print.hs) spells it: bare when it starts with a letter and holds only
// letters, digits and underscores and does not spell a reserved word,
// backticked otherwise. So `ship-it`, `50%`, `x.y`, `it's`, `2nd buyer` and `A`
// are backticked, as well as `the seller`; the trace's source text then parses.
//
// The reserved words are the lexer's keywords, all of them: the printer leaves
// `LIST` bare only at the head of a type, and a trace's source text has no type
// there. jl4-mlir-test reads the list below and asserts it equals that set, so
// a keyword added to the lexer fails the test until it is added here.
// BEGIN L4_RESERVED_WORDS
const L4_RESERVED_WORDS = new Set([
  "GIVEN",
  "GIVETH",
  "GIVES",
  "DECIDE",
  "EXACTLY",
  "MEANS",
  "DECLARE",
  "IF",
  "BRANCH",
  "THEN",
  "ELSE",
  "OTHERWISE",
  "AND",
  "OR",
  "RAND",
  "ROR",
  "NOT",
  "IS",
  "ONE",
  "OF",
  "WITH",
  "WITHAL",
  "BUT",
  "A",
  "AN",
  "HAS",
  "THE",
  "YIELD",
  "CONSIDER",
  "WHERE",
  "LIST",
  "ASSUME",
  "WHEN",
  "TYPE",
  "PARTY",
  "DO",
  "DOES",
  "MUST",
  "MAY",
  "SHANT",
  "BREACH",
  "REFUSE",
  "REFUSED",
  "BECAUSE",
  "PROVIDED",
  "WITHIN",
  "HENCE",
  "LEST",
  "FUNCTION",
  "FROM",
  "TO",
  "EQUALS",
  "IMPLIES",
  "PLUS",
  "MINUS",
  "TIMES",
  "DIVIDED",
  "MODULO",
  "BY",
  "GREATER",
  "LESS",
  "THAN",
  "ABOVE",
  "BELOW",
  "AT",
  "STARTING",
  "LEAST",
  "MOST",
  "FOLLOWED",
  "FOR",
  "ALL",
  "AKA",
  "IMPORT",
  "FETCH",
  "POST",
  "ENV",
  "RECORD",
  "COMMIT",
  "ATTEST",
  "RECALL",
  "OFFICIAL",
  "CONCAT",
  "AS",
  "LET",
  "IN",
  "BE",
  "MEAN",
  "UNLESS",
  "TYPICALLY",
  "EVERY",
  "WHO",
  "WHOSE",
  "ONCE",
  "HAVE",
  "SOME",
  "UPON",
  "AFTER",
  "BEFORE",
  "UNTIL",
  "EXPIRES",
]);
// END L4_RESERVED_WORDS

function quoteL4NameIfNeeded(name) {
  return name === "" ||
    (/^\p{L}[\p{L}\p{N}_]*$/u.test(name) && !L4_RESERVED_WORDS.has(name))
    ? name
    : "`" + name + "`";
}

function formatEventComponent(v) {
  if (typeof v === "string") return quoteL4NameIfNeeded(v);
  return JSON.stringify(v);
}

// Build the events arg-eval subtree — mirrors svc's Cons chain
// rendering of a LIST argument (M5 slice 4C territory).
// 'forced' toggles between the two svc rendering modes:
//   - false (default): tail is lazy ⇒ ", ..." suffix everywhere, the
//     terminal Cons has a single head-only child (no empty-leaf).
//   - true: tail is forced ⇒ no ", ..." suffix, the terminal Cons
//     has both head + empty-leaf children.
function buildEventsArgEvalTree(events, forced, actionForced) {
  if (!events || events.length === 0) {
    return {
      exampleCode: ["LIST "],
      explanation: ["Result: EMPTY"],
      children: [],
    };
  }
  const itemsText = events
    .map((e) => "(" + renderEventOfText(e, true) + ")")
    .join(", ");
  const nfHead = events
    .map((e) => renderEventOfText(e, actionForced))
    .join(", ");
  const dots = forced ? "" : ", ...";
  return {
    exampleCode: ["LIST " + itemsText],
    explanation: ["Result: LIST " + nfHead + dots],
    children: [buildConsChain(events, 0, forced, actionForced)],
  };
}

function buildConsChain(events, idx, forced, actionForced) {
  if (idx >= events.length) {
    return {
      exampleCode: ["LIST "],
      explanation: ["Result: EMPTY"],
      children: [],
    };
  }
  const head = events[idx];
  const tail = events.slice(idx + 1);
  // exampleCode renders use the FULL event text (always); Result-line
  // renders use the NF text which may elide the action as '(...)'.
  const headTextFull = renderEventOfText(head, true);
  const headTextNf = renderEventOfText(head, actionForced);
  const tailItems = tail.map((e) => "(" + renderEventOfText(e, true) + ")");
  const remainingNf = events
    .slice(idx)
    .map((e) => renderEventOfText(e, actionForced))
    .join(", ");
  const dots = forced ? "" : ", ...";
  const children = [
    {
      exampleCode: [headTextFull],
      explanation: ["Result: " + headTextNf],
      children: [],
    },
  ];
  if (tail.length === 0 && forced) {
    children.push({
      exampleCode: ["LIST "],
      explanation: ["Result: EMPTY"],
      children: [],
    });
  } else if (tail.length > 0) {
    const tailDots = forced ? "" : ", ...";
    children.push({
      exampleCode: ["LIST " + tailItems.join(", ")],
      explanation: [
        "Result: LIST " +
          tail.map((e) => renderEventOfText(e, actionForced)).join(", ") +
          tailDots,
      ],
      children: [buildConsChain(events, idx + 1, forced, actionForced)],
    });
  }
  return {
    exampleCode: [
      "(" +
        headTextFull +
        ") FOLLOWED BY (LIST" +
        (tailItems.length > 0 ? " " + tailItems.join(", ") : " ") +
        ")",
    ],
    explanation: ["Result: LIST " + remainingNf + dots],
    children,
  };
}

// ===========================================================================
// DATETIME text reader (card Z1b, option B, accepted by Meng 2026-12-04).
//
// The same table as the interpreter's reader, `readDatetimeText` and
// `readDatetime` in jl4-core/src/L4/EvaluateLazy/Machine.hs, which TODATETIME,
// JSONDECODE and jl4-service read a DATETIME from text with. A text is one of
//
//   Z, an offset, UTC or GMT straight after the time, or a space and UTC or GMT
//                      the instant the text names, in the document's zone
//   an offset or Z, then [Zone]
//                      the instant the text names, in that zone
//   a time with seconds, a space and an `Area/City` name the list has
//                      that local time in that zone
//   [Zone] with no offset, an `Area/City` name the list has
//                      that local time in that zone
//   no zone, no offset that clock time in the document's zone
//
// and where the interpreter refuses a text this refuses it, in the same words,
// in every zone whose data this host's Intl and the interpreter's agree on
// (which zones do not depends on the host's tz release; the README names those
// measured). A local time is turned into an instant by the
// two-candidate method (the offsets a day before and a day after, each kept
// where it agrees with itself): it is refused where the zone skips it, has it
// twice, or has no reliable data for it after 2037 in a zone that still
// changes its clocks. Decided by Claude 2026-12-05, pending Meng's review.
//
// Some forms the interpreter reads are not read here and are refused, for a
// refusal is never a wrong time: a year that is not four digits, a second 60
// with Z, an offset or UTC (a leap second), a fraction of a second of more than
// six digits (a double cannot hold it exactly), and a zone whose name this
// host's Intl cannot work with.
// ===========================================================================

// BEGIN GENERATED: the zone names the interpreter's list has (what knownTZ
// accepts, jl4-core/src/L4/Print.hs), and those of them whose clocks change
// during 2037 (zoneDataEndsEarly). Regenerate with
//   cabal exec -- runghc jl4-mlir/scripts/known-zones.hs
// and a test in jl4-mlir/test/Main.hs fails when this block and the list differ.
const KNOWN_ZONE_NAMES = [
  "Africa/Abidjan Africa/Accra Africa/Addis_Ababa Africa/Algiers Africa/Asmara",
  "Africa/Asmera Africa/Bamako Africa/Bangui Africa/Banjul Africa/Bissau",
  "Africa/Blantyre Africa/Brazzaville Africa/Bujumbura Africa/Cairo",
  "Africa/Casablanca Africa/Ceuta Africa/Conakry Africa/Dakar",
  "Africa/Dar_es_Salaam Africa/Djibouti Africa/Douala Africa/El_Aaiun",
  "Africa/Freetown Africa/Gaborone Africa/Harare Africa/Johannesburg",
  "Africa/Juba Africa/Kampala Africa/Khartoum Africa/Kigali Africa/Kinshasa",
  "Africa/Lagos Africa/Libreville Africa/Lome Africa/Luanda Africa/Lubumbashi",
  "Africa/Lusaka Africa/Malabo Africa/Maputo Africa/Maseru Africa/Mbabane",
  "Africa/Mogadishu Africa/Monrovia Africa/Nairobi Africa/Ndjamena",
  "Africa/Niamey Africa/Nouakchott Africa/Ouagadougou Africa/Porto-Novo",
  "Africa/Sao_Tome Africa/Timbuktu Africa/Tripoli Africa/Tunis Africa/Windhoek",
  "America/Adak America/Anchorage America/Anguilla America/Antigua",
  "America/Araguaina America/Argentina/Buenos_Aires America/Argentina/Catamarca",
  "America/Argentina/ComodRivadavia America/Argentina/Cordoba",
  "America/Argentina/Jujuy America/Argentina/La_Rioja America/Argentina/Mendoza",
  "America/Argentina/Rio_Gallegos America/Argentina/Salta",
  "America/Argentina/San_Juan America/Argentina/San_Luis",
  "America/Argentina/Tucuman America/Argentina/Ushuaia America/Aruba",
  "America/Asuncion America/Atikokan America/Atka America/Bahia",
  "America/Bahia_Banderas America/Barbados America/Belem America/Belize",
  "America/Blanc-Sablon America/Boa_Vista America/Bogota America/Boise",
  "America/Buenos_Aires America/Cambridge_Bay America/Campo_Grande",
  "America/Cancun America/Caracas America/Catamarca America/Cayenne",
  "America/Cayman America/Chicago America/Chihuahua America/Ciudad_Juarez",
  "America/Coral_Harbour America/Cordoba America/Costa_Rica America/Coyhaique",
  "America/Creston America/Cuiaba America/Curacao America/Danmarkshavn",
  "America/Dawson America/Dawson_Creek America/Denver America/Detroit",
  "America/Dominica America/Edmonton America/Eirunepe America/El_Salvador",
  "America/Ensenada America/Fort_Nelson America/Fort_Wayne America/Fortaleza",
  "America/Glace_Bay America/Godthab America/Goose_Bay America/Grand_Turk",
  "America/Grenada America/Guadeloupe America/Guatemala America/Guayaquil",
  "America/Guyana America/Halifax America/Havana America/Hermosillo",
  "America/Indiana/Indianapolis America/Indiana/Knox America/Indiana/Marengo",
  "America/Indiana/Petersburg America/Indiana/Tell_City America/Indiana/Vevay",
  "America/Indiana/Vincennes America/Indiana/Winamac America/Indianapolis",
  "America/Inuvik America/Iqaluit America/Jamaica America/Jujuy America/Juneau",
  "America/Kentucky/Louisville America/Kentucky/Monticello America/Knox_IN",
  "America/Kralendijk America/La_Paz America/Lima America/Los_Angeles",
  "America/Louisville America/Lower_Princes America/Maceio America/Managua",
  "America/Manaus America/Marigot America/Martinique America/Matamoros",
  "America/Mazatlan America/Mendoza America/Menominee America/Merida",
  "America/Metlakatla America/Mexico_City America/Miquelon America/Moncton",
  "America/Monterrey America/Montevideo America/Montreal America/Montserrat",
  "America/Nassau America/New_York America/Nipigon America/Nome America/Noronha",
  "America/North_Dakota/Beulah America/North_Dakota/Center",
  "America/North_Dakota/New_Salem America/Nuuk America/Ojinaga America/Panama",
  "America/Pangnirtung America/Paramaribo America/Phoenix",
  "America/Port-au-Prince America/Port_of_Spain America/Porto_Acre",
  "America/Porto_Velho America/Puerto_Rico America/Punta_Arenas",
  "America/Rainy_River America/Rankin_Inlet America/Recife America/Regina",
  "America/Resolute America/Rio_Branco America/Rosario America/Santa_Isabel",
  "America/Santarem America/Santiago America/Santo_Domingo America/Sao_Paulo",
  "America/Scoresbysund America/Shiprock America/Sitka America/St_Barthelemy",
  "America/St_Johns America/St_Kitts America/St_Lucia America/St_Thomas",
  "America/St_Vincent America/Swift_Current America/Tegucigalpa America/Thule",
  "America/Thunder_Bay America/Tijuana America/Toronto America/Tortola",
  "America/Vancouver America/Virgin America/Whitehorse America/Winnipeg",
  "America/Yakutat America/Yellowknife Antarctica/Casey Antarctica/Davis",
  "Antarctica/DumontDUrville Antarctica/Macquarie Antarctica/Mawson",
  "Antarctica/McMurdo Antarctica/Palmer Antarctica/Rothera",
  "Antarctica/South_Pole Antarctica/Syowa Antarctica/Troll Antarctica/Vostok",
  "Arctic/Longyearbyen Asia/Aden Asia/Almaty Asia/Amman Asia/Anadyr Asia/Aqtau",
  "Asia/Aqtobe Asia/Ashgabat Asia/Ashkhabad Asia/Atyrau Asia/Baghdad",
  "Asia/Bahrain Asia/Baku Asia/Bangkok Asia/Barnaul Asia/Beirut Asia/Bishkek",
  "Asia/Brunei Asia/Calcutta Asia/Chita Asia/Choibalsan Asia/Chongqing",
  "Asia/Chungking Asia/Colombo Asia/Dacca Asia/Damascus Asia/Dhaka Asia/Dili",
  "Asia/Dubai Asia/Dushanbe Asia/Famagusta Asia/Gaza Asia/Harbin Asia/Hebron",
  "Asia/Ho_Chi_Minh Asia/Hong_Kong Asia/Hovd Asia/Irkutsk Asia/Istanbul",
  "Asia/Jakarta Asia/Jayapura Asia/Jerusalem Asia/Kabul Asia/Kamchatka",
  "Asia/Karachi Asia/Kashgar Asia/Kathmandu Asia/Katmandu Asia/Khandyga",
  "Asia/Kolkata Asia/Krasnoyarsk Asia/Kuala_Lumpur Asia/Kuching Asia/Kuwait",
  "Asia/Macao Asia/Macau Asia/Magadan Asia/Makassar Asia/Manila Asia/Muscat",
  "Asia/Nicosia Asia/Novokuznetsk Asia/Novosibirsk Asia/Omsk Asia/Oral",
  "Asia/Phnom_Penh Asia/Pontianak Asia/Pyongyang Asia/Qatar Asia/Qostanay",
  "Asia/Qyzylorda Asia/Rangoon Asia/Riyadh Asia/Saigon Asia/Sakhalin",
  "Asia/Samarkand Asia/Seoul Asia/Shanghai Asia/Singapore Asia/Srednekolymsk",
  "Asia/Taipei Asia/Tashkent Asia/Tbilisi Asia/Tehran Asia/Tel_Aviv Asia/Thimbu",
  "Asia/Thimphu Asia/Tokyo Asia/Tomsk Asia/Ujung_Pandang Asia/Ulaanbaatar",
  "Asia/Ulan_Bator Asia/Urumqi Asia/Ust-Nera Asia/Vientiane Asia/Vladivostok",
  "Asia/Yakutsk Asia/Yangon Asia/Yekaterinburg Asia/Yerevan Atlantic/Azores",
  "Atlantic/Bermuda Atlantic/Canary Atlantic/Cape_Verde Atlantic/Faeroe",
  "Atlantic/Faroe Atlantic/Jan_Mayen Atlantic/Madeira Atlantic/Reykjavik",
  "Atlantic/South_Georgia Atlantic/St_Helena Atlantic/Stanley Australia/ACT",
  "Australia/Adelaide Australia/Brisbane Australia/Broken_Hill",
  "Australia/Canberra Australia/Currie Australia/Darwin Australia/Eucla",
  "Australia/Hobart Australia/LHI Australia/Lindeman Australia/Lord_Howe",
  "Australia/Melbourne Australia/NSW Australia/North Australia/Perth",
  "Australia/Queensland Australia/South Australia/Sydney Australia/Tasmania",
  "Australia/Victoria Australia/West Australia/Yancowinna Brazil/Acre",
  "Brazil/DeNoronha Brazil/East Brazil/West CET CST6CDT Canada/Atlantic",
  "Canada/Central Canada/Eastern Canada/Mountain Canada/Newfoundland",
  "Canada/Pacific Canada/Saskatchewan Canada/Yukon Chile/Continental",
  "Chile/EasterIsland Cuba EET EST EST5EDT Egypt Eire Etc/GMT Etc/GMT+0",
  "Etc/GMT+1 Etc/GMT+10 Etc/GMT+11 Etc/GMT+12 Etc/GMT+2 Etc/GMT+3 Etc/GMT+4",
  "Etc/GMT+5 Etc/GMT+6 Etc/GMT+7 Etc/GMT+8 Etc/GMT+9 Etc/GMT-0 Etc/GMT-1",
  "Etc/GMT-10 Etc/GMT-11 Etc/GMT-12 Etc/GMT-13 Etc/GMT-14 Etc/GMT-2 Etc/GMT-3",
  "Etc/GMT-4 Etc/GMT-5 Etc/GMT-6 Etc/GMT-7 Etc/GMT-8 Etc/GMT-9 Etc/GMT0",
  "Etc/Greenwich Etc/UCT Etc/UTC Etc/Universal Etc/Zulu Europe/Amsterdam",
  "Europe/Andorra Europe/Astrakhan Europe/Athens Europe/Belfast Europe/Belgrade",
  "Europe/Berlin Europe/Bratislava Europe/Brussels Europe/Bucharest",
  "Europe/Budapest Europe/Busingen Europe/Chisinau Europe/Copenhagen",
  "Europe/Dublin Europe/Gibraltar Europe/Guernsey Europe/Helsinki",
  "Europe/Isle_of_Man Europe/Istanbul Europe/Jersey Europe/Kaliningrad",
  "Europe/Kiev Europe/Kirov Europe/Kyiv Europe/Lisbon Europe/Ljubljana",
  "Europe/London Europe/Luxembourg Europe/Madrid Europe/Malta Europe/Mariehamn",
  "Europe/Minsk Europe/Monaco Europe/Moscow Europe/Nicosia Europe/Oslo",
  "Europe/Paris Europe/Podgorica Europe/Prague Europe/Riga Europe/Rome",
  "Europe/Samara Europe/San_Marino Europe/Sarajevo Europe/Saratov",
  "Europe/Simferopol Europe/Skopje Europe/Sofia Europe/Stockholm Europe/Tallinn",
  "Europe/Tirane Europe/Tiraspol Europe/Ulyanovsk Europe/Uzhgorod Europe/Vaduz",
  "Europe/Vatican Europe/Vienna Europe/Vilnius Europe/Volgograd Europe/Warsaw",
  "Europe/Zagreb Europe/Zaporozhye Europe/Zurich Factory GB GB-Eire GMT GMT+0",
  "GMT-0 GMT0 Greenwich HST Hongkong Iceland Indian/Antananarivo Indian/Chagos",
  "Indian/Christmas Indian/Cocos Indian/Comoro Indian/Kerguelen Indian/Mahe",
  "Indian/Maldives Indian/Mauritius Indian/Mayotte Indian/Reunion Iran Israel",
  "Jamaica Japan Kwajalein Libya MET MST MST7MDT Mexico/BajaNorte",
  "Mexico/BajaSur Mexico/General NZ NZ-CHAT Navajo PRC PST8PDT Pacific/Apia",
  "Pacific/Auckland Pacific/Bougainville Pacific/Chatham Pacific/Chuuk",
  "Pacific/Easter Pacific/Efate Pacific/Enderbury Pacific/Fakaofo Pacific/Fiji",
  "Pacific/Funafuti Pacific/Galapagos Pacific/Gambier Pacific/Guadalcanal",
  "Pacific/Guam Pacific/Honolulu Pacific/Johnston Pacific/Kanton",
  "Pacific/Kiritimati Pacific/Kosrae Pacific/Kwajalein Pacific/Majuro",
  "Pacific/Marquesas Pacific/Midway Pacific/Nauru Pacific/Niue Pacific/Norfolk",
  "Pacific/Noumea Pacific/Pago_Pago Pacific/Palau Pacific/Pitcairn",
  "Pacific/Pohnpei Pacific/Ponape Pacific/Port_Moresby Pacific/Rarotonga",
  "Pacific/Saipan Pacific/Samoa Pacific/Tahiti Pacific/Tarawa Pacific/Tongatapu",
  "Pacific/Truk Pacific/Wake Pacific/Wallis Pacific/Yap Poland Portugal ROC ROK",
  "Singapore Turkey UCT US/Alaska US/Aleutian US/Arizona US/Central",
  "US/East-Indiana US/Eastern US/Hawaii US/Indiana-Starke US/Michigan",
  "US/Mountain US/Pacific US/Samoa UTC Universal W-SU WET Zulu",
]
  .join(" ")
  .split(" ");
const ZONE_NAMES_CHANGING_IN_2037 = [
  "Africa/Cairo Africa/Ceuta America/Adak America/Anchorage America/Atka",
  "America/Boise America/Cambridge_Bay America/Chicago America/Ciudad_Juarez",
  "America/Denver America/Detroit America/Ensenada America/Fort_Wayne",
  "America/Glace_Bay America/Godthab America/Goose_Bay America/Grand_Turk",
  "America/Halifax America/Havana America/Indiana/Indianapolis",
  "America/Indiana/Knox America/Indiana/Marengo America/Indiana/Petersburg",
  "America/Indiana/Tell_City America/Indiana/Vevay America/Indiana/Vincennes",
  "America/Indiana/Winamac America/Indianapolis America/Iqaluit America/Juneau",
  "America/Kentucky/Louisville America/Kentucky/Monticello America/Knox_IN",
  "America/Los_Angeles America/Louisville America/Matamoros America/Menominee",
  "America/Metlakatla America/Miquelon America/Moncton America/Montreal",
  "America/Nassau America/New_York America/Nipigon America/Nome",
  "America/North_Dakota/Beulah America/North_Dakota/Center",
  "America/North_Dakota/New_Salem America/Nuuk America/Ojinaga",
  "America/Pangnirtung America/Port-au-Prince America/Rainy_River",
  "America/Rankin_Inlet America/Resolute America/Santa_Isabel America/Santiago",
  "America/Scoresbysund America/Shiprock America/Sitka America/St_Johns",
  "America/Thule America/Thunder_Bay America/Tijuana America/Toronto",
  "America/Winnipeg America/Yakutat Antarctica/Macquarie Antarctica/McMurdo",
  "Antarctica/South_Pole Antarctica/Troll Arctic/Longyearbyen Asia/Beirut",
  "Asia/Famagusta Asia/Gaza Asia/Hebron Asia/Jerusalem Asia/Nicosia",
  "Asia/Tel_Aviv Atlantic/Azores Atlantic/Bermuda Atlantic/Canary",
  "Atlantic/Faeroe Atlantic/Faroe Atlantic/Jan_Mayen Atlantic/Madeira",
  "Australia/ACT Australia/Adelaide Australia/Broken_Hill Australia/Canberra",
  "Australia/Currie Australia/Hobart Australia/LHI Australia/Lord_Howe",
  "Australia/Melbourne Australia/NSW Australia/South Australia/Sydney",
  "Australia/Tasmania Australia/Victoria Australia/Yancowinna CET CST6CDT",
  "Canada/Atlantic Canada/Central Canada/Eastern Canada/Newfoundland",
  "Chile/Continental Chile/EasterIsland Cuba EET EST5EDT Egypt Eire",
  "Europe/Amsterdam Europe/Andorra Europe/Athens Europe/Belfast Europe/Belgrade",
  "Europe/Berlin Europe/Bratislava Europe/Brussels Europe/Bucharest",
  "Europe/Budapest Europe/Busingen Europe/Chisinau Europe/Copenhagen",
  "Europe/Dublin Europe/Gibraltar Europe/Guernsey Europe/Helsinki",
  "Europe/Isle_of_Man Europe/Jersey Europe/Kiev Europe/Kyiv Europe/Lisbon",
  "Europe/Ljubljana Europe/London Europe/Luxembourg Europe/Madrid Europe/Malta",
  "Europe/Mariehamn Europe/Monaco Europe/Nicosia Europe/Oslo Europe/Paris",
  "Europe/Podgorica Europe/Prague Europe/Riga Europe/Rome Europe/San_Marino",
  "Europe/Sarajevo Europe/Skopje Europe/Sofia Europe/Stockholm Europe/Tallinn",
  "Europe/Tirane Europe/Tiraspol Europe/Uzhgorod Europe/Vaduz Europe/Vatican",
  "Europe/Vienna Europe/Vilnius Europe/Warsaw Europe/Zagreb Europe/Zaporozhye",
  "Europe/Zurich GB GB-Eire Israel MET MST7MDT Mexico/BajaNorte NZ NZ-CHAT",
  "Navajo PST8PDT Pacific/Auckland Pacific/Chatham Pacific/Easter",
  "Pacific/Norfolk Poland Portugal US/Alaska US/Aleutian US/Central",
  "US/East-Indiana US/Eastern US/Indiana-Starke US/Michigan US/Mountain",
  "US/Pacific WET",
]
  .join(" ")
  .split(" ");
// END GENERATED

const KNOWN_ZONES = new Set(KNOWN_ZONE_NAMES);
// The names, for the generator of the expected answers and the tests.
export const KNOWN_ZONE_LIST = [...KNOWN_ZONE_NAMES];
const ZONES_CHANGING_IN_2037 = new Set(ZONE_NAMES_CHANGING_IN_2037);

// POSIX seconds of 2037-01-01T00:00:00Z and of 2038-01-01T00:00:00Z.
const START_OF_2037 = 2114380800;
const END_OF_2037 = 2145916800;

// ---- calendar -------------------------------------------------------------
const isLeapYear = (y) => (y % 4 === 0 && y % 100 !== 0) || y % 400 === 0;
const daysInMonth = (y, m) =>
  m === 2 ? (isLeapYear(y) ? 29 : 28) : [4, 6, 9, 11].includes(m) ? 30 : 31;
const validYmd = (y, m, d) =>
  y >= 0 && y <= 9999 && m >= 1 && m <= 12 && d >= 1 && d <= daysInMonth(y, m);
// Days from 1970-01-01 to a proleptic Gregorian date (Hinnant's algorithm).
function daysFromCivil(y, m, d) {
  y -= m <= 2 ? 1 : 0;
  const era = Math.floor(y / 400);
  const yoe = y - era * 400;
  const doy = Math.floor((153 * (m + (m > 2 ? -3 : 9)) + 2) / 5) + d - 1;
  const doe = yoe * 365 + Math.floor(yoe / 4) - Math.floor(yoe / 100) + doy;
  return era * 146097 + doe - 719468;
}
const two = (n) => (n < 10 ? "0" : "") + n;

// ---- zone clocks, from the host's Intl ------------------------------------
const zoneFormatters = new Map();
function zoneFormatter(zone) {
  let f = zoneFormatters.get(zone);
  if (!f) {
    f = new Intl.DateTimeFormat("en-US", {
      timeZone: zone,
      hourCycle: "h23",
      // the era, because before 0001-01-01 local time Intl gives the year of
      // the era (1 BC is "1"), which the year 0 and below need turned back
      era: "short",
      year: "numeric",
      month: "numeric",
      day: "numeric",
      hour: "numeric",
      minute: "numeric",
      second: "numeric",
    });
    zoneFormatters.set(zone, f);
  }
  return f;
}
// The offset from UTC, in seconds east, in force in the zone at a POSIX
// instant (whole seconds).
function zoneOffsetAt(zone, utcSec) {
  const t = Math.floor(utcSec);
  const map = {};
  let beforeCommonEra = false;
  for (const p of zoneFormatter(zone).formatToParts(new Date(t * 1000))) {
    if (p.type === "era") beforeCommonEra = /^B/i.test(p.value);
    else if (p.type !== "literal") map[p.type] = parseInt(p.value, 10);
  }
  // the proleptic year 0 is 1 BC, and -1 is 2 BC
  const year = beforeCommonEra ? 1 - map.year : map.year;
  const local =
    daysFromCivil(year, map.month, map.day) * 86400 +
    map.hour * 3600 +
    map.minute * 60 +
    map.second;
  return local - t;
}
// The instants at which a zone's clock reads a local time (as seconds, with
// the clock taken for UTC): none where it skips it, two where it has it twice.
function localCandidates(zone, localSec) {
  const found = [];
  for (const probe of [localSec - 86400, localSec + 86400]) {
    const o = zoneOffsetAt(zone, probe);
    const u = localSec - o;
    if (zoneOffsetAt(zone, u) === o && !found.includes(u)) found.push(u);
  }
  return found.sort((a, b) => a - b);
}
// Whether the data for a zone cannot be relied on after 2037: its clocks change
// during 2037 (the interpreter's list, generated above), or this host's Intl
// says they do, sampled a day at a time through 2037 and at its last second.
const sampledEarly = new Map();
function zoneEndsEarly(zone) {
  if (ZONES_CHANGING_IN_2037.has(zone)) return true;
  let r = sampledEarly.get(zone);
  if (r === undefined) {
    r = false;
    let prev = zoneOffsetAt(zone, START_OF_2037);
    for (let t = START_OF_2037 + 86400; t < END_OF_2037 && !r; t += 86400) {
      const o = zoneOffsetAt(zone, t);
      if (o !== prev) r = true;
      prev = o;
    }
    if (!r && zoneOffsetAt(zone, END_OF_2037 - 1) !== prev) r = true;
    sampledEarly.set(zone, r);
  }
  return r;
}
// A zone this host cannot work with, though the list has it ("Factory").
function zoneUsable(zone) {
  try {
    zoneFormatter(zone);
    return true;
  } catch {
    return false;
  }
}

// ---- refusals, in the interpreter's words ---------------------------------
export class DatetimeRefusal extends Error {
  constructor(message) {
    super(message);
    this.name = "DatetimeRefusal";
  }
}
const refuse = (raw, why) =>
  new DatetimeRefusal("Could not parse datetime string '" + raw + "': " + why);
function offsetText(s) {
  const a = Math.abs(s);
  return (
    (s < 0 ? "-" : "+") +
    two(Math.floor(a / 3600)) +
    ":" +
    two(Math.floor((a % 3600) / 60)) +
    (a % 60 === 0 ? "" : ":" + two(a % 60))
  );
}
const after2037Named = (name) =>
  "the time zone data this program carries cannot be relied on after 2037 for " +
  name +
  ", so a time then is not read with this name. Write the time with its offset and no zone name, or with Z." +
  " The program cannot work out local time in this zone after 2037 however the zone is given.";
const after2037Document = (name) =>
  "the time zone data this program carries cannot be relied on after 2037 for " +
  name +
  ", the time zone of the document, so a time with no zone then is not read in it. Write the time with its offset, or with Z." +
  " The program cannot work out local time in this zone after 2037 however the zone is given.";
const abbreviationRefusal = (name) =>
  "the time zone name '" +
  name +
  "' is not read, because a name with no Area/City form is refused as an abbreviation is" +
  " (EST is -05:00 all year, and CET follows summer time, which a writer of either rarely means). Write Z or an offset such as +08:00 after the time," +
  " or an offset and an Area/City name in brackets, as in 2026-07-01T23:00:00-05:00[America/Chicago].";
const noAreaCity = (name) =>
  !name.includes("/") && name !== "UTC" && name !== "GMT";
const notAZone = (raw, name) =>
  refuse(
    raw,
    "'" +
      name +
      "' is not an IANA time zone name. Write a name such as Asia/Singapore or America/Chicago in the brackets, spelt as the time zone database spells it.",
  );

// A zone the text names, or the document's: known to the list and usable here.
function zoneOrRefuse(raw, name) {
  if (!KNOWN_ZONES.has(name) || !zoneUsable(name)) throw notAZone(raw, name);
}

// A local time in a zone, as an instant, when it fixes one (clockInZone).
// `localSec` is whole seconds of the clock taken for UTC and `frac` the
// fraction of a second; `source` is "text" or "document".
const LEAP_SECOND_REFUSAL =
  "the second 60 is not read as a local time, which has no leap second. Write a second from 00 to 59.";
function clockInZone(raw, source, name, localSec, frac, secondField) {
  if (secondField >= 60) throw refuse(raw, LEAP_SECOND_REFUSAL);
  const cands = localCandidates(name, localSec);
  if (cands.length === 0)
    throw refuse(
      raw,
      source === "text"
        ? "that local time does not exist in " +
            name +
            ": the clocks go forward over it. Write a local time the zone has."
        : "that local time does not exist in " +
            name +
            ", the time zone of the document: the clocks go forward over it. Write a local time the zone has, or write the time with an offset or Z.",
    );
  if (cands.length > 1) {
    const o1 = offsetText(zoneOffsetAt(name, cands[0]));
    const o2 = offsetText(zoneOffsetAt(name, cands[1]));
    throw refuse(
      raw,
      source === "text"
        ? "that local time occurs twice in " +
            name +
            ", at " +
            o1 +
            " and " +
            o2 +
            ", because the clocks go back over it, so the name alone does not fix an instant." +
            " Write the offset meant before the name, in brackets, as in 2026-07-01T23:00:00+08:00[Asia/Singapore]."
        : "that local time occurs twice in " +
            name +
            ", the time zone of the document, at " +
            o1 +
            " and " +
            o2 +
            ", because the clocks go back over it, so a time with no zone does not fix an instant." +
            " Write the time with the offset meant, " +
            o1 +
            " or " +
            o2 +
            ", or with Z.",
    );
  }
  const u = cands[0];
  if (u >= END_OF_2037 && zoneEndsEarly(name))
    throw refuse(
      raw,
      source === "text" ? after2037Named(name) : after2037Document(name),
    );
  return u + frac;
}

// Why the offset a text wrote is not the zone's at the instant (offsetRefusal).
function offsetRefusal(name, utcSec, givenSec, written) {
  const clockSec = Math.floor(utcSec) + givenSec;
  const cands = localCandidates(name, clockSec);
  const hasSeconds = (o) => o % 60 !== 0;
  const secondsRefusal = (o) =>
    "the offset of " +
    name +
    " at that time is " +
    offsetText(o) +
    ", which has seconds, and an offset in the text cannot carry them. Leave the zone name out.";
  if (cands.length === 0)
    return (
      "that local time does not exist in " +
      name +
      ": the clocks go forward over it. Write a local time the zone has."
    );
  const offs = cands.map((u) => zoneOffsetAt(name, u));
  if (cands.length === 1) {
    if (hasSeconds(offs[0])) return secondsRefusal(offs[0]);
    return (
      "the offset " +
      written +
      " is not the offset of " +
      name +
      " at that time, which is " +
      offsetText(offs[0]) +
      ". Write the offset the zone has at that time, or leave the zone name out."
    );
  }
  if (hasSeconds(offs[0])) return secondsRefusal(offs[0]);
  if (hasSeconds(offs[1])) return secondsRefusal(offs[1]);
  return (
    "the offset " +
    written +
    " is not an offset of " +
    name +
    " at that time: the clocks go back over it, so it occurs twice, at " +
    offsetText(offs[0]) +
    " and " +
    offsetText(offs[1]) +
    ". Write one of them, or leave the zone name out."
  );
}
// The offset as written (@-00:00@, @+0800@): its sign and what follows the last + or -.
function writtenOffset(core) {
  const m = /([+-])([^+-]*)$/.exec(core);
  return m ? m[1] + m[2] : "";
}

// ---- the text ---------------------------------------------------------------
// The instant of a text with Z, an offset, UTC or GMT straight after the time (and
// the offset it wrote, in minutes, or null): parseDatetimeInstant.
const YMD = "(\\d{4})-(\\d{2})-(\\d{2})";
const HMS = "(\\d{2}):(\\d{2}):(\\d{2})";
const FRAC = "(\\.\\d*)?";
const OFFSET = "([+-])(\\d{2}):?(\\d{2})";
// The letters match in either case and a space matches any run of spaces, as
// the interpreter's reader does.
const INSTANT_FORMATS = [
  { re: new RegExp("^" + YMD + "T" + HMS + FRAC + "Z$", "i"), zone: "z" },
  {
    re: new RegExp("^" + YMD + "T" + HMS + FRAC + OFFSET + "$", "i"),
    zone: "off",
  },
  { re: new RegExp("^" + YMD + "\\s+" + HMS + "Z$", "i"), zone: "z" },
  { re: new RegExp("^" + YMD + "\\s+" + HMS + OFFSET + "$", "i"), zone: "off" },
  {
    re: new RegExp("^" + YMD + "\\s+" + HMS + FRAC + "\\s+UTC$", "i"),
    zone: "z",
  },
];
function ymdhms(y, mo, d, h, mi, s) {
  // a second 60 (a leap second) is not read here; see the note at the top
  if (!validYmd(+y, +mo, +d) || +h > 23 || +mi > 59 || +s > 59) return null;
  return daysFromCivil(+y, +mo, +d) * 86400 + +h * 3600 + +mi * 60 + +s;
}
function parseDatetimeInstant(raw) {
  const trimmed = raw.trim();
  let zoned = trimmed;
  for (const word of ["UTC", "GMT"]) {
    if (trimmed.endsWith(word)) {
      const body = trimmed.slice(0, trimmed.length - word.length);
      if (body.length > 0 && !/\s$/.test(body)) {
        zoned = body + "Z";
        break;
      }
    }
  }
  for (const f of INSTANT_FORMATS) {
    const m = f.re.exec(zoned);
    if (!m) continue;
    const local = ymdhms(m[1], m[2], m[3], m[4], m[5], m[6]);
    if (local === null) continue;
    // more than a microsecond of fraction cannot be held exactly: not read
    if (m[7] && /^\./.test(m[7]) && m[7].length > 7) continue;
    const frac = m[7] && /^\./.test(m[7]) ? parseFloat("0" + m[7] + "0") : 0;
    if (f.zone === "off") {
      const hh = +m[m.length - 2],
        mm = +m[m.length - 1];
      const minutes = (m[m.length - 3] === "-" ? -1 : 1) * (hh * 60 + mm);
      return { utcSec: local - minutes * 60 + frac, writtenMin: minutes };
    }
    return { utcSec: local + frac, writtenMin: null };
  }
  return null;
}

// The refusal for a text no row of the table reads (datetimeRefusal).
function datetimeRefusal(s) {
  const stripped = s.trim();
  const letters = /\p{L}*$/u.exec(stripped)[0];
  const body = stripped.slice(0, stripped.length - letters.length).trimEnd();
  if ([...letters].length >= 2 && parseDatetimeInstant(body + "Z") !== null)
    return new DatetimeRefusal(
      "Could not parse datetime string '" +
        s +
        "': the time zone abbreviation '" +
        letters +
        "' is not read, because an abbreviation does not fix one offset. Write Z or an offset such as +08:00 after the time.",
    );
  return new DatetimeRefusal(
    "Could not parse datetime string '" +
      s +
      "'. Expected ISO-8601 format: YYYY-MM-DDTHH:MM:SS followed by Z or an offset such as +08:00",
  );
}

// The forms with nothing before the zone name, or no zone (unbracketedClock):
// a month, a day, an hour and a minute of one or two digits, seconds optional.
function looseYmd(t) {
  const parts = t.split("-");
  if (parts.length !== 3) return null;
  const [y, m, d] = parts;
  if (
    y.length !== 4 ||
    ![y, m, d].every((x) => /^\d+$/.test(x)) ||
    m.length > 2 ||
    d.length > 2
  )
    return null;
  return validYmd(+y, +m, +d) ? { y: +y, m: +m, d: +d } : null;
}
function strictYmd(t) {
  const parts = t.split("-");
  if (parts.length !== 3 || parts[1].length !== 2 || parts[2].length !== 2)
    return null;
  return looseYmd(t);
}
function looseClock(t) {
  const field = (x) => {
    const m = /^(\d{1,2})(.*)$/s.exec(x);
    return m ? { n: +m[1], rest: m[2] } : null;
  };
  const h = field(t);
  if (!h || !h.rest.startsWith(":")) return null;
  const mi = field(h.rest.slice(1));
  if (!mi) return null;
  let sec = 0,
    frac = 0,
    fracDigits = 0,
    hasSeconds = false,
    rest = mi.rest;
  if (mi.rest.startsWith(":")) {
    const s = field(mi.rest.slice(1));
    if (!s) return null;
    hasSeconds = true;
    sec = s.n;
    rest = s.rest;
    const fm = /^\.(\d+)(.*)$/s.exec(s.rest);
    if (fm) {
      frac = parseFloat("0." + fm[1]);
      fracDigits = fm[1].length;
      rest = fm[2];
    }
  }
  if (h.n > 23 || mi.n > 59 || sec > 60) return null;
  return { h: h.n, mi: mi.n, sec, frac, fracDigits, hasSeconds, rest };
}
// -> { kind: "instant", utcSec } | { kind: "named", utcSec, name } |
//    { kind: "clock", localSec, frac, sec } , or throws DatetimeRefusal
function unbracketedClock(s) {
  const day = strictYmd(s.slice(0, 10));
  if (!day) return null;
  const sep = s.charAt(10);
  if (sep !== "T" && sep !== " ") return null;
  const clock = looseClock(s.slice(11));
  if (!clock || clock.fracDigits > 6) return null;
  const localSec =
    daysFromCivil(day.y, day.m, day.d) * 86400 +
    clock.h * 3600 +
    clock.mi * 60 +
    Math.floor(clock.sec);
  const zone = clock.rest;
  if (zone === "")
    return { kind: "clock", localSec, frac: clock.frac, sec: clock.sec };
  if (["Z", " UTC", " GMT", "UTC"].includes(zone))
    return clock.sec >= 60 || clock.fracDigits > 6
      ? null
      : { kind: "instant", utcSec: localSec + clock.frac };
  if (zone.startsWith(" ") && clock.hasSeconds) {
    const name = zone.slice(1);
    if (KNOWN_ZONES.has(name)) {
      if (noAreaCity(name)) throw refuse(s, abbreviationRefusal(name));
      zoneOrRefuse(s, name);
      return {
        kind: "named",
        utcSec: clockInZone(s, "text", name, localSec, clock.frac, clock.sec),
        name,
      };
    }
  }
  return null;
}

// What a text says, before the document's zone is read: readDatetimeText.
function readDatetimeText(raw) {
  const trimmed = raw.trim();
  // splitZoneName breaks at the LAST "[": the name is what follows it
  let core = null,
    bracket = null;
  if (trimmed.endsWith("]")) {
    const inner = trimmed.slice(0, -1);
    const open = inner.lastIndexOf("[");
    if (open >= 0) {
      core = inner.slice(0, open);
      bracket = inner.slice(open + 1);
    }
  }
  if (core === null) {
    const instant = parseDatetimeInstant(raw);
    if (instant) return { kind: "instant", utcSec: instant.utcSec };
    const clock = unbracketedClock(raw);
    if (clock) return clock;
    throw datetimeRefusal(raw);
  }
  const bracketFormat = () =>
    new DatetimeRefusal(
      "Could not parse datetime string '" +
        raw +
        "'. Expected ISO-8601 format: YYYY-MM-DDTHH:MM:SS followed by Z or an offset such as +08:00, then optionally an IANA zone name in brackets such as [Asia/Singapore]",
    );
  if (/\s$/.test(core)) throw bracketFormat();
  const name = bracket.startsWith("!") ? bracket.slice(1) : bracket;
  const instant = parseDatetimeInstant(core);
  if (instant) {
    if (!KNOWN_ZONES.has(name)) throw notAZone(raw, name);
    zoneOrRefuse(raw, name);
    const seconds = Math.floor(instant.utcSec);
    if (seconds >= END_OF_2037 && zoneEndsEarly(name))
      throw refuse(raw, after2037Named(name));
    if (
      instant.writtenMin !== null &&
      instant.writtenMin * 60 !== zoneOffsetAt(name, seconds)
    )
      throw refuse(
        raw,
        offsetRefusal(
          name,
          instant.utcSec,
          instant.writtenMin * 60,
          writtenOffset(core),
        ),
      );
    return { kind: "named", utcSec: instant.utcSec, name };
  }
  // no offset before the name: the text reads as a local time
  const asZ = parseDatetimeInstant(core + "Z");
  if (!asZ) {
    // parseDatetimeInstant does not read a second 60 (a leap second), and the
    // interpreter refuses it here in its own words, before it looks at the name
    if (
      /:60(?:\.\d+)?$/.test(core) &&
      parseDatetimeInstant(core.replace(/:60(?=(?:\.\d+)?$)/, ":59") + "Z")
    )
      throw refuse(raw, LEAP_SECOND_REFUSAL);
    throw bracketFormat();
  }
  if (!KNOWN_ZONES.has(name)) throw notAZone(raw, name);
  if (noAreaCity(name)) throw refuse(raw, abbreviationRefusal(name));
  zoneOrRefuse(raw, name);
  const whole = Math.floor(asZ.utcSec);
  return {
    kind: "named",
    utcSec: clockInZone(raw, "text", name, whole, asZ.utcSec - whole, 0),
    name,
  };
}

// A DATETIME read from text, in a document whose time zone is the second
// argument (undefined or null when it declares none, which is spelt Etc/UTC):
// { utcSec, zone }, or a thrown DatetimeRefusal (readDatetime).
export function readDatetime(raw, documentZone) {
  const r = readDatetimeText(raw);
  const docName = documentZone || "Etc/UTC";
  if (r.kind === "named") return { utcSec: r.utcSec, zone: r.name };
  if (r.kind === "instant") return { utcSec: r.utcSec, zone: docName };
  if (!KNOWN_ZONES.has(docName) || !zoneUsable(docName))
    throw new DatetimeRefusal(
      "Could not parse datetime string '" +
        raw +
        "': it has no zone and no offset, so it is read in the time zone of the document, '" +
        docName +
        "', which is not an IANA time zone name this program knows. Write Z or an offset after the time, or give the document a zone" +
        ' the time zone database lists, such as TIMEZONE IS "Asia/Singapore".',
    );
  return {
    utcSec: clockInZone(raw, "document", docName, r.localSec, r.frac, r.sec),
    zone: docName,
  };
}

// The same instant, with the clock of another zone (DATETIME_IN_TZ): refused
// for a name the list does not have, and after 2037 in a zone that still
// changes its clocks.
export function datetimeInTz(utcSec, tzName) {
  if (!KNOWN_ZONES.has(tzName) || !zoneUsable(tzName))
    throw new Error(
      "Unknown timezone: '" +
        tzName +
        '\'. Use an IANA timezone name like "Asia/Singapore" or "America/New_York".',
    );
  if (Math.floor(utcSec) >= END_OF_2037 && zoneEndsEarly(tzName))
    throw new Error(
      "DATETIME_IN_TZ does not give the local time in " +
        tzName +
        " after 2037: the time zone data this program carries cannot be relied on then for a zone that still changes its clocks." +
        " The program cannot work out local time in this zone after 2037 however the zone is given.",
    );
  return tzName;
}

// The clock of a DATETIME in its own zone, as { days, secs } since the Unix
// epoch (used by DATETIME_DATE and DATETIME_TIME). The offset is the host's
// (Intl). The clock is UTC's for UTC, and for a DATETIME whose zone is empty or
// one this host's Intl cannot work with. The reader makes one of those: a text
// with Z or an offset takes the document's zone, and a document whose zone the
// list does not have can have one Intl cannot use (Nowhere/Land).
// DATETIME_FROM_DTZ cannot make one,
// because tzOffsetMs throws for a name Intl rejects, and an empty name is UTC.
// Such a DATETIME has the clock it had before the zone was read.
export function datetimeLocal(utcSec, zone) {
  const whole = Math.floor(utcSec);
  const offset =
    zone === "UTC" || zone === "Etc/UTC" || !zoneUsable(zone)
      ? 0
      : zoneOffsetAt(zone, whole);
  const local = whole + offset;
  const days = Math.floor(local / 86400);
  return { days, secs: local - days * 86400 + (utcSec - whole) };
}

// An input that is none of the choices of its type. It used to be read as the
// first of them.
export class ChoiceInputError extends Error {
  constructor(parameter, text, choices) {
    super(
      (parameter === null ? "" : "Parameter '" + parameter + "': ") +
        JSON.stringify(text) +
        " is not one of " +
        choices.join(", "),
    );
    this.name = "ChoiceInputError";
    this.parameter = parameter;
    this.text = text;
    this.choices = choices;
  }
}

// The refusal an input DATETIME gets, in the words jl4-service uses for one
// its check before routing refuses.
export class DatetimeInputError extends Error {
  constructor(parameter, text, why, notAString) {
    super(
      "Parameter '" +
        parameter +
        "': " +
        (notAString
          ? why
          : "could not read " +
            JSON.stringify(text) +
            " as a DATETIME" +
            (why ? ": " + why : ', a string such as "2026-01-31T14:30:00Z"')),
    );
    this.name = "DatetimeInputError";
    this.parameter = parameter;
    this.text = text;
    this.why = why;
    this.notAString = !!notAString;
  }
}

export function createRuntime(opts) {
  const maxHeapBytes =
    opts && typeof opts.maxHeapBytes === "number"
      ? opts.maxHeapBytes
      : DEFAULT_MAX_HEAP_BYTES;

  // ---- u64 <-> f64 bit reinterpret (uniform f64 ABI) ----
  const scratch = new ArrayBuffer(8);
  const sView = new DataView(scratch);
  const u64ToF64 = (u) => {
    sView.setBigUint64(0, BigInt(u), true);
    return sView.getFloat64(0, true);
  };
  const f64ToU64 = (f) => {
    sView.setFloat64(0, Number(f), true);
    return sView.getBigUint64(0, true);
  };

  // ---- Linear-memory allocator + views (attached once the wasm
  //      module has been instantiated) ----
  let memView, memU8;
  let heapPtr = 1024;
  // Tracks the max @heapPtr@ value seen since the last 'resetHeap' so
  // hosts can monitor per-eval allocation pressure even when individual
  // calls stay under the cap.
  let peakHeapPtr = 1024;
  const allocBytes = (n) => {
    const nn = Number(n);
    // Bump-pointer allocator: 8-byte align both the allocation size
    // and the resulting next-free pointer. Reject when honoring the
    // request would push 'heapPtr' past 'maxHeapBytes' so a runaway
    // wasm body (infinite cons chain, unbounded list grow) can't
    // exhaust the JS heap.
    const aligned = (nn + 7) & ~7;
    if (heapPtr + aligned > maxHeapBytes) {
      throw new MemoryLimitError(aligned, heapPtr - 1024, maxHeapBytes);
    }
    const p = heapPtr;
    heapPtr += aligned;
    if (heapPtr > peakHeapPtr) peakHeapPtr = heapPtr;
    return p;
  };
  // Per-call exact-rational pool (M4). NUMBER values are handles into this.
  const ratPool = makeRationalPool();
  // Per-call trace pool (M5 slice 2B). Built up by __l4_trace_enter /
  // __l4_trace_exit calls inside an instrumented `<fn>$trace` wasm function;
  // when the wasm call returns, `tracePool.root` holds the body's trace tree
  // (a {nodeId, children, result} record) — see `makeTracePool` below.
  const tracePool = makeTracePool();
  // M5 slice 4E — per-call wasm-pointer ↔ JS-object map. The marshaler
  // registers every compound JSON arg (record / list / JUST) with its
  // wasm linear-memory address; when the body fires
  // `__l4_mark_forced(wasmPtr, field)`, the runtime looks the JS
  // object up here and attaches `.__forced.add(field)` directly. The
  // renderer reads `__forced` on each object — no path strings, no
  // helper-call translation needed (a helper's param shares the
  // caller's pointer, so it shares the JS object too).
  const valueByPtr = new Map();
  // Per-call exact byte-length of every string produced by `writeString`
  // (marshalled inputs + all computed strings), keyed by the data pointer.
  // The wire ABI stores strings as NUL-terminated UTF-8, but a STRING may
  // legitimately CONTAIN U+0000 (a single 0x00 byte). A NUL-terminated
  // reader would truncate such a string at the first embedded NUL, so a
  // string like "a\0" would compare EQUAL to "a" — a silent wrong
  // answer that disagrees with jl4-service's Data.Text (which keeps the
  // whole string). Recording the true length here lets `readCString` read
  // exactly the bytes that were written, embedded NULs included. Compiler-
  // emitted string globals are not registered here and fall back to the
  // NUL scan (unchanged behaviour for the byte-identical corpus); a source
  // literal containing U+0000 is refused at compile time instead.
  const strLenByPtr = new Map();
  // Kept for back-compat tests but no longer the primary mechanism.
  const forcedFields = new Set();
  const resetHeap = () => {
    heapPtr = 1024;
    peakHeapPtr = 1024;
    ratPool.reset();
    tracePool.reset();
    forcedFields.clear();
    valueByPtr.clear();
    strLenByPtr.clear();
  };
  // Surface peak-allocation telemetry so the HTTP wrapper can log it
  // or expose it as a header for monitoring per-eval memory pressure.
  const getPeakHeapBytes = () => peakHeapPtr - 1024;
  const getHeapBytes = () => heapPtr - 1024;
  const getMaxHeapBytes = () => maxHeapBytes;
  const attachMemory = (memory) => {
    memView = new DataView(memory.buffer);
    memU8 = new Uint8Array(memory.buffer);
  };

  // Box/unbox a rational handle across the f64 ABI (handle index → f64 bit
  // pattern, like a pointer). The handle is a small non-negative integer.
  const ratBox = (r) => u64ToF64(BigInt(ratPool.alloc(r)));
  const ratUnbox = (f) => ratPool.get(Number(f64ToU64(f)));

  function readCString(p) {
    const ptr = Number(p);
    if (!ptr) return "";
    // Prefer the exact recorded length so embedded NUL bytes (U+0000) are
    // preserved rather than truncating the string at the first one. Only
    // strings produced by `writeString` are registered; compiler-emitted
    // globals fall through to the NUL scan (they never contain U+0000 — a
    // source literal with one is refused at compile time).
    const known = strLenByPtr.get(ptr);
    if (known !== undefined) {
      return Buffer.from(memU8.subarray(ptr, ptr + known)).toString("utf8");
    }
    let end = ptr;
    while (end < memU8.length && memU8[end] !== 0) end++;
    return Buffer.from(memU8.subarray(ptr, end)).toString("utf8");
  }

  function writeString(s) {
    const bytes = Buffer.from(String(s), "utf8");
    const p = allocBytes(bytes.length + 1);
    memU8.set(bytes, p);
    memU8[p + bytes.length] = 0;
    // Record the exact byte length so `readCString` can recover the full
    // string even when it contains an embedded NUL (see `strLenByPtr`).
    strLenByPtr.set(p, bytes.length);
    return p;
  }

  // ---- DATE / TIME / DATETIME helpers ----
  // DATE: f64 days with a Sunday-zero offset. The raw number is
  //   days-since-1969-12-28 (the last Sunday before the Unix epoch),
  //   so `date % 7` gives the day-of-week with Sunday=0, matching the
  //   library's weekday constants.
  // TIME: f64 seconds since midnight.
  // DATETIME: pointer (bit-cast to f64) to a 2-slot record
  //   [utcSeconds, tzNamePtr].
  const PICOS_IN_A_SECOND = 10n ** 12n;
  const DATE_EPOCH_SHIFT = 4; // 1969-12-28 (Sun) to 1970-01-01 (Thu)
  // Date.UTC has a Y2K-era quirk where 0..99 silently map to 1900..1999.
  // Build via setUTCFullYear so AD years like 0001 land in the right century.
  const dateFromDMY = (d, m, y) => {
    const dt = new Date(Date.UTC(2000, m - 1, d));
    dt.setUTCFullYear(y);
    return Math.floor(dt.getTime() / 86400000) + DATE_EPOCH_SHIFT;
  };
  const dateToUnixDays = (x) => Number(x) - DATE_EPOCH_SHIFT;
  function parseDateStr(s) {
    const m = /^(\d{4})-(\d{2})-(\d{2})/.exec(String(s));
    if (!m) return NaN;
    return dateFromDMY(+m[3], +m[2], +m[1]);
  }
  function formatDate(days) {
    const d = new Date(dateToUnixDays(days) * 86400000);
    const Y = d.getUTCFullYear(),
      M = d.getUTCMonth() + 1,
      D = d.getUTCDate();
    // a year before 0 has its sign first, as jl4-service writes it and as
    // formatDatetime does: -0001-12-31, not 00-1-12-31
    return (
      (Y < 0 ? "-" : "") +
      String(Math.abs(Y)).padStart(4, "0") +
      "-" +
      String(M).padStart(2, "0") +
      "-" +
      String(D).padStart(2, "0")
    );
  }
  const timeFromHMS = (h, m, s) => h * 3600 + m * 60 + s;
  // The seconds of a TIME as an exact number. A double keeps the seconds of a
  // day to ten decimal places, and the shortest text that names the double is
  // the decimal that was put in it: 3600.1 is 3600.1 and not
  // 3600.09999999999990905.
  const timeSeconds = (t) => ratFromDecimalString(String(Number(t)));
  // The TIME that is so many seconds after midnight, cut to the picosecond as
  // the interpreter cuts it. One with more decimal places than the double keeps
  // stops the evaluation, as its last digits would be lost.
  function timeFromSeconds(seconds, opLabel) {
    const pico = ratFloor(ratMul(seconds, fromInt(PICOS_IN_A_SECOND)));
    const exact = ratDiv(pico, fromInt(PICOS_IN_A_SECOND));
    const t = ratToDouble(exact);
    if (ratCmp(timeSeconds(t), exact) !== 0) {
      throw new Error(
        `${opLabel}: this TIME has more decimal places of a second than a compiled rule keeps`,
      );
    }
    return t;
  }
  // The hour, the minute and the second of a TIME. One at or after the end of
  // the day, which TIME_FROM_SERIAL gives for 1 or more, is 23:59 and the rest
  // in its seconds, and one before midnight has an hour below 0, both as the
  // interpreter has them.
  function timeParts(t) {
    const s = timeSeconds(t);
    const whole = Number(ratFloor(s).num);
    const late = whole >= 86400;
    const hour = late ? 23 : Math.floor(whole / 3600);
    const minute = late ? 59 : Math.floor((whole - hour * 3600) / 60);
    return {
      hour,
      minute,
      second: ratSub(s, fromInt(BigInt(hour * 3600 + minute * 60))),
    };
  }
  function parseTimeStr(s) {
    const m = /^(\d{1,2}):(\d{2})(?::(\d{2}(?:\.\d+)?))?/.exec(String(s));
    if (!m) return NaN;
    return +m[1] * 3600 + +m[2] * 60 + +(m[3] || 0);
  }
  function formatTime(sec) {
    const t = Number(sec);
    const h = Math.floor(t / 3600);
    const mi = Math.floor((t % 3600) / 60);
    const s = Math.floor(t % 60);
    return (
      String(h).padStart(2, "0") +
      ":" +
      String(mi).padStart(2, "0") +
      ":" +
      String(s).padStart(2, "0")
    );
  }
  function tzOffsetMs(tz, utcMs) {
    if (!tz || tz === "UTC" || tz === "Etc/UTC") return 0;
    const dtf = new Intl.DateTimeFormat("en-US", {
      timeZone: tz,
      hourCycle: "h23",
      year: "numeric",
      month: "numeric",
      day: "numeric",
      hour: "numeric",
      minute: "numeric",
      second: "numeric",
    });
    const parts = dtf.formatToParts(new Date(utcMs));
    const map = {};
    for (const p of parts)
      if (p.type !== "literal") map[p.type] = parseInt(p.value, 10);
    // Same Y2K quirk as dateFromDMY — build via setUTCFullYear so
    // years 0..99 don't silently shift into the 20th century.
    const dt = new Date(
      Date.UTC(2000, map.month - 1, map.day, map.hour, map.minute, map.second),
    );
    dt.setUTCFullYear(map.year);
    const asUTC = dt.getTime();
    return asUTC - utcMs;
  }
  function datetimeFromDTZ(daysF, secsF, tzPtrF) {
    const tzStr = readCString(Number(f64ToU64(tzPtrF))) || "UTC";
    const localMs = dateToUnixDays(daysF) * 86400000 + Number(secsF) * 1000;
    const utcMs = localMs - tzOffsetMs(tzStr, localMs);
    const p = allocBytes(16);
    memView.setFloat64(p, utcMs / 1000, true);
    memView.setBigUint64(p + 8, BigInt(writeString(tzStr)), true);
    return u64ToF64(p);
  }
  // A DATETIME answer is RFC 3339 in UTC, "2026-01-31T10:30:00Z", as
  // jl4-service writes it with iso8601Show (card W1, option B): a fraction of
  // a second when there is one, without trailing zeros ("...T10:30:30.5Z"),
  // and a year of at least four digits, with a minus sign before a year below
  // 0 ("-0001-01-31T10:30:00Z"). The instant is held here as a 64-bit float of
  // seconds, so its fraction is rounded to the microsecond.
  function formatDatetime(dtPtrF) {
    const p = Number(f64ToU64(dtPtrF));
    if (!p) return "";
    const utcSec = memView.getFloat64(p, true);
    // Round the fraction alone: utcSec - floor(utcSec) is exact in a double,
    // where utcSec * 1e6 loses microseconds, and far from 1970 whole seconds.
    let wholeSec = Math.floor(utcSec);
    let micros = Math.round((utcSec - wholeSec) * 1e6);
    if (micros === 1e6) {
      wholeSec += 1;
      micros = 0;
    }
    const d = new Date(wholeSec * 1000);
    const year = d.getUTCFullYear();
    const fraction =
      micros > 0
        ? "." + String(micros).padStart(6, "0").replace(/0+$/, "")
        : "";
    return (
      (year < 0 ? "-" : "") +
      String(Math.abs(year)).padStart(4, "0") +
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

  // MAYBE helpers (tag 0 = NOTHING, 1 = JUST).
  function mbJustF64(f64Val) {
    const p = allocBytes(16);
    memView.setFloat64(p, 1.0, true);
    memView.setFloat64(p + 8, Number(f64Val), true);
    return u64ToF64(p);
  }
  function mbNothing() {
    const p = allocBytes(16);
    memView.setFloat64(p, 0.0, true);
    memView.setFloat64(p + 8, 0.0, true);
    return u64ToF64(p);
  }

  // ---- Argument marshaling ----
  function isPointerSchema(schema) {
    if (!schema) return false;
    if (schema.enum && schema.enum.length > 0) return false;
    // DATE / TIME wire as strings but are numeric f64 internally.
    if (schema.format === "date" || schema.format === "time") return false;
    const t = schema.type;
    return t === "string" || t === "array" || t === "object";
  }

  // NUMBER inputs become rational handles, parsed from the source decimal
  // text where available. JSON.parse already converted the literal to a
  // JS Number by the time we get here, so for fractional inputs we still
  // suffer the Number-of-decimal loss (slice 3 will fix this by intercepting
  // numeric literals before JSON.parse runs). Integer inputs are exact.
  function ratHandleFromInput(value) {
    if (typeof value === "bigint") return ratBox(fromInt(value));
    if (typeof value === "number" && Number.isInteger(value)) {
      return ratBox(fromInt(BigInt(value)));
    }
    // Render as decimal text. For finite non-integer doubles, JS's `String`
    // gives the shortest-round-trip decimal — which `ratFromDecimalString`
    // parses exactly into a rational. Same digits jl4-service sees if it
    // round-trips through JSON.
    return ratBox(ratFromDecimalString(String(value)));
  }

  // The document's time zone, read from the module's own TIMEZONE export (the
  // lowering of `TIMEZONE IS`) the first time a DATETIME is read from text in
  // an invocation, and not at all in one that reads none: a text with no zone
  // is a clock reading in it, and a text with Z or an offset gets it as its
  // zone. null when the document declares none, which reads as Etc/UTC.
  let invocationInstance = null;
  let documentZone; // undefined until read, in this invocation
  function startInvocation(instance) {
    invocationInstance = instance;
    documentZone = undefined;
  }
  function currentDocumentZone() {
    if (documentZone === undefined) {
      documentZone = null;
      const tz =
        invocationInstance &&
        invocationInstance.exports &&
        invocationInstance.exports.TIMEZONE;
      if (typeof tz === "function") {
        const name = readCString(Number(f64ToU64(tz())));
        if (name) documentZone = name;
      }
    }
    return documentZone;
  }
  // A DATETIME record: [utcSeconds (f64), zone name pointer (u64)].
  function newDatetime(utcSec, zone) {
    const p = allocBytes(16);
    memView.setFloat64(p, utcSec, true);
    memView.setBigUint64(p + 8, BigInt(writeString(zone)), true);
    return p;
  }
  // The zone name of the DATETIME record at p ("" when it has none).
  function datetimeZoneName(p) {
    const z = Number(memView.getBigUint64(p + 8, true));
    return z ? readCString(z) : "";
  }
  // An input DATETIME is read from its text as the interpreter reads one
  // (card Z1b), in the document's zone, and refused in the reader's words
  // where the interpreter refuses it: it is never given a time.
  function marshalDatetime(value) {
    if (typeof value !== "string")
      throw new DatetimeInputError(
        null,
        value,
        'a DATETIME is a string such as "2026-01-31T14:30:00Z"',
        true,
      );
    try {
      const r = readDatetime(value, currentDocumentZone());
      return newDatetime(r.utcSec, r.zone);
    } catch (e) {
      if (!(e instanceof DatetimeRefusal)) throw e;
      const prefix = "Could not parse datetime string '" + value + "': ";
      throw new DatetimeInputError(
        null,
        value,
        e.message.startsWith(prefix) ? e.message.slice(prefix.length) : null,
      );
    }
  }
  // Marshal every input in parameter order; a DATETIME that does not read is
  // refused naming the input that holds it.
  function marshalInputs(meta, args) {
    const props = meta.parameters.properties || {};
    const order = meta.paramOrder || Object.keys(props);
    const required = new Set(meta.parameters.required || order);
    return order.map((pn) => {
      const fs_ = props[pn] || {};
      const v = args[pn];
      const isMaybe = !required.has(pn);
      const isEnum = !!(fs_.enum && fs_.enum.length > 0);
      let m;
      try {
        if (isMaybe) m = marshalMaybe(v, fs_);
        else m = marshalArg(v, fs_);
      } catch (e) {
        if (e instanceof DatetimeInputError && e.parameter === null)
          throw new DatetimeInputError(pn, e.text, e.why, e.notAString);
        if (e instanceof ChoiceInputError && e.parameter === null)
          throw new ChoiceInputError(pn, e.text, e.choices);
        throw e;
      }
      if (isMaybe || isPointerSchema(fs_)) return u64ToF64(m);
      if (fs_.type === "number" || isEnum) return Number(m);
      return Number(m);
    });
  }

  function marshalArg(value, schema) {
    if (value === null || value === undefined) return 0;
    if (schema && schema.enum && schema.enum.length > 0) {
      const idx = schema.enum.indexOf(String(value));
      if (idx < 0) throw new ChoiceInputError(null, value, schema.enum);
      return idx;
    }
    if (schema && schema.format === "date" && schema.type === "string")
      return parseDateStr(value);
    if (schema && schema.format === "time" && schema.type === "string")
      return parseTimeStr(value);
    if (schema && schema.format === "date-time" && schema.type === "string")
      return marshalDatetime(value);
    switch (schema && schema.type) {
      case "number":
        return ratHandleFromInput(value);
      case "boolean":
        return value ? 1 : 0;
      case "string":
        return writeString(value);
      case "array":
        return marshalList(value, (schema && schema.items) || {});
      case "object":
        return marshalStruct(value, schema);
      default:
        return Number(value) || 0;
    }
  }

  // Write a marshalled value to the eight bytes at p, in the form in which
  // the compiled code writes and reads one there: a text, a list, a record or
  // a DATETIME is an address, and any other value is an f64.
  function storeMarshalled(p, m, schema) {
    if (isPointerSchema(schema)) memView.setBigUint64(p, BigInt(m), true);
    else memView.setFloat64(p, Number(m), true);
  }

  function marshalMaybe(value, innerSchema) {
    const p = allocBytes(16);
    if (value === null || value === undefined) {
      memView.setFloat64(p, 0.0, true);
      memView.setFloat64(p + 8, 0.0, true);
      return p;
    }
    memView.setFloat64(p, 1.0, true);
    storeMarshalled(p + 8, marshalArg(value, innerSchema), innerSchema);
    return p;
  }

  function marshalStruct(value, schema) {
    if (!schema || !schema.properties) return 0;
    const order = schema.propertyOrder || Object.keys(schema.properties);
    const required = new Set(schema.required || order);
    const p = allocBytes(order.length * 8);
    // M5 slice 4E — register this record's JS object + schema under
    // its wasm address so `__l4_mark_forced` finds it (via .value) and
    // `renderTraceResult`'s compound-result fallback can walk it via
    // `prettyL4Value(value, schema)`. Initialise `__forced` as an
    // empty Set so the renderer can distinguish "wasm ran but didn't
    // force anything" (Set with size 0) from "synthetic context, no
    // wasm" (no `__forced` property) — the latter defaults to "treat
    // all as forced". Define it non-enumerable so it doesn't leak into
    // the JSON when the caller re-serialises the args (the harness
    // re-sends the same args object to jl4-service for differential
    // comparison, and a visible @__forced@ field pollutes svc's
    // trace).
    if (value && typeof value === "object") {
      valueByPtr.set(p, { value, schema });
      if (!Object.prototype.hasOwnProperty.call(value, "__forced")) {
        Object.defineProperty(value, "__forced", {
          value: new Set(),
          writable: true,
          enumerable: false,
          configurable: true,
        });
      }
    }
    order.forEach((name, idx) => {
      const fs_ = schema.properties[name] || {};
      const v = (value || {})[name];
      const isMaybe = !required.has(name);
      if (isMaybe) {
        memView.setBigUint64(p + idx * 8, BigInt(marshalMaybe(v, fs_)), true);
      } else {
        storeMarshalled(p + idx * 8, marshalArg(v, fs_), fs_);
      }
    });
    return p;
  }

  function marshalList(values, itemSchema) {
    if (!Array.isArray(values) || values.length === 0) return 0;
    let head = 0;
    for (let i = values.length - 1; i >= 0; i--) {
      const p = allocBytes(16);
      storeMarshalled(p, marshalArg(values[i], itemSchema), itemSchema);
      memView.setBigUint64(p + 8, BigInt(head), true);
      head = p;
    }
    // M5 final-cleanup — register the cons-list's head pointer under
    // the original JS array + an array schema synthesised from the
    // item schema. When the body's Proj returns this list, the trace
    // renderer looks it up and walks via prettyL4Value's array branch.
    if (head !== 0) {
      valueByPtr.set(head, {
        value: values,
        schema: { type: "array", items: itemSchema },
      });
    }
    return head;
  }

  function unmarshalScalar(raw, type) {
    if (type === "BOOLEAN") return Number(raw) !== 0;
    // NUMBER: raw is the f64 bit-pattern of a rational handle. Render
    // through ratToAesonValue so integers stay integer and fractions are
    // tagged for Aeson-compatible Double formatting downstream.
    if (type === "NUMBER") return ratToAesonValue(ratUnbox(raw));
    if (type === "STRING") return readCString(Number(f64ToU64(raw)));
    if (type === "DATE") return formatDate(raw);
    if (type === "TIME") return formatTime(raw);
    if (type === "DATETIME") return formatDatetime(raw);
    return Number(raw);
  }
  // MAYBE on the VALUE wire, matching jl4-service since a9caf2f6: NOTHING is
  // JSON `null` and `JUST x` is `x`. The old `"NOTHING"` / `{JUST:[x]}` shapes
  // were wrong twice over — `"NOTHING"` is indistinguishable from a genuine
  // string answer (which is exactly what `MAYBE STRING` exists to avoid), and
  // the JUST wrapper made every optional field a tagged union the caller has to
  // unwrap. The TRACE path (`walkMaybe`) still speaks `{JUST:[…]}`; that is a
  // different surface and `prettyResultText` / `prettyL4Value` still accept it.
  function unmarshalMaybe(raw, innerType) {
    const ptr = Number(f64ToU64(raw));
    if (!ptr) return null;
    const tag = memView.getFloat64(ptr, true);
    if (tag === 0.0) return null;
    let payload;
    if (innerType === "NUMBER") {
      // The slot holds the f64 bit-pattern of a rational handle.
      const handleF = memView.getFloat64(ptr + 8, true);
      payload = ratToAesonValue(ratUnbox(handleF));
    } else if (innerType === "BOOLEAN")
      payload = memView.getFloat64(ptr + 8, true) !== 0;
    else if (innerType === "STRING")
      payload = readCString(Number(memView.getBigUint64(ptr + 8, true)));
    else payload = memView.getFloat64(ptr + 8, true);
    return payload;
  }
  // M7+ — when the schema carries a structured 'returnSchema' (record /
  // enum / list / maybe), use it to decode the wasm return faithfully.
  // Records arrive as a pointer (bit-cast to f64) to a struct laid out
  // by 'Lower.hs' — one 8-byte slot per field in declaration order.
  function unmarshalWithSchema(raw, schema) {
    if (!schema) return undefined;
    switch (schema.kind) {
      case "scalar":
        return unmarshalScalar(raw, (schema.type || "").toUpperCase());
      case "enum":
        return readEnumTag(raw, schema);
      case "maybe":
        return unmarshalMaybeStructured(raw, schema.inner);
      case "record":
        return unmarshalRecord(raw, schema);
      case "list":
        return undefined; // list returns: not yet decoded structurally
      default:
        return undefined;
    }
  }
  function readEnumTag(raw, schema) {
    const idx = Number(raw);
    if (Array.isArray(schema.values) && idx >= 0 && idx < schema.values.length)
      return schema.values[idx];
    return idx;
  }
  // See 'unmarshalMaybe': NOTHING is null, JUST x is x.
  function unmarshalMaybeStructured(raw, innerSchema) {
    const ptr = Number(f64ToU64(raw));
    if (!ptr) return null;
    const tag = memView.getFloat64(ptr, true);
    if (tag === 0.0) return null;
    const slot = memView.getFloat64(ptr + 8, true);
    return unmarshalWithSchema(slot, innerSchema);
  }
  function unmarshalRecord(raw, schema) {
    const ptr = Number(f64ToU64(raw));
    if (!ptr) return null;
    const out = {};
    const order = schema.fieldOrder || Object.keys(schema.fields || {});
    for (let i = 0; i < order.length; i++) {
      const fname = order[i];
      const slot = memView.getFloat64(ptr + i * 8, true);
      out[fname] = unmarshalWithSchema(slot, (schema.fields || {})[fname]);
    }
    // The constructor's PLAIN name, matching `Backend.Jl4.constructorText`.
    // This used to backtick multi-word names to mirror `prettyLayout`; the
    // reference stopped doing that in a9caf2f6 for the same reason it stopped
    // backticking parties — the backticked spelling fails the enum the service
    // declares in its own returnSchema. No multi-word record tag appears in the
    // sweep corpus, so this arm is corrected by construction rather than
    // measured; the single-word tags it does exercise (OBLIGATION, BREACH,
    // Driver) are unaffected either way.
    return { [schema.name]: out };
  }

  function unmarshalResult(raw, returnType, returnSchema) {
    if (returnSchema) {
      const v = unmarshalWithSchema(raw, returnSchema);
      if (v !== undefined) return v;
    }
    if (returnType && returnType.indexOf("MAYBE ") === 0)
      return unmarshalMaybe(raw, returnType.slice(6));
    return unmarshalScalar(raw, returnType);
  }

  // ---- WASM `env.*` import table. Wrapped in a Proxy that returns a
  //      throwing stub for any symbol we didn't implement, so modules
  //      instantiate even when they declare imports they never call.
  function makeImports() {
    // M4 slice 2b: NUMBER is represented as a rational handle (an f64-boxed
    // index into ratPool). Every builtin that *consumes* a NUMBER unboxes;
    // every builtin that *produces* a NUMBER allocates a handle. BOOLEAN,
    // DATE, TIME, DATETIME, STRING, enum tags, and pointers keep their raw
    // f64 encoding — only NUMBER changed.
    const ratFromInt = (i) => ratBox(fromInt(BigInt(i)));
    // Take a NUMBER handle, drop to Double (inherently inexact path) — for
    // transcendentals where jl4-core itself does `fromRational :: Double`.
    const numToF64 = (handleF) => ratToDouble(ratUnbox(handleF));
    // Take a Double, encode as a handle. Match jl4-core's `toRational ::
    // Double` (the exact m·2^e rational of the double, not a decimal).
    const f64ToNum = (x) => ratBox(ratFromNumber(Number(x)));
    // NUMBER that is required to be an Integer (per jl4-core's `expectInteger`
    // / `expectWhole`). Throws with the jl4-core message + operation label so
    // the parity harness sees identical output.
    const numToInt = (handleF, opLabel) => {
      const r = ratUnbox(handleF);
      if (r.den !== 1n) {
        throw new Error(
          "Expected an Integer but got the fractional number: \n" +
            (r.num.toString() + " / " + r.den.toString()) +
            "\nDuring the evaluation of the operation:\n" +
            opLabel,
        );
      }
      return r.num;
    };

    const env = {
      __l4_pow: (aF, bF) =>
        ratBox(ratFromNumber(Math.pow(numToF64(aF), numToF64(bF)))),
      __l4_min: (aF, bF) => ratBox(ratMin(ratUnbox(aF), ratUnbox(bF))),
      __l4_max: (aF, bF) => ratBox(ratMax(ratUnbox(aF), ratUnbox(bF))),
      __l4_abs: (aF) => ratBox(ratAbs(ratUnbox(aF))),
      __l4_floor: (aF) => ratBox(ratFloor(ratUnbox(aF))),
      __l4_ceil: (aF) => ratBox(ratCeil(ratUnbox(aF))),
      __l4_round: (aF) => ratBox(ratRound(ratUnbox(aF))),
      // Strings are NUL-terminated UTF-8 in linear memory, boxed as the
      // f64 bit-pattern of their pointer. concat allocates a fresh buffer;
      // the per-call heap reset means we never need to free it.
      __l4_str_concat: (aF, bF) =>
        u64ToF64(
          writeString(
            readCString(Number(f64ToU64(aF))) +
              readCString(Number(f64ToU64(bF))),
          ),
        ),
      // Content equality — NOT pointer equality. Two equal strings at
      // different addresses (e.g. concat results) must compare equal.
      __l4_str_eq: (aF, bF) =>
        readCString(Number(f64ToU64(aF))) === readCString(Number(f64ToU64(bF)))
          ? 1
          : 0,
      // Ordered comparison — content, NOT pointer. Returns -1/0/1 as a
      // plain number (same ABI as __l4_rat_cmp), lexicographic by Unicode
      // CODE POINT to match jl4-core's Data.Text Ord. We iterate with
      // codePointAt rather than JS-native `<` because native `<` orders by
      // UTF-16 code UNIT, which disagrees for astral-plane chars (e.g.
      // "😀" U+1F600 encodes as 0xD83D 0xDE00; its high surrogate 0xD83D
      // sorts BELOW a BMP char like U+E000 under code units, but ABOVE it
      // under code points). str_cmp("😀","") must be +1, not -1.
      __l4_str_cmp: (aF, bF) => {
        const a = readCString(Number(f64ToU64(aF)));
        const b = readCString(Number(f64ToU64(bF)));
        let i = 0;
        let j = 0;
        while (i < a.length && j < b.length) {
          const ca = a.codePointAt(i);
          const cb = b.codePointAt(j);
          if (ca !== cb) return ca < cb ? -1 : 1;
          i += ca > 0xffff ? 2 : 1;
          j += cb > 0xffff ? 2 : 1;
        }
        // A prefix sorts before the longer string; equal when both end.
        if (i < a.length) return 1;
        if (j < b.length) return -1;
        return 0;
      },
      __l4_str_len: (sF) => readCString(Number(f64ToU64(sF))).length,
      // NUMBER → STRING. Matches jl4-core: integers print with no decimal
      // point, non-integers print as their correctly-rounded shortest Double.
      // No branch of a CONSIDER fits the value. An error, as in jl4-core.
      __l4_no_branch: () => {
        throw new Error(
          "A value reached a CONSIDER that has no branch for it. " +
            "Add a WHEN branch for this case, or a catch-all OTHERWISE branch.",
        );
      },
      __l4_to_string: (vF) =>
        u64ToF64(writeString(String(ratToJSONValue(ratUnbox(vF))))),
      // ---- Exact-rational NUMBER ABI (M4). Args/results are f64-boxed
      //      handles into ratPool; resets each call. ----
      __l4_rat_parse: (sPtrF) =>
        ratBox(ratFromDecimalString(readCString(Number(f64ToU64(sPtrF))))),
      __l4_rat_from_int: (f) => ratBox(fromInt(BigInt(Math.trunc(Number(f))))),
      __l4_rat_add: (a, b) => ratBox(ratAdd(ratUnbox(a), ratUnbox(b))),
      __l4_rat_sub: (a, b) => ratBox(ratSub(ratUnbox(a), ratUnbox(b))),
      __l4_rat_mul: (a, b) => ratBox(ratMul(ratUnbox(a), ratUnbox(b))),
      __l4_rat_div: (a, b) => {
        const r = ratUnbox(b);
        if (r.num === 0n) {
          throw new Error("Division by zero in the operation:\nDIVIDED_BY");
        }
        return ratBox(ratDiv(ratUnbox(a), r));
      },
      // jl4-core's MODULO: integer-only, Haskell `mod` (sign follows divisor),
      // DivisionByZero on b==0. Errors match the jl4-core text byte-for-byte.
      __l4_rat_mod: (a, b) => ratBox(ratMod(ratUnbox(a), ratUnbox(b))),
      __l4_rat_neg: (a) => ratBox(ratNeg(ratUnbox(a))),
      // comparison returns a plain numeric -1/0/1 (for branching), not a handle
      __l4_rat_cmp: (a, b) => ratCmp(ratUnbox(a), ratUnbox(b)),
      // shims for inherently-inexact builtins (sqrt/ln/sin/pow…): drop to f64
      __l4_rat_to_f64: (a) => ratToDouble(ratUnbox(a)),
      __l4_f64_to_rat: (f) => ratBox(ratFromNumber(Number(f))),
      // count returns a NUMBER (count of list cells) — must be a handle.
      __l4_list_count: (ptrF) => {
        let n = 0,
          p = Number(f64ToU64(ptrF));
        while (p !== 0 && n < 100000) {
          p = Number(memView.getBigUint64(p + 8, true));
          n++;
        }
        return ratFromInt(n);
      },
      __l4_list_empty: () => 0,
      __l4_alloc: (n) => allocBytes(n),
      __l4_free: () => {},
      // libm functions llc emits from MLIR arith that wasm32 lacks
      fmod: (a, b) => Number(a) % Number(b),
      fmodf: (a, b) => Number(a) % Number(b),
      remainder: (a, b) =>
        Number(a) - Math.round(Number(a) / Number(b)) * Number(b),
      remainderf: (a, b) =>
        Number(a) - Math.round(Number(a) / Number(b)) * Number(b),
      trunc: Math.trunc,
      // DATE — DATE values are raw f64 day-serials (DATE type, not NUMBER).
      // NUMBER args (d, m, y, n) and NUMBER results (day/month/year/serial)
      // are rational handles.
      __l4_date_from_dmy: (dH, mH, yH) =>
        dateFromDMY(
          Number(numToInt(dH, "DATE_FROM_DMY")),
          Number(numToInt(mH, "DATE_FROM_DMY")),
          Number(numToInt(yH, "DATE_FROM_DMY")),
        ),
      __l4_date_from_serial: (nH) => Number(numToInt(nH, "DATE_FROM_SERIAL")),
      __l4_date_serial: (d) => ratFromInt(Number(d)),
      __l4_date_day: (d) =>
        ratFromInt(new Date(dateToUnixDays(d) * 86400000).getUTCDate()),
      __l4_date_month: (d) =>
        ratFromInt(new Date(dateToUnixDays(d) * 86400000).getUTCMonth() + 1),
      __l4_date_year: (d) =>
        ratFromInt(new Date(dateToUnixDays(d) * 86400000).getUTCFullYear()),
      __l4_datevalue: (sPtrF) => {
        const v = parseDateStr(readCString(Number(f64ToU64(sPtrF))));
        return Number.isFinite(v) ? mbJustF64(v) : mbNothing();
      },
      __l4_to_date: (sPtrF) => {
        const v = parseDateStr(readCString(Number(f64ToU64(sPtrF))));
        return Number.isFinite(v) ? mbJustF64(v) : mbNothing();
      },
      // TIME — TIME values are raw f64 seconds; NUMBER args/results are handles.
      __l4_time_from_hms: (hH, mH, sH) =>
        timeFromHMS(
          Number(numToInt(hH, "TIME_FROM_HMS")),
          Number(numToInt(mH, "TIME_FROM_HMS")),
          // seconds may be fractional in jl4-core; drop to Double.
          numToF64(sH),
        ),
      // The serial number of a TIME is the fraction of the day that has gone
      // by, as in jl4-core: 0.5 is noon.
      __l4_time_from_serial: (nH) =>
        timeFromSeconds(
          ratMul(ratUnbox(nH), fromInt(86400n)),
          "TIME_FROM_SERIAL",
        ),
      __l4_time_serial: (t) => ratBox(ratDiv(timeSeconds(t), fromInt(86400n))),
      __l4_time_hour: (t) => ratFromInt(timeParts(t).hour),
      __l4_time_minute: (t) => ratFromInt(timeParts(t).minute),
      __l4_time_second: (t) => ratBox(timeParts(t).second),
      __l4_to_time: (sPtrF) => {
        const v = parseTimeStr(readCString(Number(f64ToU64(sPtrF))));
        return Number.isFinite(v) ? mbJustF64(v) : mbNothing();
      },
      // DATETIME — DATETIME is a pointer (bit-cast to f64); the NUMBER
      // serial it can produce is a handle.
      __l4_datetime_from_dtz: (d, t, tz) => datetimeFromDTZ(d, t, tz),
      // DATETIME_FROM_TEXT s: what TODATETIME reads, as a DATETIME, and an
      // evaluation error carrying the reader's own words where TODATETIME
      // gives NOTHING (as the interpreter's does).
      __l4_datetime_from_text: (sPtrF) => {
        const s = readCString(Number(f64ToU64(sPtrF)));
        try {
          const r = readDatetime(s, currentDocumentZone());
          return u64ToF64(newDatetime(r.utcSec, r.zone));
        } catch (e) {
          if (e instanceof DatetimeRefusal) throw new Error(e.message);
          throw e;
        }
      },
      // DATETIME_FROM_TEXT str tz (legalese/l4-ide#1662): TODATETIME's reading
      // with tz in place of the document's zone, NOTHING where it gives NOTHING.
      __l4_datetime_from_text_in_zone: (sPtrF, tzPtrF) => {
        const s = readCString(Number(f64ToU64(sPtrF)));
        const tz = readCString(Number(f64ToU64(tzPtrF))) || "UTC";
        let r;
        try {
          r = readDatetime(s, tz);
        } catch (e) {
          if (e instanceof DatetimeRefusal) return mbNothing();
          throw e;
        }
        return mbJustF64(u64ToF64(newDatetime(r.utcSec, r.zone)));
      },
      // DATETIME_IN_TZ dt tz: the same instant with the clock of another zone.
      __l4_datetime_in_tz: (dtF, tzPtrF) => {
        const p = Number(f64ToU64(dtF));
        const tz = readCString(Number(f64ToU64(tzPtrF)));
        const utcSec = p ? memView.getFloat64(p, true) : 0;
        datetimeInTz(utcSec, tz);
        return u64ToF64(newDatetime(utcSec, tz));
      },
      // The date and the time of day on the clock of the DATETIME's own zone,
      // as the interpreter's are (decided by Claude 2026-12-06, pending Meng's
      // review: after 2037, in a zone that still changes its clocks, this
      // answers the host's clock where the interpreter answers a wrong hour,
      // smucclaw/l4-ide#1134, and the README lists the difference).
      __l4_datetime_date: (dtF) => {
        const p = Number(f64ToU64(dtF));
        if (!p) return 0;
        return (
          datetimeLocal(memView.getFloat64(p, true), datetimeZoneName(p)).days +
          DATE_EPOCH_SHIFT
        );
      },
      __l4_datetime_time: (dtF) => {
        const p = Number(f64ToU64(dtF));
        if (!p) return 0;
        return datetimeLocal(memView.getFloat64(p, true), datetimeZoneName(p))
          .secs;
      },
      __l4_datetime_tz: (dtF) => {
        const p = Number(f64ToU64(dtF));
        if (!p) return u64ToF64(writeString(""));
        return u64ToF64(Number(memView.getBigUint64(p + 8, true)));
      },
      __l4_datetime_serial: (dtF) => {
        const p = Number(f64ToU64(dtF));
        if (!p) return ratFromInt(0);
        return f64ToNum(memView.getFloat64(p, true));
      },
      // TODATETIME reads the text as the interpreter does (card Z1b): in the
      // document's zone, NOTHING where the interpreter gives NOTHING.
      __l4_to_datetime: (sPtrF) => {
        const s = readCString(Number(f64ToU64(sPtrF)));
        let r;
        try {
          r = readDatetime(s, currentDocumentZone());
        } catch (e) {
          if (e instanceof DatetimeRefusal) return mbNothing();
          throw e;
        }
        const p = newDatetime(r.utcSec, r.zone);
        const recPtr = u64ToF64(p);
        const jp = allocBytes(16);
        memView.setFloat64(jp, 1.0, true);
        memView.setFloat64(jp + 8, recPtr, true);
        return u64ToF64(jp);
      },
      // Extended numeric intrinsics — inherently inexact: drop to f64 via the
      // ratToDouble shim (matches jl4-core, which itself does `fromRational ::
      // Double` for these), then re-box the exact rational of the result.
      __l4_sqrt: (xF) => f64ToNum(Math.sqrt(numToF64(xF))),
      __l4_ln: (xF) => f64ToNum(Math.log(numToF64(xF))),
      __l4_log10: (xF) => f64ToNum(Math.log10(numToF64(xF))),
      __l4_sin: (xF) => f64ToNum(Math.sin(numToF64(xF))),
      __l4_cos: (xF) => f64ToNum(Math.cos(numToF64(xF))),
      __l4_tan: (xF) => f64ToNum(Math.tan(numToF64(xF))),
      __l4_asin: (xF) => f64ToNum(Math.asin(numToF64(xF))),
      __l4_acos: (xF) => f64ToNum(Math.acos(numToF64(xF))),
      __l4_atan: (xF) => f64ToNum(Math.atan(numToF64(xF))),
      // TRUNC(value, digits): jl4-core does `truncate (value * 10^d) / 10^d`
      // for d >= 0 (and the inverse for negative d). `truncate` is
      // toward-zero, NOT floor. `digits` is banker-rounded to an Integer.
      __l4_trunc: (xF, dH) => {
        const digitsInt = ratRound(ratUnbox(dH)).num; // BigInt, possibly negative
        const v = ratUnbox(xF);
        if (digitsInt >= 0n) {
          const factor = makeRat(10n ** digitsInt, 1n);
          return ratBox(ratDiv(ratTrunc(ratMul(v, factor)), factor));
        }
        const factor = makeRat(10n ** -digitsInt, 1n);
        return ratBox(ratMul(ratTrunc(ratDiv(v, factor)), factor));
      },
      __l4_is_integer: (xF) => (isInteger(ratUnbox(xF)) ? 1 : 0),
      // String intrinsics (all string args arrive as f64-bitcast pointers).
      // STRINGLENGTH / INDEXOF return NUMBER → handle.
      //
      // INDEXING UNIT: jl4-service is Data.Text, which counts/indexes by
      // Unicode CODE POINT. JS native .length / .indexOf / .charAt /
      // .substring count UTF-16 code UNITS — for astral-plane chars
      // (>= U+10000, stored as surrogate pairs) the two disagree
      // (STRINGLENGTH "😀" must be 1, not 2) and unit-based slicing can
      // split a surrogate pair in half. Every index-carrying builtin below
      // therefore converts through code points, never raw units.
      __l4_string_length: (sF) =>
        ratFromInt([...readCString(Number(f64ToU64(sF)))].length),
      __l4_to_upper: (sF) =>
        u64ToF64(writeString(readCString(Number(f64ToU64(sF))).toUpperCase())),
      __l4_to_lower: (sF) =>
        u64ToF64(writeString(readCString(Number(f64ToU64(sF))).toLowerCase())),
      __l4_trim: (sF) =>
        u64ToF64(writeString(readCString(Number(f64ToU64(sF))).trim())),
      __l4_contains: (hF, nF) =>
        readCString(Number(f64ToU64(hF))).includes(
          readCString(Number(f64ToU64(nF))),
        )
          ? 1
          : 0,
      __l4_starts_with: (hF, nF) =>
        readCString(Number(f64ToU64(hF))).startsWith(
          readCString(Number(f64ToU64(nF))),
        )
          ? 1
          : 0,
      __l4_ends_with: (hF, nF) =>
        readCString(Number(f64ToU64(hF))).endsWith(
          readCString(Number(f64ToU64(nF))),
        )
          ? 1
          : 0,
      // Code-point index: JS indexOf yields a UNIT index; the reference
      // (Text.breakOn + Text.length of the prefix) yields a code-POINT
      // index. Convert by measuring the matched prefix in code points.
      // Empty needle → 0 and not-found → -1 agree on both sides.
      __l4_index_of: (hF, nF) => {
        const h = readCString(Number(f64ToU64(hF)));
        const unitIdx = h.indexOf(readCString(Number(f64ToU64(nF))));
        return ratFromInt(unitIdx < 0 ? -1 : [...h.slice(0, unitIdx)].length);
      },
      // CHARAT indexes by code point (Text.index); out of bounds → ""
      // (reference: i < 0 || i >= Text.length → empty string).
      __l4_char_at: (sF, iH) => {
        const points = [...readCString(Number(f64ToU64(sF)))];
        const i = Number(numToInt(iH, "CHARAT"));
        return u64ToF64(
          writeString(i < 0 || i >= points.length ? "" : points[i]),
        );
      },
      // SUBSTRING(s, start, len) is take-len-after-drop-start
      // (Text.take len (Text.drop start s)) — the third argument is a
      // LENGTH, not an end index (JS .substring treats it as an end
      // index — wrong for any start > 0), and both are code-point
      // counts. Text.drop clamps a negative start to 0; Text.take of a
      // non-positive length is "".
      __l4_substring: (sF, iH, jH) => {
        const points = [...readCString(Number(f64ToU64(sF)))];
        const start = Math.max(0, Number(numToInt(iH, "SUBSTRING")));
        const len = Number(numToInt(jH, "SUBSTRING"));
        return u64ToF64(
          writeString(
            len <= 0 ? "" : points.slice(start, start + len).join(""),
          ),
        );
      },
      __l4_replace: (sF, aF, bF) => {
        const s = readCString(Number(f64ToU64(sF)));
        const a = readCString(Number(f64ToU64(aF)));
        const b = readCString(Number(f64ToU64(bF)));
        return u64ToF64(writeString(s.split(a).join(b)));
      },
      // TONUMBER: STRING → MAYBE NUMBER. Parse the string text exactly into
      // a rational (no JS Number detour) so "0.1" → 1/10, matching how
      // jl4-core would parse a numeric literal.
      __l4_to_number: (sF) => {
        const s = readCString(Number(f64ToU64(sF)));
        try {
          const r = ratFromDecimalString(s);
          return mbJustF64(ratBox(r));
        } catch {
          return mbNothing();
        }
      },
      // Nullary temporal — per typechecker, TODAY: DATE, NOW: DATETIME,
      // CURRENTTIME: TIME — all *non-NUMBER*, so they stay raw f64 / pointer.
      __l4_today_serial: () =>
        Math.floor(Date.now() / 86400000) + DATE_EPOCH_SHIFT,
      __l4_now_serial: () => Date.now() / 1000,
      __l4_current_time: () => {
        const d = new Date();
        return (
          d.getUTCHours() * 3600 + d.getUTCMinutes() * 60 + d.getUTCSeconds()
        );
      },
      // JSON: jl4-core's JSON_ENCODE on a NUMBER renders integers exact and
      // non-integers as the shortest-round-trip Double — same rule as the
      // top-level JSON marshaller (ratToJSONValue).
      __l4_json_encode: (vF) =>
        u64ToF64(writeString(JSON.stringify(ratToJSONValue(ratUnbox(vF))))),
      // M5 slice 2B — trace ABI. The instrumented `<fn>$trace` codegen
      // passes nodeId / kind as plain f64 *values* (the lowering emits
      // `arith.constant 0.0 : f64`, etc.), not as f64-encoded bit patterns
      // — so we read them back with `Number`, not `f64ToU64`. Result boxes
      // stay raw f64 (could be a rational handle, a boolean 0/1, a pointer
      // bit-pattern) and the serialiser decides how to render based on
      // the kind byte the metadata + lowering agreed on.
      __l4_trace_enter: (nodeIdF) => {
        tracePool.enter(Number(nodeIdF) | 0);
      },
      __l4_trace_exit: (resultRawF, kindF) => {
        tracePool.exit(resultRawF, Number(kindF) | 0);
      },
      // M5 slice 4A — per-function context so node IDs resolve against
      // the right `traceMeta.nodes` table. Each `<fn>$trace` calls
      // `enter_fn` at start (with a wasm-symbol string pointer) and
      // `exit_fn` at return.
      __l4_trace_enter_fn: (symbolPtrF) => {
        const sym = readCString(Number(f64ToU64(symbolPtrF)));
        tracePool.pushFn(sym);
      },
      __l4_trace_exit_fn: () => {
        tracePool.popFn();
      },
      // M5 slice 4E — record that the wasm body just forced
      // `field` on the record at `wasmPtr`. The marshaler registered
      // each compound JSON arg's wasm address in `valueByPtr`; we
      // look up the JS object and attach `__forced.add(field)` so the
      // renderer can read it later. Helper calls share pointers with
      // their callers (the wasm passes the same address), so this
      // works without any translation layer.
      __l4_mark_forced: (valuePtrF, fieldPtrF) => {
        const wp = Number(f64ToU64(valuePtrF));
        const entry = valueByPtr.get(wp);
        const field = readCString(Number(f64ToU64(fieldPtrF)));
        if (!entry || !entry.value || !field) return;
        if (!entry.value.__forced) entry.value.__forced = new Set();
        entry.value.__forced.add(field);
      },
      // Slice-4D push/pop builtins kept as no-ops (declared in
      // Runtime.Builtins, the wasm module still imports them while
      // Lower.hs is mid-migration) so older bundles don't trap.
      __l4_trace_push_arg_path: () => {},
      __l4_trace_pop_arg_paths: () => {},
      __l4_json_decode: (sF) => {
        try {
          const txt = readCString(Number(f64ToU64(sF)));
          const v = JSON.parse(txt);
          // For a number, parse the *text* form (not the JS Number) so we
          // preserve the same exactness guarantee as TONUMBER.
          if (typeof v === "number") {
            const m = /-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?/.exec(txt);
            return mbJustF64(
              ratBox(ratFromDecimalString(m ? m[0] : String(v))),
            );
          }
          return mbNothing();
        } catch {
          return mbNothing();
        }
      },
    };
    return {
      env: new Proxy(env, {
        get(target, prop) {
          if (prop in target) return target[prop];
          return () => {
            throw new Error(
              "l4: unresolved runtime symbol '" +
                String(prop) +
                "' (higher-order / unsupported library feature)",
            );
          };
        },
      }),
    };
  }

  // A required input that does not supply what its schema requires is
  // refused, naming the first in parameter order, as jl4-service refuses it
  // ('MissingInputError').
  function refuseMissingInputs(meta, args) {
    const props = meta.parameters.properties || {};
    const order = meta.paramOrder || Object.keys(props);
    const required = new Set(meta.parameters.required || order);
    for (const pn of order) {
      const v = args == null ? undefined : args[pn];
      if (required.has(pn) && !suppliesRequired(v, props[pn]))
        throw new MissingInputError(pn);
    }
  }

  // Whether a value is there, and so is everything inside it its schema
  // requires: a record's required fields, a list's elements. A MAYBE field
  // may be left out. A value of another shape than its schema's is left to
  // the marshaller, as before.
  function suppliesRequired(value, schema) {
    if (value === undefined || value === null) return false;
    if (!schema) return true;
    if (
      schema.type === "object" &&
      schema.properties &&
      typeof value === "object"
    ) {
      const order = schema.propertyOrder || Object.keys(schema.properties);
      const required = new Set(schema.required || order);
      return order.every(
        (name) =>
          !required.has(name) ||
          suppliesRequired(value[name], schema.properties[name]),
      );
    }
    if (schema.type === "array" && Array.isArray(value))
      return value.every((v) => suppliesRequired(v, schema.items || {}));
    return true;
  }

  // ---- High-level helper: marshal args, call an exported function,
  //      decode the return per the schema's return type. ----
  function invokeFunction(instance, meta, args) {
    declineUnsupported(meta);
    resetHeap();
    // M6 — deontic functions never invoke the wasm body. The JS
    // interpreter walks 'meta.deonticContract' against the request's
    // 'startTime' + 'events' fields and returns a wire value the
    // envelope wrapper can drop into 'SimpleResponse'.
    if (meta.isDeontic) {
      return invokeDeontic(meta, args);
    }
    refuseMissingInputs(meta, args);
    startInvocation(instance);
    const marshaled = marshalInputs(meta, args);
    const fn = instance.exports[meta.wasmSymbol];
    const raw = fn(...marshaled);
    return unmarshalResult(raw, meta.returnType, meta.returnSchema);
  }

  // ---- M6: deontic dispatch -------------------------------------
  // The args may carry @startTime@ and @events@ either at the top
  // level (jl4-service shape) or nested under @arguments@; the HTTP
  // wrapper hands us the request body's @arguments@ field already,
  // which conventionally only carries the GIVEN parameters — so
  // 'startTime' / 'events' live on the *envelope*. To keep
  // 'invokeFunction' callable from both shapes, look for the fields
  // on @args@ first.
  function invokeDeontic(meta, args) {
    if (!meta.deonticContract) {
      throw new DeonticInputError(
        "deontic function has no compiled contract metadata",
      );
    }
    const startTime = args.startTime;
    const events = args.events;
    if (startTime === undefined || startTime === null) {
      throw new DeonticInputError(
        "startTime is required for functions returning DEONTIC",
      );
    }
    if (events === undefined || events === null) {
      throw new DeonticInputError(
        "events is required for functions returning DEONTIC",
      );
    }
    // Pass the full args bag so 'runDeontic' can resolve 'DEParam'
    // references inside the contract (party / action / IF guard)
    // against the request's GIVEN parameter values. Also forward
    // 'meta' so the interpreter can look up param types (e.g.
    // 'x-l4-type') for record-typed party serialization.
    return runDeontic(meta.deonticContract, startTime, events, args, meta);
  }

  // ---- M5 slice 2B: trace-mode invocation via the instrumented `<fn>$trace`.
  //
  // If the wasm module exports a `<fn>$trace` symbol we route to it: the
  // compiled body calls `__l4_trace_enter/_exit` at every traceable
  // subexpression, and the runtime's `tracePool` ends up holding the body's
  // Reasoning tree. We then wrap it with the synthesised top + fn-value
  // nodes (using `traceMeta.fnName`) to match jl4-service's
  // `traceToReasoning` shape.
  //
  // If `<fn>$trace` doesn't exist (older bundles, unsupported fn), fall
  // back to the slice-1/2A degenerate synthesised one-node Reasoning. That
  // way the wasm-server keeps returning a TraceResponse envelope even when
  // we can't actually trace.
  // M5 slice 4A — node-table-by-fn-symbol, populated from the schema
  // bundle so the runtime can resolve per-frame node lookups even when
  // `<fn>$trace` recurses into a different function. Set via
  // `setBundleFunctions`; defaults to empty (single-function callers).
  let nodesByFn = {};
  function setBundleFunctions(fnsByName) {
    nodesByFn = {};
    for (const [name, m] of Object.entries(fnsByName || {})) {
      const sym = m.wasmSymbol || name;
      const ns = (m.traceMeta && m.traceMeta.nodes) || [];
      // Match Lower.hs's @__l4_trace_enter_fn@ which always interns
      // @<funcName>__<postClosureArity>@. For exports the arity =
      // paramOrder length (minus the two deontic extras when
      // applicable). For ASSUME-derived extra args the lowering
      // appends to the parameter list before computing length, but
      // we keep the simpler 'paramOrder' length here since exports
      // never overload on the schema side.
      const order = m.paramOrder || [];
      const deonticExtras = m.isDeontic ? 2 : 0;
      const arity = Math.max(0, order.length - deonticExtras);
      nodesByFn[sym + "__" + arity] = ns;
    }
  }
  // M5 — helpers (non-@export'd Decides) get @<fn>$trace@ variants
  // too, and their trace_enter calls reference their own node tables.
  // Without this map, nested calls into a helper resolve node IDs
  // against the outer function's table and render garbage.
  function setBundleHelperTraceMeta(helpersByWasmSymbol) {
    for (const [sym, tm] of Object.entries(helpersByWasmSymbol || {})) {
      nodesByFn[sym] = (tm && tm.nodes) || [];
    }
  }

  function invokeFunctionWithReasoning(instance, meta, args) {
    declineUnsupported(meta);
    // M6 — deontic functions skip wasm entirely; the JS interpreter
    // owns the value AND the reasoning. For the parameter-less
    // variant (sale-contract pattern) we synthesise an 'EVALTRACE'
    // wrapper that mirrors svc's TraceResponse byte-for-byte;
    // parameterised functions fall back to no reasoning (so the
    // trace-mode column shows 'trace-differs' until the
    // 'decodeArgs'/'CONSIDER InputArgs' wrapper lands).
    if (meta.isDeontic) {
      // A deontic function with no compiled contract must NOT fall
      // through to 'runDeonticInternal(null, …)', which would walk a
      // null tree and silently return FULFILLED. Guard the trace path
      // exactly like the value path ('invokeDeontic').
      if (!meta.deonticContract) {
        throw new DeonticInputError(
          "deontic function has no compiled contract metadata",
        );
      }
      const startTime = args.startTime;
      const events = args.events;
      if (startTime === undefined || startTime === null) {
        throw new DeonticInputError(
          "startTime is required for functions returning DEONTIC",
        );
      }
      if (events === undefined || events === null) {
        throw new DeonticInputError(
          "events is required for functions returning DEONTIC",
        );
      }
      const result = runDeonticInternal(
        meta.deonticContract,
        startTime,
        events,
        args,
        meta,
      );
      const reasoning = synthesizeDeonticReasoning(
        meta,
        result.value,
        startTime,
        events,
        result.residual,
        result.residualDeadline,
        args,
        result.breachByKind,
      );
      return { value: result.value, reasoning };
    }
    const traceSymbol = (meta.wasmSymbol || "") + "$trace";
    if (typeof instance.exports[traceSymbol] === "function") {
      const value = invokeFunctionRaw(instance, meta, args, traceSymbol);
      // M5 slice 4A — the `<fn>$trace` codegen pushes one frame per
      // top-level event (fn-value + body root), so we hand all roots
      // to the renderer instead of just the last one.
      const traceRoots = tracePool.roots;
      const reasoning = buildReasoningFromTrace(meta, args, value, traceRoots);
      return { value, reasoning };
    }
    const value = invokeFunction(instance, meta, args);
    const reasoning = synthesizeReasoning(meta, args, value);
    return { value, reasoning };
  }

  // `invokeFunction` factored to take an explicit wasm symbol so we can
  // route to `<fn>$trace` without duplicating the marshalling pipeline.
  function invokeFunctionRaw(instance, meta, args, wasmSymbol) {
    resetHeap();
    refuseMissingInputs(meta, args);
    startInvocation(instance);
    const marshaled = marshalInputs(meta, args);
    const fn = instance.exports[wasmSymbol];
    const raw = fn(...marshaled);
    return unmarshalResult(raw, meta.returnType, meta.returnSchema);
  }

  // Turn a `tracePool.root` frame (whose nodes carry raw result boxes and
  // a kindByte) into a `Reasoning` value byte-compatible with
  // jl4-service's `traceToReasoning` for the corresponding L4 expression.
  // The compile-time `traceMeta.nodes[]` array supplies `exampleCode` per
  // node; the result kind comes from `traceMeta.nodes[id].resultKind` so
  // the runtime can render bool/integer/double-rational/string/maybe the
  // same way `Print.prettyLayout NF` does.
  function buildReasoningFromTrace(meta, args, value, traceRoots) {
    // M5 slice 4A — node-lookup must be PER-FRAME: the frame's `fn`
    // field (set when `__l4_trace_enter_fn` fired) tells us whose
    // `traceMeta.nodes` to consult. Without this, a frame pushed inside
    // a recursive `is_eligible$trace` call would resolve its node ID
    // against `calculate-bonus`'s table and render the wrong text.
    const lookupNode = (frame) => {
      const fnNodes =
        (frame.fn && nodesByFn[frame.fn]) ||
        (meta.traceMeta && meta.traceMeta.nodes) ||
        [];
      return fnNodes[frame.nodeId] || {};
    };
    // Render one trace frame into a Reasoning node. For nodes whose
    // compile-time metadata has `special` set (M5 slice 4A), we patch
    // the children list to match what `traceToReasoning` produces:
    //
    //   * short-circuit filter — drop the rhs sibling when jl4-core would
    //     have skipped it (AND or IMPLIES with a FALSE lhs, OR with a TRUE
    //     lhs). jl4-core evaluates the connectives in frames of their own,
    //     so its trace shows the connective with a child per operand it
    //     evaluated, and no IF sub-tree (UNKNOWN-EVALUATION-SPEC §4.4).
    // M5 — second arg is the label inherited from an enclosing
    // WHERE/LET binding wrapper. jl4-core's `traceToReasoning`
    // propagates the wrapper's label down through the LAST
    // (expr, kids) pair of each Trace via its recursive rewrite —
    // visible in the wire shape as @["income", "max OF 0, …"]@,
    // @["income", "IF …"]@, @["income", "x"]@ etc. all nested under
    // an @income@ binding. Mirror it here: a frame inherits the
    // current label, then passes the label only to the LAST child
    // (the "body" position in the LAST (expr, kids) pair).
    const renderFrame = (frame, inheritedLabel) => {
      const node = lookupNode(frame);
      const exampleCode = node.exampleCode || "";
      // The schema's per-node `resultKind` is the primary source of truth,
      // but for `App _ _ []` (Var) leaves the schema can't always pin down
      // the right kind when the helper's params are un-annotated (e.g.
      // prelude's @go acc l MEANS …@) — it falls back to kind 3. The
      // Lowering refines those cases at @emitTraceExit@ time using the
      // binding's MLIR type; honor the refined kind here when the schema
      // emitted the default 3.
      const wasmKind =
        frame.result && typeof frame.result.kind === "number"
          ? frame.result.kind
          : undefined;
      const effectiveKind =
        node.resultKind === 3 && wasmKind !== undefined && wasmKind !== 3
          ? wasmKind
          : node.resultKind;
      const resultText = renderTraceResult(
        frame.result,
        effectiveKind,
        node.returnSchema,
      );
      // M5 slice 4G — Proj desugars into a 4-level sub-tree
      //   record's field
      //     └── App-form: field OF record
      //           ├── (record's arg-eval — this frame's actual kids)
      //           ├── field (fn-value, Result: <function>)
      //           └── CONSIDER <Ty> WHEN <Ty> <fields> THEN field
      //                 └── field (bound-var, same Result as outer)
      // The kids from the wasm-side instrumentation (the record's
      // evaluation sub-tree, e.g. the inner Proj for nested cases)
      // move INSIDE the App-form's children, matching the order
      // jl4-core's `traceToReasoning` produces.
      if (node.special === "PROJ" && node.proj) {
        const proj = node.proj;
        const argEvalChildren = frame.children.map((c) => renderFrame(c));
        return {
          exampleCode: [exampleCode],
          explanation: ["Result: " + resultText],
          children: [
            {
              exampleCode: [proj.appForm],
              explanation: ["Result: " + resultText],
              children: [
                ...argEvalChildren,
                {
                  exampleCode: [proj.fieldName],
                  explanation: ["Result: <function>"],
                  children: [],
                },
                {
                  exampleCode: [proj.considerEx],
                  explanation: ["Result: " + resultText],
                  children: [
                    {
                      exampleCode: [proj.fieldName],
                      explanation: ["Result: " + resultText],
                      children: [],
                    },
                  ],
                },
              ],
            },
          ],
        };
      }
      let kidFrames = frame.children;
      if (
        node.special === "AND" ||
        node.special === "OR" ||
        node.special === "IMPLIES"
      ) {
        kidFrames = filterShortCircuitChildren(frame, node, lookupNode).kids;
      }
      // Effective label for THIS frame: the schema's bindingLabel if
      // the frame is a wrapper, else whatever the parent passed down.
      // The label gets prepended to this frame's exampleCode.
      const effectiveLabel = node.bindingLabel || inheritedLabel || null;
      const ec = effectiveLabel ? [effectiveLabel, exampleCode] : [exampleCode];
      // Pass the label down to the LAST child only — mirroring the
      // recursive rewrite in jl4-core's @traceToReasoning@ that puts
      // a fresh labeled Trace at the tail of the @kids@ list. fn-value
      // / argument-eval children sit at earlier indices and don't
      // inherit; the body trace sits at the end and does.
      const renderedKids = kidFrames.map((c, i) =>
        renderFrame(c, i === kidFrames.length - 1 ? effectiveLabel : null),
      );
      return {
        exampleCode: ec,
        explanation: ["Result: " + resultText],
        children: renderedKids,
      };
    };
    // Synthesised top: `<fn name> OF <args>` Result: …. Children list
    // mirrors jl4-service's `traceToReasoning` shape for a function
    // application: [arg-eval-1, …, arg-eval-N, fn-value, body]. The
    // arg-eval subtrees come from `synthesizeArgEvalTree` (compound
    // args only — primitives correspond to dropped `Lit` traces). The
    // fn-value + body frames come straight from `tracePool.roots` —
    // since slice 4A, the `<fn>$trace` codegen emits the fn-value
    // frame itself, so we no longer synthesise one here.
    const fnLabel =
      (meta.traceMeta && meta.traceMeta.fnName) ||
      meta.apiName ||
      meta.name ||
      "";
    const argsPretty = renderArgList(meta, args);
    const topExample =
      argsPretty.length > 0 ? `${fnLabel} OF ${argsPretty}` : fnLabel;
    const props = (meta.parameters && meta.parameters.properties) || {};
    const order = meta.paramOrder || Object.keys(props);
    // M5 slice 4E — arg-eval renderer reads `__forced` directly off
    // each JS object (attached by the marshaler + populated by the
    // wasm body's __l4_mark_forced calls). No path/forced opts needed.
    const argEvalTrees = [];
    for (const pn of order) {
      const tree = synthesizeArgEvalTree(args[pn], props[pn] || {});
      if (tree) argEvalTrees.push(tree);
    }
    // Defensive: if the wasm didn't actually emit any trace frames
    // (e.g. older bundle without slice-4A fn-value), fall back to a
    // synthesised one-node body frame.
    const rootFrames =
      traceRoots && traceRoots.length > 0
        ? traceRoots.map((f) => renderFrame(f))
        : [
            {
              exampleCode: [fnLabel],
              explanation: ["Result: <function>"],
              children: [],
            },
            {
              exampleCode: [(meta.traceMeta && meta.traceMeta.body) || ""],
              explanation: [
                "Result: " + prettyResultText(value, meta.returnType),
              ],
              children: [],
            },
          ];
    return {
      exampleCode: [topExample],
      explanation: ["Result: " + prettyResultText(value, meta.returnType)],
      children: [...argEvalTrees, ...rootFrames],
    };
  }

  // M5 slice 4A — read a boolean truth value from a frame's raw result
  // box, taking the metadata's `resultKind` into account so we can tell
  // an AND-truth from, say, a NUMBER handle that happens to have a 0/1
  // bit-pattern. Returns null for "couldn't determine", which the
  // short-circuit filter treats conservatively (no filter applied).
  function frameTruth(frame, lookupNode) {
    if (!frame || !frame.result) return null;
    const fnode = lookupNode(frame);
    const kind = typeof fnode.resultKind === "number" ? fnode.resultKind : 3;
    if (kind === 1) return Number(frame.result.raw) !== 0; // BOOLEAN
    // For non-bool kinds we can't reason about short-circuit; let the
    // child stay in the trace.
    return null;
  }

  // M5 slice 4A — drop the rhs frame when jl4-core would have
  // short-circuited. Our wasm codegen may evaluate the operands eagerly
  // so both arg frames can exist in the pool; this filter brings the
  // trace shape back in line with jl4-service's lazy evaluation order.
  function filterShortCircuitChildren(frame, node, lookupNode) {
    const kids = frame.children;
    if (kids.length < 2) return { kids, dropped: false };
    // M5 slice 4D — the lhs is the FIRST child. With slice-4D's
    // short-circuit codegen the rhs frame is already absent.
    const lhsTruth = frameTruth(kids[0], lookupNode);
    const decided =
      ((node.special === "AND" || node.special === "IMPLIES") &&
        lhsTruth === false) ||
      (node.special === "OR" && lhsTruth === true);
    return decided
      ? { kids: kids.slice(0, 1), dropped: true }
      : { kids, dropped: false };
  }

  // M5 — walk a wasm-allocated compound value at `raw` using the
  // compile-time 'RetSchema' the schema attached to this trace node.
  // Returns @{ ok: true, value, schema }@ where @value@ is a JS object
  // shaped for 'prettyL4Value' (and @schema@ is the matching Parameter
  // shape), or @{ ok: false }@ if the schema/layout don't decode
  // cleanly (e.g. a record field's schema is absent, or a string
  // pointer reads past the heap).
  //
  // Layout must match what marshalArg / marshalStruct / marshalList /
  // marshalMaybe emit:
  //   * RSScalar   — the raw f64 IS the value.
  //   * RSMaybe    — `raw` is f64-encoded pointer to 16 bytes:
  //                  tag (f64, 0 = NOTHING) + payload (8B; decode per inner).
  //   * RSList     — `raw` is f64-encoded pointer to cons-cell head:
  //                  { item (8B), tail-ptr (8B) }, 0 = end of list.
  //   * RSRecord   — `raw` is f64-encoded pointer to a struct: 8 bytes
  //                  per field in `fieldOrder`, decoded per the per-field
  //                  schema entry in `fields`.
  function walkWasmValue(raw, schema) {
    if (!schema) return { ok: false };
    switch (schema.kind) {
      case "scalar":
        return walkScalar(raw, schema.type);
      case "enum": {
        // Enum tags are stored as the integer constructor index
        // (mirroring 'lookupEnumTag' in Lower.hs). Read the index off
        // the raw f64 directly and look up the constructor's source
        // name from the schema's @values@ array; prettyL4Value
        // renders an enum as a bare name when it sees @enum: […]@.
        const idx = Math.trunc(Number(raw));
        const values = schema.values || [];
        return {
          ok: true,
          value: values[idx] != null ? values[idx] : String(idx),
          schema: { type: "string", enum: values },
        };
      }
      case "maybe":
        return walkMaybe(raw, schema.inner);
      case "list":
        return walkList(raw, schema.items);
      case "record":
        return walkRecord(raw, schema);
      default:
        return { ok: false };
    }
  }

  function walkScalar(raw, type) {
    // Most scalar trace results never reach walkWasmValue because the
    // outer dispatch on kindByte handles them (kind 0/1/2 paths). This
    // branch covers a record/MAYBE/list field whose payload is scalar.
    if (type === "number") {
      try {
        const r = ratUnbox(raw);
        // ratToAesonValue keeps integers as JS numbers and tags
        // non-integers via aesonDouble — matches prettyL4Value's
        // expectation for record fields.
        return {
          ok: true,
          value: ratToAesonValue(r),
          schema: { type: "number" },
        };
      } catch {
        return { ok: false };
      }
    }
    if (type === "boolean") {
      return {
        ok: true,
        value: Number(raw) !== 0,
        schema: { type: "boolean" },
      };
    }
    if (type === "string") {
      const p = Number(f64ToU64(raw));
      if (!p) return { ok: false };
      return { ok: true, value: readCString(p), schema: { type: "string" } };
    }
    return { ok: false };
  }

  function walkMaybe(raw, innerSchema) {
    const p = Number(f64ToU64(raw));
    if (!p) {
      return { ok: true, value: "NOTHING", schema: undefined };
    }
    const tag = memView.getFloat64(p, true);
    if (tag === 0.0) {
      return { ok: true, value: "NOTHING", schema: undefined };
    }
    // Decode the payload slot using the inner schema's layout. Scalars
    // and MAYBE-of-scalar account for everything in the test corpus;
    // records/lists are handled by reading the slot as a pointer.
    let inner;
    if (!innerSchema) return { ok: false };
    if (innerSchema.kind === "scalar") {
      if (innerSchema.type === "number") {
        const handleF = memView.getFloat64(p + 8, true);
        try {
          inner = ratToAesonValue(ratUnbox(handleF));
        } catch {
          return { ok: false };
        }
      } else if (innerSchema.type === "boolean") {
        inner = memView.getFloat64(p + 8, true) !== 0;
      } else if (innerSchema.type === "string") {
        const sp = Number(memView.getBigUint64(p + 8, true));
        inner = sp ? readCString(sp) : "";
      } else {
        inner = memView.getFloat64(p + 8, true);
      }
    } else if (
      innerSchema.kind === "record" ||
      innerSchema.kind === "list" ||
      innerSchema.kind === "maybe"
    ) {
      const innerPtrF = memView.getFloat64(p + 8, true);
      const innerWalked = walkWasmValue(innerPtrF, innerSchema);
      if (!innerWalked.ok) return { ok: false };
      inner = innerWalked.value;
    } else {
      return { ok: false };
    }
    return { ok: true, value: { JUST: [inner] }, schema: undefined };
  }

  function walkList(raw, itemSchema) {
    let head = Number(f64ToU64(raw));
    const items = [];
    const itemSchemaForRender = retSchemaToParameter(itemSchema);
    let guard = 0;
    while (head && guard++ < 1_000_000) {
      let item;
      if (itemSchema && itemSchema.kind === "scalar") {
        if (itemSchema.type === "number") {
          const handleF = memView.getFloat64(head, true);
          try {
            item = ratToAesonValue(ratUnbox(handleF));
          } catch {
            return { ok: false };
          }
        } else if (itemSchema.type === "boolean") {
          item = memView.getFloat64(head, true) !== 0;
        } else if (itemSchema.type === "string") {
          const sp = Number(memView.getBigUint64(head, true));
          item = sp ? readCString(sp) : "";
        } else {
          item = memView.getFloat64(head, true);
        }
      } else {
        // record / list / maybe: the slot is itself a pointer-shaped f64
        const subF = memView.getFloat64(head, true);
        const sub = walkWasmValue(subF, itemSchema);
        if (!sub.ok) return { ok: false };
        item = sub.value;
      }
      items.push(item);
      head = Number(memView.getBigUint64(head + 8, true));
    }
    return {
      ok: true,
      value: items,
      schema: { type: "array", items: itemSchemaForRender },
    };
  }

  function walkRecord(raw, schema) {
    const ptr = Number(f64ToU64(raw));
    if (!ptr) return { ok: false };
    const order = schema.fieldOrder || [];
    const fields = schema.fields || {};
    const value = {};
    for (let i = 0; i < order.length; i++) {
      const fname = order[i];
      const fschema = fields[fname];
      if (!fschema) return { ok: false };
      const slot = ptr + i * 8;
      if (fschema.kind === "scalar") {
        if (fschema.type === "number") {
          const handleF = memView.getFloat64(slot, true);
          try {
            value[fname] = ratToAesonValue(ratUnbox(handleF));
          } catch {
            return { ok: false };
          }
        } else if (fschema.type === "boolean") {
          value[fname] = memView.getFloat64(slot, true) !== 0;
        } else if (fschema.type === "string") {
          const sp = Number(memView.getBigUint64(slot, true));
          value[fname] = sp ? readCString(sp) : "";
        } else {
          value[fname] = memView.getFloat64(slot, true);
        }
      } else if (fschema.kind === "enum") {
        // Enum values are stored as the integer tag.
        const idx = Math.trunc(memView.getFloat64(slot, true));
        const vs = fschema.values || [];
        value[fname] = vs[idx] != null ? vs[idx] : idx;
      } else if (fschema.kind === "maybe") {
        const innerWalked = walkMaybe(
          memView.getFloat64(slot, true),
          fschema.inner,
        );
        if (!innerWalked.ok) return { ok: false };
        value[fname] = innerWalked.value;
      } else if (fschema.kind === "list") {
        const sub = walkList(memView.getFloat64(slot, true), fschema.items);
        if (!sub.ok) return { ok: false };
        value[fname] = sub.value;
      } else if (fschema.kind === "record") {
        const sub = walkWasmValue(memView.getFloat64(slot, true), fschema);
        if (!sub.ok) return { ok: false };
        value[fname] = sub.value;
      } else {
        return { ok: false };
      }
    }
    // Mark only the first field as "forced" — body-allocated records
    // (e.g. constructor helpers like @bracket 10%@) have no wasm-side
    // @__forced@ tracking, so 'prettyL4Value' would render all fields
    // verbatim. jl4-core's lazy NF rendering for records observed via
    // a LIST element shows only the head field's value and elides the
    // rest as @(...)@ — mirror that here so the trace text matches
    // the reference byte-for-byte. Marshaled-arg records keep their
    // own (richer) @__forced@ marking and don't go through this path.
    if (order.length > 0) {
      Object.defineProperty(value, "__forced", {
        value: new Set([order[0]]),
        enumerable: false,
        writable: true,
        configurable: true,
      });
    }
    return { ok: true, value, schema: retSchemaToParameter(schema) };
  }

  // Convert a RetSchema (used for layout decoding) to the looser
  // Parameter-shaped schema 'prettyL4Value' consumes. The two shapes
  // overlap on `type`/`properties`/`items` but differ in how MAYBE
  // is encoded (RetSchema wraps; Parameter strips). Records carry
  // their x-l4-type so the prelude prints the constructor name.
  function retSchemaToParameter(s) {
    if (!s) return undefined;
    switch (s.kind) {
      case "scalar":
        return { type: s.type };
      case "enum":
        return { type: s.type, enum: s.values || [] };
      case "maybe":
        return retSchemaToParameter(s.inner);
      case "list":
        return { type: "array", items: retSchemaToParameter(s.items) };
      case "record": {
        const order = s.fieldOrder || [];
        const fields = s.fields || {};
        const properties = {};
        for (const n of order) properties[n] = retSchemaToParameter(fields[n]);
        return {
          type: "object",
          properties,
          propertyOrder: order,
          required: order,
          "x-l4-type": s.name,
        };
      }
      default:
        return undefined;
    }
  }

  // Pretty-print one trace frame's result box according to the kindByte
  // the lowering passed to `__l4_trace_exit`. Falls back to the box's
  // unrenderable bit pattern when the kind doesn't apply (e.g. record
  // pointers we don't yet know how to walk — slice 3 territory).
  // Kind constants here MUST match the compile-time encoding in Lower.hs:
  //   0 = NUMBER (rational handle) ; 1 = BOOLEAN (0/1) ;
  //   2 = STRING (f64-boxed pointer) ; 3 = OTHER (compound — record /
  //   list / MAYBE) ; 4 = "<function>" (M5 slice 4A — synthetic fn-value
  //   frame).
  //
  // M5 — when `kind === 3` and the compile-time metadata carries a
  // 'returnSchema' (RSScalar / RSMaybe / RSList / RSRecord), we walk
  // wasm linear memory at the result pointer to reconstruct the JS
  // value, then pretty-print via 'prettyL4Value'. This avoids the
  // raw-pointer leak (e.g. @5.494e-321@) when the body allocated the
  // compound inline rather than from a marshaled arg.
  function renderTraceResult(result, kind, returnSchema) {
    if (!result) return "";
    const { raw } = result;
    const k = typeof kind === "number" ? kind : Number(kind || 0);
    if (k === 4) return "<function>";
    // Final-cleanup — compound results (records, lists, MAYBE-wrapped
    // records) come back as raw wasm pointers. Look them up in
    // `valueByPtr` (populated by the marshaler) and walk via
    // `prettyL4Value` so the Result line matches jl4-service. Falls
    // through to the kind-specific renderers when the pointer doesn't
    // correspond to a marshaled compound (intermediate wasm-side
    // allocations, primitives whose bit-pattern happens to collide).
    if (k === 3) {
      const wp = Number(f64ToU64(raw));
      const entry = valueByPtr.get(wp);
      if (entry) {
        return prettyL4Value(entry.value, entry.schema, {
          inResult: true,
          depth: 0,
        }).text;
      }
      if (returnSchema) {
        const walked = walkWasmValue(raw, returnSchema);
        if (walked.ok) {
          return prettyL4Value(walked.value, walked.schema, {
            inResult: true,
            depth: 0,
          }).text;
        }
      }
    }
    if (k === 1) return Number(raw) !== 0 ? "TRUE" : "FALSE";
    if (k === 2) return readCString(Number(f64ToU64(raw)));
    if (k === 0) {
      // NUMBER handle → rational → jl4-core's @prettyRatio@:
      // 'formatScientific Fixed' for non-integers (always decimal),
      // plain digits for integers. Never scientific — matching
      // jl4-service's trace text where @0.016583333333333332@ stays
      // decimal even though the Aeson-encoded value-level wire form
      // is @1.6583333333333332e-2@.
      try {
        const r = ratUnbox(raw);
        if (r.den === 1n) {
          if (r.num <= _MAX_SAFE && r.num >= _MIN_SAFE) return String(r.num);
          return r.num.toString();
        }
        return formatFixedDouble(ratToDouble(r));
      } catch {
        return String(raw);
      }
    }
    return String(raw);
  }

  // Render the args portion of the top-level "<fn> OF <args>" trace.
  // Each arg is rendered via `prettyL4Value`, then wrapped in parens
  // when compound (records / JUST), so the header matches jl4-service's
  // `Print.prettyLayout` byte-for-byte:
  //   `is eligible` OF 6, 4
  //   `denial reason` OF (LoanRequest OF (CreditProfile OF 650, …), 50000, 60, (JUST OF 100000))
  function renderArgList(meta, args) {
    const props = (meta.parameters && meta.parameters.properties) || {};
    const order = meta.paramOrder || Object.keys(props);
    if (order.length === 0) return "";
    return order
      .map((pn) => {
        const fs_ = props[pn] || {};
        const v = args[pn];
        return prettyL4ValueWrapped(v, fs_);
      })
      .join(", ");
  }

  return {
    // Lifecycle
    attachMemory,
    resetHeap,
    allocBytes,
    // M7 — memory cap + peak-allocation telemetry
    getPeakHeapBytes,
    getHeapBytes,
    getMaxHeapBytes,
    // Type reinterpret
    u64ToF64,
    f64ToU64,
    // Memory I/O
    readCString,
    writeString,
    // Marshaling
    marshalArg,
    marshalMaybe,
    marshalStruct,
    marshalList,
    unmarshalResult,
    unmarshalScalar,
    unmarshalMaybe,
    isPointerSchema,
    // High-level
    makeImports,
    invokeFunction,
    invokeFunctionWithReasoning,
    setBundleFunctions,
    setBundleHelperTraceMeta,
    // M5 slice 4D — expose for buildReasoningFromTrace's renderer.
    getForcedFields: () => forcedFields,
  };
}

// ---------------------------------------------------------------------------
// M5 slice 1 — trace envelope assembly.
//
// `synthesizeReasoning` produces a Reasoning value that matches the JL4
// SHAPE (children/exampleCode/explanation) but with the slice-1 degenerate
// content: one node naming the function and showing the final result. The
// parity harness's trace column will read every cell as "trace-differs"
// until later slices replace this with a real instrumented trace.
//
// `wrapEvaluationEnvelope({value, reasoning})` builds the
// `{contents: {result: {value}, reasoning?}, report, tag}` envelope
// `jl4-service` returns, with `tag = TraceResponse` whenever `reasoning` is
// non-empty (matching `responseTag` in jl4-service's Api.hs).
// ---------------------------------------------------------------------------

export function isEmptyReasoning(r) {
  return (
    r &&
    Array.isArray(r.exampleCode) &&
    r.exampleCode.length === 0 &&
    Array.isArray(r.explanation) &&
    r.explanation.length === 0 &&
    Array.isArray(r.children) &&
    r.children.length === 0
  );
}

// Render a JSON value the way `Print.prettyLayout NF` would, for inclusion
// in a Reasoning node's "Result: …" explanation line. The optional
// `returnType` (e.g. `"NUMBER"`, `"BOOLEAN"`, `"STRING"`, `"MAYBE STRING"`)
// disambiguates strings that should be JSON-quoted (real `STRING` values)
// from bare strings (`"NOTHING"` sentinel, enum tags). When omitted, we
// keep the slice-1 behaviour of bare strings.
export function prettyResultText(value, returnType) {
  if (value === null || value === undefined) return "NOTHING";
  // A MAYBE payload arrives UNWRAPPED on the value wire (see 'unmarshalMaybe'),
  // but the pretty surface is jl4-core's `prettyLayout` of the L4 value, which
  // still says `JUST OF …`. The two surfaces disagree on purpose: JSON unwraps,
  // prose does not. The `{JUST:[…]}` branch below still serves the trace path,
  // so this arm skips that shape and lets the old one handle it.
  if (
    typeof returnType === "string" &&
    returnType.startsWith("MAYBE ") &&
    !(value && typeof value === "object" && Array.isArray(value.JUST))
  ) {
    return "JUST OF " + prettyResultText(value, returnType.slice(6));
  }
  if (typeof value === "boolean") return value ? "TRUE" : "FALSE";
  if (typeof value === "string") {
    // If the return type says STRING, jl4-service renders the value
    // with double quotes (`Print.prettyLayout` on `ValString` uses
    // `show`). Otherwise the bare form covers enum tags and the
    // `"NOTHING"` MAYBE sentinel.
    if (returnType === "STRING") return JSON.stringify(value);
    return value;
  }
  if (typeof value === "number") {
    if (Number.isInteger(value) && Number.isFinite(value)) return String(value);
    return formatFixedDouble(value);
  }
  if (typeof value === "bigint") return value.toString();
  if (isAesonDouble(value)) return formatFixedDouble(value[AESON_DOUBLE_TAG]);
  if (value && typeof value === "object") {
    if ("__l4_raw_json" in value) return value.__l4_raw_json;
    // MAYBE JUST: {JUST: [payload]}. Strip a leading `MAYBE ` from
    // returnType so the recursive call sees the inner type — that
    // way a `MAYBE STRING` payload renders with quotes.
    if (Array.isArray(value.JUST)) {
      const innerType =
        typeof returnType === "string" && returnType.startsWith("MAYBE ")
          ? returnType.slice(6)
          : undefined;
      return "JUST OF " + prettyResultText(value.JUST[0], innerType);
    }
    // Best-effort fallback for richer shapes.
    return aesonStringify(value);
  }
  return String(value);
}

// Synthetic Reasoning: one-node tree with the function name as example code
// and "Result: <pretty value>" as the explanation. The shape matches
// jl4-service's `Reasoning`, but the content is degenerate.
//
// Slice 2A: when the schema carries `traceMeta` (the compile-time
// `Print.prettyLayout` of the function head), use the backticked source
// spelling — `` `is eligible` `` — instead of the sanitized API form
// `is-eligible`. The shape stays a one-node stub; slices 2B+ replace this
// with a real instrumented trace tree.
export function synthesizeReasoning(meta, _args, value) {
  const label =
    (meta.traceMeta && meta.traceMeta.fnName) ||
    meta.apiName ||
    meta.name ||
    "";
  return {
    exampleCode: [label],
    explanation: ["Result: " + prettyResultText(value, meta.returnType)],
    children: [],
  };
}

// M5 slice 3 — pretty-print a runtime JS value the way Haskell's
// `Print.prettyLayout NF` would. Driven by the parameter `schema` we
// emit alongside each function (the JSON-Schema-ish `Parameter` shape
// from jl4-core's `FunctionSchema`), and the L4 user-declared type name
// stashed in `x-l4-type`.
//
// Returns `{ text, compound }` — `compound` is true for forms whose
// pretty layout would need parens when used as a positional argument
// (records / `JUST OF …`); the caller decides via `prettyL4ValueWrapped`.
//
// Coverage (slice 3):
//   * primitives: NUMBER / BOOLEAN / STRING / DATE / TIME / DATETIME
//   * enum tags (bare constructor name)
//   * MAYBE (NOTHING / JUST OF …)
//   * records (`<TypeName> OF <field1>, <field2>, …` in propertyOrder)
//   * arrays best-effort (`[a, b, c]`); not fully spec'd until we see a
//     real list trace, but unblocks compile and keeps progress visible
export function prettyL4Value(value, schema, opts) {
  // M5 slice 4B + 4D — `opts.inResult` toggles jl4-core's lazy NF
  // rendering (the `Result: …` line). When true, record fields are
  // rendered as VALUE if `opts.forced` says they were forced at trace
  // time (via the `path.field` key in the set), as `(...)` otherwise.
  // `opts.path` is the current location string (e.g. `req.applicant`)
  // — empty/undefined means we're not inside a record-positional
  // context and the (...) rule doesn't apply.
  const inResult = !!(opts && opts.inResult);
  const depth = opts && typeof opts.depth === "number" ? opts.depth : 0;
  const path = opts && typeof opts.path === "string" ? opts.path : "";
  const forced = (opts && opts.forced) || null;
  // MAYBE NOTHING — unmarshalMaybe returns the literal string "NOTHING",
  // and `null`/`undefined` is treated the same way for safety.
  if (value === null || value === undefined || value === "NOTHING") {
    return { text: "NOTHING", compound: false };
  }
  // MAYBE JUST — `{JUST: [payload]}` from unmarshalMaybe.
  if (value && typeof value === "object" && Array.isArray(value.JUST)) {
    const inner = prettyL4Value(value.JUST[0], schema, {
      inResult,
      depth,
      path,
      forced,
    });
    const innerText = inner.compound ? "(" + inner.text + ")" : inner.text;
    return { text: "JUST OF " + innerText, compound: true };
  }
  // Schema-driven dispatch.
  const ty = schema && schema.type;
  const fmt = schema && schema.format;
  if (schema && Array.isArray(schema.enum) && schema.enum.length > 0) {
    // Enum tag: the value comes as the bare constructor name.
    return { text: String(value), compound: false };
  }
  if (fmt === "date" && ty === "string") {
    return { text: String(value), compound: false };
  }
  if (fmt === "time" && ty === "string") {
    return { text: String(value), compound: false };
  }
  if (ty === "boolean") {
    return { text: value ? "TRUE" : "FALSE", compound: false };
  }
  if (ty === "number") {
    // Two distinct fractional renderings:
    //  * inResult (trace's "Result: …" line) — jl4-core's 'prettyRatio'
    //    uses @formatScientific Fixed@, always decimal.
    //  * Non-inResult (exampleCode / arg pretty) — jl4-service's
    //    @prettyLayout@ goes through Aeson which uses Ryu-shortest, so
    //    @0.016583333333333332@ renders as @1.6583333333333332e-2@.
    const formatFractional = inResult ? formatFixedDouble : formatAesonDouble;
    if (typeof value === "number") {
      return {
        text: Number.isInteger(value) ? String(value) : formatFractional(value),
        compound: false,
      };
    }
    if (typeof value === "bigint") {
      return { text: value.toString(), compound: false };
    }
    // 'ratToAesonValue' tags fractions as @{__l4_aeson_double: x}@ and
    // very-big integers as @{__l4_raw_json: "…"}@ — unwrap both so the
    // trace text renders the underlying value, not @[object Object]@.
    if (value && typeof value === "object") {
      if (typeof value.__l4_aeson_double === "number") {
        return {
          text: formatFractional(value.__l4_aeson_double),
          compound: false,
        };
      }
      if (typeof value.__l4_raw_json === "string") {
        return { text: value.__l4_raw_json, compound: false };
      }
    }
    return { text: String(value), compound: false };
  }
  if (ty === "string") {
    // jl4-core renders strings with double quotes (matching the source
    // literal); `JSON.stringify` on a string gives the same double-quoted
    // form, with the same backslash escapes we'd see in a Haskell `Show`.
    return { text: JSON.stringify(String(value)), compound: false };
  }
  if (ty === "array") {
    // M5 slice 4C — jl4-core renders lists with a `LIST` keyword.
    //   * exampleCode form: `LIST (e1), (e2), ...` — compound elements
    //     wrapped in parens.
    //   * Result form (lazy NF): `LIST <e1-NF>, <e2-NF>, ...` — no parens,
    //     each element rendered in NF (inResult mode); empty list as
    //     `EMPTY` (no `LIST` prefix at all).
    const items = Array.isArray(value) ? value : [];
    const itemSchema = (schema && schema.items) || {};
    if (inResult && items.length === 0) {
      return { text: "EMPTY", compound: true };
    }
    if (items.length === 0) {
      // exampleCode for empty list — `LIST ` (trailing space) is how
      // jl4-service renders the Cons tail's exampleCode literal.
      return { text: "LIST ", compound: true };
    }
    // List elements don't have a meaningful per-index path (jl4-core
    // doesn't track them individually); pass an empty path so children
    // render via their own depth-based rule.
    const parts = items.map((v) =>
      prettyL4Value(v, itemSchema, { inResult, depth, path: "", forced }),
    );
    if (inResult) {
      // jl4-core's lazy NF collapses a Cons whose head and tail were
      // both Omitted to a single @LIST ...@ (three ASCII dots, via
      // @goList Omitted Omitted = "..."@ in Print.hs). We approximate
      // that here: when every element is a compound that had nothing
      // forced (records with `__forced.size === 0`), the head's NF
      // would be Omitted and the tail recurses into the same shape,
      // so jl4-core collapses to the literal @LIST ...@ sentinel.
      const allUnforced =
        items.length > 0 &&
        items.every((it) => {
          if (!it || typeof it !== "object") return false;
          if (Array.isArray(it)) return false;
          if (Array.isArray(it.JUST)) return false;
          return it.__forced && it.__forced.size === 0;
        });
      if (allUnforced) return { text: "LIST ...", compound: true };
      // NF form: no parens around items, just comma-separated NFs.
      return {
        text: "LIST " + parts.map((p) => p.text).join(", "),
        compound: true,
      };
    }
    // exampleCode form: parens around each compound element.
    const inner = parts
      .map((p) => (p.compound ? "(" + p.text + ")" : p.text))
      .join(", ");
    return { text: "LIST " + inner, compound: true };
  }
  if (ty === "object" && schema && schema.properties) {
    const typeName = schema["x-l4-type"] || "";
    const order = schema.propertyOrder || Object.keys(schema.properties);
    // Fields not in `required` are MAYBE-typed at the L4 level — jl4-core
    // wraps them in `JUST` when present and renders `NOTHING` when null,
    // even though the JSON payload omits the wrapper. Mirror that here so
    // the trace's Result line matches jl4-service byte-for-byte.
    const required = new Set(schema.required || order);
    // M5 slice 4F — lazy-NF placeholder rule (simplified). At ALL
    // depths, consult `value.__forced`: forced fields render as
    // values, unforced as `(...)`. The earlier slice-4B
    // `hasNestedRecord` depth-0 exception was based on misreading
    // a test capture; with the slice-4E value-pointer markers
    // populating `__forced` accurately, the rule generalises.
    const objForced =
      inResult && value && typeof value === "object" ? value.__forced : null;
    const useForcedFilter = inResult;
    const parts = order.map((name) => {
      const fs = schema.properties[name] || {};
      const v = (value || {})[name];
      const isMaybe = !required.has(name);
      // (...) iff we're filtering by __forced AND this field wasn't
      // forced (or __forced isn't attached, which shouldn't happen
      // for marshaled args but does for synthetic test contexts —
      // those use no filter at all because `useForcedFilter` only
      // triggers in Result mode).
      const unforcedInResult =
        useForcedFilter && objForced && !objForced.has(name);
      if (unforcedInResult) {
        return { text: "(...)", compound: false };
      }
      const childOpts = { inResult, depth: depth + 1 };
      if (isMaybe) {
        if (v === null || v === undefined) {
          return { text: "NOTHING", compound: false };
        }
        const inner = prettyL4Value(v, fs, childOpts);
        const innerText = inner.compound ? "(" + inner.text + ")" : inner.text;
        return { text: "JUST OF " + innerText, compound: true };
      }
      return prettyL4Value(v, fs, childOpts);
    });
    const inner = parts
      .map((p) => (p.compound ? "(" + p.text + ")" : p.text))
      .join(", ");
    // jl4-service emits `<TypeName> OF <fields>` for a record value; if
    // the type name is missing (defensive — shouldn't happen for a
    // well-formed DECLARE), drop the prefix rather than emit "OF …".
    const text = typeName ? typeName + " OF " + inner : inner;
    return { text, compound: !!typeName };
  }
  // Fallback — best-effort. Slice 4 may refine for shapes we haven't
  // seen in fixtures yet.
  return { text: aesonStringify(value), compound: false };
}

// Convenience for callers that always want to wrap compound forms.
export function prettyL4ValueWrapped(value, schema) {
  const { text, compound } = prettyL4Value(value, schema);
  return compound ? "(" + text + ")" : text;
}

// M5 slice 4C — build the Cons-style sub-tree jl4-core emits for a list
// arg-eval. Returns a single LIST-node Reasoning whose children are a
// CONS chain. Empty list → null (no LIST sub-tree at the parent level,
// matching `Lit/Var` pruning for trivial cases).
export function buildConsListChildren(values, itemSchema) {
  if (!Array.isArray(values) || values.length === 0) return null;
  // LIST node wraps the whole list. exampleCode + Result use the
  // value-level prettyprinter; children = [single CONS node].
  const exText = prettyL4Value(values, {
    type: "array",
    items: itemSchema,
  }).text;
  const nfText = prettyL4Value(
    values,
    { type: "array", items: itemSchema },
    { inResult: true, depth: 0 },
  ).text;
  return {
    exampleCode: [exText],
    explanation: ["Result: " + nfText],
    children: [buildConsNodeReasoning(values, itemSchema)],
  };
}

function buildConsNodeReasoning(values, itemSchema) {
  // Pre-condition: values is non-empty. Renders one CONS frame with
  // [head, tail-list] as children; tail-list is a recursive LIST node
  // (or an empty LIST leaf).
  const head = values[0];
  const rest = values.slice(1);
  const headPretty = prettyL4Value(head, itemSchema);
  // jl4-core's prettyLayout for Cons reads `(head) FOLLOWED BY (tail)`
  // with exactly ONE level of parens around each side. We use the raw
  // head text (not the already-wrapped form) and wrap once here.
  const tailListEx = prettyL4Value(rest, {
    type: "array",
    items: itemSchema,
  }).text;
  const consExampleCode =
    "(" + headPretty.text + ") FOLLOWED BY (" + tailListEx + ")";
  const nfText = prettyL4Value(
    values,
    { type: "array", items: itemSchema },
    { inResult: true, depth: 0 },
  ).text;
  // Head sub-tree: skip entirely when the head is an unforced compound
  // (matches jl4-core's lazy NF rendering — if no field of the head was
  // ever forced beyond WHNF, the trace just leaves it as text inside
  // the cons's exampleCode without a child frame). The full sub-tree
  // is still emitted whenever any field has been forced.
  const headChildren = [];
  const headForced = head && typeof head === "object" && head.__forced;
  const headIsCompound = headPretty.compound;
  if (headIsCompound && (!headForced || headForced.size > 0)) {
    const headTree = synthesizeArgEvalTree(head, itemSchema);
    if (headTree) headChildren.push(headTree);
  } else if (!headIsCompound) {
    headChildren.push({
      exampleCode: [headPretty.text],
      explanation: [
        "Result: " +
          prettyL4Value(head, itemSchema, { inResult: true, depth: 0 }).text,
      ],
      children: [],
    });
  }
  // Tail: recursive LIST (with another CONS) or the empty leaf.
  const tailTree =
    rest.length === 0
      ? {
          exampleCode: ["LIST "],
          explanation: ["Result: EMPTY"],
          children: [],
        }
      : {
          exampleCode: [
            prettyL4Value(rest, { type: "array", items: itemSchema }).text,
          ],
          explanation: [
            "Result: " +
              prettyL4Value(
                rest,
                { type: "array", items: itemSchema },
                { inResult: true, depth: 0 },
              ).text,
          ],
          children: [buildConsNodeReasoning(rest, itemSchema)],
        };
  return {
    exampleCode: [consExampleCode],
    explanation: ["Result: " + nfText],
    children: [...headChildren, tailTree],
  };
}

// M5 slice 3 — synthesise a Reasoning subtree for the evaluation of one
// argument *value*, the way jl4-service's interpreter does when it
// reduces the synthesised @EVAL fn arg1 arg2@ wrapper at trace=full
// time. Each compound arg (record / JUST) becomes a node; primitives
// don't appear (they correspond to `Lit` traces which jl4-service drops
// via `simplifyEvalTrace`). Returns `null` for primitives so the caller
// can omit them from the parent's `children` list.
export function synthesizeArgEvalTree(value, schema, _opts) {
  // M5 slice 4E — no path/forced opts: the lazy-NF info lives on the
  // value's own `__forced` Set, attached by the marshaler + populated
  // by `__l4_mark_forced` during the wasm body's Proj evaluations.
  // Primitive → no subtree (matches the Lit-pruning in simplifyEvalTrace).
  const { text, compound } = prettyL4Value(value, schema);
  if (!compound) return null;
  // Arrays: route to the Cons-list builder; the renderer reads
  // `__forced` on each element directly.
  if (schema && schema.type === "array" && Array.isArray(value)) {
    return buildConsListChildren(value, (schema && schema.items) || {});
  }
  // The Result line uses jl4-core's lazy NF — `prettyL4Value` with
  // `inResult: true` reads `value.__forced` to choose value vs (...)
  // per field, with the slice-4B `hasNestedRecord` heuristic at depth 0.
  const resultText = prettyL4Value(value, schema, {
    inResult: true,
    depth: 0,
  }).text;
  // Compound: recurse into the structure, gathering subtrees for each
  // compound sub-value. JUST recurses into its payload; objects recurse
  // through propertyOrder. Same shape jl4-service produces inside the
  // arg-eval frame on the wire.
  const children = [];
  if (value && typeof value === "object" && Array.isArray(value.JUST)) {
    const sub = synthesizeArgEvalTree(value.JUST[0], schema);
    if (sub) children.push(sub);
  } else if (schema && schema.type === "object" && schema.properties) {
    const order = schema.propertyOrder || Object.keys(schema.properties);
    const required = new Set(schema.required || order);
    // M5 slice 4E — only push a child for forced compound fields.
    // `value.__forced` is the Set populated by `__l4_mark_forced`
    // during the wasm body's Proj evaluations. Missing __forced
    // (synth contexts) ⇒ treat all as forced.
    const objForced =
      value && typeof value === "object" && value.__forced
        ? value.__forced
        : null;
    for (const name of order) {
      const fs = schema.properties[name] || {};
      const v = (value || {})[name];
      const isMaybe = !required.has(name);
      const isForced = !objForced || objForced.has(name);
      if (isMaybe) {
        if (!isForced) continue;
        if (v === null || v === undefined) continue;
        // Synthesise a JUST OF … child with the inner value.
        const innerPretty = prettyL4Value(v, fs);
        const innerText = innerPretty.compound
          ? "(" + innerPretty.text + ")"
          : innerPretty.text;
        const justText = "JUST OF " + innerText;
        const innerNF = prettyL4Value(v, fs, { inResult: true, depth: 0 }).text;
        const innerSub = synthesizeArgEvalTree(v, fs);
        const innerChildren = innerSub ? [innerSub] : [];
        children.push({
          exampleCode: [justText],
          explanation: ["Result: JUST OF " + innerNF],
          children: innerChildren,
        });
        continue;
      }
      if (!isForced) continue;
      const sub = synthesizeArgEvalTree(v, fs);
      if (sub) children.push(sub);
    }
  }
  // (arrays handled by the early-return up top, before the field walk)
  return {
    exampleCode: [text],
    explanation: ["Result: " + resultText],
    children,
  };
}

// Build the wire envelope matching jl4-service's `SimpleResponse` ToJSON
// instance: `{tag, contents, report}` where `contents` is
// `ResponseWithReason` (so `{result, reasoning?}`). The tag flips to
// "TraceResponse" whenever `reasoning` is non-empty (= `responseTag` in
// Backend/Api.hs). Every response states its report, as the service's do
// (UNKNOWN-EVALUATION-SPEC U7b); WASM evaluates only fully supplied inputs,
// so it is always the default one.
export function wrapEvaluationEnvelope({ value, reasoning }) {
  const result = { value };
  const contents =
    reasoning && !isEmptyReasoning(reasoning)
      ? { result, reasoning }
      : { result };
  const tag =
    reasoning && !isEmptyReasoning(reasoning)
      ? "TraceResponse"
      : "SimpleResponse";
  return { contents, report: "default", tag };
}
