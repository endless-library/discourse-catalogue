import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { fn } from "@ember/helper";
import { on } from "@ember/modifier";
import { action } from "@ember/object";
import { service } from "@ember/service";
import auth, { coverOf, formatDate, LibraryAuthError } from "../lib/library-api";
import ElBookFields from "./el-book-fields";
import ElReadingBook from "./el-reading-book";

// Library Manager → Manage catalogue.
//
//   Books    find any book in the catalogue, correct its details, or remove it
//            (the row is struck through in its sheet, not deleted)
//   Shelves  which librarian each tab of the library sheet belongs to
//
// Reads and writes go through CatalogueEditor.js.
const isEq = (a, b) => a === b;
const concatRemove = (ref) => `remove:${ref}`;
const LIST_LIMIT = 40;

const words = (q) =>
  String(q || "")
    .toLowerCase()
    .split(/\s+/)
    .filter(Boolean);

export default class ElManageCatalogue extends Component {
  @service dialog;

  @tracked section = "books";
  @tracked query = "";
  @tracked shelfFilter = "";
  @tracked edit = null; // { ref, title, loading, saving, headers, orig, values, error }
  @tracked busy = null;
  @tracked notice = null; // { kind, text }

  // ── Books ──────────────────────────────────────────────────────────────────

  get shelfNames() {
    return (this.args.info?.shelves || []).map((s) => s.tab).sort((a, b) => a.localeCompare(b));
  }

  get matches() {
    const w = words(this.query);
    const shelf = this.shelfFilter;
    if (!w.length && !shelf) {
      return [];
    }
    const out = [];
    let total = 0;
    for (const b of this.args.books || []) {
      if (shelf && b.collection !== shelf) {
        continue;
      }
      if (w.length && !w.every((x) => b._hay.includes(x))) {
        continue;
      }
      total++;
      if (out.length < LIST_LIMIT) {
        out.push(b);
      }
    }
    this._total = total;
    return out;
  }

  get viewBooks() {
    const loans = this.args.loanByKey;
    return this.matches.map((b) => {
      const loan = loans?.get(b._loanKey);
      return {
        ...b,
        cover: coverOf(b),
        meta: [b.author, b.year, b.collection].filter(Boolean).join(" · "),
        loanText: loan ? `On loan to ${loan.memberName}, due ${formatDate(loan.dueDate)}` : "",
        editing: this.edit?.ref === b.ref,
      };
    });
  }

  get hasQuery() {
    return words(this.query).length > 0 || !!this.shelfFilter;
  }

  get listMeta() {
    if (!this.hasQuery) {
      return "";
    }
    const shown = this.matches.length;
    if (!shown) {
      return "No books match.";
    }
    return this._total > shown ? `Showing the first ${shown} of ${this._total}: keep typing to narrow down.` : "";
  }

  get catalogueCount() {
    return (this.args.books || []).length;
  }

  @action
  setText(field, event) {
    this[field] = event.target.value;
  }

  @action
  setSection(section) {
    this.section = section;
    this.notice = null;
  }

  @action
  dismissNotice() {
    this.notice = null;
  }

  handleError(e) {
    if (e instanceof LibraryAuthError) {
      this.args.onExpired?.();
      return;
    }
    this.notice = { kind: "error", text: e.message || String(e) };
  }

  // ── Edit ───────────────────────────────────────────────────────────────────

  @action
  async startEdit(book) {
    if (this.edit?.ref === book.ref) {
      this.edit = null;
      return;
    }
    this.notice = null;
    this.edit = { ref: book.ref, title: book.title, loading: true };
    try {
      const r = await auth.call("bookDetail", { ref: book.ref, expectTitle: book.title });
      if (!r.ok) {
        throw new Error(r.error || "Couldn't open that book.");
      }
      if (this.edit?.ref !== book.ref) {
        return;
      }
      this.edit = {
        ref: book.ref,
        title: book.title,
        loading: false,
        headers: r.headers,
        orig: r.fields,
        values: { ...r.fields },
        tab: r.tab,
      };
    } catch (e) {
      this.edit = null;
      this.handleError(e);
    }
  }

  @action
  setEditField(key, value) {
    if (this.edit) {
      this.edit = { ...this.edit, values: { ...this.edit.values, [key]: value } };
    }
  }

  @action
  cancelEdit() {
    this.edit = null;
  }

  get editChanged() {
    const e = this.edit;
    if (!e || e.loading) {
      return false;
    }
    return Object.keys(e.values).some((k) => String(e.values[k] ?? "") !== String(e.orig[k] ?? ""));
  }

  get editTitleMissing() {
    return !!this.edit && !this.edit.loading && !String(this.edit.values.Title || "").trim();
  }

  get canSave() {
    return this.editChanged && !this.editTitleMissing && !this.busy;
  }

  @action
  async saveEdit(event) {
    event?.preventDefault();
    const e = this.edit;
    if (!e || !this.canSave) {
      return;
    }
    const fields = {};
    Object.keys(e.values).forEach((k) => {
      if (String(e.values[k] ?? "") !== String(e.orig[k] ?? "")) {
        fields[k] = e.values[k];
      }
    });
    this.busy = "save";
    try {
      const r = await auth.call("updateBook", { ref: e.ref, expectTitle: e.orig.Title, fields });
      if (!r.ok) {
        this.notice = { kind: "error", text: r.error || "That didn't save." };
        return;
      }
      this.notice = { kind: "ok", text: `Saved “${r.title || e.title}”.` };
      this.edit = null;
      this.args.onChanged?.();
    } catch (err) {
      this.handleError(err);
    } finally {
      this.busy = null;
    }
  }

  // ── Remove ─────────────────────────────────────────────────────────────────

  @action
  removeBook(book) {
    const loan = book.loanText ? ` It is currently out: ${book.loanText.toLowerCase()}.` : "";
    this.dialog.yesNoConfirm({
      message: `Remove “${book.title}” (${book.collection}) from the catalogue? Its row is struck through in the sheet rather than deleted, so it can be brought back.${loan}`,
      didConfirm: async () => {
        this.busy = `remove:${book.ref}`;
        this.notice = null;
        try {
          const r = await auth.call("removeBook", { ref: book.ref, expectTitle: book.title });
          if (!r.ok) {
            this.notice = { kind: "error", text: r.error || "That didn't work." };
            return;
          }
          if (this.edit?.ref === book.ref) {
            this.edit = null;
          }
          this.notice = { kind: "ok", text: `Removed “${r.title || book.title}” from ${r.tab}.` };
          this.args.onChanged?.();
        } catch (err) {
          this.handleError(err);
        } finally {
          this.busy = null;
        }
      },
    });
  }

  isBusy = (key) => this.busy === key;

  // ── Shelves ────────────────────────────────────────────────────────────────

  get shelves() {
    const librarians = this.args.info?.librarians || [];
    return (this.args.info?.shelves || [])
      .slice()
      .sort((a, b) => a.tab.localeCompare(b.tab))
      .map((s) => ({
        ...s,
        count: `${s.count} book${s.count === 1 ? "" : "s"}`,
        options: [
          { id: "", name: "Nobody", selected: !s.ownerMemberId },
          ...librarians.map((l) => ({
            id: l.memberId,
            name: l.name + (l.username ? ` (@${l.username})` : ""),
            selected: l.memberId === s.ownerMemberId,
          })),
          // an owner who isn't a librarian any more still shows
          ...(s.ownerMemberId && !librarians.some((l) => l.memberId === s.ownerMemberId)
            ? [{ id: s.ownerMemberId, name: s.owner, selected: true }]
            : []),
        ],
      }));
  }

  @action
  async setOwner(tab, event) {
    const memberId = event.target.value;
    this.busy = `shelf:${tab}`;
    this.notice = null;
    try {
      const r = await auth.call("setShelfOwner", { tab, memberId });
      if (!r.ok) {
        this.notice = { kind: "error", text: r.error || "That didn't save." };
        this.args.onInfo?.(null);
        return;
      }
      this.args.onInfo?.(r);
      this.notice = { kind: "ok", text: memberId ? `“${tab}” is now linked to that librarian.` : `“${tab}” is no longer linked to anyone.` };
    } catch (err) {
      this.handleError(err);
    } finally {
      this.busy = null;
    }
  }

  <template>
    <div class="el-manage">
      <div class="el-view-toggle el-manage__sections" role="group" aria-label="Manage">
        <button type="button" class="el-btn {{if (isEq this.section 'books') 'is-active'}}"
          aria-pressed={{if (isEq this.section "books") "true" "false"}}
          {{on "click" (fn this.setSection "books")}}>Books</button>
        <button type="button" class="el-btn {{if (isEq this.section 'shelves') 'is-active'}}"
          aria-pressed={{if (isEq this.section "shelves") "true" "false"}}
          {{on "click" (fn this.setSection "shelves")}}>Shelves</button>
      </div>

      {{#if this.notice}}
        <div class="el-notice is-{{this.notice.kind}}" role="status">
          <span>{{this.notice.text}}</span>
          <button type="button" class="el-notice__close" aria-label="Dismiss" {{on "click" this.dismissNotice}}>✕</button>
        </div>
      {{/if}}

      {{#if (isEq this.section "books")}}
        <div class="el-toolbar">
          <div class="el-search__bar">
            <input type="search" class="el-search__input" placeholder="Title, author, ISBN or collection…"
              aria-label="Find a book to edit" autocomplete="off" value={{this.query}}
              {{on "input" (fn this.setText "query")}} />
          </div>
          <label class="el-adv__field el-manage__shelf">
            <span class="el-visually-hidden">Shelf</span>
            <select aria-label="Shelf" {{on "change" (fn this.setText "shelfFilter")}}>
              <option value="">All shelves</option>
              {{#each this.shelfNames as |n|}}
                <option value={{n}} selected={{isEq n this.shelfFilter}}>{{n}}</option>
              {{/each}}
            </select>
          </label>
        </div>

        {{#if this.hasQuery}}
          {{#if this.listMeta}}<p class="el-hint">{{this.listMeta}}</p>{{/if}}
          <ul class="el-booklist">
            {{#each this.viewBooks as |b|}}
              <li class="el-bookrow el-addrow">
                <span class="el-thumb">{{#if b.cover}}<img src={{b.cover}} alt="" loading="lazy" />{{/if}}</span>
                <span class="el-bookrow__main">
                  <span class="el-bookrow__title">{{b.title}}</span>
                  <span class="el-bookrow__meta">{{b.meta}}</span>
                  {{#if b.refOnly}}<span class="el-bookrow__status">Reference only</span>{{/if}}
                  {{#if b.loanText}}<span class="el-bookrow__status">{{b.loanText}}</span>{{/if}}
                </span>
                <span class="el-loan__actions">
                  <button type="button" class="el-btn {{if b.editing 'is-active'}}" disabled={{this.busy}}
                    aria-expanded={{if b.editing "true" "false"}} {{on "click" (fn this.startEdit b)}}>{{if b.editing "Close" "Edit"}}</button>
                  <button type="button" class="el-btn" disabled={{this.busy}} {{on "click" (fn this.removeBook b)}}>
                    {{if (this.isBusy (concatRemove b.ref)) "Removing…" "Remove"}}
                  </button>
                </span>
                {{#if b.editing}}
                  <div class="el-addrow__edit">
                    {{#if this.edit.loading}}
                      <ElReadingBook @inline={{true}} @label="Opening the sheet row…" />
                    {{else}}
                      <form class="el-form el-form--inline" {{on "submit" this.saveEdit}}>
                        <p class="el-hint">In the “{{this.edit.tab}}” tab. Only what you change is written back.</p>
                        <ElBookFields @values={{this.edit.values}} @onChange={{this.setEditField}}
                          @only={{this.edit.headers}} @idPrefix="edit" />
                        <div class="el-form__actions">
                          <button type="button" class="el-btn" {{on "click" this.cancelEdit}}>Cancel</button>
                          <button type="submit" class="el-btn el-btn--primary" disabled={{if this.canSave false true}}>
                            {{if (this.isBusy "save") "Saving…" "Save changes"}}
                          </button>
                        </div>
                      </form>
                    {{/if}}
                  </div>
                {{/if}}
              </li>
            {{/each}}
          </ul>
        {{else}}
          <p class="el-hint">{{this.catalogueCount}} books in the catalogue. Search for one to edit or remove it, or pick a shelf to browse it.</p>
        {{/if}}
      {{else}}
        <p class="el-hint">Each tab of the library sheet is one librarian's shelf. Linking a tab to a forum account makes it the default on that librarian's Add books page. It's kept in the “Shelf Owners” sheet, where it can also be edited by hand.</p>
        <ul class="el-booklist">
          {{#each this.shelves as |s|}}
            <li class="el-bookrow el-shelfrow">
              <span class="el-bookrow__main">
                <span class="el-bookrow__title">{{s.tab}}{{#if s.mine}} <span class="el-badge is-librarian">yours</span>{{/if}}</span>
                <span class="el-bookrow__meta">{{s.count}}</span>
              </span>
              <label class="el-adv__field el-shelfrow__owner">
                <span class="el-visually-hidden">Owner of {{s.tab}}</span>
                <select aria-label="Owner of {{s.tab}}" disabled={{this.busy}} {{on "change" (fn this.setOwner s.tab)}}>
                  {{#each s.options as |o|}}
                    <option value={{o.id}} selected={{o.selected}}>{{o.name}}</option>
                  {{/each}}
                </select>
              </label>
            </li>
          {{/each}}
        </ul>
      {{/if}}
    </div>
  </template>
}
