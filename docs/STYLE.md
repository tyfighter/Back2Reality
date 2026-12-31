# Writing B2R's documentation

How the documents under `docs/` are organised and written. Read this before adding to them.

## The kinds of document

- **[guide.md](guide.md)** is for people who use B2R: what to do, in the order in which they need
  it. How something works, and how it is known, stands elsewhere.
- **Reference documents** (`docs/*.md`, `docs/re/*.md`) describe how a part of the emulator works
  now, what is known about the hardware or the SGI software it models, and how well it is known. A
  reader should be able to use one without knowing the project's history. Each subject has one
  document: before you begin a new one, look whether it is a section of one that is there.
- **[ideas.md](ideas.md)** has what could be done and hasn't been begun,
  [perf-ledger.md](perf-ledger.md) the measurements.

**The RealityEngine manual** (`docs/manual/`) is neither. It describes the hardware and SGI's
software in the form and the voice of a Silicon Graphics publication, and doesn't mention the
emulator or how a thing was found out. Its rules:

- A statement without a mark is CONFIRMED, † is INFERRED and ‡ is a GUESS. Its Appendix I names the
  sources. A finding goes first into the reference document with its evidence, then into the manual.
- US spelling, no contractions, everything in our own words: SGI's names and numbers, never its
  text.
- `python -I -B -X utf8 tools/manual/mkmanual.py --fix` typesets the PDF. It also writes the numbers
  of captions, the texts of cross references, `figures/*.svg` and `README.md` there: change the
  chapters and `tools/manual/figures.py` instead. The markup is in the script's header.

## A reference document

1. A title and a summary paragraph: what the part is, what it does, where its code is.
2. **Status**: what works, what is modelled and what isn't, as of the last check, with that check's
   date.
3. The body: the design, its interfaces (options, files, formats, registers), its behaviour, its
   limits.
4. **Open questions.**
5. **Sources**: the code, SGI's documents and headers, the traces, related documents.

A short document may fold these together, keeping the order.

## Evidence

- A statement about the hardware or SGI's software says how it is known:
  - **CONFIRMED**: by a test that would have failed otherwise (an injection, a trace, a datasheet,
    SGI's code or headers);
  - **INFERRED**: from indirect evidence, named;
  - **GUESS**.
- Keep every label and its evidence when editing, and never strengthen a claim in an edit.
- Facts Ty supplied are attributed: "(Ty)".
- A measurement carries its date, the commit or the build id
  ([tools/perf/build_id.py](../tools/perf/build_id.py)), the configuration and the load. A reference
  document keeps the current numbers; [perf-ledger.md](perf-ledger.md) keeps the series.
- **What was learned about speed stands in three places:** as a comment at the code it holds for,
  with the figure and its date; as a rule in [tuning.md](tuning.md), or in the reference document of
  that part; and with its measurements in the ledger. A form that was tried and gained nothing is
  recorded too. Otherwise the next one to tidy the code undoes it (Ty, 2026-12-29).

## What isn't kept

The documents describe the present version. When something changes, its text is changed, not added
to. Git keeps the rest (Ty, 2026-12-30: "Delete out of date or unnecessary documentation"):

- how something was found or built, unless a sentence of it explains why it is as it is;
- plans and proposals once they are built or dropped;
- logs, phase by phase or session by session;
- what used to be so ("until 2026-12-06 ..."), and measurements that newer ones have replaced.

What stays: rules with their reasons, evidence with its source, Ty's decisions, open questions, and
what was tried and gained nothing, in a line.

## Decisions

Ty's decisions stay in the reference, one dated line each, for example: "Decision (Ty, 2026-11-11):
IRIX's own bugs are fixed in guest memory, never by changing SGI's files."

## Names, headings and links

- **The project is Back2Reality, B2R for short.** The full name stands in titles, on the two front
  pages, in the manual, and where a person first meets the program: its windows' titles, its
  library's folder. Sentences say B2R, without an article; the program, its files and its commands
  are `b2r`, constants `B2R`. The project was called insane until 2026-12-26 and Veduta until
  2026-12-28. Those names stay where they are part of a record: executables built then
  (`insane_ip17.exe`), quoted words, and a disk that was set up under one of them
  ([files.md](files.md#setting-a-disk-up)).
- **File names don't change.** Code comments cite documents by name (`grep -rn "irix-tlb.md"`).
- **Headings that anything cites keep their text.** Code, tools and other documents cite sections by
  quoted heading (`hle-irisgl.md "Primitives"`) or by anchor (`re-raster.md#clamping`). Other
  headings may be renamed.
- Links are relative and must resolve.
- Lines of code are cited as `[file.asm:10-20](../file.asm#L10)`; they move with the code, so they
  are checked before a commit.
- **Generated pages aren't edited by hand.** `tools/re/cmdmap.py` writes `commands.md`,
  `gfxinit.md`, `irisgl.md`, `opengl.md` and `xserver.md` in `docs/re/`: change the generator
  instead. [sizes.txt](sizes.txt) is written by `tools/sizes.py --keep`.

## Voice and form

- Present tense for what the code does; past tense only for history.
- No "I", "we" or "tonight", and no session chatter.
- Name Ty where a decision or a fact is theirs; use they/them.
- Plain, exact words, with units on numbers and code names in backticks.
- Markdown with `#` headings, tables for registers and commands, fenced blocks for commands.
- Wrap lines at about 100 columns, as the existing documents do.
