# Product

## Register

product

## Users

Developers and agent operators using `afm` to inspect Apple Foundation Models
availability, run local prompts, and collect evidence from model runs. They are
often inside Codex, Cursor, or a terminal while debugging real Foundation Models
behavior on their Mac.

## Product Purpose

`afm` is becoming a private test lab for Apple's on-device model. macOS's own
`fm` command already covers talking to the model. `afm` works next to it and
answers what `fm` does not: do my prompts still work, and what did a macOS
update change?

Two commands are planned for this and are not available yet: `afm test`, to
check prompts against the results a developer expects, and `afm drift`, to
compare saved runs from two macOS versions. Prompts and responses stay on the
Mac.

Today `afm` offers scriptable JSON output, token budgets, and file-backed
schemas and tools.

Success means the operator can quickly see what is runnable, run a prompt, and
point to saved evidence without guessing.

## Brand Personality

Quiet, precise, capable. The interface should feel close to Apple developer
tools: clear hierarchy, familiar conventions, compact information density, and
no decorative theatrics.

## Principles

- Show the boundary: report Private Cloud Compute state without implying that
  `afm` can run prompts on it.
- Make evidence first-class: status, responses, and run metadata should be
  visible and easy to save.
- Keep claims truthful: do not present unavailable runtimes, quota state, or
  test results as stronger than the underlying evidence.
