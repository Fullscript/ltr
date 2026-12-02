document.addEventListener("DOMContentLoaded", function () {
  var blocks = document.querySelectorAll("pre.code.mermaid > code.mermaid");
  if (blocks.length === 0) return;

  import("https://cdn.jsdelivr.net/npm/mermaid@12.3.0/dist/mermaid.esm.min.mjs").then(function (module) {
    blocks.forEach(function (code) {
      var pre = code.parentNode;
      var diagram = document.createElement("pre");
      diagram.className = "mermaid";
      diagram.textContent = code.textContent;
      pre.parentNode.replaceChild(diagram, pre);
    });

    module.default.initialize({
      startOnLoad: false,
      deterministicIds: true,
      flowchart: { wrappingWidth: 400 },
      themeVariables: { edgeLabelBackground: "#ffffff" },
      themeCSS: ".labelBkg { padding: 2px 6px; background-color: #ffffff; } span.edgeLabel { display: block; } .edgeLabel p { margin: 0; }",
    });
    module.default.run({ querySelector: "pre.mermaid" });
  }).catch(function (error) {
    console.warn("Mermaid did not load, so the diagrams stay as code blocks.", error);
  });
});
