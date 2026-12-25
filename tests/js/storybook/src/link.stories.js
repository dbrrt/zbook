export default { title: "Link" };

export const Relative = { render: () => '<a href="./note.txt">Note</a>' };
export const Played = {
  render: () => "<p>Played</p>",
  play: async () => {},
};
