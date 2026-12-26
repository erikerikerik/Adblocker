const api = globalThis.browser || chrome;
const button = document.querySelector("button");
const line = document.querySelector("#state");
async function refresh(toggle) {
  button.disabled = true;
  try {
    const s = await api.runtime.sendMessage({toggle});
    if (s.error) throw Error(s.error);
    line.textContent = (s.desktop ? "Paused by desktop" : s.local ? "Paused here" : "Browser rules enabled") +
      (s.connected ? " / Connected" : " / Offline");
    button.textContent = s.local ? "Resume here" : "Pause here";
    button.disabled = s.desktop;
  } catch(e) { line.textContent = e.message; }
}
button.onclick = ()=>refresh(true);
refresh(false);
