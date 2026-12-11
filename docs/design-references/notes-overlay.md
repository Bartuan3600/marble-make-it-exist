# Desktop overlays, ambient assistants and launchers: UI references

Folder: /private/tmp/claude-501/s/535745375764/scratchpad/refs/overlay/
Captured 2026-12-11 from official product pages, help docs and one research blog. Most product imagery is the vendor's own demo art or animation, so it is staged rather than taken from live use.

---

## 1. Cluely: glass overlay over the meeting window, opened with a hotkey
- URL: https://cluely.com/
- Images: `cluely-glass-overlay.png`, `cluely-listen-bar-and-hotkey-assist.png`
- What it does: A dark, translucent panel floats over the video call window near the top of the screen. It has an "Ask a follow-up about the meeting" input, preset prompt chips (for example "Give me a question to ask them" and "Answer their question"), and an answer area that shows "Thinking..." and then plain text. A slim bar shows that it is recording (timer, pause/stop, History). The page says you press Cmd/Ctrl+Enter to get help "in the moment", and the panel footer shows a "New Chat ⌘R" shortcut. I did not see a dismiss gesture on the page.
- What to steal: One thin floating bar that stays out of the way while it listens, then grows into a panel when the user presses a hotkey. The panel offers one-tap preset intents instead of a blank prompt. This fits **mode 1** (inline suggestion) and **mode 2** (offer to take over), with our intent chips being "Draft reminder" and "Schedule follow-up". Keep the visual language: small, dark glass, top of screen, keyboard hints printed on the panel.
- Trust/privacy concerns: Cluely sells itself as "undetectable" and hidden from screen share. That is the opposite of what we want. Our overlay should always be visible, say what it is reading, and never hide from the user or anyone else.

## 2. Highlight AI: "Drafts ready for you" panel and a draft review card
- URL: https://highlightai.com/
- Images: `highlight-drafts-ready-panel.png`, `highlight-ready-for-you-draft-review.png`
- What it does: After a meeting, a small floating window lists "Drafts ready for you": a GTM doc, a Slack message and a scorecard. Each has its app icon. Below the list are a summary and the transcript. A second card, "Ready for you", shows one drafted follow-up email with its source ("Drafted from Hiring Manager Interview · 1m ago"), the To and Subject fields, and the body. It has **Edit / Discard / Send** buttons and an "Ask Highlight to change something..." input. The page describes this as "Review follow-ups, reminders, and next steps drafted from the right context, without the step of asking or prompting". The trigger is the end of a meeting, not a user request.
- What to steal: This is close to our **mode 6** review inbox and **mode 4** event trigger. Each finished item shows where it came from and how old it is, offers three clear choices (Edit / Discard / Send), and has a one-line box for corrections. Our payment-reminder draft should look like this: "Drafted from customer reply (ACME, 2 min ago)" with Tab = Send, Esc = Discard and E = Edit.
- Trust/privacy concerns: The product watches meetings and screens. The site says users choose what it can see; I did not check that claim. Always show the source of each draft so the user can check it.

## 3. Raycast: command bar that hands off to AI with Tab, plus folded action steps
- URL: https://www.raycast.com/core-features/ai
- Images: `raycast-launcher-tab-to-quick-ai.jpg`, `raycast-quick-ai-done-result.png`, `raycast-ai-collapsed-action-steps.png`
- What it does: In the launcher, the user types "Setup a c..." and the top fallback row becomes "Quick AI · Setup a c". The search field shows a "Quick AI ⇥" (Tab) hint on the right, and the footer shows "Open Command ↵" and "Actions ⌘K". After the request is sent, the same window becomes a compact chat. It shows a folded step row ("Scheduled call with Tom 3", with the number of sub-steps), then a one-line result ("Done — I've scheduled a 30-minute call with Tom for tomorrow at 10:00 AM and sent him a calendar invite."). The full AI window folds tool work the same way: "Checked new bugs in Linear 3", "Edited 2 files and verified the fix 4", "Pushed the fix and created a PR 3".
- What to steal: (a) **Tab as the key that hands work to the AI**, shown as a printed key hint next to the input. This matches our Tab-to-accept rule exactly (**mode 1**). (b) A **folded step summary with a step count** and a one-sentence "Done —" result. This is a good format for the takeover progress and completion state (**mode 2**) and for review-inbox rows (**mode 6**).
- Trust/privacy concerns: The demo agent sends a calendar invite without a visible confirmation step. For back-office actions that go out to customers, we should stop before sending.

## 4. ChatGPT for macOS (Classic): "Work with Apps" companion window
- URL: https://help.openai.com/en/articles/10119604-work-with-apps-on-macos
- Images: `chatgpt-companion-window-review-apply.png`, `chatgpt-looked-at-app-context-disclosure.png`
- What it does: Option+Space (or the menu-bar icon) opens a chat bar. A companion window floats next to the target app (Xcode in the screenshot). A chip above the input names the file it is attached to ("Planet.swift ×"), and the chip can be removed. Answers start with "Looked at Xcode · Focused on selected lines", and hovering it shows exactly what was read (app, file, "Focused on lines 25-33"). Proposed edits appear as a diff card with **Review** and **Apply** buttons. The help text says that if no banner is shown, no app content is sent.
- What to steal: (a) **Context disclosure**: a removable chip showing what the agent is reading, plus a "Looked at X" line. This builds trust cheaply and fits every mode. (b) **Preview, then Apply**. Before a takeover (**mode 2**), show a mini diff of what will be typed or changed, and let Tab = Apply.
- Trust/privacy concerns: The help page says app content becomes part of chat history. Our product should state plainly what is stored and for how long.

## 5. Google Research "Sensible Agent": proactive yes/no prompt answered with a small gesture
- URL: https://research.google/blog/sensible-agent-a-framework-for-unobtrusive-interaction-with-proactive-ar-agents/
- Image: `sensible-agent-binary-choice-prompt.png`
- What it does: This is a research prototype for AR glasses. The figure has three panels: (1) context detection (a person reading a menu), (2) a small dark card, "Would you like me to recommend you a dish?", with only ✓ and ✕, and (3) the user accepts with a thumbs-up. Per the blog, the model picks what to suggest, the query format (multi-choice, binary or icon) and the output channel (audio, visual or both), and it turns on the least intrusive way to answer (head nod, gesture, gaze, voice). Their user study (10 participants) reports lower perceived intrusiveness than a voice-command baseline.
- What to steal: The suggestion should be **a binary question about one action**, not an open chat. "Send payment reminder to ACME? Tab ✓ · Esc ✕" is the desktop version of ✓/✕ with a thumbs-up. The agent should also pick how loud to be (a quiet dot versus a full card) depending on whether the user is busy. This fits **modes 1, 2 and 4**. It gives us a research citation for the "timing" criterion.
- Trust/privacy concerns: The prototype senses continuously with a camera and microphone. The blog does not cover data handling.

## 6. Alcove: notch / Dynamic Island for the Mac (ambient status)
- URL: https://tryalcove.com/
- Image: `alcove-notch-compact-live-activity.png`
- What it does: A black pill sits in the Mac notch. In its compact state it shows a live activity (album art on the left, a sound-level indicator on the right). The page lists "Fluid transitions", "Instant Notifications", "Live Activities", "Swipe gestures" and "Customizable HUDs". In the web demo I could not get the notch to expand; clicking or hovering only showed the compact state, so I have not seen the expanded UI.
- What to steal: A **tiny ambient status in a fixed, known place** that shows the agent is working without taking focus. This suits **mode 6** (batch in background: "3 drafts ready") and the running state of **mode 2**. Icon on the left, live progress on the right, expand on hover.
- Trust/privacy concerns: None specific. It is a good spot for an always-visible "agent is active" indicator, which itself builds trust.

## 7. Windows Click to Do: screen-wide overlay with actions based on content type
- URL: https://support.microsoft.com/en-us/windows/click-to-do-do-more-with-what-s-on-your-screen-6848b7d5-7fb0-4c43-b08a-443d6d3f5955
- Image: `windows-click-to-do-screen-overlay-actions.png`
- What it does: Win+click or Win+Q freezes the screen under a glowing colored border. A small floating toolbar at top center has mode icons and a ✕. Detected text and image regions are highlighted. Selecting text opens a menu with an "Ask Copilot" input, suggested prompt chips ("Find similar artwork", "Compare with similar artists") and actions (Copy, Open with, Search the web, Summarize, Create a bulleted list, Rewrite, Draft with Copilot in Word). The available actions depend on the content type; for an email address, for example, you get Send email, Teams message or Schedule meeting. The docs say analysis runs locally, starts only when the user enters Click to Do, ends on exit, and sends content out only if the user picks an action such as web search. While it is active, the cursor turns blue and white.
- What to steal: (a) A **glowing screen border plus a changed cursor** to signal "agent is looking/acting now". We could use the same signal during takeover (**mode 2**) so the user always knows when the agent has control. (b) **Actions chosen by what was detected**: a customer reply could offer "Draft reminder / Schedule follow-up" (**modes 1 and 4**). (c) The privacy wording ("starts only when you engage, local, shared only when you act") is a good model for our own copy.
- Trust/privacy concerns: This is the best example in this set of clear, bounded screen analysis. Copy the wording.

## 8. Microsoft Copilot Vision with Highlights: sharing pill with Stop
- URL: https://blogs.windows.com/windowsexperience/2025/06/12/copilot-vision-on-windows-with-highlights-now-available-in-us/
- Image: `copilot-vision-sharing-pill-stop.png` (this is the blog's illustrated hero image, not a raw screenshot)
- What it does: A floating pill says "Sharing Designer" and has a **Stop** button, plus controls for close, mic, Vision (glasses icon) and settings. Floating chips ("Edit", "Create with AI") point at the shared app. Per the blog, Highlights shows "where to click and what to do" when you ask "show me how". A related Insider post (seen only in search results, not opened) says a glow surrounds the app being shared.
- What to steal: A **pill that names the app being shared and has a one-click Stop** should stay on screen during any takeover (**mode 2**), with Esc mapped to Stop. It also supports a "show me first" choice before "do it for me".
- Trust/privacy concerns: The user always sees which app is being shared and can stop it. This is a good pattern to copy.

## 9. Clicky / HeyClicky: AI buddy that follows the cursor and draws on screen
- URLs: https://github.com/farzaa/clicky (README demo GIF) and https://www.heyclicky.com/ (feature video)
- Images: `clicky-cursor-buddy-pointer.png` (low-res GIF frame), `heyclicky-dashed-highlight-target.png`, `heyclicky-drawn-arrow-pointer.png`
- What it does: Clicky puts a small blue triangle "buddy" next to the system cursor. The README describes it as an AI teacher that sees your screen, talks to you and points at things. In the HeyClicky video (FL Studio), the user's voice request appears as a chat bubble ("heyclicky, help me make music on flstudio" → "on it!"). The buddy then draws a **dashed orange box around the target** (Loops / DL Breaker) and **an arrow to the next target** (Track 1). Per the README, it needs Accessibility, Screen Recording and Screen Content permissions and uses push-to-talk. How it is dismissed is not shown on the pages I saw.
- What to steal: A **second cursor or ghost pointer for the agent**, separate from the user's cursor, with dashed outlines on the element it is about to click. For takeover (**mode 2**) this shows "what I'm about to click" before the click happens. The user can see what is happening, and it is useful for a judged demo of "real computer use".
- Trust/privacy concerns: It captures the whole screen and the microphone. The README routes calls through a proxy to third-party speech and LLM services. Make sure the agent's cursor is clearly different from the user's, so nobody mistakes who is clicking.

---

## Top 3 takeaways for our design
1. **Make the accept and dismiss keys visible and keep the question binary.** Raycast prints "Quick AI ⇥" in the field, Sensible Agent asks one ✓/✕ question, and Highlight offers Edit / Discard / Send. Our suggestion should be a one-line card such as "Send payment reminder to ACME? ⇥ Accept · Esc Dismiss", anchored near the field or in a top-center glass bar. It should be small, dark and translucent like Cluely, but never hidden.
2. **Always show what the agent sees and when it is in control.** Copy ChatGPT's removable "Looked at ..." context chip, Copilot Vision's "Sharing <app> · Stop" pill, Click to Do's screen glow and changed cursor, and Clicky's separate agent cursor with dashed target boxes. During takeover (mode 2), show a ghost cursor and the next-click outline, and map Esc to Stop.
3. **Report background work quietly, then review it in batches.** Use a notch or menu-bar status (Alcove-style: "3 drafts ready") for modes 4 and 6. Each item opens as a Highlight-style card with its source and age ("Drafted from customer reply · 2m ago") and a Raycast-style folded step log ("Read reply → drafted reminder (3 steps)"). Nothing goes out to a customer without an explicit Send.

Notes on certainty: The Copilot Vision image is a marketing illustration. The glow-around-shared-app detail comes from a search summary of an Insider post that I did not open. The expanded Alcove notch was not observable. The Clicky GIF frame is low resolution.
