# Testing

A native API call that returns success is not a document result, a controlled `NSTextView` is not
system IMK, and a generated event in a real editor is not physical input. Record which of these a
result is. Results belong to the binary that produced them, not to later builds.

```mermaid
flowchart TD
    A["API call<br/>returned success"] --> B["Controlled client:<br/>scripted IMK, whole document"]
    B --> C["Generated events<br/>in a real editor"]
    C --> D["Physical keys<br/>in a real editor"]
```

Each step to the right is stronger evidence, and only the last one shows that an application works.

## Layers

| Layer | Where | Covers |
| -- | -- | -- |
| Unit and property | `crates/*/src`, `crates/keyrill-core/tests` | Mapping, vocabulary flags, policy, session transitions, ABI bounds; fixed proptest seeds |
| Reference vectors | `tests/fixtures/engine-vectors.jsonl` | 1,217 mapping, vocabulary, context and inference outputs, see [engine](engine.md#reference-tests) |
| Negative set | `tests/fixtures/negative-words.jsonl`, `tests/negative_words.rs` | 766 words automatic correction must leave alone |
| Evaluation | `./tools/verify evaluate` | Session replays and a negative set over held-out corpora, with recall and false-correction gates |
| C ABI smoke | `crates/keyrill-ffi/tests/abi_smoke.c` | The plan, check, write, commit loop from C against an in-memory document |
| Fuzz and Miri | `fuzz/`, `./tools/verify miri` | Parsers, state, model asset, FFI pointer contract |
| Controlled native | `native/macos/tests` | Scripted IMK clients with whole-document oracles; ASan/UBSan |
| Browser fixture | `native/macos/tests/browser-fixture.html` | Field and caret oracle for physical browser runs |
| Physical | Real applications, real keys | The only evidence that an application works |

The controlled native tests drive `KRSession`, the compatibility session and the controller with
scripted clients that hold a whole document, and an offscreen `NSTextView` for the readback commit
after a failed check. They check correction, protection, forbidden targets, reversal, reentrant
callbacks that change generation or client, unknown effects, empty composition, dictionary reload
and adoption deferral, key disposition, and compatibility rewrites including missing echoes and a
terminal that forwards consumed keys. One test, `compatibility_known_interleaving_hazard`, keeps a
schedule where a typed character is deleted and the word corrupted; it documents the backend's limit
and is not integrity evidence.

On macOS, `./tools/verify` and `./tools/verify sanitize` move focus between two text views in a
hidden AppKit window and back. The second view serves as either a document or a field editor. Each
case runs in EN and RU, with and without marked text. The tests check the layout requests, mode
readback, both documents and the caret after typing resumes. AppKit moves focus. The test supplies
the IMK callbacks, so it can't tell which input source macOS selects when switching applications.

### macOS focus test

On Apple Silicon with [Tart](https://tart.run/quick-start/) 2.43.0, run `./tools/verify macos-focus`
to build the app and check it in a fresh macOS VM. To check a particular build, pass the path to a
trusted ZIP containing `KeyrillAlpha.app`. The first run downloads about 32 GB. Tart caches the
[base image](https://github.com/cirruslabs/macos-image-templates). The test gives the VM 4 cores and
8 GiB of memory and deletes the clone when it finishes.

The VM has no external network connection. It mounts the test files and ZIP read-only. Inside the
guest the test installs Keyrill, confirms the request to enable it in Keyboard settings and checks
that the parent input source is enabled. This uses the guest image's existing Accessibility access.
It leaves the host's input sources and permissions alone.

The test launches the server in the background because a fresh installation can take another login
to start automatically. It selects Keyrill EN in Safari and opens a blank TextEdit document. From
there it switches to Safari and back eight times. It checks both the page's text area and Safari's
address bar, starting in EN and RU. In each case it makes one trip without changing the mode and one
switching to the other mode in Safari. TextEdit should keep the mode last selected in Safari.

At each stop the test checks which control has focus, which source is selected and whether the same
Keyrill process is running. The page reports focus and blur over loopback. The guest uses
Accessibility to focus the address bar by its toolbar identifier and verifies that Safari reports
that field as focused. The test sends no keystrokes and never reads the address.

### Desktop tests with generated input

#### GitHub-hosted runners

**Hosted desktop** runs on pushes to `main` and on pull requests from branches in this repository to
`main`. To repeat the tests, open **Actions** → **Hosted desktop** → **Run workflow** and select
`main`. The jobs run on disposable GitHub VMs. They don't require the `KEYRILL_DESKTOP` variable.

After reversing the first correction, the driver types and erases a letter, then types the next
word, Space and a letter without a delay between keys. A late reversal must leave the entire field
and the caret unchanged. In TextEdit and Safari the driver selects Keyrill RU from the macOS input
menu without leaving the field. The first W must produce `ц` before the driver types the rest of the
word. After Space, `цщкдв ` must become `world `. Reversing the correction must restore `цщкдв `.

With RU still selected, the driver returns to each application and repeats the first letter, word,
correction and reversal checks.

The guest selects the mode from the menu because `TISSelectInputSource` in a separate process could
report success and leave the first W in the field as `w` even when the selected mode was RU.

A separate macOS job enables automatic switching in Safari. After `ghbdtn` and Space, the driver
checks for `привет ` and RU. After `цщкдв` and Space it checks for `world ` and EN. The same W key
must produce `ц` after the first switch and `w` after the second. The local page and Accessibility
check the text and caret independently. Losing focus during either switch fails the test.

On Windows the driver uses Tab to move to the second RichEdit field, corrects a word there and
returns with Shift+Tab. The inspector checks both fields and the caret in the active field.

The same letters before Space can give different results. In TextEdit and Safari the test uses
`ghbdtn` (`привет`). In RichEdit it uses `cgbcjr` (`список`).

1. Convert the word manually with Control+Option+K on macOS or Ctrl+Alt+K on Windows. Reverse it
   with the corresponding Z command. Space must leave the word as typed.
1. Repeat the penultimate letter instead of typing the last one. Press Backspace and type the right
   letter. Space must correct the word. Escape must restore the original with one trailing space. A
   subsequent reversal must leave the field unchanged.
1. Type the first three letters, move to another field and correct a full word there. Return to the
   first field and finish the word. It must stay literal. Type it again without interruption and
   check that it converts. This tests application changes between Safari and TextEdit and Tab and
   Shift+Tab between RichEdit fields.

The manual-switching macOS job and Windows then run the same 2 rounds in the open documents. The
driver varies the order of the edits, the active field, the letters for manual conversion, the
length and position of the typo, where focus interrupts a word and where the driver inserts a letter
inside `hello` with the arrow keys. Each run covers reversal before and after Space, both Escape and
the Z command after automatic correction, and Backspace both down to an empty mark and down to a
nonempty prefix. A separate Rust model computes the expected suffixes without calling Keyrill. The
driver checks the document and caret at each of the 52 to 60 steps. Both fields must still correct
`cgbcjr` at the end of each round.

The same histories run against Keyrill's word session with the embedded model and 2 empty
vocabularies. This test uses 2 in-memory UTF-16 documents. It checks who handles each key, including
a letter typed in the middle of a word, where taking ownership could leave the same text. It checks
both documents and carets at each step. The default test suite runs the first 512 seeds. The
`verify` jobs on macOS, Windows x64 and Linux run all 65,536. To repeat the full check locally, run
`cargo test --locked --release -p keyrill-core --test desktop_history -- --include-ignored --nocapture`.

To reproduce a failure, find `history_seed` and the first failing zero-based step in the job log.
Re-running the same workflow run keeps its seed. For a new run on `main`, enter that number (0 to
65535\) in **Run workflow**. Leaving it blank uses the run ID modulo 65536. To inspect the synthetic
inputs and expected suffixes at the same revision without sending any keys, run
`rustc --edition=2024 tools/desktop/plan.rs -o target/plan` after building, then `target/plan 42`
with the recorded seed. Fields 0 and 1 are TextEdit and Safari, or the first and second RichEdit
controls. Lowercase letters are physical keys. `@` changes focus, `_` is Space, `-` is Backspace,
`<` and `>` are the arrows, `K` converts, `Z` reverses and `E` is Escape.

The Windows test checks literal input in RichEdit before installing Keyrill. The proof editor's
embedded manifest resolves the service to `KeyrillTsf.dll` next to the executable. After
registration, the smoke test checks that activation fails without the adjacent DLL and succeeds with
it. The driver checks the loaded module path and compares the file hash with the x64 package before
testing correction and reversal. A runner without a supported Notepad package reports that case as
untested. A successful RichEdit run does not establish Notepad compatibility.

#### Local virtual machines

Use dedicated hosts with trusted builds for the commands below. Each command creates a new guest,
enables automatic correction, disables automatic source switching and selects Keyrill English. A
failed setup or an unsupported application fails the run. No test changes the input method on the
host.

#### macOS

Run `./tools/verify macos-desktop` with the same prerequisites as `macos-focus`. You can supply a
trusted app ZIP as the second argument. The guest must already allow Accessibility and event posting
and show the input menu in the menu bar. The test types `ghbdtn` and Space in TextEdit and the local
Safari text area. It checks for `привет` followed by one space, presses Control+Option+Z and checks
for the original word and space. Each check includes the complete field and the collapsed UTF-16
selection at its end.

#### Windows

1. On a Windows x64 Hyper-V host, install the build tools and the `i686-pc-windows-msvc` Rust
   target. Use an account with Hyper-V access. Allow local PowerShell scripts on the host and in the
   guest.
1. Prepare a clean, powered-off generation 2 Windows x64 VHDX without a TPM requirement, BitLocker
   or personal data. Enable PowerShell Direct and automatic sign-in for a dedicated local
   administrator. Load US and Russian layouts, use one input method across windows and close all
   first-run dialogs. Install x64 Notepad 11.2607.14.0 or 11.2609.11.0. The field contract excludes
   other versions.
1. Set `KEYRILL_VHDX` to the absolute disk path. As the runner account, save the guest credential
   outside the checkout with `Get-Credential | Export-Clixml -Path $env:KEYRILL_GUEST_CREDENTIAL`
   after setting that variable to a private absolute file path. Use a unique guest password.
1. From Git Bash run `./tools/verify windows-desktop`. From Windows PowerShell run
   `./tools/desktop/windows.ps1`.

The host builds and verifies the two-architecture package. Setup runs elevated only in a networkless
guest with a differencing disk. The interactive test uses a limited token. It checks the model in
the x64 proof editor, types `cgbcjr` and Space, checks for `список` and a space and reverses the
correction with Ctrl+Alt+Z. The inspector checks both documents and the end caret in A. The test
repeats the edit and reversal in Notepad. The host removes the guest and its child disk on exit.

#### Continuous integration

Daily runs vary the delay between keys from 5 to 100 ms. Set `KEYRILL_TIMING_SEED` to the logged
value to replay the requested delays. The default of zero selects a fixed 50 ms delay. Actual event
delivery depends on the guest scheduler.

Ordinary CI checks the drivers without starting guests. Restrict dedicated runner groups to the
reviewed Desktop workflow on main before enabling them. Use labels `keyrill-macos` and
`keyrill-windows`. Setting the repository variable `KEYRILL_DESKTOP` to `enabled` opts into runs on
main pushes, manual dispatch on main and daily runs at 04:17 UTC. The logs identify the candidate
and test stages. Generated input does not satisfy physical acceptance.

## Regression schedules

[`regressions.json`](regressions.json) lists sixteen schedules (R01–R16) any adapter has to answer.
R01–R04 are negative controls for the rejected transports: a test passes by showing the damage in
the rejected mechanism or by refusing the schedule, never by reproducing the unsafe edit. The rest
cover reentrant invalidation, foreign marks on reused proxies, caret disagreement, empty
composition, manual boundaries, rapid continuation, focus reuse, source selection versus delivery,
dictionary reload, key disposition, TSF grants, and secure fields and shutdown. Use deterministic
barriers and callbacks, not shorter sleeps.

## Invariants and evidence

Each [safety invariant](../ARCHITECTURE.md#safety-invariants) guards against one hazard. The table
ties it to the regression schedules above, the tests that would catch a violation today, the
strongest evidence obtained so far and what is still missing. *Controlled* means the native tests'
scripted IMK clients with whole-document oracles; *physical* means the maintainer typing in a real
application, as recorded under [Status](#status). The compatibility backend gives up S1, S4 and S6
by design ([ADR 006](adr/006-compatibility-backend.md)); its `compatibility_*` tests record that,
and it has no physical result yet.

| ID | Hazard | Schedules | Tests | Strongest evidence | Open gap |
| -- | -- | -- | -- | -- | -- |
| S1 | A correction deletes, doubles or reorders text outside the word | R03, R08, R10, R13 | `model_whole_document_en`, `model_whole_document_ru`, `empty_composition`, `reenter_*`, `throw_*`; session property tests | Physical, v0.1.0: TextEdit, Safari, Firefox | Nothing physical after v0.1.0; rapid typing across a boundary (V06) and two fields (V08) not recorded; Safari's fixture once came out one unit short |
| S2 | Keyrill edits a mark it doesn't own: another input method's, a reused proxy's, or one a focus change left behind | R06, R07, R11 | `foreign_mark`, `foreign_mark_after_context`, `moved_caret`, `caret_moved_after_context`, `client_change` | Controlled | A foreign mark in a reused client (V09) not run physically |
| S3 | A write lands after a callback moved focus or changed the generation mid-call | R05, R15 | `reenter_*`, `throw_*`, `owner_release_during_callback`, `secure_input_during_client_calls`; [exercise 9](learn/exercises.md) | Controlled, also under ASan and UBSan | Nested commands and source changes during a request (V10) not run physically; Windows (R15) has no adapter |
| S4 | A key is lost, doubled, sent elsewhere or reordered | R10, R14 | `unknown_finish_then_letter`, `unknown_finish_then_shortcut`, `unknown_escape_consumed`, `ignored_write`, `readback_commit_after_failed_check` | Controlled; ordinary typing physically at v0.1.0 | Navigation, shortcuts, Tab and Enter (V12) not recorded physically |
| S5 | An API's success return is taken as a document edit | R07, R12 | `ignored_write`, `finish_altered_text`, `lifecycle_commit_unreadable_text`, `typed_finish_unreadable_text`; the C ABI smoke test; [exercise 8](learn/exercises.md) | Controlled | A physical test shows only the result, so this stays a controlled-test property |
| S6 | Committed text is rewritten on the composition path | R01–R04 | No code path exists; R01 to R04 are the negative controls for the rejected transports | Source review | None while those transports stay absent |
| S7 | A late reversal edits a word Keyrill no longer owns | R09 | `manual_reversal_expiry`, `escape_restores_original`, `kept_mark_across_mode_change`, `model_reversal_dictionary_change`, `runtime_reload_whole_document_and_receipt` | Physical, v0.1.0: Control+Option+Z in all three applications | Reversal after continued typing (V05) not recorded physically |
| S8 | Typed text reaches disk, a log or the network | R16 | `input_status`, `controller_status_line`; error messages carry no user data; there is no network code | Source review and controlled | A crash dump can still hold text; compatibility mode holds typing in memory while Secure Input is off |
| S9 | A native or FFI object is used after it is freed, or across a panic | None | Miri, fuzzing, the C ABI smoke test, ASan and UBSan runs of the native tests, `owner_release_during_callback` | Sanitizers and Miri | Quitting the application and server termination (V13) not recorded physically |
| S10 | A refusal changes the document or switches transport silently | R16 | `secure_input`, `unlisted_client`, `controller_secure_input_before_characters`, `lifecycle_interruption_status`, `compatibility_refusal_interruption_secure` | Controlled | Read-only, password and custom controls (V14) not run physically |

## Physical scenarios

Observe whole synthetic documents or fields, prefix and suffix, and the UTF-16 caret; for two-field
cases observe both. Native readback is the client's view: prefer an independent oracle such as a
saved file or the browser fixture. Classify each result as passed, failed, unsupported, untested or
setup-blocked. A permission or activation problem with no keys typed is not a correction failure,
and input that never reached Rust is not an abstention.

| ID | Scenario | Expected |
| -- | -- | -- |
| V01 | EN mode: `ghbdtn Space hello Space ghbdtn Space` | `привет hello привет `, caret after the last Space; repeat without restarting |
| V02 | RU mode: `руддщ Space цщкдв Space` | `hello world ` |
| V03 | `Ghbdtn`, all-caps, acronyms, identifiers, URLs | Title case converted; the rest unchanged |
| V04 | Manual before Space and right after the boundary | Deterministic conversion; inference never undoes it |
| V05 | Reversal before and after Space, then keep typing | Exact original restored; no re-correction at that boundary |
| V06 | Rapid typing straight through a boundary, repeated | No lost, duplicated or reordered characters |
| V07 | Backspace inside a word and to empty, then type | Only owned units removed |
| V08 | Half a word in field A, click B, correct in B, return to A | Both fields intact; nothing carried across |
| V09 | Foreign mark in a reused client; caret and mark disagree | Refusal, no new writes |
| V10 | Generation change inside a query, nested commands, source switch | No stale follow-on effect or revived receipt |
| V11 | Clamped or ignored range, partial write, delayed readback, exception | Unknown result; no rollback or replay |
| V12 | Navigation, selection, punctuation, Tab, Enter, shortcuts | Host action happens once; no trigger, no stale receipt |
| V13 | Escape, host cancel, app quit, server quit, source away and back | Documents stable; lifetimes drained |
| V14 | Read-only, password, custom, code, terminal, remote controls | No prohibited read or write; input not swallowed |
| V15 | Emoji, non-BMP, combining marks, multi-line text | Preserved exactly |
| V16 | Dictionary edit, Learn Spelling and Unlearn, atomic save, symlink, missing, invalid, oversized, restore | Last good data kept; manual conversion unaffected |
| V17 | Fresh install, enable, select, restart, log out and in | Actual typing works, not just registration |
| V18 | Windows: denied lock, async grant, null composition, terminated context | Correct key disposition; no stale edit |

For each application record the OS and app versions, control type, backend, automatic and manual
correction, reversal, native Undo, source switching, focus behavior and failures. Start with
TextEdit, Safari and Firefox text areas, then a contenteditable editor, a native text field, an
Electron app and an office editor. Treat IDEs, terminals and remote sessions as exclusion and
manual-availability checks first.

### Browser fixture

`browser-fixture.html` is a standalone page with one textarea holding fixed prefix and suffix text
(including a surrogate pair), with spellcheck, autocorrect and autocomplete off. Its four scenarios
(EN automatic, manual, reversal, RU automatic) record ordered full-field checkpoints, composition
events and the final UTF-16 caret, and give a pass or fail verdict. The report holds flags,
positions and counts, never text. It can't prove which input method produced the input.
`./tools/verify browser-fixture` checks the oracle itself, not a browser.

### Performance targets

Targets for a release build on Apple Silicon, to measure rather than assume: pure inference p99
under 1 ms for the longest eligible word; Space to verified visible update p95 under 20 ms and p99
under 50 ms over at least 1,000 boundaries per control; idle under 0.5% of one core over five
minutes with dictionary monitoring; RSS under 100 MiB; ready in under a second. None has been
measured end to end yet.

## Status

CI runs on each change: the default check on macOS, Windows and Linux, the sanitizers, audit,
coverage, Miri, fuzzing and evaluation on macOS, and the Markdown check and the site build on Linux.
The Linux job also runs the browser fixture's self-check (`./tools/verify browser-fixture`). The run
page has the results and the line-level coverage report, so this page doesn't repeat numbers that go
stale.

Physical results, for the build that produced them: on the v0.1.0 source the maintainer typed by
hand with the model policy in TextEdit, in a Safari text field and address bar, and in a Firefox
text area. Automatic correction, Control+Option+K, Control+Option+Z and the mode switch after a
correction behaved as expected in all three. Nothing since has a physical result: the default paths
computed in Rust, the Learn Spelling list and the input menu's status line. Known open questions, to
check first:

- The Learn Spelling list lives in Apple's spell-service group container; whether the input method's
  read raises an "access data from other apps" prompt is unknown.
- VoiceOver uses Control+Option as its modifier, so Control+Option+K is also VoiceOver's Keyboard
  Help; which one receives the key with VoiceOver on is untested.
- Safari: in the browser fixture, manual conversion and reversal once left the field one UTF-16 unit
  short, consistent with a missing trailing Space. The hand run didn't show it, but the fixture
  hasn't been rerun.
- ChatGPT desktop gets no automatic correction; the cause is unknown.
- Compatibility: repeated corrections in Notes, terminal behavior, live source switching and
  permission retention across updates.

When reporting a problem from real use, include the application and version, the backend, the input
menu's first line, its "Last word left alone" row and dictionary state, and a synthetic reproduction
(what you typed and what you got). Don't paste private text.
