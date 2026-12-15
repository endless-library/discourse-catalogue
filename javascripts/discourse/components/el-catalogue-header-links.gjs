import Component from "@glimmer/component";
import { on } from "@ember/modifier";
import { action } from "@ember/object";
import { service } from "@ember/service";
import DiscourseURL from "discourse/lib/url";
import { catalogueUrl } from "../lib/catalogue-store";
import { membershipLink, onMembershipPage } from "../lib/membership";

// The library's links in the site header, as one group.
//
//   @row = false  →  in the header's button group, before Sign up / Log in
//                    (computers and tablets): Membership only. Catalogue
//                    and Media are items in the navigation row below.
//   @row = true   →  a second header row on phones:
//                    Catalogue · Media · Membership
//
// The one Catalogue link opens the catalogue page, which has its own Books /
// Collections tabs.
export default class ElCatalogueHeaderLinks extends Component {
  @service router;
  @service currentUser;

  get path() {
    return (this.router.currentURL || "").split(/[?#]/)[0];
  }

  under(url) {
    return this.path === url || this.path.startsWith(`${url}/`);
  }

  get url() {
    return catalogueUrl(settings.category_slug);
  }

  get onCatalogue() {
    return this.under(this.url);
  }

  get showCatalogue() {
    return settings.show_header_links;
  }

  // Catalogue and Media sit in the navigation row under the header on
  // computers and tablets (see the initializer), so this group only repeats
  // them on phones.
  get showRowCatalogue() {
    return this.args.row && this.showCatalogue;
  }

  get catalogueLabel() {
    return settings.mobile_label;
  }

  get membership() {
    return settings.show_membership_link ? membershipLink(this.currentUser) : null;
  }

  get membershipActive() {
    return onMembershipPage(this.path);
  }

  get media() {
    if (!settings.show_media_link || !settings.media_category_slug) {
      return null;
    }
    const url = catalogueUrl(settings.media_category_slug);
    return { url, label: settings.media_label, active: this.under(url) };
  }

  @action
  go(event) {
    // Let ctrl/cmd/shift/middle clicks open a new tab as normal.
    if (event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) {
      return;
    }
    event.preventDefault();
    event.stopPropagation();
    if (!this.onCatalogue) {
      DiscourseURL.routeTo(this.url);
    }
  }

  <template>
    <nav
      class="el-header-links {{if @row 'el-header-links--row' 'el-header-links--inline'}}"
      aria-label="Library"
    >
      {{#if this.showRowCatalogue}}
        <a
          href={{this.url}}
          class="el-header-link {{if this.onCatalogue 'is-active'}}"
          aria-current={{if this.onCatalogue "page"}}
          {{on "click" this.go}}
        >{{this.catalogueLabel}}</a>
      {{/if}}
      {{#if @row}}
        {{#if this.media}}
          <a
            href={{this.media.url}}
            class="el-header-link {{if this.media.active 'is-active'}}"
            aria-current={{if this.media.active "page"}}
          >{{this.media.label}}</a>
        {{/if}}
      {{/if}}
      {{#if this.membership}}
        <a
          href={{this.membership.href}}
          class="el-header-link el-header-link--membership {{if this.membershipActive 'is-active'}}"
          aria-current={{if this.membershipActive "page"}}
        >{{this.membership.label}}</a>
      {{/if}}
    </nav>
  </template>
}
