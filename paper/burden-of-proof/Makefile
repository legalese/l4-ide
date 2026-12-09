# Build the burden-of-proof companion paper (English only).
#
# The final `qpdf --linearize` step is REQUIRED, not cosmetic: the LaTeX build
# emits a duplicate /ToUnicode key in a couple of font dictionaries, which
# poppler tolerates but stricter viewers (GitHub's in-browser viewer, Acrobat,
# strict PDF.js) can refuse to render. qpdf rewrites the file, normalises the
# duplicate, and produces a Fast-Web-View (linearized) PDF. --warning-exit-0
# keeps that warning from failing the build.
#
# Same recipe as ../icail/Makefile.
#
# Usage:  make        make en        make clean

EN = burden-of-proof
QPDF = qpdf --linearize --warning-exit-0 --replace-input

all: en

en: $(EN).pdf
$(EN).pdf: $(EN).tex $(EN).bib
	pdflatex -interaction=nonstopmode $(EN).tex
	bibtex $(EN)
	pdflatex -interaction=nonstopmode $(EN).tex
	pdflatex -interaction=nonstopmode $(EN).tex
	$(QPDF) $(EN).pdf

clean:
	rm -f $(EN).aux $(EN).bbl $(EN).blg $(EN).log $(EN).out

.PHONY: all en clean
