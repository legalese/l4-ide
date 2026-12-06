---
title: "Walls do not prevent silent copies of law; provenance can expose them"
status: draft
date: 2026-12-06
facet: political-economy
words: 5008
license: CC-BY-NC-4.0
sources_checked: "figures and quoted strings checked 2026-12-06; persona critique and prior-art check 2026-12-07; no full citation pass"
---

**STATUS 2026-12-07: DRAFT — written by Claude at Meng's direction, pending Meng's review. Not yet read by Meng in this revision.
Revised on 2026-12-07 after the persona critique that `blog/STYLE.md` §7 asks for; the errors its six readers found are fixed, and its notes on phrasing were applied within a 20% allowance of words that Meng set. The live fact-check of every source has not been run.
Separate Claude instances checked the claims against our own request log, records and notes, and checked the prior art added in this revision (footnotes 14 and 19); their findings are fixed.
Not read at all: the Knesset's own 2018 announcement, the electronic Gazette, and the Courts' page on authentic court orders. The measurements were made on 2026-12-06 and are dated where they appear. This is a candidate, so it lives in `blog/candidates/`.**

# Walls do not prevent silent copies of law; provenance can expose them

_Epistemic status: an argument with measurements behind it, not a study. Each measurement is one site, a few Acts or a few nights of requests, and says so where it appears. One of the six reasons in the section on why a silent copy can be worse than none is a forecast, and is labeled as one._

**TL;DR:** A website that turns away software cannot stop copies of its text from existing, and some of those copies are silently incomplete or silently out of date.
A copy that gives no sign of being incomplete, while it carries the marks of the official text, can do more harm than no copy at all.
So the remedy belongs at the source: the publisher should say what each text is and as at what date, publish a fingerprint of each text (a hash) that a copy can be checked against, and give software that names itself a way in.

At 3:05 on the morning of 4 December 2026, a Python script on one connection in Singapore asked Singapore Statutes Online (SSO), the Attorney-General's Chambers (AGC) website that publishes the Acts of Singapore, for a file called `robots.txt`.
That is inside the hours, 3 a.m. to 7 a.m., that the site's terms of use allow for automated extraction, and `robots.txt` is the file whose only job is to tell a crawler what it may do.[^1]
The script gave its name in the usual place, `LegaleseCommonsCrawler/0.1`, with the address of our repository after it.
We are Legalese, which builds a programming language for law, and the repository is Commons, where we keep the texts of laws and our encodings of them as rules a program can run.
The reply was a 403, the status a server gives when it refuses a request, with an error page of 919 bytes that says "Request blocked."

SSO's `robots.txt` is three lines long and says that everything is open except the search page, with a pause of six seconds between requests.
We know what it says because a desktop browser on the same connection, driven by an AI assistant, showed it to us, though we did not capture the status code; a phone browser showed it too, on a network we did not record.
`curl`, the command-line fetcher, was refused in the same way under its own default name, so the refusal was not about ours.
When we wrote the name in the conventional form, `Mozilla/5.0 (compatible; our-name; +our-address)`, the page for the Currency Act 1967 came back, 157,502 bytes long, but `robots.txt` still did not.
The request for it got status 202, which ordinarily means a request was accepted, with a header reading `x-amzn-waf-action: challenge` and a page that asks a browser to run a script to prove that it is not a robot.
A crawler that follows the rules and reads `robots.txt` first therefore cannot read `robots.txt`.

We kept going, and here is exactly what we did.
Programs we ran sent sixteen requests in all, on the mornings of 4, 5 and 6 December, one at a time, inside the window and with no cookies; the two browser views above, and one repeat of a refused request that one of us typed by hand, are not in that count.
Our crawler sent the first two.
We sent the other fourteen by hand: four before we met the first challenge (the crawler's request again, the same name through plain `curl`, the same name on an ordinary page, and the conventional form that drew the challenge), and ten after it.
In those ten we changed one thing at a time, the page or the User-Agent text or a single header, to learn what the rule keyed on.
We tried an Act page, the plain name, the `Mozilla/5.0 (compatible; …)` form with and without our address, a second product name, curl's own default and an `Accept-Language` header, and one of the ten deliberately repeated an earlier request.
Nothing retried by itself, and we never ran the challenge script.

We do not know why SSO answers this way, and we cannot see its configuration.
When we put a different product name in the same form, the Act page challenged that too.
To us that looks more like a rule about a category of robot than a decision about us, though it is only an inference.
AGC may have good reasons that do not show from outside: robots cost money, and some of them are rude.
The terms also reserve to AGC the right to block any address or class of person, and to change or withdraw the permission, at any time and without notice.[^2]
If the block is deliberate, it falls within the rights the terms reserve.
Whether the wall is right is a separate matter from this post, which is about what happens next.

## The other walls

SSO is not alone.
In October we recorded that the UK's legislation.gov.uk gave a reader in Singapore a robot check and gave a reader in London the text.
On 26 November a plain fetch there met the same kind of challenge that SSO uses, status 202 with an `x-amzn-waf-action: challenge` header, and we did not work around it.
The Knesset, Israel's parliament, answered requests for its law pages with a script challenge, which we did not run; it gave the same answer in Singapore and in Tel Aviv, so it is not a geo-block, and the Knesset's file server and open-data service served us normally.
Israel's official gazette publishes a `robots.txt` that names a few search engines and disallows every other client, which is a published rule and a fair thing to publish.[^3]
Each wall has a reason, and none of the reasons is the subject here.

The subject is the next step.
A reader who cannot get the law from the source is likely to get it from somewhere else, and the reader is more and more often a program: a research tool, a retrieval system feeding a language model, an assistant asked a question on someone's behalf.
That program is not going to wait for the 3 a.m. window.

## Who fills the gap

A layer already sits between readers and the primary sites: vendors and aggregators who collect what they can and sell the result, some as subscriptions, some through application programming interfaces (APIs) for software, some as connectors that let an AI assistant search the text.
We use services of this kind ourselves, for research.
They do work that the primary sites do not, and the work has a quality problem that is easy to miss, because a copy looks the same whether it is whole or not.
Here are two examples, one failure in space and one in time, from two services we reached through connectors that let an AI assistant query them; they are examples and not rates, and we leave the services unnamed because the point is the kind of failure.

**A copy that stops.**
One aggregator's copy of the Currency Act 1967 ends after section 2 of 29.
It carries SSO's title, its "2020 Revised Edition" line (the 2020 reissue of all of Singapore's Acts) and SSO's web address, so it has every mark of the real page, and it is a fraction of the Act.
The copy of SSO's own page that we saved on 6 December ends at exactly the same words (the amendment note `[31/2017; 6/2019]`, which cites two amending Acts by number and year), and section 3 appears nowhere in that page, although our own copy in Commons, taken in October, runs to section 29.
From that match we infer that SSO assembles the page in two steps and that a scraper took only the first; we did not test whether any wall played a part, and the likelier cause is that ordinary one.
The same aggregator's copy of the Fees Act 1920 came back in full, so the failure is not uniform.
Its copy of the Mutual Benefit Organisations Act 1960 stops at section 49(3) and has no Schedule, although section 4(3) refers to "the Schedule", an appendix to the Act.
That one we infer from the Act's own cross-reference alone; we have not looked at SSO's page for it.
In November our own notes on the Broadcasting Act recorded that some subsidiary rules, as a service of this kind served them, lacked their Schedules.[^4]

**A copy that is out of date.**
We asked a second vendor for five long Acts (the Penal Code, the Companies Act, the Criminal Procedure Code, the Securities and Futures Act and the Road Traffic Act) and compared each with the copy we retrieved from SSO in September and October.
The Penal Code is the sharpest case.
Each amendment leaves a marker in a consolidated text, naming the amending Act and the date it took effect.
The vendor's copy has no marker after 30 December 2025, while ours, retrieved on 9 September 2026, carries 44 markers for one amending Act, Act 21 of 2025, in force from 17 August 2026.
The two copies read differently in at least two penalty provisions, and in one of them the maximum terms are 4 and 3 years in the vendor's copy and 7 and 5 years in ours.[^5]
We report that as a difference between texts, and we have not checked which is in force today.
By marker the same lag shows in all five Acts: in each, the latest marker in the vendor's copy is earlier than the latest in ours, and for the four besides the Penal Code we compared markers and where sections end, and not the wording.
No Act came back cut short as a whole: each had between 210 and 718 sections, some of them up to 61,282 characters long.
Ten sections look as if they end early, and we have not resolved them.
One section, 239AA of the Securities and Futures Act, is missing because it was inserted in 2026, after the vendor's last amendment marker; footnote 5 has the detail.
None of the vendor's responses carried an as-at date.
The likelier cause is ordinary, a copy that was not fetched again, and we did not test whether any wall played a part.
What makes it a problem is that nothing on the vendor's page tells a reader that the copy may be behind.

**We are in the layer too.**
Commons, our public repository, holds among much else 503 records of Singapore Acts whose texts we retrieved from SSO between 9 September and 9 October 2026.
Each states a retrieval date and a hash of the source file and of the extracted text, and only one of the 503 says how its page was fetched.
We counted the records, and opened three of them (the Currency Act, the Penal Code and the Revised Edition of the Laws Act) to see what else they say; we checked that the Currency Act's copy runs to its last section, and we have not run a completeness check on the other 502.
That makes ours a snapshot that says it is one, which is the thing we are asking of others, though a record that does not say how its page was fetched cannot be rebuilt from its own description.
A hash shows that a text has not changed since we saved it, so long as the hash is kept where nobody who edits the text can also edit it, as in a repository's history.
It does not show that the text matched SSO on the day, and a snapshot does not update itself.

## Why a silent copy can be worse than none

The tempting form of this argument is that incomplete copies, sold to the public, are worse than none.
Put like that, it is false, and it condemns too much.
It would condemn SSO, whose terms call its text unofficial and say it should not be relied on as the authoritative text,[^6] and it would condemn our own snapshots, which are by nature copies as at a date.
A marked excerpt is better than nothing, and an unofficial consolidation that says what it is has long been part of how people learn the law.
The claim needs a condition with two parts, and both must hold: a copy is worse than none when it is silently incomplete, silently altered or impossible to check, and it also carries the marks of the authority it copies.
A copy that says what it is serves its reader, and a copy that cannot say what it is misleads.

There are six reasons for that condition.

1. **Silence in a copy reads as silence in the law.**
   People ask statutes negative questions ("is this allowed?") as often as positive ones, and a truncated copy answers them with the absence of a prohibition.
   The Roman jurist Celsus put the discipline in a line that Justinian's Digest preserves, in Munro's translation of 1904: "It is not like a lawyer to take hold of one particular portion of a statute and found a judgment or opinion upon it without examining the whole statute".[^7]
   A reader holding the part cannot follow that rule, because the part is all the copy contains.
2. **The marks of authority switch off the reader's caution.**
   We calibrate trust on cues, such as who is speaking and whether the text hangs together.
   The truncated Currency Act had the right title, the right edition line and the right address, and passed every cue except the one that needed a second source.
3. **"None" is a known gap, and "partial and unmarked" is an unknown one.**
   An absent source sends a reader looking.
   A plausible partial copy ends the search at the point where it would have been most useful to continue.
4. **A market in copies does not select for fidelity.**
   Where copies are sold, a buyer cannot see fidelity at the point of sale, so sellers would compete on price and convenience, and a vendor that spends money on tracking amendments would look no better for it than one that does not.
   We did not check whether the two services we measured charge anyone, or on what terms, so this is an argument about the layer in general and not a finding about them.
5. **A small alteration is the adversary's best move, and this one is a forecast.**
   A figure or a deadline changed in an otherwise exact copy costs little to make, is hard to notice, and lands where reliance is heaviest.
   A flagrant forgery draws a takedown, and a near-perfect one has to be compared with the original to be found.
   We looked briefly for a documented case of a counterfeit or altered statute site and found none, so this has the standing of a prediction drawn from analogous cases.
   The nearest is Doppelganger, a Russian government-sponsored campaign that registered look-alike domains to present propaganda as the work of real news outlets.
   The Justice Department's release of 4 September 2024 describes the seizure of 32 domains, among them `washingtonpost.pm`, registered to mimic the newspaper's address.[^8]
   That precedent is for news and not for statutes, and we offer it for the technique, which is a convincing copy under a borrowed name.
6. **Machines that read copies verify against copies.**
   A retrieval system that checks one mirror against another passes the check if both share an upstream that is wrong.
   A person with a doubt can go to the source, and a pipeline does not.

None of this says that copying is the problem.
Copies of the Acts will exist whether or not anyone is allowed to make one, and the danger lies in copies that carry the source's marks while being silently incomplete or impossible to check, which an access wall does not address.
A forger can use an ordinary browser, and at SSO, the one site where we compared the two, it was the ordinary browser that was served the robots file and the client that named itself that was stopped.

> **Sidebar: the consolidators we are glad of.**
> Much of the history of legal publishing is people making copies that readers wanted and the state had not made in that form.
> Israel is a clear current case.
> The Knesset and the gazette publish laws as enacted and as amended, and the Knesset also posts files labeled unofficial text, which we did not read.
> The one consolidated current text we hold comes from outside the state: from the Open Law Book (ספר החוקים הפתוח), a project on Hebrew Wikisource.
> Its own project page says it began in 2004, soon after Hebrew Wikisource opened, and that Wikimedia Israel and the Public Knowledge Workshop run it together.
> It says its text is gathered from the official versions published by government ministries or from the gazette, and that it adds links between laws and no interpretive commentary.
> It also says, in our paraphrase of the Hebrew, that its text should not be taken as legal advice, or as a determination that it is the full, correct and current text.
> And it says that since July 2018 the Knesset's national legislation database links to its consolidated text, and that the project links back; we have not read the Knesset's own announcement, because the Knesset's law pages answer us with a script challenge.[^9]
> We counted what is there.
> In the Wikimedia dump of 1 November 2026, the project's category holds 6,177 pages (1,115 laws, 3,176 regulations, 975 orders, 122 ordinances, 362 rules and 427 others), and the latest revision of 6,139 of them was made by the project's bot account.
> Of the 1,086 laws that our Knesset download lists as in force, 1,072 (98.7 percent) have a page that carries the Knesset's law identifier, and the text of those pages runs to 4.88 million words.
> It can lag: seven of the fourteen in-force laws that have no page are 2026 enactments, and we did not compare any page with the gazette.
> We use it ourselves as the working text for Israeli statutes.
> In the one case we examined, the gazette's new site served a law as a machine-readable file whose text matches the Wikisource page word for word, and which marks itself non-authoritative; the match does not tell us which was copied from which, or whether both come from the same official source, and we do not generalize from one law.
> It is a copy that says what it is, carries the identifier that leads back to the official record, and does a job the source did not.
> The argument of this post has no quarrel with it.

## What the source can do

If silence is the harm, the remedy is a copy that cannot be silent: the source states what a given text is, as at what date, and gives a way to check that a copy matches.
That is authentication at the source, and it works whoever makes the copy, provided the reader checks the copy against the source's own record, fetched from the source or signed with a key the reader already knows to be the publisher's, and not against a record the copy brought with it.

Software met this problem as tampered mirrors and look-alike packages, and its registries answer the first with hashes and the second, in part, with signatures tied to a named publisher.
On 6 December we looked at what they publish.
PyPI's interface returned a hash for each file of a package, and the npm registry returned an integrity hash for each version of a package we tried, in the same response as the release.[^10]
pip, the installer for Python packages, has a mode that checks each download against hashes held locally, "to protect against remote tampering and network issues"; the mode is all-or-nothing, because a single requirement without a hash would otherwise let a bad copy in.[^11]
npm can record a signed statement of where a package was built and by whom in a public log.[^12]
Python Enhancement Proposal (PEP) 740, now final, defines signed attestations for package indexes, and it says plainly that it does not make the index itself more trustworthy, because an index that could alter a package could alter its attestations as well.[^13]
The index stays trusted to deliver what was published.
A hash cannot tell a reader that the site in front of them is the wrong one; a signature can, if the reader already knows which key is the publisher's.
For law, only the publisher of a text can say what it is.
For SSO's pages that publisher is AGC, which is why the remedy has to start there.

Three limits apply to the comparison.
First, software has not solved the problem: the proposal makes no demand that anyone verify, pip's check is opt-in, and a signature shows who signed and not whether they were truthful.
We can say only that provenance became cheap and checkable in software, and that it is meant to blunt the attack and not to end it; we have no measure of how far it has.
Second, the registries welcome machines at their machine doors and not on their websites, and even at those doors the welcome is for package tools: PyPI's robots file asks generic crawlers to keep off its index and JSON paths.
With one plain `curl` each, PyPI's `robots.txt` and its package index answered 200, the status for success, and so did the npm registry, while npm's human website answered `robots.txt` with a 403 and a page reading "Just a moment".
So npm shows on its website the robot check we met at SSO, and not on its registry, and the difference is that the registry is a published machine interface with published rules.
Third, a law is not a package.
A package release is a fixed set of files, and a mirror serves each of them byte for byte, so the publisher's hash matches every faithful copy.
A copy of an Act is re-rendered by whoever makes it, and an Act on SSO is a page assembled in two steps, with versions as at dates, so a hash of SSO's page would fail faithful copies as well as altered ones.
AGC would have to name a canonical text, section by section, that any copier can reproduce and hash; a count of sections survives reformatting, which is why we ask for one below.
Our record of each Act lists a PDF view, and we have not been able to check whether SSO signs that file.

Governments have done the legal version of this, with limits, and for nearly twenty years.
In March 2007 the American Association of Law Libraries reported that a significant number of American states' online legal resources were official and that none were authenticated; the US Government Publishing Office has signed the PDFs of public laws since 2008, and Spain's official gazette has made its signed electronic edition the official and authentic one since 1 January 2009.[^14]
The European Union's Regulation 216/2013, as first made, made the electronic edition of the Official Journal the only authentic one, required it to bear an advanced electronic signature, and required the certificate behind the signature to be published so that the public could verify the signature and the edition's authenticity.[^15]
In the United States, the Uniform Law Commission's Uniform Electronic Legal Material Act (UELMA) of 2011 is a uniform act, offered to the states to enact.
In a state that enacts it, an official publisher must give users a method to determine that the record they received is unaltered from the official one, and a record authenticated that way is presumed to be an accurate copy, with the burden on anyone contesting it.
Its prefatory note states our problem in one sentence: electronic legal material can be altered, accidentally or maliciously, and the alteration can be "virtually undetectable by the consumer".[^16]
It binds a publisher only for material that has been designated official, so it would not reach a page that calls itself unofficial; it is law only in the states that enact it, we have not checked which have, and it is not Singapore law.

Singapore has a statute that gives a similar presumption.
Section 17A of the Revised Edition of the Laws Act 1983, in the text SSO served us on 1 October 2026, says that a revised edition published in electronic form under the Act is, in all courts and for all purposes, prima facie evidence of the proper law of Singapore, evidence that stands unless disproved.[^17]
The same page, though, is headed "Informal Consolidation", and SSO's terms call its text unofficial.
We do not know whether any given page on SSO is an electronic revised edition under that section, or what mechanism, if any, lets a reader check that a copy matches one.
That is a plain question for AGC.

An article of September 2026 by Bryan Leow, a law librarian in Singapore, on copyright in unreported judgments (the text of a court's written reasons that no law report has published), is current thinking along the same lines and sets out the legal frame.[^18]
It records that Crown control of printing was once justified partly as protection against inaccurate copies of the law.
As its own example of commercial reuse, it gives an operator that packages the whole of Singapore's judicial output as a subscription service, a close cousin of the layer this post describes, though its example is judgments and ours is statutes.
It argues that integrity is better protected by mechanisms other than copyright.
Singapore, it says, is already moving toward "authoritative electronic versions with hash verification", which the Courts already apply to court orders, and extending the same mechanisms to legislation and to unreported judgments would meet the concern without copyright.
It also says that Singapore's infrastructure for electronic legislation already provides ways to establish authenticity, without describing them; we could not find what SSO offers.
We differ from it in emphasis: its proposal keeps institutional control over commercial reuse through a license, and our request is narrower, that copies be checkable and that a client willing to name itself be let in.

What we would ask of a publisher, then, is four things.
Publish an as-at-dated, versioned export that a program can read.
Publish, at the source and signed, a manifest of section counts and of a hash for each section of each Act, so that a truncated copy fails a mechanical check and the reader can see where it fails.
Say plainly what each text is.
And give an identified crawler a door, since without one a program cannot fetch the manifest it is meant to check against.
Most of this is not new.
legislation.gov.uk has served revised Acts as they stood on a given date, in a structured format through an interface for programs, since 2010; the Law.Gov principles of 2010 asked that primary legal materials be available in bulk and be authenticated; and Akoma Ntoso, an international standard since 2018, separates a law's version at a date from the file format it is published in, a distinction a canonical form for hashing needs.[^19]
We have not searched for an earlier proposal of a manifest of section counts.
We do not claim to know that SSO offers none of these; we looked for a signed PDF or an integrity check and could not find one, and a search that returns nothing is weak evidence.

## What this does not show

We do not know AGC's reasons, and a block can be a sound response to abuse that we cannot see.
We measured one aggregator's truncation on one Act and one vendor's staleness on five, and we did not measure how common either is.
We did not test whether the walls caused either failure above, we found no counterfeit statute site, and the forecast among the six reasons rests on analogies.
The remedy depends on a publisher choosing a canonical form and a mechanism, which is a design problem, and a signature shows who, not whether they were right.
We have not determined the status of SSO's pages under section 17A, and we have not read all of the uniform act or of the regulation.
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
- Celsus, Digest 1.3.24, in Munro's translation (Cambridge, 1904), as the page credits it: https://persweb.wabash.edu/facstaff/helmang/phi213-1314S/phi213-txtbrwsr/Justinian/digestbk1ttls1-4.html (read in English; the Latin wording is not verified).
- Justice Department, press release 24-1095, 4 September 2024: https://www.justice.gov/archives/opa/pr/justice-department-disrupts-covert-russian-government-sponsored-foreign-malign-influence (read).
- Hebrew Wikisource, Open Law Book project page and its history subpage (fetched once each, 2026-12-06): read in Hebrew; the translation is ours. Counts: our Israel collection report (unpublished), Wikimedia dump of 2026-11-01 and Knesset database download of 2026-11-23.
- pip, secure installs: https://pip.pypa.io/en/stable/topics/secure-installs/ (read). npm, generating provenance statements: https://docs.npmjs.com/generating-provenance-statements (read). PEP 740: https://peps.python.org/pep-0740/ (read: the abstract and "Index trust"). Registry responses: https://pypi.org/pypi/pip/json and https://registry.npmjs.org/left-pad (measured, one request each). Website versus registry: one `curl` each, 2026-12-06 (measured).
- Regulation (EU) 216/2013, Articles 1 and 2 and recitals 8 and 10: http://publications.europa.eu/resource/celex/32013R0216 (read, as originally made; later changes not read).
- Uniform Electronic Legal Material Act (2011), 21 pages, from the Uniform Law Commission's Final Act page, downloaded 2026-12-06: read in part (sections 3 to 6 and their comments, the headings of 7 and 8, the prefatory note); the rest is unread.
- Revised Edition of the Laws Act 1983, section 17A: read in the SSO text deposited in Commons on 2026-10-01 (current version as at 01 Oct 2026, informal consolidation from 9/3/2025), and in one vendor's copy.
- C. S. B. Leow, "Copyright in unreported judgments: perspectives from Singapore", Journal of Intellectual Property Law & Practice (2026), advance article, https://doi.org/10.1093/jiplp/jpag083, published 2026-09-12 (read in full, 8 pages; the Courts page cited in its note 63 was not read).

[^1]: Clause 13(d) of the Terms conditions automated extraction on the hours of 3 a.m. to 7 a.m. Singapore time, on its not being abusive, intrusive or deceptive, and on its not disrupting SSO or circumventing its security measures; we read it in the copy saved on 5 November 2026, and have not checked the live page since.

[^2]: Clauses 12, 14 and 15 of the same copy: AGC may deny access to a person or class of persons, or block an address or range, at any time without reason or notice (12), may revoke or modify the clause 13 permission in the same way (14), and may restrict or deny access if clause 13(d) is breached (15).

[^3]: From our unpublished report on collecting Israeli law, November 2026. The Knesset's law and bill pages answered with a script challenge (a nonstandard status, 247, with a script in the body) from Singapore and from Tel Aviv, and we did not run it; the open-data service and file server answered normally. The gazette's `robots.txt` allows named search engines and ends with a rule disallowing every other client. An earlier note recording a country block on the gazette's pages was not re-measured, and we do not rely on it.

[^4]: Our encoding notes for the Broadcasting Act, in the Commons repository, record that the Schedule to the Class Licence Notification and the Schedule to S 523/2010 were not in the text the service served; we did not check those instruments on SSO.

[^5]: Section 384 reads "and with caning" in the vendor's copy and "and shall also be liable to caning" in ours, and section 376E's maximum terms are 4 and 3 years in the vendor's and 7 and 5 years in ours. The same lag shows in the Companies Act (latest marker 1 April 2026 against 6 May 2026), the Criminal Procedure Code (31 December 2025 against 15 September 2026), the Securities and Futures Act (9 March 2025 against 29 June 2026) and the Road Traffic Act (14 April 2026 against 23 September 2026). The vendor's Securities and Futures Act copy lacks section 239AA, which ours has; the section carries a marker for Act 12 of 2026, in force from 29 June 2026, so this is the same lag and not a gap in the vendor's copy of older text. We aligned sections by their opening words and found about 99 percent of the sections we could align end where SSO's section ends; twelve sections looked as if they ended early, none stops mid-sentence, and we resolved two as edition differences and left the rest unresolved, most likely noise from repeated phrases.

[^6]: Clause 8 of the Terms, as saved on 5 November 2026: SSO "consolidates and reproduces an unofficial version of Singapore legislation", and its legislation content "is not and should not be relied upon as the authoritative text".

[^7]: Digest 1.3.24 (Celsus), in the translation of Charles Henry Munro, _The Digest of Justinian_ (Cambridge, 1904), as the page we read credits it. We read it in English only.

[^8]: United States Department of Justice, "Justice Department Disrupts Covert Russian Government-Sponsored Foreign Malign Influence Operation Targeting Audiences in the United States and Elsewhere", 4 September 2024, release 24-1095, which names the cybersquatted domain `washingtonpost.pm` and a self-made brand, Recent Reliable News.

[^9]: Hebrew Wikisource, project page `ויקיטקסט:ספר החוקים הפתוח` and its history subpage, fetched once each on 6 December 2026. Other sources give 2015 as the start of the project's current form, and we have not reconciled that with the project's own statement of 2004. The Wikisource text is under a Creative Commons share-alike license.

[^10]: Responses from PyPI's JSON interface for pip and the npm registry for left-pad 1.3.0, one request each. The npm response also has a `signatures` field; we saw that it exists and did not verify any signature. PyPI's `robots.txt` disallows the package-index and JSON paths for generic crawlers while serving them to package tools, and our requests there were one each, as a client of the documented interface, which is what pip does, and not a crawl.

[^11]: pip documentation, "Secure installs" (hash-checking mode).

[^12]: npm documentation, "Generating provenance statements", which describes signing through Sigstore and a public transparency ledger.

[^13]: Python Enhancement Proposal 740, status Final. It makes no policy recommendation on mandatory attestations or on verification by installers.

[^14]: American Association of Law Libraries, _State-by-State Report on Authentication of Online Legal Resources_ (March 2007), whose finding is that "a significant number of state online resources are official but none are authenticated", read in the Internet Archive's copy of AALL's own page and report because AALL's address no longer serves them; govinfo's pages on authentication and on its history ("March 2008 ... GPO authenticated Public and Private Laws following a beta period"); Real Decreto 181/2008, articles 3.1 and 12.1 and its second final provision, on boe.es. All read on 7 December 2026 by a separate Claude instance checking sources for this revision.

[^15]: Regulation (EU) No 216/2013 on the electronic publication of the Official Journal of the European Union, Articles 1(2) and 2(1) and recitals 8 and 10, as first made. The signature was defined by reference to Directive 1999/93/EC, which has since been replaced, and we did not read later changes.

[^16]: Uniform Law Commission, Uniform Electronic Legal Material Act (2011): section 5 (authentication), section 6 (presumption of accuracy, burden on the contesting party by a preponderance of the evidence), the comment that the presumption is all it gives, like the assurance of a printed book, and the prefatory note. We read sections 3 to 6 with their comments, the headings of 7 and 8 and the note; the remaining pages are unread.

[^17]: Revised Edition of the Laws Act 1983, section 17A, marked in the text as coming from Act 5 of 2025, in force from 9 March 2025. Subsection (2) says that an electronic revised edition published on or after an "appointed date" prevails over a print one, and the appointed date is the commencement of section 3(m) of the Electronic Gazette and Legislation Act 2025; we have not looked up when that happened. We did not look at the electronic Gazette itself, which that Act concerns, and so do not know how a reader would check a copy against it.

[^18]: Chin Seng Bryan Leow, "Copyright in unreported judgments: perspectives from Singapore", Journal of Intellectual Property Law & Practice (2026), https://doi.org/10.1093/jiplp/jpag083: the history of Crown printing at part II, the commercial operator at note 60, the integrity discussion and notes 63 and 64 (on court orders and on AGC's likely responsibility for misuse of an electronic version since the 2025 amendments) in part V. The article's copyright is the author's, and Oxford University Press publishes it with all rights reserved, so we paraphrase it and quote only short phrases. The gloss on unreported judgments paraphrases the article's own, in its introduction.

[^19]: The National Archives' announcement of legislation.gov.uk and its interface for programs, on data.blog.gov.uk, 29 July 2010, and a National Archives author on point-in-time addresses, on Cornell's VoxPopuLII blog, 15 August 2010 (legislation.gov.uk itself refused automated access); the Law.Gov principles at law.resource.org; Akoma Ntoso version 1.0, Part 1, OASIS Standard of 29 August 2018. All read on 7 December 2026 by the same instance.

This research is supported by the National Research Foundation (NRF), Singapore, under its Industry Alignment Fund – Pre-Positioning Programme, as the Research Programme in Computational Law. Any opinions, findings and conclusions or recommendations expressed in this material are those of the author(s) and do not reflect the views of National Research Foundation, Singapore.
