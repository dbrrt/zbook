import { badge } from "./badge.js";

/** Counts what is **unread**. */
export default { title: "Status/Badge", render: badge, args: { label: "Inbox", count: 0 } };

export const Empty = {};
/** More than anyone reads. */
export const ManyUnread = { args: { count: 120 } };
export const InAList = { decorators: [(story) => `<ul><li>${story()}</li></ul>`] };
export const Broken = {
  render: () => {
    throw new Error("no such badge");
  },
};
