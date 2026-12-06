---
title: "Walls do not prevent silent copies of law; provenance can expose them"
status: draft
date: 2026-12-06
facet: political-economy
words: 4170
license: CC-BY-NC-4.0
sources_checked: "figures and quoted strings checked 2026-12-06; no full citation pass"
---

**STATUS 2026-12-06: DRAFT — written by Claude at Meng's direction, pending Meng's review. Not yet read by Meng. The persona critique and the live fact-check that `blog/STYLE.md` §7 asks for have not been run.
Two claim checks by a separate Claude instance have been run against our own request log, records and notes and against the sources named below, and their findings are fixed; they are not that fact-check.
Not read at all: the Knesset's own 2018 announcement, the electronic Gazette, and the Courts' page on authentic court orders. The measurements were made on 2026-12-06 and are dated where they appear, and the Sources list says how far each source was read. This is a candidate, so it lives in `blog/candidates/`.**

# Walls do not prevent silent copies of law; provenance can expose them

_Epistemic status: an argument with measurements behind it, not a study. Each measurement is one site, a few Acts or a few nights of requests, and says so where it appears. The danger in the third section is a forecast, and is labeled as one._

**TL;DR:** A website that turns away software cannot stop copies of its text from existing, and some of those copies are silently incomplete or silently out of date.
A copy that is silent about what it is can do more harm than no copy, so the remedy belongs at the source: dated, versioned, hash-checked publication, and a machine door for clients that name themselves.

At 3:05 on the morning of 4 December 2026, a Python script on one connection in Singapore asked Singapore Statutes Online (SSO), the Attorney-General's Chambers (AGC) website that publishes the Acts of Singapore, for a file called `robots.txt`.
That is an hour the site's terms of use allow for automated extraction, and `robots.txt` is the file whose only job is to tell a crawler what it may do.[^1]
The script gave its name in the usual place, `LegaleseCommonsCrawler/0.1`, with the address of our repository after it.
The reply was a 403, an error page of 919 bytes that says "Request blocked."

SSO's `robots.txt` is three lines long and says that everything is open except the search page, with a pause of six seconds between requests.
A desktop browser on the same connection, driven by an assistant, showed us it (we did not capture the status code), and a phone browser did too, on a network we did not record.
`curl`, the command-line fetcher, was refused in the same way under its own default name, so the refusal was not about ours.
When we wrote the name in the conventional form, `Mozilla/5.0 (compatible; our-name; +our-address)`, the Act page came back (the Currency Act 1967, 157,502 bytes), but `robots.txt` did not.
It came back with status 202 and a header reading `x-amzn-waf-action: challenge`, wrapped around a page that asks a browser to run a script to prove that it is not a robot.
A crawler that follows the rules and reads `robots.txt` first therefore cannot read `robots.txt`.

We did not stop there, and we should say what we did next.
In all we sent sixteen requests, on the mornings of 4, 5 and 6 December, one at a time and inside the window, with no cookies.
Our crawler sent the first two, and we ran the other fourteen by hand, one at a time.
After the first challenge we made ten more, changing the User-Agent text or one header at a time (the plain name, the `Mozilla/5.0 (compatible; …)` form with and without our address, a second product name, curl's own default, an `Accept-Language` header), to learn what the rule keyed on; one of them was a deliberate repeat of an earlier request.
Nothing retried by itself, and we never ran the challenge script.

We do not know why SSO answers this way, and we cannot see its configuration.
The same form of name with a different product in it was challenged on the Act page too, which looks to us more like a rule about a category of robot than a decision about us, but that is an inference.
AGC may have good reasons that do not show from outside: robots cost money, and some of them are rude.
The terms also let AGC block any address or class of person, and change or withdraw the permission, at any time without notice,[^2] so if this is deliberate it is within what they wrote.
Whether the wall is right is a separate matter from this post, which is about what happens next.

## The other walls

SSO is not alone.
In October we recorded that the UK's legislation.gov.uk gave a reader in Singapore a robot check and gave a reader in London the text; on 26 November a plain fetch was answered with the same kind of challenge that SSO uses (status 202 and an `x-amzn-waf-action: challenge` header), and we did not work around it.
The Knesset's law pages answered us, from Singapore and from Tel Aviv alike, with a script challenge that we did not run, which is not a geo-block, and the Knesset's file server and open-data service served us normally.
The gazette's `robots.txt` names a few search engines and disallows every other client, which is a published rule and a fair thing to publish.[^3]
Each wall has a reason, and none of the reasons is the subject here.

The subject is the next step.
A reader who cannot get the law from the source is likely to get it from somewhere else, and the reader is more and more often a program: a research tool, a retrieval system feeding a language model, an assistant asked a question on someone's behalf.
That program is not going to wait for the 3 a.m. window.

## Who fills the gap

A layer already sits between readers and the primary sites: vendors and aggregators who collect what they can and retail the result, some as subscriptions, some through application programming interfaces (APIs) for software, some as connectors that let an AI assistant search the text.
We use services of this kind ourselves, for research.
They do work that the primary sites do not, and the work has a quality problem that is easy to miss, because a copy looks the same whether it is whole or not.
Here are two examples, one each of a failure in space and a failure in time.
They are examples and not rates, and the services are unnamed here because the point is the kind of failure.
We do not know the commercial terms of the two services we measured, so the remarks about retail below concern the layer in general.
We did not test whether any wall caused what follows, and the likelier causes of the two failures are ordinary ones: a page loaded in two steps, and a copy that was not fetched again.

**A copy that stops.**
One aggregator's copy of the Currency Act 1967 ends after section 2 of 29.
It carries SSO's title, its "2020 Revised Edition" line and SSO's web address, so it has every mark of the real page, and it is a fraction of the Act.
The copy of SSO's own page that we saved on 6 December ends at exactly the same words (the amendment note `[31/2017; 6/2019]`), and section 3 appears nowhere in that page.
Our reading, which is an inference from that match, is that the page is loaded in two steps and a scraper took the first.
The same aggregator's copy of the Fees Act 1920 came back in full, so the failure is not uniform.
Its copy of the Mutual Benefit Organisations Act 1960 ran to section 49(3) and has no Schedule, although section 4(3) refers to "the Schedule"; that one is an inference from the Act's own cross-reference, and we have not looked at SSO's page for it.
In November our own notes on the Broadcasting Act recorded that some subsidiary rules, as one of these services served them, lacked their Schedules.[^4]

**A copy that is out of date.**
We asked a second vendor for five long Acts (the Penal Code, the Companies Act, the Criminal Procedure Code, the Securities and Futures Act and the Road Traffic Act) and compared each with the copy we retrieved from SSO in September and October.
Every Act came back with 210 to 718 sections, some of up to 61,282 characters, and no Act was cut short as a whole; but ten sections look as if they end early and are unresolved, and one section, 239AA of the Securities and Futures Act, is missing because it was inserted in 2026, after the vendor's last amendment marker, as footnote 5 explains.
None of the responses carried an as-at date.
In each of the five, the latest amendment marker in the vendor's copy was earlier than the latest in ours.
The Penal Code is the sharpest case: the vendor's copy has no amendment marker after 30 December 2025, while ours, retrieved 9 September 2026, carries 44 markers for amendments in force from 17 August 2026, and the two copies read differently in at least two penalty provisions.
In one of them the maximum terms are 4 and 3 years in the vendor's copy and 7 and 5 years in the later one.[^5]
We report that as a difference between texts, and we have not checked which is in force today.
What makes it a problem is that nothing on the vendor's page tells a reader that it lags.

**We are in the layer too.**
Commons, our public repository of Singapore legislation text and encodings, holds among much else 503 Act records, dated between 9 September and 9 October 2026, of texts retrieved from SSO.
Each states a retrieval date and a hash of the source file and of the extracted text, and only one says how the page was fetched; we counted the records, and opened three of them (the Currency Act, the Penal Code and the Revised Edition of the Laws Act) to see what else they say.
That makes ours a snapshot that says it is one, which is the thing we are asking of others.
A hash shows that a text has not changed since we saved it, and not that it matched SSO on the day, and a snapshot does not update itself.

## Why a silent copy can be worse than none

The tempting form of this argument is that incomplete copies, sold to the public, are worse than none.
Put like that, it is false, and it condemns too much.
It would condemn SSO, whose terms call its text unofficial and say it should not be relied on as the authoritative text,[^6] and it would condemn our own snapshots, which are by nature copies as at a date.
A marked excerpt is better than nothing, and an unofficial consolidation that says what it is has long been part of how people learn the law.
The claim needs a condition, and the condition is the interesting part: a copy is worse than none when it is silently incomplete, silently altered or impossible to check, and when it carries the marks of the authority it copies.
A copy that says what it is serves its reader, and a copy that cannot say what it is misleads.

There are six steps in the case for that condition.

1. **Silence in a copy reads as silence in the law.**
   People ask statutes negative questions ("is this allowed?") as often as positive ones, and a truncated copy answers them with the absence of a prohibition.
   Celsus put the discipline in a line the Digest preserves, in Scott's translation: "It is not like a lawyer to take hold of one particular portion of a statute and found a judgment or opinion upon it without examining the whole statute".[^7]
   A reader holding the part cannot follow that rule, because the part is all the copy contains.
2. **The marks of authority switch off the reader's caution.**
   We calibrate trust on cues, such as who is speaking and whether the text hangs together.
   The truncated Currency Act had the right title, the right edition line and the right address, and passed every cue except the one that needed a second source.
3. **"None" is a known gap, and "partial and unmarked" is an unknown one.**
   An absent source sends a reader looking.
   A plausible partial copy ends the search at the point where it would have been most useful to continue.
4. **A market in copies does not select for fidelity.**
   Where copies are sold, fidelity cannot be seen at the point of sale, so sellers would compete on price and convenience, and a vendor that spends on tracking amendments would not look better for it than one that does not.
   We did not check whether the two services we measured charge anyone, so this step is an argument and not a finding.
5. **A small alteration is the adversary's best move, and this step is a forecast.**
   A figure or a deadline changed in an otherwise exact copy costs little to make, is hard to notice, and lands where reliance is heaviest.
   A flagrant forgery draws a takedown, and a near-perfect one has to be compared with the original to be found.
   We looked briefly for a documented case of a counterfeit or altered statute site and found none, so this has the standing of a prediction built from neighbors.
   The nearest neighbor is Doppelganger, a Russian government-directed campaign that registered look-alike domains to present propaganda as the work of real news outlets; the Justice Department's release of 4 September 2024 describes the seizure of 32 domains and gives `washingtonpost.pm`, registered to mimic the newspaper's address, as an example.[^8]
   That precedent is for news and not for statutes, and we offer it for the technique, which is a convincing copy under a borrowed name.
6. **Machines that read copies verify against copies.**
   A retrieval system that checks one mirror against another passes the check if both share an upstream that is wrong.
   A person with a doubt can go to the source, and a pipeline does not.

None of this says that copying is the problem.
Copies of the Acts will exist whether or not anyone is allowed to make one, and the danger lies in copies that are silently incomplete or cannot be checked, which an access wall does not address.
A forger can use an ordinary browser, and on the one site we measured, an ordinary browser was served the robots file and the client that named itself was stopped there.

> **Sidebar: the consolidators we are glad of.**
> Much of the history of legal publishing is people making copies that readers wanted and the state had not made in that form.
> Israel is a clean current case.
> The Knesset and the gazette publish laws as enacted and as amended, and the Knesset also posts files labeled unofficial text, which we did not read; the one consolidated current text we hold comes from outside the state, from Hebrew Wikisource, from a project called the Open Law Book (ספר החוקים הפתוח).
> Its own project page says it began in 2004, soon after Hebrew Wikisource opened, and that Wikimedia Israel and the Public Knowledge Workshop run it together.
> It says its text is gathered from the official versions published by government ministries or from the gazette, that it adds links between laws and no interpretive commentary, and, in our paraphrase of the Hebrew, that its text should not be taken as legal advice or as a determination that it is the full, correct and current text.
> It also says that since July 2018 the Knesset's national legislation database links to its consolidated text and it links back; we have not read the Knesset's own announcement, because the Knesset's law pages answer us with a script challenge.[^9]
> We counted what is there.
> In the Wikimedia dump of 1 November 2026, the project's category holds 6,177 pages (1,115 laws, 3,176 regulations, 975 orders, 122 ordinances, 362 rules and 427 others), and the latest revision of 6,139 of them was made by the project's bot account.
> Of the 1,086 laws that our Knesset download lists as in force, 1,072 (98.7 percent) have a page that carries the Knesset's law identifier, and the text of those pages runs to 4.88 million words.
> It can lag: seven of the fourteen in-force laws that have no page are 2026 enactments, and we did not compare any page with the gazette.
> We use it ourselves as the working text for Israeli statutes.
> In the one case we examined, the gazette's new site served a law as a machine-readable file that reproduces the Wikisource text word for word and marks itself non-authoritative; we do not generalize from one law.
> It is a copy that says what it is, carries the identifier that leads back to the official record, and does a job the source did not.
> The argument of this post has no quarrel with it.

## What the source can do

If silence is the harm, the remedy is a copy that cannot be silent: the source states what a given text is, as at what date, and gives a way to check that a copy matches.
That is authentication at the source, and it works whoever makes the copy.

Software met this problem as shadow mirrors and look-alike packages, and its registries answer it in four ways.
On 6 December we looked at what they publish.
PyPI's interface returned a hash for each file of a package, and the npm registry returned an integrity hash for each version of a package we tried, in the same response as the release.[^10]
pip has a mode in which hashes held locally are checked against what is downloaded, "to protect against remote tampering and network issues", and it is all-or-nothing, because one unhashed line lets a bad copy in.[^11]
npm can record a signed statement of where a package was built and by whom in a public log.[^12]
Python Enhancement Proposal (PEP) 740, now final, defines signed attestations for package indexes, and it says plainly that it does not make the index itself more trustworthy, because an index that could alter a package could alter its attestations as well.[^13]
The index stays trusted to deliver what was published.
For law, whoever publishes the text is the one who can say what it is, AGC in the case of SSO's pages, which is why the remedy has to start there.

Three limits apply to the comparison.
First, software has not solved the problem: the proposal makes no demand that anyone verify, pip's check is opt-in, and a signature shows who signed and not whether they were truthful.
We can say only that provenance became cheap and checkable in software, and that this mitigated the attack and did not end it.
Second, the registries' welcome to machines is a property of their machine doors and not of their websites, and even there it is for package tools: PyPI's robots file asks generic crawlers to keep off its index and JSON paths.
With one plain `curl` each, PyPI's `robots.txt` and its package index answered 200, as did the npm registry, while npm's human website answered `robots.txt` with a 403 and a page reading "Just a moment".
npm has the SSO pattern on its website and not on its registry, and the difference is that the registry is a published machine interface with published rules.
Third, a law is not a package.
A package is one file with one byte string to hash, and an Act on SSO is a page assembled in two steps, with versions as at dates.
AGC would have to name a canonical form to hash.
Our record of each Act lists a PDF view, and whether SSO signs that file we could not find out.

Governments have done the legal version of this, with limits.
The European Union's Regulation 216/2013 aimed to make the electronic Official Journal authentic, intact and unaltered, and its recitals name an advanced electronic signature as the means, as the regulation was first made.[^14]
In the United States, the Uniform Law Commission's 2011 Uniform Electronic Legal Material Act (UELMA), a model for the states, requires an official publisher to give users a method to determine that the record they received is unaltered from the official one, and it makes a record authenticated that way presumed to be an accurate copy, with the burden on anyone contesting it.
Its prefatory note states our problem in one sentence: electronic legal material can be altered, accidentally or maliciously, and the alteration can be "virtually undetectable by the consumer".[^15]
It binds only a publisher of material it has designated official, so it would not reach a page that calls itself unofficial, and it is a model act and not Singapore law.

Singapore has a statute that gives a similar presumption.
Section 17A of the Revised Edition of the Laws Act 1983, in the text SSO served us on 1 October 2026, says that a revised edition published in electronic form under the Act is, in all courts and for all purposes, prima facie evidence of the proper law of Singapore.[^16]
The same page, though, is headed "Informal Consolidation", and SSO's terms call its text unofficial.
We do not know whether any given page on SSO is an electronic revised edition under that section, or what mechanism, if any, lets a reader check that a copy matches one.
That is a plain question for AGC.

A Singapore law librarian's article of September 2026, on copyright in unreported judgments, is current thinking along the same lines, and we recommend it to anyone who wants the legal frame.[^17]
It records that Crown control of printing was once justified partly as protection against inaccurate copies of the law.
It gives, as its own example of commercial reuse, an operator packaging the whole of Singapore's judicial output as a subscription service, a close cousin of the layer this post describes (the article's example is judgments and ours is statutes).
And it argues that the integrity concern is better served by non-copyright mechanisms, adding that Singapore is already moving toward authoritative electronic versions with hash verification: which it says the Courts already apply to court orders, and that extending the same mechanisms to legislation, as well as to unreported judgments, would meet the concern without copyright; it says that Singapore's existing electronic legislation infrastructure already provides authenticity mechanisms, without describing them, and we could not find what SSO offers.
We differ from it in emphasis.
Its proposal keeps institutional control over commercial reuse through a license, and our request is narrower: that copies be checkable, and that a client willing to name itself be let in.

What we would ask of a publisher, then, is four things.
Publish an as-at-dated, versioned export that a program can read.
Publish a manifest of section counts and hashes for each Act, so that a truncated copy fails a mechanical check.
Say plainly what each text is.
And give an identified crawler a door.
We do not claim to know that SSO lacks any of these; we looked for a signed PDF or an integrity check and could not find one, and a search that returns nothing is weak evidence.

## What this does not show

We do not know AGC's reasons, and a block can be a sound response to abuse that we cannot see.
We measured one aggregator's truncation on one Act and one vendor's staleness on five, and we did not measure how common either is.
We did not test whether the walls caused either failure above, we found no counterfeit statute site, and the forecast in the third section rests on neighbors.
The remedy depends on a publisher choosing a canonical form and a mechanism, which is a design problem, and a signature shows who, not whether they were right.
We have not determined the status of SSO's pages under section 17A, and we have not read all of the model act or of the regulation.
The access wall is not the only cause of any of this: such services would probably exist anyway, because they offer convenience, and a door for identified crawlers would not retire them.

One question this post does not ask is why governments leave so much of the publishing of law to the private sector, from the printers who held the King's patent to the companies that sell the case reports.
That is a longer question than this post can carry, and we expect to take it up in its own piece.

What would change our mind is simple.
If SSO already offers a way to check a copy and we missed it, the remedy exists and the argument is about telling people.
If identified crawlers are let in and silent copies continue unchanged, then the wall was not the cause.

## Sources

Checked 2026-12-06 unless noted. "Read" means we read the passage in the source; "measured" means we ran the check; "listed" means we saw only a record of it.

- SSO Terms of Use, clauses 8 and 12 to 15, as saved on 2026-11-05 (page footer "Last updated 4 Nov 2026"): read. The hours and conditions may have changed since.
- Our requests to SSO on 4, 5 and 6 December 2026, with the response headers and CloudFront request identifiers: measured; the log is held by the authors.
- legislation.gov.uk: our notes of October 2026 and of 26 November 2026, unpublished; the Knesset and gazette hosts: our unpublished Israel collection report of November 2026, which measured the Knesset challenge from two networks and read the gazette's `robots.txt`.
- Currency Act 1967 truncation, Fees Act 1920, Mutual Benefit Organisations Act 1960: measured 2026-12-06, one Act each. Five-Act comparison with the second vendor: measured 2026-12-06, against the Commons deposits of 2026-09-09 (Penal Code), 2026-10-01 (Criminal Procedure Code, Road Traffic Act) and 2026-10-09 (Companies Act, Securities and Futures Act).
- Celsus, Digest 1.3.24, in Scott's translation: https://persweb.wabash.edu/facstaff/helmang/phi213-1314S/phi213-txtbrwsr/Justinian/digestbk1ttls1-4.html (read in English; the Latin wording is not verified).
- Justice Department, press release 24-1095, 4 September 2024: https://www.justice.gov/archives/opa/pr/justice-department-disrupts-covert-russian-government-sponsored-foreign-malign-influence (read).
- Hebrew Wikisource, Open Law Book project page and its history subpage (fetched once each, 2026-12-06): read in Hebrew; the translation is ours. Counts: our Israel collection report (unpublished), Wikimedia dump of 2026-11-01 and Knesset database download of 2026-11-23.
- pip, secure installs: https://pip.pypa.io/en/stable/topics/secure-installs/ (read). npm, generating provenance statements: https://docs.npmjs.com/generating-provenance-statements (read). PEP 740: https://peps.python.org/pep-0740/ (read: the abstract and "Index trust"). Registry responses: https://pypi.org/pypi/pip/json and https://registry.npmjs.org/left-pad (measured, one request each). Website versus registry: one `curl` each, 2026-12-06 (measured).
- Regulation (EU) 216/2013, recitals 8 and 10: http://publications.europa.eu/resource/celex/32013R0216 (read, as originally made; later changes not read).
- Uniform Electronic Legal Material Act (2011), 21 pages, from the Uniform Law Commission's Final Act page, downloaded 2026-12-06: read in part (sections 3 to 6 and their comments, the headings of 7 and 8, the prefatory note); the rest is unread.
- Revised Edition of the Laws Act 1983, section 17A: read in the SSO text deposited in Commons on 2026-10-01 (current version as at 01 Oct 2026, informal consolidation from 9/3/2025), and in one vendor's copy.
- C. S. B. Leow, "Copyright in unreported judgments: perspectives from Singapore", Journal of Intellectual Property Law & Practice (2026), advance article, https://doi.org/10.1093/jiplp/jpag083, published 2026-09-12 (read in full, 8 pages; the Courts page cited in its note 63 was not read).

[^1]: Clause 13(d) of the Terms conditions automated extraction on the hours of 3 a.m. to 7 a.m. Singapore time, on its not being abusive, intrusive or deceptive, and on its not disrupting SSO or circumventing its security measures; we read it in the copy saved on 5 November 2026, and have not checked the live page since.

[^2]: Clauses 12, 14 and 15 of the same copy: AGC may deny access to a person or class of persons, or block an address or range, at any time without reason or notice (12), may revoke or modify the clause 13 permission in the same way (14), and may restrict or deny access if clause 13(d) is breached (15).

[^3]: From our unpublished report on collecting Israeli law, November 2026. The Knesset's law and bill pages answered with a script challenge (status 247, a script in the body) from Singapore and from Tel Aviv, and we did not run it; the open-data service and file server answered normally. The gazette's `robots.txt` allows named search engines and ends with a rule disallowing every other client. An earlier note recording a country block on the gazette's pages was not re-measured, and we do not rely on it.

[^4]: Our encoding notes for the Broadcasting Act, in the Commons repository, record that the Schedule to the Class Licence Notification and the Schedule to S 523/2010 were not in the text the service served; we did not check those instruments on SSO.

[^5]: Section 384 reads "and with caning" in the vendor's copy and "and shall also be liable to caning" in ours, and section 376E's maximum terms are 4 and 3 years in the vendor's and 7 and 5 years in ours. The same lag shows in the Companies Act (latest marker 1 April 2026 against 6 May 2026), the Criminal Procedure Code (31 December 2025 against 15 September 2026), the Securities and Futures Act (9 March 2025 against 29 June 2026) and the Road Traffic Act (14 April 2026 against 23 September 2026). The vendor's Securities and Futures Act copy lacks section 239AA, which ours has; the section carries a marker for Act 12 of 2026, in force from 29 June 2026, so this is the same lag and not a gap in the vendor's copy of older text. We aligned sections by their opening words and found about 99 percent of the sections we could align end where SSO's section ends; twelve sections looked as if they ended early, none stops mid-sentence, and we resolved two as edition differences and left the rest unresolved, most likely noise from repeated phrases.

[^6]: Clause 8 of the Terms, as saved on 5 November 2026: SSO "consolidates and reproduces an unofficial version of Singapore legislation".

[^7]: Digest 1.3.24 (Celsus), Scott's translation. We read it in English only.

[^8]: United States Department of Justice, "Justice Department Disrupts Covert Russian Government-Sponsored Foreign Malign Influence Operation Targeting Audiences in the United States and Elsewhere", 4 September 2024, release 24-1095, which names the cybersquatted domain `washingtonpost.pm` and a self-made brand, Recent Reliable News.

[^9]: Hebrew Wikisource, project page `ויקיטקסט:ספר החוקים הפתוח` and its history subpage, fetched once each on 6 December 2026. Other sources give 2015 as the start of the project's current form, and we have not reconciled that with the project's own statement of 2004. The Wikisource text is under a Creative Commons share-alike license.

[^10]: Responses from PyPI's JSON interface for pip and the npm registry for left-pad 1.3.0, one request each. The npm response also has a `signatures` field; we saw that it exists and did not verify any signature. PyPI's `robots.txt` disallows the package-index and JSON paths for generic crawlers while serving them to package tools, and our requests there were one each, as a client of the documented interface, which is what pip does, and not a crawl.

[^11]: pip documentation, "Secure installs" (hash-checking mode).

[^12]: npm documentation, "Generating provenance statements", which describes signing through Sigstore and a public transparency ledger.

[^13]: Python Enhancement Proposal 740, status Final. It makes no policy recommendation on mandatory attestations or on verification by installers.

[^14]: Regulation (EU) No 216/2013 on the electronic publication of the Official Journal of the European Union, recitals 8 and 10, as first made. We did not separately read its operative articles.

[^15]: Uniform Law Commission, Uniform Electronic Legal Material Act (2011): section 5 (authentication), section 6 (presumption of accuracy, burden on the contesting party by a preponderance of the evidence), the comment that the presumption is all it gives, like the assurance of a printed book, and the prefatory note. We read sections 3 to 6 with their comments, the headings of 7 and 8 and the note; the remaining pages are unread.

[^16]: Revised Edition of the Laws Act 1983, section 17A, marked in the text as coming from Act 5 of 2025, in force from 9 March 2025. Subsection (2) says that an electronic revised edition published on or after an "appointed date" prevails over a print one, and the appointed date is the commencement of section 3(m) of the Electronic Gazette and Legislation Act 2025; we have not looked up when that happened. We did not look at the electronic Gazette itself, which that Act concerns, and so do not know how a reader would check a copy against it.

[^17]: Chin Seng Bryan Leow, "Copyright in unreported judgments: perspectives from Singapore", Journal of Intellectual Property Law & Practice (2026), https://doi.org/10.1093/jiplp/jpag083: the history of Crown printing at part II, the commercial operator at note 60, the integrity discussion and notes 63 and 64 (on court orders and on AGC's likely responsibility for misuse of an electronic version since the 2025 amendments) in part V. The article is under Oxford University Press's copyright, so we paraphrase it and do not reproduce it.

This research is supported by the National Research Foundation (NRF), Singapore, under its Industry Alignment Fund – Pre-Positioning Programme, as the Research Programme in Computational Law. Any opinions, findings and conclusions or recommendations expressed in this material are those of the author(s) and do not reflect the views of National Research Foundation, Singapore.
