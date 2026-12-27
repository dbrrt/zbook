// Every page works without this script. It updates the parts around the preview in place, so that the
// preview, the scroll position, and open groups stay as they are.
{
  const load = async (url) => {
    const response = await fetch(url);
    const next = new DOMParser().parseFromString(await response.text(), "text/html");
    return { next, address: response.url };
  };

  const groups = (root) => {
    const found = new Map();
    for (const group of root.querySelectorAll("nav details")) {
      const names = [];
      for (let at = group; at; at = at.parentElement.closest("details")) names.unshift(at.firstElementChild.textContent);
      found.set(names.join("/"), group);
    }
    return found;
  };

  const swap = (next, selector) => {
    const old = document.querySelector(selector);
    const now = next.querySelector(selector);
    const focused = old?.contains(document.activeElement) && document.activeElement.id;
    if (old && now) old.replaceWith(now);
    else if (old) old.remove();
    else if (now) document.querySelector("main").append(now);
    if (focused) document.getElementById(focused)?.focus();
  };

  const list = (next) => {
    const nav = document.querySelector("nav");
    const top = nav.scrollTop;
    swap(next, "#stories");
    nav.scrollTop = top;
  };

  const box = document.querySelector("#search input");
  let search_turn = 0;
  const search = async () => {
    if (!box) return;
    const turn = ++search_turn;
    // The next page starts with the same search.
    sessionStorage.setItem("zbook:search", box.value);
    try {
      const { next } = await load(box.form.action + "?" + new URLSearchParams(new FormData(box.form)));
      if (turn === search_turn) list(next);
    } catch {}
  };
  if (box && !box.value && (box.value = sessionStorage.getItem("zbook:search") ?? "")) search();

  const show = (next) => {
    const before = groups(document);
    for (const [name, group] of groups(next)) if (before.has(name)) group.open = before.get(name).open;
    list(next);
    if (box?.value) search();
    swap(next, "main > header");
    document.title = next.title;
    const live = document.querySelector("script[data-revision]");
    if (live) live.dataset.revision = next.querySelector("script[data-revision]").dataset.revision;
  };

  document.addEventListener("zbook:changed", (event) => {
    if (!document.querySelector("#preview")) return; // Nothing to keep, so reload.
    event.preventDefault();
    load(location.href).then(({ next }) => {
      if (!next.querySelector("#preview")) return location.reload();
      // The preview reloads itself.
      show(next);
      swap(next, "#view");
      swap(next, "[data-panel=source]");
      swap(next, "[data-panel=steps]");
    }, () => {});
  });

  let timer;
  let newest = 0;
  const send = async (form) => {
    const turn = ++newest;
    const { next, address } = await load(form.action + "?" + new URLSearchParams(new FormData(form)));
    const frame = document.querySelector("#preview");
    if (turn !== newest || !frame || !next.querySelector("#preview")) return;
    history.replaceState(null, "", address);
    show(next);
    swap(next, "#view > header");
    swap(next, "[data-panel=steps]");
    const { scrollX, scrollY } = frame.contentWindow;
    frame.addEventListener("load", () => frame.contentWindow.scrollTo(scrollX, scrollY), { once: true });
    for (const name of ["width", "height"]) {
      const value = next.querySelector("#preview").getAttribute(name);
      if (value) frame.setAttribute(name, value);
      else frame.removeAttribute(name);
    }
    for (const id of ["#preview", "#html"]) {
      const now = document.querySelector(id);
      const address = new URL(next.querySelector(id).getAttribute("src"), location.href).href;
      // A lazy frame that has not loaded yet has nothing to replace.
      if (now.contentWindow.location.href === "about:blank") now.src = address;
      else now.contentWindow.location.replace(address);
    }
  };

  document.addEventListener("input", ({ target }) => {
    if (target === box) return void search();
    const form = target.form;
    if (form?.id !== "view") return;
    if (target.type === "range") target.nextElementSibling.value = target.value;
    // Giving an argument a value means that it has one.
    if (target.name.startsWith("arg.")) {
      const none = form.elements["null." + target.name.slice(4)];
      if (none) none.checked = false;
    }
    clearTimeout(timer);
    timer = setTimeout(() => send(form).catch(() => {}), 80);
  });

  document.addEventListener("click", (event) => {
    const { tag } = event.target.dataset;
    if (!tag || event.ctrlKey || event.metaKey || event.shiftKey) return;
    event.preventDefault();
    box.value = box.value === "tag:" + tag ? "" : "tag:" + tag;
    search();
  });

  box?.form.addEventListener("submit", (event) => {
    event.preventDefault();
    // The list may still be that of an earlier word.
    search().then(() => document.querySelector("#stories li a")?.click());
  });

  const step = (by) => {
    const links = [...document.querySelectorAll("#stories li a")];
    const at = links.findIndex((link) => link.ariaCurrent);
    links[at < 0 ? 0 : at + by]?.click();
  };
  const keys = {
    "/": () => box?.select(),
    j: () => step(1),
    k: () => step(-1),
    r: () => document.querySelector("#view > header a")?.click(),
    p: () => document.querySelector("#preview")?.focus(),
    "?": () => document.querySelector(".keys")?.toggleAttribute("open"),
  };
  document.addEventListener("keydown", (event) => {
    if (event.ctrlKey || event.metaKey || event.altKey || event.isComposing) return;
    if (box && event.target === box && event.key === "Escape" && !box.value) return box.blur();
    if (event.target.matches("input:not([type=checkbox], [type=radio]), textarea, select") || !Object.hasOwn(keys, event.key)) return;
    event.preventDefault();
    keys[event.key]();
  });

  const clear = () => document.querySelector("#log").replaceChildren();
  addEventListener("message", ({ data, source, origin }) => {
    if (origin !== location.origin || source !== document.querySelector("#preview")?.contentWindow || data?.zbook !== "action") return;
    const log = document.querySelector("#log");
    const item = document.createElement("li");
    const type = document.createElement("b");
    type.textContent = data.type;
    item.append(type, ` ${data.target}`);
    if (data.data) {
      const code = document.createElement("code");
      code.textContent = data.data;
      item.append(" ", code);
    }
    const atEnd = log.scrollTop + log.clientHeight >= log.scrollHeight - 4;
    log.append(item);
    while (log.childElementCount > 200) log.firstElementChild.remove();
    if (atEnd) log.scrollTop = log.scrollHeight;
  });
  document.addEventListener("click", ({ target }) => target.id === "clear-log" && clear());

  document.addEventListener("click", async ({ target }) => {
    if (target.id !== "run-steps") return;
    const result = document.querySelector("#steps-result");
    const items = [...document.querySelectorAll("#steps li")];
    for (const item of items) delete item.dataset.state;
    result.textContent = "Running";
    target.disabled = true;
    try {
      // Steps start with the story as it first is.
      const frame = document.querySelector("#preview");
      await new Promise((ready) => {
        frame.addEventListener("load", ready, { once: true });
        frame.contentWindow.location.reload();
      });
      const run = frame.contentWindow.zbookSteps;
      if (!run) throw new Error("The story did not render.");
      const failed = await run((i, state) => (items[i].dataset.state = state));
      result.textContent = failed ? `Step ${failed.step + 1} failed: ${failed.reason}` : "Passed";
    } catch (error) {
      result.textContent = error.message;
    }
    target.disabled = false;
  });

  // Checks the preview while the panel is open.
  const inspect = async () => {
    const frame = document.querySelector("#preview");
    const page = frame?.contentDocument;
    if (!document.querySelector("#tab-accessibility")?.checked || page?.readyState !== "complete") return;
    const { root } = document.querySelector("[data-panel=accessibility]").dataset;
    for (const name of ["roles", "accessibility"]) {
      const script = page.createElement("script");
      script.src = new URL(`${root}_zbook/${name}.js`, location.href);
      await new Promise((ready, failed) => {
        script.addEventListener("load", ready);
        script.addEventListener("error", failed);
        page.head.append(script);
      });
      script.remove();
    }
    const list = document.querySelector("#accessibility");
    const problems = frame.contentWindow.zbookAccessibility(list.dataset.ignored.split(" "));
    list.replaceChildren(...problems.map(({ rule, message }) => {
      const item = document.createElement("li");
      item.textContent = `${message} (${rule})`;
      return item;
    }));
    document.querySelector("#accessibility-result").textContent = problems.length ? `${problems.length} to fix` : "Nothing found. A person still has to try it with a keyboard and a screen reader.";
  };
  document.querySelector("#preview")?.addEventListener("load", () => inspect().catch(() => {}));
  document.addEventListener("change", ({ target }) => target.id === "tab-accessibility" && inspect().catch(() => {}));

  // The open panel, the look, and the layout outlast the page.
  const remember = (name, value) => (value ? localStorage.setItem(name, value) : localStorage.removeItem(name));
  const tab = document.getElementById("tab-" + sessionStorage.getItem("zbook:panel"));
  if (tab) tab.checked = true;
  inspect().catch(() => {});
  for (const name of ["theme", "layout"]) {
    const select = document.getElementById(name);
    if (!select) continue;
    select.value = localStorage.getItem("zbook:" + name) ?? "";
    select.addEventListener("change", () => {
      remember("zbook:" + name, select.value);
      document.documentElement.dataset[name] = select.value;
      const html = document.querySelector("#html")?.contentDocument;
      if (html) html.documentElement.dataset.theme = document.documentElement.dataset.theme ?? "";
    });
  }
  document.addEventListener("change", ({ target }) => target.name === "panel" && sessionStorage.setItem("zbook:panel", target.value));

  const bar = document.querySelector(".resize");
  if (bar) {
    const box = document.querySelector(".panels");
    const right = () => document.documentElement.dataset.layout === "right";
    const size = () => (right() ? box.offsetWidth : box.offsetHeight);
    const resize = (pixels) => {
      const most = right() ? innerWidth - 300 : innerHeight - 160;
      const value = Math.round(Math.max(80, Math.min(pixels, most)));
      document.documentElement.style.setProperty("--panels", value + "px");
      bar.ariaValueNow = value;
      localStorage.setItem("zbook:panels", value);
    };
    bar.ariaValueNow = size();
    bar.addEventListener("pointerdown", (event) => bar.setPointerCapture(event.pointerId));
    bar.addEventListener("pointermove", (event) => {
      if (!bar.hasPointerCapture(event.pointerId)) return;
      const edge = box.parentElement.getBoundingClientRect();
      resize(right() ? edge.right - event.clientX : edge.bottom - event.clientY);
    });
    bar.addEventListener("keydown", ({ key }) => {
      const by = { ArrowUp: 20, ArrowLeft: 20, ArrowDown: -20, ArrowRight: -20 }[key];
      if (by) resize(size() + by);
    });
  }

  // Frames in a text are as high as the story in them. Collapse first: a story that fills
  // the frame, as with min-height 100vh, would otherwise grow it on every measurement.
  const fit = (frame) => {
    const doc = frame.contentDocument;
    if (!doc) return;
    frame.zbookFit?.disconnect();
    let busy = false;
    const measure = () => {
      if (busy) return;
      busy = true;
      frame.style.height = "0px";
      const height = Math.max(doc.documentElement.scrollHeight, doc.body?.scrollHeight ?? 0);
      frame.style.height = Math.min(2000, height) + "px";
      busy = false;
    };
    frame.zbookFit = new ResizeObserver(measure);
    frame.zbookFit.observe(doc.documentElement);
    if (doc.body) frame.zbookFit.observe(doc.body);
    measure();
  };
  for (const frame of document.querySelectorAll(".embedded")) {
    frame.addEventListener("load", () => fit(frame));
    if (frame.contentDocument?.readyState === "complete" && frame.contentWindow.location.href !== "about:blank") fit(frame);
  }
}
