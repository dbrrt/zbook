// Every page works without this script. It updates the parts around the preview in place, so that the
// preview, the scroll position, and open groups stay as they are.
{
  const load = async (url) => {
    const response = await fetch(url);
    return new DOMParser().parseFromString(await response.text(), "text/html");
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

  const show = (next) => {
    const before = groups(document);
    for (const [name, group] of groups(next)) if (before.has(name)) group.open = before.get(name).open;
    const nav = document.querySelector("nav");
    const top = nav.scrollTop;
    nav.replaceChildren(...next.querySelector("nav").childNodes);
    nav.scrollTop = top;
    document.querySelector("header").replaceWith(next.querySelector("header"));
    document.title = next.title;
    const live = "script[data-revision]";
    document.querySelector(live).dataset.revision = next.querySelector(live).dataset.revision;
  };

  document.addEventListener("zbook:changed", (event) => {
    if (!document.querySelector("iframe")) return; // Nothing to keep, so reload.
    event.preventDefault();
    load(location.href).then((next) => {
      // The preview reloads itself.
      if (next.querySelector("iframe")) show(next);
      else location.reload();
    }, () => {});
  });
}
