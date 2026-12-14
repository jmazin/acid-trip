// Briefly highlights values whose text changed since the last render,
// so the audience can see what a click just did. Shared by both demo pages.
const highlightSeen = new Map();
let highlightReady = false;

function highlightChanges(selectors) {
  const counts = {};
  for (const node of document.querySelectorAll(selectors)) {
    // Key by id, or by parent id + position for table rows that are rebuilt on every render.
    const base = node.id || (node.closest("[id]")?.id ?? "") + ">" + node.tagName;
    counts[base] = (counts[base] || 0) + 1;
    const key = base + "#" + counts[base];
    const text = node.textContent;
    const before = highlightSeen.get(key);
    highlightSeen.set(key, text);
    if (!highlightReady || before === text || node.closest("[hidden]")) continue;
    node.classList.remove("changed");
    void node.offsetWidth; // restart the animation if it is already running
    node.classList.add("changed");
  }
  highlightReady = true;
}
