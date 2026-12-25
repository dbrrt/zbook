// Opens and closes menus. Works for menus added later, too.
addEventListener("click", ({ target }) => {
  const opener = target.closest("[aria-controls]");
  for (const button of document.querySelectorAll("[aria-controls]")) {
    const open = button === opener && button.ariaExpanded !== "true";
    button.ariaExpanded = open;
    document.getElementById(button.getAttribute("aria-controls")).hidden = !open;
  }
});
addEventListener("keydown", ({ key }) => {
  const open = key === "Escape" && document.querySelector("[aria-controls][aria-expanded=true]");
  if (!open) return;
  open.click();
  open.focus();
});
