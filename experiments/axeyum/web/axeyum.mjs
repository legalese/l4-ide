// Ask Axeyum in a worker. Its own time limit is cooperative, as its guide to the browser says
// (docs/user-guide/wasm.md, at b7cecdf420), so a long step can run past it. The limit is kept
// here: past it the worker is ended and a new one started.

export class Axeyum {
  #worker;
  #next = 0;
  #last = Promise.resolve();
  #start() {
    this.#worker = new Worker(new URL("./axeyum-worker.mjs", import.meta.url), {
      type: "module",
    });
    this.loaded = new Promise((ok, no) => {
      this.#worker.onmessage = ({ data }) => data.ready && ok(data.ready);
      this.#worker.onerror = (e) =>
        no(new Error(e.message || "the Axeyum worker did not start"));
    });
  }
  constructor() {
    this.#start();
  }
  /**
   * One question at a time: a second waits for the first, and its time starts when it is sent.
   * @returns {Promise<{ok?: string, error?: string, ms: number}>}
   */
  ask(script, seconds) {
    const answer = this.#last.then(() => this.#send(script, seconds));
    this.#last = answer.catch(() => {});
    return answer;
  }
  async #send(script, seconds) {
    await this.loaded;
    const id = this.#next++;
    return new Promise((resolve) => {
      const done = (r) => (clearTimeout(timer), resolve(r));
      // a proof stands though there was no time for its certificate, or making it stopped short
      const restart = (error, ok) => {
        this.#worker.terminate();
        this.#start();
        done(ok ? { ok, ms: seconds * 1000 } : { error, ms: seconds * 1000 });
      };
      let standing;
      const timer = setTimeout(() => {
        restart(`timeout after ${seconds}s`, standing);
      }, seconds * 1000);
      this.#worker.onerror = (e) => restart(`Axeyum crashed: ${e.message}`);
      this.#worker.onmessage = ({ data }) => {
        if (data.id !== id) return;
        if (data.standing) standing = data.standing;
        else if (data.dead) restart(data.error, standing);
        else done(data);
      };
      this.#worker.postMessage({ id, script, ms: seconds * 1000 });
    });
  }
}
