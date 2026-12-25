// Runs before the page is drawn, so that the chosen look does not flash.
{
  const root = document.documentElement;
  const theme = localStorage.getItem("zbook:theme");
  if (theme) root.dataset.theme = theme;
  for (const name of ["panels", "sidebar"]) {
    const size = localStorage.getItem("zbook:" + name);
    if (size) root.style.setProperty("--" + name, size + "px");
  }
  if (localStorage.getItem("zbook:layout") === "right") root.dataset.layout = "right";
}
