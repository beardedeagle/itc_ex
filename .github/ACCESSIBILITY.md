# Accessibility

My goal is for the README, guides, generated ExDoc pages and examples to
meet [WCAG 2.2 Level AA](https://www.w3.org/TR/WCAG22/). I haven't completed
a conformance audit. You should also be able to run the checks and read
the output with assistive technology.

## Report a barrier

Use the [accessibility report form][form] or email me at
<randy@heroictek.com> if you'd prefer to report it privately.

Please tell me what you were trying to do and what got in the way. A
link to the page, the command you ran or a suggestion for a fix helps if
you have one. You don't need to send a recording, share a diagnosis or
describe your equipment.

I prioritize reports based on how the problem affects you.

* **Critical** means you can't finish the task and there's no workaround.
* **Serious** means you can finish it, but the workaround is difficult.
* **Moderate** means something slows you down or causes confusion.
* **Minor** means a small change would make the task easier.

I'll reply where you reported the issue, share any workarounds I know of
and explain how I tested the fix. If the problem is with GitHub or the
HexDocs viewer, I can send you the Markdown and help report the issue
upstream without sharing your private details.

## Reviewing changes

* Write links that make sense on their own. Keep headings in order, use
  lists where appropriate and give tables headers. Include alt text for
  images and explain any information in colors, symbols or diagrams.
* Make sure you can copy the examples and see the expected output. Check
  that you can tell what failed in the terminal and how to fix it without
  relying on color.
* Run `just docs-check` to check Markdown, links and basic HTML structure.
  You'll still need to check that the examples make sense and the controls
  work.
* Open the generated page in `doc/`. Use only the keyboard to follow links
  and search. Check tab order, visible focus and zoom. Try navigating by
  heading and reading the examples and tables with VoiceOver or NVDA.
  Mention what you checked and anything you couldn't test in the pull
  request.

[form]: https://github.com/beardedeagle/itc_ex/issues/new?template=accessibility.yml
