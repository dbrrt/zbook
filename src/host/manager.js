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
    const turn = ++search_turn;
    // The next page starts with the same search.
    sessionStorage.setItem("zbook:search", box.value);
    try {
      const { next } = await load("/search?" + new URLSearchParams(new FormData(box.form)));
      if (turn === search_turn) list(next);
    } catch {}
  };
  if (!box.value && (box.value = sessionStorage.getItem("zbook:search") ?? "")) search();

  const show = (next) => {
    const before = groups(document);
    for (const [name, group] of groups(next)) if (before.has(name)) group.open = before.get(name).open;
    list(next);
    if (box.value) search();
    swap(next, "main > header");
    document.title = next.title;
    const live = "script[data-revision]";
    document.querySelector(live).dataset.revision = next.querySelector(live).dataset.revision;
  };

  document.addEventListener("zbook:changed", (event) => {
    if (!document.querySelector("iframe")) return; // Nothing to keep, so reload.
    event.preventDefault();
    load(location.href).then(({ next }) => {
      if (!next.querySelector("iframe")) return location.reload();
      // The preview reloads itself.
      show(next);
      swap(next, "#view");
    }, () => {});
  });

  let timer;
  let newest = 0;
  const send = async (form) => {
    const turn = ++newest;
    const { next, address } = await load(form.action + "?" + new URLSearchParams(new FormData(form)));
    const frame = document.querySelector("iframe");
    if (turn !== newest || !frame || !next.querySelector("iframe")) return;
    history.replaceState(null, "", address);
    show(next);
    swap(next, "#view > header");
    const { scrollX, scrollY } = frame.contentWindow;
    frame.addEventListener("load", () => frame.contentWindow.scrollTo(scrollX, scrollY), { once: true });
    for (const name of ["width", "height"]) {
      const value = next.querySelector("iframe").getAttribute(name);
      if (value) frame.setAttribute(name, value);
      else frame.removeAttribute(name);
    }
    frame.contentWindow.location.replace(next.querySelector("iframe").getAttribute("src"));
  };

  document.addEventListener("input", ({ target }) => {
    if (target === box) return void search();
    const form = target.form;
    if (form?.id !== "view") return;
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

  box.form.addEventListener("submit", (event) => {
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
    "/": () => box.select(),
    j: () => step(1),
    k: () => step(-1),
    r: () => document.querySelector("#view > header a")?.click(),
    p: () => document.querySelector("iframe")?.focus(),
    "?": () => document.querySelector(".keys").toggleAttribute("open"),
  };
  document.addEventListener("keydown", (event) => {
    if (event.ctrlKey || event.metaKey || event.altKey || event.isComposing) return;
    if (event.target === box && event.key === "Escape" && !box.value) return box.blur();
    if (event.target.matches("input:not([type=checkbox]), textarea, select") || !Object.hasOwn(keys, event.key)) return;
    event.preventDefault();
    keys[event.key]();
  });
}
