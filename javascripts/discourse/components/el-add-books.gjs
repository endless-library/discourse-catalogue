import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { fn } from "@ember/helper";
import { on } from "@ember/modifier";
import { action } from "@ember/object";
import {
  booksFromCsv,
  cleanIsbn,
  csvTemplate,
  downloadText,
  extractIsbns,
  newRowId,
  parseCsv,
} from "../lib/book-tools";
import auth, { LibraryAuthError } from "../lib/library-api";
import ElBookFields from "./el-book-fields";
import ElReadingBook from "./el-reading-book";

// Library Manager → Add books.
//
// 1. pick the shelf (the sheet tab) the books go on: the librarian's own by
//    default, via the Shelf Owners sheet
// 2. find them: a list of ISBNs, a CSV file, or searching / typing them in
// 3. check the list (anything can be fixed in place), then add
//
// The lookups and the writing to the sheet happen in CatalogueEditor.js.
const isEq = (a, b) => a === b;
const LOOKUP_BATCH = 25;
const MAX_ROWS = 500;

const MODES = [
  { id: "isbn", label: "ISBN list" },
  { id: "csv", label: "Upload CSV" },
  { id: "manual", label: "Search or type in" },
];

const STATUS = {
  pending: "Looking it up…",
  found: "Found: details filled in",
  notfound: "No match found: fill in the details",
  invalid: "That ISBN doesn't look right",
  failed: "Couldn't look this up: fill in the details",
  ready: "",
};

const plural = (n, word) => `${n} ${word}${n === 1 ? "" : "s"}`;
const norm = (s) => String(s || "").toLowerCase().replace(/[^a-z0-9]/g, "");

export default class ElAddBooks extends Component {
  @tracked shelf = this.defaultShelf();
  @tracked mode = "isbn";
  @tracked isbnText = "";
  @tracked rows = [];
  @tracked busy = null; // "lookup" | "search" | "add"
  @tracked progress = "";
  @tracked message = null; // { kind: "ok" | "error", text }
  @tracked query = "";
  @tracked results = null;
  @tracked manual = {};
  @tracked report = null; // what the last "Add" did

  defaultShelf() {
    const shelves = this.args.info?.shelves || [];
    const mine = shelves.filter((s) => s.mine);
    return mine.length ? mine[0].tab : "";
  }

  // ── Shelf ──────────────────────────────────────────────────────────────────

  get shelfOptions() {
    const shelves = (this.args.info?.shelves || []).slice();
    shelves.sort((a, b) => (b.mine ? 1 : 0) - (a.mine ? 1 : 0) || a.tab.localeCompare(b.tab));
    return shelves.map((s) => ({
      tab: s.tab,
      selected: s.tab === this.shelf,
      label: `${s.tab}${s.mine ? " (yours)" : s.owner ? ` (${s.owner})` : ""} · ${plural(s.count, "book")}`,
    }));
  }

  get hasMyShelf() {
    return (this.args.info?.shelves || []).some((s) => s.mine);
  }

  @action
  setShelf(event) {
    this.shelf = event.target.value;
    this.report = null;
  }

  // ── Modes ──────────────────────────────────────────────────────────────────

  get modes() {
    return MODES;
  }

  get isIsbn() {
    return this.mode === "isbn";
  }

  get isCsv() {
    return this.mode === "csv";
  }

  get isManual() {
    return this.mode === "manual";
  }

  @action
  setMode(mode) {
    this.mode = mode;
    this.message = null;
  }

  @action
  setText(field, event) {
    this[field] = event.target.value;
  }

  // ── Already in the catalogue? ──────────────────────────────────────────────

  get index() {
    const books = this.args.books || [];
    if (this._indexFor !== books) {
      const byIsbn = new Map();
      const byTitle = new Map();
      for (const b of books) {
        const i = String(b.isbn || "").replace(/\D/g, "");
        if (i && !byIsbn.has(i)) {
          byIsbn.set(i, b);
        }
        const k = `${norm(b.title)}|${norm(b.author)}`;
        if (norm(b.title) && !byTitle.has(k)) {
          byTitle.set(k, b);
        }
      }
      this._indexFor = books;
      this._index = { byIsbn, byTitle };
    }
    return this._index;
  }

  // ── The list ───────────────────────────────────────────────────────────────

  get viewRows() {
    const { byIsbn, byTitle } = this.index;
    const seen = new Set();
    return this.rows.map((r) => {
      const f = r.f;
      const title = String(f.Title || "").trim();
      const isbn = String(f["ISBN-13"] || "").replace(/\D/g, "");
      const inCatalogue = isbn ? byIsbn.get(isbn) : null;
      const inList = isbn && seen.has(isbn);
      if (isbn) {
        seen.add(isbn);
      }
      const similar = !isbn && title ? byTitle.get(`${norm(title)}|${norm(f.Author)}`) : null;

      let dupe = null;
      if (inCatalogue) {
        dupe = `Already in the catalogue (${inCatalogue.collection || "no tab"}).`;
      } else if (inList) {
        dupe = "This ISBN is in the list above already.";
      }
      const needsTitle = !title;
      const blocked = needsTitle || (!!dupe && !r.allowDup);
      const bits = [f.Author, f.Year, isbn].filter(Boolean);
      return {
        ...r,
        title,
        meta: bits.join(" · "),
        needsTitle,
        dupe,
        similar: similar ? `Looks like one already in the catalogue (${similar.collection || "no tab"}).` : null,
        blocked,
        statusText: needsTitle && r.status !== "pending" ? "Needs a title" : STATUS[r.status] ?? "",
        statusBad: needsTitle && r.status !== "pending",
        pending: r.status === "pending",
      };
    });
  }

  get readyRows() {
    return this.viewRows.filter((r) => !r.blocked && !r.pending);
  }

  get blockedCount() {
    return this.viewRows.filter((r) => r.blocked).length;
  }

  get hasRows() {
    return this.rows.length > 0;
  }

  get isBusy() {
    return !!this.busy;
  }

  get canAdd() {
    return !!this.shelf && this.readyRows.length > 0 && !this.busy;
  }

  get addLabel() {
    if (this.busy === "add") {
      return "Adding…";
    }
    const n = this.readyRows.length;
    return `Add ${plural(n, "book")}${this.shelf ? ` to ${this.shelf}` : ""}`;
  }

  get addHint() {
    if (!this.hasRows) {
      return "Books you find appear here to check before they're added.";
    }
    if (!this.shelf) {
      return "Choose a shelf above.";
    }
    const parts = [];
    if (this.blockedCount) {
      parts.push(`${plural(this.blockedCount, "book")} won't be added until fixed or marked as another copy.`);
    }
    return parts.join(" ");
  }

  addRows(items) {
    const room = MAX_ROWS - this.rows.length;
    if (items.length > room) {
      this.message = { kind: "error", text: `A list can hold ${MAX_ROWS} books at a time; the rest were left out.` };
      items = items.slice(0, Math.max(0, room));
    }
    const added = items.map((i) => ({
      id: newRowId(),
      f: { ...i.f },
      cover: i.cover || "",
      status: i.status || "ready",
      open: false,
      allowDup: false,
    }));
    this.rows = [...this.rows, ...added];
    this.report = null;
    return added;
  }

  patchRow(id, patch) {
    this.rows = this.rows.map((r) => (r.id === id ? { ...r, ...patch } : r));
  }

  @action
  toggleOpen(id) {
    const row = this.rows.find((r) => r.id === id);
    if (row) {
      this.patchRow(id, { open: !row.open });
    }
  }

  @action
  setRowField(id, key, value) {
    const row = this.rows.find((r) => r.id === id);
    if (row) {
      this.patchRow(id, { f: { ...row.f, [key]: value } });
    }
  }

  @action
  toggleDup(id, event) {
    this.patchRow(id, { allowDup: event.target.checked });
  }

  @action
  removeRow(id) {
    this.rows = this.rows.filter((r) => r.id !== id);
  }

  @action
  clearRows() {
    this.rows = [];
    this.report = null;
  }

  // ── Looking up ISBNs ───────────────────────────────────────────────────────

  handleError(e) {
    if (e instanceof LibraryAuthError) {
      this.args.onExpired?.();
      return;
    }
    this.message = { kind: "error", text: e.message || String(e) };
  }

  // Fills in blanks on rows that have an ISBN, from Open Library / Google Books.
  async lookupRows(rows) {
    const withIsbn = rows.filter((r) => /^\d{13}$/.test(String(r.f["ISBN-13"] || "")));
    const ids = new Set(withIsbn.map((r) => r.id));
    const noIsbn = rows.filter((r) => !ids.has(r.id));
    noIsbn.forEach((r) => this.patchRow(r.id, { status: r.f.Title ? "ready" : "invalid" }));
    if (!withIsbn.length) {
      return;
    }
    withIsbn.forEach((r) => this.patchRow(r.id, { status: "pending" }));

    const isbns = [...new Set(withIsbn.map((r) => r.f["ISBN-13"]))];
    this.busy = "lookup";
    let done = 0;
    try {
      for (let i = 0; i < isbns.length; i += LOOKUP_BATCH) {
        const chunk = isbns.slice(i, i + LOOKUP_BATCH);
        this.progress = `Looking up ${Math.min(i + LOOKUP_BATCH, isbns.length)} of ${isbns.length}…`;
        let found = {};
        let failed = false;
        try {
          const r = await auth.call("lookupIsbns", { isbns: chunk });
          if (r.ok) {
            found = r.results || {};
          } else {
            failed = true;
            this.message = { kind: "error", text: r.error || "The lookup didn't work." };
          }
        } catch (e) {
          if (e instanceof LibraryAuthError) {
            throw e;
          }
          failed = true;
          this.message = { kind: "error", text: e.message || String(e) };
        }
        withIsbn
          .filter((r) => chunk.includes(r.f["ISBN-13"]))
          .forEach((r) => {
            const meta = found[r.f["ISBN-13"]];
            const current = this.rows.find((x) => x.id === r.id);
            if (!current) {
              return;
            }
            if (meta && meta.Title) {
              const f = { ...current.f };
              Object.keys(meta).forEach((k) => {
                if (k !== "cover" && meta[k] !== "" && meta[k] != null && !String(f[k] || "").trim()) {
                  f[k] = String(meta[k]);
                }
              });
              this.patchRow(r.id, { f, cover: current.cover || meta.cover || "", status: "found" });
              done++;
            } else {
              const ok = cleanIsbn(r.f["ISBN-13"])?.ok;
              this.patchRow(r.id, { status: failed ? "failed" : ok ? "notfound" : "invalid" });
            }
          });
      }
      if (!this.message) {
        this.message = {
          kind: "ok",
          text: `Matched ${done} of ${isbns.length} ISBN${isbns.length === 1 ? "" : "s"}.${
            done < isbns.length ? " The others are marked: open them to type in the details." : ""
          }`,
        };
      }
    } catch (e) {
      this.handleError(e);
    } finally {
      this.busy = null;
      this.progress = "";
    }
  }

  @action
  async findIsbns() {
    this.message = null;
    const list = extractIsbns(this.isbnText);
    if (!list.length) {
      this.message = {
        kind: "error",
        text: "No ISBNs found. They have 10 or 13 digits; 13-digit ones start with 978 or 979.",
      };
      return;
    }
    const have = new Set(this.rows.map((r) => String(r.f["ISBN-13"] || "")));
    const fresh = list.filter((c) => !have.has(c.isbn));
    if (!fresh.length) {
      this.message = { kind: "ok", text: `All ${plural(list.length, "ISBN")} are in the list already.` };
      return;
    }
    const added = this.addRows(fresh.map((c) => ({ f: { "ISBN-13": c.isbn }, status: "pending" })));
    this.isbnText = "";
    await this.lookupRows(added);
  }

  // ── CSV ────────────────────────────────────────────────────────────────────

  @action
  downloadTemplate() {
    downloadText("books-template.csv", csvTemplate());
  }

  @action
  async chooseFile(event) {
    const input = event.target;
    const file = input.files && input.files[0];
    if (!file) {
      return;
    }
    this.message = null;
    try {
      if (file.size > 2 * 1024 * 1024) {
        throw new Error("That file is too big. Split it into smaller files of up to 500 books.");
      }
      const { books, ignored, headerless } = booksFromCsv(parseCsv(await file.text()));
      if (!books.length) {
        this.message = {
          kind: "error",
          text: "No books found in that file. The first row should be the column names (Title, Author, ISBN-13…): the template shows how.",
        };
        return;
      }
      const have = new Set(this.rows.map((r) => String(r.f["ISBN-13"] || "")).filter(Boolean));
      const fresh = books.filter((b) => !b["ISBN-13"] || !have.has(b["ISBN-13"]));
      const added = this.addRows(
        fresh.map((f) => ({ f, status: f.Title ? "ready" : f["ISBN-13"] ? "pending" : "invalid" }))
      );
      const needLookup = added.filter((r) => !r.f.Title && r.f["ISBN-13"]);
      const note = [
        `Read ${plural(books.length, "book")} from ${file.name}${headerless ? " (a plain list of ISBNs)" : ""}.`,
        ignored.length ? `Columns not used: ${ignored.join(", ")}.` : "",
        books.length > fresh.length ? `${plural(books.length - fresh.length, "book")} already in the list were skipped.` : "",
      ]
        .filter(Boolean)
        .join(" ");
      if (needLookup.length) {
        await this.lookupRows(needLookup);
        const m = this.message;
        this.message = m?.kind === "ok" ? { kind: "ok", text: `${note} ${m.text}` } : m || { kind: "ok", text: note };
      } else {
        this.message = { kind: "ok", text: note };
      }
    } catch (e) {
      this.message = { kind: "error", text: e.message || String(e) };
    } finally {
      input.value = "";
    }
  }

  // ── Search and type in ─────────────────────────────────────────────────────

  @action
  async search(event) {
    event?.preventDefault();
    const q = this.query.trim();
    if (!q) {
      return;
    }
    this.busy = "search";
    this.progress = "Searching…";
    this.message = null;
    this.results = null;
    try {
      const r = await auth.call("searchBooks", { q });
      if (!r.ok) {
        throw new Error(r.error || "The search didn't work.");
      }
      this.results = (r.results || []).map((x, i) => ({
        id: `s${i}`,
        src: x.src,
        f: x.f,
        cover: x.cover,
        title: x.f.Title,
        meta: [x.f.Author, x.f.Year || x.f["Year first published"], x.src].filter(Boolean).join(" · "),
      }));
      if (!this.results.length) {
        this.message = { kind: "ok", text: "No results. Try fewer words, or type the book in below." };
      }
    } catch (e) {
      this.handleError(e);
    } finally {
      this.busy = null;
      this.progress = "";
    }
  }

  @action
  addResult(result) {
    this.addRows([{ f: result.f, cover: result.cover, status: "ready" }]);
  }

  get manualReady() {
    return !!String(this.manual.Title || "").trim();
  }

  @action
  setManual(key, value) {
    this.manual = { ...this.manual, [key]: value };
  }

  @action
  addManual(event) {
    event?.preventDefault();
    if (!this.manualReady) {
      return;
    }
    this.addRows([{ f: this.manual, status: "ready" }]);
    this.manual = {};
    this.message = { kind: "ok", text: "Added to the list below." };
  }

  // ── Adding to the sheet ────────────────────────────────────────────────────

  @action
  async submit() {
    if (!this.canAdd) {
      return;
    }
    const send = this.readyRows;
    this.busy = "add";
    this.progress = "Writing to the sheet…";
    this.message = null;
    this.report = null;
    try {
      const r = await auth.call("addBooks", {
        shelf: this.shelf,
        books: send.map((x) => ({ ...x.f, allowDuplicate: !!x.allowDup })),
      });
      if (!r.ok) {
        this.message = { kind: "error", text: r.error || "That didn't work." };
        return;
      }
      // Rows the server left out stay in the list; the rest are done.
      const left = [...(r.skipped || [])];
      const sentIds = new Set(send.map((x) => x.id));
      this.rows = this.rows.filter((row) => {
        if (!sentIds.has(row.id)) {
          return true;
        }
        const title = String(row.f.Title || "").trim();
        const i = left.findIndex((s) => s.title === title);
        if (i === -1) {
          return false;
        }
        left.splice(i, 1);
        return true;
      });
      this.report = { added: r.added || 0, skipped: r.skipped || [], tab: r.tab };
      this.args.onChanged?.();
    } catch (e) {
      this.handleError(e);
    } finally {
      this.busy = null;
      this.progress = "";
    }
  }

  <template>
    <div class="el-lend el-add">
      <section class="el-step">
        <h2 class="el-step__title"><span class="el-step__n">1</span> Which shelf?</h2>
        <label class="el-adv__field el-add__shelf">
          <span>Add to this tab of the library sheet</span>
          <select {{on "change" this.setShelf}}>
            <option value="" selected={{isEq this.shelf ""}}>Choose a shelf…</option>
            {{#each this.shelfOptions as |s|}}
              <option value={{s.tab}} selected={{s.selected}}>{{s.label}}</option>
            {{/each}}
          </select>
        </label>
        {{#unless this.hasMyShelf}}
          <p class="el-hint">None of the tabs is linked to your forum account yet, so there's no default. Link yours under Manage catalogue → Shelves.</p>
        {{/unless}}
      </section>

      <section class="el-step">
        <h2 class="el-step__title"><span class="el-step__n">2</span> Which books?</h2>
        <div class="el-view-toggle" role="group" aria-label="How to find the books">
          {{#each this.modes as |m|}}
            <button type="button" class="el-btn {{if (isEq m.id this.mode) 'is-active'}}"
              aria-pressed={{if (isEq m.id this.mode) "true" "false"}}
              {{on "click" (fn this.setMode m.id)}}>{{m.label}}</button>
          {{/each}}
        </div>

        {{#if this.isIsbn}}
          <div class="el-add__panel">
            <p class="el-hint">Paste or type ISBNs, one per line or separated by spaces or commas. ISBN-10 and ISBN-13, with or without dashes. Details are looked up for you; books the databases don't know can be typed in.</p>
            <textarea class="el-textarea" rows="5" placeholder="9780141012919&#10;978-0-522-85634-7"
              aria-label="ISBNs" value={{this.isbnText}} {{on "input" (fn this.setText "isbnText")}}></textarea>
            <div class="el-form__actions el-add__actions">
              <button type="button" class="el-btn el-btn--primary" disabled={{this.isBusy}} {{on "click" this.findIsbns}}>Find these books</button>
            </div>
          </div>
        {{/if}}

        {{#if this.isCsv}}
          <div class="el-add__panel">
            <p class="el-hint">
              A .csv file with the column names in the first row. Only <strong>Title</strong> is needed; if a row has just an ISBN, the rest is looked up. Other columns: Author, Year, ISBN-13, Collections, Loan Variables, Publisher, Genre/Subjects, Comment… (a file exported from the sheet works too).
            </p>
            <div class="el-add__actions">
              <label class="el-btn el-btn--file">
                Choose a CSV file
                <input type="file" accept=".csv,.tsv,.txt,text/csv,text/plain" class="el-visually-hidden"
                  disabled={{this.isBusy}} {{on "change" this.chooseFile}} />
              </label>
              <button type="button" class="el-btn" {{on "click" this.downloadTemplate}}>Download a template</button>
            </div>
          </div>
        {{/if}}

        {{#if this.isManual}}
          <div class="el-add__panel">
            <form class="el-search__bar" {{on "submit" this.search}}>
              <input type="search" class="el-search__input" placeholder="Search by title, author or ISBN…"
                aria-label="Search for a book" autocomplete="off" value={{this.query}}
                {{on "input" (fn this.setText "query")}} />
              <button type="submit" class="el-btn" disabled={{this.isBusy}}>Search</button>
            </form>
            {{#if this.results}}
              <ul class="el-booklist">
                {{#each this.results as |r|}}
                  <li class="el-bookrow">
                    <span class="el-thumb">{{#if r.cover}}<img src={{r.cover}} alt="" loading="lazy" referrerpolicy="no-referrer" />{{/if}}</span>
                    <span class="el-bookrow__main">
                      <span class="el-bookrow__title">{{r.title}}</span>
                      <span class="el-bookrow__meta">{{r.meta}}</span>
                    </span>
                    <button type="button" class="el-btn" {{on "click" (fn this.addResult r)}}>Add to list</button>
                  </li>
                {{/each}}
              </ul>
            {{/if}}

            <form class="el-form" {{on "submit" this.addManual}}>
              <h3 class="el-form__title">Or type it in</h3>
              <ElBookFields @values={{this.manual}} @onChange={{this.setManual}} @idPrefix="manual" />
              <div class="el-form__actions">
                <button type="submit" class="el-btn" disabled={{if this.manualReady false true}}>Add to list</button>
              </div>
            </form>
          </div>
        {{/if}}

        {{#if this.busy}}
          <ElReadingBook @inline={{true}} @label={{this.progress}} />
        {{else if this.message}}
          <p class="el-hint {{if (isEq this.message.kind 'error') 'el-hint--warn'}}" role="status">{{this.message.text}}</p>
        {{/if}}
      </section>

      <section class="el-step el-step--basket">
        <h2 class="el-step__title"><span class="el-step__n">3</span> Check and add</h2>
        {{#if this.hasRows}}
          <ul class="el-booklist">
            {{#each this.viewRows as |r|}}
              <li class="el-bookrow el-addrow {{if r.blocked 'is-blocked'}}">
                <span class="el-thumb">{{#if r.cover}}<img src={{r.cover}} alt="" loading="lazy" referrerpolicy="no-referrer" />{{/if}}</span>
                <span class="el-bookrow__main">
                  <span class="el-bookrow__title">{{if r.title r.title "No title yet"}}</span>
                  <span class="el-bookrow__meta">{{r.meta}}</span>
                  {{#if r.statusText}}
                    <span class="el-bookrow__status {{if r.statusBad 'is-bad'}}">{{r.statusText}}</span>
                  {{/if}}
                  {{#if r.similar}}<span class="el-bookrow__status">{{r.similar}}</span>{{/if}}
                  {{#if r.dupe}}
                    <span class="el-bookrow__status is-bad">{{r.dupe}}
                      <label class="el-check">
                        <input type="checkbox" checked={{r.allowDup}} {{on "change" (fn this.toggleDup r.id)}} />
                        Add another copy anyway
                      </label>
                    </span>
                  {{/if}}
                </span>
                <span class="el-loan__actions">
                  <button type="button" class="el-btn {{if r.open 'is-active'}}" aria-expanded={{if r.open "true" "false"}}
                    {{on "click" (fn this.toggleOpen r.id)}}>{{if r.open "Done" "Edit"}}</button>
                  <button type="button" class="el-btn" aria-label="Remove {{r.title}}"
                    {{on "click" (fn this.removeRow r.id)}}>Remove</button>
                </span>
                {{#if r.open}}
                  <div class="el-addrow__edit">
                    <ElBookFields @values={{r.f}} @onChange={{fn this.setRowField r.id}} @idPrefix={{r.id}} />
                  </div>
                {{/if}}
              </li>
            {{/each}}
          </ul>
          {{#if this.addHint}}<p class="el-hint">{{this.addHint}}</p>{{/if}}
        {{else}}
          <p class="el-hint">{{this.addHint}}</p>
        {{/if}}

        <div class="el-add__actions">
          <button type="button" class="el-btn el-btn--primary" disabled={{if this.canAdd false true}}
            {{on "click" this.submit}}>{{this.addLabel}}</button>
          {{#if this.hasRows}}
            <button type="button" class="el-btn" disabled={{this.isBusy}} {{on "click" this.clearRows}}>Clear list</button>
          {{/if}}
        </div>

        {{#if this.report}}
          <ul class="el-results">
            {{#if this.report.added}}
              <li class="is-ok"><span class="el-results__mark" aria-hidden="true">✓</span>
                <strong>{{this.report.added}} book{{if (isEq this.report.added 1) "" "s"}}</strong> added to {{this.report.tab}}. They can be lent straight away; the public catalogue picks them up within the hour.</li>
            {{/if}}
            {{#each this.report.skipped as |s|}}
              <li class="is-error"><span class="el-results__mark" aria-hidden="true">✕</span>
                <strong>{{s.title}}</strong>: {{s.reason}}</li>
            {{/each}}
          </ul>
        {{/if}}
      </section>
    </div>
  </template>
}
