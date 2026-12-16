// Both ways of browsing use the frozen figures in their displayed topic order.
(() => {
  const book = document.querySelector(".chartbook");
  const editorPage = document.querySelector("[data-editor-page]")?.dataset.editorPage;
  if (book && editorPage && window.editPngTitle) {
    const chartSpecs = JSON.parse(document.getElementById("specs").textContent);
    book.querySelectorAll("section .mount").forEach(mount => {
      const spec = chartSpecs[mount.dataset.occ];
      if (!spec) return;
      const edit = document.createElement("button");
      edit.type = "button"; edit.textContent = "Edit PNG title";
      edit.onclick = () => window.editPngTitle(editorPage, spec.id, spec.title);
      mount.after(edit);
    });
    document.addEventListener("png-title-saved", event => {
      const node = document.getElementById("png-titles");
      const overrides = JSON.parse(node.textContent);
      overrides[event.detail.id] = event.detail.title;
      node.textContent = JSON.stringify(overrides);
    });
  }
  const viewer = book?.querySelector(".chartbook-viewer");
  if (!viewer) return;
  const specs = JSON.parse(document.getElementById("specs").textContent);
  const sections = [...book.querySelectorAll(".chartbook-charts > section")];
  const figures = [...book.querySelectorAll("section .mount")];
  const nav = book.querySelector("#chartbook-topics");
  const links = [...nav.querySelectorAll("a")];
  const toggle = book.querySelector(".topic-toggle");
  const buttons = viewer.querySelectorAll("[data-step]");
  let index = 0;
  let chart;

  function syncTopic() {
    const offset = matchMedia("(max-width:700px)").matches ? 58 : 18;
    const section = sections.filter(node => node.getBoundingClientRect().top <= offset).pop()
      || figures[index].closest("section");
    const active = links.find(link => link.hash === "#" + section.id);
    if (active.hasAttribute("aria-current")) return;
    links.forEach(link => link.removeAttribute("aria-current"));
    active.setAttribute("aria-current", "location");
    const item = active.getBoundingClientRect();
    const rail = nav.getBoundingClientRect();
    if (item.top < rail.top) nav.scrollTop += item.top - rail.top;
    if (item.bottom > rail.bottom) nav.scrollTop += item.bottom - rail.bottom;
  }

  function show(next) {
    index = next;
    const spec = specs[figures[index].dataset.occ];
    if (chart) chart.destroy();
    viewer.querySelector(".briefing-figure")?.classList.toggle("wide", (spec.facets || []).length > 2);
    viewer.querySelector("h2").textContent = spec.title;
    viewer.querySelector(".sub").textContent = spec.subtitle || "";
    viewer.querySelector(".cap").textContent = spec.caption || "";
    viewer.querySelector(".viewer-count").textContent = (index + 1) + " of " + figures.length;
    chart = JobsChart.render(viewer.querySelector(".viewer-mount"), spec);
    buttons[0].disabled = index === 0;
    buttons[1].disabled = index === figures.length - 1;
    syncTopic();
  }

  buttons.forEach(button => button.addEventListener("click", () => show(index + Number(button.dataset.step))));
  toggle.addEventListener("click", () => toggle.setAttribute("aria-expanded", toggle.getAttribute("aria-expanded") !== "true"));
  links.forEach(link => link.addEventListener("click", () => toggle.setAttribute("aria-expanded", "false")));
  book.addEventListener("keydown", event => {
    if (event.key === "Escape" && toggle.getAttribute("aria-expanded") === "true") {
      toggle.setAttribute("aria-expanded", "false");
      toggle.focus();
    }
  });
  window.addEventListener("scroll", syncTopic, {passive: true});
  show(0);
})();
