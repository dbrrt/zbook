const escape = (text) => text.replace(/[&<>"]/g, (one) => `&#${one.charCodeAt(0)};`);
export const badge = ({ label, count }) => `<span class="badge" data-count="${count}">${escape(label)}</span>`;
