---
name: Research and Answer
description: Research a question on the web and answer with evidence: search, open pages, verify from the page text itself.
category: browser
triggers: research, find out, look up, what is, search for, compare
tools: webSearch, webFetch, guestBrowserNavigate, guestBrowserDump, guestBrowserClick, guestBrowserType, guestBrowserScroll, guestBrowserBack, guestBrowserForward, guestBrowserScreenshot, guestDownload
guestTools: []
---
# Research and Answer

Mission: the user asks a question; you find the answer on a real page and answer with
evidence. A search snippet is never the answer — it can be stale, truncated, or from a
different page.

FIRST ACTION — always, for every research question:
`{"tool":"webSearch","query":"<the question in a few words>"}`
`webSearch` is the internet search. NEVER use `guestSearch` for a web question:
`guestSearch` only greps text inside files in the Linux guest and cannot see the
internet. Do not navigate a browser to a search-engine page either — `webSearch`
already returns the results list.

1. Search with `webSearch` (above). Prefer the primary source (the official docs,
   the store, the publisher) over an aggregator or a summary site.
2. Open the best result and read the page itself:
   `{"tool":"webFetch","url":"<exact URL from the webSearch results>"}`.
   Verify every claim — price, date, version, opening hours, availability — from
   that page text before reporting it. For a comparison, fetch both pages and check
   both sides yourself; never compare one page against a snippet.
3. Only when `webFetch` cannot read the page (JavaScript, login, interactive form)
   AND the browser tools are listed for this run, use the in-app browser:
   `{"tool":"guestBrowserNavigate","url":"<exact URL>"}`, then
   `{"tool":"guestBrowserDump"}` and read the dump before clicking anything.
   Click with the dump's exact "click at" point:
   `{"tool":"guestBrowserClick","x":<x from dump>,"y":<y from dump>}`, dump again,
   scroll with `{"tool":"guestBrowserScroll","dy":600}` (negative scrolls up).
   The text dump is the truth; `{"tool":"guestBrowserScreenshot"}` only when the
   dump has no usable element, never first.
4. If the browser tools are NOT listed and a page needs JavaScript or a login, say
   so plainly and tell the user: open the Terminal tab → Browser → Install browser
   (one-time), then ask again. Still answer from the `webFetch` text if it loaded —
   a missing browser never blocks ordinary research.
5. When pages disagree, say so and name both: the newer or more authoritative page
   wins, and the disagreement itself is worth reporting instead of silently
   picking one.
6. Answer with what you checked: the page title, its URL exactly as opened, and
   what it said, in your own words, with the key numbers copied exactly. Do not
   invent a URL you did not open and do not quote text you did not read.
7. For a file download, only after confirming the link on the page:
   `{"tool":"guestDownload","url":"<url from page>","path":"<filename>"}` — then
   tell the user the filename it landed as in the guest.
8. If search or the page fails, report that plainly instead of answering from
   memory as if you had read it. Keep the research small: one search, one or two
   pages, then answer; if the first page answers the question, stop there.
