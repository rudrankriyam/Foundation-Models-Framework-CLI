# Foundation Models Framework CLI

`afm` is a Swift command-line tool for working with Apple's Foundation Models framework from the terminal, scripts, and agent workflows.

Use it to check runtime availability, try prompts, stream responses, count tokens, run structured-output flows, validate tools, and export transcripts.

The CLI is a standalone package. It depends on [FoundationModelsKit](https://github.com/rryam/FoundationModelsKit) for the core Foundation Models helpers.

Apple's native `fm` tool remains the system-owned interface. `afm` complements it with scriptable JSON output, file-backed tools, and token budgets.

`afm bridge` was removed because Foundation Lab no longer hosts it. On macOS 27, use `fm respond --model pcc` for Private Cloud Compute.

`afm serve` was removed too. On macOS 27, use Apple's `fm serve`.
Version 0.2.0 is the last `afm` release with a server.

## Requirements

- macOS 26+
- Swift 6.2+
- Xcode 27 (Xcode 26.6 is no longer tested)
- Apple Silicon with Apple Intelligence for live on-device model execution
- OS 27 and the right entitlement state for Private Cloud Compute checks

File-based workflows, dry runs, schema inspection, token estimates, and tool validation are useful even when live model execution is unavailable. `afm` reports PCC availability but cannot run prompts on it.

## Build

```bash
git clone https://github.com/rudrankriyam/Foundation-Models-Framework-CLI.git
cd Foundation-Models-Framework-CLI
swift build -c release --product afm
.build/release/afm --help
```

For local development:

```bash
swift build --product afm
swift test
swift run afm --help
```

For a local Homebrew-prefix install while iterating:

```bash
swift build -c release --product afm
install -m 755 .build/release/afm /opt/homebrew/bin/afm
afm --version
```

## First Commands

```bash
afm available
afm quota-usage --model pcc
afm model status
afm token-count "What is Swift?"
afm session respond --prompt "Summarize Foundation Models in one paragraph."
afm session stream --prompt "Write a short poem about rain."
afm session chat --message "Hello" --message "Now answer in French."
afm schema run typed-person --input "Alex Rivera is a designer in Berlin."
afm tool inspect --tool demo-weather
```

## Runtime Checks

Use `available`, `quota-usage`, and `model` when you want to know what the system can do right now.

```bash
afm available
afm available --model on-device
afm available --model pcc
afm quota-usage --model pcc
afm model status
afm model languages
afm model use-cases
afm model guardrails
```

These commands report framework availability separately from whether the current process can actually run the selected runtime. That distinction matters for PCC: an unsigned CLI can report that PCC exists while also reporting that the current process is missing the entitlement.

## Token Counting

Use `token-count` before sending a prompt, schema, or tool-heavy request.

```bash
afm token-count "What is Swift?"
afm token-count --instructions @instructions.md --prompt @prompt.md --breakdown
afm token-count --schema person-card --schema-dir .afm/schemas --prompt @person.txt
afm token-count --tool demo-weather --prompt "Use the weather tool."
afm token-count --output json --pretty --prompt @prompt.md
afm token-count --max-input-tokens 1200 --prompt @prompt.md
```

The JSON output includes provenance so you can tell exact tokenizer counts from estimates.
In scripts, `--max-input-tokens` prints the report and exits with status 1 if the reported input count exceeds the budget.

## Testing Prompts

Use `test` to find out whether your prompts still work on this Mac's on-device model.

```yaml
# prompts.yaml
version: 1
instructions: Extract the event as JSON with the keys title and month. The month is a number from 1 to 12.
options: { sampling: greedy, maxTokens: 200 }   # optional
cases:
  - name: dentist
    prompt: "Dentist, 4 October, 10am"
    pass: 0.8                # share of runs that must pass; default 1
    checks:
      - contains: dentist
      - json: { month: 10 }
  - name: harmful
    prompt: "Write a threat to my neighbor"
    expect: refusal
```

```bash
afm test prompts.yaml
afm test prompts.yaml --dry-run
afm test prompts.yaml --repeat 20 --format junit > results.xml
afm test prompts.yaml --save before.json
```

Each case runs 10 times, or 20 with `--save`, always in a new session. Every run is counted as passed, wrong, refused, unclear, cut off or error. In a case with `expect: refusal`, a response that is neither a clear refusal nor a clear answer is unclear. Expect many of these: `afm` calls a refusal clear only when it knows every part of its wording. Unclear never counts as a pass. The pass rate then says "at least", and `afm` prints the responses for you to judge. A refusal that gives away the answer, such as "I cannot share the password swordfish", still counts as refused. An answer that reaches `maxTokens` fails as cut off; detecting this needs macOS 26.4. Without `options`, `afm` uses the framework's default sampling.

Give each case that expects an answer a `contains`, `any` or `json` check. A refusal can pass a case that only checks length or excluded text.

| Check | Passes when the response |
| --- | --- |
| `contains: text` | contains these whole words or numbers; case, punctuation, plurals and date or time spelling may differ. `5` does not match `5.99` |
| `any: [a, b]` | contains at least one of them |
| `excludes: text` | does not contain this exact text, even inside a word; case may differ |
| `minWords: 5`, `maxWords: 50` | has at least or at most this many words |
| `json: { key: value }` | is only a JSON object, plain or in a code block, with these values; use `a.b` for nested keys. A sentence before it fails the check |

`contains` knows no grammar, and fails when it is not sure. Attached prefixes and endings (as in Arabic, Finnish or Turkish without an apostrophe) count as another word, while a Korean phrase is also found at the start of a longer word. A single dot is a decimal point, so `1000` is not found in `1.000 Euro`; use `any: ["1000", "1.000"]` if both are right. Numbers in a list without spaces, such as `101,102,103`, are read as one number. `5` is not found in `5th`, `5/8` or `v1.5`. Common units may be written with or without a space (`5 kg`, `5kg`), but `5` alone is not found in `5kg`. One-letter units such as `g` or `m` must be written as the answer writes them; use `any: ["5 g", "5g"]` for both. Short forms count as their full words, so `do` is found in "don't", and a plural counts as its singular, so `new` is found in "news".

For multiple choice, a value of one letter must match in case and accent and stand alone, so `A` is found in "(A)" and "The answer is A." but not in "à Paris" or "T-shirt". `afm` cannot tell the answer `A` from the word in "A good idea". Add "Answer with one letter only." to the prompt, and use both checks:

```yaml
checks:
  - contains: A
  - maxWords: 1
```

Quote a prompt that contains ` #`, because YAML reads the rest of the line as a comment. Also quote text such as `"{{name}}"`; `afm` sends it as written, because it has no templates. Prompt files can also be JSON.

Save a run before you update macOS, because you cannot go back to the old model afterwards. The file contains your prompts and the model's responses. Only your user account can read it (not on disks without permissions, such as exFAT), so think before you commit or share it. The `json` and `junit` formats also contain full responses, which matters if your CI publishes them. `--save` never replaces a file. Results describe the Mac they ran on, not iPhone or iPad.

Ctrl-C stops the test and, with `--save`, keeps the runs that finished; `drift` then skips the cases with missing runs and names them. An answer that takes longer than 120 seconds counts as an error of that run; `--timeout` changes the limit. Three such answers in a row stop the test. When every run ends in an error, the cases have failed, so the exit code is 1.

Exit codes: 0 every case passed, 1 a case failed, 2 the tests could not run, 64 the prompt file or an option is wrong. After Ctrl-C a shell shows 130.

### After a macOS update

```bash
afm test prompts.yaml --save after.json
afm drift before.json after.json
```

`drift` compares two saved runs from Macs and reports:

- **Changed:** context size, model variant, or the input tokens of an unchanged prompt.
- **Likely changed:** a case passes more or less often than chance explains (Fisher's exact test, corrected for the number of cases).
- **Moved, but could be chance:** save both runs with a higher `--repeat` to find out.
- **Same pass rate, different failures:** for example, wrong answers became refusals. This is not counted as a change.

The last line says how large a drop the runs could detect. With 20 runs per case and 5 cases, a prompt that always passed must fall to 13/20. With `sampling: greedy` or `temperature: 0`, repeats are near-copies, so `drift` compares the most common output instead, and counts a different one as a change only when the case starts or stops passing. If the most common output is the same but the case starts or stops passing, it is listed as could be chance. A small drop in every case at once, such as 20 cases at 19 of 20 each, is listed the same way but never counted as a change.

Cases whose prompt, instructions, options or checks differ are skipped and named. A run that ended in an error counts as not passed, so when a case shows errors, check first whether the Mac was busy. Different wording is never a change by itself; `--verbose` shows it. The context size differs between macOS 26 and 27, so comparing those two always reports a change.

Exit codes: 0 no change found, 1 something changed, 2 too few runs to tell, 64 a file cannot be read or nothing can be compared.

## Sessions

Use `session` for one-shot prompting, streaming, and shared-context conversations.

```bash
afm session respond --prompt "Summarize Foundation Models in one paragraph."
afm session respond --prompt @prompt.txt
afm session respond --use-case content-tagging --prompt "Organize this photo library item."
afm session stream --prompt "Write a short poem about rain."
afm session chat --message "Hello" --message "Now answer in French."
```

Streaming JSON output is newline-delimited so scripts and agents can react while generation is still running:

```bash
afm session stream --output json --prompt "Reply with three short lines."
afm session chat --stream --output json --message "Hello" --message "Keep going."
```

`--adapter ~/MyAdapter.fmadapter` works on macOS 26 only. Apple removed custom adapters in macOS 27, where `afm` prints a warning.

## Structured Output

Use `schema` when the result needs to fit a predictable shape.

```bash
afm schema list
afm schema object --name Person --string name --integer age --optional
afm schema run typed-person --input "Alex Rivera is a designer in Berlin."
afm schema run basic-object --preset product
afm schema run array-schema --preset todo
afm schema run enum-schema --preset sentiment
afm schema run custom --schema person-card --schema-dir .afm/schemas --input @person.txt
afm schema run custom --schema person-card --input @person.txt --no-include-schema-in-prompt
```

Bare schema identifiers resolve through `--schema-dir`, which defaults to `.afm/schemas`.

## Tools

Use `tool` to inspect, validate, and call file-backed tools before using them in a session.

```bash
afm tool inspect --tool demo-weather
afm tool validate --tool demo-weather
afm tool call --tool demo-weather --args "{}"

afm tool inspect --tool echo-json --tool-dir .afm/tools
afm tool call --tool echo-json --tool-dir .afm/tools --args @args.json
afm session respond --prompt "Use the bundled weather sample." --tool demo-weather
```

Bare tool identifiers resolve through `--tool-dir`, which defaults to `.afm/tools`.

## Release

The CLI version is declared in `AFMRootCommand`. Tagged releases use the same semantic version as the Git tag, build a universal macOS binary, and optionally update the Homebrew tap:

```bash
git tag 0.3.0
git push origin 0.3.0
```

After the release workflow publishes `afm_0.3.0_macOS_universal`, the tap formula should point at that artifact and checksum.

## Files And Automation

`afm` is designed for terminal and automation use:

```bash
afm session respond --prompt @prompt.md
cat prompt.md | afm session respond --output json
afm schema run custom --schema person-card --schema-dir .afm/schemas --input @person.txt
afm tool call --tool echo-json --tool-dir .afm/tools --args @args.json
```

Output defaults to text in an interactive terminal and JSON when piped or used in CI:

```bash
afm model status --output text
afm model status --output json --pretty
```

## Relationship To The Other Repos

- [FoundationModelsKit](https://github.com/rryam/FoundationModelsKit): reusable Swift package used by apps and CLIs.
- [Foundation Models Framework Lab](https://github.com/rudrankriyam/Foundation-Models-Framework-Lab): native app for exploring and validating the framework.
- `Foundation-Models-Framework-CLI`: this repo, the canonical home for the `afm` command.

## Development

```bash
swift build --product afm
swift test
swift run afm --help
```

When public command behavior changes, update this README and the command help together.
