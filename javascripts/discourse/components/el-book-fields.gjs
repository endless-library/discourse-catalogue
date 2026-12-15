import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { fn } from "@ember/helper";
import { on } from "@ember/modifier";
import { action } from "@ember/object";
import store from "../lib/catalogue-store";
import { MAIN_FIELDS, MORE_FIELDS } from "../lib/book-tools";

// The form for one book's details, used by Add books (typing a book in, or
// fixing one from the list) and Manage catalogue (editing).
//
//   @values     { "Title": "…", … } the current values, keyed by column header
//   @onChange   called with (key, value) on every edit
//   @only       optional list of column headers the tab really has; fields the
//               tab has no column for are left out
//
// Everything except the essentials sits under "More details".
const isSelected = (a, b) => (a || "") === b;

export default class ElBookFields extends Component {
  @tracked more = false;

  get main() {
    return this.decorate(MAIN_FIELDS);
  }

  get rest() {
    return this.decorate(MORE_FIELDS);
  }

  decorate(list) {
    const only = this.args.only ? new Set(this.args.only) : null;
    const values = this.args.values || {};
    return list
      .filter((f) => !only || only.has(f.key))
      .map((f) => ({
        ...f,
        value: values[f.key] ?? "",
        id: `el-f-${this.args.idPrefix || "x"}-${f.key.replace(/[^a-z0-9]/gi, "")}`,
      }));
  }

  // Existing collection names that match what's being typed after the last comma.
  get tagSuggestions() {
    const typed = String((this.args.values || {}).Collections || "");
    const parts = typed.split(",");
    const last = parts[parts.length - 1].trim().toLowerCase();
    const have = new Set(parts.slice(0, -1).map((p) => p.trim().toLowerCase()));
    const options = store.tagOptions || [];
    if (!options.length) {
      return [];
    }
    return options
      .filter((t) => !have.has(t.key) && (!last || (t.key.includes(last) && t.key !== last)))
      .slice(0, last ? 8 : 0)
      .map((t) => t.name);
  }

  @action
  edit(key, event) {
    this.args.onChange(key, event.target.value);
  }

  @action
  pickTag(name) {
    const typed = String((this.args.values || {}).Collections || "");
    const parts = typed.split(",").map((p) => p.trim());
    parts[parts.length - 1] = name;
    this.args.onChange("Collections", parts.filter(Boolean).join(", "));
  }

  @action
  toggleMore() {
    this.more = !this.more;
  }

  <template>
    <div class="el-fields">
      {{#each this.main as |f|}}
        <label class="el-adv__field {{if f.wide 'is-wide'}}" for={{f.id}}>
          <span>{{f.label}}{{#if f.required}} *{{/if}}</span>
          {{#if f.options}}
            <select id={{f.id}} {{on "change" (fn this.edit f.key)}}>
              {{#each f.options as |o|}}
                <option value={{o.value}} selected={{isSelected f.value o.value}}>{{o.label}}</option>
              {{/each}}
            </select>
          {{else}}
            <input id={{f.id}} type="text" value={{f.value}} inputmode={{f.inputmode}} autocomplete="off"
              {{on "input" (fn this.edit f.key)}} />
          {{/if}}
          {{#if f.tags}}
            {{#if this.tagSuggestions.length}}
              <span class="el-fields__tags">
                {{#each this.tagSuggestions as |t|}}
                  <button type="button" class="el-pill" {{on "click" (fn this.pickTag t)}}>{{t}}</button>
                {{/each}}
              </span>
            {{/if}}
            <small class="el-fields__hint">Separate with commas. The last one is where it's filed now; earlier ones are past collections.</small>
          {{/if}}
        </label>
      {{/each}}

      {{#if this.rest.length}}
        <div class="el-fields__more is-wide">
          <button type="button" class="el-linkbtn" aria-expanded={{if this.more "true" "false"}}
            {{on "click" this.toggleMore}}>{{if this.more "Hide details" "More details"}}</button>
        </div>
        {{#if this.more}}
          {{#each this.rest as |f|}}
            <label class="el-adv__field {{if f.wide 'is-wide'}}" for={{f.id}}>
              <span>{{f.label}}{{#if f.hint}} <em>({{f.hint}})</em>{{/if}}</span>
              {{#if f.options}}
                <select id={{f.id}} {{on "change" (fn this.edit f.key)}}>
                  {{#each f.options as |o|}}
                    <option value={{o.value}} selected={{isSelected f.value o.value}}>{{o.label}}</option>
                  {{/each}}
                </select>
              {{else if f.area}}
                <textarea id={{f.id}} rows="3" value={{f.value}} {{on "input" (fn this.edit f.key)}}></textarea>
              {{else}}
                <input id={{f.id}} type="text" value={{f.value}} autocomplete="off"
                  {{on "input" (fn this.edit f.key)}} />
              {{/if}}
            </label>
          {{/each}}
        {{/if}}
      {{/if}}
    </div>
  </template>
}
