# Writing the docs

This page lists the rules for how a page under `docs/` is laid out and worded, so that every page reads the same way. The root `AGENTS.md` and `CONTRIBUTING.md` hold the rules for code, specs and the changelog.

## Layout

- The opening paragraph says what the page covers. It flows as prose and is not a list of definitions. It never lists the page's section names.
- A page that uses 3 or more terms a new reader would not know has a `## Glossary` table right after the opening paragraph. It has the columns `Term` and `Meaning`, its rows are in alphabetical order, and it holds no links.
- Each glossary row copies the wording of [docs/glossary.md](glossary.md) word for word. If a term is missing there, add it to the master list first. If the MR that adds the term is still open, the page names that MR.
- A rule or a process with steps, cases or numbers gets its own section title and a table or a Mermaid diagram, not a paragraph of conditions. One sentence before the table says what it shows.
- Name a section for what it does or shows, such as "Calculating the smoothed rate of a document". Do not name it for a question or a single case it answers.
- Spell out every name in a table's column headers and row labels. Do not use an acronym or an internal short name there. In the text, name the case a row shows, such as "a query with one bought document". Do not write "the first case" or "the last row shows".
- A new or edited Mermaid flowchart starts with the frontmatter block `---`, `config:`, `  flowchart:`, `    wrappingWidth: 480`, `---`, so the node boxes are wide. Other chart types, such as `xychart-beta`, have their own settings. In a flowchart, keep node text short, and keep longer detail out of edge labels, because edge labels wrap narrowly.
- Nodes are neutral by default. Use the `result` class (green) only for the final result and the `external` class (grey) only for systems outside the gem. Use shape, not colour, for steps, data and decisions. See the example in `docs/learning-to-rank.md#what-the-model-does`.
- Pages inside and outside `docs/` may link to a heading anchor. Before you rename a heading, run `rg -n -F 'page.md#' .` from the repo root, with `page.md` replaced by the real filename, and fix every link it finds.

## Wording

- Use plain words that a 12-year-old can follow, in the active voice. Keep sentences short, but join two closely related facts into one sentence rather than chopping the prose into five-word sentences. Do not repeat a relative pronoun in a parallel clause. Write "which the gem works out from the dataset and has no config key", not "which the gem works out from the dataset and which has no config key".
- Define a term, an action or a step in or before the sentence that first uses it. Give the long form of an acronym where you introduce it, such as "Discounted Cumulative Gain adds up each document's gain times a discount for its rank. Ideal Discounted Cumulative Gain is that sum for the best possible order of the documents".
- Describe only what the code does. Do not use "now", "no longer", "instead of" or other words that point back at an older design.
- Do not use figurative wording for a mechanism. Say what is saved, where, and when it is read.
- Say each fact once on a page. Do not add a sentence that explains an obvious step. Drop a sentence that does not help the reader.
- Describe what a guide does, such as "The guide starts OpenSearch in Docker". Do not tell the reader what they will do, such as "You will run OpenSearch".
- Do not add a sentence about what a page leaves out, such as "This guide does not repeat them". A link to the page that explains it is enough.
- Start each section with a sentence or two that say what it covers. A section that explains a process says what goes in and what comes out.
- Show a set of facts once. Do not give the same steps in both a table and a code block or diagram. Keep the one that holds more.
- Leave out detail the reader does not need, such as a column's type when only its meaning matters, or a list of helpers that no example on the page uses.
- When a paragraph states a bound or a result, say why it is true in a few short sentences: the premise, the step and the conclusion. For a range or a bound, also give the formula, or the table, that shows how the bound is reached, next to that reasoning.
- When a sentence names a set, list its members in brackets, such as "one split at a time (train, test, val)".
- Tell the reader what to set in the config and what each value does, such as "set `model.hyperparameters.ndcg_exp_gain: false` for linear gain". Do not explain the internal value the gem stores or reads back.
- Start an edge case with its result, such as "A query with no relevant document counts as 0.0". Cut the detail that the reader does not need to act on it.
- Use "relative to" to compare sizes, not "next to".
- Link a named external tool or method to its documentation. Pin the link to a version when the page depends on that version.
- Put every identifier in backticks, spelled as in the code. Metric names and config keys are lowercase, as written in the config.
- Give a config key as `section.key`, with its default and its rule in the same sentence or the same table row.
- Write a hyperparameter key as `model.hyperparameters.<key>`. A table of hyperparameters has a column for the shipped value.
- When two backends or languages differ, name which one does what, such as Ruby and Python, or the SageMaker endpoint and the local reranker.

## Formulas and numbers

- Write a formula in a `math` block, or inline as `` $`...`$ ``. Define each symbol in a list right under the block, and add one plain sentence that says what the formula means.
- Give each formula its own subsection. Say the full name of its metric in words before its symbol, such as "The precision at $`i`$, $`P(i)`$".
- Before a formula, say where each input comes from: a config key with its default and its rule, or a value the gem computes, and from which data.
  - Bad, from `docs/config.md`, a formula written as code: "When `true` it is `2^label - 1`."
- Keep formulas out of Mermaid labels, because they do not render there.
- Give every size and default with its unit, such as 4 decimals or 10 sessions.
- Say "pairs" when you count pairs and "documents" when you count documents. Good, from `docs/glossary.md`: "A group holds the candidate documents for one `user_query` [...] XGBoost builds pairs only inside a group."
- When you split a total into groups, show every group, and make the groups add up to the total, such as in a table with a total row. Say where every number comes from, unless the reader can see it computed on the page.

## Examples

- Take every number in an example from the real code, run in a scratch script. Do not state a measured claim, such as a typical range or a rate, without a run on real or toy data that you can point to.
- Start an example with a sentence that says it is an example and what it holds, such as "In the example below, the search result has six documents. The session is made up." A made-up example says it is made up, such as "The table applies both methods to made-up `bm25_name` scores for the query magnesium."

## Updating a page

- Do not insert a phrase or a sentence into a paragraph. Rewrite the whole paragraph so it reads as one piece. A longer rewrite is better than a patched sentence.
- When a new topic needs explaining, add a table or a diagram, not more sentences in a paragraph.
- When a page grows too long, split it into two pages that each have one job. Search the whole repo for the old filename with `rg -n -F 'page.md' .`, then update `docs/index.md`, every link it finds and the anchors that pointed into the moved text.
- Describe the code on `main` after the merged MRs. If a docs MR describes behaviour from an open code MR, its description names that MR and says which one merges first.
- When a change makes a sentence untrue, search every page with `rg` for the phrase, the key name and the feature name, and fix every page. Change `docs/glossary.md` first, then every page that repeats the row.
- When a code change renames a config key, a setting or a metric name, use the new name on every page in the same MR, or name the MR that owns the rename.
- When you rewrite a paragraph, remove any fact that another paragraph on the page already states.
- Check every number, table and diagram in a rewritten paragraph against the real code, because the rewrite can make them wrong.
- Update the MR description and `CHANGELOG.md` when the page changes in a way a reader would notice. Describe the page as it is, not as it was.
- When a reviewer gives a writing note that this page does not cover, add it here as a rule in the same MR as the page change, or in a follow-up MR if that MR has merged.

## Before you push

- `bundle exec rake yard` exits 0. The YARD site shows math as code, which is expected.
- Every link resolves, and no heading was renamed by accident.
