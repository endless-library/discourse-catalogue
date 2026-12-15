import Component from "@glimmer/component";
import { service } from "@ember/service";
import icon from "discourse/helpers/d-icon";
import { catalogueUrl } from "../lib/catalogue-store";
import { membershipLink } from "../lib/membership";

// App-style shortcuts for the Right Sidebar Blocks component. Add it there as
// a block named el-librarian-apps. It shows one of two sets:
//
//   librarians      "Librarian apps": Manager · Catalogue · Media ·
//                   Memberships · Roster · Wiki
//   everyone else   Catalogue · Memberships · Media, with no heading
//
// A librarian is someone who can see the Library Manager category, the same
// test the "Library Manager" menu link uses. On phones the sidebar blocks are
// shown above the topic list; the public set is hidden there (discourse-css),
// since phones have these links in the header.
//
// Optional block params:
//   title            librarians' heading (default "Librarian apps")
//   public_title     a heading for everyone else (default: none)
//   wiki_url         where "Wiki" goes (default: the Library Docs wiki;
//                    docs_url still works as the old name)
//   memberships_url  where "Memberships" goes (default: the membership link)
export default class ElLibrarianApps extends Component {
  @service site;
  @service currentUser;

  get isLibrarian() {
    const slug = settings.librarian_category_slug;
    return !!slug && (this.site.categories || []).some((c) => c.slug === slug);
  }

  get title() {
    return this.isLibrarian ? this.args.title || "Librarian apps" : this.args.public_title || "";
  }

  get apps() {
    const slugApp = (label, iconName, slug) =>
      slug ? { label, icon: iconName, href: catalogueUrl(slug) } : null;
    const memberships = {
      label: "Memberships",
      icon: "id-card",
      href: this.args.memberships_url || membershipLink(this.currentUser).href,
    };

    if (!this.isLibrarian) {
      return [
        slugApp("Catalogue", "book", settings.category_slug),
        memberships,
        slugApp(settings.media_label || "Media", "photo-film", settings.media_category_slug),
      ].filter(Boolean);
    }

    return [
      slugApp("Manager", "screwdriver-wrench", settings.librarian_category_slug),
      slugApp("Catalogue", "book", settings.category_slug),
      slugApp(settings.media_label || "Media", "photo-film", settings.media_category_slug),
      memberships,
      { label: "Roster", icon: "far-face-smile", href: "/library-roster" },
      {
        label: "Wiki",
        icon: "file-lines",
        href: this.args.wiki_url || this.args.docs_url || "/t/library-docs/16",
      },
    ].filter(Boolean);
  }

  <template>
    {{#if this.title}}<h3 class="el-apps__title">{{this.title}}</h3>{{/if}}
    <nav class="el-apps {{unless this.isLibrarian 'el-apps--public'}}" aria-label={{if this.title this.title "Library"}}>
      {{#each this.apps as |app|}}
        <a class="el-app" href={{app.href}}>
          <span class="el-app__icon">{{icon app.icon}}</span>
          <span class="el-app__label">{{app.label}}</span>
        </a>
      {{/each}}
    </nav>
  </template>
}
