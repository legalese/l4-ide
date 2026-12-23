// One Axeyum in a worker, so that the page stays responsive and can stop it.
import init, {
  certify,
  late,
  revision,
  solve,
} from "../out/axeyum/l4_axeyum.js";

const ready = init();
// a string is Axeyum's own reason; anything else is a trap, after which the module is not used again
const why = (e) =>
  typeof e === "string"
    ? { error: e }
    : { error: `Axeyum crashed: ${e}`, dead: true };
onmessage = async ({ data: { id, script, ms } }) => {
  await ready;
  const started = performance.now();
  const passed = () => performance.now() - started;
  let answer;
  try {
    answer = { ok: solve(script, ms) };
  } catch (e) {
    answer = why(e);
  }
  if (answer.ok?.startsWith("unsat")) {
    // The certificate can take far longer than the proof: this stands if it is not ready in time,
    // or if making it traps, as it does here for the proof that no square is negative (b7cecdf420,
    // 2026-12-23). Axeyum's own browser build does not offer the call that makes one.
    postMessage({
      id,
      ms: passed(),
      standing: `${answer.ok}; note: ${late()}\n`,
    });
    try {
      answer.ok += `; note: ${certify(script, Math.max(1, ms - passed()))}\n`;
    } catch (e) {
      answer = why(e);
    }
  }
  postMessage({ id, ms: passed(), ...answer });
};
postMessage({ ready: await ready.then(() => revision()) });
