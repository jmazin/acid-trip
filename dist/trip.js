// Copy buttons: copy a step's SQL so the presenter can paste it into psql.
document.addEventListener("click", async (e) => {
  const btn = e.target.closest(".copy");
  if (!btn) return;
  const text = btn.parentElement.querySelector("textarea").value;
  try {
    await navigator.clipboard.writeText(text);
  } catch {
    const t = document.createElement("textarea");
    t.value = text;
    document.body.append(t);
    t.select();
    document.execCommand("copy");
    t.remove();
  }
  btn.textContent = "Copied";
  btn.classList.add("done");
  setTimeout(() => { btn.textContent = "Copy"; btn.classList.remove("done"); }, 1500);
});

// Keep the reader's operating-system choice consistent across the guide.
const platformKey = "acid-trip-platform";
let platform;
try { platform = localStorage.getItem(platformKey); } catch {}
if (platform !== "macos" && platform !== "windows") {
  const system = navigator.userAgentData?.platform || navigator.platform || navigator.userAgent;
  platform = /win/i.test(system) ? "windows" : "macos";
}
function showPlatform(choice) {
  platform = choice;
  document.querySelectorAll(".platform-group").forEach(group => {
    group.querySelectorAll("[data-platform]").forEach(item => {
      item.hidden = item.dataset.platform !== choice;
    });
    group.querySelectorAll("[data-select-platform]").forEach(button => {
      button.setAttribute("aria-pressed", String(button.dataset.selectPlatform === choice));
    });
    group.querySelector(".platform-switch").hidden = false;
    group.classList.add("platform-ready");
  });
}
showPlatform(platform);
document.addEventListener("click", event => {
  const button = event.target.closest("[data-select-platform]");
  if (!button) return;
  showPlatform(button.dataset.selectPlatform);
  try { localStorage.setItem(platformKey, platform); } catch {}
});
window.addEventListener("storage", event => {
  if (event.key === platformKey && (event.newValue === "macos" || event.newValue === "windows")) {
    showPlatform(event.newValue);
  }
});
