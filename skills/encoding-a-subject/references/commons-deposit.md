# Depositing an encoding in Commons

[`legalese/commons`](https://github.com/legalese/commons) is the corpus repository: it holds law, and `legalese/l4-ide` holds tools.
It was called `canon` until October 2026.

## What the contribution must look like

Read the commons [encoding guide](https://github.com/legalese/commons/blob/main/ENCODING-GUIDE.md) before you create a file there.
It is the one home for these rules, so this page does not repeat them; where the two disagree, follow the guide.

| for                                                            | read, in the guide                                                                                                                                                                                                         |
| -------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| where a subject and an encoding go, and which files each holds | [The folder tree](https://github.com/legalese/commons/blob/main/ENCODING-GUIDE.md#the-folder-tree)                                                                                                                         |
| the fields of `subject.json` and `encoding.json`               | [`subject.json`](https://github.com/legalese/commons/blob/main/ENCODING-GUIDE.md#the-fields-in-subjectjson), [`encoding.json`](https://github.com/legalese/commons/blob/main/ENCODING-GUIDE.md#the-fields-in-encodingjson) |
| what `NOTES.md` says, and how to commit                        | [Files, notes and commits](https://github.com/legalese/commons/blob/main/ENCODING-GUIDE.md#9-files-notes-and-commits)                                                                                                      |
| whose seat the encoding is written from                        | [Whose seat](https://github.com/legalese/commons/blob/main/ENCODING-GUIDE.md#2-whose-seat)                                                                                                                                 |
| the record of each linked source, and the licence              | [Sources](https://github.com/legalese/commons/blob/main/ENCODING-GUIDE.md#8-sources)                                                                                                                                       |
| contributing from outside Legalese                             | [Fork and pull request](https://github.com/legalese/commons/blob/main/ENCODING-GUIDE.md#contributing-from-outside-legalese-fork-and-pull-request)                                                                          |

A new encoding links to its sources and leaves their text out, and texts already stored in Commons stay.
The `check.sh` kept in `legalese/commons`, unlike this skill's `assets/check.sh`, compares the quotation lines of a linked source with a copy that you supply, with `--texts DIR` or `SOURCE_TEXT_DIR`, and reports each line as compared, NOT COMPARED or wrong ([source record, section 11](https://github.com/legalese/commons/blob/main/docs/source-record/README.md#11-a-linked-source)).

Three things the guide does not say:

- A subject's folder may also hold a `README.md`: the law in a paragraph, for a human.
- A subdivision's folder is named by the suffix of its ISO 3166-2 code, as in `uk/sct` (commons [directory conventions, section 2.2](https://github.com/legalese/commons/blob/main/docs/directory-conventions.md#22-codes-precisely)).
- A regulation's folder may take an established nickname, such as `regcf` ([section 2.3](https://github.com/legalese/commons/blob/main/docs/directory-conventions.md#23-leaf-slugs-for-enacted-law)).

A full worked example of `NOTES.md` is in `subjects/il/hvac-work-licensing-2025/encodings/legalese/`.
It is an older folder, with its source texts in `source/` and no seat recorded, so take the layout and the fields from the guide, not from it.

## The target

An encoding deposited in Commons states which compiler it was written to be read by, `main` or `unstable` (the brief's target), in `NOTES.md`.
For target `main`, `NOTES.md` also carries the output of `check.sh` with its main columns, and the main build it compared with: the `l4 --version` line, such as `1.6.98 (main, 7689b0d, 2026-10-19)`.
Put the main step's result in the `checks` field of `encoding.json` as well.
If you copy `check.sh` into the encoding's folder, copy `fetch-main-l4.sh` beside it.

`check.sh` also records the builds itself, in a `checked_with` list in the `encoding.json` of the folder whose modules it ran (the folder it is in, unless you give it another): one row for the `l4` that ran the modules (role `writer`) and, for target `main`, one for the main build (role `main-check`).
Each row carries the first line of `l4 --version`, with trailing whitespace stripped, the commit it names, the target, the UTC date, `basis: "measured"`, whether the run was `clean`, and `modules_sha256`, which step 7 of `SKILL.md` defines (a digest of the checked `.l4` files, sorted by basename in byte order, as with `LC_ALL=C sort`).
A build that says `dev` gets no row of its own, and the other build's row is still written, so run with a prerelease or `main` build.
The older `l4_version` field is a coarse label (usually an extension release) and `check.sh` does not touch it.

## The commands

Before you push, check the source's licence, because what you push to Commons, or to a fork of it, is public.
The guide's [Sources](https://github.com/legalese/commons/blob/main/ENCODING-GUIDE.md#8-sources) section says which terms are fine and which need a decision first.
If you cannot find out what the terms are, ask Michael before you quote it ([The folder tree](https://github.com/legalese/commons/blob/main/ENCODING-GUIDE.md#the-folder-tree)).

These go in the same commit as the encoding:

- for a new subject, its row in `subjects/README.md` and its attribution in `NOTICE`; they drift silently if you leave them for later;
- if the encoding closes an entry in a requirement ledger, that ledger ([guide, section 7](https://github.com/legalese/commons/blob/main/ENCODING-GUIDE.md#7-the-requirement-ledgers-and-running-scenarios)): remove the `# ` from the ledger line below.

Members of the `legalese` GitHub organisation commit straight to `main`:

```bash
git -C <commons> switch main && git -C <commons> pull --ff-only
git -C <commons> add subjects/<jurisdiction>/<slug> subjects/README.md NOTICE
# git -C <commons> add subjects/<jurisdiction>/requirements.jsonl
git -C <commons> commit -m "<jurisdiction>/<slug>: <what this encodes, in a line>"
git -C <commons> push origin main
```

Everyone else is welcome through a fork and a pull request:

```bash
gh repo fork legalese/commons --clone -- --filter=blob:none --sparse
cd commons
git sparse-checkout add docs subjects/<jurisdiction>/<slug>
git switch -c <jurisdiction>-<slug>
# write your files, then:
git add subjects/<jurisdiction>/<slug> subjects/README.md NOTICE
# git add subjects/<jurisdiction>/requirements.jsonl
git commit -m "<jurisdiction>/<slug>: <what this encodes, in a line>"
git push -u origin HEAD
gh pr create --repo legalese/commons --base main \
  --title "<jurisdiction>/<slug>: <what this encodes, in a line>" \
  --body "<the l4 build you checked with, and what you did not cover>"
```

Nothing in Commons re-runs your tests after you push, so the numbers in `NOTES.md` are a point-in-time record: say which `l4` build produced them, and, for target `main`, which main build `check.sh` compared them with.
