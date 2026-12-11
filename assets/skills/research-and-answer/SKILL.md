---
name: Research and Answer
description: Research a question on the web and answer with evidence: search, open pages, verify from the page text itself.
category: browser
triggers: research, find out, look up, what is, search for, compare
tools: guestBrowserNavigate, guestBrowserDump, guestBrowserClick, guestBrowserType, guestBrowserScroll, guestBrowserBack, guestBrowserForward, guestBrowserScreenshot, guestDownload, guestShell, guestWrite
guestTools: curl, python3
---
# Research and Answer

Mission: the user asks a question; you find the answer on a real page and answer with
evidence. A search snippet is never the answer — it can be stale, truncated, or from a
different page. Note: `guestSearch` searches files inside the guest, NOT the web — web
research runs through the browser tools and curl below.

1. Search by navigating to a results page:
   `{"tool":"guestBrowserNavigate","url":"https://html.duckduckgo.com/html/?q=<url-encoded question>"}`. Then read the results: `{"tool":"guestBrowserDump"}`. Prefer the
   primary source (the official docs, the store, the publisher) over an aggregator or a
   summary site.
2. Open the best result by clicking its exact "click at" point from the dump:
   `{"tool":"guestBrowserClick","x":<x from dump>,"y":<y from dump>}`. Then
   `{"tool":"guestBrowserDump"}` again and read the page text before clicking anything
   else. The text dump is the truth; `{"tool":"guestBrowserScreenshot"}` only when the
   dump has no usable element, never first.
3. Read more of the page with `{"tool":"guestBrowserScroll","dy":600}` (negative dy
   scrolls up), then dump again. For a form field you have seen in the dump, click it
   first, then `{"tool":"guestBrowserType","text":"<text>"}`. Retrace with
   `{"tool":"guestBrowserBack"}` / `{"tool":"guestBrowserForward"}`.
4. For raw page text without the browser, fetch it in the guest:
   `{"tool":"guestShell","command":"curl -L -s --max-time 30 '<url>' -o page.html && wc -c page.html","timeout":40}`. If curl fails on an HTTPS certificate, run `apt-get update && apt-get install -y ca-certificates` via guestShell and retry once. Strip
   the HTML to text with this helper — write it once, reuse it:
   `{"tool":"guestWrite","path":"page_text.py","content":"<the script below>"}` then
   `{"tool":"guestShell","command":"python3 page_text.py page.html | head -n 200","timeout":30}`.
   ```python
   import re, sys
   html = open(sys.argv[1], encoding='utf-8', errors='ignore').read()
   text = re.sub(r'<(script|style)[^>]*>.*?</\1>', ' ', html, flags=re.S | re.I)
   print(re.sub(r'\s+', ' ', re.sub(r'<[^>]+>', ' ', text)).strip())
   ```
5. Verify every claim from the opened page's own text — price, date, version, opening
   hours, availability — before reporting it. For a comparison, open both pages (steps
   1–3 twice) and check both sides yourself; never compare one page against a snippet.
6. When pages disagree, say so and name both: the newer or more authoritative page wins,
   and the disagreement itself is worth reporting instead of silently picking one.
7. Answer with what you checked: the page title, its URL exactly as opened, and what it
   said, in your own words, with the key numbers copied exactly. Do not invent a URL you
   did not open and do not quote text you did not read.
8. For a file download, only after confirming the link in the dump:
   `{"tool":"guestDownload","url":"<url from dump>","path":"<filename>"}` — then tell
   the user the filename it landed as in the guest.
9. If a page will not load, fails to dump, or needs a login, report that plainly instead
   of answering from memory as if you had read it. Keep the research small: one search,
   one or two pages, then answer; if the first page answers the question, stop there.
