// Shared helpers for the Library Manager's "Add books" and "Manage catalogue"
// tabs: the columns a book can have, ISBN checks and CSV reading.
// Pure functions (no Ember imports) so they're easy to test.

export const LOAN_RULES = [
  { value: "", label: "Default" },
  { value: "NO LOANS - Read only!", label: "No loans: read only" },
  { value: "Only one renewal", label: "Only one renewal" },
  { value: "No renewals", label: "No renewals" },
  { value: "1 month only", label: "1 month only" },
  { value: "2 weeks only", label: "2 weeks only" },
];

const opts = (list) => ["", ...list].map((v) => ({ value: v, label: v || "—" }));

// `key` is the column header in the collection tabs. Fields in `main` show
// first; the rest sit under "More details".
export const MAIN_FIELDS = [
  { key: "Title", label: "Title", required: true, wide: true },
  { key: "Author", label: "Author/s" },
  { key: "Year", label: "Year", numeric: true },
  { key: "ISBN-13", label: "ISBN-13", numeric: true, inputmode: "numeric" },
  { key: "Collections", label: "Collections", tags: true, wide: true },
  { key: "Loan Variables", label: "Loan rule", options: LOAN_RULES },
];

export const MORE_FIELDS = [
  { key: "Year first published", label: "Year first published", numeric: true },
  { key: "Additional Authors", label: "Additional authors" },
  { key: "Editor/s", label: "Editor/s" },
  { key: "Genre/Subjects", label: "Genre / subjects" },
  { key: "Publisher", label: "Publisher" },
  { key: "Series", label: "Series" },
  { key: "Edition", label: "Edition" },
  { key: "Format (Paperback / Hardcover)", label: "Format", options: opts(["Paperback", "Hardcover", "eBook", "Other"]) },
  { key: "Page count", label: "Page count", numeric: true },
  { key: "Language", label: "Language", options: opts(["English", "French", "Spanish", "German", "Italian", "Portuguese", "Other"]) },
  { key: "Condition", label: "Condition", options: opts(["New", "Good", "Fair", "Poor"]) },
  { key: "Origin (estate, auction house etc)", label: "Origin", hint: "estate, auction house etc" },
  { key: "Item ID", label: "Item ID" },
  { key: "Call Number", label: "Call number" },
  { key: "Price", label: "Price" },
  { key: "Library differences (fixed spine, new dust jacket, missing page etc)", label: "Library differences", hint: "fixed spine, new dust jacket, missing page etc", wide: true },
  { key: "Comment", label: "Comment", area: true, wide: true },
];

export const ALL_FIELDS = [...MAIN_FIELDS, ...MORE_FIELDS];
const FIELD_KEYS = new Set(ALL_FIELDS.map((f) => f.key));

export function isFieldKey(key) {
  return FIELD_KEYS.has(key);
}

// ── ISBNs ───────────────────────────────────────────────────────────────────

function isbn13ok(s) {
  if (!/^97[89]\d{10}$/.test(s)) {
    return false;
  }
  let t = 0;
  for (let i = 0; i < 12; i++) {
    t += +s[i] * (i % 2 ? 3 : 1);
  }
  return (10 - (t % 10)) % 10 === +s[12];
}

function isbn10ok(s) {
  if (!/^\d{9}[\dX]$/.test(s)) {
    return false;
  }
  let t = 0;
  for (let i = 0; i < 10; i++) {
    t += (s[i] === "X" ? 10 : +s[i]) * (10 - i);
  }
  return t % 11 === 0;
}

function to13(s10) {
  const b = "978" + s10.slice(0, 9);
  let t = 0;
  for (let i = 0; i < 12; i++) {
    t += +b[i] * (i % 2 ? 3 : 1);
  }
  return b + ((10 - (t % 10)) % 10);
}

// Any ISBN-10 or -13, with or without dashes → { isbn: "978…", ok: checksumOk },
// or null if it isn't shaped like an ISBN at all.
export function cleanIsbn(raw) {
  const s = String(raw || "")
    .toUpperCase()
    .replace(/[^0-9X]/g, "");
  if (s.length === 10 && isbn10ok(s)) {
    return { isbn: to13(s), ok: true };
  }
  if (s.length === 13 && /^97[89]/.test(s)) {
    return { isbn: s, ok: isbn13ok(s) };
  }
  return null;
}

// Every ISBN found in a block of text (one per line, or comma / space
// separated, or mixed in with other columns), without repeats.
export function extractIsbns(text) {
  const found = [];
  const seen = new Set();
  (String(text || "").match(/[0-9][0-9-]{8,16}[0-9Xx]/g) || []).forEach((tok) => {
    const c = cleanIsbn(tok);
    if (c && !seen.has(c.isbn)) {
      seen.add(c.isbn);
      found.push(c);
    }
  });
  return found;
}

// ── CSV ─────────────────────────────────────────────────────────────────────

// Reads CSV (or semicolon / tab separated) text into rows of cells. Handles
// quoted cells with commas, doubled quotes and line breaks inside quotes.
export function parseCsv(text) {
  text = String(text || "").replace(/^﻿/, "");
  const firstLine = text.split(/\r?\n/, 1)[0] || "";
  const count = (ch) => firstLine.split(ch).length - 1;
  const delim = count("\t") > count(",") && count("\t") >= count(";") ? "\t" : count(";") > count(",") ? ";" : ",";

  const rows = [];
  let row = [];
  let cell = "";
  let quoted = false;
  for (let i = 0; i < text.length; i++) {
    const ch = text[i];
    if (quoted) {
      if (ch === '"') {
        if (text[i + 1] === '"') {
          cell += '"';
          i++;
        } else {
          quoted = false;
        }
      } else {
        cell += ch;
      }
    } else if (ch === '"') {
      quoted = true;
    } else if (ch === delim) {
      row.push(cell);
      cell = "";
    } else if (ch === "\n" || ch === "\r") {
      if (ch === "\r" && text[i + 1] === "\n") {
        i++;
      }
      row.push(cell);
      cell = "";
      rows.push(row);
      row = [];
    } else {
      cell += ch;
    }
  }
  if (cell !== "" || row.length) {
    row.push(cell);
    rows.push(row);
  }
  return rows.filter((r) => r.some((c) => String(c).trim() !== ""));
}

const norm = (s) => String(s || "").toLowerCase().replace(/[^a-z0-9]/g, "");

// Other names people give these columns, as well as the sheet's own headers.
const ALIASES = {
  isbn: "ISBN-13",
  isbn13: "ISBN-13",
  isbn10: "ISBN-13",
  title: "Title",
  name: "Title",
  author: "Author",
  authors: "Author",
  authorname: "Author",
  year: "Year",
  yearpublished: "Year",
  publicationyear: "Year",
  published: "Year",
  collections: "Collections",
  collection: "Collections",
  tags: "Collections",
  loanvariables: "Loan Variables",
  loanrule: "Loan Variables",
  loan: "Loan Variables",
  genre: "Genre/Subjects",
  genres: "Genre/Subjects",
  subjects: "Genre/Subjects",
  publisher: "Publisher",
  editor: "Editor/s",
  editors: "Editor/s",
  format: "Format (Paperback / Hardcover)",
  pages: "Page count",
  pagecount: "Page count",
  numberofpages: "Page count",
  language: "Language",
  condition: "Condition",
  notes: "Comment",
  note: "Comment",
  comments: "Comment",
  callnumber: "Call Number",
  itemid: "Item ID",
  origin: "Origin (estate, auction house etc)",
  librarydifferences: "Library differences (fixed spine, new dust jacket, missing page etc)",
};

function columnFor(header) {
  const n = norm(header);
  if (!n) {
    return null;
  }
  const exact = ALL_FIELDS.find((f) => norm(f.key) === n || norm(f.label) === n);
  return exact ? exact.key : ALIASES[n] || null;
}

// Rows of cells (first row = headers) → { books: [{ field: value }], ignored: [headers we don't use] }.
// If there is no header row (just a column of ISBNs, say), every ISBN-looking
// cell becomes a book with only its ISBN set.
export function booksFromCsv(rows) {
  if (!rows.length) {
    return { books: [], ignored: [] };
  }
  const header = rows[0].map(columnFor);
  const known = header.filter(Boolean).length;
  if (!known) {
    const books = extractIsbns(rows.map((r) => r.join("\n")).join("\n")).map((c) => ({ "ISBN-13": c.isbn }));
    return { books, ignored: [], headerless: true };
  }
  const ignored = rows[0].filter((h, i) => !header[i] && String(h).trim());
  const books = [];
  rows.slice(1).forEach((r) => {
    const f = {};
    header.forEach((key, i) => {
      const v = String(r[i] ?? "").trim();
      if (key && v && !f[key]) {
        f[key] = v;
      }
    });
    if (f["ISBN-13"]) {
      const c = cleanIsbn(f["ISBN-13"]);
      if (c) {
        f["ISBN-13"] = c.isbn;
      }
    }
    if (Object.keys(f).length) {
      books.push(f);
    }
  });
  return { books, ignored };
}

// A starter file for people to fill in.
export function csvTemplate() {
  const cols = ["Title", "Author", "Year", "ISBN-13", "Collections", "Loan Variables", "Publisher", "Genre/Subjects", "Comment"];
  const example = ["The Dispossessed", "Ursula K. Le Guin", "1974", "9780060512750", "Sci-fi, Utopia/Dystopia", "", "Harper", "Science fiction", ""];
  const quote = (v) => (/[",\n]/.test(v) ? `"${v.replace(/"/g, '""')}"` : v);
  return [cols, example].map((r) => r.map(quote).join(",")).join("\r\n") + "\r\n";
}

export function downloadText(filename, text, type = "text/csv") {
  const blob = new Blob([text], { type: `${type};charset=utf-8` });
  const a = document.createElement("a");
  a.href = URL.createObjectURL(blob);
  a.download = filename;
  document.body.appendChild(a);
  a.click();
  setTimeout(() => {
    URL.revokeObjectURL(a.href);
    a.remove();
  }, 1000);
}

// ── Rows in the "to add" list ───────────────────────────────────────────────

let counter = 0;
export function newRowId() {
  counter += 1;
  return `r${Date.now().toString(36)}${counter}`;
}

export const WORDS = (q) =>
  String(q || "")
    .toLowerCase()
    .split(/\s+/)
    .filter(Boolean);
