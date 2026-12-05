// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

// The platform-neutral document behind Word export: a walk over the rendered `richText` body
// (render.ts) in the export page. The Swift mirror is
// `Packages/TheoNotesCore/Sources/TheoNotesCore/Export/DocModel.swift`; both are checked against
// `Fixtures/export/doc-model.json`. Only elements the renderer emits are known here; anything
// else keeps its text.

export type DocRun = {
  text?: string;
  /** A line break; no other field. */
  br?: true;
  /** An image's `src` as the page has it; the host reads the bytes. */
  image?: string;
  alt?: string;
  width?: number;
  bold?: true;
  italic?: true;
  underline?: true;
  strike?: true;
  code?: true;
  superscript?: true;
  /** Background `#rrggbb`. */
  highlight?: string;
  href?: string;
};

export type DocList = { id: number; level: number; kind: "bullet" | "ordered" | "task"; start?: number; continued?: true };
export type DocCell = { runs: DocRun[]; header?: true; align?: "left" | "center" | "right"; colSpan?: number; rowSpan?: number };
export type DocBlock = {
  kind: "paragraph" | "code" | "table" | "rule";
  heading?: number;
  /** Block quote depth. */
  quote?: number;
  list?: DocList;
  runs?: DocRun[];
  text?: string;
  rows?: DocCell[][];
};
export type DocModel = { blocks: DocBlock[] };

type Style = Omit<DocRun, "text" | "br" | "image" | "alt" | "width">;
type Context = { quote: number; list?: DocList };

const INLINE_STYLES: Record<string, Style> = {
  STRONG: { bold: true },
  B: { bold: true },
  EM: { italic: true },
  I: { italic: true },
  U: { underline: true },
  S: { strike: true },
  CODE: { code: true },
  SUP: { superscript: true },
};
const BLOCKS = new Set(["P", "H1", "H2", "H3", "H4", "H5", "H6", "UL", "OL", "BLOCKQUOTE", "TABLE", "PRE", "HR"]);

function hex(color: string): string | undefined {
  if (/^#[0-9a-f]{6}/i.test(color)) return color.slice(0, 7).toLowerCase();
  const parts = /^rgba?\((\d+),\s*(\d+),\s*(\d+)/.exec(color);
  return parts ? `#${parts.slice(1, 4).map((n) => Number(n).toString(16).padStart(2, "0")).join("")}` : undefined;
}

function styleOf(element: HTMLElement, inherited: Style): Style {
  const style: Style = { ...inherited, ...INLINE_STYLES[element.tagName] };
  const background = element.tagName === "SPAN" ? hex(element.style.backgroundColor) : undefined;
  if (background) style.highlight = background;
  const href = element.tagName === "A" ? element.getAttribute("href") : null;
  // Only an absolute address means something outside the page.
  if (href && /^[a-z][a-z0-9+.-]*:/i.test(href) && !href.startsWith("baerchen-asset:")) style.href = href;
  return style;
}

function inline(node: Node, style: Style, out: DocRun[]): void {
  if (node.nodeType === Node.TEXT_NODE) {
    const text = (node.textContent ?? "").replace(/[ \t\r\n]+/g, " ");
    if (text) out.push({ ...style, text });
    return;
  }
  if (!(node instanceof HTMLElement)) return;
  if (node.tagName === "BR") return void out.push({ br: true });
  if (node.tagName === "IMG") {
    const width = Number(node.getAttribute("width"));
    out.push({
      image: node.getAttribute("src") ?? "",
      alt: node.getAttribute("alt") ?? "",
      ...(width > 0 && { width }),
      ...(style.href && { href: style.href }),
    });
    return;
  }
  const next = styleOf(node, style);
  for (const child of node.childNodes) inline(child, next, out);
}

/** Collapsed as HTML would show it: no space at the start, the end or around a line break. */
function tidy(runs: DocRun[]): DocRun[] {
  const out: DocRun[] = [];
  let atStart = true;
  const trimEnd = () => {
    for (let last = out.at(-1); last?.text !== undefined; last = out.at(-1)) {
      last.text = last.text.replace(/ +$/, "");
      if (last.text) return;
      out.pop();
    }
  };
  for (const run of runs) {
    if (run.br) {
      trimEnd();
      out.push(run);
      atStart = true;
      continue;
    }
    if (run.text !== undefined) {
      const text = atStart || out.at(-1)?.text?.endsWith(" ") ? run.text.replace(/^ +/, "") : run.text;
      if (!text) continue;
      out.push({ ...run, text });
    } else out.push(run);
    atStart = false;
  }
  trimEnd();
  return out;
}

export function docModel(root: Element): DocModel {
  const blocks: DocBlock[] = [];
  let lists = 0;

  const context = (c: Context) => ({ ...(c.quote > 0 && { quote: c.quote }), ...(c.list && { list: c.list }) });

  function paragraph(nodes: Iterable<Node>, c: Context, heading?: number): boolean {
    const runs: DocRun[] = [];
    for (const node of nodes) inline(node, {}, runs);
    const tidied = tidy(runs);
    if (tidied.length === 0) return false;
    blocks.push({ kind: "paragraph", ...(heading && { heading }), ...context(c), runs: tidied });
    return true;
  }

  /** The block children of `parent`; loose inline nodes between them form their own paragraphs. */
  function children(parent: Node, c: Context): void {
    let loose: Node[] = [];
    // A list item's marker belongs to its first block only.
    let current = c;
    const done = () => {
      if (c.list) current = { ...c, list: { ...c.list, continued: true } };
    };
    const flush = () => {
      if (loose.length > 0 && paragraph(loose, current)) done();
      loose = [];
    };
    for (const node of parent.childNodes) {
      if (node instanceof HTMLElement && BLOCKS.has(node.tagName)) {
        flush();
        block(node, current);
        if (node.tagName !== "UL" && node.tagName !== "OL") done();
      } else loose.push(node);
    }
    flush();
  }

  function list(element: HTMLElement, c: Context): void {
    const ordered = element.tagName === "OL";
    const id = ++lists;
    const level = c.list ? c.list.level + 1 : 0;
    const start = Number(element.getAttribute("start") ?? "1");
    for (const item of element.children) {
      const task = /^\s*[☐☑]/.test(item.textContent ?? "");
      const kind = task ? "task" : ordered ? "ordered" : "bullet";
      const entry: DocList = { id, level, kind, ...(ordered && start !== 1 && { start }) };
      children(item, { quote: c.quote, list: entry });
    }
  }

  function table(element: HTMLTableElement, c: Context): void {
    const rows = [...element.rows].map((row) =>
      [...row.cells].map((cell): DocCell => {
        const runs: DocRun[] = [];
        for (const node of cell.childNodes) inline(node, {}, runs);
        const align = cell.style.textAlign;
        return {
          runs: tidy(runs),
          ...(cell.tagName === "TH" && { header: true as const }),
          ...((align === "left" || align === "center" || align === "right") && { align }),
          ...(cell.colSpan > 1 && { colSpan: cell.colSpan }),
          ...(cell.rowSpan > 1 && { rowSpan: cell.rowSpan }),
        };
      }),
    );
    if (rows.length > 0) blocks.push({ kind: "table", ...context(c), rows });
  }

  function block(element: HTMLElement, c: Context): void {
    switch (element.tagName) {
      case "P":
        return void paragraph(element.childNodes, c);
      case "UL":
      case "OL":
        return list(element, c);
      case "BLOCKQUOTE":
        return children(element, { ...c, quote: c.quote + 1 });
      case "TABLE":
        return table(element as HTMLTableElement, c);
      case "PRE":
        return void blocks.push({ kind: "code", ...context(c), text: (element.textContent ?? "").replace(/\n$/, "") });
      case "HR":
        return void blocks.push({ kind: "rule", ...context(c) });
      default:
        return void paragraph(element.childNodes, c, Number(element.tagName.slice(1)));
    }
  }

  children(root, { quote: 0 });
  return { blocks };
}
