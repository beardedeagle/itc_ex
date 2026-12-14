(() => {
  let loading
  let nextId = 0

  // A reader can enter on an API page and reach a guide without a page reload.
  function loadMermaid() {
    return loading ??= new Promise((resolve, reject) => {
      const script = document.createElement("script")
      script.src = "assets/mermaid/mermaid.min.js"
      script.onload = () => resolve(window.mermaid)
      script.onerror = () => reject(new Error("Cannot load the local Mermaid renderer"))
      document.head.append(script)
    })
  }

  async function render() {
    const blocks = document.querySelectorAll("pre > code.mermaid")
    if (!blocks.length) return

    const mermaid = await loadMermaid()
    const theme = document.body.classList.contains("dark") ? "dark" : "default"
    mermaid.initialize({
      theme,
      startOnLoad: false,
      securityLevel: "strict",
      suppressErrorRendering: true,
      htmlLabels: false,
      flowchart: { rankSpacing: 32, nodeSpacing: 32 },
      sequence: { mirrorActors: false, height: 44, diagramMarginX: 12, messageMargin: 24 }
    })

    for (const code of blocks) {
      const pre = code.parentElement
      if (!pre.isConnected || pre.dataset.theme === theme) continue
      pre.dataset.theme = theme

      try {
        const { svg } = await mermaid.render("diagram-" + nextId++, code.textContent)
        if (!pre.isConnected || pre.dataset.theme !== theme) continue

        // Keep the source available for theme changes and as a fallback.
        const figure = document.createElement("figure")
        figure.style.cssText = "margin-inline: 0; text-align: center; overflow-x: auto"
        figure.innerHTML = svg
        const graph = figure.querySelector("svg")
        // Let wide diagrams scroll before their labels become too small.
        graph.style.minWidth = graph.viewBox.baseVal.width * 0.9 + "px"
        if (pre.hidden) pre.nextElementSibling.replaceWith(figure)
        else pre.after(figure)
        pre.hidden = true
        if (figure.scrollWidth > figure.clientWidth) figure.tabIndex = 0
      } catch (error) {
        console.error("Cannot render guide diagram", error)
      }
    }
  }

  function refresh() {
    render().catch(error => console.error("Cannot display guide diagrams", error))
  }

  window.addEventListener("exdoc:loaded", refresh)
  new MutationObserver(refresh).observe(document.body, {
    attributes: true,
    attributeFilter: ["class"]
  })
  refresh()
})()
