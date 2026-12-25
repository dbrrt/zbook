// Does a story's steps in its preview: for the panel, and for `zbook test`.
{
  const steps = JSON.parse(document.currentScript.dataset.steps);
  const patience_ms = 2000;
  const { role, name, all, describe, tidy } = window.zbookRoles;

  const text = (element) => tidy(element.innerText ?? element.textContent);
  const isField = (element) => element.matches("input:not([type=hidden]), select, textarea, [contenteditable]") || /^(textbox|searchbox|combobox|listbox|checkbox|radio|switch|slider|spinbutton)$/.test(role(element));
  const matching = (target) => {
    const [[kind, wanted]] = Object.entries(target);
    const shown = all().filter((element) => element.checkVisibility({ visibilityProperty: true }) && element.getClientRects().length);
    if (kind === "css") return shown.filter((element) => element.matches(wanted));
    if (kind === "label") return shown.filter((element) => isField(element) && name(element) === wanted);
    if (kind === "role") return shown.filter((element) => role(element) === wanted.type && (wanted.name == null || name(element) === wanted.name));
    // The innermost elements with the text, not everything around them.
    const having = shown.filter((element) => text(element) === tidy(wanted));
    return having.filter((element) => !having.some((other) => other !== element && element.contains(other)));
  };
  const the = (target) => {
    const found = matching(target);
    if (found.length === 1) return found[0];
    if (found.length) throw new Error(`${found.length} elements match: ${found.slice(0, 5).map(describe).join(", ")}`);
    const [[kind, wanted]] = Object.entries(target);
    const others = kind === "role" && wanted.name != null ? matching({ role: { type: wanted.type } }) : kind === "label" ? all().filter(isField) : [];
    throw new Error("no visible element matches" + (others.length ? `. There is: ${others.slice(0, 5).map(describe).join(", ")}` : ""));
  };
  const usable = (target) => {
    const element = the(target);
    if (element.matches(":disabled") || element.ariaDisabled === "true") throw new Error(`${describe(element)} is disabled`);
    return element;
  };

  const states = {
    visible: () => true,
    focused: (element) => element.getRootNode().activeElement === element || "it does not have the focus",
    disabled: (element) => element.matches(":disabled") || element.ariaDisabled === "true" || "it is enabled",
    enabled: (element) => !(element.matches(":disabled") || element.ariaDisabled === "true") || "it is disabled",
    checked: (element) => (element.checked ?? element.ariaChecked === "true") || "it is not checked",
    unchecked: (element) => !(element.checked ?? element.ariaChecked === "true") || "it is checked",
    text: (element, wanted) => text(element) === tidy(wanted) || `its text is ${JSON.stringify(text(element))}`,
    contains: (element, wanted) => text(element).includes(tidy(wanted)) || `its text is ${JSON.stringify(text(element))}`,
    value: (element, wanted) => element.value === wanted || `its value is ${JSON.stringify(element.type === "password" ? "(hidden)" : element.value ?? null)}`,
    attribute: (element, wanted) => element.getAttribute(wanted.name) === (wanted.value ?? null) || `it has ${JSON.stringify(element.getAttribute(wanted.name))}`,
  };

  const actions = {
    click(target) {
      const element = usable(target);
      element.scrollIntoView({ block: "nearest", inline: "nearest" });
      const box = element.getBoundingClientRect();
      const [x, y] = [box.x + box.width / 2, box.y + box.height / 2];
      const top = element.getRootNode().elementFromPoint(x, y);
      if (top && !element.contains(top) && !top.contains(element) && ![...(element.labels ?? [])].some((label) => label.contains(top))) throw new Error(`${describe(element)} is covered by ${describe(top)}`);
      const how = { bubbles: true, cancelable: true, composed: true, clientX: x, clientY: y, view: window };
      element.dispatchEvent(new PointerEvent("pointerdown", { ...how, isPrimary: true }));
      if (element.dispatchEvent(new MouseEvent("mousedown", how))) {
        const focusable = element.closest("a[href], button, input, select, textarea, summary, [tabindex], [contenteditable]");
        if (focusable) focusable.focus();
        else document.activeElement?.blur();
      }
      element.dispatchEvent(new PointerEvent("pointerup", { ...how, isPrimary: true }));
      element.dispatchEvent(new MouseEvent("mouseup", how));
      if (element.click) element.click();
      else element.dispatchEvent(new MouseEvent("click", how));
    },
    fill({ in: target, text: value }) {
      const element = usable(target);
      if (element.readOnly) throw new Error(`${describe(element)} cannot be edited`);
      element.focus();
      if (element.isContentEditable) element.textContent = value;
      else if (element instanceof HTMLSelectElement) {
        const option = [...element.options].find((o) => o.label === value || o.value === value);
        if (!option) throw new Error(`${describe(element)} has no option "${value}"`);
        element.value = option.value;
      } else {
        if (!/^(input|textarea)$/.test(element.localName) || /^(checkbox|radio|file|button|submit)$/.test(element.type)) throw new Error(`${describe(element)} does not take text`);
        // Frameworks replace the property on the element itself, and would not notice the change.
        Object.getOwnPropertyDescriptor(Object.getPrototypeOf(element), "value").set.call(element, value);
        if (element.value !== value) throw new Error(`${describe(element)} does not accept "${value}"`);
      }
      element.dispatchEvent(new InputEvent("input", { bubbles: true, composed: true, data: value }));
      element.dispatchEvent(new Event("change", { bubbles: true }));
    },
    press(key) {
      let element = document.activeElement ?? document.body;
      while (element.shadowRoot?.activeElement) element = element.shadowRoot.activeElement;
      for (const type of ["keydown", "keyup"]) element.dispatchEvent(new KeyboardEvent(type, { key, bubbles: true, cancelable: true, composed: true }));
    },
    expect({ element: target, is }) {
      const [[state, wanted]] = Object.entries(is);
      if (state === "hidden") {
        const found = matching(target);
        if (found.length) throw new Error(`${describe(found[0])} is visible`);
        return;
      }
      const element = the(target);
      const answer = states[state](element, wanted);
      if (answer !== true) throw new Error(`${describe(element)}: ${answer}`);
    },
  };

  // Components may need a moment, so a step is tried until it works.
  const attempt = async (step) => {
    const [[kind, what]] = Object.entries(step);
    const end = performance.now() + patience_ms;
    for (;;) {
      try {
        return actions[kind](what);
      } catch (error) {
        if (performance.now() > end) throw error;
      }
      await new Promise((next) => setTimeout(next, 20));
    }
  };

  // Answers null, or the number of the step that failed and why.
  window.zbookSteps = async (tell) => {
    for (const [i, step] of steps.entries()) {
      tell?.(i, "running");
      try {
        await attempt(step);
      } catch (error) {
        tell?.(i, "failed");
        return { step: i, reason: error.message };
      }
      tell?.(i, "passed");
    }
    return null;
  };
}
