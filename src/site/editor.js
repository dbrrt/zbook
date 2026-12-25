// Edits a value that is written as JSON, piece by piece. Without this script, the JSON itself can be edited.
customElements.define("zbook-json", class extends HTMLElement {
  connectedCallback() {
    this.field = this.querySelector("textarea");
    this.options = JSON.parse(this.dataset.options || "[]").map((text) => JSON.parse(text));
    this.draw();
    // Emptying or resetting the field changes it from outside.
    this.field.form?.addEventListener("change", ({ target }) => target.type === "checkbox" && target.name === "null." + this.field.name.slice(4) && this.draw());
  }

  draw() {
    this.editor?.remove();
    this.field.hidden = false;
    let value;
    try {
      value = JSON.parse(this.field.value.trim() || this.dataset.start || "");
    } catch {
      return; // The text is the only way to repair it.
    }
    this.field.hidden = true;
    this.editor = document.createElement("div");
    this.editor.className = "json";
    this.editor.append(this.options.length ? this.choice(value) : this.edit(value, (next) => this.keep(next), this.field.id));
    this.append(this.editor);
  }

  keep(value) {
    this.field.value = JSON.stringify(value);
    this.field.dispatchEvent(new Event("input", { bubbles: true }));
  }

  /** One of several kinds: {"kind":{...}}. */
  choice(value) {
    const nameOf = (one) => (typeof one === "string" ? one : Object.keys(one)[0]);
    const box = document.createElement("div");
    const select = document.createElement("select");
    select.ariaLabel = "Kind";
    for (const option of this.options) select.add(new Option(nameOf(option), nameOf(option), false, nameOf(option) === nameOf(value)));
    select.addEventListener("input", (event) => {
      event.stopPropagation();
      this.keep(this.options[select.selectedIndex]);
      this.draw();
      this.editor.querySelector("select").focus();
    });
    box.append(select);
    const inner = typeof value === "string" ? null : value[nameOf(value)];
    if (inner !== null && !(typeof inner === "object" && Object.keys(inner).length === 0)) box.append(this.edit(inner, (next) => this.keep({ [nameOf(value)]: next }), nameOf(value)));
    return box;
  }

  edit(value, tell, label) {
    if (Array.isArray(value)) return this.list(value, tell, label);
    if (value !== null && typeof value === "object") {
      const box = document.createElement("div");
      box.className = "fields";
      for (const [key, part] of Object.entries(value)) {
        const row = document.createElement("label");
        row.append(key, this.edit(part, (next) => tell({ ...Object.assign(value, { [key]: next }) }), key));
        box.append(row);
      }
      return box;
    }
    const field = document.createElement(typeof value === "string" ? "textarea" : "input");
    if (typeof value === "string") field.rows = 1;
    else if (typeof value === "boolean") field.type = "checkbox";
    else if (typeof value === "number") Object.assign(field, { type: "number", step: "any" });
    if (typeof value === "boolean") field.checked = value;
    else field.value = value === null ? "null" : value;
    field.ariaLabel = label;
    field.addEventListener("input", (event) => {
      event.stopPropagation();
      let next = field.value;
      if (typeof value === "boolean") next = field.checked;
      else if (typeof value === "number") next = field.value === "" ? 0 : Number(field.value);
      else if (value === null) {
        try {
          next = JSON.parse(field.value);
        } catch {
          return field.setCustomValidity("This is not JSON");
        }
        field.setCustomValidity("");
      }
      tell(next);
    });
    return field;
  }

  list(value, tell, label) {
    const items = [...value];
    const box = document.createElement("div");
    const list = document.createElement("ol");
    const change = (focus) => {
      tell([...items]);
      this.draw();
      this.editor.querySelector(focus)?.focus();
    };
    const button = (name, text, what, disabled = false) => {
      const one = Object.assign(document.createElement("button"), { type: "button", textContent: text, disabled, ariaLabel: name, title: name });
      one.dataset.at = `${label} ${name}`;
      one.addEventListener("click", what);
      return one;
    };
    const at = (name) => `[data-at=${CSS.escape(`${label} ${name}`)}]`;
    items.forEach((item, i) => {
      const row = document.createElement("li");
      const move = (to, way) => () => {
        items.splice(to, 0, ...items.splice(i, 1));
        // At an end, the button that moved it there can do no more.
        const more = way === "up" ? to > 0 : to < items.length - 1;
        change(at(`Move item ${to + 1} ${more ? way : way === "up" ? "down" : "up"}`));
      };
      row.append(
        this.edit(item, (next) => tell([...Object.assign(items, { [i]: next })]), `Item ${i + 1}`),
        button(`Move item ${i + 1} up`, "↑", move(i - 1, "up"), i === 0),
        button(`Move item ${i + 1} down`, "↓", move(i + 1, "down"), i === items.length - 1),
        button(`Remove item ${i + 1}`, "✕", () => {
          items.splice(i, 1);
          change(items.length ? at(`Remove item ${Math.min(i + 1, items.length)}`) : at("Add item"));
        }),
      );
      list.append(row);
    });
    const blank = (one) => (typeof one === "string" ? "" : typeof one === "number" ? 0 : typeof one === "boolean" ? false : Array.isArray(one) ? [] : one === null || one === undefined ? "" : Object.fromEntries(Object.entries(one).map(([key, part]) => [key, blank(part)])));
    box.append(list, button("Add item", "Add", () => {
      const outermost = this.editor.firstElementChild === box;
      items.push(outermost && this.dataset.item ? JSON.parse(this.dataset.item) : blank(items.at(-1)));
      change(at("Add item"));
    }));
    return box;
  }
});
