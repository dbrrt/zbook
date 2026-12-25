// Reloads the page when zbook has something newer. The manager cancels the event and updates itself.
{
  const script = document.currentScript;
  const poll = async () => {
    if (!document.hidden) {
      try {
        const response = await fetch("/_zbook/revision");
        if (response.ok && (await response.text()) !== script.dataset.revision &&
          document.dispatchEvent(new Event("zbook:changed", { cancelable: true }))) return location.reload();
      } catch {} // zbook is not running. It may come back.
    }
    setTimeout(poll, 400);
  };
  poll();
}
