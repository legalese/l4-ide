// Skills over MCP (the io.modelcontextprotocol/skills extension, public beta): a skill is a directory holding SKILL.md,
// listed with a manifest of every file's uri, size and sha256 digest; files are also readable as resources.
// Wire names follow another MCP server that was seen loading a skill in interactive Claude Code 2.1.332;
// claude.ai and the desktop app's Chat are NOT known to load it.
import fs from "node:fs";
import path from "node:path";
import crypto from "node:crypto";

export const SKILLS_EXT = "io.modelcontextprotocol/skills";

function walk(dir) {
  const out = [];
  for (const e of fs
    .readdirSync(dir, { withFileTypes: true })
    .sort((a, b) => a.name.localeCompare(b.name))) {
    if (e.name.startsWith(".")) continue;
    const p = path.join(dir, e.name);
    if (e.isDirectory()) out.push(...walk(p));
    else if (e.isFile()) out.push(p);
  }
  return out;
}

/** Parse the simple `key: value` frontmatter of a SKILL.md (one line per key, as our skills write it). */
export function frontmatter(md) {
  const m = /^---\n([\s\S]*?)\n---\n/.exec(md);
  const fm = {};
  if (m)
    for (const ln of m[1].split("\n")) {
      const i = ln.indexOf(":");
      if (i > 0) fm[ln.slice(0, i).trim()] = ln.slice(i + 1).trim();
    }
  return { fm, body: m ? md.slice(m[0].length) : md };
}

/** dirs: skill directories, each holding SKILL.md. A directory without one is refused loudly. */
export function loadSkills(dirs) {
  const skills = [],
    files = new Map();
  for (const dir of dirs) {
    const skillMd = path.join(dir, "SKILL.md");
    if (!fs.existsSync(skillMd))
      throw new Error(`skill directory ${dir} has no SKILL.md`);
    const { fm } = frontmatter(fs.readFileSync(skillMd, "utf8"));
    const name = fm.name || path.basename(dir);
    const resources = [];
    for (const p of walk(dir)) {
      const rel = path.relative(dir, p).split(path.sep).join("/");
      const data = fs.readFileSync(p);
      const uri = `skill://${name}/${rel}`;
      resources.push({
        uri,
        size: data.length,
        digest:
          "sha256:" + crypto.createHash("sha256").update(data).digest("hex"),
      });
      files.set(uri, {
        text: data.toString("utf8"),
        mimeType: rel.endsWith(".md") ? "text/markdown" : "text/plain",
      });
    }
    skills.push({
      uri: `skill://${name}/SKILL.md`,
      frontmatter: fm,
      resources,
    });
  }
  return {
    skills,
    files,
    totalBytes: [...files.values()].reduce(
      (n, f) => n + Buffer.byteLength(f.text),
      0,
    ),
  };
}
